import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/utils/workspace_display_name.dart';

/// A workspace identity must never become a label.
///
/// The Agent can report a `workspace_name` that is really the opaque id of a
/// workspace it knows by key only; a live run showed `1w · c4963f85-…` in the
/// sidebar for exactly that reason. These tests pin the resolution order and the
/// guarantee that no surface can fall back to an identifier.
void main() {
  const opaqueId = 'c4963f85-df10-4897-90f-8c5addec8cf2';

  group('isOpaqueWorkspaceIdentifier', () {
    test('rejects uuids, long hex runs, exec roots and the workspace id', () {
      expect(isOpaqueWorkspaceIdentifier(opaqueId), isTrue);
      expect(isOpaqueWorkspaceIdentifier(opaqueId.toUpperCase()), isTrue);
      expect(isOpaqueWorkspaceIdentifier('0123456789abcdef'), isTrue);
      expect(isOpaqueWorkspaceIdentifier('exec_root:/tmp/project'), isTrue);
      expect(isOpaqueWorkspaceIdentifier('ws-1', workspaceId: 'ws-1'), isTrue);
      expect(isOpaqueWorkspaceIdentifier('  $opaqueId  '), isTrue);
    });

    test('accepts human names, including dashed folder names', () {
      expect(isOpaqueWorkspaceIdentifier('Sanad Client'), isFalse);
      expect(isOpaqueWorkspaceIdentifier('desktop-agent'), isFalse);
      expect(isOpaqueWorkspaceIdentifier('prompt-test'), isFalse);
      expect(isOpaqueWorkspaceIdentifier('preflight-root'), isFalse);
      expect(isOpaqueWorkspaceIdentifier('workspace'), isFalse);
    });

    test('treats an empty value as unlabelable', () {
      expect(isOpaqueWorkspaceIdentifier(null), isTrue);
      expect(isOpaqueWorkspaceIdentifier(''), isTrue);
      expect(isOpaqueWorkspaceIdentifier('   '), isTrue);
    });
  });

  group('workspaceFolderName', () {
    test('returns the last segment of a unix or windows path', () {
      expect(workspaceFolderName('/home/sanad/projects/prompt-test'), 'prompt-test');
      expect(workspaceFolderName('C:\\Users\\sanad\\projects\\prompt-test'), 'prompt-test');
      expect(workspaceFolderName('/home/sanad/projects/prompt-test/'), 'prompt-test');
    });

    test('returns null when there is no folder', () {
      expect(workspaceFolderName(null), isNull);
      expect(workspaceFolderName(''), isNull);
      expect(workspaceFolderName('/'), isNull);
    });
  });

  group('resolveWorkspaceDisplayName', () {
    test('a registered workspace name outranks what the session reports', () {
      expect(
        resolveWorkspaceDisplayName(
          registeredName: 'Sanad Client',
          name: opaqueId,
          workspaceId: opaqueId,
        ),
        'Sanad Client',
      );
    });

    test('an opaque reported name falls back to the workspace folder', () {
      expect(
        resolveWorkspaceDisplayName(
          name: opaqueId,
          path: '/home/sanad/projects/prompt-test',
          workspaceId: opaqueId,
        ),
        'prompt-test',
      );
    });

    test('an opaque reported name with no folder resolves to nothing', () {
      expect(
        resolveWorkspaceDisplayName(name: opaqueId, workspaceId: opaqueId),
        isNull,
      );
    });

    test('the workspace id is never used as a label', () {
      expect(
        resolveWorkspaceDisplayName(name: 'ws-1', workspaceId: 'ws-1'),
        isNull,
      );
    });

    test('an exec_root identity resolves to the folder it names', () {
      expect(
        resolveWorkspaceDisplayName(
          name: 'exec_root:/tmp/run-440',
          workspaceId: 'exec_root:/tmp/run-440',
        ),
        'run-440',
      );
    });

    test('a name that is really a path is shown as its folder', () {
      expect(
        resolveWorkspaceDisplayName(name: '/home/sanad/projects/prompt-test'),
        'prompt-test',
      );
    });

    test('a human name is preserved verbatim', () {
      expect(resolveWorkspaceDisplayName(name: 'Sanad Client'), 'Sanad Client');
      expect(
        resolveWorkspaceDisplayName(
          registeredName: 'desktop-agent',
          name: null,
          path: '/tmp/other',
        ),
        'desktop-agent',
      );
    });
  });

  group('Session workspace label', () {
    test('fromJson drops an opaque workspace_name instead of keeping it', () {
      final session = Session.fromJson(<String, dynamic>{
        'id': 's1',
        'title': 'Probe run',
        'workspace_id': opaqueId,
        'workspace_name': opaqueId,
        'created_at': '2026-01-01T00:00:00.000Z',
        'updated_at': '2026-01-01T00:00:00.000Z',
      });

      expect(session.workspaceName, isNull);
      expect(session.workspaceId, opaqueId);
    });

    test('fromJson keeps an opaque name as the folder when a path exists', () {
      final session = Session.fromJson(<String, dynamic>{
        'id': 's1',
        'title': 'Probe run',
        'workspace_id': opaqueId,
        'workspace_name': opaqueId,
        'workspace_path': '/home/sanad/projects/prompt-test',
        'created_at': '2026-01-01T00:00:00.000Z',
        'updated_at': '2026-01-01T00:00:00.000Z',
      });

      expect(session.workspaceName, 'prompt-test');
    });

    test('fromJson keeps a real workspace name', () {
      final session = Session.fromJson(<String, dynamic>{
        'id': 's1',
        'title': 'Probe run',
        'workspace_id': 'ws-1',
        'workspace_name': 'Sanad Client',
        'created_at': '2026-01-01T00:00:00.000Z',
        'updated_at': '2026-01-01T00:00:00.000Z',
      });

      expect(session.workspaceName, 'Sanad Client');
    });

    test('an Agent update cannot promote an identifier to the label', () {
      final session = Session(
        id: 's1',
        title: 'Probe run',
        deviceId: 'device-1',
        workspaceId: 'ws-1',
        workspaceName: 'Sanad Client',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      );

      final updated = session.withOwnedSessionUpdate(<String, dynamic>{
        'workspace_name': opaqueId,
      });

      expect(updated.workspaceName, 'Sanad Client');
    });

    test('an Agent update with only an identity leaves no label', () {
      final session = Session(
        id: 's1',
        title: 'Probe run',
        deviceId: 'device-1',
        workspaceId: opaqueId,
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      );

      final updated = session.withOwnedSessionUpdate(<String, dynamic>{
        'workspace_id': opaqueId,
        'workspace_name': opaqueId,
      });

      expect(updated.workspaceName, isNull);
    });
  });
}
