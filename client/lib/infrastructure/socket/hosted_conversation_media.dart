import 'dart:typed_data';

/// Bytes of one conversation media item fetched through the hosted relay.
final class HostedConversationMedia {
  const HostedConversationMedia({required this.bytes, required this.mimeType});

  final Uint8List bytes;
  final String mimeType;
}

/// Why a hosted conversation-media route produced no bytes.
///
/// Presentation classifies through this closed value instead of reading an
/// exception message. Only [rateLimited] is a documented transient refusal of
/// the hosted relay; every other kind keeps the outcome it carries.
enum HostedMediaFailureKind {
  /// The relay refused the surplus request of a requester connection; the
  /// documented `rate_limited` envelope. Temporary, and the only kind the
  /// transport retries on its own (exactly once).
  rateLimited,

  /// The Agent could not resolve the media for this session. Ambiguous: it may
  /// be pruned, expired, or otherwise absent, so it never claims deletion.
  unavailable,

  /// The stored media exceeds the transfer ceiling.
  tooLarge,

  /// The envelope was rejected as malformed.
  invalidRequest,

  /// The transport dropped while the route was queued or in flight, or the owner
  /// was disposed.
  disconnected,

  /// The admitted route produced no answer before its own deadline. Temporary
  /// for the user, but never retried by the transport on its own: a silent route
  /// is not a documented refusal, so only the owner's manual Retry re-asks.
  deadlineExceeded,

  /// No hosted route exists for this request (the local transport was selected
  /// or the relay is unavailable in this build).
  unroutable,

  /// The consumer cancelled the route.
  cancelled,

  /// A code this build does not know, or a refusal without a recognised one.
  unknown,
}

/// Typed failure of one hosted conversation-media route.
final class HostedMediaFailure implements Exception {
  const HostedMediaFailure(this.kind, {this.wireCode});

  final HostedMediaFailureKind kind;

  /// The relay's own code when it sent one; never used for classification.
  final String? wireCode;

  /// Maps a relay `error_code` to its kind without inventing codes.
  static HostedMediaFailure fromWireCode(String? code) => switch (code) {
    'rate_limited' => HostedMediaFailure(HostedMediaFailureKind.rateLimited, wireCode: code),
    'unavailable' => HostedMediaFailure(HostedMediaFailureKind.unavailable, wireCode: code),
    'size_limit' => HostedMediaFailure(HostedMediaFailureKind.tooLarge, wireCode: code),
    'invalid_request' => HostedMediaFailure(HostedMediaFailureKind.invalidRequest, wireCode: code),
    _ => HostedMediaFailure(HostedMediaFailureKind.unknown, wireCode: code),
  };

  @override
  String toString() => 'HostedMediaFailure(${kind.name}${wireCode == null ? '' : ': $wireCode'})';
}
