import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/setup/service_manager.dart';
import 'package:sanad_release_contract/release_contract.dart';

import 'agent_runtime_bundle.dart';

const _defaultReleaseManifestUrl = String.fromEnvironment(
  'SANAD_RELEASE_MANIFEST_URL',
  defaultValue:
      'https://github.com/EastStarAI/sanad-agent/releases/latest/download/release-manifest.json',
);
const _defaultReleaseArtifactMirrorUrl = String.fromEnvironment(
  'SANAD_RELEASE_ARTIFACT_MIRROR_URL',
);

enum AgentUpdateStatus {
  upToDate('up_to_date'),
  updateAvailable('update_available'),
  restartRequired('restart_required'),
  sourceManaged('source_managed'),
  networkFailed('network_failed'),
  manifestInvalid('manifest_invalid'),
  targetMismatch('target_mismatch'),
  downgradeRejected('downgrade_rejected'),
  unsupportedTarget('unsupported_target'),
  trustFailed('trust_failed'),
  checksumFailed('checksum_failed'),
  scheduleFailed('schedule_failed'),
  replacementFailed('replacement_failed'),
  rollbackCompleted('rollback_completed'),
  startFailed('start_failed'),
  healthFailed('health_failed'),
  versionFailed('version_failed'),
  authFailed('auth_failed'),
  failed('failed');

  const AgentUpdateStatus(this.wireName);
  final String wireName;
}

class AgentUpdateResult {
  const AgentUpdateResult({
    required this.status,
    required this.currentVersion,
    this.availableVersion,
    this.message,
    this.manifestTag,
    this.manifestCommit,
    this.stagedPath,
    this.runtimeStatus,
    this.runtimeStagedPath,
  });

  final AgentUpdateStatus status;
  final String currentVersion;
  final String? availableVersion;
  final String? message;
  final String? stagedPath;
  final String? manifestTag;
  final String? manifestCommit;

  /// Runtime bundle outcome for this update, when the release publishes one.
  final AgentRuntimeBundleStatus? runtimeStatus;

  /// Windows restart-time runtime directory the replacement script must move.
  final String? runtimeStagedPath;

  bool get isSuccess => switch (status) {
    AgentUpdateStatus.upToDate ||
    AgentUpdateStatus.updateAvailable ||
    AgentUpdateStatus.restartRequired ||
    AgentUpdateStatus.sourceManaged => true,
    _ => false,
  };

  AgentUpdateResult copyWith({
    AgentUpdateStatus? status,
    String? message,
    String? stagedPath,
  }) => AgentUpdateResult(
    status: status ?? this.status,
    currentVersion: currentVersion,
    availableVersion: availableVersion,
    message: message ?? this.message,
    stagedPath: stagedPath ?? this.stagedPath,
    manifestTag: manifestTag,
    manifestCommit: manifestCommit,
    runtimeStatus: runtimeStatus,
    runtimeStagedPath: runtimeStagedPath,
  );

  Map<String, dynamic> toJson() => {
    'success': isSuccess,
    'status': status.wireName,
    'current_version': currentVersion,
    if (availableVersion != null) 'available_version': availableVersion,
    if (message != null) 'message': message,
    if (manifestTag != null) 'manifest_revision': manifestTag,
    if (manifestCommit != null) 'manifest_fingerprint': manifestCommit,
    if (runtimeStatus != null) 'runtime_status': runtimeStatus!.name,
  };
}

class AgentUpdateService {
  static final Map<String, Future<AgentUpdateResult>> _inFlightUpdates = {};

  AgentUpdateService({
    required this.currentVersion,
    required this.executablePath,
    required this.isSourceManaged,
    http.Client? client,
    Uri? manifestUri,
    String? operatingSystem,
    String? architecture,
    PlatformArtifactVerifier? platformVerifier,
    PlatformArtifactDetailedVerifier? detailedPlatformVerifier,
    Future<bool> Function(String script)? replacementScheduler,
    Future<int> Function(String executable, List<String> arguments)?
        windowsReplacementStarter,
    String? sanadHome,
    String? serviceInstance,
    Uri? artifactMirrorUri,
    AgentRuntimeBundle? runtimeBundle,
  }) : _client = client ?? http.Client(),
       manifestUri = manifestUri ?? Uri.parse(_defaultReleaseManifestUrl),
       operatingSystem = operatingSystem ?? Platform.operatingSystem,
       architecture = architecture ?? _detectArchitecture(),
       _platformVerifier = platformVerifier,
       _detailedPlatformVerifier = detailedPlatformVerifier,
       _replacementScheduler = replacementScheduler,
       _windowsReplacementStarter = windowsReplacementStarter,
       _sanadHome = sanadHome,
       _serviceInstance = serviceInstance,
       _artifactMirrorUri =
           artifactMirrorUri ??
           (_defaultReleaseArtifactMirrorUrl.trim().isEmpty
               ? null
               : Uri.parse(_defaultReleaseArtifactMirrorUrl)) {
    _runtimeBundle =
        runtimeBundle ??
        AgentRuntimeBundle(
          client: client,
          artifactMirrorUri: _artifactMirrorUri,
          platformVerifier: platformVerifier,
          detailedPlatformVerifier: detailedPlatformVerifier,
          operatingSystem: operatingSystem,
          architecture: architecture,
        );
  }

  final String currentVersion;
  final String executablePath;
  final bool isSourceManaged;
  final Uri manifestUri;
  final String operatingSystem;
  final String architecture;
  final http.Client _client;
  final PlatformArtifactVerifier? _platformVerifier;
  final PlatformArtifactDetailedVerifier? _detailedPlatformVerifier;
  final Future<bool> Function(String script)? _replacementScheduler;
  final Future<int> Function(String executable, List<String> arguments)?
      _windowsReplacementStarter;
  final String? _sanadHome;
  final String? _serviceInstance;
  late final AgentRuntimeBundle _runtimeBundle;
  final Uri? _artifactMirrorUri;

  Future<AgentUpdateResult> check({String? targetVersion}) async {
    if (isSourceManaged) return _sourceManaged();
    final targetGate = _targetGate(targetVersion);
    if (targetGate != null) return targetGate;
    try {
      final manifest = await _fetchManifest();
      final mismatch = _manifestTargetGate(manifest, targetVersion);
      if (mismatch != null) return mismatch;
      final available = manifest.version.toString();
      final current = ReleaseVersion.parse(currentVersion);
      if (manifest.version.compareTo(current) <= 0) {
        return AgentUpdateResult(
          status: AgentUpdateStatus.upToDate,
          currentVersion: currentVersion,
          availableVersion: available,
          manifestTag: manifest.tag,
          manifestCommit: manifest.commit,
        );
      }
      if (_selectArtifact(manifest) == null) {
        return _result(
          AgentUpdateStatus.unsupportedTarget,
          available,
          manifestTag: manifest.tag,
          manifestCommit: manifest.commit,
        );
      }
      return _result(
        AgentUpdateStatus.updateAvailable,
        available,
        manifestTag: manifest.tag,
        manifestCommit: manifest.commit,
      );
    } on FormatException catch (error) {
      return _error(AgentUpdateStatus.manifestInvalid, error.message);
    } on HttpException catch (error) {
      return _error(AgentUpdateStatus.networkFailed, error.message);
    } catch (error) {
      return _error(
        AgentUpdateStatus.networkFailed,
        'Unable to check for updates: $error',
      );
    }
  }

  Future<AgentUpdateResult> update({
    String? targetVersion,
    String? expectedManifestTag,
    String? expectedManifestCommit,
  }) async {
    final existing = _inFlightUpdates[executablePath];
    if (existing != null) return existing;
    final operation = _update(
      targetVersion: targetVersion,
      expectedManifestTag: expectedManifestTag,
      expectedManifestCommit: expectedManifestCommit,
    );
    _inFlightUpdates[executablePath] = operation;
    try {
      return await operation;
    } finally {
      if (identical(_inFlightUpdates[executablePath], operation)) {
        _inFlightUpdates.remove(executablePath);
      }
    }
  }

  Future<AgentUpdateResult> _update({
    String? targetVersion,
    String? expectedManifestTag,
    String? expectedManifestCommit,
  }) async {
    if (isSourceManaged) return _sourceManaged();
    final targetGate = _targetGate(targetVersion);
    if (targetGate != null) return targetGate;
    RandomAccessFile? lockHandle;
    File? stagedFile;
    var preserveStagedFile = false;
    try {
      final manifest = await _fetchManifest();
      final mismatch = _manifestTargetGate(manifest, targetVersion);
      if (mismatch != null) return mismatch;
      final revisionMismatch = _manifestRevisionGate(
        manifest,
        expectedTag: expectedManifestTag,
        expectedCommit: expectedManifestCommit,
      );
      if (revisionMismatch != null) return revisionMismatch;
      final available = manifest.version.toString();
      final current = ReleaseVersion.parse(currentVersion);
      if (manifest.version.compareTo(current) <= 0) {
        return _result(AgentUpdateStatus.upToDate, available);
      }
      final artifact = _selectArtifact(manifest);
      if (artifact == null) {
        return _result(AgentUpdateStatus.unsupportedTarget, available);
      }

      final executable = File(executablePath);
      await executable.parent.create(recursive: true);
      lockHandle = await File(
        '$executablePath.update.lock',
      ).open(mode: FileMode.write);
      await lockHandle.lock(FileLock.exclusive);

      final staged = File('$executablePath.${manifest.version}.staged');
      stagedFile = staged;
      if (staged.existsSync()) await staged.delete();
      final downloadUri =
          _artifactMirrorUri?.resolve(artifact.filename) ?? artifact.url;
      final response = await _client.send(http.Request('GET', downloadUri));
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException(
          'Artifact download failed with HTTP ${response.statusCode}.',
        );
      }
      final sink = staged.openWrite();
      var received = 0;
      await for (final chunk in response.stream) {
        received += chunk.length;
        sink.add(chunk);
      }
      await sink.close();

      if (received != artifact.size ||
          await sha256OfFile(staged) != artifact.sha256) {
        return _result(
          AgentUpdateStatus.checksumFailed,
          available,
          message: 'Downloaded artifact failed size or SHA-256 verification.',
        );
      }
      final trust = await verifyReleaseArtifactTrustDetailed(
        staged,
        artifact: artifact,
        detailedVerifier: _detailedPlatformVerifier,
        platformVerifier: _platformVerifier,
      );
      if (!trust.isTrusted) {
        return _result(
          AgentUpdateStatus.trustFailed,
          available,
          message:
              'Downloaded artifact failed the declared platform trust policy '
              '(${trust.summary}).',
        );
      }

      if (operatingSystem == 'windows') {
        preserveStagedFile = true;
        // The runtime cannot be swapped in-process on Windows: a loaded DLL
        // stays locked, so the verified directory is staged and the restart
        // script moves it next to the replaced executable. A runtime failure
        // here never blocks the Agent update: it disables dictation only, and
        // the outcome is recorded beside the runtime for readiness to report.
        final runtime = await _runtimeBundle.refresh(
          manifest: manifest,
          executablePath: executablePath,
        );
        return AgentUpdateResult(
          status: AgentUpdateStatus.restartRequired,
          currentVersion: currentVersion,
          availableVersion: available,
          message:
              'Verified update staged for replacement during restart.'
              '${_runtimeNote(runtime)}',
          stagedPath: staged.path,
          runtimeStatus: runtime.status,
          runtimeStagedPath: runtime.stagedPath,
        );
      }

      // Runtime first: a new executable must never sit next to an unverified or
      // stale runtime. The tag carries no version, so the directory is refreshed
      // from this same release before the binary is replaced. A runtime that
      // cannot be downloaded or verified is not an update failure: the Agent
      // replaces itself and dictation reports the recorded reason.
      final runtime = await _runtimeBundle.refresh(
        manifest: manifest,
        executablePath: executablePath,
      );

      final backup = File('$executablePath.rollback');
      if (backup.existsSync()) await backup.delete();
      if (executable.existsSync()) await executable.rename(backup.path);
      try {
        await staged.rename(executable.path);
        if (!Platform.isWindows) {
          final chmod = await Process.run('chmod', ['700', executable.path]);
          if (chmod.exitCode != 0) {
            throw const FileSystemException(
              'Unable to mark update executable.',
            );
          }
        }
      } catch (error) {
        if (executable.existsSync()) await executable.delete();
        if (backup.existsSync()) await backup.rename(executable.path);
        return _result(
          AgentUpdateStatus.rollbackCompleted,
          available,
          message:
              'Replacement failed; the previous executable was restored: $error',
        );
      }

      return AgentUpdateResult(
        status: AgentUpdateStatus.restartRequired,
        currentVersion: currentVersion,
        availableVersion: available,
        message:
            'Verified update installed. Restart the Sanad service.'
            '${_runtimeNote(runtime)}',
        runtimeStatus: runtime.status,
      );
    } on FormatException catch (error) {
      return _error(AgentUpdateStatus.manifestInvalid, error.message);
    } on HttpException catch (error) {
      return _error(AgentUpdateStatus.networkFailed, error.message);
    } on http.ClientException catch (error) {
      return _error(AgentUpdateStatus.networkFailed, error.message);
    } on SocketException catch (error) {
      return _error(AgentUpdateStatus.networkFailed, error.message);
    } catch (error) {
      return _error(AgentUpdateStatus.failed, 'Update failed: $error');
    } finally {
      if (!preserveStagedFile && stagedFile?.existsSync() == true) {
        await stagedFile!.delete();
      }
      if (lockHandle != null) {
        await lockHandle.unlock();
        await lockHandle.close();
      }
    }
  }

  /// Re-attempts the packaged runtime install for the release this Agent runs.
  ///
  /// This is the retry path behind the dictation readiness reason: a failed
  /// `agent-runtime` download, verification, or extraction disables dictation
  /// only, and the owner can retry it without reinstalling or updating the
  /// Agent. It never touches the executable and never relaxes verification.
  Future<AgentRuntimeBundleResult> refreshRuntime() async {
    if (isSourceManaged) {
      return const AgentRuntimeBundleResult(
        AgentRuntimeBundleStatus.notPublished,
        message:
            'This agent runs from source; its runtime is developer-managed.',
      );
    }
    final nativeRoot = Directory('${File(executablePath).parent.path}/native');
    final ReleaseVersion running;
    try {
      running = ReleaseVersion.parse(currentVersion);
    } on FormatException {
      return _recordRuntimeRefreshUnavailable(
        nativeRoot,
        'The running Agent version "$currentVersion" has no release manifest.',
      );
    }
    final runningManifestUri = _runningRuntimeManifestUri(running);
    if (runningManifestUri == null) {
      return _recordRuntimeRefreshUnavailable(
        nativeRoot,
        'The running Agent version "$running" has no release manifest.',
      );
    }
    final ReleaseManifest manifest;
    try {
      manifest = await _fetchManifest(uri: runningManifestUri);
    } on Object {
      return _recordRuntimeRefreshUnavailable(
        nativeRoot,
        'Could not fetch the release manifest for Agent $running.',
      );
    }
    if (manifest.version.compareTo(running) != 0) {
      return _recordRuntimeRefreshUnavailable(
        nativeRoot,
        'Release manifest version ${manifest.version} does not match the '
        'running Agent $running.',
      );
    }
    final result = await _runtimeBundle.refresh(
      manifest: manifest,
      executablePath: executablePath,
      forRetry: true,
    );
    if (operatingSystem == 'windows' &&
        result.status == AgentRuntimeBundleStatus.stagedForRestart) {
      return _runtimeBundle.applyStagedRuntime(
        executablePath: executablePath,
      );
    }
    return result;
  }

  Uri? _runningRuntimeManifestUri(ReleaseVersion version) {
    final prerelease = version.prerelease;
    final rcNumber = prerelease.length == 2 && prerelease.first == 'rc'
        ? int.tryParse(prerelease.last)
        : null;
    final isRc = rcNumber != null && rcNumber > 0;
    if (version.isPrerelease && !isRc) return null;
    return Uri.parse(
      'https://github.com/$sanadReleaseRepository/releases/download/'
      'v$version/${isRc ? 'release-manifest-rc.json' : 'release-manifest.json'}',
    );
  }

  /// Records a fresh readiness cause without replacing any runtime files.
  static Future<AgentRuntimeBundleResult> _recordRuntimeRefreshUnavailable(
    Directory nativeRoot,
    String message,
  ) async {
    await NativeRuntimeInstall.record(
      nativeRoot,
      NativeRuntimeInstall.downloadFailed,
      detail: message,
    );
    return AgentRuntimeBundleResult(
      AgentRuntimeBundleStatus.downloadFailed,
      message: message,
    );
  }

  /// Appends the dictation consequence of a runtime outcome to a success
  /// message. A runtime failure is a status detail, never a failed update.
  static String _runtimeNote(AgentRuntimeBundleResult runtime) =>
      runtime.status.isFailure
      ? ' Dictation stays unavailable until the runtime installs: '
            '${runtime.message ?? runtime.status.name}'
      : '';

  AgentUpdateResult? _targetGate(String? targetVersion) {
    if (targetVersion == null) return null;
    final target = ReleaseVersion.parse(targetVersion);
    final current = ReleaseVersion.parse(currentVersion);
    final comparison = current.compareTo(target);
    if (comparison > 0) {
      return AgentUpdateResult(
        status: AgentUpdateStatus.downgradeRejected,
        currentVersion: currentVersion,
        availableVersion: target.toString(),
        message: 'Automatic downgrade from $current to $target is not allowed.',
      );
    }
    if (comparison == 0) {
      return AgentUpdateResult(
        status: AgentUpdateStatus.upToDate,
        currentVersion: currentVersion,
        availableVersion: target.toString(),
      );
    }
    return null;
  }

  AgentUpdateResult? _manifestTargetGate(
    ReleaseManifest manifest,
    String? targetVersion,
  ) {
    if (targetVersion == null) return null;
    final target = ReleaseVersion.parse(targetVersion);
    if (manifest.version.compareTo(target) == 0) return null;
    return AgentUpdateResult(
      status: AgentUpdateStatus.targetMismatch,
      currentVersion: currentVersion,
      availableVersion: manifest.version.toString(),
      message:
          'Manifest ${manifest.version} does not match requested target $target.',
    );
  }

  AgentUpdateResult? _manifestRevisionGate(
    ReleaseManifest manifest, {
    String? expectedTag,
    String? expectedCommit,
  }) {
    if (expectedTag == null && expectedCommit == null) return null;
    if (manifest.tag == expectedTag && manifest.commit == expectedCommit) {
      return null;
    }
    return AgentUpdateResult(
      status: AgentUpdateStatus.targetMismatch,
      currentVersion: currentVersion,
      availableVersion: manifest.version.toString(),
      message:
          'The release manifest changed after confirmation. Check for updates again.',
      manifestTag: manifest.tag,
      manifestCommit: manifest.commit,
    );
  }

  AgentUpdateResult _sourceManaged() => AgentUpdateResult(
    status: AgentUpdateStatus.sourceManaged,
    currentVersion: currentVersion,
    message: 'This agent runs from source and remains developer-managed.',
  );

  AgentUpdateResult _result(
    AgentUpdateStatus status,
    String availableVersion, {
    String? message,
    String? manifestTag,
    String? manifestCommit,
  }) => AgentUpdateResult(
    status: status,
    currentVersion: currentVersion,
    availableVersion: availableVersion,
    message: message,
    manifestTag: manifestTag,
    manifestCommit: manifestCommit,
  );

  AgentUpdateResult _error(AgentUpdateStatus status, String message) =>
      AgentUpdateResult(
        status: status,
        currentVersion: currentVersion,
        message: message,
      );

  Future<bool> scheduleWindowsReplacement(AgentUpdateResult result) async {
    final stagedPath = result.stagedPath;
    if (stagedPath == null || operatingSystem != 'windows') return false;
    final escapedExecutable = executablePath.replaceAll("'", "''");
    final escapedStaged = stagedPath.replaceAll("'", "''");
    final escapedSanadHome = (_sanadHome ?? getSanadHome()).replaceAll("'", "''");
    final escapedServiceInstance = (_serviceInstance ?? ServiceManager.serviceInstance)
        .replaceAll("'", "''");
    final runtimeStaged = result.runtimeStagedPath;
    final escapedRuntimeStaged = (runtimeStaged ?? '').replaceAll("'", "''");
    // The staged directory is `<exe dir>/native/<tag>.staged`; the installed
    // target is the same path without the suffix, so the pair moves together.
    final escapedRuntimeTarget = runtimeStaged == null
        ? ''
        : runtimeStaged.replaceAll(RegExp(r'\.staged$'), '').replaceAll("'", "''");
    final attemptId = _windowsReplacementAttemptId();
    final script = buildWindowsReplacementScript(
      target: escapedExecutable,
      staged: escapedStaged,
      runtimeStaged: escapedRuntimeStaged,
      runtimeTarget: escapedRuntimeTarget,
      sanadHome: escapedSanadHome,
      serviceInstance: escapedServiceInstance,
      attemptId: attemptId,
    );
    final scheduler = _replacementScheduler;
    if (scheduler != null) {
      final accepted = await scheduler(script);
      if (!accepted) await _deleteIfPresent(File(stagedPath));
      return accepted;
    }
    final readyMarker = File('$stagedPath.replacement-ready-$attemptId');
    final goMarker = File('$stagedPath.replacement-go-$attemptId');
    final goTemporary = File('${goMarker.path}.tmp');
    final scriptFile = File('$stagedPath.replace-$attemptId.ps1');
    await scriptFile.writeAsBytes(
      <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(script)],
      flush: true,
    );
    try {
      // WMI creates the script outside this process's launcher job, so the
      // replacement survives the old Agent exiting.
      final launcherScript = _buildWindowsReplacementLauncherCommand(
        scriptFile.path,
      );
      final starter =
          _windowsReplacementStarter ?? _runWindowsReplacementLauncher;
      final exitCode = await starter('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-WindowStyle',
        'Hidden',
        '-ExecutionPolicy',
        'Bypass',
        '-EncodedCommand',
        ServiceManager.encodePowerShellCommand(launcherScript),
      ]);
      if (exitCode != 0) {
        await _writeWindowsUpdateResult(
          status: 'schedule_failed',
          message: 'PowerShell spawn failed: exit code $exitCode',
        );
      } else {
        for (var attempt = 0; attempt < 40; attempt++) {
          if (await readyMarker.exists()) {
            await _deleteIfPresent(readyMarker);
            await goTemporary.writeAsString('go', flush: true);
            await goTemporary.rename(goMarker.path);
            return true;
          }
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        await _writeWindowsUpdateResult(
          status: 'schedule_failed',
          message:
              'PowerShell did not acknowledge the replacement schedule within 10 seconds.',
        );
      }
    } catch (error) {
      await _writeWindowsUpdateResult(
        status: 'schedule_failed',
        message: 'PowerShell spawn failed: $error',
      );
    }
    await _deleteIfPresent(readyMarker);
    await _deleteIfPresent(goTemporary);
    await _deleteIfPresent(goMarker);
    await _deleteIfPresent(scriptFile);
    await _deleteIfPresent(File(stagedPath));
    return false;
  }

  static String _windowsReplacementAttemptId() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(16).toRadixString(16),
    ).join();
  }

  static Future<int> _runWindowsReplacementLauncher(
    String executable,
    List<String> arguments,
  ) async {
    final process = await Process.start(
      executable,
      arguments,
      mode: ProcessStartMode.normal,
      runInShell: false,
    );
    try {
      return await process.exitCode.timeout(const Duration(seconds: 15));
    } on TimeoutException {
      process.kill();
      return 1;
    }
  }

  /// PowerShell that asks WMI to create the replacement script outside the
  /// Agent's launcher job. Paths are quoted as Windows command-line arguments
  /// before they are embedded as a PowerShell literal.
  static String _buildWindowsReplacementLauncherCommand(String scriptPath) {
    final commandLine =
        'powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden '
        '-ExecutionPolicy Bypass -File '
        '${_quoteWindowsCommandLineArgument(scriptPath)}';
    // ShowWindow 0 hides the console from creation; -WindowStyle Hidden
    // alone only applies after the window was already shown.
    return
        '\$ErrorActionPreference = \'Stop\'\n'
        '\$startupInformation = New-CimInstance '
        '-ClassName Win32_ProcessStartup -ClientOnly '
        '-Property @{ ShowWindow = [uint16]0 }\n'
        '\$created = Invoke-CimMethod -ClassName Win32_Process '
        '-MethodName Create -Arguments '
        '@{CommandLine=${_powerShellSingleQuoted(commandLine)}; '
        'ProcessStartupInformation=\$startupInformation}\n'
        'if (\$created.ReturnValue -ne 0) '
        '{ exit [int]\$created.ReturnValue }\n';
  }

  static String _quoteWindowsCommandLineArgument(String value) {
    if (value.isEmpty) return '""';
    if (!value.contains(RegExp(r'[ \t\r\n"]'))) return value;
    final quoted = StringBuffer('"');
    var backslashes = 0;
    for (final codeUnit in value.codeUnits) {
      if (codeUnit == 0x5c) {
        backslashes++;
        continue;
      }
      if (codeUnit == 0x22) {
        quoted.write('\\' * (backslashes * 2 + 1));
        quoted.write('"');
        backslashes = 0;
        continue;
      }
      if (backslashes > 0) {
        quoted.write('\\' * backslashes);
        backslashes = 0;
      }
      quoted.writeCharCode(codeUnit);
    }
    if (backslashes > 0) quoted.write('\\' * (backslashes * 2));
    quoted.write('"');
    return quoted.toString();
  }

  static String _powerShellSingleQuoted(String value) =>
      "'${value.replaceAll("'", "''")}'";

  Future<void> _writeWindowsUpdateResult({
    required String status,
    required String message,
  }) async {
    final safeMessage = message.isEmpty
        ? 'PowerShell exited before accepting the replacement schedule.'
        : message.substring(0, message.length.clamp(0, 1000));
    try {
      await File('$executablePath.update-result.json').writeAsString(
        jsonEncode({
          'status': status,
          'message': safeMessage,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        }),
        flush: true,
      );
    } on FileSystemException {
      // The typed HTTP result remains authoritative if diagnostics cannot write.
    }
  }

  static Future<void> _deleteIfPresent(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // Cleanup is best effort; the running executable remains untouched.
    }
  }

  /// Detached Windows replacement script. `target` and `staged` must already
  /// be PowerShell single-quote escaped. On start failure the previous
  /// executable is restored AND started before the script exits, so the
  /// machine never ends up without a working agent after a failed update.
  ///
  /// The native runtime is moved in the same transaction: a loaded DLL cannot be
  /// replaced while the old process runs, so the verified directory is staged on
  /// disk and swapped here, after the executable is gone and before the service
  /// starts. A runtime failure rolls the executable back, so the pair is never
  /// left half-updated.
  static String buildWindowsReplacementScript({
    required String target,
    required String staged,
    String runtimeStaged = '',
    String runtimeTarget = '',
    String sanadHome = '',
    String serviceInstance = '',
    required String attemptId,
  }) =>
      r'''
$ErrorActionPreference = 'Stop'
$target = '__TARGET__'
$staged = '__STAGED__'
$runtimeStaged = '__RUNTIME_STAGED__'
$runtimeTarget = '__RUNTIME_TARGET__'
$env:SANAD_HOME = '__SANAD_HOME__'
$env:SANAD_SERVICE_INSTANCE = '__SERVICE_INSTANCE__'
$runtimeRollback = "$runtimeTarget.rollback"
$runtimeFailureMarker = ''
if ($runtimeTarget -ne '') {
  $runtimeFailureMarker = Join-Path (Split-Path -LiteralPath $runtimeTarget) '.runtime-install-failed'
}
$runtimeFailureDetail = "$runtimeFailureMarker.detail"
$backup = "$target.rollback"
$readyMarker = "$staged.replacement-ready-__ATTEMPT__"
$goMarker = "$staged.replacement-go-__ATTEMPT__"
$resultPath = "$target.update-result.json"
$lockPath = "$target.update.lock"
$scriptPath = $PSCommandPath
$lockStream = $null
function Exit-Replacement([int]$code) {
  if ($null -ne $lockStream) { $lockStream.Dispose() }
  if (Test-Path -LiteralPath $scriptPath) { Remove-Item -LiteralPath $scriptPath -Force }
  exit $code
}
function Write-UpdateResult([string]$status, [string]$message) {
  @{
    status = $status
    message = $message
    updated_at = (Get-Date).ToUniversalTime().ToString('o')
  } | ConvertTo-Json -Compress | Set-Content -LiteralPath $resultPath -Encoding UTF8
}
$lockStream = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
if (Test-Path -LiteralPath $resultPath) { Remove-Item -LiteralPath $resultPath -Force }
Set-Content -LiteralPath $readyMarker -Value 'accepted' -Encoding ASCII
$commitDeadline = (Get-Date).AddSeconds(10)
while (-not (Test-Path -LiteralPath $goMarker) -and (Get-Date) -lt $commitDeadline) {
  if (-not (Test-Path -LiteralPath $scriptPath)) { Exit-Replacement 1 }
  Start-Sleep -Milliseconds 100
}
if (-not (Test-Path -LiteralPath $goMarker)) { Exit-Replacement 1 }
Remove-Item -LiteralPath $goMarker -Force -ErrorAction SilentlyContinue
$deadline = (Get-Date).AddSeconds(120)
$ready = $false
while ((Get-Date) -lt $deadline) {
  try {
    if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Force }
    if (Test-Path -LiteralPath $target) { Move-Item -LiteralPath $target -Destination $backup -Force }
    $ready = $true
    break
  } catch {
    Start-Sleep -Milliseconds 500
  }
}
if (-not $ready) {
  Write-UpdateResult 'replacement_failed' 'The running executable did not unlock before the replacement deadline.'
  if (Test-Path -LiteralPath $staged) { Remove-Item -LiteralPath $staged -Force }
  Exit-Replacement 1
}
try {
  Move-Item -LiteralPath $staged -Destination $target -Force
  if ($runtimeStaged -ne '' -and (Test-Path -LiteralPath $runtimeStaged)) {
    if (Test-Path -LiteralPath $runtimeRollback) { Remove-Item -LiteralPath $runtimeRollback -Recurse -Force }
    if (Test-Path -LiteralPath $runtimeTarget) { Move-Item -LiteralPath $runtimeTarget -Destination $runtimeRollback -Force }
    try {
      Move-Item -LiteralPath $runtimeStaged -Destination $runtimeTarget -Force
    } catch {
      if (Test-Path -LiteralPath $runtimeTarget) { Remove-Item -LiteralPath $runtimeTarget -Recurse -Force }
      if (Test-Path -LiteralPath $runtimeRollback) { Move-Item -LiteralPath $runtimeRollback -Destination $runtimeTarget -Force }
      throw 'Native runtime replacement failed.'
    }
  }
  & $target service install | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'Service registration or restart failed.' }
  if ($runtimeStaged -ne '' -and $runtimeFailureMarker -ne '') {
    if (Test-Path -LiteralPath $runtimeFailureMarker) { Remove-Item -LiteralPath $runtimeFailureMarker -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $runtimeFailureDetail) { Remove-Item -LiteralPath $runtimeFailureDetail -Force -ErrorAction SilentlyContinue }
  }
  Write-UpdateResult 'started' 'The replacement and its background launcher were installed and the Scheduled Task was started.'
  Exit-Replacement 0
} catch {
  if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Force }
  if ($runtimeStaged -ne '' -and (Test-Path -LiteralPath $runtimeRollback)) {
    if (Test-Path -LiteralPath $runtimeTarget) { Remove-Item -LiteralPath $runtimeTarget -Recurse -Force }
    Move-Item -LiteralPath $runtimeRollback -Destination $runtimeTarget -Force
  }
  $rollbackStarted = $false
  if (Test-Path -LiteralPath $backup) {
    Move-Item -LiteralPath $backup -Destination $target -Force
    & $target service install | Out-Null
    $rollbackStarted = $LASTEXITCODE -eq 0
  }
  if (Test-Path -LiteralPath $staged) { Remove-Item -LiteralPath $staged -Force }
  if ($rollbackStarted) {
    Write-UpdateResult 'rollback_completed' 'The previous executable was restored and its Scheduled Task was started.'
  } else {
    Write-UpdateResult 'rollback_start_failed' 'The previous executable could not be restarted after rollback.'
  }
  Exit-Replacement 1
}
'''
          .replaceFirst('__TARGET__', target)
          .replaceFirst('__STAGED__', staged)
          .replaceFirst('__RUNTIME_STAGED__', runtimeStaged)
          .replaceFirst('__RUNTIME_TARGET__', runtimeTarget)
          .replaceFirst('__SANAD_HOME__', sanadHome)
          .replaceFirst('__SERVICE_INSTANCE__', serviceInstance)
          .replaceAll('__ATTEMPT__', attemptId);

  Future<ReleaseManifest> _fetchManifest({Uri? uri}) async {
    final response = await _client.get(
      uri ?? manifestUri,
      headers: const {'User-Agent': 'sanad-agent'},
    );
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException(
        'Manifest request failed with HTTP ${response.statusCode}.',
      );
    }
    return ReleaseManifest.fromJsonString(utf8.decode(response.bodyBytes));
  }

  ReleaseArtifact? _selectArtifact(ReleaseManifest manifest) =>
      manifest.findArtifact(
        component: 'agent',
        platform: operatingSystem == 'macos' ? 'macos' : operatingSystem,
        architecture: architecture,
        publicOnly: true,
      );

  static String _detectArchitecture() {
    final value = Abi.current().toString().toLowerCase();
    return value.contains('arm64') ? 'arm64' : 'x64';
  }
}
