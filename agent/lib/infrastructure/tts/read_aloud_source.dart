/// The stored read-aloud voice choice, by the pattern of the transcription
/// source: `<sanadHome>/models/tts/read-aloud-source.json`.
///
/// No file means the local Egyptian voice, as today. Nothing here ever
/// switches a voice on its own: a missing or failed local helper never becomes
/// a cloud voice, a cloud failure never becomes the local voice, and an
/// invalid file is its own error state.
library;

import 'dart:convert';
import 'dart:io';

import '../stt/cloud_provider_directory.dart';
import 'cloud_tts_bindings.dart';
import 'cloud_tts_engine.dart';
import 'tts_engine.dart';

const String kReadAloudSourceFile = 'read-aloud-source.json';

String readAloudSourcePath(String sanadHome) =>
    '$sanadHome/models/tts/$kReadAloudSourceFile';

/// One stored choice: the local voice, or a connection with model and voice.
class ReadAloudChoice {
  const ReadAloudChoice.local({this.voice}) : providerId = null, model = null;

  const ReadAloudChoice.cloud({
    required String this.providerId,
    required String this.model,
    required String this.voice,
  });

  final String? providerId;
  final String? model;

  /// Provider voice id of the chosen connection, or the chosen local voice
  /// (`male` / `female`) when one was recorded; null for the unspoken default.
  final String? voice;

  bool get isCloud => providerId != null;
}

/// What reading the stored choice found: no [choice] is the local voice;
/// [invalid] is an unreadable or malformed file.
class ReadAloudSourceState {
  const ReadAloudSourceState(this.choice) : invalid = false;
  const ReadAloudSourceState.invalid() : choice = null, invalid = true;

  final ReadAloudChoice? choice;
  final bool invalid;
}

/// The one owner of the stored read-aloud choice.
class ReadAloudSourceStore {
  ReadAloudSourceStore({required this.sanadHome});

  final String sanadHome;

  String get path => readAloudSourcePath(sanadHome);

  ReadAloudSourceState readState() {
    final type = FileSystemEntity.typeSync(path);
    if (type == FileSystemEntityType.notFound) {
      return const ReadAloudSourceState(null);
    }
    if (type != FileSystemEntityType.file) {
      return const ReadAloudSourceState.invalid();
    }
    try {
      final decoded = jsonDecode(File(path).readAsStringSync());
      if (decoded is! Map) return const ReadAloudSourceState.invalid();
      if (decoded['source'] == 'local') {
        final voice = decoded['voice'];
        if (voice != null && voice != 'male' && voice != 'female') {
          return const ReadAloudSourceState.invalid();
        }
        return ReadAloudSourceState(
          ReadAloudChoice.local(voice: voice as String?),
        );
      }
      final providerId = decoded['provider_id'];
      final model = decoded['model'];
      final voice = decoded['voice'];
      if (decoded['source'] != 'cloud' ||
          providerId is! String ||
          providerId.isEmpty ||
          model is! String ||
          model.isEmpty ||
          voice is! String ||
          voice.isEmpty) {
        return const ReadAloudSourceState.invalid();
      }
      return ReadAloudSourceState(
        ReadAloudChoice.cloud(
          providerId: providerId,
          model: model,
          voice: voice,
        ),
      );
    } on Object {
      return const ReadAloudSourceState.invalid();
    }
  }

  /// Atomic writes run one after another, each returning its own choice state.
  Future<ReadAloudSourceState> write(
    ReadAloudChoice choice, {
    void Function()? beforeCommit,
  }) {
    final next = _writes.then((_) => _writeNow(choice, beforeCommit));
    _writes = next.then((_) {}, onError: (Object _) {});
    return next.then((_) => ReadAloudSourceState(choice));
  }

  Future<void> _writes = Future<void>.value();

  Future<void> _writeNow(
    ReadAloudChoice choice,
    void Function()? beforeCommit,
  ) async {
    final target = File(path);
    await target.parent.create(recursive: true);
    final temp = File('${target.path}.tmp.$pid');
    try {
      await temp.writeAsString(
        jsonEncode({
          'source': choice.isCloud ? 'cloud' : 'local',
          if (choice.isCloud) ...{
            'provider_id': choice.providerId,
            'model': choice.model,
            'voice': choice.voice,
          } else if (choice.voice != null)
            'voice': choice.voice,
        }),
        flush: true,
      );
      // Do not yield between the last provider check and the atomic rename.
      beforeCommit?.call();
      temp.renameSync(target.path);
    } on Object {
      if (temp.existsSync()) temp.deleteSync();
      rethrow;
    }
  }
}

/// Why a cloud connection cannot be used locally (missing key or invalid sign-in).
String? readAloudCloudProblem({
  required String providerId,
  required CloudProviderDirectory providers,
}) {
  if (providers case CloudProviderSignInState state
      when state.signInInvalid(providerId)) {
    return 'sign_in_invalid';
  }
  if (providers.apiKey(providerId) == null) return 'missing_key';
  return null;
}

/// Whether the chosen voice can work now, under the same local-only rule.
bool readAloudVoiceReady({
  required ReadAloudSourceState state,
  required bool localInstalled,
  CloudProviderDirectory? providers,
}) {
  if (state.invalid) return false;
  final choice = state.choice;
  if (choice == null || !choice.isCloud) return localInstalled;
  final instance = providers?.find(choice.providerId!);
  if (instance == null) return false;
  if (readAloudCloudProblem(
        providerId: choice.providerId!,
        providers: providers!,
      ) !=
      null) {
    return false;
  }
  final binding = boundCloudTtsBinding(instance.templateId);
  return binding != null &&
      binding.offers(model: choice.model!, voice: choice.voice!);
}

/// The engine the stored [state] names, never a fallback.
TtsEngine readAloudEngineFor({
  required ReadAloudSourceState state,
  required TtsEngine local,
  CloudProviderDirectory? providers,
  CloudTtsTransport? transport,
}) {
  if (state.invalid) return const UnavailableTtsEngine('failed');
  final choice = state.choice;
  if (choice == null || !choice.isCloud) return local;
  final instance = providers?.find(choice.providerId!);
  if (instance == null) return const UnavailableTtsEngine('missing_key');
  final problem = providers == null
      ? null
      : readAloudCloudProblem(
          providerId: choice.providerId!,
          providers: providers,
        );
  if (problem != null) return UnavailableTtsEngine(problem);
  final binding = boundCloudTtsBinding(instance.templateId);
  if (binding == null ||
      !binding.offers(model: choice.model!, voice: choice.voice!)) {
    return const UnavailableTtsEngine('failed');
  }
  return CloudTtsEngine(
    binding: binding,
    providers: providers!,
    providerId: choice.providerId!,
    model: choice.model,
    voice: choice.voice,
    transport: transport,
  );
}
