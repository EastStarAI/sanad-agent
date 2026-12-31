/// The stored transcription source choice and its read projection (746h).
///
/// A Home that never chose a source has no file and uses the internal model.
/// The store owns `<sanadHome>/models/stt/dictation-source.json` only; choosing
/// a source never reinstalls or removes a local model. A file that exists but
/// is invalid or unreadable is its own error state — never silently the
/// internal model — and nothing runs until the user chooses a source again.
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

/// What reading the stored transcription source found.
///
/// Three distinct outcomes: absent ([DictationSourceState.internal]), a valid
/// cloud [choice], or a sanitized source [error] for a file that exists but is
/// invalid or unreadable. An error state never degrades into the local model.
class DictationSourceState {
  const DictationSourceState.internal() : choice = null, error = null;
  const DictationSourceState.cloud(DictationSourceChoice this.choice)
    : error = null;
  const DictationSourceState.invalid(SttException this.error) : choice = null;

  /// The stored cloud choice when the file is valid, else null.
  final DictationSourceChoice? choice;

  /// The typed cause when the stored file is invalid or unreadable.
  final SttException? error;

  bool get isInternal => choice == null && error == null;
  bool get isInvalid => error != null;
}

/// The one owner of the stored transcription source choice.
class DictationSourceStore {
  DictationSourceStore({required this.sanadHome});

  final String sanadHome;

  String get path => dictationSourcePath(sanadHome);

  /// Reads the stored source: absent is the internal model, a valid file is
  /// the cloud choice, anything else is a typed source error.
  DictationSourceState readState() {
    final type = FileSystemEntity.typeSync(path);
    if (type == FileSystemEntityType.notFound) {
      return const DictationSourceState.internal();
    }
    if (type != FileSystemEntityType.file) {
      return DictationSourceState.invalid(
        CloudDictationFailure.sourceUnreadable(),
      );
    }
    final String raw;
    try {
      raw = File(path).readAsStringSync();
    } on Object {
      return DictationSourceState.invalid(
        CloudDictationFailure.sourceUnreadable(),
      );
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return DictationSourceState.invalid(
          CloudDictationFailure.sourceInvalid(),
        );
      }
      final source = decoded['source'];
      final providerId = decoded['provider_id'];
      final mode = CloudDictationMode.tryParse('${decoded['mode'] ?? ''}');
      final language = decoded['language'];
      if (source != 'cloud' ||
          providerId is! String ||
          providerId.isEmpty ||
          mode == null ||
          language is! String ||
          language.trim().isEmpty) {
        return DictationSourceState.invalid(
          CloudDictationFailure.sourceInvalid(),
        );
      }
      return DictationSourceState.cloud(
        DictationSourceChoice(
          providerId: providerId,
          mode: mode,
          language: language.trim(),
        ),
      );
    } on Object {
      return DictationSourceState.invalid(
        CloudDictationFailure.sourceInvalid(),
      );
    }
  }

  /// Monotonic counter making each staging path unique within this process.
  static int _stagingCounter = 0;

  /// Writes the choice atomically: a flushed temporary file in the same
  /// directory is renamed over the target, so a crash or lost power leaves
  /// either the previous choice or the new one, never a truncated file.
  ///
  /// The staging path is unique per write (pid, clock, counter): two
  /// near-simultaneous changes — in this process or another store over the
  /// same Home — never write or rename one shared temporary file.
  Future<void> write(DictationSourceChoice choice) async {
    final target = File(path);
    await target.parent.create(recursive: true);
    final stamp =
        '${target.path}.tmp.$pid.${DateTime.now().microsecondsSinceEpoch}.${_stagingCounter++}';
    final temp = File(stamp);
    try {
      await temp.writeAsString(
        jsonEncode({
          'source': 'cloud',
          'provider_id': choice.providerId,
          'mode': choice.mode.wireName,
          'language': choice.language,
        }),
        flush: true,
      );
      await temp.rename(target.path);
    } on Object {
      try {
        if (temp.existsSync()) temp.deleteSync();
      } on FileSystemException {
        // A leftover temporary file never shadows the saved choice.
      }
      rethrow;
    }
  }

  /// Returns this Home to the internal model.
  Future<void> clear() async {
    final file = File(path);
    try {
      if (file.existsSync()) await file.delete();
    } on PathNotFoundException {
      // Another switch to internal already removed the choice.
    }
    final temp = File('$path.tmp');
    try {
      if (temp.existsSync()) await temp.delete();
    } on FileSystemException {
      // The temporary file is never read, so a failed cleanup is harmless.
    }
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
/// Fields: `source` (`internal`, `cloud`, or `invalid`), `provider_id`,
/// `provider_name`, `place` ([ProviderPlace.wireName]), `mode` (`batch` or
/// `streaming`) and `language`; an invalid stored choice also carries `error`
/// (`code` and `message`). It never carries a credential. A stored cloud choice
/// whose connection disappeared still projects as `cloud` with a null name — it
/// never silently becomes the internal model.
Map<String, dynamic> transcriptionSourceProjection({
  required DictationSourceChoice? choice,
  SttException? error,
  required CloudProviderRecord? provider,
  required String language,
  required SttCatalogEntry? selectedEntry,
}) {
  if (error != null) {
    return {
      'source': 'invalid',
      'provider_id': null,
      'provider_name': null,
      'place': null,
      'mode': null,
      'language': language,
      'error': {'code': error.code, 'message': error.message},
    };
  }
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
