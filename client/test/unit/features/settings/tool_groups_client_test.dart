import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/settings/data/tool_groups_client.dart';

/// Task 546f/546 — the optimistic projection keeps the scope field it moved and
/// the member kind it is not allowed to forget.
void main() {
  ToolGroupEntry groupWithSkillMember() => const ToolGroupEntry(
    id: 'skills',
    toolCount: 2,
    enabled: true,
    tools: [
      ToolGroupMemberEntry(
        id: 'skill_load',
        enabled: true,
        globalEnabled: true,
        workspaceEnabled: true,
        locked: false,
        editable: true,
      ),
      ToolGroupMemberEntry(
        id: 'graphify',
        kind: ToolGroupMemberKind.skill,
        enabled: true,
        globalEnabled: true,
        workspaceEnabled: true,
        locked: false,
        editable: true,
      ),
    ],
  );

  ToolGroupSnapshot snapshot({required ToolControlScope scope}) =>
      ToolGroupSnapshot(
        groups: const [],
        connectors: const [
          ToolGroupConnectorEntry(
            id: 'connector:demo',
            name: 'demo',
            enabled: true,
            globalEnabled: true,
            workspaceEnabled: true,
            locked: false,
          ),
        ],
        workspaceId: 'ws-1',
        scope: scope,
        canWrite: true,
        failClosed: false,
        unresolvedGroupIds: const {},
      );

  group('optimistic group update', () {
    test('keeps a skill member a skill', () {
      final updated = groupWithSkillMember().copyWith(enabled: false);

      final skill = updated.tools.firstWhere((tool) => tool.id == 'graphify');
      expect(skill.kind, ToolGroupMemberKind.skill);
      // A group-level switch does not rewrite per-member state.
      expect(skill.enabled, isTrue);
      final tool = updated.tools.firstWhere((tool) => tool.id == 'skill_load');
      expect(tool.kind, ToolGroupMemberKind.tool);
    });
  });

  group('optimistic connector update', () {
    test('a global write moves the global switch, not the narrowing', () {
      final updated = snapshot(
        scope: ToolControlScope.global,
      ).withConnectorEnabled('demo', false, scope: ToolControlScope.global);

      final connector = updated.connectorFor('demo')!;
      expect(connector.globalEnabled, isFalse);
      expect(connector.workspaceEnabled, isTrue);
      // Effective state is the conjunction the Agent projects.
      expect(connector.enabled, isFalse);
    });

    test('a workspace write moves the narrowing, not the global switch', () {
      final updated = snapshot(
        scope: ToolControlScope.workspace,
      ).withConnectorEnabled('demo', false, scope: ToolControlScope.workspace);

      final connector = updated.connectorFor('demo')!;
      expect(connector.globalEnabled, isTrue);
      expect(connector.workspaceEnabled, isFalse);
      expect(connector.enabled, isFalse);
    });
  });
}
