/// Plan 252e: the three reserved background arguments are advertised by one
/// shared wrapper, read with their defaults, clamped with a note, and stripped
/// before any tool runs.
library;

import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/background_call_arguments.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:test/test.dart';

class _SpecTool extends SpecBackedTool {
  _SpecTool(
    this.toolSpec, {
    this.backgroundCapable = false,
    this.backgroundWording = BackgroundCallArguments.commandWording,
  });

  @override
  final LocalToolSpec toolSpec;

  @override
  final bool backgroundCapable;

  @override
  final BackgroundWording backgroundWording;

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => ToolExecutionResult.text('ok');

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => 'ok';
}

LocalToolSpec _spec({
  String name = 'long_tool',
  Map<String, dynamic> execution = const {'target': 'local_runtime'},
}) => LocalToolSpec(
  name: name,
  displayName: name,
  description: 'Runs one long thing.',
  inputSchema: const {
    'type': 'object',
    'properties': {
      'path': {'type': 'string'},
    },
    'required': ['path'],
    'additionalProperties': false,
  },
  source: const {'type': 'builtin_local', 'id': 'sanad-agent'},
  category: 'core',
  workspaceRequired: false,
  approval: const {'mode': 'default', 'sensitive': false},
  execution: execution,
);

void main() {
  group('BackgroundCallArguments', () {
    test('strips exactly the three reserved names and keeps the rest', () {
      final stripped = BackgroundCallArguments.stripped(const {
        'path': '/tmp/x',
        'background': true,
        'background_after_ms': 5000,
        'timeout_ms': 9000,
      });

      expect(stripped, {'path': '/tmp/x'});
    });

    test('an ordinary call keeps its own argument map', () {
      final arguments = <String, dynamic>{'path': '/tmp/x'};
      expect(
        identical(BackgroundCallArguments.stripped(arguments), arguments),
        isTrue,
      );
    });

    test('defaults: not in the background, move after 60 seconds, no limit',
        () {
      final options = BackgroundCallArguments.read(const {'path': '/tmp/x'});

      expect(options.startsInBackground, isFalse);
      expect(options.moveAfter, const Duration(seconds: 60));
      expect(options.timeout, isNull);
      expect(options.notes, isEmpty);
    });

    test('the spec default applies and an explicit value wins', () {
      const execution = {'background_after_ms': 5000};

      expect(
        BackgroundCallArguments.read(const {}, execution: execution).moveAfter,
        const Duration(seconds: 5),
      );
      expect(
        BackgroundCallArguments.read(
          const {'background_after_ms': 7000},
          execution: execution,
        ).moveAfter,
        const Duration(seconds: 7),
      );
    });

    test('background true ignores the wait and never clamps it', () {
      final options = BackgroundCallArguments.read(const {
        'background': true,
        'background_after_ms': 999999999,
      });

      expect(options.startsInBackground, isTrue);
      expect(options.moveAfter, BackgroundCallArguments.defaultMoveAfter);
      expect(options.notes, isEmpty);
    });

    test('an out-of-range value is clamped and the note says so', () {
      final tooSmall = BackgroundCallArguments.read(const {
        'background_after_ms': 10,
      });
      expect(tooSmall.moveAfter, const Duration(seconds: 1));
      expect(
        tooSmall.notes,
        ['background_after_ms was clamped to 1000 ms (allowed 1000..600000).'],
      );

      final tooBig = BackgroundCallArguments.read(const {
        'background_after_ms': 999999999,
      });
      expect(tooBig.moveAfter, const Duration(minutes: 10));
      expect(tooBig.notes.single, contains('clamped to 600000 ms'));

      final zeroTimeout = BackgroundCallArguments.read(const {
        'timeout_ms': 0,
      });
      expect(zeroTimeout.timeout, const Duration(milliseconds: 1));
      expect(zeroTimeout.notes, ['timeout_ms was clamped to 1 ms.']);
    });

    test('numeric strings from the wire are read like numbers', () {
      final options = BackgroundCallArguments.read(const {
        'background': 'true',
        'timeout_ms': '2500',
      });

      expect(options.startsInBackground, isTrue);
      expect(options.timeout, const Duration(milliseconds: 2500));
    });

    test('withoutReserved keeps the call identity', () {
      final call = ToolCall(
        id: 'call-1',
        name: 'long_tool',
        arguments: const {'path': 'a', 'background': true},
      );

      final stripped = BackgroundCallArguments.withoutReserved(call);

      expect(stripped.id, 'call-1');
      expect(stripped.name, 'long_tool');
      expect(stripped.arguments, {'path': 'a'});
    });
  });

  group('the shared wrapper advertises the parameters', () {
    const exactTexts = {
      'background':
          'Start in the background now and return at once: for a server, a '
          'watcher, or work whose result you do not need now. Its result '
          'arrives here by itself when it ends.',
      'background_after_ms':
          'How long this reply waits for the command, in milliseconds. If it '
          'is still running after that, it continues in the background and '
          'its result arrives here when it ends. Use a higher value only when '
          'you can do nothing useful without the result. When omitted, the '
          'default is 60000 (one minute); allowed range 1000..600000.',
      'timeout_ms':
          'Optional. Stop the command after this many milliseconds in total, '
          'in the background too. Leave it out unless the command must be '
          'stopped; a command without it runs until it ends or is stopped.',
    };

    test('a capable tool gets the three exact parameters and the sentence',
        () {
      final base = _spec();
      final registry = ToolsRegistry()
        ..registerTool(_SpecTool(base, backgroundCapable: true));

      final spec = registry.getSpec('long_tool')!;
      final properties =
          spec.inputSchema['properties'] as Map<String, dynamic>;

      expect(properties.keys, containsAll(exactTexts.keys));
      for (final entry in exactTexts.entries) {
        expect(
          (properties[entry.key] as Map)['description'],
          entry.value,
          reason: entry.key,
        );
      }
      expect(
        spec.description,
        'Runs one long thing. A long command moves to the background by '
        'itself. Never add &, nohup or sleep, and never check repeatedly '
        'whether it has finished.',
      );
      expect(spec.execution, base.execution);

      // A spec that declares its own defaults is read from that map.
      final declared = _spec(
        name: 'declared_tool',
        execution: const {
          'target': 'local_runtime',
          'background_after_ms': 5000,
        },
      );
      final registryWithDefault = ToolsRegistry()
        ..registerTool(_SpecTool(declared, backgroundCapable: true));
      expect(
        registryWithDefault.getSpec('declared_tool')!.execution['background_after_ms'],
        5000,
      );
    });

    test('a tool that supplies its wording gets its own texts and no suffix',
        () {
      final base = _spec(name: 'question_tool');
      final registry = ToolsRegistry()
        ..registerTool(
          _SpecTool(
            base,
            backgroundCapable: true,
            backgroundWording: BackgroundCallArguments.questionWording,
          ),
        );

      final spec = registry.getSpec('question_tool')!;
      final properties =
          spec.inputSchema['properties'] as Map<String, dynamic>;
      final question = BackgroundCallArguments.questionWording;

      expect(
        (properties['background'] as Map)['description'],
        question.background,
      );
      expect(
        (properties['background_after_ms'] as Map)['description'],
        '${question.backgroundAfterMs} '
        '${BackgroundCallArguments.defaultRangeSentence}',
      );
      expect(
        (properties['timeout_ms'] as Map)['description'],
        question.timeoutMs,
      );
      expect(spec.description, base.description);
    });

    test('a tool that does not opt in keeps its own spec untouched', () {
      final original = _spec();
      final registry = ToolsRegistry()..registerTool(_SpecTool(original));

      final spec = registry.getSpec('long_tool')!;

      expect(spec.inputSchema, original.inputSchema);
      expect(spec.description, original.description);
      expect(spec.execution, original.execution);
    });

    test('delegated turns hide background args and companion tool in schemas',
        () {
      final base = _spec(
        execution: const {
          'target': 'local_runtime',
          'background': true,
          'background_after_ms': 5000,
        },
      );
      final companion = _spec(name: BackgroundCallArguments.companionToolName);
      final registry = ToolsRegistry()
        ..registerTool(_SpecTool(base, backgroundCapable: true))
        ..registerTool(_SpecTool(companion))
        ..applyBackgroundToolsAllowed(false);

      expect(registry.getSpec(BackgroundCallArguments.companionToolName), isNull);
      expect(registry.getTool(BackgroundCallArguments.companionToolName), isNull);
      expect(
        registry.payloadSchemas.map((schema) => schema.name),
        ['long_tool'],
      );
      final schema = registry.payloadSchemas.single;
      final properties =
          schema.parameters['properties'] as Map<String, dynamic>;
      expect(properties.keys, isNot(contains('background')));
      expect(properties.keys, isNot(contains('background_after_ms')));
      expect(properties.keys, contains('timeout_ms'));
      expect(schema.description, base.description);

      final copied = registry.copy();
      expect(copied.backgroundToolsAllowed, isFalse);
      expect(copied.getSpec(BackgroundCallArguments.companionToolName), isNull);

      final options = BackgroundCallArguments.read(
        const {
          'background': true,
          'background_after_ms': 5000,
          'timeout_ms': 2000,
        },
        execution: base.execution,
        backgroundAllowed: false,
      );
      expect(options.startsInBackground, isFalse);
      expect(options.hasExplicitMoveAfter, isFalse);
      expect(options.timeout, const Duration(milliseconds: 2000));
      expect(options.notes, [
        'background is not available in this turn; ignored.',
        'background_after_ms is not available in this turn; ignored.',
      ]);
    });
  });
}
