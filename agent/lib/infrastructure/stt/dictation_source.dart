/// The stored transcription source choice and its read projection (746h).
///
/// A Home that never chose a source has no choice and uses the internal model.
/// The store owns `<sanadHome>/models/stt/dictation-source.json` only; choosing
/// a source never reinstalls or removes a local model.
library;

import 'dart:convert';
import 'dart:io';

import '../../core/provider_runtime/provider_abilities.dart';
import 'cloud_provider_directory.dart';
import 'cloud_transcription_bindings.dart';
import 'dictation_cloud.dart';
import 'stt_model_store.dart';
import 'stt_types.dart';

const String kDictationSourceFile = 'dictation-source.json';

String dictationSourcePath(String sanadHome) =>
    '$sanadHome/models/stt/$kDictationSourceFile';

/// A Home's stored choice of one cloud transcription source.
class DictationSourceChoice {
  const DictationSourceChoice({
    required this.providerId,
    required this.mode,
    required this.language,
  });

  /// Provider instance id that owns the credential.
  final String providerId;

  /// How audio reaches the provider.
  final CloudDictationMode mode;

  /// Explicit language of the take.
  final String language;
}

/// The one owner of the stored transcription source choice.
class DictationSourceStore {
  DictationSourceStore({required this.sanadHome});

  final String sanadHome;

  String get path => dictationSourcePath(sanadHome);

  /// The stored cloud choice, or null when this Home uses the internal model.
  ///
  /// Reading is tolerant: an absent or corrupt file is the internal default,
  /// never a failed status request.
  DictationSourceChoice? read() {
    final file = File(path);
    if (!file.existsSync()) return null;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return null;
      final source = decoded['source'];
      if (source != 'cloud') return null;
      final providerId = decoded['provider_id'];
      final mode = CloudDictationMode.tryParse('${decoded['mode'] ?? ''}');
      final language = decoded['language'];
      if (providerId is! String || providerId.isEmpty || mode == null) {
        return null;
      }
      return DictationSourceChoice(
        providerId: providerId,
        mode: mode,
        language: language is String && language.trim().isNotEmpty
            ? language.trim()
            : 'ar',
      );
    } on Object {
      return null;
    }
  }

  Future<void> write(DictationSourceChoice choice) async {
    await Directory(File(path).parent.path).create(recursive: true);
    await File(path).writeAsString(
      jsonEncode({
        'source': 'cloud',
        'provider_id': choice.providerId,
        'mode': choice.mode.wireName,
        'language': choice.language,
      }),
    );
  }

  /// Returns this Home to the internal model.
  Future<void> clear() async {
    final file = File(path);
    if (file.existsSync()) await file.delete();
  }
}

/// What one dictation session will run: the resolved local model files, or the
/// stored cloud source. A cloud target never degrades into the local one.
class DictationTarget {
  const DictationTarget.local(SttModelFiles this.files) : cloud = null;
  const DictationTarget.cloud(CloudTranscriptionSource this.cloud)
    : files = null;

  final SttModelFiles? files;
  final CloudTranscriptionSource? cloud;

  bool get isCloud => cloud != null;

  /// Model identity reported by `dictation_ready` and logs: the local model id,
  /// or the cloud wire identity.
  String get modelId => cloud == null ? files!.modelId : cloudModelId(cloud!);
}

/// Read projection of where dictation sends audio, read before the press.
///
/// Fields: `source` (`internal` or `cloud`), `provider_id`, `provider_name`,
/// `place` ([ProviderPlace.wireName]), `mode` (`batch` or `streaming`) and
/// `language`. It never carries a credential. A stored cloud choice whose
/// connection disappeared still projects as `cloud` with a null name — it never
/// silently becomes the internal model.
Map<String, dynamic> transcriptionSourceProjection({
  required DictationSourceChoice? choice,
  required CloudProviderRecord? provider,
  required String language,
  required SttCatalogEntry? selectedEntry,
}) {
  if (choice == null) {
    return {
      'source': 'internal',
      'provider_id': null,
      'provider_name': 'Sanad',
      'place': ProviderPlace.insideSanad.wireName,
      'mode': selectedEntry?.mode == SttModelMode.streaming
          ? 'streaming'
          : 'batch',
      'language': language,
    };
  }
  return {
    'source': 'cloud',
    'provider_id': choice.providerId,
    'provider_name': provider?.displayName,
    'place': ProviderPlace.cloud.wireName,
    'mode': choice.mode.wireName,
    'language': choice.language,
  };
}
