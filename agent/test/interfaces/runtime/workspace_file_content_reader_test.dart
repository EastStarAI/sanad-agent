import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_tools/workspace_file_content_policy.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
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
  isA<WorkspaceFileReadException>().having((error) => error.code, 'code', code),
);

void main() {
  group('WorkspaceFileContentReader', () {
    late _Harness harness;

    setUp(() async {
      harness = _Harness();
      await harness.setUp();
    });

    tearDown(() async {
      await harness.tearDown();
    });

    group('caller authorization', () {
      test('refuses an absent caller', () async {
        await harness.write('notes.txt', 'hello');
        await expectLater(
          harness.read(
            harness.buildReader(),
            'notes.txt',
            caller: const WorkspaceFileReadCaller(
              authority: CommandAuthority.owner,
            ),
          ),
          _refusedWith(WorkspaceFileReadErrorCode.callerNotAuthorized),
        );
      });

      test('refuses an untrusted transport authority', () async {
        await harness.write('notes.txt', 'hello');
        await expectLater(
          harness.read(
            harness.buildReader(),
            'notes.txt',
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
        await harness.write('notes.txt', 'hello');
        await expectLater(
          harness.read(
            harness.buildReader(),
            'notes.txt',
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
        harness.sessions[_sessionId] = 'ws-2';
        await harness.write('notes.txt', 'hello');
        await expectLater(
          harness.read(harness.buildReader(), 'notes.txt'),
          _refusedWith(WorkspaceFileReadErrorCode.wrongSession),
        );
      });

      test(
        'refuses a session bound to an execution root as ambiguous',
        () async {
          harness.sessions[_sessionId] = 'exec_root:/tmp/somewhere';
          await harness.write('notes.txt', 'hello');
          await expectLater(
            harness.read(harness.buildReader(), 'notes.txt'),
            _refusedWith(WorkspaceFileReadErrorCode.ambiguousCaller),
          );
        },
      );

      test(
        'refuses an untrusted workspace before any filesystem I/O',
        () async {
          await harness.write('notes.txt', 'hello');
          harness.trustedRoots[_workspaceId] = null;
          await expectLater(
            harness.read(harness.buildReader(), 'notes.txt'),
            _refusedWith(WorkspaceFileReadErrorCode.workspaceUnavailable),
          );
          expect(harness.opened, 0);
        },
      );

      test('refuses a registered workspace whose root is gone', () async {
        final missing = Directory(p.join(harness.tempPath, 'gone'));
        harness.trustedRoots[_workspaceId] = missing.path;
        await expectLater(
          harness.read(harness.buildReader(), 'notes.txt'),
          _refusedWith(WorkspaceFileReadErrorCode.workspaceUnavailable),
        );
        expect(harness.opened, 0);
      });

      test('passes for an authorized caller on a trusted workspace', () async {
        await harness.write('notes.txt', 'hello\nworld');
        final page = await harness.read(harness.buildReader(), 'notes.txt');
        expect(page.content, 'hello\nworld');
        expect(page.binary, isFalse);
        expect(page.truncated, isFalse);
        expect(page.nextOffset, isNull);
      });
    });

    group('static confinement', () {
      test('refuses traversal, rooted and drive-relative paths', () async {
        await harness.write('notes.txt', 'inside');
        final outside = File(p.join(harness.tempPath, 'outside.txt'))
          ..writeAsStringSync('outside');
        final cases = <String, WorkspaceFileReadErrorCode>{
          '../outside.txt': WorkspaceFileReadErrorCode.outsideWorkspace,
          'nested/../../outside.txt':
              WorkspaceFileReadErrorCode.outsideWorkspace,
          '/etc/passwd': WorkspaceFileReadErrorCode.outsideWorkspace,
          outside.path: WorkspaceFileReadErrorCode.outsideWorkspace,
          r'C:\Windows\win.ini': WorkspaceFileReadErrorCode.outsideWorkspace,
          r'\\server\share\file.txt':
              WorkspaceFileReadErrorCode.outsideWorkspace,
          'C:file.txt': WorkspaceFileReadErrorCode.outsideWorkspace,
          '': WorkspaceFileReadErrorCode.invalidPath,
          '.': WorkspaceFileReadErrorCode.invalidPath,
          'notes.txt\u0000.png': WorkspaceFileReadErrorCode.invalidPath,
        };
        final reader = harness.buildReader();
        for (final entry in cases.entries) {
          await expectLater(
            harness.read(reader, entry.key),
            _refusedWith(entry.value),
            reason: 'path "${entry.key}"',
          );
        }
        expect(harness.opened, 0);
      });

      test('refuses an out-of-workspace symlink file and ancestor', () async {
        final outside = Directory(p.join(harness.tempPath, 'outside'))
          ..createSync();
        File(p.join(outside.path, 'secret.txt')).writeAsStringSync('secret');
        Link(
          harness.pathOf('link.txt'),
        ).createSync(p.join(outside.path, 'secret.txt'));
        Link(harness.pathOf('linkdir')).createSync(outside.path);
        final reader = harness.buildReader();
        await expectLater(
          harness.read(reader, 'link.txt'),
          _refusedWith(WorkspaceFileReadErrorCode.symlinkRefused),
        );
        await expectLater(
          harness.read(reader, 'linkdir/secret.txt'),
          _refusedWith(WorkspaceFileReadErrorCode.symlinkRefused),
        );
        expect(harness.opened, 0);
      });

      test('refuses special files and directories', () async {
        if (Platform.isWindows) return;
        await Process.run('mkfifo', [harness.pathOf('fifo')]);
        Directory(harness.pathOf('folder')).createSync();
        final reader = harness.buildReader();
        await expectLater(
          harness.read(reader, 'fifo'),
          _refusedWith(WorkspaceFileReadErrorCode.notARegularFile),
        );
        await expectLater(
          harness.read(reader, 'folder'),
          _refusedWith(WorkspaceFileReadErrorCode.notARegularFile),
        );
        await expectLater(
          harness.read(reader, 'folder/missing.txt'),
          _refusedWith(WorkspaceFileReadErrorCode.notFound),
        );
        expect(harness.opened, 0);
      });

      test('refuses protected Agent state and configured roots', () async {
        await harness.write('.sanad/settings.json', '{}');
        final protectedDir = Directory(harness.pathOf('protected'))
          ..createSync();
        File(p.join(protectedDir.path, 'state.db')).writeAsStringSync('secret');
        final alias = Link(p.join(harness.tempPath, 'state-alias'))
          ..createSync(protectedDir.path);
        final reader = harness.buildReader(
          protectedRoots: () => [
            alias.path,
            p.join(harness.stateDir.path, 'more'),
          ],
        );
        await expectLater(
          harness.read(reader, '.sanad/settings.json'),
          _refusedWith(WorkspaceFileReadErrorCode.protectedPath),
        );
        await expectLater(
          harness.read(reader, 'protected/state.db'),
          _refusedWith(WorkspaceFileReadErrorCode.protectedPath),
        );
        expect(harness.opened, 0);
      });
    });

    group('protected names', () {
      test('refuses case variants of the workspace state directory', () async {
        await harness.write('.SANAD/settings.json', '{}');
        await expectLater(
          harness.read(harness.buildReader(), '.SANAD/settings.json'),
          _refusedWith(WorkspaceFileReadErrorCode.protectedPath),
        );
        expect(harness.opened, 0);
      });
    });

    group('managed workspace', () {
      test('opens, pages and refreshes a managed workspace file', () async {
        harness.useManagedWorkspace();
        if (!Platform.isWindows) {
          final alias = Link(p.join(harness.tempPath, 'parent-alias'))
            ..createSync(harness.tempPath);
          final aliasedHome = p.join(alias.path, 'state');
          setSanadHomeOverride(aliasedHome);
          setSanadStateHomeOverride(aliasedHome);
        }
        await harness.write('notes.txt', 'first\nsecond');
        final reader = harness.buildReader();
        final page = await harness.read(reader, 'notes.txt', limit: 1);
        expect(page.content, 'first');
        final next = await harness.read(
          reader,
          'notes.txt',
          offset: page.nextOffset!,
          limit: 1,
          expectedRevision: page.revision,
        );
        expect(next.content, 'second');
        await harness.write('notes.txt', 'updated');
        expect((await harness.read(reader, 'notes.txt')).content, 'updated');
      });

      test('a split state home does not get the managed exception', () async {
        harness.useManagedWorkspace();
        await harness.write('notes.txt', 'private state');
        final identity = Directory(p.join(harness.tempPath, 'identity'))
          ..createSync();
        setSanadHomeOverride(identity.path);
        final reader = harness.buildReader();
        await expectLater(
          harness.read(reader, 'notes.txt'),
          _refusedWith(WorkspaceFileReadErrorCode.protectedPath),
        );
        final managed = Directory(
          p.join(
            identity.path,
            SanadHomeBootstrap.managedWorkspacesDirectoryName,
            'demo',
          ),
        )..createSync(recursive: true);
        harness.trustedRoots[_workspaceId] = managed.path;
        File(p.join(managed.path, 'notes.txt')).writeAsStringSync('workspace');
        expect((await harness.read(reader, 'notes.txt')).content, 'workspace');
      });

      test(
        'keeps other protected roots and workspace metadata refused',
        () async {
          final managed = harness.useManagedWorkspace();
          await harness.write('restricted/notes.txt', 'private');
          await harness.write('.sanad/notes.txt', 'private metadata');
          await harness.write('.ssh/id_ed25519', 'credential');
          final reader = harness.buildReader(
            protectedRoots: () => [
              harness.stateDir.path,
              harness.pathOf('restricted'),
            ],
          );
          for (final path in ['restricted/notes.txt', '.sanad/notes.txt']) {
            await expectLater(
              harness.read(reader, path),
              _refusedWith(WorkspaceFileReadErrorCode.protectedPath),
            );
          }
          await expectLater(
            harness.read(reader, '.ssh/id_ed25519'),
            _refusedWith(WorkspaceFileReadErrorCode.credentialFile),
          );
          harness.trustedRoots[_workspaceId] = p.join(managed.path, '.sanad');
          await expectLater(
            harness.read(reader, 'notes.txt'),
            _refusedWith(WorkspaceFileReadErrorCode.protectedPath),
          );
        },
      );

      test(
        'keeps state files refused with the workspace at or above state home',
        () async {
          harness.useManagedWorkspace();
          File(
            p.join(harness.stateDir.path, 'state.db'),
          ).writeAsStringSync('secret');
          final other = Directory(p.join(harness.stateDir.path, 'other'))
            ..createSync();
          File(p.join(other.path, 'file.txt')).writeAsStringSync('secret');
          final reader = harness.buildReader();
          harness.trustedRoots[_workspaceId] = harness.stateDir.path;
          await expectLater(
            harness.read(reader, 'state.db'),
            _refusedWith(WorkspaceFileReadErrorCode.protectedPath),
          );
          await expectLater(
            harness.read(reader, 'other/file.txt'),
            _refusedWith(WorkspaceFileReadErrorCode.protectedPath),
          );
          harness.trustedRoots[_workspaceId] = harness.workspace.parent.path;
          await harness.write('notes.txt', 'workspace file');
          await expectLater(
            harness.read(reader, 'managed/notes.txt'),
            _refusedWith(WorkspaceFileReadErrorCode.protectedPath),
          );
          harness.trustedRoots[_workspaceId] = harness.tempPath;
          await expectLater(
            harness.read(reader, 'state/state.db'),
            _refusedWith(WorkspaceFileReadErrorCode.protectedPath),
          );
        },
      );

      test('refuses a link from a managed workspace into state home', () async {
        if (Platform.isWindows) return;
        harness.useManagedWorkspace();
        File(
          p.join(harness.stateDir.path, 'state.db'),
        ).writeAsStringSync('secret');
        final other = Directory(p.join(harness.stateDir.path, 'other'))
          ..createSync();
        File(p.join(other.path, 'file.txt')).writeAsStringSync('secret');
        Link(
          harness.pathOf('db-link'),
        ).createSync(p.join(harness.stateDir.path, 'state.db'));
        Link(harness.pathOf('other-link')).createSync(other.path);
        final reader = harness.buildReader();
        await expectLater(
          harness.read(reader, 'db-link'),
          _refusedWith(WorkspaceFileReadErrorCode.symlinkRefused),
        );
        await expectLater(
          harness.read(reader, 'other-link/file.txt'),
          _refusedWith(WorkspaceFileReadErrorCode.symlinkRefused),
        );
      });
    });

    group('bounded I/O', () {
      test('refuses a file over the read ceiling before opening it', () async {
        final file = File(harness.pathOf('huge.bin'));
        final handle = await file.open(mode: FileMode.write);
        await handle.truncate(WorkspaceFileContentPolicy.maxReadBytes + 1);
        await handle.close();
        await expectLater(
          harness.read(harness.buildReader(), 'huge.bin'),
          _refusedWith(WorkspaceFileReadErrorCode.tooLarge),
        );
        expect(harness.opened, 0);
      });

      test('reads exactly the admitted size and never more', () async {
        await harness.write('exact.txt', 'x' * 100000);
        late _ObservedHandle observed;
        final reader = harness.buildReader(
          openFile: (path) async {
            harness.opened++;
            return observed = _ObservedHandle(await File(path).open());
          },
        );
        final page = await harness.read(reader, 'exact.txt');
        expect(observed.bytesRead, 100000);
        for (final count in observed.requested) {
          expect(count, lessThanOrEqualTo(100000));
        }
        expect(page.content.length, lessThanOrEqualTo(50000));
      });

      test('refuses a short read without a payload', () async {
        await harness.write('short.txt', 'hello world');
        final reader = harness.buildReader(
          openFile: (path) async {
            harness.opened++;
            return _ObservedHandle(await File(path).open())
              ..shortReadOnce = true;
          },
        );
        await expectLater(
          harness.read(reader, 'short.txt'),
          _refusedWith(WorkspaceFileReadErrorCode.fileChanged),
        );
      });

      test('refuses a file that grows while it is read', () async {
        await harness.write('grow.txt', 'first page');
        late _ObservedHandle observed;
        final reader = harness.buildReader(
          openFile: (path) async {
            harness.opened++;
            observed = _ObservedHandle(await File(path).open());
            observed.beforeRead = () async {
              observed.beforeRead = null;
              await File(
                path,
              ).writeAsString(' and more', mode: FileMode.append);
            };
            return observed;
          },
        );
        await expectLater(
          harness.read(reader, 'grow.txt'),
          _refusedWith(WorkspaceFileReadErrorCode.fileChanged),
        );
        expect(observed.bytesRead, lessThanOrEqualTo('first page'.length));
      });

      test(
        'maps a post-open failure to a typed error and frees the slot',
        () async {
          await harness.write('broken.txt', 'content');
          late _ObservedHandle failed;
          var firstOpen = true;
          final reader = harness.buildReader(
            maxConcurrentReads: 1,
            openFile: (path) async {
              final handle = await File(path).open();
              if (!firstOpen) return handle;
              firstOpen = false;
              return failed = _ObservedHandle(handle)
                ..beforeRead = () async =>
                    throw FileSystemException('read failed');
            },
          );
          await expectLater(
            harness.read(reader, 'broken.txt'),
            _refusedWith(WorkspaceFileReadErrorCode.ioError),
          );
          expect(failed.closed.isCompleted, isTrue);
          expect((await harness.read(reader, 'broken.txt')).content, 'content');
        },
      );

      test(
        'a slow open times out but keeps its slot until it closes',
        () async {
          await harness.write('slow.txt', 'content');
          final slowOpen = Completer<RandomAccessFile>();
          var opens = 0;
          final reader = harness.buildReader(
            maxConcurrentReads: 1,
            deadline: const Duration(milliseconds: 200),
            openFile: (path) {
              opens++;
              return opens == 1 ? slowOpen.future : File(path).open();
            },
          );
          await expectLater(
            harness.read(reader, 'slow.txt'),
            _refusedWith(WorkspaceFileReadErrorCode.timeout),
          );
          await expectLater(
            harness.read(reader, 'slow.txt'),
            _refusedWith(WorkspaceFileReadErrorCode.busy),
          );

          final handle = _ObservedHandle(
            await File(harness.pathOf('slow.txt')).open(),
          );
          slowOpen.complete(handle);
          await handle.closed.future;
          await pumpEventQueue();
          final page = await harness.read(reader, 'slow.txt');
          expect(page.content, 'content');
          await expectLater(
            handle.length(),
            throwsA(isA<FileSystemException>()),
          );
        },
      );

      test('never runs more than the configured jobs at once', () async {
        await harness.write('a.txt', 'a');
        final enteredOpen = Completer<void>();
        final gate = Completer<void>();
        final reader = harness.buildReader(
          maxConcurrentReads: 1,
          openFile: (path) async {
            harness.opened++;
            if (!enteredOpen.isCompleted) enteredOpen.complete();
            await gate.future;
            return File(path).open();
          },
        );
        final first = harness
            .read(reader, 'a.txt')
            .then((_) {}, onError: (_) {});
        await enteredOpen.future;
        await expectLater(
          harness.read(reader, 'a.txt'),
          _refusedWith(WorkspaceFileReadErrorCode.busy),
        );
        expect(harness.opened, 1);
        gate.complete();
        await first;
        await pumpEventQueue();
        expect((await harness.read(reader, 'a.txt')).content, 'a');
      });
    });

    group('bounded paging', () {
      test('pages by logical lines with strictly advancing offsets', () async {
        await harness.write(
          'lines.txt',
          List.generate(10, (index) => 'line $index').join('\r\n'),
        );
        final reader = harness.buildReader();
        var offset = 0;
        final seen = <String>[];
        for (var page = 0; page < 4; page++) {
          final result = await harness.read(
            reader,
            'lines.txt',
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
        await harness.write('rev.txt', 'one\ntwo\n');
        final reader = harness.buildReader();
        final first = await harness.read(reader, 'rev.txt');
        await harness.write('rev.txt', 'one\ntwo\nthree\n');
        await expectLater(
          harness.read(reader, 'rev.txt', expectedRevision: first.revision),
          _refusedWith(WorkspaceFileReadErrorCode.staleRevision),
        );
      });

      test(
        'revision retains the full available stat timestamp precision',
        () async {
          await harness.write('rev.txt', 'one');
          final stat = await File(harness.pathOf('rev.txt')).stat();
          final page = await harness.read(harness.buildReader(), 'rev.txt');
          expect(
            page.revision.split('|').skip(2),
            [
              stat.modified.microsecondsSinceEpoch,
              stat.changed.microsecondsSinceEpoch,
            ].map((time) => time.toString()),
          );
        },
      );

      test('clips a long line and counts it separately', () async {
        await harness.write('long.txt', '${'x' * 3000}\nshort\n');
        final result = await harness.read(harness.buildReader(), 'long.txt');
        expect(result.clippedLines, 1);
        expect(result.content, contains('line truncated to 2000 chars'));
        expect(result.truncated, isFalse);
      });

      test('stops a page at the output character cap', () async {
        await harness.write(
          'wide.txt',
          List.generate(40, (_) => 'y' * 2000).join('\n'),
        );
        final result = await harness.read(
          harness.buildReader(),
          'wide.txt',
          limit: 40,
        );
        expect(result.truncated, isTrue);
        expect(result.content.length, lessThanOrEqualTo(50000));
        expect(result.nextOffset, greaterThan(0));
      });

      test('caps the page at 2000 lines', () async {
        await harness.write(
          'many.txt',
          List.generate(2100, (index) => 'l$index').join('\n'),
        );
        final result = await harness.read(harness.buildReader(), 'many.txt');
        expect(result.content.split('\n').length, 2000);
        expect(result.truncated, isTrue);
        expect(result.nextOffset, 2000);
      });

      test('redacts project environment values before paging', () async {
        await harness.write(
          '.env',
          'API_TOKEN=super-secret\nDISPLAY_NAME=sanad\n',
        );
        final result = await harness.read(harness.buildReader(), '.env');
        expect(result.redacted, isTrue);
        expect(result.content, isNot(contains('super-secret')));
        expect(result.content, contains('API_TOKEN=<redacted>'));
        expect(result.content, contains('DISPLAY_NAME=<redacted>'));
      });

      test('refuses a known credential file by name', () async {
        await harness.write('keys/id_rsa', 'material');
        await expectLater(
          harness.read(harness.buildReader(), 'keys/id_rsa'),
          _refusedWith(WorkspaceFileReadErrorCode.credentialFile),
        );
      });
    });

    group('projection', () {
      test('refuses a private-key marker beyond the leading sample', () async {
        await harness.write(
          'notes.txt',
          '${'a' * 9000}\n-----BEGIN OPENSSH PRIVATE KEY-----\n',
        );
        await expectLater(
          harness.read(harness.buildReader(), 'notes.txt'),
          _refusedWith(WorkspaceFileReadErrorCode.credentialFile),
        );
      });

      test('redacts a multiline .env value on every page', () async {
        await harness.write(
          '.env',
          'SECRET="first\nsecond\nthird"\nNAME=sanad\n',
        );
        final reader = harness.buildReader();
        final pages = <String>[];
        var offset = 0;
        while (true) {
          final page = await harness.read(
            reader,
            '.env',
            offset: offset,
            limit: 1,
          );
          pages.add(page.content);
          if (!page.truncated) break;
          offset = page.nextOffset!;
        }
        final joined = pages.join('\n');
        for (final secret in ['first', 'second', 'third']) {
          expect(joined, isNot(contains(secret)));
        }
        expect(joined, contains('SECRET=<redacted>'));
        expect(joined, contains('NAME=<redacted>'));
      });

      test('reports malformed UTF-8 as binary without text', () async {
        await harness.writeBytes('bad.txt', [0x41, 0xC3, 0x28, 0x42]);
        final result = await harness.read(harness.buildReader(), 'bad.txt');
        expect(result.binary, isTrue);
        expect(result.content, isEmpty);
      });

      test('reports a NUL beyond the leading sample as binary', () async {
        await harness.writeBytes('late.bin', [...List.filled(9000, 0x61), 0]);
        final result = await harness.read(harness.buildReader(), 'late.bin');
        expect(result.binary, isTrue);
        expect(result.content, isEmpty);
      });

      test('reports a control-heavy sample as binary', () async {
        await harness.writeBytes('control.bin', List.filled(64, 0x01));
        final result = await harness.read(harness.buildReader(), 'control.bin');
        expect(result.binary, isTrue);
        expect(result.content, isEmpty);
      });
    });
  });
}

/// One isolated workspace, state directory and set of daemon-owned lookups.
class _Harness {
  late Directory _temp;
  late Directory workspace;
  late Directory stateDir;
  final Map<String, String?> trustedRoots = {};
  final Map<String, String?> sessions = {};
  Set<String> devices = {_deviceId};
  int opened = 0;

  String get tempPath => _temp.path;

  String pathOf(String relativePath) => p.join(workspace.path, relativePath);

  Future<void> setUp() async {
    _temp = await Directory.systemTemp.createTemp('workspace-reader-test-');
    workspace = Directory(p.join(_temp.path, 'workspace'))
      ..createSync(recursive: true);
    stateDir = Directory(p.join(_temp.path, 'state'))
      ..createSync(recursive: true);
    trustedRoots[_workspaceId] = workspace.path;
    sessions[_sessionId] = _workspaceId;
  }

  Future<void> tearDown() async {
    setSanadHomeOverride(null);
    setSanadStateHomeOverride(null);
    if (_temp.existsSync()) await _temp.delete(recursive: true);
  }

  /// Registers a folder inside the state home's managed workspaces directory
  /// as the trusted workspace and points the reader's state home there.
  Directory useManagedWorkspace({String name = 'managed'}) {
    setSanadHomeOverride(stateDir.path);
    setSanadStateHomeOverride(stateDir.path);
    final managed = Directory(
      p.join(
        stateDir.path,
        SanadHomeBootstrap.managedWorkspacesDirectoryName,
        name,
      ),
    )..createSync(recursive: true);
    workspace = managed;
    trustedRoots[_workspaceId] = managed.path;
    return managed;
  }

  Future<void> write(String relativePath, String content) async {
    final file = File(pathOf(relativePath));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  Future<void> writeBytes(String relativePath, List<int> bytes) async {
    final file = File(pathOf(relativePath));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
  }

  Future<RandomAccessFile> openRecorded(String path) {
    opened++;
    return File(path).open();
  }

  WorkspaceFileContentReader buildReader({
    Iterable<String> Function()? protectedRoots,
    Future<RandomAccessFile> Function(String path)? openFile,
    int maxConcurrentReads = 4,
    Duration deadline = const Duration(seconds: 10),
  }) => WorkspaceFileContentReader(
    resolveTrustedRoot: (id) async => trustedRoots[id],
    sessionWorkspaceId: (id) => sessions[id],
    acceptedDeviceIds: () => devices,
    protectedRoots: protectedRoots ?? () => [stateDir.path],
    openFile: openFile ?? openRecorded,
    maxConcurrentReads: maxConcurrentReads,
    deadline: deadline,
  );

  Future<WorkspaceFileContent> read(
    WorkspaceFileContentReader reader,
    String path, {
    int offset = 0,
    int? limit,
    String? expectedRevision,
    WorkspaceFileReadCaller caller = _owner,
  }) => reader.read(
    workspaceId: _workspaceId,
    path: path,
    caller: caller,
    offset: offset,
    limit: limit,
    expectedRevision: expectedRevision,
  );
}

/// A real handle that records the reader's requests and can be made to
/// misbehave deterministically.
class _ObservedHandle implements RandomAccessFile {
  _ObservedHandle(this._inner);

  final RandomAccessFile _inner;
  final List<int> requested = <int>[];
  final Completer<void> closed = Completer<void>();
  int bytesRead = 0;
  bool shortReadOnce = false;
  Future<void> Function()? beforeRead;

  @override
  Future<int> length() => _inner.length();

  @override
  Future<Uint8List> read(int count) async {
    requested.add(count);
    await beforeRead?.call();
    if (shortReadOnce) {
      shortReadOnce = false;
      return Uint8List(0);
    }
    final chunk = await _inner.read(count);
    bytesRead += chunk.length;
    return chunk;
  }

  @override
  Future<void> close() async {
    await _inner.close();
    if (!closed.isCompleted) closed.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}
