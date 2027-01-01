/// Task 1374: the stored read-aloud voice choice, the engine it names, and the
/// advertised capability: no silent switch on failure or a missing voice.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_bindings.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_engine.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_source.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:test/test.dart';

const _key = 'gemini-test-key';

class _Directory implements CloudProviderDirectory, CloudProviderSignInState {
  _Directory({
    this.key = _key,
    this.templateId = 'gemini',
    this.exists = true,
    this.invalidSignIn = false,
  });

  final String? key;
  final String templateId;
  final bool exists;
  final bool invalidSignIn;

  @override
  CloudProviderRecord? find(String providerId) =>
      exists && providerId == 'conn-1'
      ? CloudProviderRecord(
          id: providerId,
          templateId: templateId,
          displayName: 'Gemini',
        )
      : null;

  @override
  String? apiKey(String providerId) => providerId == 'conn-1' ? key : null;

  @override
  bool signInInvalid(String providerId) =>
      providerId == 'conn-1' && invalidSignIn;
}

class _CountingTransport implements CloudTtsTransport {
  int calls = 0;

  @override
  CloudTtsStream open(CloudTtsCall call) {
    calls++;
    throw StateError('Unexpected provider request');
  }
}

class _LocalEngine implements TtsEngine {
  int speaks = 0;

  @override
  List<TtsVoice> get voices => TtsVoice.values;

  @override
  Stream<Uint8List> speak(
    String text, {
    required String id,
    TtsVoice voice = TtsVoice.male,
    double speed = 1.0,
  }) {
    speaks++;
    return Stream<Uint8List>.error(
      const TtsException('not_installed', 'the local helper is missing'),
    );
  }

  @override
  Future<void> cancel(String id) async {}

  @override
  Future<void> close() async {}
}

Future<String> _errorCode(TtsEngine engine) async {
  try {
    await engine.speak('sentence', id: 'one').drain<void>();
  } on TtsException catch (error) {
    return error.code;
  }
  return 'none';
}

void main() {
  late Directory home;

  setUp(() => home = Directory.systemTemp.createTempSync('read-aloud-source'));
  tearDown(() {
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  ReadAloudSourceStore store() => ReadAloudSourceStore(sanadHome: home.path);

  test(
    'a refused commit preserves the previous choice and releases the writer',
    () async {
      final source = store();
      const original = ReadAloudChoice.local(voice: 'female');
      const proposed = ReadAloudChoice.local(voice: 'male');
      await source.write(original);
      await expectLater(
        source.write(
          proposed,
          beforeCommit: () {
            expect(source.readState().choice?.voice, 'female');
            throw StateError('connection changed');
          },
        ),
        throwsStateError,
      );
      expect(source.readState().choice?.voice, 'female');
      expect((await source.write(proposed)).choice?.voice, 'male');
      expect(source.readState().choice?.voice, 'male');
    },
  );

  test(
    'an absent file is the local voice; a cloud choice round-trips',
    () async {
      final source = store();
      expect(source.readState().choice, isNull);
      expect(source.readState().invalid, isFalse);

      await source.write(
        const ReadAloudChoice.cloud(
          providerId: 'conn-1',
          model: kGeminiFlashTtsModel,
          voice: 'Kore',
        ),
      );
      final cloud = source.readState().choice!;
      expect(cloud.isCloud, isTrue);
      expect(cloud.providerId, 'conn-1');
      expect(cloud.model, kGeminiFlashTtsModel);
      expect(cloud.voice, 'Kore');

      await source.write(const ReadAloudChoice.local());
      expect(source.readState().choice!.isCloud, isFalse);

      File(source.path).writeAsStringSync('{"source":"cloud","provider_id":3}');
      expect(source.readState().invalid, isTrue);
    },
  );

  test('a chosen voice never switches to the other one', () async {
    final local = _LocalEngine();
    final ready = _Directory();

    // Local chosen, helper missing, cloud ready: the error stays local.
    final localEngine = readAloudEngineFor(
      state: store().readState(),
      local: local,
      providers: ready,
    );
    expect(identical(localEngine, local), isTrue);
    expect(await _errorCode(localEngine), 'not_installed');
    final localSpeaks = local.speaks;

    // Cloud chosen, connection gone: missing_key, and the local voice stays
    // untouched.
    final cloudMissing = readAloudEngineFor(
      state: const ReadAloudSourceState(
        ReadAloudChoice.cloud(
          providerId: 'gone',
          model: kGeminiFlashLiteTtsModel,
          voice: 'Puck',
        ),
      ),
      local: local,
      providers: ready,
    );
    expect(await _errorCode(cloudMissing), 'missing_key');
    expect(local.speaks, localSpeaks);

    // Unbound model and an unreadable file are their own failures.
    final unbound = readAloudEngineFor(
      state: const ReadAloudSourceState(
        ReadAloudChoice.cloud(
          providerId: 'conn-1',
          model: 'gemini-unknown-tts',
          voice: 'Puck',
        ),
      ),
      local: local,
      providers: ready,
    );
    expect(await _errorCode(unbound), 'failed');
    final invalid = readAloudEngineFor(
      state: const ReadAloudSourceState.invalid(),
      local: local,
      providers: ready,
    );
    expect(await _errorCode(invalid), 'failed');
    expect(local.speaks, localSpeaks);
  });

  test('an unknown saved voice is unavailable and makes no request', () async {
    final source = store();
    await source.write(
      const ReadAloudChoice.cloud(
        providerId: 'conn-1',
        model: kGeminiFlashLiteTtsModel,
        voice: 'retired-voice',
      ),
    );
    final state = source.readState();
    final providers = _Directory();
    final local = _LocalEngine();
    final transport = _CountingTransport();
    final engine = readAloudEngineFor(
      state: state,
      local: local,
      providers: providers,
      transport: transport,
    );
    expect(await _errorCode(engine), 'failed');
    expect(transport.calls, 0);
    expect(local.speaks, 0);
    expect(
      readAloudVoiceReady(
        state: state,
        localInstalled: true,
        providers: providers,
      ),
      isFalse,
    );
  });

  test('the capability follows the chosen voice, never the other one', () {
    const local = ReadAloudSourceState(null);
    const cloud = ReadAloudSourceState(
      ReadAloudChoice.cloud(
        providerId: 'conn-1',
        model: kGeminiFlashLiteTtsModel,
        voice: 'Puck',
      ),
    );
    final ready = _Directory();

    expect(
      readAloudVoiceReady(state: local, localInstalled: true, providers: ready),
      isTrue,
    );
    expect(
      readAloudVoiceReady(
        state: local,
        localInstalled: false,
        providers: ready,
      ),
      isFalse,
    );
    expect(
      readAloudVoiceReady(
        state: cloud,
        localInstalled: false,
        providers: ready,
      ),
      isTrue,
    );
    expect(
      readAloudVoiceReady(
        state: cloud,
        localInstalled: true,
        providers: _Directory(key: null),
      ),
      isFalse,
    );
    expect(
      readAloudVoiceReady(
        state: cloud,
        localInstalled: true,
        providers: _Directory(invalidSignIn: true),
      ),
      isFalse,
    );
    expect(
      readAloudVoiceReady(
        state: cloud,
        localInstalled: true,
        providers: _Directory(exists: false),
      ),
      isFalse,
    );
    expect(
      readAloudVoiceReady(
        state: cloud,
        localInstalled: true,
        providers: _Directory(templateId: 'groq'),
      ),
      isFalse,
    );
    expect(
      readAloudVoiceReady(
        state: const ReadAloudSourceState.invalid(),
        localInstalled: true,
        providers: ready,
      ),
      isFalse,
    );
  });
}
