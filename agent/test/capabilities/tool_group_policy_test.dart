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
  group('agent-owned group classification', () {
    test('derives membership from the live spec, by name then category', () {
      expect(
        ToolGroups.groupIdForSpec(_spec(name: 'file_read', category: 'workspace_io')),
        ToolGroups.files,
      );
      expect(
        ToolGroups.groupIdForSpec(
          _spec(name: 'search_grep', category: 'workspace_search'),
        ),
        ToolGroups.files,
      );
      expect(
        ToolGroups.groupIdForSpec(
          _spec(name: 'shell_execute', category: 'shell_execution'),
        ),
        ToolGroups.shell,
      );
      expect(
        ToolGroups.groupIdForSpec(_spec(name: 'web_fetch', category: 'web')),
        ToolGroups.webSearch,
      );
      expect(
        ToolGroups.groupIdForSpec(
          _spec(name: 'system_mouse', category: 'system_control'),
        ),
        ToolGroups.computerUse,
      );
      // A broad declared category is refined by the tool's own name.
      expect(
        ToolGroups.groupIdForSpec(_spec(name: 'memory', category: 'core')),
        ToolGroups.planningMemory,
      );
      expect(
        ToolGroups.groupIdForSpec(
          _spec(name: 'system_ask_user', category: 'system'),
        ),
        ToolGroups.interactionSecrets,
      );
      expect(
        ToolGroups.groupIdForSpec(
          _spec(name: 'background_task', category: 'system'),
        ),
        'background_tasks',
      );
      expect(
        ToolGroups.groupIdForSpec(
          _spec(name: 'host_capability_discovery', category: 'host_discovery'),
        ),
        ToolGroups.hostPlatform,
      );
      expect(
        ToolGroups.groupIdForSpec(
          _spec(name: 'tool_describe', category: 'tool_discovery'),
        ),
        ToolGroups.discovery,
      );
      // A platform tool belongs to the host/platform group.
      expect(
        ToolGroups.groupIdForSpec(
          _spec(
            name: 'client_capture',
            category: 'platform',
            source: const {'type': 'platform', 'id': 'client'},
          ),
        ),
        ToolGroups.hostPlatform,
      );
    });

    test('every agent tool lands in a group, and nothing disappears', () {
      for (final entry in ToolGroups.declaredTools.entries) {
        expect(
          ToolGroups.groupIdForSpec(
            ToolGroups.declaredSpec(entry.key, entry.value),
          ),
          isNotNull,
          reason: '${entry.key} must be classified',
        );
      }
      // A category this build has never seen is still controllable.
      expect(
        ToolGroups.groupIdForSpec(
          _spec(name: 'brand_new_tool', category: 'not_a_category'),
        ),
        ToolGroups.other,
      );
    });

    test('connector membership comes from the server namespace', () {
      final connector = _spec(
        name: 'mcp__demo__read',
        category: 'mcp',
        serverName: 'demo',
        source: const {'type': 'mcp_server', 'id': 'demo'},
      );
      expect(ToolGroups.connectorName(connector), 'demo');
      expect(ToolGroups.groupForSpec(connector), isNull);
      expect(
        ToolGroups.connectorName(_spec(name: 'file_read', category: 'workspace_io')),
        isNull,
      );
    });

    test('group kinds are agent-owned and fixed', () {
      const allTogether = {ToolGroups.discovery, 'background_tasks'};
      for (final group in ToolGroups.catalog) {
        expect(
          group.kind,
          allTogether.contains(group.id)
              ? ToolGroupKind.allTogether
              : ToolGroupKind.perTool,
          reason: group.id,
        );
      }
      expect(ToolGroupKind.fromWire('all_together'), ToolGroupKind.allTogether);
      expect(ToolGroupKind.fromWire('made_up'), isNull);
    });

    test('a document that switched off all three old secret tools keeps the one off', () {
      const oldNames = [
        'system_request_secret',
        'system_list_secrets',
        'system_delete_secret',
      ];
      ToolGroupPolicy read(List<String> disabled) =>
          ToolGroupPolicy.fromDocument({
            'tool_groups': {
              'version': 3,
              'disabled': <String>[],
              'disabled_tools': disabled,
            },
          });

      expect(read(oldNames).isToolKeyEnabled('system_secrets'), isFalse);
      expect(read(oldNames.sublist(0, 2)).isToolKeyEnabled('system_secrets'), isTrue);
      expect(read(const []).isToolKeyEnabled('system_secrets'), isTrue);

      // Turning it back on clears the old names that would keep it off.
      final on = read(oldNames).withTool('system_secrets', enabled: true);
      expect(on.isToolKeyEnabled('system_secrets'), isTrue);
      // The old decisions also narrow a new workspace to off until changed.
      final narrowed = read(oldNames.sublist(0, 1)).narrowedBy(
        read(oldNames.sublist(1)),
      );
      expect(narrowed.isToolKeyEnabled('system_secrets'), isFalse);
    });

    test('background tools are one all-together group stored documents keep on', () {
      final group = ToolGroups.byId('background_tasks')!;
      expect(group.kind, ToolGroupKind.allTogether);
      expect(group.copyKey, 'tool_group.background_tasks');
      expect(group.toolNames, {'background_task'});
      expect(ToolGroups.declaredTools['background_task'], isNotNull);
      expect(ToolGroups.declaredToolCount('background_tasks'), 1);
      expect(
        ToolGroups.groupIdForSpec(
          _spec(name: 'system_secrets', category: 'system'),
        ),
        ToolGroups.interactionSecrets,
      );
      expect(ToolGroups.declaredToolCount(ToolGroups.interactionSecrets), 2);

      // A stored document from before this group existed never mentions it and
      // must keep it on, at the same schema version.
      final stored = ToolGroupPolicy.fromDocument(const {
        'tool_groups': {
          'version': 3,
          'disabled': ['shell'],
        },
      });
      expect(stored.failClosed, isFalse);
      expect(stored.isGroupEnabled('background_tasks'), isTrue);
      expect(
        stored.allowsSpec(_spec(name: 'background_task', category: 'system')),
        isTrue,
      );

      // Switching it off is stored in the existing group set, so the version
      // stays as it is and the round trip is exact.
      final off = stored.withGroup('background_tasks', enabled: false);
      expect(off.toDocument()['version'], 3);
      final reread = ToolGroupPolicy.fromDocument({
        'tool_groups': off.toDocument(),
      });
      expect(reread.failClosed, isFalse);
      expect(reread.isGroupEnabled('background_tasks'), isFalse);
      expect(
        reread.allowsSpec(_spec(name: 'background_task', category: 'system')),
        isFalse,
      );
      expect(reread.isGroupEnabled(ToolGroups.interactionSecrets), isTrue);
    });

    test('every group has a copy key, an English fallback, and members', () {
      final copyKeys = <String>{};
      for (final group in ToolGroups.catalog) {
        expect(group.copyKey, isNotEmpty);
        expect(copyKeys.add(group.copyKey), isTrue, reason: 'duplicate key');
        expect(group.title, isNotEmpty);
        expect(group.description, isNotEmpty);
        if (group.id == ToolGroups.other) continue;
        expect(
          ToolGroups.declaredToolCount(group.id),
          greaterThan(0),
          reason: '${group.id} must be a group a tool actually declares',
        );
      }
    });
  });

  group('tool control document', () {
    test('a scope with no block disables nothing', () {
      final policy = ToolGroupPolicy.fromDocument(const {});
      expect(policy.isEmpty, isTrue);
      expect(policy.failClosed, isFalse);
      expect(policy.isGroupEnabled(ToolGroups.shell), isTrue);
      expect(policy.allowsSkill('graphify'), isTrue);
      expect(policy.allowsConnector('github'), isTrue);
    });

    test('round-trips every stored set and keeps other settings', () {
      const otherSettings = <String, dynamic>{
        'some_other_setting': {'kept': true},
      };
      final policy = ToolGroupPolicy.empty
          .withGroup(ToolGroups.shell, enabled: false)
          .withTool('web_fetch', enabled: false)
          .withSkill('graphify', enabled: false)
          .withConnector('github', enabled: false);
      final written = policy.writeInto(otherSettings);

      expect(written['some_other_setting'], {'kept': true});
      final stored = Map<String, dynamic>.from(
        written[ToolGroupPolicy.documentKey] as Map,
      );
      expect(stored['version'], ToolGroupPolicy.schemaVersion);
      expect(stored['disabled'], [ToolGroups.shell]);
      expect(stored['disabled_tools'], ['web_fetch']);
      expect(stored['disabled_skills'], ['graphify']);
      expect(stored['disabled_connectors'], ['github']);

      final reread = ToolGroupPolicy.fromDocument(written);
      expect(reread.failClosed, isFalse);
      expect(reread.isGroupEnabled(ToolGroups.shell), isFalse);
      expect(reread.isToolKeyEnabled('web_fetch'), isFalse);
      expect(reread.isSkillKeyEnabled('graphify'), isFalse);
      expect(reread.isConnectorEnabled('github'), isFalse);
      expect(reread.isGroupEnabled(ToolGroups.files), isTrue);
    });

    test('reads a version-1 document without widening it', () {
      final policy = ToolGroupPolicy.fromDocument(const {
        'tool_groups': {
          'version': ToolGroupPolicy.legacySchemaVersion,
          'disabled': ['shell'],
        },
      });
      expect(policy.failClosed, isFalse);
      expect(policy.isGroupEnabled(ToolGroups.shell), isFalse);
      expect(policy.isGroupEnabled(ToolGroups.files), isTrue);
      expect(policy.disabledTools, isEmpty);
      // A workspace that only stored group decisions still narrows exactly
      // those groups; a rewrite produces the current version.
      expect(policy.toDocument()['version'], ToolGroupPolicy.schemaVersion);
    });

    test('an unversioned block is not guessed at', () {
      final policy = ToolGroupPolicy.fromDocument(const {
        'tool_groups': {'disabled': ['shell']},
      });
      expect(policy.failClosed, isTrue);
      for (final groupId in ToolGroups.groupIds) {
        expect(policy.isGroupEnabled(groupId), isFalse);
      }
      expect(policy.allowsSkill('graphify'), isFalse);
    });

    test('a newer or malformed block never widens access', () {
      for (final block in <Object>[
        {'version': ToolGroupPolicy.schemaVersion + 1, 'disabled': <String>[]},
        {'version': 0, 'disabled': <String>[]},
        {'version': 'two', 'disabled': <String>[]},
        {'version': ToolGroupPolicy.schemaVersion, 'disabled': 'shell'},
        {'version': ToolGroupPolicy.schemaVersion, 'disabled': [1]},
        // A version-2 document always stores `disabled`; a truncated block is
        // unreadable, not a document that switches nothing off.
        {'version': ToolGroupPolicy.schemaVersion},
        {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
          'disabled_tools': 'web_fetch',
        },
        {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
          'disabled_skills': [null],
        },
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
          'disabled': ['shell', 'retired_group'],
        },
      });
      expect(policy.failClosed, isFalse);
      expect(policy.isGroupEnabled(ToolGroups.shell), isFalse);
      expect(policy.unresolvedGroupIds, {'retired_group'});

      final rewritten = policy.withGroup(ToolGroups.files, enabled: false);
      expect(
        (rewritten.toDocument()['disabled'] as List).toSet(),
        {'shell', 'retired_group', 'files'},
      );
    });

    test('round-trips connector tool narrowing sorted and bounded', () {
      final policy = ToolGroupPolicy.empty
          .withConnectorTool('github', 'list_issues', enabled: false)
          .withConnectorTool('github', 'create_issue', enabled: false)
          .withConnectorTool('demo', 'hello', enabled: false);
      final document = policy.toDocument();
      expect(document['version'], ToolGroupPolicy.schemaVersion);
      expect(document['disabled_connector_tools'], {
        'demo': ['hello'],
        'github': ['create_issue', 'list_issues'],
      });

      final reread = ToolGroupPolicy.fromDocument({'tool_groups': document});
      expect(reread.failClosed, isFalse);
      expect(reread.isConnectorToolEnabled('github', 'list_issues'), isFalse);
      expect(reread.isConnectorToolEnabled('github', 'other_issue_tool'), isTrue);
      // Turning the last tool back on drops the connector entry entirely, so
      // the stored map only ever holds real decisions.
      final cleared = reread
          .withConnectorTool('github', 'list_issues', enabled: true)
          .withConnectorTool('github', 'create_issue', enabled: true);
      expect(cleared.toDocument().containsKey('disabled_connector_tools'), isTrue);
      expect(
        (cleared.toDocument()['disabled_connector_tools'] as Map).keys,
        ['demo'],
      );
    });

    test('a version-2 document stays readable and is rewritten as version 3', () {
      final policy = ToolGroupPolicy.fromDocument(const {
        'tool_groups': {
          'version': 2,
          'disabled': ['shell'],
          'disabled_tools': ['view_image'],
          'disabled_connectors': ['github'],
        },
      });
      expect(policy.failClosed, isFalse);
      expect(policy.isGroupEnabled(ToolGroups.shell), isFalse);
      expect(policy.isToolKeyEnabled('view_image'), isFalse);
      expect(policy.isConnectorEnabled('github'), isFalse);
      expect(policy.disabledConnectorTools, isEmpty);
      expect(policy.toDocument()['version'], ToolGroupPolicy.schemaVersion);
    });

    test('a connector name matches regardless of letter case', () {
      // The effective server merge keys connectors by their trimmed,
      // lower-cased name, so a document that switched off `GitHub` must still
      // hide a workspace server spelled `github`.
      final global = ToolGroupPolicy.fromDocument(const {
        'tool_groups': {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
          'disabled_connectors': ['GitHub'],
          'disabled_connector_tools': {
            'GitHub': ['list_issues'],
          },
        },
      });
      final local = ToolGroupPolicy.fromDocument(const {
        'tool_groups': {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
          'disabled_connectors': ['github'],
        },
      });
      final policy = global.narrowedBy(local);

      for (final name in ['github', 'GitHub', ' gitHub ']) {
        expect(policy.isConnectorEnabled(name), isFalse, reason: name);
        expect(policy.allowsConnector(name), isFalse, reason: name);
        expect(
          policy.isConnectorToolEnabled(name, 'list_issues'),
          isFalse,
          reason: name,
        );
        expect(
          policy.connectorToolKeys(name),
          contains('list_issues'),
          reason: name,
        );
      }
      expect(
        policy.allowsSpec(
          _spec(
            name: 'mcp__github__list_issues',
            category: 'mcp',
            serverName: 'github',
            source: const {'type': 'mcp_server', 'id': 'github'},
          ),
        ),
        isFalse,
      );
      // Switching the connector back on under another spelling clears every
      // stored decision instead of leaving a second entry behind.
      final cleared = policy.withConnector('github', enabled: true);
      expect(cleared.isConnectorEnabled('GitHub'), isTrue);
      expect(cleared.disabledConnectors, isEmpty);
    });

    test('a malformed connector tool map fails closed and refuses writes', () {
      for (final block in <Object>[
        {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
          'disabled_connector_tools': 'github',
        },
        {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
          'disabled_connector_tools': {'github': 'list_issues'},
        },
        {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
          'disabled_connector_tools': {
            'github': [1],
          },
        },
        {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
          'disabled_connector_tools': {
            '': ['list_issues'],
          },
        },
        {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
          'disabled_connector_tools': {
            'github': [''],
          },
        },
        {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
          'disabled_connector_tools': {
            'github': List<String>.filled(
              ToolGroupPolicy.maxStoredEntries + 1,
              'tool',
            ),
          },
        },
      ]) {
        final policy = ToolGroupPolicy.fromDocument({'tool_groups': block});
        expect(policy.failClosed, isTrue, reason: 'block: $block');
        expect(policy.isConnectorToolEnabled('github', 'list_issues'), isFalse);
        expect(
          () => policy.writeInto(const {}),
          throwsA(isA<ToolGroupDocumentException>()),
        );
      }
    });

    test('an unknown connector tool name survives another write', () {
      final policy = ToolGroupPolicy.fromDocument(const {
        'tool_groups': {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
          'disabled_connector_tools': {
            'github': ['future_tool'],
          },
        },
      });
      final rewritten = policy.withConnectorTool(
        'demo',
        'hello',
        enabled: false,
      );
      expect(
        rewritten.connectorToolKeys('github'),
        contains('future_tool'),
      );
      expect(rewritten.connectorToolKeys('demo'), {'hello'});
    });

    test('the connector master switch keeps remembered tool state', () {
      var policy = ToolGroupPolicy.empty.withConnectorTool(
        'github',
        'list_issues',
        enabled: false,
      );
      policy = policy.withConnector('github', enabled: false);
      // The master switch is not a bulk member edit.
      expect(policy.isConnectorToolKeyEnabled('github', 'list_issues'), isFalse);
      expect(policy.isConnectorToolEnabled('github', 'list_issues'), isFalse);
      policy = policy.withConnector('github', enabled: true);
      expect(policy.isConnectorToolKeyEnabled('github', 'list_issues'), isFalse);
      expect(policy.isConnectorToolKeyEnabled('github', 'create_issue'), isTrue);
    });

    test('a workspace narrows connector tool keys and never widens them', () {
      final global = ToolGroupPolicy.empty.withConnectorTool(
        'github',
        'list_issues',
        enabled: false,
      );
      final local = ToolGroupPolicy.empty.withConnectorTool(
        'github',
        'create_issue',
        enabled: false,
      );
      final effective = global.narrowedBy(local);
      expect(effective.connectorToolKeys('github'), {
        'list_issues',
        'create_issue',
      });
      // The local document alone leaves the global decision intact.
      expect(local.connectorToolKeys('github'), {'create_issue'});
      // A workspace cannot re-enable what the baseline turned off.
      expect(
        local.withConnectorTool('github', 'list_issues', enabled: true)
            .connectorToolKeys('github'),
        {'create_issue'},
      );
    });
  });

  group('policy enforcement over a tool spec', () {
    test('an untouched scope offers everything, as before', () {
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
          policy.allowsSpec(_spec(name: 'tool_$category', category: category)),
          isTrue,
        );
      }
    });

    test('the other catch-all group starts enabled', () {
      // A tool this build cannot place must stay visible and controllable, so
      // the catch-all group follows the same default-on posture as every named
      // group: an empty document disables nothing.
      const policy = ToolGroupPolicy.empty;
      final unplaced = _spec(name: 'unplaced_tool', category: 'not_a_category');
      // An unclassified live tool is what can give the catch-all a member.
      expect(ToolGroups.groupIdForSpec(unplaced), ToolGroups.other);
      expect(policy.isGroupEnabled(ToolGroups.other), isTrue);
      expect(policy.allowsSpec(unplaced), isTrue);
      expect(
        policy.withGroup(ToolGroups.other, enabled: false).allowsSpec(unplaced),
        isFalse,
      );
    });

    test('a switched-off group removes exactly its own tools', () {
      final policy = ToolGroupPolicy.empty.withGroup(
        ToolGroups.shell,
        enabled: false,
      );
      expect(
        policy.allowsSpec(
          _spec(name: 'shell_execute', category: 'shell_execution'),
        ),
        isFalse,
      );
      expect(
        policy.allowsSpec(_spec(name: 'file_read', category: 'workspace_io')),
        isTrue,
      );
      expect(
        policy.allowsSpec(_spec(name: 'web_search', category: 'web')),
        isTrue,
      );
    });

    test('a per-tool key is remembered while its group is off', () {
      var policy = ToolGroupPolicy.empty.withTool(
        'web_fetch',
        enabled: false,
      );
      expect(
        policy.allowsSpec(_spec(name: 'web_fetch', category: 'web')),
        isFalse,
      );
      // Switching the group off does not rewrite the member key.
      policy = policy.withGroup(ToolGroups.webSearch, enabled: false);
      expect(policy.isToolKeyEnabled('web_fetch'), isFalse);
      // Switching it back on restores the remembered state.
      policy = policy.withGroup(ToolGroups.webSearch, enabled: true);
      expect(
        policy.allowsSpec(_spec(name: 'web_search', category: 'web')),
        isTrue,
      );
      expect(
        policy.allowsSpec(_spec(name: 'web_fetch', category: 'web')),
        isFalse,
      );
    });

    test('an all-together group is decided by the group alone', () {
      final policy = ToolGroupPolicy.empty
          .withTool('tool_call', enabled: false)
          .withGroup(ToolGroups.discovery, enabled: false);
      expect(
        policy.allowsSpec(
          _spec(name: 'tool_call', category: 'tool_discovery'),
        ),
        isFalse,
      );
      expect(
        policy.allowsSpec(
          _spec(name: 'tool_search', category: 'tool_discovery'),
        ),
        isFalse,
      );
      expect(
        policy.withGroup(ToolGroups.discovery, enabled: true).allowsSpec(
          _spec(name: 'tool_call', category: 'tool_discovery'),
        ),
        isTrue,
      );
    });

    test('connector tools follow the connector set, not a group', () {
      final connector = _spec(
        name: 'mcp__demo__read',
        category: 'mcp',
        serverName: 'demo',
        source: const {'type': 'mcp_server', 'id': 'demo'},
      );
      expect(ToolGroupPolicy.empty.allowsSpec(connector), isTrue);
      expect(
        ToolGroupPolicy.empty
            .withConnector('demo', enabled: false)
            .allowsSpec(connector),
        isFalse,
      );
      // A group switch never claims a connector tool.
      expect(
        ToolGroupPolicy.empty
            .withGroup(ToolGroups.files, enabled: false)
            .allowsSpec(connector),
        isTrue,
      );
      // The connector's own per-tool key is a second gate under the master.
      expect(
        ToolGroupPolicy.empty
            .withConnectorTool('demo', 'read', enabled: false)
            .allowsSpec(connector),
        isFalse,
      );
      expect(
        ToolGroupPolicy.empty
            .withConnectorTool('demo', 'read', enabled: false)
            .withConnector('demo', enabled: false)
            .allowsSpec(connector),
        isFalse,
      );
      // Remembered state is not the master: turning the connector back on
      // restores exactly the tools that were on.
      expect(
        ToolGroupPolicy.empty
            .withConnectorTool('demo', 'read', enabled: false)
            .withConnector('demo', enabled: false)
            .withConnector('demo', enabled: true)
            .allowsSpec(connector),
        isFalse,
      );
      expect(
        ToolGroupPolicy.empty
            .withConnectorTool('demo', 'read', enabled: false)
            .withConnector('demo', enabled: false)
            .allowsSpec(
              _spec(
                name: 'mcp__demo__write',
                category: 'mcp',
                serverName: 'demo',
                source: const {'type': 'mcp_server', 'id': 'demo'},
              ),
            ),
        isFalse,
      );
      // A document this build cannot read closes connectors too: an
      // unreadable policy must not leave a connector switched on by default.
      final failClosed = ToolGroupPolicy.fromDocument(const {
        'tool_groups': {'version': 99},
      });
      expect(failClosed.failClosed, isTrue);
      expect(failClosed.isConnectorEnabled('demo'), isFalse);
      expect(failClosed.allowsSpec(connector), isFalse);
    });

    test('a skill needs both its group and its own key', () {
      final groupOff = ToolGroupPolicy.empty.withGroup(
        ToolGroups.skills,
        enabled: false,
      );
      expect(groupOff.allowsSkill('graphify'), isFalse);
      final keyOff = ToolGroupPolicy.empty.withSkill(
        'graphify',
        enabled: false,
      );
      expect(keyOff.allowsSkill('graphify'), isFalse);
      expect(keyOff.allowsSkill('other_skill'), isTrue);
    });

    test('a stored skill alias names the same skill as the loader', () {
      final policy = ToolGroupPolicy.empty.withSkill(
        'graphify/',
        enabled: false,
      );
      // The loader resolves `graphify`, `graphify/`, and `graphify/.` to one
      // identity; the policy key must agree or the switch would display on
      // while enforcement refused the skill.
      for (final alias in ['graphify', 'graphify/', 'graphify/.']) {
        expect(policy.isSkillKeyEnabled(alias), isFalse, reason: alias);
        expect(policy.allowsSkill(alias), isFalse, reason: alias);
      }
      expect(policy.isSkillKeyEnabled('other_skill'), isTrue);
      expect(policy.isSkillKeyEnabled(''), isFalse);
    });
  });

  group('workspace narrowing', () {
    test('a workspace can only add disabled entries', () {
      final global = ToolGroupPolicy.empty.withGroup(
        ToolGroups.shell,
        enabled: false,
      );
      final local = ToolGroupPolicy.empty
          .withGroup(ToolGroups.files, enabled: false)
          .withConnector('github', enabled: false);
      final effective = global.narrowedBy(local);

      expect(effective.isGroupEnabled(ToolGroups.shell), isFalse);
      expect(effective.isGroupEnabled(ToolGroups.files), isFalse);
      expect(effective.isGroupEnabled(ToolGroups.webSearch), isTrue);
      expect(effective.isConnectorEnabled('github'), isFalse);
      // The local document does not contain the global decision: turning the
      // local switch back on cannot restore the shell.
      expect(
        local
            .withGroup(ToolGroups.shell, enabled: true)
            .narrowedBy(global)
            .isGroupEnabled(ToolGroups.shell),
        isFalse,
      );
    });

    test('either document failing closed closes the union', () {
      final unreadable = ToolGroupPolicy.fromDocument(const {
        'tool_groups': {'version': 99},
      });
      expect(
        ToolGroupPolicy.empty.narrowedBy(unreadable).failClosed,
        isTrue,
      );
      expect(unreadable.narrowedBy(ToolGroupPolicy.empty).failClosed, isTrue);
    });
  });
}
