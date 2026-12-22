import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_tools/workspace_file_content_policy.dart';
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
      int maxConcurrentReads = 4,
      Duration deadline = const Duration(seconds: 10),
    }) => WorkspaceFileContentReader(
      getWorkspaceById: (id) =>
          id == _workspaceId ? {'id': _workspaceId, 'path': workspaceDir.path} : null,
      resolveWorkspacePath: (id) async =>
          id == _workspaceId ? workspaceDir.path : null,
      sessionWorkspaceId: (sessionId) => sessions[sessionId],
      acceptedDeviceIds: () => devices,
      protectedRoots: protectedRoots ?? () => [stateDir.path],
      openFile: openFile,
      maxConcurrentReads: maxConcurrentReads,
      deadline: deadline,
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

    group('bounded reader', () {
      test('pages by logical lines with strictly advancing offsets', () async {
        await writeWorkspaceFile(
          'lines.txt',
          List.generate(10, (index) => 'line $index').join('\n'),
        );
        var offset = 0;
        final seen = <String>[];
        for (var page = 0; page < 4; page++) {
          final result = await reader.read(
            workspaceId: _workspaceId,
            path: 'lines.txt',
            caller: _owner,
            offset: offset,
            limit: 3,
          );
          seen.addAll(result.content.split('\n'));
          if (!result.truncated) {
            expect(result.nextOffset, isNull);
            break;
          }
          expect(result.nextOffset, greaterThan(offset));
          offset = result.nextOffset!;
        }
        expect(seen, List.generate(10, (index) => 'line $index'));
      });

      test('refuses a page from another revision', () async {
        await writeWorkspaceFile('rev.txt', 'one\ntwo\n');
        final first = await reader.read(
          workspaceId: _workspaceId,
          path: 'rev.txt',
          caller: _owner,
        );
        await writeWorkspaceFile('rev.txt', 'one\ntwo\nthree\n');
        await expectLater(
          reader.read(
            workspaceId: _workspaceId,
            path: 'rev.txt',
            caller: _owner,
            expectedRevision: first.revision,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.staleRevision),
        );
      });

      test('clips a long line and counts it separately from page truncation',
          () async {
        final longLine = 'x' * 3000;
        await writeWorkspaceFile('long.txt', '$longLine\nshort\n');
        final result = await reader.read(
          workspaceId: _workspaceId,
          path: 'long.txt',
          caller: _owner,
        );
        expect(result.clippedLines, 1);
        expect(result.content, contains('line truncated to 2000 chars'));
        expect(result.truncated, isFalse);
      });

      test('stops a page at the output character cap', () async {
        await writeWorkspaceFile(
          'wide.txt',
          List.generate(40, (_) => 'y' * 2000).join('\n'),
        );
        final result = await reader.read(
          workspaceId: _workspaceId,
          path: 'wide.txt',
          caller: _owner,
          limit: 40,
        );
        expect(result.truncated, isTrue);
        expect(result.content.length, lessThanOrEqualTo(50000));
        expect(result.nextOffset, greaterThan(0));
      });

      test('caps the page at 2000 lines', () async {
        await writeWorkspaceFile(
          'many.txt',
          List.generate(2100, (index) => 'l$index').join('\n'),
        );
        final result = await reader.read(
          workspaceId: _workspaceId,
          path: 'many.txt',
          caller: _owner,
        );
        expect(result.content.split('\n').length, 2000);
        expect(result.truncated, isTrue);
        expect(result.nextOffset, 2000);
      });

      test('refuses a file over the read ceiling without reading it', () async {
        final file = File(p.join(workspaceDir.path, 'huge.bin'));
        final handle = await file.open(mode: FileMode.write);
        await handle.truncate(WorkspaceFileContentPolicy.maxReadBytes + 1);
        await handle.close();
        await expectLater(
          reader.read(
            workspaceId: _workspaceId,
            path: 'huge.bin',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.tooLarge),
        );
      });

      test('reports binary without content', () async {
        await File(
          p.join(workspaceDir.path, 'image.bin'),
        ).writeAsBytes([0x89, 0x50, 0x4e, 0x47, 0x00, 0x01, 0x02]);
        final result = await reader.read(
          workspaceId: _workspaceId,
          path: 'image.bin',
          caller: _owner,
        );
        expect(result.binary, isTrue);
        expect(result.content, isEmpty);
      });

      test('redacts a project environment file before paging', () async {
        await writeWorkspaceFile(
          '.env',
          'API_TOKEN=super-secret\nDISPLAY_NAME=sanad\n',
        );
        final result = await reader.read(
          workspaceId: _workspaceId,
          path: '.env',
          caller: _owner,
        );
        expect(result.redacted, isTrue);
        expect(result.content, isNot(contains('super-secret')));
        expect(result.content, contains('API_TOKEN=<redacted>'));
        expect(result.content, contains('DISPLAY_NAME=<redacted>'));
      });

      test('refuses known credential files and private-key content', () async {
        await writeWorkspaceFile('keys/id_rsa', 'material');
        await expectLater(
          reader.read(
            workspaceId: _workspaceId,
            path: 'keys/id_rsa',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.credentialFile),
        );
        await writeWorkspaceFile(
          'notes.txt',
          '-----BEGIN RSA PRIVATE KEY-----\nMIIE\n',
        );
        await expectLater(
          reader.read(
            workspaceId: _workspaceId,
            path: 'notes.txt',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.credentialFile),
        );
      });

      test('a slow open hits the deadline and is not abandoned', () async {
        await writeWorkspaceFile('slow.txt', 'content');
        final slowOpen = Completer<RandomAccessFile>();
        var opens = 0;
        final slowReader = buildReader(
          openFile: (path) {
            opens++;
            return opens == 1 ? slowOpen.future : File(path).open();
          },
          maxConcurrentReads: 1,
          deadline: const Duration(milliseconds: 150),
        );
        await expectLater(
          slowReader.read(
            workspaceId: _workspaceId,
            path: 'slow.txt',
            caller: _owner,
          ),
          _refusedWith(WorkspaceFileReadErrorCode.timeout),
        );

        var secondFinished = false;
        final second = slowReader
            .read(
              workspaceId: _workspaceId,
              path: 'slow.txt',
              caller: _owner,
            )
            .then((value) => secondFinished = true, onError: (_) {});
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          secondFinished,
          isFalse,
          reason: 'the abandoned open still holds the only permit',
        );

        final handle = await File(p.join(workspaceDir.path, 'slow.txt')).open();
        slowOpen.complete(handle);
        await second;
        expect(secondFinished, isTrue);
        await expectLater(handle.length(), throwsA(isA<FileSystemException>()));
      });
    });

    group('bounded concurrency', () {
      test('never opens more than the configured reads at once', () async {
        await writeWorkspaceFile('a.txt', 'a');
        await writeWorkspaceFile('b.txt', 'b');
        await writeWorkspaceFile('c.txt', 'c');
        final pending = <Completer<RandomAccessFile>>[];
        var opened = 0;
        final limited = buildReader(
          maxConcurrentReads: 2,
          openFile: (_) {
            opened++;
            final completer = Completer<RandomAccessFile>();
            pending.add(completer);
            return completer.future;
          },
        );
        final reads = [
          for (final name in ['a.txt', 'b.txt', 'c.txt'])
            limited
                .read(
                  workspaceId: _workspaceId,
                  path: name,
                  caller: _owner,
                )
                .then((_) {}, onError: (_) {}),
        ];
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(opened, 2);
        pending.first.complete(
          await File(p.join(workspaceDir.path, 'a.txt')).open(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(opened, 3);
        for (final completer in pending.skip(1)) {
          if (!completer.isCompleted) {
            completer.complete(
              await File(p.join(workspaceDir.path, 'b.txt')).open(),
            );
          }
        }
        await Future.wait(reads);
      });
    });
  });
}
