import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/core/update/agent_runtime_bundle.dart';
import 'package:sanad_agent/core/update/agent_update_service.dart';
import 'package:sanad_release_contract/release_contract.dart';
import 'package:test/test.dart';

/// A failure to download or verify the packaged `agent-runtime` archive disables
/// **dictation only**.
///
/// The Agent update is the path that matters most here: a user who never
/// dictates must still receive the executable update, and the reason the runtime
/// is absent has to survive in a form dictation readiness can report. Trust
/// strictness is unchanged — an unverified archive is never extracted.
void main() {
  late Directory workspace;
  late File executable;

  setUp(() {
    workspace = Directory.systemTemp.createTempSync('agent-update-policy-');
    executable = File('${workspace.path}/sanad-agent')
      ..writeAsStringSync('installed-agent');
  });

  tearDown(() {
    if (workspace.existsSync()) workspace.deleteSync(recursive: true);
  });

  String digestOf(List<int> bytes) => sha256.convert(bytes).toString();

  List<int> agentBytes() => 'new-agent'.codeUnits;

  File runtimeArchive({
    Map<String, String> members = const {},
    String tag = 'linux-x64',
  }) {
    final staging = Directory('${workspace.path}/runtime-staging/native/$tag')
      ..createSync(recursive: true);
    final contents = members.isEmpty
        ? {'libsanad_whisper.so': 'shim'}
        : members;
    contents.forEach((name, value) {
      final file = File('${staging.path}/$name');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(value);
    });
    final archive = File('${workspace.path}/runtime.tar.gz');
    final tar = Process.runSync('tar', [
      '-czf',
      archive.path,
      '-C',
      '${workspace.path}/runtime-staging',
      'native/$tag',
    ]);
    expect(tar.exitCode, 0, reason: '${tar.stderr}');
    return archive;
  }

  String manifestJson({
    required File runtime,
    String? runtimeDigest,
    String version = '1.1.0',
    bool publishRuntime = true,
    String platform = 'linux',
    String architecture = 'x64',
  }) {
    final bytes = agentBytes();
    final agentSignature = platform == 'windows'
        ? 'unsigned+github-attestation'
        : 'github-attestation';
    final artifacts = <Map<String, Object?>>[
      {
        'component': 'agent',
        'platform': platform,
        'architecture': architecture,
        'format': 'executable',
        'filename': 'sanad-agent-$version-$platform-$architecture',
        'url':
            'https://github.com/EastStarAI/sanad-agent/releases/download/'
            'v$version/sanad-agent-$version-$platform-$architecture',
        'sha256': digestOf(bytes),
        'size': bytes.length,
        'public': true,
        'signature_type': agentSignature,
      },
      if (publishRuntime)
        {
          'component': 'agent-runtime',
          'platform': platform,
          'architecture': architecture,
          'format': 'tar.gz',
          'filename':
              'sanad-agent-runtime-$version-$platform-$architecture.tar.gz',
          'url':
              'https://github.com/EastStarAI/sanad-agent/releases/download/'
              'v$version/sanad-agent-runtime-$version-$platform-$architecture.tar.gz',
          'sha256':
              runtimeDigest ?? digestOf(runtime.readAsBytesSync()),
          'size': runtime.lengthSync(),
          'public': true,
          'signature_type': 'github-attestation',
        },
    ];
    return jsonEncode(
      ReleaseManifest(
        schemaVersion: 1,
        version: ReleaseVersion.parse(version),
        buildNumber: 2,
        tag: 'v$version',
        commit: 'b' * 40,
        channel: ReleaseChannel.stable,
        repository: 'EastStarAI/sanad-agent',
        artifacts: [
          for (final artifact in artifacts) ReleaseArtifact.fromJson(artifact),
        ],
      ).toJson(),
    );
  }

  AgentUpdateService serviceFor({
    required String manifest,
    required List<int> runtimeBody,
    int runtimeStatus = 200,
    String currentVersion = '1.0.0',
    String operatingSystem = 'linux',
    String architecture = 'x64',
    Future<bool> Function(String script)? replacementScheduler,
    Uri? artifactMirrorUri,
    Future<void> Function(Directory, Directory)? directoryRenamer,
    void Function(Uri uri)? onManifestRequest,
    http.Response Function(Uri uri)? manifestResponse,
    http.Response Function(Uri uri)? runtimeResponse,
  }) {
    MockClient client() => MockClient((request) async {
      if (request.url.path.endsWith('release-manifest.json') ||
          request.url.path.endsWith('release-manifest-rc.json')) {
        onManifestRequest?.call(request.url);
        return manifestResponse?.call(request.url) ??
            http.Response(manifest, 200);
      }
      if (request.url.path.endsWith('.tar.gz')) {
        return runtimeResponse?.call(request.url) ??
            http.Response.bytes(runtimeBody, runtimeStatus);
      }
      return http.Response.bytes(agentBytes(), 200);
    });
    return AgentUpdateService(
      currentVersion: currentVersion,
      executablePath: executable.path,
      isSourceManaged: false,
      manifestUri: Uri.parse('https://example.invalid/release-manifest.json'),
      operatingSystem: operatingSystem,
      architecture: architecture,
      artifactMirrorUri: artifactMirrorUri,
      platformVerifier: (file, operatingSystem) async => true,
      replacementScheduler: replacementScheduler,
      runtimeBundle: directoryRenamer == null
          ? null
          : AgentRuntimeBundle(
              client: client(),
              operatingSystem: operatingSystem,
              architecture: architecture,
              platformVerifier: (file, operatingSystem) async => true,
              directoryRenamer: directoryRenamer,
            ),
      client: client(),
    );
  }

  Directory nativeRoot() => Directory('${workspace.path}/native');

  Future<void> expectRetryRefused({
    required String currentVersion,
    String manifestVersion = '1.1.0',
    http.Response Function(Uri uri)? manifestResponse,
    List<Uri>? expectedRequests,
  }) async {
    final runtime = runtimeArchive(
      tag: 'windows-x64',
      members: {'sanad_whisper.dll': 'newer'},
    );
    final live = Directory('${nativeRoot().path}/windows-x64')
      ..createSync(recursive: true);
    File('${live.path}/sanad_whisper.dll').writeAsStringSync('old');
    await NativeRuntimeInstall.record(
      nativeRoot(),
      NativeRuntimeInstall.layoutRejected,
      detail: 'the previous runtime was rejected',
    );
    final requested = <Uri>[];
    final service = serviceFor(
      manifest: manifestJson(
        runtime: runtime,
        version: manifestVersion,
        platform: 'windows',
        architecture: 'x64',
      ),
      runtimeBody: runtime.readAsBytesSync(),
      currentVersion: currentVersion,
      operatingSystem: 'windows',
      architecture: 'x64',
      onManifestRequest: requested.add,
      manifestResponse: manifestResponse,
    );

    final result = await service.refreshRuntime();

    expect(result.status, AgentRuntimeBundleStatus.downloadFailed);
    expect(File('${live.path}/sanad_whisper.dll').readAsStringSync(), 'old');
    expect(
      Directory('${nativeRoot().path}/windows-x64.staged').existsSync(),
      isFalse,
    );
    expect(
      NativeRuntimeInstall.read(nativeRoot()),
      NativeRuntimeInstall.downloadFailed,
    );
    expect(
      NativeRuntimeInstall.readDetail(nativeRoot()),
      isNot('the previous runtime was rejected'),
    );
    if (expectedRequests != null) expect(requested, expectedRequests);
  }

  test('a runtime download error never blocks the Agent update', () async {
    final runtime = runtimeArchive();
    final service = serviceFor(
      manifest: manifestJson(runtime: runtime),
      runtimeBody: const [],
      runtimeStatus: 503,
    );

    final result = await service.update();

    expect(result.status, AgentUpdateStatus.restartRequired);
    expect(result.isSuccess, isTrue);
    expect(result.runtimeStatus, AgentRuntimeBundleStatus.downloadFailed);
    expect(
      executable.readAsStringSync(),
      isNot('installed-agent'),
      reason: 'the verified executable is replaced',
    );
    expect(
      NativeRuntimeInstall.read(nativeRoot()),
      NativeRuntimeInstall.downloadFailed,
      reason: 'dictation readiness names the recorded cause',
    );
  });

  test('a runtime checksum mismatch never blocks the Agent update', () async {
    final runtime = runtimeArchive();
    final service = serviceFor(
      manifest: manifestJson(runtime: runtime, runtimeDigest: 'd' * 64),
      runtimeBody: runtime.readAsBytesSync(),
    );

    final result = await service.update();

    expect(result.status, AgentUpdateStatus.restartRequired);
    expect(result.isSuccess, isTrue);
    expect(result.runtimeStatus, AgentRuntimeBundleStatus.checksumFailed);
    expect(
      Directory('${nativeRoot().path}/linux-x64').existsSync(),
      isFalse,
      reason: 'an unverified archive is never extracted',
    );
    expect(
      NativeRuntimeInstall.read(nativeRoot()),
      NativeRuntimeInstall.checksumFailed,
    );
  });

  test('a verified runtime installs and leaves no failure recorded', () async {
    final runtime = runtimeArchive();
    await NativeRuntimeInstall.record(
      nativeRoot(),
      NativeRuntimeInstall.downloadFailed,
    );
    final service = serviceFor(
      manifest: manifestJson(runtime: runtime),
      runtimeBody: runtime.readAsBytesSync(),
    );

    final result = await service.update();

    expect(result.status, AgentUpdateStatus.restartRequired);
    expect(result.runtimeStatus, AgentRuntimeBundleStatus.installed);
    expect(
      File('${nativeRoot().path}/linux-x64/libsanad_whisper.so').existsSync(),
      isTrue,
    );
    expect(NativeRuntimeInstall.read(nativeRoot()), isNull);
  });

  test('the runtime bundle downloads from the service artifact mirror',
      () async {
    final runtime = runtimeArchive();
    Uri? runtimeUri;
    final service = serviceFor(
      manifest: manifestJson(runtime: runtime),
      runtimeBody: runtime.readAsBytesSync(),
      artifactMirrorUri: Uri.parse('http://127.0.0.1/artifacts/'),
      runtimeResponse: (uri) {
        runtimeUri = uri;
        return http.Response.bytes(runtime.readAsBytesSync(), 200);
      },
    );

    final result = await service.update();

    expect(result.runtimeStatus, AgentRuntimeBundleStatus.installed);
    expect(
      runtimeUri.toString(),
      'http://127.0.0.1/artifacts/'
      'sanad-agent-runtime-1.1.0-linux-x64.tar.gz',
    );
  });

  test('a release without a runtime still updates and clears the record',
      () async {
    final runtime = runtimeArchive();
    await NativeRuntimeInstall.record(
      nativeRoot(),
      NativeRuntimeInstall.downloadFailed,
    );
    final service = serviceFor(
      manifest: manifestJson(runtime: runtime, publishRuntime: false),
      runtimeBody: const [],
    );

    final result = await service.update();

    expect(result.status, AgentUpdateStatus.restartRequired);
    expect(result.runtimeStatus, AgentRuntimeBundleStatus.notPublished);
    expect(NativeRuntimeInstall.read(nativeRoot()), isNull);
  });

  test(
      'a Windows update stages the sherpa runtime, preserves the marker, and '
      'schedules the replacement transaction', () async {
    final runtime = runtimeArchive(
      tag: 'windows-x64',
      members: {
        'sanad_whisper.dll': 'shim',
        'sherpa/onnxruntime.dll': 'onnx',
        'sherpa/sherpa-onnx-c-api.dll': 'api',
      },
    );
    await NativeRuntimeInstall.record(
      nativeRoot(),
      NativeRuntimeInstall.layoutRejected,
      detail: 'the runtime archive contained an unexpected member.',
    );
    String? capturedScript;
    final service = serviceFor(
      manifest: manifestJson(
        runtime: runtime,
        platform: 'windows',
        architecture: 'x64',
      ),
      runtimeBody: runtime.readAsBytesSync(),
      operatingSystem: 'windows',
      architecture: 'x64',
      replacementScheduler: (script) async {
        capturedScript = script;
        return true;
      },
    );

    final result = await service.update();

    expect(result.status, AgentUpdateStatus.restartRequired);
    expect(result.runtimeStatus, AgentRuntimeBundleStatus.stagedForRestart);
    expect(result.runtimeStagedPath, isNotNull);
    final staged = Directory(result.runtimeStagedPath!);
    expect(staged.existsSync(), isTrue);
    expect(
      File('${staged.path}/sherpa/onnxruntime.dll').readAsStringSync(),
      'onnx',
    );
    expect(
      NativeRuntimeInstall.read(nativeRoot()),
      NativeRuntimeInstall.layoutRejected,
      reason: 'the marker stays truthful until the replacement commits',
    );
    expect(
      await service.scheduleWindowsReplacement(result),
      isTrue,
    );
    expect(capturedScript, isNotNull);
    expect(
      capturedScript,
      contains("\$runtimeStaged = '${result.runtimeStagedPath}'"),
    );
    expect(
      capturedScript,
      contains("\$runtimeTarget = '${staged.path.replaceAll('.staged', '')}'"),
    );
    expect(
      capturedScript,
      contains(r'Remove-Item -LiteralPath $runtimeFailureMarker -Force'),
    );
    expect(
      capturedScript,
      contains(r'Remove-Item -LiteralPath $runtimeFailureDetail -Force'),
    );
  });

  test('a Windows retry swaps the verified runtime in and clears the marker',
      () async {
    final runtime = runtimeArchive(
      tag: 'windows-x64',
      members: {
        'sanad_whisper.dll': 'shim',
        'sherpa/onnxruntime.dll': 'onnx',
      },
    );
    final live = Directory('${nativeRoot().path}/windows-x64')
      ..createSync(recursive: true);
    File('${live.path}/sanad_whisper.dll').writeAsStringSync('old');
    await NativeRuntimeInstall.record(
      nativeRoot(),
      NativeRuntimeInstall.layoutRejected,
      detail: 'the previous runtime was rejected',
    );
    final requestedManifests = <Uri>[];
    final service = serviceFor(
      manifest: manifestJson(
        runtime: runtime,
        platform: 'windows',
        architecture: 'x64',
      ),
      runtimeBody: runtime.readAsBytesSync(),
      currentVersion: '1.1.0',
      operatingSystem: 'windows',
      architecture: 'x64',
      onManifestRequest: requestedManifests.add,
    );

    final result = await service.refreshRuntime();

    expect(result.status, AgentRuntimeBundleStatus.installed);
    expect(requestedManifests, [
      Uri.parse(
        'https://github.com/EastStarAI/sanad-agent/releases/download/'
        'v1.1.0/release-manifest.json',
      ),
    ]);
    expect(
      File('${live.path}/sherpa/onnxruntime.dll').readAsStringSync(),
      'onnx',
    );
    expect(
      Directory('${nativeRoot().path}/windows-x64.retry.staged').existsSync(),
      isFalse,
    );
    expect(
      Directory('${nativeRoot().path}/windows-x64.rollback').existsSync(),
      isFalse,
    );
    expect(NativeRuntimeInstall.read(nativeRoot()), isNull);
    expect(NativeRuntimeInstall.readDetail(nativeRoot()), isNull);
  });

  test('a Windows retry leaves normal update staging alone',
      () async {
    final runtime = runtimeArchive(
      tag: 'windows-x64',
      members: {'sanad_whisper.dll': 'shim'},
    );
    final live = Directory('${nativeRoot().path}/windows-x64')
      ..createSync(recursive: true);
    File('${live.path}/sanad_whisper.dll').writeAsStringSync('old');
    final pending = Directory('${nativeRoot().path}/windows-x64.staged')
      ..createSync(recursive: true);
    File('${pending.path}/sanad_whisper.dll')
        .writeAsStringSync('pending-update');
    final extracting = Directory('${nativeRoot().path}/.windows-x64.staged')
      ..createSync(recursive: true);
    final extractingFile = File('${extracting.path}/sanad_whisper.dll')
      ..writeAsStringSync('update-in-progress');
    await NativeRuntimeInstall.record(
      nativeRoot(),
      NativeRuntimeInstall.layoutRejected,
    );
    final service = serviceFor(
      manifest: manifestJson(
        runtime: runtime,
        platform: 'windows',
        architecture: 'x64',
      ),
      runtimeBody: runtime.readAsBytesSync(),
      currentVersion: '1.1.0',
      operatingSystem: 'windows',
      architecture: 'x64',
    );

    final result = await service.refreshRuntime();

    expect(result.status, AgentRuntimeBundleStatus.installed);
    expect(
      File('${pending.path}/sanad_whisper.dll').readAsStringSync(),
      'pending-update',
    );
    expect(extractingFile.readAsStringSync(), 'update-in-progress');
    expect(File('${live.path}/sanad_whisper.dll').readAsStringSync(), 'shim');
    expect(
      Directory('${live.path}.retry.staged').existsSync(),
      isFalse,
    );
  });

  test('a Windows retry replaces its own leftover staging directory',
      () async {
    final runtime = runtimeArchive(
      tag: 'windows-x64',
      members: {'sanad_whisper.dll': 'shim'},
    );
    final live = Directory('${nativeRoot().path}/windows-x64')
      ..createSync(recursive: true);
    File('${live.path}/sanad_whisper.dll').writeAsStringSync('old');
    final leftover = Directory('${live.path}.retry.staged')
      ..createSync(recursive: true);
    File('${leftover.path}/stale.dll').writeAsStringSync('stale');
    await NativeRuntimeInstall.record(
      nativeRoot(),
      NativeRuntimeInstall.layoutRejected,
    );
    final service = serviceFor(
      manifest: manifestJson(
        runtime: runtime,
        platform: 'windows',
        architecture: 'x64',
      ),
      runtimeBody: runtime.readAsBytesSync(),
      currentVersion: '1.1.0',
      operatingSystem: 'windows',
      architecture: 'x64',
    );

    final result = await service.refreshRuntime();

    expect(result.status, AgentRuntimeBundleStatus.installed);
    expect(File('${live.path}/sanad_whisper.dll').readAsStringSync(), 'shim');
    expect(File('${leftover.path}/stale.dll').existsSync(), isFalse);
    expect(leftover.existsSync(), isFalse);
  });

  test('a Windows retry installs the running release runtime over a newer one',
      () async {
    final newer = runtimeArchive(
      tag: 'windows-x64',
      members: {'sanad_whisper.dll': 'newer'},
    );
    final newerBytes = newer.readAsBytesSync();
    final newerManifest = manifestJson(
      runtime: newer,
      version: '1.1.0',
      platform: 'windows',
      architecture: 'x64',
    );
    final running = runtimeArchive(
      tag: 'windows-x64',
      members: {'sanad_whisper.dll': 'running'},
    );
    final runningBytes = running.readAsBytesSync();
    final runningManifest = manifestJson(
      runtime: running,
      version: '1.0.0',
      platform: 'windows',
      architecture: 'x64',
    );
    final live = Directory('${nativeRoot().path}/windows-x64')
      ..createSync(recursive: true);
    File('${live.path}/sanad_whisper.dll').writeAsStringSync('old');
    final requestedManifests = <Uri>[];
    final service = serviceFor(
      manifest: newerManifest,
      runtimeBody: newerBytes,
      currentVersion: '1.0.0',
      operatingSystem: 'windows',
      architecture: 'x64',
      onManifestRequest: requestedManifests.add,
      manifestResponse: (uri) => http.Response(
        uri.path.contains('/download/v1.0.0/')
            ? runningManifest
            : newerManifest,
        200,
      ),
      runtimeResponse: (uri) => http.Response.bytes(
        uri.path.contains('/v1.0.0/') ? runningBytes : newerBytes,
        200,
      ),
    );

    final result = await service.refreshRuntime();

    expect(result.status, AgentRuntimeBundleStatus.installed);
    expect(
      File('${live.path}/sanad_whisper.dll').readAsStringSync(),
      'running',
    );
    expect(requestedManifests, [
      Uri.parse(
        'https://github.com/EastStarAI/sanad-agent/releases/download/'
        'v1.0.0/release-manifest.json',
      ),
    ]);
  });

  test('a Windows retry refuses a manifest for another version', () async {
    await expectRetryRefused(currentVersion: '1.0.0');
  });

  test('a Windows retry records a fresh cause when the running manifest is '
      'unavailable', () async {
    await expectRetryRefused(
      currentVersion: '1.0.0',
      manifestResponse: (uri) => http.Response('missing', 404),
      expectedRequests: [
        Uri.parse(
          'https://github.com/EastStarAI/sanad-agent/releases/download/'
          'v1.0.0/release-manifest.json',
        ),
      ],
    );
  });

  test('a Windows retry records a fresh cause for an unversioned build',
      () async {
    await expectRetryRefused(currentVersion: 'dev', expectedRequests: const []);
  });

  test('a Windows retry refused by a locked runtime keeps the staged copy '
      'and replaces the stale cause', () async {
    final runtime = runtimeArchive(
      tag: 'windows-x64',
      members: {
        'sanad_whisper.dll': 'shim',
        'sherpa/onnxruntime.dll': 'onnx',
      },
    );
    final live = Directory('${nativeRoot().path}/windows-x64')
      ..createSync(recursive: true);
    File('${live.path}/sanad_whisper.dll').writeAsStringSync('old');
    await NativeRuntimeInstall.record(
      nativeRoot(),
      NativeRuntimeInstall.layoutRejected,
      detail: 'the previous runtime was rejected',
    );
    final service = serviceFor(
      manifest: manifestJson(
        runtime: runtime,
        platform: 'windows',
        architecture: 'x64',
      ),
      runtimeBody: runtime.readAsBytesSync(),
      currentVersion: '1.1.0',
      operatingSystem: 'windows',
      architecture: 'x64',
      directoryRenamer: (from, to) async {
        throw const FileSystemException('runtime library is in use');
      },
    );

    final result = await service.refreshRuntime();

    expect(result.status, AgentRuntimeBundleStatus.replaceFailed);
    final staged = Directory('${nativeRoot().path}/windows-x64.retry.staged');
    expect(File('${staged.path}/sanad_whisper.dll').readAsStringSync(), 'shim');
    expect(File('${live.path}/sanad_whisper.dll').readAsStringSync(), 'old');
    expect(
      NativeRuntimeInstall.read(nativeRoot()),
      NativeRuntimeInstall.replaceFailed,
    );
    expect(
      NativeRuntimeInstall.read(nativeRoot()),
      isNot(NativeRuntimeInstall.layoutRejected),
    );
    expect(
      NativeRuntimeInstall.readDetail(nativeRoot()),
      isNot('the previous runtime was rejected'),
    );
  });

  test('a failed Windows retry swap restores the old runtime', () async {
    final runtime = runtimeArchive(
      tag: 'windows-x64',
      members: {'sanad_whisper.dll': 'shim'},
    );
    final live = Directory('${nativeRoot().path}/windows-x64')
      ..createSync(recursive: true);
    File('${live.path}/sanad_whisper.dll').writeAsStringSync('old');
    await NativeRuntimeInstall.record(
      nativeRoot(),
      NativeRuntimeInstall.layoutRejected,
    );
    final service = serviceFor(
      manifest: manifestJson(
        runtime: runtime,
        platform: 'windows',
        architecture: 'x64',
      ),
      runtimeBody: runtime.readAsBytesSync(),
      currentVersion: '1.1.0',
      operatingSystem: 'windows',
      architecture: 'x64',
      directoryRenamer: (from, to) async {
        if (from.path.endsWith('.staged') && to.path == live.path) {
          throw const FileSystemException('runtime library is in use');
        }
        await from.rename(to.path);
      },
    );

    final result = await service.refreshRuntime();

    expect(result.status, AgentRuntimeBundleStatus.replaceFailed);
    expect(File('${live.path}/sanad_whisper.dll').readAsStringSync(), 'old');
    expect(Directory('${live.path}.rollback').existsSync(), isFalse);
    expect(Directory('${live.path}.retry.staged').existsSync(), isTrue);
    expect(
      NativeRuntimeInstall.read(nativeRoot()),
      NativeRuntimeInstall.replaceFailed,
    );
  });

  test('a failed Windows retry swap keeps the rollback-only runtime', () async {
    final runtime = runtimeArchive(
      tag: 'windows-x64',
      members: {'sanad_whisper.dll': 'shim'},
    );
    final live = Directory('${nativeRoot().path}/windows-x64');
    final rollback = Directory('${live.path}.rollback')
      ..createSync(recursive: true);
    File('${rollback.path}/sanad_whisper.dll').writeAsStringSync('old');
    await NativeRuntimeInstall.record(
      nativeRoot(),
      NativeRuntimeInstall.layoutRejected,
    );
    final service = serviceFor(
      manifest: manifestJson(
        runtime: runtime,
        platform: 'windows',
        architecture: 'x64',
      ),
      runtimeBody: runtime.readAsBytesSync(),
      currentVersion: '1.1.0',
      operatingSystem: 'windows',
      architecture: 'x64',
      directoryRenamer: (from, to) async {
        if (from.path.endsWith('.staged') && to.path == live.path) {
          throw const FileSystemException('runtime library is in use');
        }
        await from.rename(to.path);
      },
    );

    final result = await service.refreshRuntime();

    expect(result.status, AgentRuntimeBundleStatus.replaceFailed);
    expect(File('${live.path}/sanad_whisper.dll').readAsStringSync(), 'old');
    expect(rollback.existsSync(), isFalse);
    expect(Directory('${live.path}.retry.staged').existsSync(), isTrue);
  });

  test('a Windows retry keeps both copies when rollback restore is refused',
      () async {
    final runtime = runtimeArchive(
      tag: 'windows-x64',
      members: {'sanad_whisper.dll': 'shim'},
    );
    final live = Directory('${nativeRoot().path}/windows-x64');
    final rollback = Directory('${live.path}.rollback')
      ..createSync(recursive: true);
    File('${rollback.path}/sanad_whisper.dll').writeAsStringSync('old');
    await NativeRuntimeInstall.record(
      nativeRoot(),
      NativeRuntimeInstall.layoutRejected,
      detail: 'the previous runtime was rejected',
    );
    final service = serviceFor(
      manifest: manifestJson(
        runtime: runtime,
        platform: 'windows',
        architecture: 'x64',
      ),
      runtimeBody: runtime.readAsBytesSync(),
      currentVersion: '1.1.0',
      operatingSystem: 'windows',
      architecture: 'x64',
      directoryRenamer: (from, to) async {
        if (from.path == rollback.path && to.path == live.path) {
          throw const FileSystemException('rollback runtime is in use');
        }
        await from.rename(to.path);
      },
    );

    final result = await service.refreshRuntime();

    expect(result.status, AgentRuntimeBundleStatus.replaceFailed);
    expect(live.existsSync(), isFalse);
    expect(
      File('${rollback.path}/sanad_whisper.dll').readAsStringSync(),
      'old',
    );
    final staged = Directory('${live.path}.retry.staged');
    expect(File('${staged.path}/sanad_whisper.dll').readAsStringSync(), 'shim');
    expect(
      NativeRuntimeInstall.read(nativeRoot()),
      NativeRuntimeInstall.replaceFailed,
    );
    expect(
      NativeRuntimeInstall.readDetail(nativeRoot()),
      isNot('the previous runtime was rejected'),
    );
  });
}
