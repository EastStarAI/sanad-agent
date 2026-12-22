import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/interfaces/runtime/workspace_file_content_reader.dart';
import 'package:test/test.dart';

const _workspaceId = 'ws-1';
const _deviceId = 'device-1';
const _sessionId = 'session-1';

const _owner = WorkspaceFileReadCaller(
  authority: CommandAuthority.owner,
  deviceId: _deviceId,
  sessionId: _sessionId,
);

Matcher _refusedWith(WorkspaceFileReadErrorCode code) => throwsA(
  isA<WorkspaceFileReadException>().having(
    (error) => error.code,
    'code',
    code,
  ),
);

void main() {
  group('WorkspaceFileContentReader', () {
    late Directory tempDir;
    late Directory workspaceDir;
    late Directory stateDir;
    late Map<String, String?> sessions;
    late Set<String> devices;
    late WorkspaceFileContentReader reader;

    WorkspaceFileContentReader buildReader({
      Iterable<String> Function()? protectedRoots,
      Future<RandomAccessFile> Function(String path)? openFile,
    }) => WorkspaceFileContentReader(
      getWorkspaceById: (id) =>
          id == _workspaceId ? {'id': _workspaceId, 'path': workspaceDir.path} : null,
      resolveWorkspacePath: (id) async =>
          id == _workspaceId ? workspaceDir.path : null,
      sessionWorkspaceId: (sessionId) => sessions[sessionId],
      acceptedDeviceIds: () => devices,
      protectedRoots: protectedRoots ?? () => [stateDir.path],
      openFile: openFile,
    );

    Future<void> writeWorkspaceFile(String relativePath, String content) async {
      final file = File(p.join(workspaceDir.path, relativePath));
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
    }

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('workspace-reader-test-');
      workspaceDir = Directory(p.join(tempDir.path, 'workspace'))
        ..createSync(recursive: true);
      stateDir = Directory(p.join(tempDir.path, 'state'))
        ..createSync(recursive: true);
      sessions = {_sessionId: _workspaceId};
      devices = {_deviceId};
      reader = buildReader();
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    group('caller authorization', () {
      test('refuses an absent caller', () async {
        await writeWorkspaceFile('notes.txt', 'hello');
        await expectLater(
          reader.read(
            workspaceId: _workspaceId,
            path: 'notes.txt',
            caller: const WorkspaceFileReadCaller(
              authority: CommandAuthority.owner,
            ),
          ),
          _refusedWith(WorkspaceFileReadErrorCode.callerNotAuthorized),
        );
      });

      test('refuses an untrusted transport authority', () async {
        await writeWorkspaceFile('notes.txt', 'hello');
        await expectLater(
          reader.read(
            workspaceId: _workspaceId,
            path: 'notes.txt',
            caller: const WorkspaceFileReadCaller(
              authority: CommandAuthority.unverified,
              deviceId: _deviceId,
              sessionId: _sessionId,
            ),
          ),
          _refusedWith(WorkspaceFileReadErrorCode.callerNotAuthorized),
        );
      });

      test('refuses a caller on another device', () async {
        await writeWorkspaceFile('notes.txt', 'hello');
        await expectLater(
          reader.read(
            workspaceId: _workspaceId,
            path: 'notes.txt',
            caller: const WorkspaceFileReadCaller(
              authority: CommandAuthority.owner,
              deviceId: 'device-2',
              sessionId: _sessionId,
            ),
          ),
          _refusedWith(WorkspaceFileReadErrorCode.wrongDevice),
        );
      });

      test('refuses a session bound to another workspace', () async {
        sessions[_sessionId] = 'ws-2';
        await writeWorkspaceFile('notes.txt', 'hello');
        await expectLater(
          reader.read(
            workspaceId: _workspaceId,
            path: 'notes.txt',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.wrongSession),
        );
      });

      test('refuses a session bound to an execution root as ambiguous', () async {
        sessions[_sessionId] = 'exec_root:/tmp/somewhere';
        await writeWorkspaceFile('notes.txt', 'hello');
        await expectLater(
          reader.read(
            workspaceId: _workspaceId,
            path: 'notes.txt',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.ambiguousCaller),
        );
      });

      test('refuses an unregistered workspace', () async {
        await writeWorkspaceFile('notes.txt', 'hello');
        sessions[_sessionId] = 'ws-missing';
        await expectLater(
          reader.read(
            workspaceId: 'ws-missing',
            path: 'notes.txt',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.workspaceUnavailable),
        );
      });

      test('passes for an authorized caller on a registered trusted workspace',
          () async {
        await writeWorkspaceFile('notes.txt', 'hello\nworld');
        final page = await reader.read(
          workspaceId: _workspaceId,
          path: 'notes.txt',
          caller: _owner,
        );
        expect(page.content, 'hello\nworld');
        expect(page.binary, isFalse);
        expect(page.truncated, isFalse);
        expect(page.nextOffset, isNull);
      });
    });

    group('root-bound open', () {
      test('refuses traversal and absolute paths', () async {
        final outside = File(p.join(tempDir.path, 'outside.txt'))
          ..writeAsStringSync('outside');
        await expectLater(
          reader.read(
            workspaceId: _workspaceId,
            path: '../outside.txt',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.outsideWorkspace),
        );
        await expectLater(
          reader.read(
            workspaceId: _workspaceId,
            path: outside.path,
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.outsideWorkspace),
        );
      });

      test('refuses a static symlink and a swapped symlink', () async {
        final outside = File(p.join(tempDir.path, 'outside.txt'))
          ..writeAsStringSync('secret outside content');
        Link(p.join(workspaceDir.path, 'link.txt')).createSync(outside.path);
        await expectLater(
          reader.read(
            workspaceId: _workspaceId,
            path: 'link.txt',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.symlinkRefused),
        );

        final target = File(p.join(workspaceDir.path, 'swapped.txt'))
          ..writeAsStringSync('original');
        final swapping = buildReader(
          openFile: (path) async {
            await target.delete();
            Link(path).createSync(outside.path);
            return File(path).open();
          },
        );
        await expectLater(
          swapping.read(
            workspaceId: _workspaceId,
            path: 'swapped.txt',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.symlinkRefused),
        );
      });

      test('refuses a special file', () async {
        if (Platform.isWindows) {
          return;
        }
        final fifoPath = p.join(workspaceDir.path, 'fifo');
        await Process.run('mkfifo', [fifoPath]);
        await expectLater(
          reader.read(
            workspaceId: _workspaceId,
            path: 'fifo',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.notARegularFile),
        );
      });

      test('refuses a directory as content', () async {
        Directory(p.join(workspaceDir.path, 'folder')).createSync();
        await expectLater(
          reader.read(
            workspaceId: _workspaceId,
            path: 'folder',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.notARegularFile),
        );
      });

      test('refuses protected state', () async {
        final protectedDir = Directory(p.join(workspaceDir.path, 'protected'))
          ..createSync();
        File(p.join(protectedDir.path, 'state.db')).writeAsStringSync('secret');
        File(p.join(workspaceDir.path, '.sanad', 'settings.json'))
          ..createSync(recursive: true)
          ..writeAsStringSync('{}');
        final protectedReader = buildReader(
          protectedRoots: () => [protectedDir.path],
        );
        await expectLater(
          protectedReader.read(
            workspaceId: _workspaceId,
            path: 'protected/state.db',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.protectedPath),
        );
        await expectLater(
          protectedReader.read(
            workspaceId: _workspaceId,
            path: '.sanad/settings.json',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.protectedPath),
        );
      });

      test('refuses a file that grew between the check and the open', () async {
        final target = File(p.join(workspaceDir.path, 'growing.txt'))
          ..writeAsStringSync('first');
        final growing = buildReader(
          openFile: (path) async {
            await target.writeAsString('first and more');
            return File(path).open();
          },
        );
        await expectLater(
          growing.read(
            workspaceId: _workspaceId,
            path: 'growing.txt',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.fileChanged),
        );
      });
    });
  });
}
