import 'dart:convert';

import '../secrets_redactor.dart';

/// Structured provider error envelope parsed from an HTTP error body.
///
/// Pure parsing and sanitization only: no DI, network, or platform imports.
/// Recognizes JSON error bodies of the shape `{error:{type,code,message}}`,
/// a string `error`, and a top-level `message`, and exposes a bounded,
/// redacted, human-readable provider message plus the transient flavor hint
/// the classifier needs. Raw non-JSON text is trimmed, redacted, and bounded;
/// JSON is never surfaced as the provider message when a readable message
/// field exists, and map or list values are never serialized.
class ProviderErrorEnvelope {
  static const int maxMessageLength = 2000;
  static const _secretsRedactor = SecretsRedactor();

  static const Set<String> _transientTypes = {
    'server_error',
    'internal_error',
    'upstream_error',
    'provider_unavailable',
    'service_unavailable',
    'overloaded_error',
    'model_unavailable',
  };

  static const List<String> _transientMessagePhrases = [
    'upstream request failed',
    'model is unavailable',
    'model unavailable',
    'temporarily unavailable',
    'service unavailable',
    'endpoint is unavailable',
    'endpoint unavailable',
    'provider is unavailable',
    'provider unavailable',
  ];

  static const Set<String> _modelUnavailableTypes = {'model_unavailable'};

  static const List<String> _modelUnavailableMessagePhrases = [
    'model is unavailable',
    'model unavailable',
    'model_unavailable',
  ];

  /// Lowercased `error.type` value when the body carried a structured error.
  final String? errorType;

  /// Sanitized, bounded, redacted provider message, or null when absent.
  final String? message;

  const ProviderErrorEnvelope({this.errorType, this.message});

  /// Whether this envelope specifically reports that the requested model is
  /// unavailable (as opposed to a generic provider outage).
  bool get isModelUnavailable {
    final type = errorType;
    if (type != null && _modelUnavailableTypes.contains(type)) return true;
    final haystack = '${type ?? ''} ${(message ?? '').toLowerCase()}';
    return _modelUnavailableMessagePhrases.any(haystack.contains);
  }

  /// Whether this envelope signals a transient provider-side failure.
  bool get isTransient {
    final type = errorType;
    if (type != null && _transientTypes.contains(type)) return true;
    final haystack = '${type ?? ''} ${(message ?? '').toLowerCase()}';
    return _transientMessagePhrases.any(haystack.contains);
  }

  /// Parses [body] as a provider error envelope.
  ///
  /// A JSON object with a string `error` member treats that member as the
  /// readable message; a structured `error` object supplies type/code/message.
  /// Other JSON shapes never leak JSON text as a user-facing message.
  factory ProviderErrorEnvelope.parse(String? body) {
    final raw = body?.trim();
    if (raw == null || raw.isEmpty) return const ProviderErrorEnvelope();
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      // An HTML error page is markup, not a usable message: fall back to the
      // generic sentence instead of showing it (no HTML stripping).
      if (raw.startsWith('<')) return const ProviderErrorEnvelope();
      return ProviderErrorEnvelope(message: sanitizeMessage(raw));
    }
    if (decoded is! Map) return const ProviderErrorEnvelope();
    final map = Map<dynamic, dynamic>.from(decoded);
    final error = map['error'];
    if (error is Map) {
      final errorMap = Map<dynamic, dynamic>.from(error);
      return ProviderErrorEnvelope(
        errorType: _token(errorMap['type']),
        message: sanitizeMessage(_text(errorMap['message'])),
      );
    }
    if (error is String) {
      return ProviderErrorEnvelope(message: sanitizeMessage(error));
    }
    return ProviderErrorEnvelope(message: sanitizeMessage(_text(map['message'])));
  }

  static String? _token(Object? value) {
    if (value is! String) return null;
    final text = value.trim().toLowerCase();
    return text.isEmpty ? null : text;
  }

  /// Only a nonblank string is human-readable structured copy. Maps, lists,
  /// numbers, and other nested provider shapes are never serialized into
  /// notice text or logs; the bounded plain-text fallback handles raw bodies.
  static String? _text(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Sanitizes [value] into bounded, redacted provider copy.
  ///
  /// The one owner of the redact-and-bound rule for provider text; terminal
  /// failure records call it instead of keeping a second copy.
  static String? sanitizeMessage(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    final redacted = _secretsRedactor.redact(trimmed);
    if (redacted.length <= maxMessageLength) return redacted;
    return '${redacted.substring(0, maxMessageLength)}…';
  }
}
