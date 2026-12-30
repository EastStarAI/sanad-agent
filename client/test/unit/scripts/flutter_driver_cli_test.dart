import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/driver/ui_type_census.dart';

import '../../../../scripts/flutter_driver_cli/cli_runner.dart';
import '../../../../scripts/flutter_driver_cli/flutter_vm_controller.dart';
import '../../../../scripts/flutter_driver_cli/models.dart';
import '../../../../scripts/flutter_driver_cli/tree_state.dart';

void main() {
  group('Flutter VM driver CLI', () {
    test('help does not require a running client', () async {
      expect(await CliRunner(const ['--help']).run(), 0);
    });

    test('attach rejects a missing --path before connecting', () async {
      expect(
        await CliRunner(const ['attach', '--vm-url', 'http://127.0.0.1:1/']).run(),
        1,
      );
    });

    test('attach rejects a dangling --path before connecting', () async {
      expect(
        await CliRunner(const [
          'attach',
          '--path',
          '/tmp/a.png',
          '--path',
          '--vm-url',
          'http://127.0.0.1:1/',
        ]).run(),
        1,
      );
    });

    test(
      'attach consumes flag-shaped path values and preserves whitespace',
      () async {
      final fakeService = await _FakeVmService.start(
        extensionName: 'ext.sanad_client.attach',
        extensionResult: const {
          'status': 'ok',
          'requested': 2,
          'admitted': 2,
          'already_present': 0,
          'path_tokens': 0,
          'names': ['--help', ' spaced name.png'],
        },
      );
      final output = <String>[];
      try {
        final code = await runZoned(
          () => CliRunner([
            'attach',
            '--path',
            '--help',
            '--path',
            ' spaced name.png ',
            '--no-verify',
            '--json',
            '--vm-url',
            fakeService.httpUrl,
          ]).run(),
          zoneSpecification: ZoneSpecification(
            print: (self, parent, zone, line) => output.add(line),
          ),
        );
        expect(code, 0);
        final payload = json.decode(output.single) as Map<String, dynamic>;
        expect((payload['data'] as Map<String, dynamic>)['admitted'], 2);
          final paths = json.decode(
            fakeService.extensionCalls.single['paths'] as String,
          ) as List<dynamic>;
        expect(paths, hasLength(2));
        expect(paths[0], endsWith('${Platform.pathSeparator}--help'));
          expect(
            paths[1],
            endsWith('${Platform.pathSeparator} spaced name.png '),
          );
      } finally {
        await fakeService.close();
      }
      },
    );

    test('attach verification fails before dispatch when the baseline is unavailable', () async {
      final fakeService = await _FakeVmService.start(
        extensionName: 'ext.sanad_client.attach',
        advertiseExtension: false,
        extensionResult: const {'status': 'ok', 'admitted': 1},
      );
      final output = <String>[];
      try {
        final code = await runZoned(
          () => CliRunner([
            'attach',
            '--path',
            '/tmp/a.png',
            '--json',
            '--vm-url',
            fakeService.httpUrl,
          ]).run(),
          zoneSpecification: ZoneSpecification(
            print: (self, parent, zone, line) => output.add(line),
          ),
        );
        expect(code, 1);
        expect(fakeService.extensionCalls, isEmpty);
        final payload = json.decode(output.single) as Map<String, dynamic>;
        expect(payload['success'], isFalse);
        expect(
          (payload['data'] as Map<String, dynamic>)['dispatched'],
          isFalse,
        );
        expect(payload['message'], contains('not dispatched'));
      } finally {
        await fakeService.close();
      }
    });

    test(
      'attach reports dispatch as unknown when the sent RPC times out',
      () async {
      final fakeService = await _FakeVmService.start(
        extensionName: 'ext.sanad_client.attach',
        hangExtension: true,
      );
      final output = <String>[];
      try {
        final code = await runZoned(
          () => CliRunner([
            'attach',
            '--path',
            '/tmp/a.png',
            '--timeout',
            '1',
            '--no-verify',
            '--json',
            '--vm-url',
            fakeService.httpUrl,
          ]).run(),
          zoneSpecification: ZoneSpecification(
            print: (self, parent, zone, line) => output.add(line),
          ),
        );
        expect(code, 1);
        expect(fakeService.extensionCalls, hasLength(1));
        final payload = json.decode(output.single) as Map<String, dynamic>;
        expect(payload['success'], isFalse);
        expect(payload['message'], contains('was sent'));
        expect(payload['message'], contains('do not retry blindly'));
        final data = payload['data'] as Map<String, dynamic>;
        expect(data['dispatched'], 'unknown');
        expect(data['rpc_sent'], isTrue);
        expect(data['phase'], 'rpc');
      } finally {
        await fakeService.close();
      }
      },
    );

    test(
      'attach keeps the structured extension error payload in data',
      () async {
      final fakeService = await _FakeVmService.start(
        extensionName: 'ext.sanad_client.attach',
        extensionError: 'too_large',
      );
      final output = <String>[];
      try {
        final code = await runZoned(
          () => CliRunner([
            'attach',
            '--path',
            '/tmp/a.png',
            '--no-verify',
            '--json',
            '--vm-url',
            fakeService.httpUrl,
          ]).run(),
          zoneSpecification: ZoneSpecification(
            print: (self, parent, zone, line) => output.add(line),
          ),
        );
        expect(code, 1);
        final payload = json.decode(output.single) as Map<String, dynamic>;
        expect(payload['success'], isFalse);
        expect(payload['message'], contains('too_large'));
        final data = payload['data'] as Map<String, dynamic>;
        expect(data['error'], 'too_large');
      } finally {
        await fakeService.close();
      }
      },
    );

    test(
      'attach reports a dispatched no-change failure when observation stalls',
      () async {
      final fakeService = await _FakeVmService.start(
        extensionName: 'ext.sanad_client.attach',
        extensionResult: const {
          'status': 'ok',
          'requested': 1,
          'admitted': 1,
          'already_present': 0,
          'path_tokens': 0,
          'names': ['a.png'],
        },
        extraExtensions: const {
          'ext.sanad_client.inspect_ui': {'elements': []},
        },
      );
      final output = <String>[];
      try {
        final code = await runZoned(
          () => CliRunner([
            'attach',
            '--path',
            '/tmp/a.png',
            '--verify-timeout',
            '120',
            '--json',
            '--vm-url',
            fakeService.httpUrl,
          ]).run(),
          zoneSpecification: ZoneSpecification(
            print: (self, parent, zone, line) => output.add(line),
          ),
        );
        expect(code, 1);
        expect(fakeService.extensionCalls, hasLength(1));
        final payload = json.decode(output.single) as Map<String, dynamic>;
        expect(payload['success'], isFalse);
        expect(payload['message'], contains('was dispatched'));
        expect(payload['verification'], 'none');
      } finally {
        await fakeService.close();
      }
      },
    );

    test(
      'attach forwards every --path as a JSON list to the extension',
      () async {
      final fakeService = await _FakeVmService.start(
        extensionName: 'ext.sanad_client.attach',
        extensionResult: const {
          'status': 'ok',
          'requested': 2,
          'admitted': 2,
          'already_present': 0,
          'path_tokens': 0,
          'names': ['a.png', 'b.png'],
        },
      );
      final output = <String>[];
      try {
        final code = await runZoned(
          () => CliRunner([
            'attach',
            '--path',
            '/tmp/a.png',
            '--path',
            '/tmp/b.png',
            '--no-verify',
            '--json',
            '--vm-url',
            fakeService.httpUrl,
          ]).run(),
          zoneSpecification: ZoneSpecification(
            print: (self, parent, zone, line) => output.add(line),
          ),
        );
        expect(code, 0);
        final payload = json.decode(output.single) as Map<String, dynamic>;
        expect(payload['success'], isTrue);
        expect(payload['action'], 'attach');
        expect((payload['data'] as Map<String, dynamic>)['admitted'], 2);
        expect(payload['verification'], 'none');
        expect(fakeService.extensionCalls, hasLength(1));
        expect(
          json.decode(fakeService.extensionCalls.single['paths'] as String),
          ['/tmp/a.png', '/tmp/b.png'],
        );
        expect(
          fakeService.extensionCalls.single['isolateId'],
          'isolates/main',
        );
      } finally {
        await fakeService.close();
      }
      },
    );

    test('attach discovers the extension and exposes no OS input path', () {
      final controllerSource = File(
        '../scripts/flutter_driver_cli/flutter_vm_controller.dart',
      ).readAsStringSync();
      expect(
        controllerSource,
        contains("_discoverIsolateId('ext.sanad_client.attach')"),
      );
    });

    test(
      'enter-text rejects a selector value as implicit input text',
      () async {
      expect(
        await CliRunner(const ['enter-text', '--key', 'chat_input']).run(),
        1,
      );
      },
    );

    test('batch reports a missing recipe before connecting', () async {
      expect(
        await CliRunner(const ['batch', '--file', 'does-not-exist.json']).run(),
        1,
      );
    });

    test('batch message-body evidence is bounded and event-scoped', () {
      final controllerSource = File(
        '../scripts/flutter_driver_cli/flutter_vm_controller.dart',
      ).readAsStringSync();

      expect(controllerSource, contains("case 'message_bodies':"));
      expect(controllerSource, contains('const maxMessageBodies = 50;'));
      expect(controllerSource, contains("startsWith('user_message_body:')"));
      expect(
        controllerSource,
        contains("startsWith('assistant_message_body:')"),
      );
      expect(controllerSource, contains("'truncated':"));
    });

    test(
      'scroll rejects contradictory terminal targets before connecting',
      () async {
      expect(
        await CliRunner(const [
          'scroll',
          '--to',
          'bottom',
          '--until-visible',
          'target',
        ]).run(),
        1,
      );
      },
    );

    test('--json pre-flight failures stay one JSON document on stdout', () async {
      for (final args in <List<String>>[
        ['enter-text', '--json'],
        ['scroll', '--direction', 'sideways', '--json'],
        ['batch', '--file', 'missing-recipe.json', '--json'],
      ]) {
        final result = await _runCli(args);
        expect(result.code, 1, reason: args.join(' '));
        expect(result.lines, hasLength(1), reason: args.join(' '));
        final payload = json.decode(result.lines.single);
        expect(payload['status'], 'error', reason: args.join(' '));
        expect(payload['error'], isA<String>(), reason: args.join(' '));
      }
    });

    test(
      'scroll forwards signed offset deltas and horizontal directions',
      () async {
        final fake = await _FakeDriverVm.start(
          elements: [
            {'type': 'ListView', 'key': 'scroll_target'},
          ],
        );
        try {
          final forward = await _runCli([
            'scroll',
            '--key',
            'scroll_target',
            '--dy',
            '300',
            '--json',
            '--vm-url',
            fake.httpUrl,
          ]);
          expect(forward.code, 0);
          expect(fake.scrollRequests.last['dx'], '0.0');
          expect(fake.scrollRequests.last['dy'], '300.0');

          final right = await _runCli([
            'scroll',
            '--key',
            'scroll_target',
            '--direction',
            'right',
            '--json',
            '--vm-url',
            fake.httpUrl,
          ]);
          expect(right.code, 0);
          expect(fake.scrollRequests.last['dx'], '300.0');
          expect(fake.scrollRequests.last['dy'], '0.0');

          final left = await _runCli([
            'scroll',
            '--key',
            'scroll_target',
            '--direction',
            'left',
            '--json',
            '--vm-url',
            fake.httpUrl,
          ]);
          expect(left.code, 0);
          expect(fake.scrollRequests.last['dx'], '-300.0');
          expect(fake.scrollRequests.last['dy'], '0.0');

          final defaults = await _runCli([
            'scroll',
            '--key',
            'scroll_target',
            '--json',
            '--vm-url',
            fake.httpUrl,
          ]);
          expect(defaults.code, 0);
          expect(fake.scrollRequests.last['dy'], '300.0');
        } finally {
          await fake.close();
        }
      },
    );

    test('driver text entry preserves the operating system input channel', () {
      final driverSource = File('lib/driver_main.dart').readAsStringSync();
      final interactionSource = File('lib/driver/interaction_extensions.dart').readAsStringSync();
      final controllerSource = File(
        '../scripts/flutter_driver_cli/flutter_vm_controller.dart',
      ).readAsStringSync();

      expect(
        driverSource,
        contains(
          'enableFlutterDriverExtension(enableTextEntryEmulation: false)',
        ),
      );
      expect(
        interactionSource,
        contains("registerExtension('ext.sanad_client.enter_text'"),
      );
      expect(
        controllerSource,
        contains("_discoverIsolateId('ext.sanad_client.enter_text')"),
      );
    });

    test('explicit VM URL wins without platform process discovery', () async {
      expect(
        await FlutterVmController.resolveVmServiceUrl(
          explicitUrl: 'http://127.0.0.1:51000/token/',
        ),
        'http://127.0.0.1:51000/token/',
      );
    });

    test('tap rejects a hold outside the bound before connecting', () async {
      // The unreachable endpoint proves nothing was contacted: the value is
      // rejected locally instead of becoming a Client-side surprise.
      expect(
        await CliRunner(const [
          'tap',
          '--key',
          'dictation_mic_btn',
          '--hold-ms',
          '${maxTapHoldMs + 1}',
          '--vm-url',
          'http://127.0.0.1:1/',
        ]).run(),
        1,
      );
      expect(
        await CliRunner(const [
          'tap',
          '--key',
          'dictation_mic_btn',
          '--hold-ms',
          '-1',
          '--vm-url',
          'http://127.0.0.1:1/',
        ]).run(),
        1,
      );
      expect(
        await CliRunner(const [
          'tap',
          '--key',
          'dictation_mic_btn',
          '--hold-ms',
          'long',
          '--vm-url',
          'http://127.0.0.1:1/',
        ]).run(),
        1,
      );
    });

    test('ext refuses a non-sanad extension before connecting', () async {
      for (final name in <String>[
        'ext.flutter.reassemble',
        'ext.sanad_client',
        'ext.sanad_client.',
        'reassemble',
      ]) {
        expect(
          await CliRunner([
            'ext',
            '--name',
            name,
            '--vm-url',
            'http://127.0.0.1:1/',
          ]).run(),
          1,
          reason: '$name must be refused',
        );
      }
      expect(
        await CliRunner(const ['ext', '--vm-url', 'http://127.0.0.1:1/']).run(),
        1,
      );
    });

    test('ext refuses malformed arguments before connecting', () async {
      for (final raw in <String>[
        'not-json',
        '[]',
        '{"nested":{"a":1}}',
        '{"list":[1,2]}',
        '{"": "empty-key"}',
      ]) {
        expect(
          await CliRunner([
            'ext',
            '--name',
            'ext.sanad_client.inspect_ui',
            '--args',
            raw,
            '--vm-url',
            'http://127.0.0.1:1/',
          ]).run(),
          1,
          reason: '$raw must be refused',
        );
      }
    });

    test('extension name validation accepts the allowlisted shape', () {
      expect(validateSanadExtensionName('ext.sanad_client.inspect_ui'), isNull);
      expect(
        validateSanadExtensionName('ext.sanad_client.dictation_control'),
        isNull,
      );
      expect(validateSanadExtensionName(null), isNotNull);
      expect(validateSanadExtensionName('ext.flutter.screenshot'), isNotNull);
      expect(
        validateSanadExtensionName('ext.sanad_client.inspect-ui'),
        isNotNull,
      );
    });

    test('extension arguments flatten scalars and drop nulls', () {
      final parsed = parseExtensionArguments(
        '{"onlyWithKeys":true,"limit":5,"text":"a b","empty":null}',
      );
      expect(parsed.error, isNull);
      expect(parsed.arguments, {
        'onlyWithKeys': 'true',
        'limit': '5',
        'text': 'a b',
      });
      expect(parseExtensionArguments(null).arguments, isEmpty);
    });

    test(
      'auth-url selects the isolate that advertises the extension',
      () async {
      const expectedUrl = 'https://portal.example.test/authorize?id=active';
      final fakeService = await _FakeVmService.start(
        extensionResult: const {'status': 'ok', 'auth_url': expectedUrl},
      );
      final controller = await FlutterVmController.connect(
        explicitUrl: fakeService.httpUrl,
        connectDriver: false,
      );
      try {
        expect(await controller.authUrl(), expectedUrl);
        expect(fakeService.authUrlIsolateIds, ['isolates/main']);
      } finally {
        await controller.close();
        await fakeService.close();
      }
      },
    );

    test('auth-url fails when the selected VM is not driver-enabled', () async {
      final fakeService = await _FakeVmService.start(advertiseExtension: false);
      final controller = await FlutterVmController.connect(
        explicitUrl: fakeService.httpUrl,
        connectDriver: false,
      );
      try {
        await expectLater(
          controller.authUrl(),
          throwsA(
            predicate<Object>(
              (error) => error.toString().contains(
                'No Flutter isolate exposes ext.sanad_client.auth_url',
              ),
            ),
          ),
        );
      } finally {
        await controller.close();
        await fakeService.close();
      }
    });

    test(
      'auth-url fails when the selected client has no active challenge',
      () async {
      final fakeService = await _FakeVmService.start(
        extensionError: 'No active authentication challenge',
      );
      final controller = await FlutterVmController.connect(
        explicitUrl: fakeService.httpUrl,
        connectDriver: false,
      );
      try {
        await expectLater(
          controller.authUrl(),
          throwsA(
            predicate<Object>(
              (error) => error.toString().contains(
                'No active authentication challenge',
              ),
            ),
          ),
        );
      } finally {
        await controller.close();
        await fakeService.close();
      }
      },
    );

    test('auth-url rejects a non-HTTP URL without echoing it', () async {
      final fakeService = await _FakeVmService.start(
        extensionResult: const {
          'status': 'ok',
          'auth_url': 'file:///private/auth-attempt',
        },
      );
      final controller = await FlutterVmController.connect(
        explicitUrl: fakeService.httpUrl,
        connectDriver: false,
      );
      try {
        await expectLater(
          controller.authUrl(),
          throwsA(
            predicate<Object>(
              (error) =>
                  error.toString() == 'The client returned an invalid authentication URL.' &&
                  !error.toString().contains('private/auth-attempt'),
            ),
          ),
        );
      } finally {
        await controller.close();
        await fakeService.close();
      }
    });

    test('auth-url command prints only the active URL in human mode', () async {
      const expectedUrl = 'https://portal.example.test/authorize?id=current';
      final fakeService = await _FakeVmService.start(
        extensionResult: const {'status': 'ok', 'auth_url': expectedUrl},
      );
      final output = <String>[];
      try {
        final code = await runZoned(
          () => CliRunner(['auth-url', '--vm-url', fakeService.httpUrl]).run(),
          zoneSpecification: ZoneSpecification(
            print: (self, parent, zone, line) => output.add(line),
          ),
        );
        expect(code, 0);
        expect(output, [expectedUrl]);
      } finally {
        await fakeService.close();
      }
    });

    test('auth-url JSON mode emits one parseable value', () async {
      const expectedUrl = 'https://portal.example.test/authorize?id=json';
      final fakeService = await _FakeVmService.start(
        extensionResult: const {'status': 'ok', 'auth_url': expectedUrl},
      );
      final output = <String>[];
      try {
        final code = await runZoned(
          () => CliRunner(['auth-url', '--json', '--vm-url', fakeService.httpUrl]).run(),
          zoneSpecification: ZoneSpecification(
            print: (self, parent, zone, line) => output.add(line),
          ),
        );
        expect(code, 0);
        expect(output, hasLength(1));
        expect(json.decode(output.single), {
          'status': 'ok',
          'auth_url': expectedUrl,
        });
      } finally {
        await fakeService.close();
      }
    });

    test('driver suppresses Flutter autogenerated text keys', () {
      final filtersSource = File(
        'lib/driver/driver_widget_filters.dart',
      ).readAsStringSync();
      expect(filtersSource, contains("trimmed.startsWith('[#')"));
    });

    test('driver does not skip layout noise widgets if explicitly keyed', () {
      final inspectSource = File('lib/driver/inspect_ui_extension.dart').readAsStringSync();
      expect(
        inspectSource,
        contains('// Skip layout noise widgets unless explicitly keyed'),
      );
      expect(
        inspectSource,
        contains(
          'final rawKey = key is ValueKey ? key.value.toString() : key?.toString();',
        ),
      );
    });

    test('driver authentication URL stays outside UI snapshots', () {
      final driverSource = File('lib/driver_main.dart').readAsStringSync();
      final inspectSource = File('lib/driver/inspect_ui_extension.dart').readAsStringSync();
      expect(
        driverSource,
        contains("registerExtension('ext.sanad_client.auth_url'"),
      );
      expect(inspectSource, isNot(contains('auth_url')));
    });
  });

  group('Flutter VM driver actions', () {
    late Directory tempDir;
    late UiTreeGenerationStore generationStore;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('sanad-dev-ui-driver');
      generationStore = UiTreeGenerationStore(File('${tempDir.path}/gen'));
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test(
      'snapshot reports a monotonic generation across invocations',
      () async {
      final fake = await _FakeDriverVm.start();
      try {
          final first = await _runCli([
            'snapshot',
            '--json',
            '--vm-url',
            fake.httpUrl,
          ], store: generationStore);
          final second = await _runCli([
            'snapshot',
            '--json',
            '--vm-url',
            fake.httpUrl,
          ], store: generationStore);

        expect(first.code, 0);
        expect(second.code, 0);
        final firstJson = json.decode(first.lines.single);
        final secondJson = json.decode(second.lines.single);
          expect(
            secondJson['generation'],
            greaterThan(firstJson['generation']),
          );
        expect(firstJson['fresh'], isFalse);
        expect(firstJson['signature'], isA<String>());
      } finally {
        await fake.close();
      }
      },
    );

    test('snapshot --fresh returns a settled tree and flags it', () async {
      final fake = await _FakeDriverVm.start();
      try {
        final result = await _runCli([
          'snapshot',
          '--json',
          '--fresh',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['fresh'], isTrue);
        expect(fake.inspectCalls, greaterThan(1));
      } finally {
        await fake.close();
      }
    });

    test('snapshot --fresh reports an unsettled tree', () async {
      final fake = await _FakeDriverVm.start(mutateOnInspect: true);
      try {
        final result = await _runCli([
          'snapshot',
          '--json',
          '--fresh',
          '--timeout',
          '1',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['fresh'], isTrue);
        expect(payload['settled'], isFalse);
      } finally {
        await fake.close();
      }
    });

    test('snapshot bounds long text unless --full-text is passed', () async {
      final longText = 'm' * (maxSnapshotTextLength + 50);
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'assistant_message_body:1', 'text': longText},
        ],
      );
      try {
        final shortened = await _runCli([
          'snapshot',
          '--only-keys',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);
        expect(shortened.code, 0);
        final line = shortened.lines.firstWhere(
          (value) => value.contains('assistant_message_body:1'),
        );
        expect(line, isNot(contains(longText)));
        expect(line, contains('(+50 chars; --full-text for the full value)'));

        final full = await _runCli([
          'snapshot',
          '--only-keys',
          '--full-text',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);
        expect(full.lines.join('\n'), contains(longText));

        // Machine JSON is the consumer that can handle the whole value.
        final machine = await _runCli([
          'snapshot',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);
        expect(machine.lines.single, contains(longText));
      } finally {
        await fake.close();
      }
    });

    test(
      'only a cold artifact call reports the compile cost as build_ms',
      () async {
        final fake = await _FakeDriverVm.start();
        try {
          final warm = await _runCli([
          'snapshot',
          '--json',
          '--vm-url',
          fake.httpUrl,
          ], store: generationStore);
          final cold = await _runCli(
            ['snapshot', '--json', '--vm-url', fake.httpUrl],
            store: generationStore,
            buildMs: 2299,
          );

        // A cached artifact has nothing to report, so the field stays absent
        // rather than being charged to every call.
          expect(
            json.decode(warm.lines.single).containsKey('build_ms'),
            isFalse,
          );
        expect(json.decode(cold.lines.single)['build_ms'], 2299);
      } finally {
        await fake.close();
      }
      },
    );

    test('generation store follows the resolved endpoint', () async {
      final fake = await _FakeDriverVm.start();
      try {
        final first = await _runCli([
          'snapshot',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], generationRoot: tempDir);
        final second = await _runCli([
          'snapshot',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], generationRoot: tempDir);

        expect(first.code, 0);
        expect(second.code, 0);
        final files = tempDir
            .listSync()
            .whereType<File>()
            .map((file) => file.uri.pathSegments.last)
            .where((name) => name.endsWith('.generation'))
            .toList();
        expect(files, ['127.0.0.1-${fake.port}.generation']);
        expect(
          json.decode(second.lines.single)['generation'],
          greaterThan(json.decode(first.lines.single)['generation']),
        );
      } finally {
        await fake.close();
      }
    });

    test('wait-for --key returns ok with the elapsed wait time', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'send_message_btn', 'text': 'Send'},
        ],
      );
      try {
        final result = await _runCli([
          'wait-for',
          '--key',
          'send_message_btn',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isTrue);
        expect(payload['verified'], isTrue);
        expect(payload['verification'], 'present');
        expect(payload['data']['waited_ms'], isA<int>());
        expect(payload['duration_ms'], isA<int>());
      } finally {
        await fake.close();
      }
    });

    test('wait-for retries until a late element appears', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'text': 'Idle'},
        ],
        appearAfterInspectCalls: 2,
        appearElement: {'type': 'Text', 'key': 'ready_banner'},
      );
      try {
        final result = await _runCli([
          'wait-for',
          '--key',
          'ready_banner',
          '--timeout',
          '5',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        expect(
          json.decode(result.lines.single)['data']['waited_ms'],
          greaterThan(0),
        );
      } finally {
        await fake.close();
      }
    });

    test('wait-for --absent fails closed on a persistent element', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'stuck_banner'},
        ],
      );
      try {
        final result = await _runCli([
          'wait-for',
          '--key',
          'stuck_banner',
          '--absent',
          '--timeout',
          '1',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isFalse);
        expect(payload['data']['waited_ms'], greaterThanOrEqualTo(1000));
        // The failure states what was observed instead of reporting a timeout.
        expect(payload['message'], isNot(contains('Timed out')));
        expect(payload['message'], contains('stuck_banner is still present'));
        expect(payload['message'], contains('absence not observed'));
        expect(payload['data']['probes'], greaterThan(1));
      } finally {
        await fake.close();
      }
    });

    test('wait-for --type --absent uses the rendered type census', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'idle_label'},
        ],
        typeCensusTypes: ['Column', 'Text', 'InkWell'],
      );
      try {
        final result = await _runCli([
          'wait-for',
          '--type',
          'CircularProgressIndicator',
          '--absent',
          '--timeout',
          '2',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isTrue);
        expect(payload['verified'], isTrue);
        expect(payload['verification'], 'absent');
        expect(payload['data']['evidence'], 'type_census');
      } finally {
        await fake.close();
      }
    });

    test('wait-for --type --absent fails when only the census sees the type',
        () async {
      // CircularProgressIndicator carries no key, text, or interaction, so the
      // inspected tree omits it; treating it as absent would be a false pass.
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'idle_label'},
        ],
        typeCensusTypes: ['Column', 'CircularProgressIndicator', 'Text'],
      );
      try {
        final result = await _runCli([
          'wait-for',
          '--type',
          'CircularProgressIndicator',
          '--absent',
          '--timeout',
          '1',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isFalse);
        // The message must name the evidence, never report a bare timeout.
        expect(payload['message'], isNot(contains('Timed out')));
        expect(
          payload['message'],
          contains('is still rendered (proven by the rendered type census)'),
        );
        expect(payload['message'], contains('absence not observed'));
        expect(payload['message'], contains('--no-wait'));
        expect(payload['verified'], isFalse);
        expect(payload['verification'], 'type_census');
        expect(payload['data']['evidence'], 'type_census');
        expect(payload['data']['still_rendered'], isTrue);
        expect(payload['data']['waited_ms'], greaterThanOrEqualTo(1000));
      } finally {
        await fake.close();
      }
    });

    test('wait-for --type --absent keeps polling until the type disappears',
        () async {
      // A rendered spinner is not a verdict: it can finish. The poll must keep
      // going and then report the absence it actually observed.
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'idle_label'},
        ],
        typeCensusSequence: const [
          ['Column', 'CircularProgressIndicator', 'Text'],
          ['Column', 'CircularProgressIndicator', 'Text'],
          ['Column', 'Text'],
        ],
      );
      try {
        final result = await _runCli([
          'wait-for',
          '--type',
          'CircularProgressIndicator',
          '--absent',
          '--timeout',
          '5',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isTrue);
        expect(payload['verified'], isTrue);
        expect(payload['verification'], 'absent');
        expect(payload['data']['evidence'], 'type_census');
        expect(fake.typeCensusCalls, greaterThanOrEqualTo(3));
      } finally {
        await fake.close();
      }
    });

    test(
      'wait-for --type --absent --no-wait judges the first census',
        () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'idle_label'},
        ],
        typeCensusTypes: ['Column', 'CircularProgressIndicator', 'Text'],
      );
      try {
        final started = DateTime.now();
        final result = await _runCli([
          'wait-for',
          '--type',
          'CircularProgressIndicator',
          '--absent',
          '--no-wait',
          '--timeout',
          '30',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        expect(payload['verified'], isFalse);
        expect(payload['verification'], 'type_census');
        expect(payload['data']['still_rendered'], isTrue);
        expect(payload['data']['waited_ms'], lessThan(5000));
          expect(payload['message'], contains('a single check'));
        expect(payload['message'], contains('absence not observed'));
        expect(DateTime.now().difference(started).inSeconds, lessThan(6));
        expect(fake.typeCensusCalls, 1);
      } finally {
        await fake.close();
      }
      },
    );

    test(
      'wait-for --type fails fast for a rendered but uninspected type',
        () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'idle_label'},
        ],
        typeCensusTypes: ['CircularProgressIndicator', 'Text'],
      );
      try {
        final started = DateTime.now();
        final result = await _runCli([
          'wait-for',
          '--type',
          'CircularProgressIndicator',
          '--timeout',
          '30',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        expect(payload['message'], contains('is not inspected'));
        expect(payload['message'], isNot(contains('Timed out')));
        expect(payload['verified'], isFalse);
        expect(payload['verification'], 'type_census');
        expect(payload['data']['evidence'], 'type_census');
        expect(payload['data']['still_rendered'], isTrue);
        expect(DateTime.now().difference(started).inSeconds, lessThan(5));
      } finally {
        await fake.close();
      }
      },
    );

    test(
      'wait-for --type --absent never passes on a truncated census',
        () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'idle_label'},
        ],
        typeCensusTypes: ['Column', 'Text'],
        typeCensusTruncated: true,
        typeCensusVisitedElements: 20000,
      );
      try {
        final result = await _runCli([
          'wait-for',
          '--type',
          'CircularProgressIndicator',
          '--absent',
          '--timeout',
          '2',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        // Truncation is a census fact, not a slow-Client timeout: waiting
        // longer would never make the walk complete.
        expect(payload['message'], contains('type census truncated'));
        expect(payload['message'], contains('20000-element bound'));
        expect(payload['message'], isNot(contains('Timed out')));
        expect(payload['data']['census_truncated'], isTrue);
        expect(payload['data']['census_visited_elements'], 20000);
      } finally {
        await fake.close();
      }
      },
    );

    test('type census bounds the element walk, never the distinct types', () {
      // A real Client legitimately renders hundreds of distinct widget types.
      // A cap on the distinct type set would mark every such tree truncated and
      // make every absence claim unprovable, so the bound belongs on the walk.
      final root = _CensusNode(
        'Root',
        List.generate(499, (index) => _CensusNode('WidgetType$index')),
      );

      final census = boundedRenderedTypeCensus<_CensusNode>(
        root: root,
        label: (node) => node.label,
        children: (node) => node.children,
      );

      expect(census.types, hasLength(500));
      expect(census.visitedElements, 500);
      expect(census.truncated, isFalse);
    });

    test('type census truncates when the element walk exceeds its bound', () {
      final root = _CensusNode(
        'Root',
        List.generate(20, (index) => _CensusNode('WidgetType$index')),
      );

      final census = boundedRenderedTypeCensus<_CensusNode>(
        root: root,
        label: (node) => node.label,
        children: (node) => node.children,
        maxElements: 5,
      );

      expect(census.visitedElements, 5);
      expect(census.types.length, lessThanOrEqualTo(5));
      expect(census.truncated, isTrue);
    });

    test('type census de-duplicates repeated rendered types', () {
      final root = _CensusNode(
        'Root',
        List.generate(40, (_) => _CensusNode('Text')),
      );

      final census = boundedRenderedTypeCensus<_CensusNode>(
        root: root,
        label: (node) => node.label,
        children: (node) => node.children,
      );

      expect(census.types, ['Root', 'Text']);
      expect(census.visitedElements, 41);
      expect(census.truncated, isFalse);
    });

    test(
      'scroll --until-visible fails fast for an unreachable target',
      () async {
        final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'visible_row'},
        ],
      );
      try {
        final started = DateTime.now();
        final result = await _runCli([
          'scroll',
          '--until-visible',
          'offscreen_row',
          '--timeout',
          '30',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        expect(
          json.decode(result.lines.single)['message'],
          contains('target offstage/not found; navigate first'),
        );
        expect(DateTime.now().difference(started).inSeconds, lessThan(5));
      } finally {
        await fake.close();
      }
      },
    );

    test(
      'scroll --until-visible succeeds when the target is already visible',
        () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {
            'type': 'Text',
            'key': 'visible_row',
            'bounds': {'x': 0, 'y': 10, 'width': 20, 'height': 10},
          },
        ],
      );
      try {
        final result = await _runCli([
          'scroll',
          '--until-visible',
          'visible_row',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isTrue);
        expect(payload['data']['attempts'], 0);
        expect(fake.scrollCalls, 0);
      } finally {
        await fake.close();
      }
      },
    );

    test(
      'ext prints the extension payload and forwards flattened arguments',
        () async {
      final fakeService = await _FakeVmService.start(
        extensionName: 'ext.sanad_client.inspect_ui',
        extensionResult: const {
          'status': 'ok',
          'count': 1,
          'elements': [
            {'type': 'Text', 'key': 'only_row'},
          ],
        },
      );
      try {
        final result = await _runCli([
          'ext',
          '--name',
          'ext.sanad_client.inspect_ui',
          '--args',
          '{"onlyWithKeys":"true","interactive":true}',
          '--vm-url',
          fakeService.httpUrl,
        ]);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['status'], 'ok');
        expect(payload['extension'], 'ext.sanad_client.inspect_ui');
        expect(payload['result']['count'], 1);

        // The extension runs on the isolate that advertises it, and receives
        // its arguments as the flat string map the Client extensions read.
        final call = fakeService.extensionCalls.single;
        expect(call['isolateId'], 'isolates/main');
        expect(call['onlyWithKeys'], 'true');
        expect(call['interactive'], 'true');
      } finally {
        await fakeService.close();
      }
      },
    );

    test('ext reports a client rejection as error JSON', () async {
      final fakeService = await _FakeVmService.start(
        extensionName: 'ext.sanad_client.inspect_ui',
        extensionError: 'UI inspection is disabled for this Client',
      );
      try {
        final result = await _runCli([
          'ext',
          '--name',
          'ext.sanad_client.inspect_ui',
          '--vm-url',
          fakeService.httpUrl,
        ]);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        expect(payload['status'], 'error');
        expect(payload['extension'], 'ext.sanad_client.inspect_ui');
        expect(payload['error'], contains('UI inspection is disabled'));
      } finally {
        await fakeService.close();
      }
    });

    test('tap forwards a bounded long press to the client', () async {
      final fake = await _FakeDriverVm.start();
      try {
        final result = await _runCli([
          'tap',
          '--key',
          'send_message_btn',
          '--hold-ms',
          '800',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        expect(fake.tapCalls.single['hold_ms'], '800');
      } finally {
        await fake.close();
      }
    });

    test('a batch tap step forwards hold_ms', () async {
      final fake = await _FakeDriverVm.start(
        mutateOnTapKey: 'send_message_btn',
        tapAdds: {'type': 'Text', 'key': 'sent_marker', 'text': 'sent'},
      );
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          '[{"action":"tap","key":"send_message_btn","hold_ms":900}]',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        expect(fake.tapCalls.single['hold_ms'], '900');
      } finally {
        await fake.close();
      }
    });

    test('a batch press_key step forwards its modifiers', () async {
      final fake = await _FakeDriverVm.start();
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          '[{"action":"press_key","key":"enter","modifiers":["meta","shift"]}]',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final call = fake.pressKeyCalls.single;
        expect(call['key'], 'enter');
        expect(call['meta'], 'true');
        expect(call['shift'], 'true');
      } finally {
        await fake.close();
      }
    });

    test('a batch rejects an unknown modifier before dispatching a key', () async {
      final fake = await _FakeDriverVm.start();
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          '[{"action":"press_key","key":"enter","modifiers":["hyper"]}]',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        expect(result.lines.join('\n'), contains('Unknown modifier: hyper'));
        expect(fake.pressKeyCalls, isEmpty);
      } finally {
        await fake.close();
      }
    });

    test('an obscured tap names the blocker and dispatches nothing', () async {
      final fake = await _FakeDriverVm.start(
        tapResult: const {
          'status': 'obscured',
          'obscured': true,
          'resolved_at': {'x': 40, 'y': 60},
          'blocker_key': 'settings_overlay',
          'blocker': {
            'type': 'ColoredBox',
            'bounds': {'x': 0, 'y': 0, 'width': 800, 'height': 600},
          },
        },
      );
      try {
        final result = await _runCli([
          'tap',
          '--key',
          'dictation_mic_btn',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        // The action did not happen, so it must not exit successfully.
        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isFalse);
        expect(payload['verified'], isFalse);
        expect(payload['verification'], 'obscured');
        expect(payload['key'], 'dictation_mic_btn');
        expect(payload['message'], contains('settings_overlay'));
        expect(payload['message'], contains('no pointer event was dispatched'));
        // The blocker evidence is passed through for the caller to inspect.
        expect(payload['data']['blocker_key'], 'settings_overlay');
      } finally {
        await fake.close();
      }
    });

    test(
      'tap reports the resolved key, coordinates, and verification',
      () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'send_message_btn', 'text': 'Send'},
        ],
        mutateOnTapKey: 'send_message_btn',
        tapAdds: {'type': 'Text', 'key': 'pending_banner'},
      );
      try {
        final result = await _runCli([
          'tap',
          '--key',
          'send_message_btn',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isTrue);
        expect(payload['key'], 'send_message_btn');
        expect(payload['x'], 12);
        expect(payload['y'], 34);
        expect(payload['verified'], isTrue);
        expect(payload['verification'], 'tree');
        expect(payload['generation'], isA<int>());
        expect(payload['duration_ms'], isA<int>());
      } finally {
        await fake.close();
      }
      },
    );

    test('plain tap reports no observable change without failing', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'noop_btn', 'text': 'Noop'},
        ],
      );
      try {
        final result = await _runCli([
          'tap',
          '--key',
          'noop_btn',
          '--verify-timeout',
          '150',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isTrue);
        expect(payload['verified'], isFalse);
        expect(payload['verification'], 'no_observable_change');
        expect(
          payload['message'],
          contains('tap dispatched; no observable change'),
        );
        expect(payload['message'], contains('do not retry blindly'));
      } finally {
        await fake.close();
      }
    });

    test('tap --verify fails when the tree does not change', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'noop_btn', 'text': 'Noop'},
        ],
      );
      try {
        final result = await _runCli([
          'tap',
          '--key',
          'noop_btn',
          '--verify',
          '--verify-timeout',
          '150',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isFalse);
        expect(payload['verified'], isFalse);
        // The same physical outcome as the plain tap: --verify changes the exit
        // status, never the evidence channel.
        expect(payload['verification'], 'no_observable_change');
        expect(
          payload['message'],
          contains('tap dispatched; no observable change'),
        );
        expect(payload['message'], contains('--expect'));
      } finally {
        await fake.close();
      }
    });

    test('tap captures its baseline after the reveal scroll', () async {
      // The reveal step simulates the extension's auto-scroll: it moves the
      // target bounds. The tap itself changes nothing, so verification must
      // report no change instead of crediting the scroll to the tap.
      final fake = await _FakeDriverVm.start(
        elements: [
          {
            'type': 'InkWell',
            'key': 'scroll_row',
            'bounds': {'x': 0, 'y': 900, 'width': 100, 'height': 40},
          },
        ],
        revealScrollsTo: 0,
      );
      try {
        final result = await _runCli([
          'tap',
          '--key',
          'scroll_row',
          '--verify-timeout',
          '150',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['verified'], isFalse);
        expect(payload['verification'], 'no_observable_change');
        // Reveal must run before the baseline capture, which must precede tap.
        expect(fake.rpcOrder.take(3), ['reveal', 'inspect', 'tap']);
      } finally {
        await fake.close();
      }
    });

    test('tap on an older Client reports the auto-scroll caveat on success',
        () async {
      // A Client without the reveal extension still taps and verifies, but the
      // verified change may be an auto-scroll rather than the action, so the
      // success path must carry the same caveat the failure path carries.
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'send_message_btn'},
        ],
        mutateOnTapKey: 'send_message_btn',
        tapAdds: {'type': 'Text', 'key': 'assistant_message_body:e1'},
        revealAvailable: false,
      );
      try {
        final result = await _runCli([
          'tap',
          '--key',
          'send_message_btn',
          '--expect',
          'assistant_message_body:e1',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isTrue);
        expect(payload['verified'], isTrue);
        expect(payload['verification'], 'key');
        expect(payload['message'], contains('auto-scroll'));
        expect(fake.rpcOrder, isNot(contains('reveal')));
      } finally {
        await fake.close();
      }
    });

    test(
      'tap on a newer Client stays free of the auto-scroll caveat',
      () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'send_message_btn'},
        ],
        mutateOnTapKey: 'send_message_btn',
        tapAdds: {'type': 'Text', 'key': 'assistant_message_body:e1'},
      );
      try {
        final result = await _runCli([
          'tap',
          '--key',
          'send_message_btn',
          '--expect',
          'assistant_message_body:e1',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['verified'], isTrue);
        expect(payload['verification'], 'key');
        expect(payload['message'], isNot(contains('auto-scroll')));
      } finally {
        await fake.close();
      }
      },
    );

    test('tap --expect fails when the expected key never appears', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'noop_btn'},
        ],
      );
      try {
        final result = await _runCli([
          'tap',
          '--key',
          'noop_btn',
          '--expect',
          'pending_banner',
          '--verify-timeout',
          '150',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        expect(
          json.decode(result.lines.single)['message'],
          contains('expected pending_banner to be present'),
        );
      } finally {
        await fake.close();
      }
    });

    test('tap --expect passes when the expected key appears', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'send_message_btn'},
        ],
        mutateOnTapKey: 'send_message_btn',
        tapAdds: {'type': 'Text', 'key': 'pending_banner'},
      );
      try {
        final result = await _runCli([
          'tap',
          '--key',
          'send_message_btn',
          '--expect',
          'pending_banner',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['verified'], isTrue);
        expect(payload['verification'], 'key');
      } finally {
        await fake.close();
      }
    });

    test('tap --no-verify accepts a deliberate no-op', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'noop_btn'},
        ],
      );
      try {
        final result = await _runCli([
          'tap',
          '--key',
          'noop_btn',
          '--no-verify',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        // Both fields stay present and typed even when observation was skipped.
        expect(payload['verified'], isFalse);
        expect(payload['verification'], 'none');
      } finally {
        await fake.close();
      }
    });

    test(
      'enter-text verifies the rendered field value without echoing it',
        () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'TextField', 'key': 'chat_input', 'text': 'old'},
        ],
      );
      try {
        final result = await _runCli([
          'enter-text',
          '--key',
          'chat_input',
          '--text',
          'draft-message',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['verified'], isTrue);
        expect(payload['verification'], 'text');
        expect(result.lines.single, isNot(contains('draft-message')));
        expect(fake.enteredTexts, ['draft-message']);
      } finally {
        await fake.close();
      }
      },
    );

    test(
      'enter-text fails when an obscured field shows no observable effect',
        () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'TextField', 'key': 'password_input'},
        ],
        obscuredKeys: {'password_input'},
      );
      try {
        final result = await _runCli([
          'enter-text',
          '--key',
          'password_input',
          '--text',
          'secret-value',
          '--verify-timeout',
          '150',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isFalse);
        expect(payload['message'], contains('--no-verify'));
        expect(result.lines.single, isNot(contains('secret-value')));
      } finally {
        await fake.close();
      }
      },
    );

    test('enter-text verifies an obscured field by its tree change', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'TextField', 'key': 'password_input'},
        ],
        obscuredKeys: {'password_input'},
        enterTextAdds: {
          'password_input': {'type': 'Text', 'key': 'caps_lock_warning'},
        },
      );
      try {
        final result = await _runCli([
          'enter-text',
          '--key',
          'password_input',
          '--text',
          'secret-value',
          '--verify-timeout',
          '400',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isTrue);
        expect(payload['verified'], isTrue);
        expect(payload['verification'], 'tree');
        expect(result.lines.single, isNot(contains('secret-value')));
      } finally {
        await fake.close();
      }
    });

    test('enter-text --no-verify accepts an obscured field', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'TextField', 'key': 'password_input'},
        ],
        obscuredKeys: {'password_input'},
      );
      try {
        final result = await _runCli([
          'enter-text',
          '--key',
          'password_input',
          '--text',
          'secret-value',
          '--no-verify',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['verified'], isFalse);
        expect(payload['verification'], 'none');
      } finally {
        await fake.close();
      }
    });

    test('batch chains an action with a wait in one call', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'send_message_btn'},
        ],
        mutateOnTapKey: 'send_message_btn',
        tapAdds: {'type': 'Text', 'key': 'assistant_message_body:e1'},
      );
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
            {'action': 'tap', 'key': 'send_message_btn'},
            {
              'action': 'wait_for',
              'key': 'assistant_message_body:e1',
              'timeout': 5,
            },
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['total'], 2);
        expect(payload['passed'], 2);
        expect(payload['results'][1]['action'], 'wait_for');
        expect(payload['results'][1]['data']['waited_ms'], isA<int>());
        // Every step result keeps the typed contract, so a recipe consumer can
        // validate results without knowing which action produced them.
        for (final step in payload['results']) {
          expect(step['verified'], isA<bool>());
          expect(UiVerification.wireValues, contains(step['verification']));
        }
        expect(payload['results'][1]['verified'], isTrue);
        expect(payload['results'][1]['verification'], 'present');
      } finally {
        await fake.close();
      }
    });

    test(
      'batch wait_for can judge the first census instead of waiting',
        () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'idle_label'},
        ],
        typeCensusTypes: ['Column', 'CircularProgressIndicator', 'Text'],
      );
      try {
        final started = DateTime.now();
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
            {
              'action': 'wait_for',
              'type': 'CircularProgressIndicator',
              'absent': true,
              'no_wait': true,
              'timeout': 30,
            },
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        final step = payload['results'][0];
        expect(step['verified'], isFalse);
        expect(step['verification'], 'type_census');
        expect(step['data']['still_rendered'], isTrue);
        expect(DateTime.now().difference(started).inSeconds, lessThan(6));
      } finally {
        await fake.close();
      }
      },
    );
    test('batch persists each completed step to the report file', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'send_message_btn'},
        ],
        mutateOnTapKey: 'send_message_btn',
        tapAdds: {'type': 'Text', 'key': 'assistant_message_body:e1'},
      );
      final report = '${tempDir.path}/batch-report.json';
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
            {'action': 'tap', 'key': 'send_message_btn'},
            {
              'action': 'wait_for',
              'key': 'assistant_message_body:e1',
              'timeout': 5,
            },
          ]),
          '--report-file',
          report,
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(File(report).readAsStringSync());
        expect(payload['steps_total'], 2);
        expect(payload['completed'], 2);
        expect(payload['results'], hasLength(2));
      } finally {
        await fake.close();
      }
    });

    test(
      'batch stops at a failed step and keeps the completed evidence',
        () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'idle_label', 'text': 'Idle'},
        ],
      );
      final report = '${tempDir.path}/batch-report-failed.json';
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
              {'action': 'wait_for', 'text': 'Idle', 'timeout': 2},
              {'action': 'wait_for', 'key': 'never_present', 'timeout': 1},
          ]),
          '--report-file',
          report,
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(File(report).readAsStringSync());
        expect(payload['steps_total'], 2);
        expect(payload['completed'], 2);
        expect(payload['results'][0]['success'], isTrue);
        expect(payload['results'][1]['success'], isFalse);
      } finally {
        await fake.close();
      }
      },
    );

    test('batch optional step skips absent target and continues', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'next_btn', 'text': 'Next'},
        ],
        requirePresentTargets: true,
      );
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
            {'action': 'tap', 'key': 'maybe_missing_btn', 'optional': true},
            {'action': 'tap', 'key': 'next_btn', 'no_verify': true},
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['status'], 'ok');
        expect(payload['skipped'], 1);
        expect(payload['results'][0]['success'], isTrue);
        expect(payload['results'][0]['skipped'], isTrue);
        expect(payload['results'][0]['verification'], 'none');
        expect(payload['results'][0]['data']['target_absent'], isTrue);
        expect(payload['results'][1]['success'], isTrue);
        expect(fake.tapCalls.map((c) => c['key']), [
          'maybe_missing_btn',
          'next_btn',
        ]);
      } finally {
        await fake.close();
      }
    });

    test('batch optional tap still fails when target is disabled', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'FilledButton', 'key': 'disabled_btn'},
        ],
        tapResult: const {
          'status': 'obscured',
          'reason': 'disabled',
          'blocker': {'type': 'disabled'},
        },
      );
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
            {'action': 'tap', 'key': 'disabled_btn', 'optional': true},
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        expect(payload['results'][0]['success'], isFalse);
        expect(payload['results'][0]['skipped'], isNot(true));
        expect(payload['results'][0]['verification'], 'obscured');
      } finally {
        await fake.close();
      }
    });

    test('batch optional enter_text does not filter by text to type', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'TextField', 'key': 'chat_input'},
        ],
        requirePresentTargets: true,
        enterTextResult: const {'status': 'ok', 'controller_matched': true},
      );
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
            {
              'action': 'enter_text',
              'key': 'chat_input',
              'text': 'hello',
              'optional': true,
              'no_verify': true,
            },
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['skipped'], isNull);
        expect(payload['results'][0]['skipped'], isNot(true));
        expect(fake.enteredTexts, ['hello']);
      } finally {
        await fake.close();
      }
    });

    test('batch resize_window step reaches its extension', () async {
      final fake = await _FakeDriverVm.start();
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
            {
              'action': 'resize_window',
              'width': 1200,
              'height': 800,
              'x': 40,
              'y': 60,
            },
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final call = fake.resizeWindowCalls.single;
        expect(call['width'], '1200.0');
        expect(call['height'], '800.0');
        expect(call['x'], '40.0');
        expect(call['y'], '60.0');
      } finally {
        await fake.close();
      }
    });

    test('batch find, drag, and texts steps reach their extensions', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'resize_handle'},
          {'type': 'Text', 'key': 'file_label', 'text': 'report.md'},
        ],
        requirePresentTargets: true,
        textsResult: const {
          'status': 'ok',
          'count': 2,
          'max_text_length': 50,
          'truncated': false,
          'texts': [
            {'text': 'report.md', 'length': 9, 'truncated': false},
            {'text': '2.1 KB', 'length': 6, 'truncated': false},
          ],
        },
      );
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
            {'action': 'find', 'key': 'missing_row', 'optional': true},
            {'action': 'find', 'key': 'resize_handle'},
            {
              'action': 'drag',
              'key': 'resize_handle',
              'dx': 120,
              'duration_ms': 400,
            },
            {'action': 'texts', 'key': 'file_row', 'max_length': 50},
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['total'], 4);
        expect(payload['skipped'], 1);
        expect(payload['results'][0]['skipped'], isTrue);
        expect(payload['results'][0]['data']['target_absent'], isTrue);
        expect(payload['results'][1]['success'], isTrue);
        expect(payload['results'][1]['data']['count'], 1);
        expect(fake.dragCalls.single['key'], 'resize_handle');
        expect(fake.dragCalls.single['dx'], '120.0');
        expect(fake.dragCalls.single['dy'], '0.0');
        expect(fake.dragCalls.single['duration_ms'], '400');
        expect(payload['results'][2]['success'], isTrue);
        expect(fake.inspectParams.last['texts'], 'true');
        expect(fake.inspectParams.last['within'], 'file_row');
        expect(fake.inspectParams.last['max_length'], '50');
        expect(payload['results'][3]['success'], isTrue);
        expect(payload['results'][3]['data']['count'], 2);
        expect(payload['results'][3]['data']['texts'][0]['text'], 'report.md');
      } finally {
        await fake.close();
      }
    });

    test('batch optional scroll with until_visible scrolls before deciding', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'ListView', 'key': 'list_view'},
        ],
        requirePresentTargets: true,
        scrollAdds: {
          'type': 'Text',
          'key': 'row_99',
          'text': 'Row 99',
          'bounds': {'x': 0, 'y': 200, 'width': 100, 'height': 40},
        },
      );
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
            {
              'action': 'scroll',
              'key': 'list_view',
              'until_visible_key': 'row_99',
              'optional': true,
              'timeout_seconds': 2,
            },
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['skipped'], isNull);
        expect(payload['results'][0]['skipped'], isNot(true));
        expect(fake.scrollCalls, greaterThanOrEqualTo(1));
      } finally {
        await fake.close();
      }
      },
    );

    test('batch optional until_visible skips a missing scroll source and continues', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'next_btn', 'text': 'Next'},
        ],
        requirePresentTargets: true,
      );
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
            {
              'action': 'scroll',
              'key': 'missing_list',
              'until_visible_key': 'row_99',
              'optional': true,
              'timeout_seconds': 2,
            },
            {'action': 'tap', 'key': 'next_btn', 'no_verify': true},
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['results'][0]['success'], isTrue);
        expect(payload['results'][0]['skipped'], isTrue);
        expect(payload['results'][0]['data']['target_absent'], isTrue);
        expect(payload['results'][1]['success'], isTrue);
      } finally {
        await fake.close();
      }
    });

    test(
      'batch required until_visible fails for a missing scroll source',
      () async {
      final fake = await _FakeDriverVm.start(
        elements: [],
        requirePresentTargets: true,
      );
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          '[{"action":"scroll","key":"missing_list","until_visible_key":"row_99"}]',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);
        expect(result.code, 1);
        final step = json.decode(result.lines.single)['results'][0];
        expect(step['success'], isFalse);
        expect(step['skipped'], isNot(true));
        expect(step['data']['target_absent'], isTrue);
      } finally {
        await fake.close();
      }
      },
    );

    test(
      'batch optional until_visible does not skip an unmarked scroll failure',
        () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'plain_text', 'text': 'Plain'},
        ],
        requirePresentTargets: true,
        noScrollableKeys: {'plain_text'},
      );
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
            {
              'action': 'scroll',
              'key': 'plain_text',
              'until_visible_key': 'row_99',
              'optional': true,
              'timeout_seconds': 2,
            },
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        expect(payload['results'][0]['success'], isFalse);
        expect(payload['results'][0]['skipped'], isNot(true));
          expect(
            payload['results'][0]['message'],
            contains('No Scrollable found'),
          );
      } finally {
        await fake.close();
      }
      },
    );

    test(
      'batch optional step still fails when present target is obscured',
        () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'FilledButton', 'key': 'blocked_btn'},
        ],
        tapResult: const {
          'status': 'obscured',
          'blocker': {'type': 'ColoredBox'},
          'blocker_page': 'AlertDialog',
        },
      );
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
            {'action': 'tap', 'key': 'blocked_btn', 'optional': true},
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        expect(payload['results'][0]['success'], isFalse);
        expect(payload['results'][0]['skipped'], isNot(true));
        expect(payload['results'][0]['verification'], 'obscured');
        expect(payload['results'][0]['message'], contains('AlertDialog'));
      } finally {
        await fake.close();
      }
      },
    );

    test(
      'batch optional absence wait still fails for a present target',
      () async {
      final fake = await _FakeDriverVm.start(
          elements: [
            {'type': 'Text', 'key': 'still_here'},
          ],
      );
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          '[{"action":"wait_for","key":"still_here","absent":true,'
              '"optional":true,"no_wait":true}]',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);
        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        expect(payload['results'][0]['skipped'], isNot(true));
        expect(payload['results'][0]['message'], contains('still present'));
      } finally {
        await fake.close();
      }
      },
    );

    test('batch settles the tree after a step that changed the page', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'nav_btn'},
          {'type': 'InkWell', 'key': 'after_btn'},
        ],
        mutateOnTapKey: 'nav_btn',
        tapAdds: {'type': 'Text', 'key': 'new_page_title', 'text': 'New'},
      );
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
            {'action': 'tap', 'key': 'nav_btn', 'delay_ms': 0},
            {
              'action': 'tap',
              'key': 'after_btn',
              'no_verify': true,
              'delay_ms': 0,
            },
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        // Before settling: 1 before-tap + 1 post-condition probe = 2 inspects.
        // With settling after a page-changing step: at least 2 more inspects.
        expect(fake.inspectCalls, greaterThanOrEqualTo(4));
      } finally {
        await fake.close();
      }
    });

    test(
      'batch refuses a step whose screen predates an agent restart',
      () async {
        final fake = await _FakeDriverVm.start();
        final record = File('${tempDir.path}/endpoint.json')
          ..writeAsStringSync(
            json.encode({'schema': 1, 'port': fake.port, 'pid': 111}),
          );
        final restart = Future<void>.delayed(
          const Duration(milliseconds: 30),
          () {
            record.writeAsStringSync(
              json.encode({'schema': 1, 'port': fake.port, 'pid': 222}),
            );
          },
        );
        try {
          final result = await _runCli(
            [
              'batch',
              '--json-steps',
              json.encode([
                {'action': 'snapshot'},
                {'action': 'sleep', 'sleep_ms': 120},
                {'action': 'tap', 'key': 'send_message_btn'},
                {'action': 'tap', 'key': 'after_btn', 'no_verify': true},
              ]),
              '--vm-url',
              fake.httpUrl,
            ],
            store: generationStore,
            agentEndpointRecordPath: record.path,
          );
          await restart;

          expect(result.code, 1);
          expect(fake.tapCalls, isEmpty);
          final output = result.lines.join('\n');
          expect(
            output,
            contains('the screen was read before the agent restarted'),
          );
          expect(output, contains('111 -> 222'));
          // The summary names the rejected step and what never ran.
          expect(output, contains('Step 3 (tap) was rejected'));
          expect(output, contains('1 later step did not run.'));
        } finally {
          await restart;
          await fake.close();
        }
      },
    );

    test('batch refuses a key press when the agent restarts during snapshot', () async {
      final record = File('${tempDir.path}/endpoint-during-snapshot.json')
        ..writeAsStringSync('{"schema":1,"pid":111}');
      final fake = await _FakeDriverVm.start();
      fake.onInspect = () => record.writeAsStringSync('{"schema":1,"pid":222}');
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          '[{"action":"snapshot"},{"action":"press_key","key":"enter"}]',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore, agentEndpointRecordPath: record.path);

        expect(result.code, 1);
        expect(result.lines.join('\n'), contains('111 -> 222'));
        expect(fake.pressKeyCalls, isEmpty);
      } finally {
        await fake.close();
      }
    });

    test(
      'batch refuses an effect when the agent restarts during its preflight',
      () async {
        final fake = await _FakeDriverVm.start();
        final record = File('${tempDir.path}/endpoint-during-preflight.json')
          ..writeAsStringSync(
            json.encode({'schema': 1, 'port': fake.port, 'pid': 111}),
          );
        // Inspect 1 belongs to the snapshot. The tap's preflight (reveal and
        // baseline capture) inspects again: restart the agent right there, so
        // the step-entry check has already passed.
        fake.onInspect = () {
          if (fake.inspectCalls > 1) {
            record.writeAsStringSync(
              json.encode({'schema': 1, 'port': fake.port, 'pid': 222}),
            );
          }
        };
        try {
          final result = await _runCli(
            [
              'batch',
              '--json-steps',
              json.encode([
                {'action': 'snapshot'},
                {'action': 'tap', 'key': 'send_message_btn'},
                {'action': 'tap', 'key': 'after_btn', 'no_verify': true},
              ]),
              '--vm-url',
              fake.httpUrl,
            ],
            store: generationStore,
            agentEndpointRecordPath: record.path,
          );

          expect(result.code, 1);
          expect(fake.tapCalls, isEmpty);
          final output = result.lines.join('\n');
          expect(
            output,
            contains('the screen was read before the agent restarted'),
          );
          expect(output, contains('111 -> 222'));
          // The summary names the rejected step and what never ran.
          expect(output, contains('Step 2 (tap) was rejected'));
          expect(output, contains('1 later step did not run.'));
        } finally {
          await fake.close();
        }
      },
    );

    test('batch keeps running on the same agent pid', () async {
      final fake = await _FakeDriverVm.start();
      final record = File('${tempDir.path}/endpoint-stable.json')
        ..writeAsStringSync(
          json.encode({'schema': 1, 'port': fake.port, 'pid': 111}),
        );
      try {
        final result = await _runCli(
          [
            'batch',
            '--json-steps',
            json.encode([
              {'action': 'snapshot'},
              {'action': 'tap', 'key': 'send_message_btn', 'no_verify': true},
            ]),
            '--json',
            '--vm-url',
            fake.httpUrl,
          ],
          store: generationStore,
          agentEndpointRecordPath: record.path,
        );

        expect(result.code, 0);
        expect(fake.tapCalls, hasLength(1));
      } finally {
        await fake.close();
      }
    });

    test(
      'batch --var substitutes placeholders safely and rejects missing values',
        () async {
      final recipe = File('${tempDir.path}/recipe.json')
        ..writeAsStringSync(
          json.encode({
            'steps': [
              {
                'action': 'enter_text',
                'key': 'chat_input',
                'text': '{{message}}',
                'no_verify': true,
              },
            ],
          }),
        );
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'TextField', 'key': 'chat_input'},
        ],
      );
      try {
        final missing = await _runCli([
          'batch',
          '--file',
          recipe.path,
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);
        expect(missing.code, 1);
        expect(missing.lines.join('\n'), contains('message'));
        expect(fake.enteredTexts, isEmpty);

        final malformed = await _runCli([
          'batch',
          '--file',
          recipe.path,
          '--var',
          'no_equals',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);
        expect(malformed.code, 1);
        expect(fake.enteredTexts, isEmpty);

        final ok = await _runCli([
          'batch',
          '--file',
          recipe.path,
          '--var',
          'message=say "hi"',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);
        expect(ok.code, 0);
        expect(fake.enteredTexts, ['say "hi"']);

        final unknown = await _runCli([
          'batch',
          '--file',
          recipe.path,
          '--var',
          'message=valid',
          '--var',
          'mesage=typo',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);
        expect(unknown.code, 1);
        expect(unknown.lines.single, contains('Unknown --var: mesage'));
        expect(fake.enteredTexts, ['say "hi"']);
      } finally {
        await fake.close();
      }
      },
    );

    test('batch names the step and malformed numeric field', () async {
      final result = await _runCli([
        'batch',
        '--json-steps',
        '[{"action":"snapshot"},{"action":"tap","hold_ms":"slow"}]',
        '--json',
      ], store: generationStore);
      expect(result.code, 1);
      final error = json.decode(result.lines.single)['error'];
      expect(error, contains('Step 2 (tap)'));
      expect(error, contains('hold_ms'));
    });

    test('batch -h prints a complete example', () async {
      final result = await _runCli(const ['batch', '-h']);
      expect(result.code, 0);
      final text = result.lines.join('\n');
      expect(text, contains('--var'));
      expect(text, contains('"optional":true'));
      expect(text, contains('Example:'));
    });

    test(
      'enter-text verifies controller_matched without echoing value',
        () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          // Model a TextFormField whose inspected text stays at its label.
            {
              'type': 'TextFormField',
              'key': 'provider_display_name_field',
              'text': 'Name',
            },
        ],
        obscuredKeys: {'provider_display_name_field'},
        enterTextResult: const {'status': 'ok', 'controller_matched': true},
      );
      try {
        final result = await _runCli([
          'enter-text',
          '--key',
          'provider_display_name_field',
          '--text',
          'my-provider',
          '--verify-timeout',
          '200',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['verified'], isTrue);
        expect(payload['verification'], 'text');
        expect(result.lines.single, isNot(contains('my-provider')));
      } finally {
        await fake.close();
      }
      },
    );

    test('enter-text rejects controller_matched false', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {
            'type': 'TextFormField',
            'key': 'provider_display_name_field',
            'text': 'Name',
          },
        ],
        obscuredKeys: {'provider_display_name_field'},
        enterTextResult: const {'status': 'ok', 'controller_matched': false},
      );
      try {
        final result = await _runCli([
          'enter-text',
          '--key',
          'provider_display_name_field',
          '--text',
          'my-provider',
          '--verify-timeout',
          '150',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        expect(payload['verified'], isFalse);
        expect(payload['message'], contains('controller text'));
      } finally {
        await fake.close();
      }
    });

    test(
      'enter-text accepts a controller mismatch when the tree proves it',
        () async {
        final fake = await _FakeDriverVm.start(
          elements: [
            {'type': 'TextField', 'key': 'provider_display_name_field'},
          ],
          obscuredKeys: {'provider_display_name_field'},
          enterTextResult: const {'status': 'ok', 'controller_matched': false},
          enterTextAdds: {
            'provider_display_name_field': {
              'type': 'Text',
              'key': 'caps_lock_warning',
            },
          },
        );
        try {
          final result = await _runCli([
            'enter-text',
            '--key',
            'provider_display_name_field',
            '--text',
            'my-provider',
            '--verify-timeout',
            '400',
            '--json',
            '--vm-url',
            fake.httpUrl,
          ], store: generationStore);

          expect(result.code, 0);
          final payload = json.decode(result.lines.single);
          expect(payload['success'], isTrue);
          expect(payload['verification'], 'tree');
          expect(result.lines.single, isNot(contains('my-provider')));
        } finally {
          await fake.close();
        }
      },
    );

    test('batch --timeout is the deadline a step without a timeout runs under', () async {
      // The launcher budgets the whole recipe with the batch --timeout, so the
      // driver must apply the same value instead of a hidden 30 s default.
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'idle_label', 'text': 'Idle'},
        ],
      );
      try {
        final started = DateTime.now();
        final result = await _runCli([
          'batch',
          '--timeout',
          '1',
          '--json-steps',
          json.encode([
            {'action': 'wait_for', 'key': 'never_present'},
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        final waited = payload['results'][0]['data']['waited_ms'] as int;
        expect(waited, greaterThanOrEqualTo(900));
        expect(waited, lessThan(5000));
        expect(DateTime.now().difference(started).inSeconds, lessThan(6));
      } finally {
        await fake.close();
      }
    });

    test('batch keeps a step deadline longer than its own timeout', () async {
      // The step owns a longer deadline than the batch default, and its first
      // inspection is slower than that default. The transport timeout must
      // follow the longest step, or a slow RPC is misreported as a failure.
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'Text', 'key': 'idle_label', 'text': 'Idle'},
        ],
        inspectDelayMs: 1200,
      );
      try {
        final result = await _runCli([
          'batch',
          '--timeout',
          '1',
          '--json-steps',
          json.encode([
            {'action': 'wait_for', 'key': 'idle_label', 'timeout': 15},
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        expect(json.decode(result.lines.single)['passed'], 1);
      } finally {
        await fake.close();
      }
    });

    test('batch transport timeout covers the longest step deadline', () {
      const defaultStepTimeout = Duration(seconds: 5);

      // A step without a timeout inherits the batch deadline.
      expect(
        batchStepTimeout(
          const BatchStep(action: 'wait_for'),
          defaultStepTimeout,
        ),
        defaultStepTimeout,
      );
      // A step with its own timeout keeps it, even above the batch default.
      expect(
        batchRpcTimeout(
          const [
            BatchStep(action: 'wait_for'),
            BatchStep(action: 'tap', timeoutSeconds: 60),
          ],
          defaultStepTimeout,
        ),
        const Duration(seconds: 60),
      );
      expect(
        batchRpcTimeout(const [
          BatchStep(action: 'wait_for'),
        ], defaultStepTimeout),
        defaultStepTimeout,
      );
    });
  });

  group('Flutter VM driver hover', () {
    late Directory tempDir;
    late UiTreeGenerationStore generationStore;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('sanad-dev-ui-hover');
      generationStore = UiTreeGenerationStore(File('${tempDir.path}/gen'));
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test(
      'hover enters, observes, and exits as two phases of one pointer',
        () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'row_archive'},
        ],
      );
      try {
        final result = await _runCli([
          'hover',
          '--key',
          'row_archive',
          '--ms',
          '300',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['action'], 'hover');
        expect(payload['verified'], isFalse);
        expect(payload['verification'], 'no_observable_change');
        expect(payload['message'], contains('no observable change'));

        expect(fake.hoverCalls.map((call) => call['phase']), [
          'enter',
          'exit',
        ]);
        expect(fake.hoverCalls.first['ms'], '300');
        expect(fake.hoverCalls.first['key'], 'row_archive');
        // Both phases share one pointer id, so the Client can pair them and a
        // stale hover can never be exited by a later action.
        expect(
          fake.hoverCalls.first['pointer'],
          fake.hoverCalls.last['pointer'],
        );
      } finally {
        await fake.close();
      }
      },
    );

    test('hover --expect proves a hover-only affordance appeared', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'row_archive'},
        ],
        mutateOnHoverKey: 'row_archive',
        hoverAdds: {'type': 'IconButton', 'key': 'row_archive_menu'},
      );
      try {
        final result = await _runCli([
          'hover',
          '--key',
          'row_archive',
          '--expect',
          'row_archive_menu',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isTrue);
        expect(payload['verified'], isTrue);
        expect(payload['verification'], 'key');
        expect(fake.hoverCalls.last['phase'], 'exit');
      } finally {
        await fake.close();
      }
    });

    test('a failed hover expectation still releases the pointer', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'row_archive'},
        ],
      );
      try {
        final result = await _runCli([
          'hover',
          '--key',
          'row_archive',
          '--expect',
          'row_archive_menu',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 1);
        final payload = json.decode(result.lines.single);
        expect(payload['verified'], isFalse);
        expect(payload['verification'], 'no_observable_change');
        expect(payload['message'], contains('expected row_archive_menu'));
        // A failing verdict must never leave the hover expanded.
        expect(fake.hoverCalls.last['phase'], 'exit');
      } finally {
        await fake.close();
      }
    });

    test('hover --no-verify dispatches without capturing the tree', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'row_archive'},
        ],
      );
      try {
        final result = await _runCli([
          'hover',
          '--key',
          'row_archive',
          '--no-verify',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        expect(fake.rpcOrder, ['hover', 'hover']);
      } finally {
        await fake.close();
      }
    });

    test('hover names the widget the pointer landed on when covered', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'row_archive'},
        ],
        hoverEnterResult: {
          'status': 'ok',
          'phase': 'enter',
          'ms': 2000,
          'position': {'x': 12, 'y': 34},
          'obstruction': {
            'verdict': 'covered',
            'blocker_key': 'settings_overlay',
          },
        },
      );
      try {
        final result = await _runCli([
          'hover',
          '--key',
          'row_archive',
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        // A hover cannot click, so a covered target is dispatched and reported,
        // never refused — the verdict still has to say what is under the cursor.
        expect(result.code, 0);
        final payload = json.decode(result.lines.single);
        expect(payload['success'], isTrue);
        expect(payload['message'], contains('settings_overlay'));
      } finally {
        await fake.close();
      }
    });

    test('hover --ms is bounded before connecting', () async {
      for (final value in <String>[
        '${maxHoverMs + 1}',
        '-1',
        'long',
      ]) {
        expect(
          await CliRunner([
            'hover',
            '--key',
            'row_archive',
            '--ms',
            value,
            '--vm-url',
            'http://127.0.0.1:1/',
          ]).run(),
          1,
          reason: 'ms=$value must be refused locally',
        );
      }
    });

    test('hover requires a target before connecting', () async {
      expect(
        await CliRunner(const [
          'hover',
          '--ms',
          '100',
          '--vm-url',
          'http://127.0.0.1:1/',
        ]).run(),
        1,
      );
    });

    test('batch forwards a hover step dwell as hover_ms', () async {
      final fake = await _FakeDriverVm.start(
        elements: [
          {'type': 'InkWell', 'key': 'row_archive'},
        ],
      );
      try {
        final result = await _runCli([
          'batch',
          '--json-steps',
          json.encode([
            {
              'action': 'hover',
              'key': 'row_archive',
              'hover_ms': 900,
            },
          ]),
          '--json',
          '--vm-url',
          fake.httpUrl,
        ], store: generationStore);

        expect(result.code, 0);
        expect(fake.hoverCalls.first['ms'], '900');
        expect(fake.hoverCalls.last['phase'], 'exit');
      } finally {
        await fake.close();
      }
    });
  });

  group('Flutter VM driver tree state', () {
    test('signature tracks element changes but stays stable otherwise', () {
      const base = [
        UiElement(type: 'InkWell', key: 'send_message_btn', text: 'Send'),
        UiElement(type: 'Text', text: 'Hello'),
      ];
      const reordered = [
        UiElement(type: 'InkWell', key: 'send_message_btn', text: 'Send'),
        UiElement(type: 'Text', text: 'Hello'),
      ];
      const changed = [
        UiElement(type: 'InkWell', key: 'send_message_btn', text: 'Sending'),
        UiElement(type: 'Text', text: 'Hello'),
      ];

      expect(uiTreeSignature(reordered), uiTreeSignature(base));
      expect(uiTreeSignature(changed), isNot(uiTreeSignature(base)));
    });

    test('generation store increments monotonically and survives failures', () {
      final directory = Directory.systemTemp.createTempSync('sanad-dev-gen');
      try {
        final store = UiTreeGenerationStore(File('${directory.path}/gen'));
        expect(store.peek(), 0);
        expect(store.next(), 1);
        expect(store.next(), 2);
        expect(store.peek(), 2);
      } finally {
        if (directory.existsSync()) directory.deleteSync(recursive: true);
      }

      final unwritable = UiTreeGenerationStore(File('/dev/null/gen'));
      expect(unwritable.next(), greaterThanOrEqualTo(1));
    });

    test('generation store keys only on the endpoint authority', () {
      final store = UiTreeGenerationStore.forVmServiceUrl(
        'http://127.0.0.1:51084/secret-token-value/',
      );
      expect(store.file.path, contains('127.0.0.1-51084'));
      expect(store.file.path, isNot(contains('secret-token-value')));
    });

    test('default action timeout is 30 seconds', () {
      expect(defaultActionTimeoutSeconds, 30);
    });
  });

  group('Flutter VM driver models', () {
    test('verified is a boolean and verification is a documented channel', () {
      // A strict consumer types both fields. `verified` is never the channel
      // name, and `verification` is never outside the published set.
      expect(UiVerification.wireValues, [
        'key',
        'present',
        'absent',
        'text',
        'tree',
        'no_observable_change',
        'obscured',
        'none',
        'type_census',
      ]);

      for (final channel in UiVerification.values) {
        final payload = DriverActionResult(
          success: channel.verified,
          action: 'wait_for',
          message: 'probe',
          duration: Duration.zero,
          verification: channel,
        ).toJson();

        expect(payload['verified'], isA<bool>());
        expect(payload['verified'], channel.verified);
        expect(payload['verification'], isA<String>());
        expect(UiVerification.wireValues, contains(payload['verification']));
        expect(
          UiVerification.fromWire(payload['verification'] as String),
          channel,
        );
      }

      expect(UiVerification.fromWire('verified'), isNull);
      expect(
        UiVerification.values.where((channel) => channel.verified).toSet(),
        {
          UiVerification.key,
          UiVerification.present,
          UiVerification.absent,
          UiVerification.text,
          UiVerification.tree,
        },
      );
    });

    test('an action result always carries both fields', () {
      final payload = const DriverActionResult(
        success: true,
        action: 'snapshot',
        message: 'Extracted 0 UI elements',
        duration: Duration.zero,
        verification: UiVerification.none,
      ).toJson();

      expect(payload.containsKey('verified'), isTrue);
      expect(payload.containsKey('verification'), isTrue);
      expect(payload['verified'], isFalse);
      expect(payload['verification'], 'none');
    });

    test('obscured is a non-proving channel', () {
      expect(UiVerification.obscured.verified, isFalse);
      expect(UiVerification.fromWire('obscured'), UiVerification.obscured);
      expect(
        const DriverActionResult(
          success: false,
          action: 'tap',
          message: 'obscured',
          duration: Duration.zero,
          verification: UiVerification.obscured,
        ).toJson()['verification'],
        'obscured',
      );
    });

    test('a batch hover step round-trips hover_ms', () {
      final step = BatchStep.fromJson(const {
        'action': 'hover',
        'key': 'row_archive',
        'hover_ms': 900,
      });

      expect(step.action, 'hover');
      expect(step.hoverMs, 900);
      expect(step.toJson()['hover_ms'], 900);

      final plain = BatchStep.fromJson(const {
        'action': 'hover',
        'key': 'row_archive',
      });
      expect(plain.hoverMs, isNull);
      expect(plain.toJson().containsKey('hover_ms'), isFalse);
    });

    test('the Client bounds a hover exit past the requested dwell', () {
      final interactionSource = File(
        'lib/driver/interaction_extensions.dart',
      ).readAsStringSync();
      // The caller always exits, but a driver that dies mid-hover must not
      // leave a menu expanded: the Client schedules its own exit past the dwell.
      expect(
        interactionSource,
        contains('_scheduleHoverExit(pointer, request.ms + hoverExitGraceMs)'),
      );
      expect(
        interactionSource.indexOf('_scheduleHoverExit(pointer, request.ms'),
        lessThan(
          interactionSource.indexOf('dispatchSyntheticHoverEnter(pointer'),
        ),
      );
      expect(
        interactionSource,
        contains("registerExtension('ext.sanad_client.hover'"),
      );
      expect(interactionSource, contains("if (phase == 'exit')"));
    });

    test('a batch tap step round-trips hold_ms', () {
      final step = BatchStep.fromJson(const {
        'action': 'tap',
        'key': 'dictation_mic_btn',
        'hold_ms': 800,
      });

      expect(step.holdMs, 800);
      expect(step.toJson()['hold_ms'], 800);
      expect(BatchStep.fromJson(const {'action': 'tap'}).holdMs, isNull);
      final longPress = BatchStep.fromJson(const {
        'action': 'tap',
        'hold_ms': 600,
      });
      expect(longPress.toJson()['hold_ms'], 600);
    });

    test('UI matching covers agent-facing labels', () {
      const element = UiElement(
        type: 'IconButton',
        key: 'send_message_btn',
        tooltip: 'Send message',
        semanticsLabel: 'Submit conversation message',
        selected: true,
        button: true,
      );

      expect(element.matches(keyFilter: 'send_message_btn'), isTrue);
      expect(element.matches(query: 'send message'), isTrue);
      expect(element.matches(query: 'submit conversation'), isTrue);
      expect(element.matches(typeFilter: 'Button'), isTrue);
      expect(element.matches(textFilter: 'Send message'), isFalse);
      expect(element.toJson()['selected'], isTrue);
      expect(element.toJson()['button'], isTrue);
    });

    test('UI element round-trips enabled state and omits it when unknown', () {
      final disabled = UiElement.fromJson(const {
        'type': 'IconButton',
        'key': 'workspace_browser_rename_button:alpha',
        'enabled': false,
      });
      expect(disabled.enabled, isFalse);
      expect(disabled.toJson()['enabled'], isFalse);

      final enabled = UiElement.fromJson(const {
        'type': 'InkWell',
        'key': 'permission_option_once',
        'enabled': true,
      });
      expect(enabled.toJson()['enabled'], isTrue);

      final plain = UiElement.fromJson(const {'type': 'Text', 'text': 'Hi'});
      expect(plain.enabled, isNull);
      expect(plain.toJson().containsKey('enabled'), isFalse);
    });

    test('driver snapshots project keyed and interactive enabled state', () {
      final inspectSource = File(
        'lib/driver/inspect_ui_extension.dart',
      ).readAsStringSync();
      expect(inspectSource, contains('inspectableElementEnabled(element)'));
      expect(inspectSource, contains('inspectableWidgetEnabled(widget)'));
      expect(inspectSource, contains("data['enabled']"));
    });

    test('driver exposes reveal and the rendered type census', () {
      final interactionSource = File('lib/driver/interaction_extensions.dart').readAsStringSync();
      final inspectSource = File('lib/driver/inspect_ui_extension.dart').readAsStringSync();
      expect(
        interactionSource,
        contains("registerExtension('ext.sanad_client.reveal'"),
      );
      expect(inspectSource, contains("parameters['typeCensus'] == 'true'"));
      expect(inspectSource, contains('boundedRenderedTypeCensus<Element>'));
      expect(
        inspectSource,
        contains("'visited_elements': census.visitedElements"),
      );
      // The census must be bounded by its walk: a distinct-type cap marks any
      // large tree truncated and makes every absence claim unprovable.
      expect(inspectSource, isNot(contains('maxCensusTypes')));
      expect(inspectSource, isNot(contains('types.length >')));
    });

    test(
      'driver_main registers all twelve service extensions in documented order',
      () {
      final driverSource = File('lib/driver_main.dart').readAsStringSync();
      const expectedRegistrationCalls = <String>[
        'registerAuthUrlExtension',
        'registerInspectUiExtension',
        'registerEnterTextExtension',
        'registerScrollExtension',
        'registerTapExtension',
        'registerRevealExtension',
        'registerHoverExtension',
        'registerPressKeyExtension',
        'registerDragExtension',
        'registerAttachExtension',
      ];
      var lastCallIndex = -1;
      for (final call in expectedRegistrationCalls) {
        final index = driverSource.indexOf(call);
        expect(
          index,
          isNonNegative,
          reason: 'driver_main.dart must call $call',
        );
        expect(
          index,
          greaterThan(lastCallIndex),
          reason: '$call must appear in documented order',
        );
        lastCallIndex = index;
      }

      const expectedExtensions = <String>[
        'ext.sanad_client.auth_url',
        'ext.sanad_client.inspect_ui',
        'ext.sanad_client.enter_text',
        'ext.sanad_client.scroll',
        'ext.sanad_client.tap',
        'ext.sanad_client.reveal',
        'ext.sanad_client.hover',
        'ext.sanad_client.press_key',
        'ext.sanad_client.drag',
        'ext.sanad_client.attach',
      ];
      var lastExtensionIndex = -1;
      for (final extensionName in expectedExtensions) {
        final index = driverSource.indexOf(extensionName);
        expect(
          index,
          isNonNegative,
          reason: 'driver_main.dart must document/register $extensionName',
        );
        expect(
          index,
          greaterThan(lastExtensionIndex),
          reason: '$extensionName must appear in documented order',
        );
        lastExtensionIndex = index;
      }
      },
    );

    test('driver_main installs one binding and keeps frames while hidden', () {
      final driverSource = File('lib/driver_main.dart').readAsStringSync();
      expect(driverSource, contains('enableTextEntryEmulation: false'));
      // flutter_driver creates the binding itself; a second one asserts and
      // kills the driver before any extension is registered.
      expect(driverSource, isNot(contains('WidgetsFlutterBinding')));
      expect(
        driverSource.indexOf('startDriverBinding();'),
        lessThan(driverSource.indexOf('app.main()')),
      );
      expect(
        driverSource.indexOf('DriverHiddenFrameKeeper(WidgetsBinding.instance)'),
        greaterThan(driverSource.indexOf('enableFlutterDriverExtension(')),
      );
    });

    test('driver_main suppresses the startup window activation', () {
      final driverSource = File('lib/driver_main.dart').readAsStringSync();
      expect(
        driverSource,
        contains('WindowManagerService.activateWindowAtStartup = false'),
      );
    });

    test('batch resize_window fields round-trip and reject bad sizes', () {
      final resize = BatchStep.fromJson(const {
        'action': 'resize_window',
        'width': 1200,
        'height': 800,
        'x': 40,
        'y': 60,
      });
      expect(resize.width, 1200.0);
      expect(resize.height, 800.0);
      expect(resize.x, 40.0);
      expect(resize.y, 60.0);
      expect(resize.toJson()['width'], 1200.0);
      expect(resize.toJson()['height'], 800.0);

      for (final bad in [
        {'action': 'resize_window', 'width': 0, 'height': 800},
        {'action': 'resize_window', 'width': 800, 'height': -1},
        {'action': 'resize_window', 'width': 800},
      ]) {
        expect(
          () => BatchStep.fromJson(bad),
          throwsFormatException,
          reason: '$bad',
        );
      }
    });

    test('batch find, drag, and texts fields round-trip within bounds', () {
      final drag = BatchStep.fromJson(const {
        'action': 'drag',
        'key': 'resize_handle',
        'dx': 120,
        'duration_ms': 400,
      });
      expect(drag.toJson()['dx'], 120);
      expect(drag.toJson()['duration_ms'], 400);

      final find = BatchStep.fromJson(const {
        'action': 'find',
        'query': 'report',
        'within': 'file_tree',
      });
      expect(find.query, 'report');
      expect(find.toJson()['query'], 'report');

      final texts = BatchStep.fromJson(const {
        'action': 'texts',
        'key': 'file_row',
        'max_length': 50,
      });
      expect(texts.maxTextLength, 50);
      expect(texts.toJson()['max_length'], 50);

      expect(
        () => BatchStep.fromJson(const {
          'action': 'texts',
          'key': 'row',
          'max_length': maxBatchTextExtractionLength + 1,
        }),
        throwsFormatException,
      );
      expect(
        () => BatchStep.fromJson(const {
          'action': 'drag',
          'key': 'row',
          'dx': 1,
          'duration_ms': dragMaxDurationMs + 1,
        }),
        throwsFormatException,
      );
    });

    test('batch step accepts documented aliases', () {
      final step = BatchStep.fromJson(const {
        'action': 'scroll',
        'until_visible': 'conversation-row',
        'timeout': 9,
        'delay': 25,
        'within': 'conversation-list',
        'index': 2,
        'continue_on_error': true,
      });

      expect(step.action, 'scroll');
      expect(step.untilVisibleKey, 'conversation-row');
      expect(step.timeoutSeconds, 9);
      expect(step.delayMs, 25);
      expect(step.within, 'conversation-list');
      expect(step.index, 2);
      expect(step.continueOnError, isTrue);
    });
  });
}

Future<({int code, List<String> lines})> _runCli(
  List<String> args, {
  UiTreeGenerationStore? store,
  Directory? generationRoot,
  int? buildMs,
  String? agentEndpointRecordPath,
}) async {
  final output = <String>[];
  final code = await runZoned(
    () => CliRunner(
      args,
      generationStore: store,
      generationRoot: generationRoot,
      buildMs: buildMs,
      agentEndpointRecordPath: agentEndpointRecordPath,
    ).run(),
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) => output.add(line),
    ),
  );
  return (code: code, lines: output);
}

/// Stateful fake driver-enabled Client for action and verification tests.
class _FakeDriverVm {
  _FakeDriverVm._(this._server, this._elements);

  final HttpServer _server;
  final List<Map<String, dynamic>> _elements;
  final List<WebSocket> _sockets = [];

  final List<String> enteredTexts = [];
  final Set<String> obscuredKeys = {};
  final Map<String, Map<String, dynamic>> enterTextAdds = {};

  /// Parameters of every `ext.sanad_client.tap` call, in order.
  final List<Map<String, dynamic>> tapCalls = [];

  /// Parameters of every `ext.sanad_client.hover` call, in order, so a test can
  /// prove both phases ran and that they shared one pointer id.
  final List<Map<String, dynamic>> hoverCalls = [];

  /// Parameters of every `ext.sanad_client.press_key` call, in order.
  final List<Map<String, dynamic>> pressKeyCalls = [];

  /// Parameters of every `ext.sanad_client.drag` call, in order.
  final List<Map<String, dynamic>> dragCalls = [];

  /// Parameters of every `ext.sanad_client.resize_window` call, in order.
  final List<Map<String, dynamic>> resizeWindowCalls = [];

  /// Parameters of every `ext.sanad_client.scroll` call, in order.
  final List<Map<String, dynamic>> scrollRequests = [];

  /// Parameters of every `ext.sanad_client.inspect_ui` call, in order.
  final List<Map<String, dynamic>> inspectParams = [];

  /// Payload returned for keyed `texts` inspection requests.
  Map<String, dynamic>? textsResult;

  /// Key whose hover enter adds [hoverAdds], modelling a hover-only row action.
  String? mutateOnHoverKey;
  Map<String, dynamic>? hoverAdds;

  /// Overrides the hover enter payload, so a test can model a Client that
  /// reports an obstruction under the pointer.
  Map<String, dynamic>? hoverEnterResult;

  /// Ordered record of driver RPCs, used to prove reveal-before-capture.
  final List<String> rpcOrder = [];

  String? mutateOnTapKey;
  Map<String, dynamic>? tapAdds;
  Map<String, dynamic>? scrollAdds;
  bool requirePresentTargets = false;

  /// Keys that exist but are not inside any Scrollable, modelling the Client's
  /// ordinary (unmarked) scroll failure.
  final Set<String> noScrollableKeys = {};

  /// Overrides the `ext.sanad_client.enter_text` response when set.
  Map<String, dynamic>? enterTextResult;

  /// Overrides the tap extension's payload, so a test can model a Client that
  /// refuses an obscured target instead of dispatching.
  Map<String, dynamic>? tapResult;
  int? appearAfterInspectCalls;
  Map<String, dynamic>? appearElement;
  bool mutateOnInspect = false;
  void Function()? onInspect;

  /// When set, a reveal step moves the element at this index to this y value,
  /// simulating the auto-scroll that must not count as the tap's effect.
  int? revealScrollsTo;

  /// False models an older Client whose isolate does not advertise
  /// `ext.sanad_client.reveal`.
  bool revealAvailable = true;

  /// Delays a non-census inspection, modelling a Client slower than a short
  /// batch default so the transport timeout is observable.
  int inspectDelayMs = 0;
  List<String> typeCensusTypes = const [];

  /// Per-call census payloads, so a test can model a type that stops being
  /// rendered. The last entry repeats once the sequence is exhausted.
  List<List<String>>? typeCensusSequence;
  bool typeCensusTruncated = false;
  int? typeCensusVisitedElements;
  int inspectCalls = 0;
  int typeCensusCalls = 0;
  int scrollCalls = 0;

  int get port => _server.port;

  String get httpUrl => 'http://127.0.0.1:${_server.port}/tok/';

  static Future<_FakeDriverVm> start({
    List<Map<String, dynamic>>? elements,
    String? mutateOnTapKey,
    Map<String, dynamic>? tapAdds,
    int? appearAfterInspectCalls,
    Map<String, dynamic>? appearElement,
    Set<String>? obscuredKeys,
    Map<String, Map<String, dynamic>>? enterTextAdds,
    int? revealScrollsTo,
    List<String>? typeCensusTypes,
    List<List<String>>? typeCensusSequence,
    bool typeCensusTruncated = false,
    int? typeCensusVisitedElements,
    bool revealAvailable = true,
    int inspectDelayMs = 0,
    bool mutateOnInspect = false,
    Map<String, dynamic>? enterTextResult,
    Map<String, dynamic>? tapResult,
    String? mutateOnHoverKey,
    Map<String, dynamic>? hoverAdds,
    Map<String, dynamic>? hoverEnterResult,
    Map<String, dynamic>? scrollAdds,
    bool requirePresentTargets = false,
    Set<String>? noScrollableKeys,
    Map<String, dynamic>? textsResult,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = _FakeDriverVm._(
      server,
      (elements ??
              [
                {'type': 'InkWell', 'key': 'send_message_btn', 'text': 'Send'},
              ])
          .map((element) => Map<String, dynamic>.from(element))
          .toList(),
    );
    fake.mutateOnTapKey = mutateOnTapKey;
    fake.tapAdds = tapAdds;
    fake.scrollAdds = scrollAdds;
    fake.textsResult = textsResult;
    fake.requirePresentTargets = requirePresentTargets;
    if (noScrollableKeys != null) {
      fake.noScrollableKeys.addAll(noScrollableKeys);
    }
    fake.appearAfterInspectCalls = appearAfterInspectCalls;
    fake.appearElement = appearElement;
    fake.revealScrollsTo = revealScrollsTo;
    fake.typeCensusTypes = typeCensusTypes ?? const [];
    fake.typeCensusSequence = typeCensusSequence;
    fake.typeCensusTruncated = typeCensusTruncated;
    fake.typeCensusVisitedElements = typeCensusVisitedElements;
    fake.revealAvailable = revealAvailable;
    fake.inspectDelayMs = inspectDelayMs;
    fake.mutateOnInspect = mutateOnInspect;
    fake.enterTextResult = enterTextResult;
    fake.tapResult = tapResult;
    fake.mutateOnHoverKey = mutateOnHoverKey;
    fake.hoverAdds = hoverAdds;
    fake.hoverEnterResult = hoverEnterResult;
    if (obscuredKeys != null) fake.obscuredKeys.addAll(obscuredKeys);
    if (enterTextAdds != null) fake.enterTextAdds.addAll(enterTextAdds);
    server.listen(fake._handleRequest);
    return fake;
  }

  /// A VM Service error whose details mark the selector target as absent.
  static Map<String, dynamic> _absentError(String message) => {
    'code': -32000,
    'message': message,
    'data': {
      'details': json.encode({'error': message, 'target_absent': true}),
    },
  };

  Future<void> _handleRequest(HttpRequest request) async {
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    final socket = await WebSocketTransformer.upgrade(request);
    _sockets.add(socket);
    socket.listen((message) {
      final rpc = json.decode(message as String) as Map<String, dynamic>;
      final method = rpc['method'] as String;
      final params = Map<String, dynamic>.from(rpc['params'] as Map? ?? {});
      final response = <String, dynamic>{'jsonrpc': '2.0', 'id': rpc['id']};

      switch (method) {
        case 'getVM':
          response['result'] = {
            'isolates': [
              {'id': 'isolates/background'},
              {'id': 'isolates/main'},
            ],
          };
        case 'getIsolate':
          response['result'] = {
            'extensionRPCs': params['isolateId'] == 'isolates/main'
                ? [
                    'ext.sanad_client.inspect_ui',
                    'ext.sanad_client.tap',
                    if (revealAvailable) 'ext.sanad_client.reveal',
                    'ext.sanad_client.enter_text',
                    'ext.sanad_client.scroll',
                    'ext.sanad_client.auth_url',
                    'ext.sanad_client.hover',
                    'ext.sanad_client.press_key',
                    'ext.sanad_client.drag',
                    'ext.sanad_client.resize_window',
                  ]
                : const ['ext.unrelated'],
          };
        case 'ext.sanad_client.inspect_ui':
          rpcOrder.add('inspect');
          inspectCalls++;
          inspectParams.add(Map<String, dynamic>.from(params));
          onInspect?.call();
          if (params['texts'] == 'true') {
            response['result'] =
                textsResult ??
                {
                  'status': 'ok',
                  'count': 0,
                  'max_text_length':
                      int.tryParse(params['max_length'] as String? ?? '') ?? 200,
                  'truncated': false,
                  'texts': const <Map<String, dynamic>>[],
                };
            break;
          }
          if (params['typeCensus'] == 'true') {
            typeCensusCalls++;
            final sequence = typeCensusSequence;
            final types = sequence == null || sequence.isEmpty
                ? typeCensusTypes
                : sequence[typeCensusCalls - 1 < sequence.length
                      ? typeCensusCalls - 1
                      : sequence.length - 1];
            response['result'] = {
              'status': 'ok',
              'types': types,
              'type_count': types.length,
              'truncated': typeCensusTruncated,
              'visited_elements': typeCensusVisitedElements ?? types.length,
            };
            break;
          }
          final appearAt = appearAfterInspectCalls;
          final appeared = appearElement;
          if (appearAt != null &&
              appeared != null &&
              inspectCalls >= appearAt &&
              !_elements.any((element) => element['key'] == appeared['key'])) {
            _elements.add(Map<String, dynamic>.from(appeared));
          }
          if (mutateOnInspect) {
            for (final element in _elements) {
              if (element['key'] == 'idle_label' ||
                  element['text'] != null) {
                element['text'] =
                    'tick-${DateTime.now().microsecondsSinceEpoch}-${_elements.length}';
                break;
              }
            }
          }
          response['result'] = {
            'elements': _elements
                .map((element) => Map<String, dynamic>.from(element))
                .toList(),
          };
        case 'ext.sanad_client.reveal':
          rpcOrder.add('reveal');
          if (!revealAvailable) {
            response['error'] = {'code': -32601, 'message': 'Method not found'};
            break;
          }
          final revealIndex = revealScrollsTo;
          if (revealIndex != null && revealIndex < _elements.length) {
            final element = _elements[revealIndex];
            final bounds = element['bounds'];
            if (bounds is Map) {
              element['bounds'] = {
                'x': bounds['x'],
                'y': revealIndex == 0 ? 12 : 0,
                'width': bounds['width'],
                'height': bounds['height'],
              };
            }
          }
          response['result'] = {
            'status': 'ok',
            'revealed': true,
            'match_count': _elements.length,
          };
        case 'ext.sanad_client.tap':
          rpcOrder.add('tap');
          tapCalls.add(Map<String, dynamic>.from(params));
          final key = params['key'] as String?;
          if (requirePresentTargets && key != null && !_elements.any((element) => element['key'] == key)) {
            response['error'] = _absentError(
              'No matching element found for tap',
            );
            break;
          }
          if (key != null && key == mutateOnTapKey) {
            final adds = tapAdds;
            if (adds != null &&
                !_elements.any((element) => element['key'] == adds['key'])) {
              _elements.add(Map<String, dynamic>.from(adds));
            }
          }
          response['result'] =
              tapResult ??
              {
                'status': 'ok',
                'tapped_at': {'x': 12, 'y': 34},
              };
        case 'ext.sanad_client.press_key':
          pressKeyCalls.add(Map<String, dynamic>.from(params));
          response['result'] = {
            'status': 'ok',
            'key': params['key'],
            'modifiers': const <String>[],
          };
        case 'ext.sanad_client.drag':
          dragCalls.add(Map<String, dynamic>.from(params));
          final dragKey = params['key'] as String?;
          if (requirePresentTargets &&
              dragKey != null &&
              !_elements.any((element) => element['key'] == dragKey)) {
            response['error'] = _absentError(
              'Drag target not found: $dragKey',
            );
            break;
          }
          final dx = double.tryParse(params['dx'] as String? ?? '') ?? 0.0;
          final dy = double.tryParse(params['dy'] as String? ?? '') ?? 0.0;
          response['result'] = {
            'status': 'ok',
            'x': 12.0,
            'y': 34.0,
            'to_x': 12.0 + dx,
            'to_y': 34.0 + dy,
            'dx': dx,
            'dy': dy,
            'duration_ms':
                int.tryParse(params['duration_ms'] as String? ?? '') ?? 300,
          };
        case 'ext.sanad_client.resize_window':
          resizeWindowCalls.add(Map<String, dynamic>.from(params));
          response['result'] = {
            'status': 'ok',
            'x': double.tryParse(params['x'] ?? '') ?? 0,
            'y': double.tryParse(params['y'] ?? '') ?? 0,
            'width': double.tryParse(params['width'] ?? '') ?? 0,
            'height': double.tryParse(params['height'] ?? '') ?? 0,
          };
        case 'ext.sanad_client.hover':
          rpcOrder.add('hover');
          hoverCalls.add(Map<String, dynamic>.from(params));
          final phase = params['phase'] as String? ?? 'enter';
          if (phase == 'exit') {
            response['result'] = {
              'status': 'ok',
              'phase': 'exit',
              'pointer': int.tryParse(params['pointer'] as String? ?? ''),
            };
            break;
          }
          final hoverKey = params['key'] as String?;
          if (requirePresentTargets && hoverKey != null && !_elements.any((element) => element['key'] == hoverKey)) {
            response['error'] = _absentError(
              'No matching element found to hover',
            );
            break;
          }
          if (hoverKey != null && hoverKey == mutateOnHoverKey) {
            final adds = hoverAdds;
            if (adds != null &&
                !_elements.any((element) => element['key'] == adds['key'])) {
              _elements.add(Map<String, dynamic>.from(adds));
            }
          }
          response['result'] =
              hoverEnterResult ??
              {
                'status': 'ok',
                'phase': 'enter',
                'pointer': int.tryParse(params['pointer'] as String? ?? ''),
                'ms': int.tryParse(params['ms'] as String? ?? ''),
                'position': {'x': 12, 'y': 34},
              };
        case 'ext.sanad_client.enter_text':
          final key = params['key'] as String?;
          if (requirePresentTargets &&
              key != null &&
              !_elements.any((element) => element['key'] == key)) {
            response['error'] = _absentError('Text input key not found: $key');
            break;
          }
          final text = params['text'] as String? ?? '';
          enteredTexts.add(text);
          if (key != null && !obscuredKeys.contains(key)) {
            for (final element in _elements) {
              if (element['key'] == key) {
                element['text'] = text;
              }
            }
          }
          final adds = key == null ? null : enterTextAdds[key];
          if (adds != null &&
              !_elements.any((element) => element['key'] == adds['key'])) {
            _elements.add(Map<String, dynamic>.from(adds));
          }
          response['result'] = enterTextResult ?? {'status': 'ok'};
        case 'ext.sanad_client.scroll':
          scrollCalls++;
          scrollRequests.add(Map<String, dynamic>.from(params));
          final scrollKey = params['key'] as String?;
          if (requirePresentTargets &&
              scrollKey != null &&
              !_elements.any((element) => element['key'] == scrollKey)) {
            response['error'] = _absentError(
              'Scrollable target key not found: $scrollKey',
            );
            break;
          }
          if (scrollKey != null && noScrollableKeys.contains(scrollKey)) {
            // The key matched but has no Scrollable: an ordinary failure with
            // the same message shape, never marked as absence.
            response['error'] = {
              'code': -32000,
              'message': 'No Scrollable found',
            };
            break;
          }
          final adds = scrollAdds;
          if (adds != null &&
              !_elements.any((element) => element['key'] == adds['key'])) {
            _elements.add(Map<String, dynamic>.from(adds));
          }
          response['result'] = {
            'status': 'ok',
            'offset': 0.0,
            'min_extent': 0.0,
            'max_extent': 100.0,
          };
        case 'ext.sanad_client.auth_url':
          response['result'] = const {
            'status': 'ok',
            'auth_url': 'https://portal.example.test/authorize',
          };
        default:
          response['error'] = {
            'code': -32601,
            'message': 'Method not found',
          };
      }
      final delayMs =
          method == 'ext.sanad_client.inspect_ui' &&
              params['typeCensus'] != 'true'
          ? inspectDelayMs
          : 0;
      if (delayMs > 0) {
        Timer(
          Duration(milliseconds: delayMs),
          () => socket.add(json.encode(response)),
        );
      } else {
        socket.add(json.encode(response));
      }
    });
  }

  Future<void> close() async {
    for (final socket in _sockets) {
      await socket.close();
    }
    await _server.close(force: true);
  }
}

class _FakeVmService {
  _FakeVmService._(
    this._server, {
    required this.extensionResult,
    required this.extensionError,
    required this.advertiseExtension,
    required this.extensionName,
    required this.extraExtensions,
    required this.hangExtension,
  });

  final HttpServer _server;
  final Map<String, dynamic>? extensionResult;
  final String? extensionError;
  final bool advertiseExtension;

  /// Accept the extension request but never answer it, to exercise timeouts.
  final bool hangExtension;

  /// Extension this fake advertises and answers.
  final String extensionName;

  /// Additional extension methods (for example `inspect_ui`) with fixed results.
  final Map<String, Map<String, dynamic>> extraExtensions;
  final List<WebSocket> _sockets = [];
  final List<String> authUrlIsolateIds = [];

  /// Parameters of every call to [extensionName], in order.
  final List<Map<String, dynamic>> extensionCalls = [];

  String get httpUrl => 'http://127.0.0.1:${_server.port}/';

  static Future<_FakeVmService> start({
    Map<String, dynamic>? extensionResult,
    String? extensionError,
    bool advertiseExtension = true,
    String extensionName = 'ext.sanad_client.auth_url',
    Map<String, Map<String, dynamic>> extraExtensions = const {},
    bool hangExtension = false,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final service = _FakeVmService._(
      server,
      extensionResult: extensionResult,
      extensionError: extensionError,
      advertiseExtension: advertiseExtension,
      extensionName: extensionName,
      extraExtensions: extraExtensions,
      hangExtension: hangExtension,
    );
    server.listen(service._handleRequest);
    return service;
  }

  Future<void> _handleRequest(HttpRequest request) async {
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    final socket = await WebSocketTransformer.upgrade(request);
    _sockets.add(socket);
    socket.listen((message) {
      final rpc = json.decode(message as String) as Map<String, dynamic>;
      final method = rpc['method'] as String;
      final params = Map<String, dynamic>.from(rpc['params'] as Map? ?? {});
      final response = <String, dynamic>{'jsonrpc': '2.0', 'id': rpc['id']};

      switch (method) {
        case 'getVM':
          response['result'] = {
            'isolates': [
              {'id': 'isolates/background'},
              {'id': 'isolates/main'},
            ],
          };
        case 'getIsolate':
          response['result'] = {
            'extensionRPCs': advertiseExtension && params['isolateId'] == 'isolates/main'
                ? [extensionName, ...extraExtensions.keys]
                : ['ext.unrelated'],
          };
        default:
          if (extraExtensions.containsKey(method)) {
            response['result'] = extraExtensions[method];
          } else if (method == extensionName) {
            extensionCalls.add(params);
            authUrlIsolateIds.add(params['isolateId'] as String);
            if (hangExtension) return;
            if (extensionError != null) {
              response['error'] = {
                'code': -32000,
                'message': 'Service extension failed',
                'data': {
                  'details': json.encode({'error': extensionError}),
                },
              };
            } else {
              response['result'] = extensionResult;
            }
          } else {
            response['error'] = {
              'code': -32601,
              'message': 'Method not found',
            };
          }
      }
      // The client can finish or time out a probe and close the socket while
      // a response is still in flight; that close is not a test failure.
      if (socket.readyState != WebSocket.open) return;
      try {
        socket.add(json.encode(response));
      } on StateError {
        // Closed between the readyState check and add.
      }
    }, onError: (_) {});
  }

  Future<void> close() async {
    for (final socket in _sockets) {
      try {
        await socket.close();
      } on StateError {
        // Already closed by the client.
      }
    }
    await _server.close(force: true);
  }
}

/// Minimal rendered-tree node used to exercise the bounded type census walk.
class _CensusNode {
  _CensusNode(this.label, [this.children = const []]);

  final String label;
  final List<_CensusNode> children;
}
