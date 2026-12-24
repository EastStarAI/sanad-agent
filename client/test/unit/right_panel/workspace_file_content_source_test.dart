import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/right_panel/domain/workspace_file_source.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../../helpers/fake_conversation_repository.dart';

const String _agentReply = 'FROM_AGENT';

void main() {
  late Directory temp;
  late Directory workspace;
  late FakeConversationRepository transport;
  late ConversationCacheRepository repository;
  late WorkspaceFileContentSource source;

  final localDevice = DeviceConfig(
    id: 'agent-local',
    name: 'Local Agent',
    isOnline: true,
    metadata: const {'is_local_candidate': true},
  );
  final remoteDevice = DeviceConfig(
    id: 'agent-remote',
    name: 'Remote Agent',
    isOnline: true,
    metadata: const {'is_local_candidate': false},
  );

  String workspacePath([String relative = '']) => relative.isEmpty ? workspace.path : '${workspace.path}/$relative';
  File writeText(String relative, String content) {
    final file = File(workspacePath(relative));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
    return file;
  }

  Future<WorkspaceFileContent> read(
    String relative, {
    DeviceConfig? device,
    String? rootPath,
    int offset = 0,
    int? limit,
    String? expectedRevision,
  }) {
    return source.readWorkspaceFile(
      device ?? localDevice,
      'session-1',
      workspaceId: 'ws-1',
      path: relative,
      offset: offset,
      limit: limit,
      expectedRevision: expectedRevision,
      workspaceRootPath: rootPath ?? workspace.path,
    );
  }

  setUp(() async {
    AppPlatform.overrideIsDesktop = null;
    AppPlatform.overrideIsMobile = null;
    temp = await Directory.systemTemp.createTemp('sanad-829-');
    workspace = Directory('${temp.path}/workspace')..createSync(recursive: true);
    transport = FakeConversationRepository()
      ..workspaceFileReadResult = const WorkspaceFileContent(
        state: WorkspaceFileReadState.content,
        path: 'from-agent',
        content: _agentReply,
        size: _agentReply.length,
      );
    repository = ConversationCacheRepository(cache: ConversationCacheStore(), transport: transport);
    source = WorkspaceFileContentSource(repository);
  });

  tearDown(() async {
    AppPlatform.overrideIsDesktop = null;
    AppPlatform.overrideIsMobile = null;
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  group('direct read conditions (1)', () {
    test('desktop, same-machine agent and existing root read the file from disk with no connection read', () async {
      writeText('notes.txt', 'hello\nworld');

      final result = await read('notes.txt', limit: 200);

      expect(result.state, WorkspaceFileReadState.content);
      expect(result.content, 'hello\nworld');
      expect(result.size, 11);
      expect(result.revision, isNotEmpty);
      expect(result.redacted, isFalse);
      expect(transport.workspaceFileReadRequests, isEmpty);
    });

    test('the tree still comes from the agent on the same machine', () async {
      final snapshot = await source.browseWorkspaceTree(localDevice, workspaceId: 'ws-1');
      expect(transport.browseWorkspaceTreeRequests, hasLength(1));
      expect(snapshot.workspaceId, '');
    });

    test('a remote agent uses today\'s connection read', () async {
      writeText('notes.txt', 'LOCAL_TEXT');
      final result = await read('notes.txt', device: remoteDevice);
      expect(transport.workspaceFileReadRequests, hasLength(1));
      expect(result.content, _agentReply);
    });

    test('a workspace root missing on this disk uses today\'s connection read', () async {
      writeText('notes.txt', 'LOCAL_TEXT');
      final result = await read('notes.txt', rootPath: '${temp.path}/missing-root');
      expect(transport.workspaceFileReadRequests, hasLength(1));
      expect(result.content, _agentReply);
    });

    test('a root that is a file rather than a directory uses today\'s connection read', () async {
      final rootFile = File('${temp.path}/root-file')..writeAsStringSync('not a directory');
      final result = await read('notes.txt', rootPath: rootFile.path);
      expect(transport.workspaceFileReadRequests, hasLength(1));
      expect(result.content, _agentReply);
    });

    test('no workspace root path uses today\'s connection read', () async {
      writeText('notes.txt', 'LOCAL_TEXT');
      final result = await source.readWorkspaceFile(
        localDevice,
        'session-1',
        workspaceId: 'ws-1',
        path: 'notes.txt',
      );
      expect(transport.workspaceFileReadRequests, hasLength(1));
      expect(result.content, _agentReply);
    });

    test('a web or mobile platform uses today\'s connection read even for a local candidate', () async {
      writeText('notes.txt', 'LOCAL_TEXT');
      AppPlatform.overrideIsDesktop = false;
      final web = await read('notes.txt');
      expect(web.content, _agentReply);

      AppPlatform.overrideIsDesktop = null;
      AppPlatform.overrideIsMobile = true;
      final mobile = await read('notes.txt');
      expect(mobile.content, _agentReply);
      expect(transport.workspaceFileReadRequests, hasLength(2));
    });

    test('a symlinked workspace root is resolved to its real directory', () async {
      writeText('notes.txt', 'VIA_LINK');
      final link = Link('${temp.path}/root-link');
      try {
        link.createSync(workspace.path);
      } on FileSystemException {
        return;
      }
      final result = await read('notes.txt', rootPath: link.path);
      expect(result.state, WorkspaceFileReadState.content);
      expect(result.content, 'VIA_LINK');
      expect(transport.workspaceFileReadRequests, isEmpty);
    });
  });

  group('workspace containment (3)', () {
    late File outside;
    late Directory outsideDir;

    setUp(() {
      outsideDir = Directory('${temp.path}/outside')..createSync(recursive: true);
      outside = File('${outsideDir.path}/secret.txt')..writeAsStringSync('OUTSIDE_SECRET');
    });

    Future<void> expectFallsBack(String path) async {
      final before = transport.workspaceFileReadRequests.length;
      final result = await read(path);
      expect(transport.workspaceFileReadRequests.length, before + 1, reason: path);
      expect(result.content, _agentReply, reason: path);
    }

    test('refuses parent traversal and rooted names', () async {
      await expectFallsBack('../outside/secret.txt');
      await expectFallsBack('sub/../../outside/secret.txt');
      await expectFallsBack('..\\outside\\secret.txt');
      await expectFallsBack(outside.path);
      await expectFallsBack('C:\\Windows\\win.ini');
      await expectFallsBack('\\\\server\\share\\file.txt');
      await expectFallsBack('/etc/passwd');
    });

    test('refuses a symbolic-link file inside the workspace that points outside', () async {
      final link = Link(workspacePath('linked.txt'));
      try {
        link.createSync(outside.path);
      } on FileSystemException {
        return;
      }
      await expectFallsBack('linked.txt');
    });

    test('refuses a symbolic-link directory component that leaves the workspace', () async {
      final link = Link(workspacePath('linked-dir'));
      try {
        link.createSync(outsideDir.path);
      } on FileSystemException {
        return;
      }
      await expectFallsBack('linked-dir/secret.txt');
    });

    test('refuses the workspace .sanad state folder', () async {
      writeText('.sanad/state.txt', 'AGENT_STATE');
      await expectFallsBack('.sanad/state.txt');
    });

    test('a missing or non-file target falls back to the agent', () async {
      await expectFallsBack('missing.txt');
      Directory(workspacePath('folder.txt')).createSync();
      await expectFallsBack('folder.txt');
    });
  });

  group('images (2)', () {
    test('a Flutter-decodable image under 5 MB is returned for display', () async {
      final bytes = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3];
      File(workspacePath('logo.png')).writeAsBytesSync(bytes);

      final result = await read('logo.png');

      expect(result.state, WorkspaceFileReadState.image);
      expect(result.imageBytes, bytes);
      expect(result.size, bytes.length);
      expect(transport.workspaceFileReadRequests, isEmpty);
    });

    test('formats Flutter does not decode itself are not shown as images', () async {
      for (final name in const ['jpg', 'jpeg', 'gif', 'webp', 'bmp']) {
        File(workspacePath('photo.$name')).writeAsBytesSync(<int>[1, 2, 3, 4]);
        final result = await read('photo.$name');
        expect(result.state, WorkspaceFileReadState.image, reason: name);
      }
      writeText('icon.svg', '<svg xmlns="http://www.w3.org/2000/svg"></svg>');
      final svg = await read('icon.svg');
      expect(svg.state, WorkspaceFileReadState.content);
      File(workspacePath('photo.heic')).writeAsBytesSync(<int>[0, 1, 2, 3]);
      final heic = await read('photo.heic');
      expect(heic.state, isNot(WorkspaceFileReadState.image));
      expect(transport.workspaceFileReadRequests, isEmpty);
    });

    test('an image larger than 5 MB gets the clear too-large state without a connection read', () async {
      final file = File(workspacePath('huge.png'));
      final handle = file.openSync(mode: FileMode.write);
      handle.setPositionSync(5 * 1024 * 1024);
      handle.writeByteSync(0);
      handle.closeSync();

      final result = await read('huge.png');

      expect(result.state, WorkspaceFileReadState.tooLarge);
      expect(transport.workspaceFileReadRequests, isEmpty);
    });
  });

  group('sensitive files keep today\'s way (4)', () {
    test('credential, key and project env files never read locally', () async {
      for (final path in const [
        '.env',
        '.env.local',
        'prod.env',
        '.envrc',
        '.netrc',
        '.git-credentials',
        '.npmrc',
        '.pypirc',
        '.htpasswd',
        '.pgpass',
        'id_rsa',
        'credentials',
        'credentials.json',
        'service-account.json',
        'notes.pem',
        'private.key',
        '.ssh/config',
        '.aws/credentials',
        '.kube/config',
        '.docker/config.json',
        '.gnupg/a.txt',
      ]) {
        writeText(path, 'LOCAL_SECRET_VALUE');
        final before = transport.workspaceFileReadRequests.length;
        final result = await read(path);
        expect(transport.workspaceFileReadRequests.length, before + 1, reason: path);
        expect(result.content, _agentReply, reason: path);
      }
    });

    test('template env files are not sensitive', () async {
      writeText('.env.example', 'KEY=example');
      final result = await read('.env.example');
      expect(result.state, WorkspaceFileReadState.content);
      expect(result.content, 'KEY=example');
      expect(transport.workspaceFileReadRequests, isEmpty);
    });

    test('text carrying a private-key marker falls back to the agent', () async {
      writeText('notes.txt', 'ok\n-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n');
      final result = await read('notes.txt');
      expect(transport.workspaceFileReadRequests, hasLength(1));
      expect(result.content, _agentReply);
    });

    test('a private-key marker in an image-suffixed text file falls back to the agent', () async {
      writeText('disguised.png', '-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n');
      final result = await read('disguised.png');
      expect(transport.workspaceFileReadRequests, hasLength(1));
      expect(result.content, _agentReply);
    });
  });

  group('fallback and text policy (5)', () {
    test('a direct read failure falls back to the agent without throwing', () async {
      Directory(workspacePath('notes.txt')).createSync();
      final result = await read('notes.txt');
      expect(transport.workspaceFileReadRequests, hasLength(1));
      expect(result.content, _agentReply);
    });

    test('text over 10 MiB is too large without a connection read', () async {
      final file = File(workspacePath('huge.log'));
      final handle = file.openSync(mode: FileMode.write);
      handle.setPositionSync(10 * 1024 * 1024);
      handle.writeByteSync(0x61);
      handle.closeSync();

      final result = await read('huge.log');

      expect(result.state, WorkspaceFileReadState.tooLarge);
      expect(transport.workspaceFileReadRequests, isEmpty);
    });

    test('binary detection matches the agent rules', () async {
      File(workspacePath('nul.bin')).writeAsBytesSync(<int>[65, 0, 66]);
      expect((await read('nul.bin')).state, WorkspaceFileReadState.binary);
      File(workspacePath('invalid.bin')).writeAsBytesSync(<int>[0xFF, 0xFE, 0xFD]);
      expect((await read('invalid.bin')).state, WorkspaceFileReadState.binary);
      File(workspacePath('control.bin')).writeAsBytesSync(<int>[1, 2, 3, 4, 65]);
      expect((await read('control.bin')).state, WorkspaceFileReadState.binary);
      File(workspacePath('utf8.txt')).writeAsBytesSync(<int>[0x63, 0x61, 0x66, 0xC3, 0xA9, 0x0A]);
      expect((await read('utf8.txt')).state, WorkspaceFileReadState.content);
      expect(transport.workspaceFileReadRequests, isEmpty);
    });

    test('text paging, clipping, revision and changed-since match today', () async {
      writeText('notes.txt', 'l1\nl2\nl3\nl4');

      final first = await read('notes.txt', limit: 2);
      expect(first.content, 'l1\nl2');
      expect(first.truncated, isTrue);
      expect(first.nextOffset, 2);
      expect(first.revision, isNotEmpty);
      expect(transport.workspaceFileReadRequests, isEmpty);

      final second = await read('notes.txt', offset: 2, limit: 2, expectedRevision: first.revision);
      expect(second.content, 'l3\nl4');
      expect(second.truncated, isFalse);
      expect(second.nextOffset, isNull);
      expect(second.revision, first.revision);

      writeText('long.txt', '${'a' * 2500}\n');
      final long = await read('long.txt', limit: 10);
      expect(long.content, '${'a' * 2000}... (line truncated to 2000 chars)');
      expect(transport.workspaceFileReadRequests, isEmpty);

      // A revision mismatch never serves the new file as a continuation page.
      writeText('notes.txt', 'l1\nl2\nl3\nl4-changed');
      final changed = await read('notes.txt', offset: 2, limit: 2, expectedRevision: first.revision);
      expect(transport.workspaceFileReadRequests, hasLength(1));
      expect(changed.content, _agentReply);
    });

    test('CRLF and CR separate logical lines like the agent reader', () async {
      writeText('crlf.txt', 'a\r\nb\rc');
      final result = await read('crlf.txt', limit: 10);
      expect(result.content, 'a\nb\nc');
      expect(result.truncated, isFalse);
    });
  });
}
