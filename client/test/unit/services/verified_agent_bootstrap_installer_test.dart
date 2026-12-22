import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_client/features/devices/data/daemon/verified_agent_bootstrap_installer.dart';
import 'package:sanad_client/infrastructure/platform/auto_update_service.dart';
import 'package:sanad_release_contract/release_contract.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeNativeUpdater implements NativeUpdateAdapter {
  int feedCount = 0;
  int intervalCount = 0;
  int checkCount = 0;
  void Function()? quitForUpdate;

  @override
  Future<void> checkForUpdates() async => checkCount++;
  @override
  Future<void> setFeedUrl(String url) async => feedCount++;
  @override
  Future<void> setScheduledCheckInterval(int seconds) async => intervalCount++;
  @override
  void setQuitForUpdateHandler(void Function()? callback) {
    quitForUpdate = callback;
  }
}

void main() {
  late Directory temporaryDirectory;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'sanad-bootstrap-test-',
    );
  });

  tearDown(() async {
    if (temporaryDirectory.existsSync()) {
      await temporaryDirectory.delete(recursive: true);
    }
  });

  test('reports bounded download progress that ends at completion', () async {
    final bytes = utf8.encode('verified-agent');
    final manifest = _manifest(
      size: bytes.length,
      digest: _sha256OfBytes(bytes),
    );
    final progress = <double>[];
    final installer = VerifiedAgentBootstrapInstaller(
      targetPath: '${temporaryDirectory.path}/bin/sanad',
      operatingSystem: 'linux',
      architecture: 'x64',
      client: MockClient(
        (request) async => request.url.path.endsWith('release-manifest.json')
            ? http.Response(jsonEncode(manifest), 200)
            : http.Response.bytes(bytes, 200),
      ),
    );

    await installer.install(targetVersion: '1.1.0', onProgress: progress.add);

    expect(progress, isNotEmpty);
    expect(progress.every((value) => value >= 0 && value <= 1), isTrue);
    expect(progress.last, 1.0);
  });

  group('packaged native runtime', () {
    // A Client-only install must carry dictation: the runtime is a second
    // artifact of the same manifest, verified by the same size/sha/trust rules,
    // and installed only after the executable itself is in place.
    Future<File> runtimeArchive(
      String tag,
      Map<String, String> members,
    ) async {
      // The release pipeline writes a deterministic ustar gzip with no extended
      // headers (`agent/tool/stt_native_archive.dart`), so the fixture is built
      // with a standard encoder instead of the host `tar`: bsdtar emits PAX
      // records a published runtime archive never contains, and the Client
      // decoder rightly refuses them.
      final archive = Archive();
      for (final entry in members.entries) {
        final name = 'native/$tag/${entry.key}';
        final bytes = utf8.encode(entry.value);
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
      }
      final file = File('${temporaryDirectory.path}/runtime.tar.gz');
      file.writeAsBytesSync(
        GZipEncoder().encode(TarEncoder().encode(archive)),
        flush: true,
      );
      return file;
    }

    Map<String, dynamic> manifestWithRuntime({
      required List<int> agentBytes,
      required String agentDigest,
      required File runtime,
      required List<int> runtimeBytes,
      String tag = 'linux-x64',
      String? runtimeDigest,
    }) {
      final manifest = _manifest(
        size: agentBytes.length,
        digest: agentDigest,
      );
      return {
        ...manifest,
        'artifacts': [
          for (final artifact in manifest['artifacts'] as List) artifact,
          {
            'component': 'agent-runtime',
            'platform': 'linux',
            'architecture': 'x64',
            'format': 'tar.gz',
            'filename': 'sanad-agent-runtime-1.1.0-$tag.tar.gz',
            'url':
                'https://github.com/EastStarAI/sanad-agent/releases/download/v1.1.0/sanad-agent-runtime-1.1.0-$tag.tar.gz',
            'sha256': runtimeDigest ?? _sha256OfBytes(runtimeBytes),
            'size': runtimeBytes.length,
            'public': true,
            'signature_type': 'github-attestation',
          },
        ],
      };
    }

    VerifiedAgentBootstrapInstaller installerFor({
      required List<int> agentBytes,
      required Map<String, dynamic> manifest,
      required List<int> runtimeBytes,
      int runtimeStatus = 200,
    }) =>
        VerifiedAgentBootstrapInstaller(
          targetPath: '${temporaryDirectory.path}/bin/sanad',
          operatingSystem: 'linux',
          architecture: 'x64',
          client: MockClient((request) async {
            if (request.url.path.endsWith('release-manifest.json')) {
              return http.Response(jsonEncode(manifest), 200);
            }
            if (request.url.path.endsWith('.tar.gz')) {
              return http.Response.bytes(runtimeBytes, runtimeStatus);
            }
            return http.Response.bytes(agentBytes, 200);
          }),
        );

    test('the runtime is installed beside the verified executable', () async {
      final agentBytes = utf8.encode('verified-agent');
      final runtime = await runtimeArchive('linux-x64', {
        'libsanad_whisper.so': 'shim',
        'libggml.so.1': 'ggml',
      });
      final runtimeBytes = runtime.readAsBytesSync();
      final installer = installerFor(
        agentBytes: agentBytes,
        manifest: manifestWithRuntime(
          agentBytes: agentBytes,
          agentDigest: _sha256OfBytes(agentBytes),
          runtime: runtime,
          runtimeBytes: runtimeBytes,
        ),
        runtimeBytes: runtimeBytes,
      );

      final result = await installer.install(targetVersion: '1.1.0');

      expect(result.status, AgentBootstrapStatus.installed);
      expect(
        result.runtimeStatus,
        AgentRuntimeBundleStatus.installed,
        reason: result.runtimeMessage,
      );
      expect(result.isSuccess, isTrue);
      final installed = File(
        '${temporaryDirectory.path}/bin/native/linux-x64/libsanad_whisper.so',
      );
      expect(installed.readAsStringSync(), 'shim');
      expect(
        Directory('${temporaryDirectory.path}/bin/native/linux-x64.rollback')
            .existsSync(),
        isFalse,
      );
    });

    test('a manifest without a runtime keeps the previous install valid',
        () async {
      final agentBytes = utf8.encode('verified-agent');
      final installer = installerFor(
        agentBytes: agentBytes,
        manifest: _manifest(
          size: agentBytes.length,
          digest: _sha256OfBytes(agentBytes),
        ),
        runtimeBytes: const [],
      );

      final result = await installer.install(targetVersion: '1.1.0');

      expect(result.runtimeStatus, AgentRuntimeBundleStatus.notPublished);
      expect(result.isSuccess, isTrue);
      expect(
        Directory('${temporaryDirectory.path}/bin/native').existsSync(),
        isFalse,
      );
    });

    test('a runtime checksum mismatch never fails the install', () async {
      final agentBytes = utf8.encode('verified-agent');
      final runtime = await runtimeArchive('linux-x64', {
        'libsanad_whisper.so': 'shim',
      });
      final runtimeBytes = runtime.readAsBytesSync();
      final installer = installerFor(
        agentBytes: agentBytes,
        manifest: manifestWithRuntime(
          agentBytes: agentBytes,
          agentDigest: _sha256OfBytes(agentBytes),
          runtime: runtime,
          runtimeBytes: runtimeBytes,
          runtimeDigest: 'c' * 64,
        ),
        runtimeBytes: runtimeBytes,
      );

      final result = await installer.install(targetVersion: '1.1.0');

      expect(result.runtimeStatus, AgentRuntimeBundleStatus.checksumFailed);
      expect(
        result.isSuccess,
        isTrue,
        reason: 'the verified Agent installs; only dictation is unavailable',
      );
      expect(
        result.runtimeFailureCause,
        NativeRuntimeInstall.checksumFailed,
        reason: 'readiness has to name the recorded cause',
      );
      expect(
        File('${temporaryDirectory.path}/bin/sanad').existsSync(),
        isTrue,
        reason: 'the Agent binary is installed',
      );
      expect(
        Directory('${temporaryDirectory.path}/bin/native/linux-x64')
            .existsSync(),
        isFalse,
        reason: 'an unverified archive is never extracted',
      );
      expect(
        NativeRuntimeInstall.read(
          Directory('${temporaryDirectory.path}/bin/native'),
        ),
        NativeRuntimeInstall.checksumFailed,
      );
    });

    test('an unexpected runtime member is refused before extraction',
        () async {
      final agentBytes = utf8.encode('verified-agent');
      final runtime = await runtimeArchive('linux-x64', {
        'libsanad_whisper.so': 'shim',
        'models/ggml-base.bin': 'model payload',
      });
      final runtimeBytes = runtime.readAsBytesSync();
      final installer = installerFor(
        agentBytes: agentBytes,
        manifest: manifestWithRuntime(
          agentBytes: agentBytes,
          agentDigest: _sha256OfBytes(agentBytes),
          runtime: runtime,
          runtimeBytes: runtimeBytes,
        ),
        runtimeBytes: runtimeBytes,
      );

      final result = await installer.install(targetVersion: '1.1.0');

      expect(result.runtimeStatus, AgentRuntimeBundleStatus.layoutRejected);
      expect(result.isSuccess, isTrue);
      expect(
        Directory('${temporaryDirectory.path}/bin/native/linux-x64')
            .existsSync(),
        isFalse,
      );
      expect(
        NativeRuntimeInstall.read(
          Directory('${temporaryDirectory.path}/bin/native'),
        ),
        NativeRuntimeInstall.layoutRejected,
      );
      expect(
        NativeRuntimeInstall.readDetail(
          Directory('${temporaryDirectory.path}/bin/native'),
        ),
        contains('unexpected_member'),
      );
    });

    test('an invalid runtime archive records an extraction failure', () async {
      final agentBytes = utf8.encode('verified-agent');
      final runtimeBytes = utf8.encode('not a gzip tar archive');
      final installer = installerFor(
        agentBytes: agentBytes,
        manifest: manifestWithRuntime(
          agentBytes: agentBytes,
          agentDigest: _sha256OfBytes(agentBytes),
          runtime: File('${temporaryDirectory.path}/unused.tar.gz'),
          runtimeBytes: runtimeBytes,
        ),
        runtimeBytes: runtimeBytes,
      );

      final result = await installer.install(targetVersion: '1.1.0');

      expect(result.runtimeStatus, AgentRuntimeBundleStatus.extractFailed);
      expect(result.isSuccess, isTrue);
      expect(
        result.runtimeFailureCause,
        NativeRuntimeInstall.extractFailed,
        reason: 'an unreadable archive is an extraction failure, not a layout one',
      );
      expect(
        NativeRuntimeInstall.read(
          Directory('${temporaryDirectory.path}/bin/native'),
        ),
        NativeRuntimeInstall.extractFailed,
      );
      expect(
        NativeRuntimeInstall.readDetail(
          Directory('${temporaryDirectory.path}/bin/native'),
        ),
        contains('invalid_archive'),
      );
    });

    test('a runtime download failure never fails the install', () async {
      final agentBytes = utf8.encode('verified-agent');
      final runtime = await runtimeArchive('linux-x64', {
        'libsanad_whisper.so': 'shim',
      });
      final runtimeBytes = runtime.readAsBytesSync();
      final installer = installerFor(
        agentBytes: agentBytes,
        manifest: manifestWithRuntime(
          agentBytes: agentBytes,
          agentDigest: _sha256OfBytes(agentBytes),
          runtime: runtime,
          runtimeBytes: runtimeBytes,
        ),
        runtimeBytes: runtimeBytes,
        runtimeStatus: 503,
      );

      final result = await installer.install(targetVersion: '1.1.0');

      expect(result.runtimeStatus, AgentRuntimeBundleStatus.downloadFailed);
      expect(
        result.isSuccess,
        isTrue,
        reason: 'a transient runtime download must not block the Agent',
      );
      expect(
        File('${temporaryDirectory.path}/bin/sanad').existsSync(),
        isTrue,
      );
      expect(
        NativeRuntimeInstall.read(
          Directory('${temporaryDirectory.path}/bin/native'),
        ),
        NativeRuntimeInstall.downloadFailed,
      );
    });
  });

  test('installs exactly the verified manifest artifact', () async {
    final bytes = utf8.encode('verified-agent');
    final artifactFile = File('${temporaryDirectory.path}/artifact')..writeAsBytesSync(bytes);
    final manifest = _manifest(
      size: bytes.length,
      digest: await sha256OfFile(artifactFile),
    );
    final target = '${temporaryDirectory.path}/bin/sanad';
    final installer = VerifiedAgentBootstrapInstaller(
      targetPath: target,
      operatingSystem: 'linux',
      architecture: 'x64',
      client: MockClient((request) async {
        if (request.url.path.endsWith('release-manifest.json')) {
          return http.Response(jsonEncode(manifest), 200);
        }
        return http.Response.bytes(bytes, 200);
      }),
    );

    expect((await installer.install(targetVersion: '1.1.0')).isSuccess, isTrue);
    expect(File(target).readAsBytesSync(), bytes);
  });

  // The Client shares the release contract with the Agent, so a manifest that
  // adds a component after this build was compiled must not break Agent
  // bootstrap: the unknown target is ignored and the selected artifact is still
  // verified by size, SHA-256, and trust policy.
  test('accepts a manifest that declares a target this build predates', () async {
    final bytes = utf8.encode('forward-compatible-agent');
    final manifest = _manifest(
      size: bytes.length,
      digest: _sha256OfBytes(bytes),
    );
    manifest['artifacts'] = [
      ...manifest['artifacts']! as List,
      {
        'component': 'agent-launcher',
        'platform': 'macos',
        'architecture': 'x64',
        'format': 'executable',
        'filename': 'sanad-agent-launcher-1.1.0-macos-x64',
        'url':
            'https://github.com/EastStarAI/sanad-agent/releases/download/'
            'v1.1.0/sanad-agent-launcher-1.1.0-macos-x64',
        'sha256': _sha256OfBytes([1, 2, 3]),
        'size': 3,
        'public': true,
        'signature_type': 'github-attestation',
      },
    ];
    final target = '${temporaryDirectory.path}/bin/sanad';
    final installer = VerifiedAgentBootstrapInstaller(
      targetPath: target,
      operatingSystem: 'linux',
      architecture: 'x64',
      client: MockClient((request) async {
        if (request.url.path.endsWith('release-manifest.json')) {
          return http.Response(jsonEncode(manifest), 200);
        }
        return http.Response.bytes(bytes, 200);
      }),
    );

    expect((await installer.install(targetVersion: '1.1.0')).isSuccess, isTrue);
    expect(File(target).readAsBytesSync(), bytes);
  });

  test('a refused release chain is reported as a trust failure', () async {
    // The reported Windows failure: the transport reaches the release host and
    // the certificate is refused, so nothing may be downloaded and the raw
    // BoringSSL text must never become the user-facing message.
    final target = '${temporaryDirectory.path}/bin/sanad';
    final installer = VerifiedAgentBootstrapInstaller(
      targetPath: target,
      operatingSystem: 'linux',
      architecture: 'x64',
      client: MockClient(
        (request) async => throw const HandshakeException(
          'CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate',
        ),
      ),
    );

    final result = await installer.install(targetVersion: '1.1.0');

    expect(result.status, AgentBootstrapStatus.tlsTrustFailed);
    expect(result.message, isNull);
    expect(File(target).existsSync(), isFalse);
  });

  test('a refused artifact chain keeps the verified executable in place', () async {
    final previous = utf8.encode('previous-agent');
    final target = File('${temporaryDirectory.path}/bin/sanad')..createSync(recursive: true);
    await target.writeAsBytes(previous);
    final bytes = utf8.encode('verified-agent');
    final manifest = _manifest(
      size: bytes.length,
      digest: _sha256OfBytes(bytes),
    );
    final installer = VerifiedAgentBootstrapInstaller(
      targetPath: target.path,
      operatingSystem: 'linux',
      architecture: 'x64',
      client: MockClient(
        (request) async => request.url.path.endsWith('release-manifest.json')
            ? http.Response(jsonEncode(manifest), 200)
            : throw const HandshakeException(
                'CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate',
              ),
      ),
    );

    final result = await installer.install(targetVersion: '1.1.0');

    expect(result.status, AgentBootstrapStatus.tlsTrustFailed);
    expect(await target.readAsBytes(), previous);
  });

  group('hosted manifest fallback', () {
    // Dart on Windows and Linux does not complete a chain whose issuer is absent
    // locally, while the OS store does. A release edge that omits the Sectigo
    // intermediate therefore refuses in the Client only. The fallback keeps the
    // install working without relaxing anything: it swaps the metadata host, and
    // version, size, SHA-256, and platform trust still decide.
    final mirror = Uri.parse('https://updates.example.test/release-manifest.json');

    test('a refused primary chain falls back to the published copy', () async {
      final bytes = utf8.encode('verified-agent');
      final manifest = _manifest(
        size: bytes.length,
        digest: _sha256OfBytes(bytes),
      );
      final contacted = <String>[];
      final installer = VerifiedAgentBootstrapInstaller(
        targetPath: '${temporaryDirectory.path}/bin/sanad',
        operatingSystem: 'linux',
        architecture: 'x64',
        fallbackManifestUri: mirror,
        client: MockClient((request) async {
          contacted.add(request.url.host);
          if (request.url.host == 'github.com' &&
              request.url.path.endsWith('release-manifest.json')) {
            throw const HandshakeException(
              'CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate',
            );
          }
          return request.url.path.endsWith('release-manifest.json')
              ? http.Response(jsonEncode(manifest), 200)
              : http.Response.bytes(bytes, 200);
        }),
      );

      final result = await installer.install(targetVersion: '1.1.0');

      expect(result.status, AgentBootstrapStatus.installed);
      expect(contacted.first, 'github.com');
      expect(contacted, contains('updates.example.test'));
    });

    test('a healthy primary never contacts the fallback host', () async {
      final bytes = utf8.encode('verified-agent');
      final manifest = _manifest(
        size: bytes.length,
        digest: _sha256OfBytes(bytes),
      );
      var fallbackContacts = 0;
      final installer = VerifiedAgentBootstrapInstaller(
        targetPath: '${temporaryDirectory.path}/bin/sanad',
        operatingSystem: 'linux',
        architecture: 'x64',
        fallbackManifestUri: mirror,
        client: MockClient((request) async {
          if (request.url.host == 'updates.example.test') fallbackContacts++;
          return request.url.path.endsWith('release-manifest.json')
              ? http.Response(jsonEncode(manifest), 200)
              : http.Response.bytes(bytes, 200);
        }),
      );

      expect((await installer.install(targetVersion: '1.1.0')).isSuccess, isTrue);
      expect(fallbackContacts, 0);
    });

    test('the fallback is never used for an HTTP or network failure', () async {
      // Only a refused certificate is host-specific. A 5xx or an unreachable
      // primary is a real outage and must surface, not be retried elsewhere.
      var fallbackContacts = 0;
      final installer = VerifiedAgentBootstrapInstaller(
        targetPath: '${temporaryDirectory.path}/bin/sanad',
        operatingSystem: 'linux',
        architecture: 'x64',
        fallbackManifestUri: mirror,
        client: MockClient((request) async {
          if (request.url.host == 'updates.example.test') fallbackContacts++;
          return http.Response('upstream unavailable', 503);
        }),
      );

      final result = await installer.install(targetVersion: '1.1.0');

      expect(result.status, AgentBootstrapStatus.networkFailed);
      expect(fallbackContacts, 0);
    });

    test('a fallback that is also refused stays a trust failure', () async {
      final installer = VerifiedAgentBootstrapInstaller(
        targetPath: '${temporaryDirectory.path}/bin/sanad',
        operatingSystem: 'linux',
        architecture: 'x64',
        fallbackManifestUri: mirror,
        client: MockClient(
          (request) async => throw const HandshakeException(
            'CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate',
          ),
        ),
      );

      final result = await installer.install(targetVersion: '1.1.0');

      expect(result.status, AgentBootstrapStatus.tlsTrustFailed);
    });

    test('a mirror manifest that lags the target still fails closed', () async {
      // Publication is transactional but not instantaneous, so a lagging mirror
      // must never install a different Agent than the Client asked for.
      final bytes = utf8.encode('verified-agent');
      final manifest = _manifest(
        size: bytes.length,
        digest: _sha256OfBytes(bytes),
      );
      final installer = VerifiedAgentBootstrapInstaller(
        targetPath: '${temporaryDirectory.path}/bin/sanad',
        operatingSystem: 'linux',
        architecture: 'x64',
        fallbackManifestUri: mirror,
        client: MockClient((request) async {
          if (request.url.host == 'github.com' &&
              request.url.path.endsWith('release-manifest.json')) {
            throw const HandshakeException(
              'CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate',
            );
          }
          return http.Response(jsonEncode(manifest), 200);
        }),
      );

      final result = await installer.install(targetVersion: '1.2.0');

      expect(result.status, AgentBootstrapStatus.targetMismatch);
      expect(File('${temporaryDirectory.path}/bin/sanad').existsSync(), isFalse);
    });
  });

  test('isolated artifact mirror keeps canonical manifest trust metadata', () async {
    final bytes = utf8.encode('mirrored-agent');
    final artifactFile = File('${temporaryDirectory.path}/artifact')..writeAsBytesSync(bytes);
    final manifest = _manifest(
      size: bytes.length,
      digest: await sha256OfFile(artifactFile),
    );
    Uri? requestedArtifact;
    final installer = VerifiedAgentBootstrapInstaller(
      targetPath: '${temporaryDirectory.path}/bin/sanad',
      manifestUri: Uri.parse('http://127.0.0.1/release-manifest.json'),
      artifactMirrorUri: Uri.parse('http://127.0.0.1/artifacts/'),
      operatingSystem: 'linux',
      architecture: 'x64',
      client: MockClient((request) async {
        if (request.url.path.endsWith('release-manifest.json')) {
          return http.Response(jsonEncode(manifest), 200);
        }
        requestedArtifact = request.url;
        return http.Response.bytes(bytes, 200);
      }),
    );

    expect((await installer.install(targetVersion: '1.1.0')).isSuccess, isTrue);
    expect(
      requestedArtifact?.toString(),
      'http://127.0.0.1/artifacts/sanad-agent-1.1.0-linux-x64',
    );
  });

  test('rejects a manifest version mismatch before downloading', () async {
    var artifactRequested = false;
    final manifest = _manifest(size: 3, digest: List.filled(64, '0').join());
    final installer = VerifiedAgentBootstrapInstaller(
      targetPath: '${temporaryDirectory.path}/sanad',
      operatingSystem: 'linux',
      architecture: 'x64',
      client: MockClient((request) async {
        if (!request.url.path.endsWith('release-manifest.json')) {
          artifactRequested = true;
        }
        return http.Response(jsonEncode(manifest), 200);
      }),
    );

    final result = await installer.install(targetVersion: '1.2.0');

    expect(result.status, AgentBootstrapStatus.targetMismatch);
    expect(artifactRequested, isFalse);
  });

  test('Windows unsigned agent passes metadata, size, and checksum policy', () async {
    final bytes = utf8.encode('unsigned-windows-agent');
    final artifactFile = File('${temporaryDirectory.path}/candidate.exe')..writeAsBytesSync(bytes);
    final manifest = _manifest(
      size: bytes.length,
      digest: await sha256OfFile(artifactFile),
    );
    final artifact = (manifest['artifacts']! as List).single as Map<String, dynamic>;
    artifact
      ..['platform'] = 'windows'
      ..['filename'] = 'sanad-agent-1.1.0-windows-x64.exe'
      ..['url'] = 'https://github.com/EastStarAI/sanad-agent/releases/download/v1.1.0/sanad-agent-1.1.0-windows-x64.exe'
      ..['signature_type'] = 'unsigned+github-attestation';
    final target = '${temporaryDirectory.path}/sanad.exe';
    final installer = VerifiedAgentBootstrapInstaller(
      targetPath: target,
      operatingSystem: 'windows',
      architecture: 'x64',
      client: MockClient((request) async {
        if (request.url.path.endsWith('release-manifest.json')) {
          return http.Response(jsonEncode(manifest), 200);
        }
        return http.Response.bytes(bytes, 200);
      }),
    );

    final result = await installer.install(targetVersion: '1.1.0');

    expect(result.status, AgentBootstrapStatus.installed);
    expect(File(target).readAsBytesSync(), bytes);
  });

  test('macOS keeps the existing agent when publisher trust fails', () async {
    final bytes = utf8.encode('candidate');
    final artifactFile = File('${temporaryDirectory.path}/candidate')..writeAsBytesSync(bytes);
    final manifest = _manifest(
      size: bytes.length,
      digest: await sha256OfFile(artifactFile),
    );
    final artifact = (manifest['artifacts']! as List).single as Map<String, dynamic>;
    artifact
      ..['platform'] = 'macos'
      ..['architecture'] = 'arm64'
      ..['filename'] = 'sanad-agent-1.1.0-macos-arm64'
      ..['url'] = 'https://github.com/EastStarAI/sanad-agent/releases/download/v1.1.0/sanad-agent-1.1.0-macos-arm64'
      ..['signature_type'] = 'developer-id+notarization+github-attestation';
    final target = File('${temporaryDirectory.path}/sanad')..writeAsStringSync('existing');
    final installer = VerifiedAgentBootstrapInstaller(
      targetPath: target.path,
      operatingSystem: 'macos',
      architecture: 'arm64',
      platformVerifier: (_, _) async => false,
      client: MockClient((request) async {
        if (request.url.path.endsWith('release-manifest.json')) {
          return http.Response(jsonEncode(manifest), 200);
        }
        return http.Response.bytes(bytes, 200);
      }),
    );

    final result = await installer.install(targetVersion: '1.1.0');

    expect(result.status, AgentBootstrapStatus.trustFailed);
    expect(result.message, contains('stage=platform_verifier'));
    expect(target.readAsStringSync(), 'existing');
  });

  test('macOS reports the typed stage and sanitized detail of a detailed trust failure', () async {
    final bytes = utf8.encode('candidate');
    final artifactFile = File('${temporaryDirectory.path}/candidate')..writeAsBytesSync(bytes);
    final manifest = _manifest(
      size: bytes.length,
      digest: await sha256OfFile(artifactFile),
    );
    final artifact = (manifest['artifacts']! as List).single as Map<String, dynamic>;
    artifact
      ..['platform'] = 'macos'
      ..['architecture'] = 'arm64'
      ..['filename'] = 'sanad-agent-1.1.0-macos-arm64'
      ..['url'] = 'https://github.com/EastStarAI/sanad-agent/releases/download/v1.1.0/sanad-agent-1.1.0-macos-arm64'
      ..['signature_type'] = 'developer-id+notarization+github-attestation';
    final target = File('${temporaryDirectory.path}/sanad')..writeAsStringSync('existing');
    final installer = VerifiedAgentBootstrapInstaller(
      targetPath: target.path,
      operatingSystem: 'macos',
      architecture: 'arm64',
      detailedPlatformVerifier: (file, _) async => PlatformTrustResult.untrusted(
        stage: PlatformTrustStage.publisherRequirement,
        exitCode: 3,
        detail: sanitizePlatformVerifierOutput('${file.path}: untrusted publisher', filePath: file.path),
      ),
      client: MockClient((request) async {
        if (request.url.path.endsWith('release-manifest.json')) {
          return http.Response(jsonEncode(manifest), 200);
        }
        return http.Response.bytes(bytes, 200);
      }),
    );

    final result = await installer.install(targetVersion: '1.1.0');

    expect(result.status, AgentBootstrapStatus.trustFailed);
    expect(result.message, contains('stage=publisher_requirement: exit=3: <artifact>: untrusted publisher'));
    expect(result.message, isNot(contains(temporaryDirectory.path)));
    expect(target.readAsStringSync(), 'existing');
    expect(File('${target.path}.bootstrap-staged').existsSync(), isFalse);
  });

  test('keeps the existing executable when verification fails', () async {
    final target = File('${temporaryDirectory.path}/sanad')..writeAsStringSync('existing');
    final manifest = _manifest(size: 3, digest: List.filled(64, '0').join());
    final installer = VerifiedAgentBootstrapInstaller(
      targetPath: target.path,
      operatingSystem: 'linux',
      architecture: 'x64',
      client: MockClient((request) async {
        if (request.url.path.endsWith('release-manifest.json')) {
          return http.Response(jsonEncode(manifest), 200);
        }
        return http.Response.bytes([1, 2, 3], 200);
      }),
    );

    expect(
      (await installer.install(targetVersion: '1.1.0')).status,
      AgentBootstrapStatus.checksumFailed,
    );
    expect(target.readAsStringSync(), 'existing');
  });

  test('packaged macOS startup schedules without an interactive check', () async {
    final native = _FakeNativeUpdater();
    final service = AutoUpdateService.test(
      native: native,
      client: MockClient((_) async => http.Response('', 500)),
      platform: 'macos',
      sourceRun: false,
      currentVersion: () async => '1.0.0',
      launch: (_) async => true,
    );

    await service.initialize();
    await service.initialize();

    expect(native.feedCount, 1);
    expect(native.intervalCount, 1);
    expect(native.checkCount, 0);
  });

  test('packaged desktop manual check uses the interactive native API', () async {
    for (final platform in ['macos', 'windows']) {
      final native = _FakeNativeUpdater();
      final service = AutoUpdateService.test(
        native: native,
        client: MockClient((_) async => http.Response('', 500)),
        platform: platform,
        sourceRun: false,
        currentVersion: () async => '1.0.0',
        launch: (_) async => true,
      );

      await service.initialize();
      final result = await service.checkForUpdates();

      expect(result.status, ClientUpdateStatus.checkStarted);
      expect(native.checkCount, 1, reason: platform);
      service.dispose();
    }
  });

  test('packaged Windows updater flushes once before native installation quit', () async {
    final native = _FakeNativeUpdater();
    var flushCount = 0;
    final exitCodes = <int>[];
    final service = AutoUpdateService.test(
      native: native,
      client: MockClient((_) async => http.Response('', 500)),
      platform: 'windows',
      sourceRun: false,
      currentVersion: () async => '1.0.0',
      launch: (_) async => true,
      beforeQuitForUpdate: () async => flushCount++,
      quit: exitCodes.add,
    );

    await service.initialize();
    expect(native.quitForUpdate, isNotNull);
    native.quitForUpdate!();
    native.quitForUpdate?.call();
    await Future<void>.delayed(Duration.zero);

    expect(flushCount, 1);
    expect(exitCodes, [0]);
    expect(native.quitForUpdate, isNull);
  });

  test('packaged macOS keeps its native Sparkle quit handoff', () async {
    final native = _FakeNativeUpdater();
    final service = AutoUpdateService.test(
      native: native,
      client: MockClient((_) async => http.Response('', 500)),
      platform: 'macos',
      sourceRun: false,
      currentVersion: () async => '1.0.0',
      launch: (_) async => true,
    );

    await service.initialize();

    expect(native.quitForUpdate, isNull);
  });

  test('source runs never initialize the packaged updater', () async {
    final native = _FakeNativeUpdater();
    final service = AutoUpdateService.test(
      native: native,
      client: MockClient((_) async => http.Response('', 500)),
      platform: 'macos',
      sourceRun: true,
      currentVersion: () async => '1.0.0',
      launch: (_) async => true,
    );
    await service.initialize();
    expect((await service.checkForUpdates()).status, ClientUpdateStatus.sourceManaged);
    expect(native.checkCount, 0);
  });

  test('Linux opens only a newer canonical artifact', () async {
    Uri? opened;
    final service = AutoUpdateService.test(
      native: _FakeNativeUpdater(),
      client: MockClient((_) async => http.Response(jsonEncode(_linuxClientManifest()), 200)),
      platform: 'linux',
      sourceRun: false,
      currentVersion: () async => '1.0.0',
      launch: (uri) async {
        opened = uri;
        return true;
      },
    );
    await service.initialize();
    expect((await service.checkForUpdates()).status, ClientUpdateStatus.updateOpened);
    expect(opened?.host, 'github.com');
    expect(opened?.path, endsWith('sanad-client-1.1.0-linux-x64.deb'));
  });
}

Map<String, dynamic> _linuxClientManifest() => {
  'schema_version': 1,
  'version': '1.1.0',
  'build_number': 2,
  'tag': 'v1.1.0',
  'commit': '1234567890abcdef',
  'channel': 'stable',
  'repository': 'EastStarAI/sanad-agent',
  'artifacts': [
    {
      'component': 'client',
      'platform': 'linux',
      'architecture': 'x64',
      'format': 'deb',
      'filename': 'sanad-client-1.1.0-linux-x64.deb',
      'url': 'https://github.com/EastStarAI/sanad-agent/releases/download/v1.1.0/sanad-client-1.1.0-linux-x64.deb',
      'sha256': List.filled(64, 'a').join(),
      'size': 42,
      'public': true,
      'signature_type': 'github-attestation',
    },
  ],
};

String _sha256OfBytes(List<int> bytes) =>
    sha256.convert(bytes).toString();

Map<String, dynamic> _manifest({required int size, required String digest}) => {
  'schema_version': 1,
  'version': '1.1.0',
  'build_number': 2,
  'tag': 'v1.1.0',
  'commit': '1234567890abcdef',
  'channel': 'stable',
  'repository': 'EastStarAI/sanad-agent',
  'artifacts': [
    {
      'component': 'agent',
      'platform': 'linux',
      'architecture': 'x64',
      'format': 'executable',
      'filename': 'sanad-agent-1.1.0-linux-x64',
      'url': 'https://github.com/EastStarAI/sanad-agent/releases/download/v1.1.0/sanad-agent-1.1.0-linux-x64',
      'sha256': digest,
      'size': size,
      'public': true,
      'signature_type': 'github-attestation',
    },
  ],
};
