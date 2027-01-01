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
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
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

/// A row with no address or digest: the `not_hosted` state, on its own,
/// independent of the published catalog rows.
const TtsVoicePackage _unhostedPackage = TtsVoicePackage(
  target: 'macos-arm64',
  version: '1.0.0',
  packedBytes: 1,
  unpackedBytes: 1,
  executables: ['eghelper'],
);

/// Loopback server for one archive: records `Range`, can cut the first body
/// short, and paces a body so a cancel lands mid-transfer.
class _ArchiveServer {
  Uint8List bytes = Uint8List(0);
  int requests = 0;
  final List<String?> ranges = <String?>[];
  bool dropFirstBody = false;
  int chunkBytes = 0;
  Duration chunkPause = Duration.zero;

  /// When set, answers `302` to this location (`''` redirects to itself).
  String? redirectTo;

  late HttpServer server;

  String url(String path) =>
      'http://${server.address.address}:${server.port}$path';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests++;
      final redirect = redirectTo;
      if (redirect != null) {
        request.response
          ..statusCode = HttpStatus.found
          ..headers.set(
            HttpHeaders.locationHeader,
            redirect.isEmpty ? request.uri.toString() : redirect,
          );
        await request.response.close();
        return;
      }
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
  late _ArchiveServer destination;
  var archiveCounter = 0;

  setUp(() async {
    home = Directory.systemTemp.createTempSync('tts-voice-home-');
    workspace = Directory.systemTemp.createTempSync('tts-voice-pkg-');
    server = _ArchiveServer();
    destination = _ArchiveServer();
    await server.start();
    await destination.start();
  });

  tearDown(() async {
    await server.stop();
    await destination.stop();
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
      final chmod = Process.runSync('chmod', [
        '755',
        '${staging.path}/$member',
      ]);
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

  /// A small valid package: the running helper plus a 120 KB payload member.
  Future<Uint8List> goodArchive({String payload = 'v1'}) => buildArchive(
    {
      'eghelper': _helperScript,
      '_internal/data.txt':
          '$payload\n${List<String>.generate(40000, (index) => ((index * 2654435761) & 0xff).toRadixString(16).padLeft(2, '0')).join('\n')}',
    },
    executables: {'eghelper': _helperScript},
  );

  TtsVoicePackage packageFor(
    Uint8List archive, {
    String? url,
    String? sha,
    int unpacked = 160 * 1024,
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
    httpClient: HttpClient.new,
    freeSpaceProbe: freeBytes == null
        ? (_) async => null
        : (_) async => freeBytes,
  );

  Future<void> waitFor(bool Function() condition, String what) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) fail('timed out waiting for $what');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  group('catalog', () {
    test('one hosted row per shipped target, fully pinned', () {
      expect(kTtsVoiceCatalog.map((row) => row.target).toSet(), {
        'macos-arm64',
        'macos-x64',
        'windows-x64',
        'linux-x64',
        'linux-arm64',
      });
      final hex64 = RegExp(r'^[0-9a-f]{64}$');
      for (final row in kTtsVoiceCatalog) {
        expect(row.version, '1.0.0', reason: row.target);
        expect(row.hosted, isTrue, reason: row.target);
        final url = Uri.tryParse(row.url);
        expect(url?.scheme, 'https', reason: row.target);
        expect(url?.host, 'github.com', reason: row.target);
        expect(
          url?.path,
          '/SanadAgent/sanad-egyptian-voice/releases/download/'
          'v1.0.0/${row.archiveName}',
          reason: row.target,
        );
        expect(hex64.hasMatch(row.sha256), isTrue, reason: row.target);
        expect(row.packedBytes, greaterThan(0), reason: row.target);
        expect(row.unpackedBytes, greaterThan(0), reason: row.target);
      }
      // The Agent ships no Windows arm64 build, so no row exists for it.
      expect(ttsVoicePackageFor('windows-arm64'), isNull);
      expect(
        ttsVoicePackageFor('macos-arm64')?.archiveName,
        'eghelper-1.0.0-macos-arm64.tar.gz',
      );
    });

    test(
      'the running target resolves and its helper folder follows the layout',
      () {
        final tag = SttNativeTarget.tryCurrent()?.tag;
        expect(tag, isNotNull);
        final row =
            ttsVoicePackageFor(tag!) ?? ttsVoicePackageFor('macos-arm64')!;
        expect(
          ttsVoiceHelperDir('/home/user/.sanad', row),
          '/home/user/.sanad/models/tts/eghelper/1.0.0/${row.target}',
        );
      },
    );

    test('a row without an address or digest is not_hosted', () async {
      final store = storeWith();
      await expectLater(
        store.install(_unhostedPackage),
        throwsA(
          isA<SttException>().having(
            (error) => error.code,
            'code',
            'not_hosted',
          ),
        ),
      );
      expect(server.requests, 0);
    });

    test('not_hosted never builds an HTTP client', () async {
      final store = TtsVoiceStore(
        sanadHome: home.path,
        httpClient: () => throw StateError('the HTTP client was built'),
      );
      await expectLater(
        store.install(_unhostedPackage),
        throwsA(
          isA<SttException>().having(
            (error) => error.code,
            'code',
            'not_hosted',
          ),
        ),
      );
    });
  });

  group('redirects', () {
    final pinned = Uri.parse(
      'https://github.com/SanadAgent/egyptian-voice/releases/download/v1.0.0/'
      'eghelper-1.0.0-macos-arm64.tar.gz',
    );
    final asset = Uri.parse(
      'https://release-assets.githubusercontent.com/github-production-asset/1/x',
    );

    test('only the pinned repository and its asset hosts are https hops', () {
      expect(ttsVoiceRedirect(pinned, asset), asset);
      expect(
        ttsVoiceRedirect(
          pinned,
          Uri.parse(
            'https://github.com/SanadAgent/egyptian-voice/releases/download/v1.0.0/b.tar.gz',
          ),
        ),
        isNotNull,
      );
      expect(
        ttsVoiceRedirect(
          asset,
          Uri.parse('https://objects.githubusercontent.com/x'),
        ),
        isNotNull,
      );
      for (final refused in [
        'https://github.com/other/repo/x.tar.gz',
        'https://github.com/SanadAgent/another-repo/releases/download/v1/x',
        'https://github.com/EastStarAI/sanad-agent/releases/download/v1/x',
        'https://evilygithubusercontent.com/x',
        'http://release-assets.githubusercontent.com/x',
        'https://example.com/x',
      ]) {
        expect(
          ttsVoiceRedirect(pinned, Uri.parse(refused)),
          isNull,
          reason: refused,
        );
      }
      expect(ttsVoiceRedirect(asset, pinned), isNull);
    });

    test(
      'the SanadAgent release origin accepts its already verified archive',
      () async {
        final bytes = await goodArchive();
        final package = packageFor(bytes, url: pinned.toString());
        final store = TtsVoiceStore(
          sanadHome: home.path,
          freeSpaceProbe: (_) async => null,
          httpClient: () =>
              throw const SttException('not_hosted', 'unexpected download'),
        );
        final partial = File(store.partialPath(package));
        partial.parent.createSync(recursive: true);
        partial.writeAsBytesSync(bytes);
        await store.install(package);
        expect(store.isInstalled(package), isTrue);
      },
    );

    test('a loopback fixture redirects only to loopback', () {
      final from = Uri.parse('http://127.0.0.1:9/pkg.tar.gz');
      expect(
        ttsVoiceRedirect(from, Uri.parse('http://127.0.0.1:10/pkg.tar.gz')),
        isNotNull,
      );
      expect(ttsVoiceRedirect(from, pinned), isNull);
    });

    test('a loopback redirect hop is followed', () async {
      server.bytes = await goodArchive();
      destination.bytes = server.bytes;
      server.redirectTo = destination.url('/moved.tar.gz');
      final package = packageFor(server.bytes);
      final store = storeWith();

      await store.install(package);

      expect(server.requests, 1);
      expect(destination.requests, 1);
      expect(store.isInstalled(package), isTrue);
    });

    test('a refused redirect is never requested', () async {
      server.bytes = await goodArchive();
      server.redirectTo = 'http://example.com/pkg.tar.gz';
      final package = packageFor(server.bytes);
      final store = storeWith();

      await expectLater(
        store.install(package),
        throwsA(
          isA<SttException>().having(
            (error) => error.code,
            'code',
            'download_failed',
          ),
        ),
      );
      expect(server.requests, 1);
      expect(store.isInstalled(package), isFalse);
    });

    test('more than five redirects are refused', () async {
      server.bytes = await goodArchive();
      server.redirectTo = '';
      final package = packageFor(server.bytes);
      final store = storeWith();

      await expectLater(
        store.install(package),
        throwsA(
          isA<SttException>().having(
            (error) => error.code,
            'code',
            'download_failed',
          ),
        ),
      );
      expect(server.requests, 6);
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
      expect(
        phases,
        containsAllInOrder([
          TtsVoiceInstallPhase.verifying,
          TtsVoiceInstallPhase.extracting,
          TtsVoiceInstallPhase.activating,
        ]),
      );
    });

    test('installs an archive that wraps its members in eghelper/', () async {
      server.bytes = await buildArchive(
        {
          'eghelper/eghelper': _helperScript,
          'eghelper/_internal/data.txt': 'wrapped',
        },
        executables: {'eghelper/eghelper': _helperScript},
      );
      final package = packageFor(server.bytes);
      final store = storeWith();

      await store.install(package);

      final dir = store.installDir(package);
      expect(store.isInstalled(package), isTrue);
      expect(File('$dir/_internal/data.txt').readAsStringSync(), 'wrapped');
      expect(Directory('$dir/eghelper').existsSync(), isFalse);
      expect(Directory(store.stagingDir(package)).existsSync(), isFalse);
    });

    for (final sibling in ['file', 'link']) {
      test('rejects a wrapped package with a sibling $sibling', () async {
        server.bytes = await buildArchive(
          {
            'eghelper/eghelper': _helperScript,
            if (sibling == 'file') 'extra.txt': 'unexpected sibling',
          },
          executables: {'eghelper/eghelper': _helperScript},
          links: {if (sibling == 'link') 'extra': 'eghelper/eghelper'},
        );
        final package = packageFor(server.bytes);
        final store = storeWith();

        await expectLater(
          store.install(package),
          throwsA(
            isA<SttException>().having(
              (error) => error.code,
              'code',
              'extract_failed',
            ),
          ),
        );
        expect(store.isInstalled(package), isFalse);
        expect(Directory(store.stagingDir(package)).existsSync(), isFalse);
      });
    }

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
          isA<SttException>().having(
            (error) => error.code,
            'code',
            'download_failed',
          ),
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
          isA<SttException>().having(
            (error) => error.code,
            'code',
            'cancelled',
          ),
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
          isA<SttException>().having(
            (error) => error.code,
            'code',
            'checksum_mismatch',
          ),
        ),
      );

      expect(File(store.partialPath(package)).existsSync(), isFalse);
      expect(Directory(store.installDir(package)).existsSync(), isFalse);
      expect(server.requests, 1);
    });

    test(
      'a volume that cannot hold the package refuses before writing',
      () async {
        server.bytes = await goodArchive();
        final package = packageFor(server.bytes, unpacked: 8 * 1024 * 1024);
        final store = storeWith(freeBytes: 1024 * 1024);

        await expectLater(
          store.install(package),
          throwsA(
            isA<SttException>().having(
              (error) => error.code,
              'code',
              'storage_full',
            ),
          ),
        );
        expect(server.requests, 0);
        expect(File(store.partialPath(package)).existsSync(), isFalse);
      },
    );

    test('an unknown free space never refuses an install', () async {
      server.bytes = await goodArchive();
      final package = packageFor(server.bytes);

      await storeWith().install(package);

      expect(storeWith().isInstalled(package), isTrue);
    });

    test('an absolute member only lands inside the staging folder', () async {
      // An absolute member name only exists in an archive written with `-P`;
      // the file it names outside the folder must stay untouched.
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
          isA<SttException>().having(
            (error) => error.code,
            'code',
            'extract_failed',
          ),
        ),
      );
      expect(abs.readAsStringSync(), 'x');
      expect(Directory(store.installDir(package)).existsSync(), isFalse);
      expect(Directory(store.stagingDir(package)).existsSync(), isFalse);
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
          isA<SttException>().having(
            (error) => error.code,
            'code',
            'extract_failed',
          ),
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
      expect(Link('${store.installDir(package)}/alias').existsSync(), isTrue);
    });

    test(
      'an archive larger than its declared unpacked size is refused',
      () async {
        server.bytes = await goodArchive();
        final store = storeWith();
        final package = packageFor(server.bytes, unpacked: 1024);

        await expectLater(
          store.install(package),
          throwsA(
            isA<SttException>().having(
              (error) => error.code,
              'code',
              'extract_failed',
            ),
          ),
        );
        expect(Directory(store.installDir(package)).existsSync(), isFalse);
      },
    );

    test('an archive containing a named pipe is refused', () async {
      final helper = File('${workspace.path}/eghelper')
        ..writeAsStringSync(_helperScript);
      expect(Process.runSync('chmod', ['755', helper.path]).exitCode, 0);
      expect(Process.runSync('mkfifo', ['${workspace.path}/pipe']).exitCode, 0);
      final archive = '${workspace.path}/pipe.tar.gz';
      expect(
        Process.runSync('tar', [
          '-czf',
          archive,
          '-C',
          workspace.path,
          'eghelper',
          'pipe',
        ]).exitCode,
        0,
      );
      server.bytes = File(archive).readAsBytesSync();
      final store = storeWith();
      final package = packageFor(server.bytes);
      await expectLater(
        store.install(package),
        throwsA(
          isA<SttException>().having(
            (error) => error.code,
            'code',
            'extract_failed',
          ),
        ),
      );
      expect(store.isInstalled(package), isFalse);
    }, skip: Platform.isWindows);

    test('a package missing a required executable is refused', () async {
      server.bytes = await buildArchive({'other.txt': 'x'});
      final store = storeWith();

      await expectLater(
        store.install(packageFor(server.bytes)),
        throwsA(
          isA<SttException>().having(
            (error) => error.code,
            'code',
            'extract_failed',
          ),
        ),
      );
    });

    test('a cancel after the last chunk keeps the checked archive', () async {
      server.bytes = await goodArchive();
      final package = packageFor(server.bytes);
      final store = storeWith();
      var cancelled = false;

      await expectLater(
        store.install(
          package,
          onProgress: (_, received, total) {
            if (received == total) cancelled = true;
          },
          isCancelled: () => cancelled,
        ),
        throwsA(
          isA<SttException>().having(
            (error) => error.code,
            'code',
            'cancelled',
          ),
        ),
      );

      expect(
        File(store.partialPath(package)).lengthSync(),
        server.bytes.length,
      );
      expect(Directory(store.installDir(package)).existsSync(), isFalse);
      // The retry reuses the verified archive instead of downloading again.
      await store.install(package);
      expect(server.requests, 1);
      expect(store.isInstalled(package), isTrue);
    });

    test(
      'a cancel during extraction keeps the archive and installs nothing',
      () async {
        server.bytes = await goodArchive();
        final package = packageFor(server.bytes);
        final store = storeWith();
        var cancelled = false;

        await expectLater(
          store.install(
            package,
            onPhase: (phase) {
              if (phase == TtsVoiceInstallPhase.extracting) cancelled = true;
            },
            isCancelled: () => cancelled,
          ),
          throwsA(
            isA<SttException>().having(
              (error) => error.code,
              'code',
              'cancelled',
            ),
          ),
        );

        expect(Directory(store.installDir(package)).existsSync(), isFalse);
        expect(
          Directory('${store.root}/.staging/${package.target}').existsSync(),
          isFalse,
        );
        await store.install(package);
        expect(server.requests, 1);
        expect(store.isInstalled(package), isTrue);
      },
    );

    test('a second install joins the running one and delete is busy', () async {
      server.bytes = await goodArchive();
      server.chunkBytes = 4096;
      server.chunkPause = const Duration(milliseconds: 30);
      final package = packageFor(server.bytes);
      final store = storeWith();

      final first = store.install(package);
      await waitFor(() => server.requests == 1, 'download started');
      final joined = store.install(package);
      await expectLater(
        store.delete(package),
        throwsA(
          isA<SttException>().having((error) => error.code, 'code', 'busy'),
        ),
      );
      await Future.wait([first, joined]);

      expect(server.requests, 1);
      expect(store.isInstalled(package), isTrue);
    });

    test('an interrupted swap restores the previous install first', () async {
      server.bytes = await goodArchive();
      final store = storeWith();
      final package = packageFor(server.bytes, sha: '0' * 64);
      final rollback = Directory('${store.root}/.rollback/${package.target}')
        ..createSync(recursive: true);
      File('${rollback.path}/eghelper').writeAsStringSync('old');

      await expectLater(
        store.install(package),
        throwsA(
          isA<SttException>().having(
            (error) => error.code,
            'code',
            'checksum_mismatch',
          ),
        ),
      );

      expect(
        File('${store.installDir(package)}/eghelper').readAsStringSync(),
        'old',
      );
      expect(rollback.existsSync(), isFalse);
    });

    test('a member without the executable bit fails the install', () async {
      server.bytes = await buildArchive({'eghelper': _helperScript});
      final store = storeWith();
      final package = packageFor(server.bytes);

      await expectLater(
        store.install(package),
        throwsA(
          isA<SttException>().having(
            (error) => error.code,
            'code',
            'extract_failed',
          ),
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
        packageManaged: true,
        config: TtsEgyptianConfig(
          helperDir: store.installDir(package),
          readyTimeout: const Duration(seconds: 20),
          shutdownTimeout: const Duration(milliseconds: 500),
        ),
      );
      addTearDown(worker.close);
      final racingRead = Completer<Object>();
      worker
          .speak('hello', id: 'one')
          .listen(
            (_) {},
            onError: (Object _) {
              worker
                  .speak('during swap', id: 'racing')
                  .listen(
                    (_) {},
                    onError: (Object error) => racingRead.complete(error),
                    onDone: () {
                      if (!racingRead.isCompleted) {
                        racingRead.complete('read restarted');
                      }
                    },
                  );
            },
          );
      await waitFor(() => worker.state == TtsWorkerState.ready, 'helper ready');

      server.bytes = await buildArchive(
        {
          'eghelper/eghelper': _helperScript,
          'eghelper/_internal/data.txt': 'v2',
        },
        executables: {'eghelper/eghelper': _helperScript},
      );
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
        Directory('${store.root}/.rollback/${package.target}').existsSync(),
        isFalse,
      );
      expect(
        await racingRead.future.timeout(const Duration(seconds: 2)),
        isA<TtsException>().having((error) => error.code, 'code', 'stopped'),
      );
      // The same worker, not a disposed one: the next sentence starts the new
      // helper again in the same daemon.
      worker
          .speak('again', id: 'two')
          .listen((_) {}, onError: (Object _) {}, onDone: () {});
      await waitFor(
        () => worker.state == TtsWorkerState.ready,
        'helper restarted',
      );
    });

    test('a helper from a typed folder is not touched', () async {
      server.bytes = await goodArchive();
      final package = packageFor(server.bytes);
      final store = storeWith();
      final typedDir = Directory('${store.root}/typed')
        ..createSync(recursive: true);
      final typedHelper = File('${typedDir.path}/eghelper')
        ..writeAsStringSync(_helperScript);
      Process.runSync('chmod', ['755', typedHelper.path]);
      final typed = EgyptianTtsWorker(
        config: TtsEgyptianConfig(helperDir: typedDir.path),
      );
      addTearDown(typed.close);
      typed
          .speak('hello', id: 'one')
          .listen((_) {}, onError: (Object _) {}, onDone: () {});
      await waitFor(() => typed.state == TtsWorkerState.ready, 'typed ready');

      await store.install(package);

      expect(typed.state, TtsWorkerState.ready);
    });
  });

  group('delete', () {
    test('removes the installed folder and closes its worker', () async {
      server.bytes = await goodArchive();
      final package = packageFor(server.bytes);
      final store = storeWith();
      await store.install(package);
      final worker = EgyptianTtsWorker(
        packageManaged: true,
        config: TtsEgyptianConfig(helperDir: store.installDir(package)),
      );
      addTearDown(worker.close);
      worker
          .speak('hello', id: 'one')
          .listen((_) {}, onError: (Object _) {}, onDone: () {});
      await waitFor(() => worker.state == TtsWorkerState.ready, 'helper ready');

      await store.delete(package);

      expect(Directory(store.installDir(package)).existsSync(), isFalse);
      expect(store.isInstalled(package), isFalse);
      expect(worker.state, TtsWorkerState.stopped);
      // The worker stays usable: the next sentence reports the missing helper
      // (`not_installed`), not a permanently closed engine (`closed`).
      await expectLater(
        worker.speak('again', id: 'two').toList(),
        throwsA(
          isA<TtsException>().having(
            (error) => error.code,
            'code',
            'not_installed',
          ),
        ),
      );
    });
  });
}
