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
        'filename': 'sanad-agent-1.1.0-$platform-$architecture',
        'url':
            'https://github.com/EastStarAI/sanad-agent/releases/download/'
            'v1.1.0/sanad-agent-1.1.0-$platform-$architecture',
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
              'sanad-agent-runtime-1.1.0-$platform-$architecture.tar.gz',
          'url':
              'https://github.com/EastStarAI/sanad-agent/releases/download/'
              'v1.1.0/sanad-agent-runtime-1.1.0-$platform-$architecture.tar.gz',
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
        version: ReleaseVersion.parse('1.1.0'),
        buildNumber: 2,
        tag: 'v1.1.0',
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
    String operatingSystem = 'linux',
    String architecture = 'x64',
    Future<bool> Function(String script)? replacementScheduler,
  }) => AgentUpdateService(
    currentVersion: '1.0.0',
    executablePath: executable.path,
    isSourceManaged: false,
    manifestUri: Uri.parse('https://example.invalid/release-manifest.json'),
    operatingSystem: operatingSystem,
    architecture: architecture,
    platformVerifier: (file, operatingSystem) async => true,
    replacementScheduler: replacementScheduler,
    client: MockClient((request) async {
      if (request.url.path.endsWith('release-manifest.json')) {
        return http.Response(manifest, 200);
      }
      if (request.url.path.endsWith('.tar.gz')) {
        return http.Response.bytes(runtimeBody, runtimeStatus);
      }
      return http.Response.bytes(agentBytes(), 200);
    }),
  );

  Directory nativeRoot() => Directory('${workspace.path}/native');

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
}
