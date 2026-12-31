import 'dart:io';

import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_transcription_bindings.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_cloud.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_source.dart';
import 'package:sanad_agent/infrastructure/stt/stt_catalog.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';
import 'package:test/test.dart';

/// Provider connections a test declares; no database and no credential store.
class _Directory implements CloudProviderDirectory {
  final records = <String, CloudProviderRecord>{};

  @override
  CloudProviderRecord? find(String providerId) => records[providerId];

  @override
  String? apiKey(String providerId) => null;
}

void main() {
  late Directory home;
  late _Directory directory;

  setUp(() {
    home = Directory.systemTemp.createTempSync('dictation-source-');
    directory = _Directory();
  });

  tearDown(() {
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  DictationService service() => DictationService(
    sanadHome: home.path,
    platformSupported: true,
    cloudProviders: directory,
  );

  void groqConnection() {
    directory.records['g1'] = const CloudProviderRecord(
      id: 'g1',
      templateId: kGroqTemplateId,
      displayName: 'Groq personal',
    );
  }

  group('a Home that never chose a source', () {
    test('projects the internal model and stays with the local path', () {
      final dictation = service();
      expect(dictation.transcriptionSourceChoice, isNull);
      final source =
          dictation.statusPayload()['source'] as Map<String, dynamic>;
      expect(source, {
        'source': 'internal',
        'provider_id': null,
        'provider_name': 'Sanad',
        'place': 'inside_sanad',
        'mode': selectedLocalMode(),
        'language': 'ar',
      });
      expect(
        dictation.readiness().isReady,
        isFalse,
        reason: 'no local model is installed in a fresh Home',
      );
      expect(File(dictationSourcePath(home.path)).existsSync(), isFalse);
    });
  });

  group('choosing a cloud transcription source', () {
    test(
      'stores the Groq choice and shows provider and place before the press',
      () async {
        groqConnection();
        final dictation = service();
        await dictation.selectCloudTranscriptionSource(providerId: 'g1');

        final stored = DictationSourceStore(
          sanadHome: home.path,
        ).readState().choice;
        expect(stored?.providerId, 'g1');
        expect(stored?.mode, CloudDictationMode.batch);
        expect(stored?.language, 'ar');

        final expected = {
          'source': 'cloud',
          'provider_id': 'g1',
          'provider_name': 'Groq personal',
          'place': 'cloud',
          'mode': 'batch',
          'language': 'ar',
        };
        expect(dictation.statusPayload()['source'], expected);
        expect(dictation.settingsSnapshot()['source'], expected);
        expect(
          dictation.readiness().isReady,
          isTrue,
          reason: 'a cloud source needs no installed local model',
        );
      },
    );

    test(
      'one snapshot pins the named source and its target across a later switch',
      () async {
        groqConnection();
        final dictation = service();

        // Snapshot while internal: an unnamed start matches this snapshot,
        // and its target is not the cloud one stored a moment later.
        final internal = dictation.snapshotDictationTarget();
        expect(internal.state.isInternal, isTrue);
        expect(internal.target?.isCloud, isNot(isTrue));
        expect(
          dictation.matchesNamedSourceIn(internal.state),
          isTrue,
          reason: 'unnamed matches the internal snapshot',
        );

        await dictation.selectCloudTranscriptionSource(providerId: 'g1');
        expect(
          dictation.matchesNamedSourceIn(internal.state),
          isTrue,
          reason: 'the pinned snapshot does not move with the disk',
        );
        expect(
          dictation.matchesNamedTranscriptionSource(),
          isFalse,
          reason: 'a fresh read sees the cloud choice instead',
        );

        // Snapshot while cloud: only the Groq name matches it, and the
        // pinned target stays cloud after switching back.
        final cloud = dictation.snapshotDictationTarget();
        expect(cloud.target?.cloud?.providerId, 'g1');
        expect(
          dictation.matchesNamedSourceIn(
            cloud.state,
            source: 'cloud',
            providerId: 'g1',
          ),
          isTrue,
        );
        expect(
          dictation.matchesNamedSourceIn(cloud.state),
          isFalse,
          reason: 'unnamed never matches a cloud snapshot',
        );
        expect(
          dictation.matchesNamedSourceIn(
            cloud.state,
            source: 'cloud',
            providerId: 'other',
          ),
          isFalse,
          reason: 'a different provider never matches',
        );

        await dictation.selectInternalTranscriptionSource();
        expect(cloud.target?.cloud?.providerId, 'g1');
        expect(
          dictation.matchesNamedSourceIn(
            cloud.state,
            source: 'cloud',
            providerId: 'g1',
          ),
          isTrue,
        );
      },
    );

    test('a language chosen with the source reaches the projection', () async {
      groqConnection();
      final dictation = service();
      await dictation.selectCloudTranscriptionSource(
        providerId: 'g1',
        language: 'ar-EG',
      );
      final source =
          dictation.statusPayload()['source'] as Map<String, dynamic>;
      expect(source['language'], 'ar-EG');
    });

    test('a custom or OpenAI connection stays unselectable', () async {
      directory.records['c1'] = const CloudProviderRecord(
        id: 'c1',
        templateId: 'custom',
        displayName: 'My endpoint',
      );
      directory.records['o1'] = const CloudProviderRecord(
        id: 'o1',
        templateId: 'openai',
        displayName: 'OpenAI',
      );
      final dictation = service();
      for (final id in ['c1', 'o1']) {
        await expectLater(
          dictation.selectCloudTranscriptionSource(providerId: id),
          throwsA(
            isA<SttException>().having(
              (e) => e.code,
              'code',
              'unsupported_source',
            ),
          ),
        );
      }
      expect(dictation.transcriptionSourceChoice, isNull);
    });

    test('a streaming mode on the Groq slice stays unselectable', () async {
      groqConnection();
      final dictation = service();
      await expectLater(
        dictation.selectCloudTranscriptionSource(
          providerId: 'g1',
          mode: CloudDictationMode.streaming,
        ),
        throwsA(
          isA<SttException>().having(
            (e) => e.code,
            'code',
            'unsupported_source',
          ),
        ),
      );
      expect(dictation.transcriptionSourceChoice, isNull);
    });

    test('an unknown connection is refused and writes nothing', () async {
      final dictation = service();
      await expectLater(
        dictation.selectCloudTranscriptionSource(providerId: 'missing'),
        throwsA(
          isA<SttException>().having((e) => e.code, 'code', 'source_not_found'),
        ),
      );
      expect(dictation.transcriptionSourceChoice, isNull);
    });

    test(
      'switching back restores the internal model with no reinstall',
      () async {
        groqConnection();
        final dictation = service();
        final entry = defaultUsableSttEntry(kAvailability)!;
        final installedBefore = dictation.store.statusOf(entry).installed;
        await dictation.selectCloudTranscriptionSource(providerId: 'g1');
        expect(dictation.readiness().isReady, isTrue);
        await dictation.selectInternalTranscriptionSource();
        expect(dictation.transcriptionSourceChoice, isNull);
        expect(dictation.store.statusOf(entry).installed, installedBefore);
        final source =
            dictation.statusPayload()['source'] as Map<String, dynamic>;
        expect(source['source'], 'internal');
        expect(source['place'], 'inside_sanad');
      },
    );
  });

  test('the Groq template exists for the bound source', () {
    final profile = ProviderRegistry.findByNameOrAlias(kGroqTemplateId)!;
    expect(profile.name, kGroqTemplateId);
    expect(profile.defaultBaseUrl, 'https://api.groq.com/openai/v1');
    expect(profile.authType, 'api_key');
    expect(profile.apiKeyRequirement, ApiKeyRequirement.required);
    expect(profile.authMethods, [ProviderAuthMethod.apiKey]);
    expect(
      profile.abilities,
      containsAll([ProviderAbility.chat, ProviderAbility.transcription]),
    );
  });

  test(
    'a stored choice whose connection disappeared never falls back',
    () async {
      await DictationSourceStore(sanadHome: home.path).write(
        const DictationSourceChoice(
          providerId: 'gone',
          mode: CloudDictationMode.batch,
          language: 'ar',
        ),
      );
      final dictation = service();
      final source =
          dictation.statusPayload()['source'] as Map<String, dynamic>;
      expect(source['source'], 'cloud');
      expect(source['provider_id'], 'gone');
      expect(source['provider_name'], isNull);
      expect(source['place'], 'cloud');
      expect(dictation.readiness().isReady, isTrue);
    },
  );

  group('a stored source file across a restart', () {
    File sourceFile() => File(dictationSourcePath(home.path));

    test('a missing file stays internal after a restart', () {
      final dictation = service();
      expect(dictation.transcriptionSourceState.isInternal, isTrue);
      final restarted = service();
      expect(restarted.transcriptionSourceState.isInternal, isTrue);
      expect(
        (restarted.statusPayload()['source'] as Map<String, dynamic>)['source'],
        'internal',
      );
    });

    test('a valid file stays cloud after a restart', () async {
      await DictationSourceStore(sanadHome: home.path).write(
        const DictationSourceChoice(
          providerId: 'g1',
          mode: CloudDictationMode.batch,
          language: 'ar',
        ),
      );
      groqConnection();
      final restarted = service();
      expect(restarted.transcriptionSourceChoice?.providerId, 'g1');
      expect(
        (restarted.statusPayload()['source'] as Map<String, dynamic>)['source'],
        'cloud',
      );
      expect(
        restarted.readiness().isReady,
        isTrue,
        reason: 'a cloud source needs no installed local model',
      );
    });

    test('a write is atomic and leaves no temporary file', () async {
      final store = DictationSourceStore(sanadHome: home.path);
      await store.write(
        const DictationSourceChoice(
          providerId: 'g1',
          mode: CloudDictationMode.batch,
          language: 'ar',
        ),
      );
      expect(File('${store.path}.tmp').existsSync(), isFalse);
      expect(store.readState().choice?.providerId, 'g1');
      // A leftover temporary file never shadows the saved choice.
      File('${store.path}.tmp').writeAsStringSync('{"source":"cloud","pro');
      expect(store.readState().choice?.providerId, 'g1');
      await store.clear();
      expect(store.readState().isInternal, isTrue);
      expect(File('${store.path}.tmp').existsSync(), isFalse);
    });

    test('two near-simultaneous writes never share a staging file', () async {
      final store = DictationSourceStore(sanadHome: home.path);
      final other = DictationSourceStore(sanadHome: home.path);
      await Future.wait([
        store.write(
          const DictationSourceChoice(
            providerId: 'g1',
            mode: CloudDictationMode.batch,
            language: 'ar',
          ),
        ),
        other.write(
          const DictationSourceChoice(
            providerId: 'g2',
            mode: CloudDictationMode.batch,
            language: 'en',
          ),
        ),
      ]);
      final state = store.readState();
      expect(state.isInvalid, isFalse, reason: 'the surviving file parses');
      expect(state.choice?.providerId, anyOf('g1', 'g2'));
    });

    test('a truncated file after a restart shows a source error and runs '
        'nothing until a source is chosen', () async {
      groqConnection();
      await DictationSourceStore(sanadHome: home.path).write(
        const DictationSourceChoice(
          providerId: 'g1',
          mode: CloudDictationMode.batch,
          language: 'ar',
        ),
      );
      sourceFile().writeAsStringSync('{"source":"cloud","provider_id":"g');

      final restarted = service();
      expect(restarted.transcriptionSourceChoice, isNull);
      expect(restarted.transcriptionSourceState.error?.code, 'source_invalid');
      final readiness = restarted.readiness();
      expect(readiness.isReady, isFalse);
      expect(readiness.reason, 'source_invalid');
      final source =
          restarted.statusPayload()['source'] as Map<String, dynamic>;
      expect(source['source'], 'invalid');
      expect(source['error'], {
        'code': 'source_invalid',
        'message':
            'the saved transcription source is invalid; choose a source again',
      });

      await restarted.selectCloudTranscriptionSource(providerId: 'g1');
      expect(restarted.transcriptionSourceState.isInvalid, isFalse);
      expect(restarted.transcriptionSourceChoice?.providerId, 'g1');
      expect(restarted.readiness().isReady, isTrue);
    });

    test(
      'an unreadable file shows its own error and a local selection repairs it',
      () async {
        Directory(
          File(dictationSourcePath(home.path)).parent.path,
        ).createSync(recursive: true);
        sourceFile().writeAsBytesSync(const [0xC3, 0x28]);

        final restarted = service();
        expect(
          restarted.transcriptionSourceState.error?.code,
          'source_unreadable',
        );
        expect(restarted.readiness().reason, 'source_unreadable');
        final source =
            restarted.statusPayload()['source'] as Map<String, dynamic>;
        expect(source['source'], 'invalid');
        expect(
          (source['error'] as Map<String, dynamic>)['code'],
          'source_unreadable',
        );

        await restarted.selectModel(defaultUsableSttEntry(kAvailability)!.id);
        expect(restarted.transcriptionSourceState.isInternal, isTrue);
        expect(restarted.readiness().reason, isNot('source_unreadable'));
      },
    );
  });

  test('selecting a local model switches the source to internal', () async {
    groqConnection();
    final dictation = service();
    await dictation.selectCloudTranscriptionSource(providerId: 'g1');
    expect(dictation.transcriptionSourceChoice?.providerId, 'g1');

    await dictation.selectModel(defaultUsableSttEntry(kAvailability)!.id);

    expect(dictation.transcriptionSourceState.isInternal, isTrue);
    expect(File(dictationSourcePath(home.path)).existsSync(), isFalse);
    final source = dictation.statusPayload()['source'] as Map<String, dynamic>;
    expect(source['source'], 'internal');
  });
}

const kAvailability = SttEngineAvailability.build();

String selectedLocalMode() =>
    defaultUsableSttEntry(kAvailability)?.mode == SttModelMode.streaming
    ? 'streaming'
    : 'batch';
