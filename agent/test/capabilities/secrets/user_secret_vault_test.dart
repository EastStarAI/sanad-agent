import 'dart:io';

import 'package:sanad_agent/capabilities/secrets/user_secret_vault.dart';
import 'package:sanad_agent/core/auth/agent_secret_namespaces.dart';
import 'package:sanad_agent/core/auth/secret_vault.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:test/test.dart';

import '../../support/memory_agent_secret_store.dart';

void main() {
  late Directory home;
  late MemoryAgentSecretStore store;

  setUp(() async {
    home = Directory(
      Directory.systemTemp
          .createTempSync('sanad-user-secrets')
          .resolveSymbolicLinksSync(),
    );
    setSanadHomeOverride(home.path);
    await SanadHomeBootstrap.identity().prepare();
    store = MemoryAgentSecretStore();
  });

  tearDown(() async {
    await SecretVaults.closeAll();
    setSanadHomeOverride(null);
    home.deleteSync(recursive: true);
  });

  test(
    'custom namespace commits verified entries under custom: and its own index',
    () async {
      final vaults = await SecretVaults.open(store: store);
      await vaults.put(vaults.custom, {'DEMO_TOKEN': 'dummy-value-1'});

      expect(
        store.values[AgentSecretNamespaces.customKey('DEMO_TOKEN')],
        'dummy-value-1',
      );
      expect(
        store.values[AgentSecretNamespaces.customIndexKey],
        '["DEMO_TOKEN"]',
      );
      expect(
        store.values.containsKey(AgentSecretNamespaces.providerIndexKey),
        isFalse,
      );

      final reopened = await SecretVaults.openDetached(store: store);
      expect(reopened.custom.read('DEMO_TOKEN'), 'dummy-value-1');
      expect(reopened.providers.ids, isEmpty);
      // A namespace without a plaintext predecessor never creates or looks for one.
      expect(
        home.listSync().map((e) => e.path.split('/').last),
        isNot(contains(startsWith('custom'))),
      );
    },
  );

  test(
    'UserSecretVault stores, resolves only requested names, and removes',
    () async {
      final vaults = await SecretVaults.open(store: store);
      final secrets = UserSecretVault(vaults: () => vaults);

      await secrets.store({'DEMO_A': 'dummy-a', 'DEMO_B': 'dummy-b'});
      expect(secrets.names(), ['DEMO_A', 'DEMO_B']);

      final resolved = secrets.resolve(['DEMO_B', 'DEMO_MISSING']);
      expect(resolved.values, {'DEMO_B': 'dummy-b'});
      expect(resolved.missing, ['DEMO_MISSING']);

      expect(await secrets.remove(['DEMO_A', 'DEMO_MISSING']), ['DEMO_A']);
      expect(secrets.names(), ['DEMO_B']);
      expect(
        store.values.containsKey(AgentSecretNamespaces.customKey('DEMO_A')),
        isFalse,
      );
    },
  );

  test(
    'rejecting the vault index name leaves earlier secrets intact',
    () async {
      final vaults = await SecretVaults.open(store: store);
      final secrets = UserSecretVault(vaults: () => vaults);
      await secrets.store({'DEMO_A': 'dummy-a', 'DEMO_B': 'dummy-b'});
      final before = Map<String, String>.of(store.values);

      await expectLater(
        secrets.store({'index': 'dummy-index'}),
        throwsArgumentError,
      );
      expect(UserSecretVault.nameRejection('index'), 'reserved_name');
      expect(store.values, before);

      final reopened = await SecretVaults.openDetached(store: store);
      final reopenedSecrets = UserSecretVault(vaults: () => reopened);
      expect(reopenedSecrets.names(), ['DEMO_A', 'DEMO_B']);
      expect(reopenedSecrets.resolve(['DEMO_A', 'DEMO_B']).values, {
        'DEMO_A': 'dummy-a',
        'DEMO_B': 'dummy-b',
      });
    },
  );

  test(
    'names must be environment names that are not protected operator keys',
    () {
      expect(UserSecretVault.nameRejection('DEMO_TOKEN'), isNull);
      expect(UserSecretVault.nameRejection('_private1'), isNull);
      // A provider or config credential name is a valid user-secret name:
      // the stored `custom:` value, never Sanad's own environment, is used.
      for (final name in [
        'GROQ_API_KEY',
        'groq_api_key',
        'OPENAI_API_KEY',
        'LLM_API_KEY',
        'SERPER_API_KEY',
      ]) {
        expect(UserSecretVault.nameRejection(name), isNull, reason: name);
      }
      for (final name in ['', '1ABC', 'A-B', 'A B', 'a:b', 'X' * 65]) {
        expect(
          UserSecretVault.nameRejection(name),
          'invalid_name',
          reason: name,
        );
      }
      for (final name in [
        'PATH',
        'path',
        'LD_PRELOAD',
        'DYLD_X',
        'SANAD_HOME',
        'SANAD_X',
        'sanad_x',
        'GIT_SSH_COMMAND',
        'GIT_CONFIG_KEY_0',
      ]) {
        expect(
          UserSecretVault.nameRejection(name),
          'reserved_name',
          reason: name,
        );
      }
    },
  );

  test(
    'an unavailable vault rejects writes and reports itself unavailable',
    () async {
      store.available = false;
      final vaults = await SecretVaults.open(store: store);
      final secrets = UserSecretVault(vaults: () => vaults);
      expect(secrets.available, isFalse);
      await expectLater(
        secrets.store({'DEMO_A': 'dummy-a'}),
        throwsA(anything),
      );

      final none = UserSecretVault(vaults: () => null);
      expect(none.available, isFalse);
      expect(none.names(), isEmpty);
    },
  );

  test('output redactor replaces every injected value, longest first', () {
    final redactor = SecretOutputRedactor({
      'DEMO_A': 'dummy-abc',
      'DEMO_B': 'dummy-abcdef',
    });
    expect(
      redactor.redact('x dummy-abcdef y dummy-abc z'),
      'x [REDACTED:DEMO_B] y [REDACTED:DEMO_A] z',
    );
    expect(const SecretOutputRedactor.none().redact('dummy-abc'), 'dummy-abc');
  });

  test('one-shot redaction still replaces values inside earlier markers', () {
    final redactor = SecretOutputRedactor({
      'FAKE_LABEL': 'fake-long-value',
      'OTHER': 'FAKE_LABEL',
    });
    expect(redactor.redact('fake-long-value'), '[REDACTED:[REDACTED:OTHER]]');
    expect(redactor.stream().add('fake-long-value'), '[REDACTED]');
  });

  test('streamed output never shows part of a value, at any split', () {
    final redactor = SecretOutputRedactor({
      'SHORT': 'fake-twin',
      'LONG': 'fake-twin-longer',
      // Overlaps the end of LONG.
      'NEXT': 'longer-fake-next',
      'LOOP': 'zqzq',
      'UNICODE': 'fake-🔒-value',
    });
    const cases = {
      'a fake-twin-longer b fake-twin c':
          'a [REDACTED:LONG] b [REDACTED:SHORT] c',
      'fake-twin-longer-fake-next.': '[REDACTED:LONG][REDACTED:NEXT].',
      'zqzqzq.': '[REDACTED:LOOP][REDACTED:LOOP].',
      // No value: unchanged, including a partial one at the end.
      'é 🐈 fake-twiX zqz fake-tw': 'é 🐈 fake-twiX zqz fake-tw',
      '🐈 fake-🔒-value.': '🐈 [REDACTED:UNICODE].',
    };
    for (final MapEntry(key: input, value: expected) in cases.entries) {
      for (var cut = 0; cut <= input.length; cut++) {
        final stream = redactor.stream();
        final first = stream.add(input.substring(0, cut));
        expect(expected, startsWith(first), reason: '$input @$cut');
        expect(
          first + stream.add(input.substring(cut)) + stream.close(),
          expected,
          reason: '$input @$cut',
        );
      }
      final stream = redactor.stream();
      final byUnit = [for (final unit in input.split('')) stream.add(unit)];
      expect(byUnit.join() + stream.close(), expected, reason: input);
    }
  });

  test('a long repeating prefix stays pending in one-unit pieces', () {
    final prefix = 'x' * (UserSecretVault.maxValueLength - 1);
    final stream = SecretOutputRedactor({'LONG': '${prefix}z'}).stream();
    for (var i = 0; i < prefix.length; i++) {
      expect(stream.add('x'), isEmpty);
    }
    expect(stream.add('x'), 'x');
    expect(stream.add('z'), '[REDACTED:LONG]');
    expect(stream.close(), isEmpty);
  });

  test('streamed output holds back only a possible beginning of a value', () {
    final stream = SecretOutputRedactor({'DEMO': 'fake-value'}).stream();
    expect(stream.add('line one\nfake-va'), 'line one\n');
    expect(stream.add('nish\n'), 'fake-vanish\n');
    expect(stream.close(), isEmpty);
  });
}
