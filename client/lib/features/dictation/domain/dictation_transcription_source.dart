import 'package:equatable/equatable.dart';

/// Where dictation sends audio, as the Agent projects it before the press
/// (`stt_status.source` / settings `dictation.source`, card 801): the source
/// kind, the provider connection it names, its place and mode, and the
/// language it runs in. It never carries a credential.
class DictationTranscriptionSource extends Equatable {
  const DictationTranscriptionSource({
    required this.source,
    this.providerId,
    this.providerName,
    this.place,
    this.mode,
    this.language,
    this.errorCode,
  });

  /// `internal`, `cloud`, or `invalid`.
  final String source;
  final String? providerId;

  /// Connection display name; `Sanad` for internal, null when the stored
  /// connection vanished or the stored choice is invalid.
  final String? providerName;

  /// `inside_sanad` or `cloud`; null when invalid.
  final String? place;
  final String? mode;
  final String? language;

  /// Typed cause, present only when [source] is `invalid`.
  final String? errorCode;

  bool get isCloud => source == 'cloud';
  bool get isInternal => source == 'internal';
  bool get isInvalid => source == 'invalid';

  /// A stored choice whose connection/provider can no longer be named: the
  /// user has to choose a source again.
  bool get needsChoice => isInvalid || (isCloud && (providerName == null || providerName!.isEmpty));

  /// Fields a `start` names so the Agent can refuse a stale press instead of
  /// recording to a source this Client never saw. No language: the Agent
  /// takes it from the dictation settings.
  Map<String, dynamic> get startFields => {
    'source': source,
    if (isCloud && providerId != null && providerId!.isNotEmpty) 'provider_id': providerId,
  };

  static DictationTranscriptionSource? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final source = raw['source']?.toString();
    if (source == null || source.isEmpty) return null;
    final error = raw['error'];
    return DictationTranscriptionSource(
      source: source,
      providerId: raw['provider_id']?.toString(),
      providerName: raw['provider_name']?.toString(),
      place: raw['place']?.toString(),
      mode: raw['mode']?.toString(),
      language: raw['language']?.toString(),
      errorCode: error is Map ? error['code']?.toString() : null,
    );
  }

  @override
  List<Object?> get props => [
    source,
    providerId,
    providerName,
    place,
    mode,
    language,
    errorCode,
  ];
}
