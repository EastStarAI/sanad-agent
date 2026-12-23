import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/interfaces/runtime/workspace_file_content_reader.dart';
import 'package:sanad_agent/interfaces/runtime/workspace_file_system_coordinator.dart';
import 'package:test/test.dart';

/// The workspace tree names entries the way the file reader and the
/// conversation's tool rows do, even when the workspace was registered through
/// a symbolic link.
void main() {
  const workspaceId = 'ws-1';
  const deviceId = 'device-1';
  const sessionId = 'session-1';
  const caller = WorkspaceFileReadCaller(
    authority: CommandAuthority.owner,
    deviceId: deviceId,
    sessionId: sessionId,
  );

  group('WorkspaceFileSystemCoordinator workspace tree naming', () {
    late Directory temp;
    late Directory realRoot;
    late Link linkRoot;
    late WorkspaceFileSystemCoordinator coordinator;
    late WorkspaceFileContentReader reader;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('workspace-tree-symlink-');
      realRoot = Directory(p.join(temp.path, 'real-workspace'))..createSync();
      Directory(p.join(realRoot.path, 'nested')).createSync();
      await File(
        p.join(realRoot.path, 'nested', 'note.txt'),
      ).writeAsString('hello');
      linkRoot = Link(p.join(temp.path, 'linked-workspace'))
        ..createSync(realRoot.path);
      coordinator = WorkspaceFileSystemCoordinator(
        getSanadHome: () => p.join(temp.path, 'home'),
        getWorkspaceRecordById: (id) => id == workspaceId
            ? {
                'id': workspaceId,
                'path': linkRoot.path,
                'display_name': 'linked',
              }
            : null,
        resolveWorkspacePathById: (id) async =>
            id == workspaceId ? linkRoot.path : null,
        readStoredWorkspaces: () async => const <Map<String, dynamic>>[],
      );
      reader = WorkspaceFileContentReader(
        resolveTrustedRoot: (id) async =>
            id == workspaceId ? linkRoot.path : null,
        sessionWorkspaceId: (_) => workspaceId,
        acceptedDeviceIds: () => {deviceId},
        protectedRoots: () => const <String>[],
      );
    });

    tearDown(() async {
      if (temp.existsSync()) await temp.delete(recursive: true);
    });

    test(
      'names entries relative to the canonical root and the reader accepts them',
      () async {
        if (Platform.isWindows) return;
        final canonicalRoot = Directory(
          realRoot.path,
        ).resolveSymbolicLinksSync();

        final root = await coordinator.browseWorkspaceTree(
          workspaceId: workspaceId,
        );
        final entries = (root['entries'] as List).cast<Map<String, dynamic>>();
        expect(root['root_path'], canonicalRoot);
        expect(root['path'], canonicalRoot);
        final nested = entries.singleWhere(
          (entry) => entry['name'] == 'nested',
        );
        expect(nested['relative_path'], 'nested');
        expect(nested['path'], p.join(canonicalRoot, 'nested'));
        for (final entry in entries) {
          final relative = entry['relative_path'] as String;
          expect(
            relative == '..' || relative.startsWith('..${p.separator}'),
            isFalse,
            reason: 'no tree row may escape the workspace: $relative',
          );
        }

        final child = await coordinator.browseWorkspaceTree(
          workspaceId: workspaceId,
          path: nested['path'] as String,
        );
        final note = (child['entries'] as List)
            .cast<Map<String, dynamic>>()
            .singleWhere((entry) => entry['name'] == 'note.txt');
        expect(note['relative_path'], p.join('nested', 'note.txt'));

        final content = await reader.read(
          workspaceId: workspaceId,
          path: note['relative_path'] as String,
          caller: caller,
        );
        expect(content.content, 'hello');
      },
    );

    test('omitted entries do not use the visible entry limit', () async {
      if (Platform.isWindows) return;
      final nested = p.join(realRoot.path, 'nested');
      final unavailable = File(p.join(temp.path, 'not-in-workspace.txt'));
      await unavailable.writeAsString('not in the workspace');
      await Link(p.join(nested, 'first.txt')).create(unavailable.path);

      final snapshot = await coordinator.browseWorkspaceTree(
        workspaceId: workspaceId,
        path: nested,
        maxEntries: 1,
      );
      final entries = (snapshot['entries'] as List)
          .cast<Map<String, dynamic>>();
      expect(entries.map((entry) => entry['name']), ['note.txt']);
      expect(snapshot['truncated'], isFalse);
    });

    test('the reader still refuses a traversal path', () async {
      await expectLater(
        reader.read(
          workspaceId: workspaceId,
          path: p.join('nested', '..', '..', 'note.txt'),
          caller: caller,
        ),
        throwsA(
          isA<WorkspaceFileReadException>().having(
            (error) => error.code,
            'code',
            WorkspaceFileReadErrorCode.outsideWorkspace,
          ),
        ),
      );
    });
  });
}
