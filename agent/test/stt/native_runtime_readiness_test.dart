import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/core/update/agent_update_service.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';
import 'package:sanad_agent/infrastructure/stt/stt_native_platform.dart';
import 'package:sanad_agent/infrastructure/stt/whispercpp_bindings.dart';
import 'package:sanad_release_contract/release_contract.dart';
import 'package:test/test.dart';

import '../support/native_binary_fixture.dart';

/// The daemon must tell the difference between "the native runtime is being
/// built right now" and "it was never installed": the first one is a transient
/// state the UI shows as preparing, the second one asks the developer to act.
///
/// It must also refuse to call a runtime ready when the directory holds the
/// other CPU architecture: that build loads nowhere, so reporting it as ready
/// only moves the failure into the first dictation session.
void main() {
  late Directory home;
  late Directory workdir;
  late Directory previous;

  String platformDir() =>
      SttNativeTarget.tryCurrent()?.nativeDirectory ?? 'macos';

  setUp(() {
    home = Directory.systemTemp.createTempSync('native-readiness-home-');
    workdir = Directory.systemTemp.createTempSync('native-readiness-cwd-');
    // The loader searches `$cwd/native/<tag>/`, so the working directory is the
    // simplest way to model a checkout without the native runtime.
    Directory('${workdir.path}/native/${platformDir()}')
        .createSync(recursive: true);
    previous = Directory.current;
    Directory.current = workdir;
  });

  tearDown(() {
    Directory.current = previous;
    for (final dir in [home, workdir]) {
      if (!dir.existsSync()) continue;
      // `Directory.current` is process-wide, so a concurrently running suite can
      // briefly hold this working directory (any child process inherits it).
      // Retry instead of failing the whole file on a timing window we do not own.
      for (var attempt = 0; attempt < 5; attempt++) {
        try {
          dir.deleteSync(recursive: true);
          break;
        } on FileSystemException {
          if (attempt == 4) rethrow;
          sleep(const Duration(milliseconds: 100));
        }
      }
    }
  });

  DictationService service({
    String? nativeRuntimeRoot,
    String? checkoutRoot,
    Future<void> Function()? runtimeInstaller,
    String? modelPath,
    bool Function()? whisperRuntimeAvailable,
  }) {
    File('${home.path}/config.yaml').writeAsStringSync(
      modelPath == null
          ? 'stt:\n  model_id: egy-whisper-turbo-ggml-q8\n'
          : 'stt:\n  model_id: egy-whisper-turbo-ggml-q8\n'
                '  model_path: $modelPath\n',
    );
    return DictationService(
      sanadHome: home.path,
      platformSupported: true,
      nativeRuntimeRoot: nativeRuntimeRoot,
      // Never inherit a process-wide working directory another suite may hold.
      checkoutRoot: checkoutRoot ?? workdir.path,
      runtimeInstaller: runtimeInstaller,
      whisperRuntimeAvailable: whisperRuntimeAvailable,
    );
  }

  test('a missing native runtime is reported as such', () {
    final readiness = service().readiness();
    expect(readiness.reason, 'native_runtime_missing');
    // The device *can* dictate; only the engine is not on disk yet. Keeping
    // `isSupported` true is what keeps the mic button visible.
    expect(readiness.isSupported, isTrue);
    expect(readiness.isReady, isFalse);
  });

  test('an in-flight build is reported as preparing', () {
    File(
      '${workdir.path}/native/${platformDir()}/.stt-preparing',
    ).writeAsStringSync(DateTime.now().toUtc().toIso8601String());

    expect(service().readiness().reason, 'native_runtime_preparing');
    expect(service().readiness().isSupported, isTrue);
  });

  test('the marker the install tool writes in the native root is seen', () {
    // `tool/ensure_native_stt.dart` writes `native/.stt-preparing` before the
    // architecture directory exists, so readiness has to look there too.
    File(
      '${workdir.path}/native/$sttPreparingMarkerName',
    ).writeAsStringSync(DateTime.now().toUtc().toIso8601String());

    expect(service().readiness().reason, 'native_runtime_preparing');
  });

  test('a stale marker expires instead of sticking forever', () {
    final marker = File(
      '${workdir.path}/native/${platformDir()}/.stt-preparing',
    )..writeAsStringSync('crashed build');
    marker.setLastModifiedSync(
      DateTime.now().subtract(const Duration(hours: 2)),
    );

    expect(service().readiness().reason, 'native_runtime_missing');
  });

  test('a foreign-architecture build is not reported as available', () {
    final target = SttNativeTarget.tryCurrent();
    if (target == null) {
      markTestSkipped('no native dictation runtime target for this ABI');
      return;
    }
    final otherCpu = target.cpu == SttNativeCpu.x64
        ? SttNativeCpu.arm64
        : SttNativeCpu.x64;
    File(
      '${workdir.path}/native/${target.nativeDirectory}/${target.shimFileName}',
    ).writeAsBytesSync(nativeBinaryFor(target.os, otherCpu));

    expect(service().readiness().reason, 'native_runtime_missing');
  });

  test('a recorded install failure is its own readiness reason', () async {
    final nativeRoot = Directory('${home.path}/native');
    await NativeRuntimeInstall.record(
      nativeRoot,
      NativeRuntimeInstall.checksumFailed,
    );

    final readiness = service(nativeRuntimeRoot: nativeRoot.path).readiness();
    expect(
      readiness.reason,
      NativeRuntimeInstall.readinessReason,
      reason: 'an install failure must not read as a fresh checkout',
    );
    expect(
      readiness.isSupported,
      isTrue,
      reason: 'the device can dictate once the runtime installs',
    );
  });

  test('a shim without its libraries is not ready', () {
    final target = SttNativeTarget.tryCurrent();
    if (target == null) {
      markTestSkipped('no native dictation runtime target for this ABI');
      return;
    }
    // The reported defect: only the shim exists, so nothing can load it, and
    // readiness still said "ready" and moved the failure into the first press.
    File(
      '${workdir.path}/native/${target.nativeDirectory}/${target.shimFileName}',
    ).writeAsBytesSync(nativeBinaryFor(target.os, target.cpu));

    final dictation = service();
    expect(dictation.readiness().reason, 'native_runtime_missing');
    expect(
      WhisperCppLibrary.missingRuntimeLibraries,
      target.requiredLibraries.where((name) => name != target.shimFileName),
      reason: 'the log names the files the loader would have failed on',
    );
  });

  test('the complete runtime set is available', () {
    final target = SttNativeTarget.tryCurrent();
    if (target == null) {
      markTestSkipped('no native dictation runtime target for this ABI');
      return;
    }
    final directory = Directory(
      '${workdir.path}/native/${target.nativeDirectory}',
    )..createSync(recursive: true);
    for (final name in target.requiredLibraries) {
      File('${directory.path}/$name').writeAsBytesSync(
        name == target.shimFileName
            ? nativeBinaryFor(target.os, target.cpu)
            : const [0],
      );
    }

    expect(WhisperCppLibrary.isAvailable, isTrue);
    expect(WhisperCppLibrary.missingRuntimeLibraries, isEmpty);
  });

  test('a failed preparation is its own readiness reason', () {
    final nativeRoot = Directory('${home.path}/native')
      ..createSync(recursive: true);
    File('${nativeRoot.path}/$sttPreparationLogFileName').writeAsStringSync(
      '$sttPreparationStageKey=acquire\n'
      '$sttPreparationResultKey=failed\n'
      '$sttPreparationFailureKey=prerequisite_missing\n',
    );

    final readiness = service(nativeRuntimeRoot: nativeRoot.path).readiness();
    expect(
      readiness.reason,
      sttPreparationFailedReason,
      reason: 'the press ran and failed, so the retry must not look idle',
    );
    expect(readiness.isSupported, isTrue);
    expect(readiness.isReady, isFalse);
  });

  test('the log a checkout writes beside its working directory is found', () {
    // The reported defect: a source run executes a Dart VM from the SDK, so the
    // tool's log lands in `<checkout>/native/` while the process's own runtime
    // root is somewhere else entirely. The checkout is also the only place that
    // ships the tool, which is what makes reading its log safe.
    final checkout = Directory.systemTemp.createTempSync('stt-checkout-');
    addTearDown(() {
      if (checkout.existsSync()) checkout.deleteSync(recursive: true);
    });
    Directory('${checkout.path}/native').createSync(recursive: true);
    Directory('${checkout.path}/tool').createSync(recursive: true);
    File('${checkout.path}/tool/ensure_native_stt.dart').writeAsStringSync('');
    File('${checkout.path}/native/$sttPreparationLogFileName')
        .writeAsStringSync(
          '$sttPreparationStageKey=acquire\n'
          '$sttPreparationResultKey=failed\n'
          '$sttPreparationFailureKey=prerequisite_missing\n',
        );

    expect(
      service(
        nativeRuntimeRoot: '${home.path}/elsewhere',
        checkoutRoot: checkout.path,
      ).readiness().reason,
      sttPreparationFailedReason,
    );
  });

  test('a runtime root without the tool never reads a stray log', () {
    // The same file in the same place, but no tool: this is a released Agent, and
    // whatever sits in its working directory must not decide its readiness.
    final checkout = Directory.systemTemp.createTempSync('stt-no-checkout-');
    addTearDown(() {
      if (checkout.existsSync()) checkout.deleteSync(recursive: true);
    });
    Directory('${checkout.path}/native').createSync(recursive: true);
    File('${checkout.path}/native/$sttPreparationLogFileName')
        .writeAsStringSync(
          '$sttPreparationStageKey=acquire\n'
          '$sttPreparationResultKey=failed\n'
          '$sttPreparationFailureKey=prerequisite_missing\n',
        );

    expect(
      service(
        nativeRuntimeRoot: '${home.path}/elsewhere',
        checkoutRoot: checkout.path,
      ).readiness().reason,
      'native_runtime_missing',
    );
  });

  test('a ready preparation verdict falls back to the disk fact', () {
    final nativeRoot = Directory('${home.path}/native')
      ..createSync(recursive: true);
    File('${nativeRoot.path}/$sttPreparationLogFileName').writeAsStringSync(
      '$sttPreparationStageKey=ready\n$sttPreparationResultKey=ready\n',
    );

    expect(
      service(nativeRuntimeRoot: nativeRoot.path).readiness().reason,
      'native_runtime_missing',
      reason: 'a successful attempt must not report its own failure',
    );
  });

  test('an in-flight attempt outranks a recorded verdict', () {
    final nativeRoot = Directory('${home.path}/native')
      ..createSync(recursive: true);
    File('${nativeRoot.path}/$sttPreparationLogFileName').writeAsStringSync(
      '$sttPreparationStageKey=acquire\n'
      '$sttPreparationResultKey=failed\n'
      '$sttPreparationFailureKey=prerequisite_missing\n',
    );
    // The marker is what readiness reads for an in-flight attempt; it lives at
    // the root the loader probes, exactly where the tool writes it.
    File('${workdir.path}/native/$sttPreparingMarkerName')
        .writeAsStringSync('$pid');

    expect(
      service(nativeRuntimeRoot: nativeRoot.path).readiness().reason,
      'native_runtime_preparing',
    );
  });

  test('a recorded install failure blocks a complete stale runtime', () async {
    final target = SttNativeTarget.tryCurrent();
    if (target == null) {
      markTestSkipped('no native dictation runtime target for this ABI');
      return;
    }
    final directory = Directory(
      '${workdir.path}/native/${target.nativeDirectory}',
    )..createSync(recursive: true);
    for (final name in target.requiredLibraries) {
      File('${directory.path}/$name').writeAsBytesSync(
        name == target.shimFileName
            ? nativeBinaryFor(target.os, target.cpu)
            : const [0],
      );
    }
    final modelDir = Directory('${workdir.path}/manual-model')
      ..createSync(recursive: true);
    File('${modelDir.path}/ggml-trial.bin').writeAsBytesSync([0, 0, 0, 0]);
    final nativeRoot = Directory('${home.path}/native');
    await NativeRuntimeInstall.record(
      nativeRoot,
      NativeRuntimeInstall.layoutRejected,
      detail: 'the runtime archive contained an unexpected member.',
    );

    final readiness = service(
      nativeRuntimeRoot: nativeRoot.path,
      modelPath: modelDir.path,
    ).readiness();

    expect(WhisperCppLibrary.isAvailable, isTrue);
    expect(readiness.isReady, isFalse);
    expect(readiness.reason, NativeRuntimeInstall.readinessReason);
    expect(readiness.isSupported, isTrue);
  });

  test('a packaged install failure outranks a preparation verdict', () async {
    final nativeRoot = Directory('${home.path}/native')
      ..createSync(recursive: true);
    File('${nativeRoot.path}/$sttPreparationLogFileName').writeAsStringSync(
      '$sttPreparationStageKey=acquire\n'
      '$sttPreparationResultKey=failed\n'
      '$sttPreparationFailureKey=prerequisite_missing\n',
    );
    await NativeRuntimeInstall.record(
      nativeRoot,
      NativeRuntimeInstall.checksumFailed,
    );

    expect(
      service(nativeRuntimeRoot: nativeRoot.path).readiness().reason,
      NativeRuntimeInstall.readinessReason,
      reason: 'the more specific cause names the remedy prepareRuntime retries',
    );
  });

  test('an unknown marker value is ignored', () async {
    final nativeRoot = Directory('${home.path}/native')
      ..createSync(recursive: true);
    File('${nativeRoot.path}/${NativeRuntimeInstall.failureMarkerName}')
        .writeAsStringSync('some prose the daemon must never surface\n');

    expect(
      service(nativeRuntimeRoot: nativeRoot.path).readiness().reason,
      'native_runtime_missing',
    );
  });

  test('the retry installs the runtime and clears the reason', () async {
    final target = SttNativeTarget.tryCurrent();
    if (target == null) {
      markTestSkipped('no native dictation runtime target for this ABI');
      return;
    }
    final nativeRoot = Directory('${home.path}/native');
    await NativeRuntimeInstall.record(
      nativeRoot,
      NativeRuntimeInstall.downloadFailed,
    );
    // A device is only ready once it has both a runtime and a model, so the
    // model is present here and the runtime is the one thing still missing.
    final modelDir = Directory('${workdir.path}/manual-model')
      ..createSync(recursive: true);
    File('${modelDir.path}/ggml-trial.bin').writeAsBytesSync([0, 0, 0, 0]);
    final gate = Completer<void>();
    var attempts = 0;
    final dictation = service(
      nativeRuntimeRoot: nativeRoot.path,
      modelPath: modelDir.path,
      runtimeInstaller: () async {
        attempts++;
        await gate.future;
        final directory = Directory(
          '${workdir.path}/native/${target.nativeDirectory}',
        )..createSync(recursive: true);
        // A runtime is the whole set: readiness refuses a lone shim.
        for (final name in target.requiredLibraries) {
          File('${directory.path}/$name').writeAsBytesSync(
            name == target.shimFileName
                ? nativeBinaryFor(target.os, target.cpu)
                : const [0],
          );
        }
        await NativeRuntimeInstall.clear(nativeRoot);
      },
    );

    expect(dictation.prepareNativeRuntime(), isTrue);
    expect(
      dictation.readiness().reason,
      'native_runtime_preparing',
      reason: 'an in-flight retry is preparing, not still failed',
    );

    gate.complete();
    for (var attempt = 0; attempt < 100 && !dictation.readiness().isReady; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    expect(attempts, 1);
    expect(dictation.readiness().isReady, isTrue);
    expect(NativeRuntimeInstall.read(nativeRoot), isNull);
  });

  test('a checkout without an installer reports no retry', () {
    final nativeRoot = Directory('${home.path}/native');

    expect(
      service(nativeRuntimeRoot: nativeRoot.path).prepareNativeRuntime(),
      isFalse,
      reason: 'the caller must not be told a retry started',
    );
  });

  test('the Windows retry swaps the staged runtime in and clears the reason',
      () async {
    final nativeRoot = Directory('${home.path}/native');
    final live = Directory('${nativeRoot.path}/windows-x64')
      ..createSync(recursive: true);
    File('${live.path}/sanad_whisper.dll').writeAsStringSync('old');
    await NativeRuntimeInstall.record(
      nativeRoot,
      NativeRuntimeInstall.layoutRejected,
      detail: 'the runtime archive contained an unexpected member.',
    );
    final staging = Directory(
      '${workdir.path}/runtime-staging/native/windows-x64',
    )..createSync(recursive: true);
    File('${staging.path}/sanad_whisper.dll').writeAsStringSync('shim');
    File('${staging.path}/sherpa/onnxruntime.dll')
      ..createSync(recursive: true)
      ..writeAsStringSync('onnx');
    final runtime = File('${workdir.path}/runtime.tar.gz');
    final tar = Process.runSync('tar', [
      '-czf',
      runtime.path,
      '-C',
      '${workdir.path}/runtime-staging',
      'native/windows-x64',
    ]);
    expect(tar.exitCode, 0, reason: '${tar.stderr}');
    final manifest = jsonEncode(
      ReleaseManifest(
        schemaVersion: 1,
        version: ReleaseVersion.parse('1.1.0'),
        buildNumber: 2,
        tag: 'v1.1.0',
        commit: 'b' * 40,
        channel: ReleaseChannel.stable,
        repository: 'EastStarAI/sanad-agent',
        artifacts: [
          ReleaseArtifact(
            component: 'agent-runtime',
            platform: 'windows',
            architecture: 'x64',
            format: 'tar.gz',
            filename: 'sanad-agent-runtime-1.1.0-windows-x64.tar.gz',
            url: Uri.parse(
              'https://github.com/EastStarAI/sanad-agent/releases/download/'
              'v1.1.0/sanad-agent-runtime-1.1.0-windows-x64.tar.gz',
            ),
            sha256: await sha256OfFile(runtime),
            size: runtime.lengthSync(),
            public: true,
            signatureType: 'github-attestation',
          ),
        ],
      ).toJson(),
    );
    final modelDir = Directory('${workdir.path}/manual-model')
      ..createSync(recursive: true);
    File('${modelDir.path}/ggml-trial.bin').writeAsBytesSync([0, 0, 0, 0]);
    final executable = File('${home.path}/sanad-agent')
      ..writeAsStringSync('agent');
    final dictation = service(
      nativeRuntimeRoot: nativeRoot.path,
      modelPath: modelDir.path,
      whisperRuntimeAvailable: () => true,
      runtimeInstaller: () => AgentUpdateService(
        currentVersion: '1.1.0',
        executablePath: executable.path,
        isSourceManaged: false,
        manifestUri: Uri.parse('https://example.invalid/release-manifest.json'),
        operatingSystem: 'windows',
        architecture: 'x64',
        platformVerifier: (file, operatingSystem) async => true,
        client: MockClient((request) async {
          if (request.url.path.endsWith('release-manifest.json')) {
            return http.Response(manifest, 200);
          }
          return http.Response.bytes(runtime.readAsBytesSync(), 200);
        }),
      ).refreshRuntime(),
    );

    expect(dictation.readiness().reason, NativeRuntimeInstall.readinessReason);

    expect(dictation.prepareNativeRuntime(), isTrue);
    for (var attempt = 0;
        attempt < 200 && !dictation.readiness().isReady;
        attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    expect(dictation.readiness().isReady, isTrue);
    expect(NativeRuntimeInstall.read(nativeRoot), isNull);
    expect(NativeRuntimeInstall.readDetail(nativeRoot), isNull);
    expect(
      File('${live.path}/sherpa/onnxruntime.dll').readAsStringSync(),
      'onnx',
    );
  });
}
