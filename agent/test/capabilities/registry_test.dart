import 'package:test/test.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/capabilities/tools/schedule_task_tool.dart';

class MockTool extends SpecBackedTool {
  @override
  LocalToolSpec get toolSpec => const LocalToolSpec(
    name: 'mock_tool',
    displayName: 'Mock Tool',
    description: 'A mock tool for testing',
    inputSchema: {},
    source: {'type': 'test', 'id': 'mock'},
    category: 'testing',
    workspaceRequired: false,
    approval: {'mode': 'default', 'sensitive': false},
    execution: {'target': 'local_runtime'},
  );
  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    return 'success: ${args['input'] ?? ''}';
  }
}

void main() {
  group('ToolsRegistry', () {
    late ToolsRegistry registry;
    late MockTool mockTool;

    setUp(() {
      registry = ToolsRegistry();
      mockTool = MockTool();
    });

    test('should register and retrieve a tool', () {
      registry.registerTool(mockTool);
      expect(registry.getTool('mock_tool'), equals(mockTool));
      expect(registry.getSpec('mock_tool')?.category, equals('testing'));
      expect(registry.allTools.length, 1);
    });

    test('should return null for non-existent tool', () {
      expect(registry.getTool('invalid'), isNull);
    });

    test('should execute tool through registry reference', () async {
      registry.registerTool(mockTool);
      final tool = registry.getTool('mock_tool');
      final result = await tool!.execute({'input': 'hello'});
      expect(result, 'success: hello');
    });

    test('should expose the model-facing payload without runtime metadata', () {
      registry.registerTool(mockTool);

      final payload = registry.payloadTools.single.schema.toJson();

      expect(payload, equals({
        'name': 'mock_tool',
        'description': 'A mock tool for testing',
        'parameters': <String, dynamic>{},
      }));
      expect(payload.containsKey('approval'), isFalse);
      expect(payload.containsKey('permissions'), isFalse);
      expect(payload.containsKey('source'), isFalse);
      expect(payload.containsKey('execution'), isFalse);
      expect(registry.payloadSpecs.single.name, 'mock_tool');
      expect(registry.deferredSpecs, isEmpty);
    });

    test('should keep runtime metadata out of ToolSchema', () {
      final schema = mockTool.schema;

      expect(schema.name, 'mock_tool');
      expect(schema.description, 'A mock tool for testing');
      expect(schema.parameters, isEmpty);
      expect(schema.toJson().containsKey('approval'), isFalse);
      expect(schema.toJson().containsKey('permissions'), isFalse);
      expect(schema.toJson().containsKey('source'), isFalse);
      expect(schema.toJson().containsKey('execution'), isFalse);
    });

    test('lookup-only alias resolves tool, spec, and replay safety while catalog stays single', () {
      final scheduleTool = ScheduleTaskTool();
      registry.registerTool(scheduleTool);

      // 1. Alias lookup resolves correctly
      expect(registry.getTool('schedule_task'), same(scheduleTool));
      expect(registry.getTool('list_scheduled_tasks'), same(scheduleTool));
      expect(registry.getSpec('list_scheduled_tasks')?.name, 'schedule_task');
      expect(registry.isRestartReplaySafe('list_scheduled_tasks'), isFalse);

      // 2. Catalog stays single: alias does not create a second tool or spec entry
      expect(registry.allTools.length, 1);
      expect(registry.allSpecs.length, 1);
      expect(registry.payloadTools.length, 1);
      expect(registry.payloadTools.single.schema.name, 'schedule_task');
      expect(
        registry.payloadSpecs.map((spec) => spec.name),
        contains('schedule_task'),
      );
      expect(
        registry.payloadSpecs.map((spec) => spec.name),
        isNot(contains('list_scheduled_tasks')),
      );
      expect(
        registry.deferredSpecs.map((spec) => spec.name),
        isNot(contains('list_scheduled_tasks')),
      );

      // 3. Cloning registry preserves the lookup-only alias
      final clone = registry.copy();
      expect(clone.getTool('list_scheduled_tasks'), isNotNull);
      expect(clone.allTools.length, 1);
    });
  });
}
