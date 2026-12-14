import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tool_groups.dart';
import 'package:test/test.dart';

LocalToolSpec _spec({
  required String name,
  required String category,
  String? serverName,
  Map<String, dynamic> source = const {
    'type': 'builtin_local',
    'id': 'sanad-agent',
  },
}) => LocalToolSpec(
  name: name,
  displayName: name,
  description: 'Test tool.',
  inputSchema: const {'type': 'object'},
  source: source,
  category: category,
  workspaceRequired: false,
  approval: const {'mode': 'default', 'sensitive': false},
  execution: const {'target': 'local_runtime'},
  serverName: serverName,
);

void main() {
  group('core group classification', () {
    test('derives membership from the declared category', () {
      expect(
        ToolGroups.coreGroupForCategory('workspace_io'),
        ToolGroups.files,
      );
      expect(
        ToolGroups.coreGroupForCategory('workspace_search'),
        ToolGroups.files,
      );
      expect(
        ToolGroups.coreGroupForCategory('shell_execution'),
        ToolGroups.shell,
      );
      expect(ToolGroups.coreGroupForCategory('web'), ToolGroups.webSearch);
      expect(
        ToolGroups.coreGroupForCategory('system_control'),
        ToolGroups.computerUse,
      );
      // A declared but ungrouped family joins no group.
      expect(ToolGroups.coreGroupForCategory('system'), isNull);
      expect(ToolGroups.coreGroupForCategory('skills'), isNull);
      expect(ToolGroups.coreGroupForCategory('not_a_category'), isNull);
      expect(ToolGroups.coreGroupForCategory(null), isNull);
    });

    test('connector membership comes from the server namespace', () {
      final connector = _spec(
        name: 'mcp__demo__read',
        category: 'mcp',
        serverName: 'demo',
        source: const {'type': 'mcp_server', 'id': 'demo'},
      );
      expect(ToolGroups.connectorName(connector), 'demo');
      expect(ToolGroups.coreGroupForCategory(connector.category), isNull);
      expect(
        ToolGroups.connectorName(_spec(name: 'file_read', category: 'workspace_io')),
        isNull,
      );
    });

    test('every core tool count is declared, and every group has members', () {
      for (final groupId in ToolGroups.coreGroupIds) {
        expect(
          ToolGroups.declaredToolCount(groupId),
          greaterThan(0),
          reason: '$groupId must be a group a tool actually declares',
        );
      }
      // The declared inventory is exactly the core classification, so a count is
      // never taken from a tool family that belongs to no group.
      for (final entry in ToolGroups.declaredCoreTools.entries) {
        expect(
          ToolGroups.coreGroupForCategory(entry.value),
          isNotNull,
          reason: '${entry.key} declares an ungrouped category',
        );
      }
    });
  });

  group('tool group policy document', () {
    test('a workspace with no block disables nothing', () {
      final policy = ToolGroupPolicy.fromDocument(const {});
      expect(policy.isEmpty, isTrue);
      expect(policy.failClosed, isFalse);
      expect(policy.isGroupEnabled(ToolGroups.shell), isTrue);
    });

    test('round-trips the switched-off set and keeps other settings', () {
      const otherSettings = <String, dynamic>{
        'some_other_setting': {'kept': true},
      };
      final policy = ToolGroupPolicy.empty
          .withGroup(ToolGroups.shell, enabled: false)
          .withGroup(ToolGroups.computerUse, enabled: false);
      final written = policy.writeInto(otherSettings);

      expect(written['some_other_setting'], {'kept': true});
      final stored = Map<String, dynamic>.from(written['tool_groups'] as Map);
      expect(stored['version'], ToolGroupPolicy.schemaVersion);
      expect(stored['disabled'], [ToolGroups.computerUse, ToolGroups.shell]);

      final reread = ToolGroupPolicy.fromDocument(written);
      expect(reread.failClosed, isFalse);
      expect(reread.isGroupEnabled(ToolGroups.shell), isFalse);
      expect(reread.isGroupEnabled(ToolGroups.computerUse), isFalse);
      expect(reread.isGroupEnabled(ToolGroups.files), isTrue);
    });

    test('an unversioned block is not guessed at', () {
      final policy = ToolGroupPolicy.fromDocument(const {
        'tool_groups': {'disabled': ['shell']},
      });
      expect(policy.failClosed, isTrue);
      // Failing closed means every group it describes is off, not that the
      // document is ignored.
      for (final groupId in ToolGroups.coreGroupIds) {
        expect(policy.isGroupEnabled(groupId), isFalse);
      }
    });

    test('a newer or malformed block never widens access', () {
      for (final block in <Object>[
        {'version': ToolGroupPolicy.schemaVersion + 1, 'disabled': <String>[]},
        {'version': 0, 'disabled': <String>[]},
        {'version': 'one', 'disabled': <String>[]},
        {'version': ToolGroupPolicy.schemaVersion, 'disabled': 'shell'},
        {'version': ToolGroupPolicy.schemaVersion, 'disabled': [1]},
        'not a document',
      ]) {
        final policy = ToolGroupPolicy.fromDocument({'tool_groups': block});
        expect(policy.failClosed, isTrue, reason: 'block: $block');
        expect(policy.isGroupEnabled(ToolGroups.shell), isFalse);
      }
    });

    test('a write over an unreadable document is refused, not narrowed', () {
      final policy = ToolGroupPolicy.fromDocument(const {
        'tool_groups': {
          'version': ToolGroupPolicy.schemaVersion + 1,
          'disabled': ['shell'],
        },
      });
      expect(
        () => policy.writeInto(const {}),
        throwsA(isA<ToolGroupDocumentException>()),
      );
    });

    test('an id this build cannot name is kept and named as unresolved', () {
      final policy = ToolGroupPolicy.fromDocument(const {
        'tool_groups': {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': ['shell', 'memory'],
        },
      });
      expect(policy.failClosed, isFalse);
      expect(policy.isGroupEnabled(ToolGroups.shell), isFalse);
      expect(policy.unresolvedGroupIds, {'memory'});

      // The unclassified id survives the next write, so a newer build's decision
      // is never dropped by this one.
      final rewritten = policy.withGroup(ToolGroups.files, enabled: false);
      expect(
        (rewritten.toDocument()['disabled'] as List).toSet(),
        {'shell', 'memory', 'files'},
      );
    });
  });

  group('policy enforcement over a tool spec', () {
    test('an untouched workspace offers everything, as before', () {
      const policy = ToolGroupPolicy.empty;
      for (final category in [
        'workspace_io',
        'shell_execution',
        'web',
        'system_control',
        'system',
        'not_a_category',
      ]) {
        expect(
          policy.allows(_spec(name: 'tool_$category', category: category)),
          isTrue,
        );
      }
    });

    test('a switched-off group removes exactly its own tools', () {
      final policy = ToolGroupPolicy.empty.withGroup(
        ToolGroups.shell,
        enabled: false,
      );
      expect(
        policy.allows(_spec(name: 'shell_execute', category: 'shell_execution')),
        isFalse,
      );
      expect(
        policy.allows(_spec(name: 'file_read', category: 'workspace_io')),
        isTrue,
      );
      expect(
        policy.allows(_spec(name: 'web_search', category: 'web')),
        isTrue,
      );
    });

    test('an unclassified family is not enabled while a group is off', () {
      final policy = ToolGroupPolicy.empty.withGroup(
        ToolGroups.files,
        enabled: false,
      );
      expect(
        policy.allows(_spec(name: 'system_ask_user', category: 'system')),
        isTrue,
        reason: 'a known ungrouped family stays available',
      );
      expect(
        policy.allows(_spec(name: 'captured_desktop_tool', category: 'desktop')),
        isFalse,
        reason: 'a category the build cannot place fails closed',
      );
      // A connector tool keeps its own owner.
      expect(
        policy.allows(
          _spec(
            name: 'mcp__demo__read',
            category: 'mcp',
            serverName: 'demo',
            source: const {'type': 'mcp_server', 'id': 'demo'},
          ),
        ),
        isTrue,
      );
    });
  });
}
