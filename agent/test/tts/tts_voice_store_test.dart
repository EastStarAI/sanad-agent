// The Egyptian voice package: catalog rows, download, resume, digest, member
// bounds, executable bits, free space, the atomic replace over a running
// helper, and delete. The archive is a small test tar.gz served from loopback.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sanad_agent/infrastructure/stt/stt_native_platform.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
import 'package:sanad_agent/infrastructure/tts/egyptian_tts_worker.dart';
import 'package:sanad_agent/infrastructure/tts/tts_egyptian_config.dart';
import 'package:sanad_agent/infrastructure/tts/tts_voice_catalog.dart';
import 'package:sanad_agent/infrastructure/tts/tts_voice_store.dart';
import 'package:test/test.dart';

/// A shell `eghelper` that completes the ready handshake and exits on `quit`,
/// so the worker runs a real process from the installed folder.
const String _helperScript = r'''#!/bin/sh
printf '{"type":"ready","protocol":1,"sample_rate":24000,"voices":{"male":0,"female":1},"chunk_samples":2048,"max_phonemes":512}\n'
while read -r line; do
  case "$line" in *'"quit"'*) exit 0;; esac
done
''';

/// Loopback server for one archive: records `Range`, can cut the first body
/// short, and paces a body so a cancel lands mid-transfer.
class _ArchiveServer {
  Uint8List bytes = Uint8List(0);
  int requests = 0;
  final List<String?> ranges = <String?>[];
  bool dropFirstBody = false;
  int chunkBytes = 0;
  Duration chunkPause = Duration.zero;

  late HttpServer server;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests++;
      final range = request.headers.value(HttpHeaders.rangeHeader);
      ranges.add(range);
      var start = 0;
      if (range != null) {
        final match = RegExp(r'bytes=(\d+)-').firstMatch(range);
        start = int.parse(match!.group(1)!);
      }
      final slice = bytes.sublist(start);
      final response = request.response;
      response.statusCode = start > 0
          ? HttpStatus.partialContent
          : HttpStatus.ok;
      if (start > 0) {
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${bytes.length - 1}/${bytes.length}',
        );
      }
      response.contentLength = slice.length;
      if (dropFirstBody && requests == 1) {
        final socket = await response.detachSocket(writeHeaders: false);
        final status = start > 0 ? '206 Partial Content' : '200 OK';
        final contentRange = start > 0
            ? 'Content-Range: bytes $start-${bytes.length - 1}/${bytes.length}\r\n'
            : '';
        socket.add(
          utf8.encode(
            'HTTP/1.1 $status\r\n$contentRange'
            'Content-Length: ${slice.length}\r\n\r\n',
          ),
        );
        socket.add(slice.sublist(0, slice.length ~/ 3));
        await socket.flush();
        socket.destroy();
        return;
      }
      if (chunkBytes <= 0) {
        response.add(slice);
      } else {
        for (var offset = 0; offset < slice.length; offset += chunkBytes) {
          final end = offset + chunkBytes < slice.length
              ? offset + chunkBytes
              : slice.length;
          response.add(slice.sublist(offset, end));
          await response.flush();
          if (chunkPause > Duration.zero) {
            await Future<void>.delayed(chunkPause);
          }
        }
      }
      await response.close();
    });
  }

  Future<void> stop() => server.close(force: true);
}

void main() {
  late Directory home;
  late Directory workspace;
  late _ArchiveServer server;
  var archiveCounter = 0;

  setUp(() async {
    home = Directory.systemTemp.createTempSync('tts-voice-home-');
    workspace = Directory.systemTemp.createTempSync('tts-voice-pkg-');
    server = _ArchiveServer();
    await server.start();
  });

  tearDown(() async {
    await server.stop();
    for (final dir in [home, workspace]) {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
  });

  /// Builds a gzip tar with the host `tar`, exactly like the release job does.
  Future<Uint8List> buildArchive(
    Map<String, String> files, {
    Map<String, String> executables = const {},
    Map<String, String> links = const {},
    String? name,
  }) async {
    final staging = Directory(
      '${workspace.path}/pkg-${name ?? archiveCounter++}',
    )..createSync(recursive: true);
    files.forEach((member, contents) {
      File('${staging.path}/$member')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(contents);
    });
    for (final member in executables.keys) {
      final chmod = Process.runSync('chmod', ['755', '${staging.path}/$member']);
      expect(chmod.exitCode, 0, reason: '${chmod.stderr}');
    }
    links.forEach((member, target) {
      Link('${staging.path}/$member')
        ..parent.createSync(recursive: true)
        ..createSync(target);
    });
    final names = {...files.keys, ...executables.keys, ...links.keys}.toList();
    final archive = File('${workspace.path}/pkg-${archiveCounter++}.tar.gz');
    final result = Process.runSync('tar', [
      '-czf',
      archive.path,
      '-C',
      staging.path,
      ...names,
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    return archive.readAsBytesSync();
  }

  /// A small valid package: the running helper plus a 100 KB payload member.
  Future<Uint8List> goodArchive({String payload = 'v1'}) => buildArchive(
    {
      'eghelper': _helperScript,
      '_internal/data.txt': List<String>.filled(20000, payload).join('\n'),
    },
    executables: {'eghelper': _helperScript},
  );

  TtsVoicePackage packageFor(
    Uint8List archive, {
    String? url,
    String? sha,
    int unpacked = 1024,
    List<String> executables = const ['eghelper'],
  }) => TtsVoicePackage(
    target: 'macos-arm64',
    version: '1.0.0',
    url:
        url ??
        'http://${server.server.address.address}:${server.server.port}/pkg.tar.gz',
    sha256: sha ?? sha256.convert(archive).toString(),
    packedBytes: archive.length,
    unpackedBytes: unpacked,
    executables: executables,
  );

  TtsVoiceStore storeWith({int? freeBytes}) => TtsVoiceStore(
    sanadHome: home.path,
    freeSpaceProbe: freeBytes == null ? (_) async => null : (_) async => freeBytes,
  );

  Future<void> waitFor(bool Function() condition, String what) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) fail('timed out waiting for $what');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  group('catalog', () {
    test('one row per shipped target and none is hosted yet', () {
      expect(
        kTtsVoiceCatalog.map((row) => row.target).toSet(),
        {'macos-arm64', 'macos-x64', 'windows-x64', 'linux-x64', 'linux-arm64'},
      );
      for (final row in kTtsVoiceCatalog) {
        expect(row.version, '1.0.0', reason: row.target);
        expect(row.hosted, isFalse, reason: row.target);
        expect(row.url, isEmpty, reason: row.target);
        expect(row.sha256, isEmpty, reason: row.target);
      }
      // The Agent ships no Windows arm64 build, so no row exists for it.
      expect(ttsVoicePackageFor('windows-arm64'), isNull);
      expect(ttsVoicePackageFor('macos-arm64')?.archiveName,
          'eghelper-1.0.0-macos-arm64.tar.gz');
    });

    test('the running target resolves and its helper folder follows the layout',
        () {
      final tag = SttNativeTarget.tryCurrent()?.tag;
      expect(tag, isNotNull);
      final row = ttsVoicePackageFor(tag!) ?? ttsVoicePackageFor('macos-arm64')!;
      expect(
        ttsVoiceHelperDir('/home/user/.sanad', row),
        '/home/user/.sanad/models/tts/eghelper/1.0.0/${row.target}',
      );
    });

    test('a row without an address or digest is not_hosted', () async {
      final store = storeWith();
      await expectLater(
        store.install(kTtsVoiceCatalog.first),
        throwsA(
          isA<SttException>().having((error) => error.code, 'code', 'not_hosted'),
        ),
      );
      expect(server.requests, 0);
    });
  });

  group('install', () {
    test('installs the pinned archive and sets the executable bit', () async {
      server.bytes = await goodArchive();
      final package = packageFor(server.bytes);
      final store = storeWith();
      final phases = <TtsVoiceInstallPhase>[];

      await store.install(package, onPhase: phases.add);

      final dir = store.installDir(package);
      expect(store.isInstalled(package), isTrue);
      expect(
        File('$dir/_internal/data.txt').readAsStringSync(),
        contains('v1'),
      );
      expect(
        File('$dir/eghelper').statSync().mode & 0x49,
        isNot(0),
        reason: 'the helper must keep its +x bit',
      );
      expect(File(store.partialPath(package)).existsSync(), isFalse);
      expect(phases, containsAllInOrder([
        TtsVoiceInstallPhase.verifying,
        TtsVoiceInstallPhase.extracting,
        TtsVoiceInstallPhase.activating,
      ]));
    });

    test('a non-https address outside loopback is refused', () async {
      server.bytes = await goodArchive();
      final package = packageFor(
        server.bytes,
        url: 'http://example.com/pkg.tar.gz',
      );
      final store = storeWith();

      await expectLater(
        store.install(package),
        throwsA(
          isA<SttException>().having((error) => error.code, 'code', 'download_failed'),
        ),
      );
      expect(server.requests, 0);
      expect(store.isInstalled(package), isFalse);
    });

    test('a broken body resumes from the bytes it kept', () async {
      server.bytes = await goodArchive();
      server.dropFirstBody = true;
      final package = packageFor(server.bytes);
      final store = storeWith();

      await store.install(package);

      expect(server.requests, greaterThanOrEqualTo(2));
      expect(server.ranges.first, isNull);
      expect(server.ranges[1], startsWith('bytes='));
      expect(store.isInstalled(package), isTrue);
    });

    test('a cancel keeps the partial and installs nothing', () async {
      // Cancel lands mid-transfer, before any digest is compared: the body is
      // incompressible so it arrives in several paced chunks.
      server.bytes = Uint8List.fromList(
        List<int>.generate(256 * 1024, (index) => (index * 2654435761) & 0xff),
      );
      server.chunkBytes = 8192;
      server.chunkPause = const Duration(milliseconds: 5);
      final package = packageFor(server.bytes);
      final store = storeWith();
      var cancelled = false;

      await expectLater(
        store.install(
          package,
          onProgress: (_, received, _) {
            if (received > 0) cancelled = true;
          },
          isCancelled: () => cancelled,
        ),
        throwsA(
          isA<SttException>().having((error) => error.code, 'code', 'cancelled'),
        ),
      );

      final partial = File(store.partialPath(package));
      expect(partial.existsSync(), isTrue);
      expect(partial.lengthSync(), greaterThan(0));
      expect(Directory(store.installDir(package)).existsSync(), isFalse);
    });

    test('a digest mismatch deletes the partial and unpacks nothing', () async {
      server.bytes = await goodArchive();
      final package = packageFor(server.bytes, sha: '0' * 64);
      final store = storeWith();

      await expectLater(
        store.install(package),
        throwsA(
          isA<SttException>()
              .having((error) => error.code, 'code', 'checksum_mismatch'),
        ),
      );

      expect(File(store.partialPath(package)).existsSync(), isFalse);
      expect(Directory(store.installDir(package)).existsSync(), isFalse);
      expect(server.requests, 1);
    });

    test('a volume that cannot hold the package refuses before writing',
        () async {
      server.bytes = await goodArchive();
      final package = packageFor(server.bytes, unpacked: 8 * 1024 * 1024);
      final store = storeWith(freeBytes: 1024 * 1024);

      await expectLater(
        store.install(package),
        throwsA(
          isA<SttException>().having((error) => error.code, 'code', 'storage_full'),
        ),
      );
      expect(server.requests, 0);
      expect(File(store.partialPath(package)).existsSync(), isFalse);
    });

    test('an unknown free space never refuses an install', () async {
      server.bytes = await goodArchive();
      final package = packageFor(server.bytes);

      await storeWith().install(package);

      expect(storeWith().isInstalled(package), isTrue);
    });

    test('a member outside the folder is refused', () async {
      // An absolute member name only exists in an archive written with `-P`.
      final abs = File('${workspace.path}/outside.txt')..writeAsStringSync('x');
      final crafted = File('${workspace.path}/abs.tar.gz');
      final tar = Process.runSync('tar', [
        '-cPzf',
        crafted.path,
        '-C',
        workspace.path,
        abs.path,
      ]);
      expect(tar.exitCode, 0, reason: '${tar.stderr}');
      server.bytes = crafted.readAsBytesSync();
      final store = storeWith();
      final package = packageFor(server.bytes);

      await expectLater(
        store.install(package),
        throwsA(
          isA<SttException>()
              .having((error) => error.code, 'code', 'extract_failed'),
        ),
      );
      expect(Directory(store.installDir(package)).existsSync(), isFalse);
      expect(
        Directory('${store.root}/.staging').existsSync(),
        isFalse,
      );
    });

    test('a hidden member is refused', () async {
      server.bytes = await buildArchive({
        'eghelper': _helperScript,
        '.secret': 'x',
      });
      final store = storeWith();

      await expectLater(
        store.install(packageFor(server.bytes)),
        throwsA(
          isA<SttException>().having((error) => error.code, 'code', 'extract_failed'),
        ),
      );
    });

    test('a link that leaves the folder is refused', () async {
      server.bytes = await buildArchive(
        {'eghelper': _helperScript},
        links: {'escape': '../../outside'},
      );
      final store = storeWith();

      await expectLater(
        store.install(packageFor(server.bytes)),
        throwsA(
          isA<SttException>().having((error) => error.code, 'code', 'extract_failed'),
        ),
      );
    });

    test('a link that stays inside the folder is installed', () async {
      server.bytes = await buildArchive(
        {'eghelper': _helperScript},
        executables: {'eghelper': _helperScript},
        links: {'alias': 'eghelper'},
      );
      final store = storeWith();
      final package = packageFor(server.bytes);

      await store.install(package);

      expect(store.isInstalled(package), isTrue);
      expect(
        Link('${store.installDir(package)}/alias').existsSync(),
        isTrue,
      );
    });

    test('a member without the executable bit fails the install', () async {
      server.bytes = await buildArchive({'eghelper': _helperScript});
      final store = storeWith();
      final package = packageFor(server.bytes);

      await expectLater(
        store.install(package),
        throwsA(
          isA<SttException>().having((error) => error.code, 'code', 'extract_failed'),
        ),
      );
      expect(Directory(store.installDir(package)).existsSync(), isFalse);
    });

    test('replaces the installed folder while a helper runs', () async {
      server.bytes = await goodArchive();
      var package = packageFor(server.bytes);
      final store = storeWith();
      await store.install(package);

      final worker = EgyptianTtsWorker(
        config: TtsEgyptianConfig(
          helperDir: store.installDir(package),
          readyTimeout: const Duration(seconds: 20),
          shutdownTimeout: const Duration(milliseconds: 500),
        ),
      );
      addTearDown(worker.close);
      worker.speak('hello', id: 'one').listen(
        (_) {},
        onError: (Object _) {},
        onDone: () {},
      );
      await waitFor(() => worker.state == TtsWorkerState.ready, 'helper ready');

      server.bytes = await goodArchive(payload: 'v2');
      package = packageFor(server.bytes);
      await store.install(package);

      expect(
        worker.state,
        TtsWorkerState.stopped,
        reason: 'the running helper must be closed before the swap',
      );
      expect(store.isInstalled(package), isTrue);
      expect(
        File('${store.installDir(package)}/_internal/data.txt')
            .readAsStringSync(),
        contains('v2'),
      );
      expect(
        Directory('${store.installDir(package)}.rollback').existsSync(),
        isFalse,
      );
    });
  });

  group('delete', () {
    test('removes the installed folder and closes its worker', () async {
      server.bytes = await goodArchive();
      final package = packageFor(server.bytes);
      final store = storeWith();
      await store.install(package);
      final worker = EgyptianTtsWorker(
        config: TtsEgyptianConfig(helperDir: store.installDir(package)),
      );
      addTearDown(worker.close);
      worker.speak('hello', id: 'one').listen(
        (_) {},
        onError: (Object _) {},
        onDone: () {},
      );
      await waitFor(() => worker.state == TtsWorkerState.ready, 'helper ready');

      await store.delete(package);

      expect(Directory(store.installDir(package)).existsSync(), isFalse);
      expect(store.isInstalled(package), isFalse);
      expect(worker.state, TtsWorkerState.stopped);
    });
  });
}
