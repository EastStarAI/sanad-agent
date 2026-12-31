import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:sanad_client/core/config/app_config.dart';
import 'package:sanad_release_contract/release_contract.dart';
import 'local_daemon_controller.dart';
import 'verified_agent_bootstrap_installer.dart';
import 'package:sanad_client/infrastructure/local_gateway/local_gateway_http_client.dart';

class StandaloneDaemonController implements LocalDaemonController {
  static final _logger = Logger('StandaloneDaemonController');

  const StandaloneDaemonController({
    this.sanadHomePath,
    this.environment,
    this.processRunner,
    this.platformOverride,
    this.bootstrapInstallerFactory,
    this.healthProvider,
    this.gatewayClient,
    this.executableProbeTimeout = defaultExecutableProbeTimeout,
    this.restartProbeDelays = LocalDaemonController.defaultRestartProbeDelays,
    this.targetVersionProbeDelays =
        LocalDaemonController.defaultTargetVersionProbeDelays,
    this.legacyWindowsSwapDeadline =
        LocalDaemonController.defaultLegacyWindowsSwapDeadline,
    this.legacyWindowsSwapPollInterval =
        LocalDaemonController.defaultLegacyWindowsSwapPollInterval,
  });

  /// Probe schedule used by [waitForDaemonRecovery]; tests shorten it.
  final List<Duration> restartProbeDelays;

  /// Probe schedule used while waiting for target-version health; tests shorten it.
  final List<Duration> targetVersionProbeDelays;

  /// Elapsed deadline while Windows waits out a legacy swap loop.
  final Duration legacyWindowsSwapDeadline;

  /// Delay between probes during that elapsed wait; tests shorten it.
  final Duration legacyWindowsSwapPollInterval;

  /// Test seam replacing the local gateway HTTP client for `/update`.
  final LocalGatewayHttpClient? gatewayClient;

  /// Upper bound for a read-only probe of the installed executable. A legacy
  /// or damaged binary must never block pairing indefinitely.
  static const Duration defaultExecutableProbeTimeout = Duration(seconds: 20);

  final Duration executableProbeTimeout;

  final String? sanadHomePath;
  final Map<String, String>? environment;
  final Future<ProcessResult> Function(String executable, List<String> arguments)? processRunner;
  final String? platformOverride;

  /// Test seam for the verified bootstrap installer bound to a target path.
  final VerifiedAgentBootstrapInstaller Function(String targetPath)? bootstrapInstallerFactory;

  /// Test seam replacing the authenticated local `/health` probe.
  final Future<Map<String, dynamic>?> Function()? healthProvider;

  bool get _isLinux => platformOverride == 'linux' || (platformOverride == null && Platform.isLinux);

  bool get _isWindows => platformOverride == 'windows' || (platformOverride == null && Platform.isWindows);

  bool get _isMacOS => platformOverride == 'macos' || (platformOverride == null && Platform.isMacOS);

  List<String> get serviceInstallArguments => [
    'service',
    'install',
    if (_isLinux) '--user-scope',
  ];

  LocalGatewayHttpClient get _gatewayClient =>
      gatewayClient ?? const LocalGatewayHttpClient();

  VerifiedAgentBootstrapInstaller createBootstrapInstaller() {
    final targetPath = getExecutablePath();
    return bootstrapInstallerFactory?.call(targetPath) ?? VerifiedAgentBootstrapInstaller(targetPath: targetPath);
  }

  String getHomeDirectory() {
    final environment = this.environment ?? Platform.environment;
    if (_isWindows) {
      return environment['USERPROFILE'] ?? '';
    }
    return environment['HOME'] ?? '';
  }

  String getSanadHome() {
    final explicit = sanadHomePath?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final compileTime = AppConfig.sanadHome.trim();
    if (compileTime.isNotEmpty) return compileTime;
    final runtime = (environment ?? Platform.environment)['SANAD_HOME']?.trim();
    return runtime != null && runtime.isNotEmpty ? runtime : p.join(getHomeDirectory(), '.sanad');
  }

  String _serviceInstance() {
    final configured = AppConfig.sanadServiceInstance.trim();
    final value = configured.isNotEmpty
        ? configured
        : (environment ?? Platform.environment)['SANAD_SERVICE_INSTANCE']?.trim() ?? '';
    if (value.isNotEmpty && !RegExp(r'^[A-Za-z0-9-]{1,32}$').hasMatch(value)) {
      throw const FormatException('Invalid SANAD_SERVICE_INSTANCE.');
    }
    return value;
  }

  String getExecutablePath() {
    final binDir = p.join(getSanadHome(), 'bin');
    if (_isWindows) {
      return p.join(binDir, 'sanad.exe');
    }
    return p.join(binDir, 'sanad');
  }

  String getServiceConfigPath() {
    final home = getHomeDirectory();
    final instance = _serviceInstance();
    if (_isMacOS) {
      final label = instance.isEmpty ? 'com.eaststarai.sanad.agent' : 'com.eaststarai.sanad.agent.$instance';
      return p.join(home, 'Library', 'LaunchAgents', '$label.plist');
    } else if (_isLinux) {
      final name = instance.isEmpty ? 'sanad-agent.service' : 'sanad-agent-$instance.service';
      return p.join(home, '.config', 'systemd', 'user', name);
    }
    // For Windows, we don't have a plist/service file, we check the executable itself
    return getExecutablePath();
  }

  @override
  Future<bool> isDaemonRunning() async {
    final provider = healthProvider;
    if (provider != null) return await provider() != null;
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return false;
    }
    try {
      final response = await _gatewayClient
          .get(Uri.parse('${LocalDaemonController.defaultUrl}/health'))
          .timeout(const Duration(milliseconds: 800));
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String?> getDaemonVersion() async {
    final health = await getDaemonHealth();
    return health?['version']?.toString();
  }

  @override
  Future<Map<String, dynamic>?> getDaemonHealth() => _getDaemonHealth();

  Future<Map<String, dynamic>?> _getDaemonHealth({DateTime? deadline}) async {
    final left = _timeLeft(deadline);
    if (left != null && left <= Duration.zero) return null;
    final provider = healthProvider;
    if (provider != null) {
      try {
        return await provider().timeout(_capped(const Duration(milliseconds: 800), deadline));
      } on TimeoutException {
        return null;
      }
    }
    if (Platform.environment.containsKey('FLUTTER_TEST')) return null;
    try {
      final response = await _gatewayClient
          .get(Uri.parse('${LocalDaemonController.defaultUrl}/health'))
          .timeout(_capped(const Duration(milliseconds: 800), deadline));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data is Map<String, dynamic>) return data;
      }
    } catch (_) {}
    return null;
  }

  Duration? _timeLeft(DateTime? deadline) {
    if (deadline == null) return null;
    final left = deadline.difference(DateTime.now().toUtc());
    return left.isNegative ? Duration.zero : left;
  }

  Duration _capped(Duration fallback, DateTime? deadline) {
    final left = _timeLeft(deadline);
    return left == null || fallback <= left ? fallback : left;
  }

  /// Environment for every agent child process this controller runs.
  ///
  /// The agent resolves its Home only from `SANAD_HOME` (else `~/.sanad`) and
  /// its service identity from `SANAD_SERVICE_INSTANCE`. Passing both pins
  /// probes and service commands to the Home and instance this controller
  /// manages, so a Client built for an isolated Home can never register,
  /// start, or stop the default service or initialize another Home.
  Map<String, String> get managedAgentEnvironment {
    final instance = _serviceInstance();
    return {
      'SANAD_HOME': getSanadHome(),
      if (instance.isNotEmpty) 'SANAD_SERVICE_INSTANCE': instance,
    };
  }

  Future<ProcessResult> _runAgent(String execPath, List<String> arguments) {
    final runner = processRunner;
    if (runner != null) return runner(execPath, arguments);
    return Process.run(execPath, arguments, environment: managedAgentEnvironment);
  }

  /// The version reported by the installed executable's `--version` output,
  /// including any prerelease suffix, or null when it is absent, unparseable,
  /// fails, or exceeds [executableProbeTimeout].
  Future<String?> getInstalledExecutableVersion({DateTime? deadline}) async {
    final execPath = getExecutablePath();
    if (!File(execPath).existsSync()) return null;
    final result = await _probeExecutable(execPath, const ['--version'], deadline: deadline);
    if (result == null || result.exitCode != 0) return null;
    return parseAgentVersionOutput(result.stdout.toString());
  }

  static final RegExp _versionLine = RegExp(
    r'^\s*Version:\s*v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.]+)?)\s*$',
    multiLine: true,
  );

  /// Parses only the dedicated `Version:` line every released agent prints.
  /// Other numbers, such as an OS or kernel version, are never accepted.
  static String? parseAgentVersionOutput(String output) {
    final raw = _versionLine.firstMatch(output)?.group(1);
    if (raw == null) return null;
    try {
      return ReleaseVersion.parse(raw).toString();
    } catch (_) {
      return null;
    }
  }

  /// Whether the installed executable accepts every option in
  /// [serviceInstallArguments].
  ///
  /// The probe is `sanad help service install`, which is read-only on every
  /// released agent. `service install --help` is never used: v1.0.0-v1.0.4
  /// ignored `--help` there and performed a real service installation.
  Future<bool> validateServiceInstallCompatibility() async {
    final requiredOptions = serviceInstallArguments.where((arg) => arg.startsWith('--')).toList();
    if (requiredOptions.isEmpty) return true;
    final execPath = getExecutablePath();
    if (!File(execPath).existsSync()) return false;
    final subcommands = serviceInstallArguments.takeWhile((arg) => !arg.startsWith('-'));
    final usage = await _probeExecutable(execPath, ['help', ...subcommands]);
    if (usage == null || usage.exitCode != 0) return false;
    final help = '${usage.stdout}\n${usage.stderr}';
    for (final option in requiredOptions) {
      final listed = RegExp('(?:^|[\\s,\\[])${RegExp.escape(option)}(?![\\w-])', multiLine: true);
      if (!listed.hasMatch(help)) {
        _logger.info('Installed agent does not support a required service option: $option');
        return false;
      }
    }
    return true;
  }

  Future<ProcessResult?> _probeExecutable(String execPath, List<String> arguments, {DateTime? deadline}) async {
    final timeout = _capped(executableProbeTimeout, deadline);
    if (timeout <= Duration.zero) return null;
    try {
      final runner = processRunner;
      if (runner != null) {
        return await runner(execPath, arguments).timeout(timeout);
      }
      return await _runBoundedProcess(
        execPath,
        arguments,
        environment: managedAgentEnvironment,
        timeout: timeout,
      );
    } catch (error) {
      _logger.info('Installed agent probe failed (${error.runtimeType}).');
      return null;
    }
  }

  static Future<ProcessResult> _runBoundedProcess(
    String executable,
    List<String> arguments, {
    required Map<String, String> environment,
    required Duration timeout,
  }) async {
    final process = await Process.start(executable, arguments, environment: environment);
    // EOF on stdin ends any interactive fallback in an unexpected binary.
    unawaited(process.stdin.close().catchError((_) {}));
    final stdout = process.stdout.transform(systemEncoding.decoder).join();
    final stderr = process.stderr.transform(systemEncoding.decoder).join();
    try {
      return await process.exitCode.then((exitCode) async =>
          ProcessResult(process.pid, exitCode, await stdout, await stderr)).timeout(timeout);
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      unawaited(stdout.then((_) {}, onError: (_) {}));
      unawaited(stderr.then((_) {}, onError: (_) {}));
      rethrow;
    }
  }

  @override
  Future<bool> startDaemon() => _startDaemon();

  Future<bool> _startDaemon({DateTime? deadline}) async {
    try {
      final execPath = getExecutablePath();
      if (await _replacementLockHeld(execPath)) {
        _logger.info('Update replacement is still running; keeping installed files.');
        return false;
      }
      final left = _timeLeft(deadline);
      if (left == Duration.zero) return false;
      final arguments = ['service', 'start'];
      final result = await (left == null
          ? _runAgent(execPath, arguments)
          : processRunner?.call(execPath, arguments).timeout(left) ??
              _runBoundedProcess(execPath, arguments, environment: managedAgentEnvironment, timeout: left));
      _logger.info('Started daemon service: exitCode=${result.exitCode}');
      return result.exitCode == 0;
    } on TimeoutException {
      return false;
    } catch (e) {
      _logger.severe('Failed to start daemon service: $e');
    }
    return false;
  }

  @override
  Future<bool> stopDaemon() async {
    try {
      final execPath = getExecutablePath();
      final result = await _runAgent(execPath, ['service', 'stop']);
      _logger.info('Stopped daemon service: exitCode=${result.exitCode}');
      return result.exitCode == 0;
    } catch (e) {
      _logger.severe('Failed to stop daemon service: $e');
    }
    return false;
  }

  @override
  Future<bool> restartDaemon() async {
    if (!await isDaemonRunning()) return startDaemon();
    if (!await requestDaemonRestart()) {
      // A failed safe restart must not fall back to an undeclared force kill.
      // A refused or timed-out request (a task still draining its checkpoint)
      // leaves a running Agent alone; report it as running, not as lost.
      return await isDaemonRunning();
    }
    // The supervised child exits and its supervisor starts a replacement;
    // wait for it instead of probing once.
    if (await waitForDaemonRecovery(delays: restartProbeDelays)) return true;
    // An old executable or a stopped service may never bring it back: start
    // the registered service once and wait again. Never retry in a loop.
    if (!await startDaemon()) return false;
    return waitForDaemonRecovery(delays: restartProbeDelays);
  }

  /// Posts the controlled restart and reports whether the Agent accepted it.
  ///
  /// Overridden in tests so the wait and the single fallback around it are the
  /// behavior under test.
  Future<bool> requestDaemonRestart() async {
    try {
      final uri = Uri.parse('${LocalDaemonController.defaultUrl}/restart').replace(
        queryParameters: {
          'timeout_seconds': LocalDaemonController.restartSafetyTimeout.inSeconds.toString(),
        },
      );
      final response = await _gatewayClient.post(uri).timeout(LocalDaemonController.restartRequestTimeout);
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<AgentLifecycleResult> updateDaemon({
    required String targetVersion,
    void Function(double progress)? onProgress,
  }) async {
    final health = await getDaemonHealth();
    final currentVersion = health?['version']?.toString();
    if (currentVersion != null) {
      final comparison = _compareVersions(currentVersion, targetVersion);
      if (comparison > 0) {
        // A running newer agent is usable and is never downgraded.
        return AgentLifecycleResult(AgentLifecycleStatus.newerAgentInUse, agentVersion: currentVersion);
      }
      if (comparison == 0) {
        return const AgentLifecycleResult(AgentLifecycleStatus.upToDate);
      }
    }

    if (health == null) {
      return _updateStoppedAgent(targetVersion, onProgress);
    }

    // A running agent owns its own verified replacement through /update.
    final updateStartedAt = DateTime.now().toUtc();
    try {
      final updateUri = Uri.parse(
        '${LocalDaemonController.defaultUrl}/update',
      ).replace(queryParameters: {'target_version': targetVersion});
      final response = await _gatewayClient.post(updateUri).timeout(const Duration(minutes: 2));
      if (response.statusCode == 401 || response.statusCode == 403) {
        return const AgentLifecycleResult(AgentLifecycleStatus.authFailed);
      }
      final body = jsonDecode(response.body);
      if (body is! Map) {
        return const AgentLifecycleResult(
          AgentLifecycleStatus.manifestInvalid,
        );
      }
      final status = body['status']?.toString() ?? 'failed';
      if (status != 'restart_required' && status != 'up_to_date') {
        return AgentLifecycleResult(
          _agentStatus(status),
          message: body['message']?.toString(),
        );
      }
    } catch (error) {
      _logger.severe('Daemon-owned update request failed: $error');
      return AgentLifecycleResult(
        AgentLifecycleStatus.networkFailed,
        message: 'Agent update request failed: $error',
      );
    }

    final recoveryStartedAt = DateTime.now().toUtc();
    final deadline = _isWindows ? recoveryStartedAt.add(legacyWindowsSwapDeadline) : null;
    var finalState = await _waitForTargetVersion(targetVersion, deadline: deadline);
    if (finalState.isSuccess) return finalState;
    final activity = await _replacementActivity(updateStartedAt);
    if (activity == _ReplacementActivity.active) {
      _logger.info('Update replacement is still running; keeping installed files.');
      return finalState;
    }
    bool isTarget(String? version) => version != null && _compareVersions(version, targetVersion) == 0;
    var installedTarget = isTarget(await getInstalledExecutableVersion(deadline: deadline));
    var startAttempted = false;
    Future<bool> startTarget() async {
      startAttempted = true;
      if (!await _startDaemon(deadline: deadline)) return false;
      finalState = await _waitForTargetVersion(targetVersion, deadline: deadline);
      return finalState.isSuccess;
    }
    // A killed old replacement script can leave the target executable in
    // place without starting it: starting it stays allowed at once.
    if (installedTarget && await startTarget()) return finalState;
    final afterStart = await _replacementActivity(updateStartedAt);
    if (afterStart == _ReplacementActivity.active) return finalState;
    if (_isWindows && activity != _ReplacementActivity.finished) {
      // Old scripts (1.0.28-1.0.30) hold no lock and may still be in their
      // 120 s swap loop and later service install: wait out one elapsed
      // deadline over the whole recovery, leaving files untouched unless the
      // worker proves it finished.
      while (DateTime.now().toUtc().isBefore(deadline!)) {
        final health = await _getDaemonHealth(deadline: deadline);
        final version = health?['version']?.toString();
        if (version == targetVersion) {
          return const AgentLifecycleResult(AgentLifecycleStatus.ready);
        }
        if (version != null && _compareVersions(version, targetVersion) > 0) {
          return const AgentLifecycleResult(AgentLifecycleStatus.downgradeRejected);
        }
        final current = await _replacementActivity(updateStartedAt);
        if (current == _ReplacementActivity.active) return finalState;
        if (current == _ReplacementActivity.finished) break;
        if (!installedTarget) {
          final installed = await getInstalledExecutableVersion(deadline: deadline);
          installedTarget = isTarget(installed);
          if (installedTarget && await startTarget()) return finalState;
          // A legacy worker killed before the first rename leaves only the old binary.
          if (health == null && !startAttempted && installed != null && installed == currentVersion &&
              !File('${getExecutablePath()}.rollback').existsSync()) {
            startAttempted = await _startDaemon(deadline: deadline);
          }
          if (await _replacementActivity(updateStartedAt) == _ReplacementActivity.active) {
            return finalState;
          }
        }
        final remaining = deadline.difference(DateTime.now().toUtc());
        if (remaining <= Duration.zero) break;
        await Future<void>.delayed(
          remaining < legacyWindowsSwapPollInterval
              ? remaining
              : legacyWindowsSwapPollInterval,
        );
      }
      if (await _replacementActivity(updateStartedAt) != _ReplacementActivity.finished) {
        return finalState;
      }
    }
    if (await _restoreRollback(restart: true, deadline: deadline)) {
      return const AgentLifecycleResult(AgentLifecycleStatus.rollbackCompleted);
    }
    return _startIntactExecutable(finalState, updateStartedAt, startAttempted, deadline: deadline);
  }

  Future<AgentLifecycleResult> _startIntactExecutable(
    AgentLifecycleResult state,
    DateTime updateStartedAt,
    bool startAttempted, {
    DateTime? deadline,
  }) async {
    final executable = File(getExecutablePath());
    if (startAttempted || !executable.existsSync()) return state;
    if (File('${executable.path}.rollback').existsSync()) return state;
    if (await _replacementActivity(updateStartedAt) == _ReplacementActivity.active) return state;
    await _startDaemon(deadline: deadline);
    return state;
  }

  @override
  bool get ownsStoppedAgentLifecycle => true;

  /// Brings a stopped agent to [targetVersion] without contacting a daemon.
  ///
  /// A compatible executable at the target version is reused. A missing,
  /// older, unparseable, or incompatible executable is replaced through the
  /// verified bootstrap installer before any service registration, so an old
  /// binary is never invoked with options it does not support. A newer
  /// executable is never replaced; it is started when compatible, matching the
  /// behavior for a newer running agent.
  Future<AgentLifecycleResult> _updateStoppedAgent(
    String targetVersion,
    void Function(double progress)? onProgress,
  ) async {
    final targetPath = getExecutablePath();
    if (await _replacementLockHeld(targetPath)) {
      _logger.info('Update replacement is still running; keeping installed files.');
      return const AgentLifecycleResult(AgentLifecycleStatus.healthFailed);
    }
    final executable = File(targetPath);
    final replacesExisting = executable.existsSync();
    if (replacesExisting) {
      final installedVersion = await getInstalledExecutableVersion();
      if (installedVersion != null) {
        final comparison = _compareVersions(installedVersion, targetVersion);
        final compatible = comparison >= 0 && await validateServiceInstallCompatibility();
        if (comparison > 0) return _startNewerAgent(installedVersion, targetVersion, compatible: compatible);
        if (comparison == 0 && compatible) {
          return await _registerAndStartService() ?? await _waitForTargetVersion(targetVersion);
        }
      }
    }

    if (await _replacementLockHeld(targetPath)) {
      _logger.info('Update replacement is still running; keeping installed files.');
      return const AgentLifecycleResult(AgentLifecycleStatus.healthFailed);
    }
    try {
      final bootstrap = await createBootstrapInstaller().install(
        targetVersion: targetVersion,
        onProgress: onProgress,
      );
      if (!bootstrap.isSuccess) return _bootstrapResult(bootstrap);
      final runtimeCause = bootstrap.runtimeFailureCause;
      if (runtimeCause != null) {
        // Dictation only: the verified Agent is installed and will run, and the
        // daemon reports this reason as its dictation readiness until the
        // runtime installs.
        _logger.warning(
          'Verified agent installed without its dictation runtime '
          '($runtimeCause).',
        );
      }
    } catch (error) {
      _logger.severe('Verified agent bootstrap failed (${error.runtimeType}).');
      return AgentLifecycleResult(
        AgentLifecycleStatus.replacementFailed,
        message: 'Agent installation failed: $error',
      );
    }

    final refreshRegistration = replacesExisting && await _installedDefinitionDiffers();
    final outcome =
        await _registerAndStartService(forceRegistration: refreshRegistration) ??
        await _waitForTargetVersion(targetVersion);
    if (outcome.isSuccess) {
      // The replacement is healthy at the target; a rollback is no longer possible.
      await _discardRollback();
      return outcome;
    }
    if (replacesExisting && await _restoreRollback(restart: false)) {
      return AgentLifecycleResult(
        AgentLifecycleStatus.rollbackCompleted,
        message: 'The update failed and the previous agent was restored: ${outcome.actionableMessage}',
      );
    }
    return outcome;
  }

  /// Starts a newer installed agent without replacing it. It is in use only
  /// when it is compatible, starts, and reports healthy; otherwise the result
  /// stays a rejected downgrade.
  Future<AgentLifecycleResult> _startNewerAgent(
    String installedVersion,
    String targetVersion, {
    required bool compatible,
  }) async {
    const rejected = AgentLifecycleResult(AgentLifecycleStatus.downgradeRejected);
    if (!compatible || await _registerAndStartService() != null) return rejected;
    final health = await _waitForTargetVersion(targetVersion);
    // `_waitForTargetVersion` reports a healthy newer agent as a downgrade.
    if (health.status != AgentLifecycleStatus.downgradeRejected) return rejected;
    return AgentLifecycleResult(AgentLifecycleStatus.newerAgentInUse, agentVersion: installedVersion);
  }

  Future<void> _discardRollback() async {
    final backupPath = '${getExecutablePath()}.rollback';
    if (await _replacementLockHeld(getExecutablePath())) return;
    final backup = File(backupPath);
    try {
      if (backup.existsSync()) await backup.delete();
    } catch (error) {
      _logger.info('Could not remove the superseded agent copy (${error.runtimeType}).');
    }
  }

  /// Whether the registered launchd/systemd definition differs from the one
  /// the newly installed agent would generate (`sanad service definition`).
  /// Windows always refreshes its task, and an unknown answer reuses the
  /// existing registration so it is never repeated needlessly.
  Future<bool> _installedDefinitionDiffers() async {
    if (_isWindows || !isServiceInstalled()) return false;
    final probe = await _probeExecutable(getExecutablePath(), const ['service', 'definition']);
    if (probe == null || probe.exitCode != 0) return false;
    try {
      final report = jsonDecode(probe.stdout.toString());
      final differs = report is Map && report['installed'] == true && report['matches'] == false;
      if (differs) _logger.info('Registered service definition differs from the updated agent; re-registering.');
      return differs;
    } on FormatException {
      return false;
    }
  }

  /// Registers the service when needed (or when [forceRegistration]) and
  /// starts it. Returns null on success or the failing lifecycle result.
  Future<AgentLifecycleResult?> _registerAndStartService({bool forceRegistration = false}) async {
    if (await _replacementLockHeld(getExecutablePath())) {
      return const AgentLifecycleResult(AgentLifecycleStatus.healthFailed);
    }
    if (forceRegistration || !isServiceInstalled() || _isWindows) {
      final registration = await registerService();
      if (!registration.succeeded) {
        return AgentLifecycleResult(
          AgentLifecycleStatus.serviceRegistrationFailed,
          message: registration.failureMessage,
        );
      }
    }
    if (!await startDaemon()) {
      return const AgentLifecycleResult(AgentLifecycleStatus.startFailed);
    }
    return null;
  }

  /// Whether a replacement is active, finished for this update, or unknown.
  ///
  /// A held update lock always wins. A result file written for this update
  /// proves the script finished; a stale one is ignored. Old scripts
  /// (1.0.28-1.0.30) hold no lock and write no in-progress result, so an absent
  /// or stale result with a free lock stays unknown.
  Future<_ReplacementActivity> _replacementActivity(DateTime updateStartedAt) async {
    final target = getExecutablePath();
    if (await _replacementLockHeld(target)) return _ReplacementActivity.active;
    if (_hasCurrentResult(target, updateStartedAt)) {
      return _ReplacementActivity.finished;
    }
    return _ReplacementActivity.unknown;
  }

  Future<bool> _replacementLockHeld(String target) async {
    final lockFile = File('$target.update.lock');
    if (!lockFile.existsSync()) return false;
    RandomAccessFile? handle;
    var locked = false;
    try {
      handle = await lockFile.open(mode: FileMode.append);
      await handle.lock(FileLock.exclusive);
      locked = true;
      return false;
    } on FileSystemException {
      return true;
    } finally {
      if (handle != null) {
        if (locked) {
          try {
            await handle.unlock();
          } on FileSystemException {
            // Closing the handle releases the probe lock.
          }
        }
        try {
          await handle.close();
        } on FileSystemException {
          // A probe cleanup failure never turns recovery into a failure.
        }
      }
    }
  }

  bool _hasCurrentResult(String target, DateTime updateStartedAt) {
    final resultFile = File('$target.update-result.json');
    if (!resultFile.existsSync()) return false;
    try {
      final body = jsonDecode(resultFile.readAsStringSync());
      if (body is! Map) return false;
      final updatedAt = DateTime.tryParse(body['updated_at']?.toString() ?? '');
      return updatedAt != null && !updatedAt.toUtc().isBefore(updateStartedAt);
    } catch (_) {
      return false;
    }
  }

  /// Restores the executable preserved by the last verified replacement.
  ///
  /// With [restart] false the agent was stopped before the update, so the
  /// failed candidate is stopped and the previous copy is left stopped.
  Future<bool> _restoreRollback({required bool restart, DateTime? deadline}) async {
    final target = File(getExecutablePath());
    if (await _replacementLockHeld(target.path)) return false;
    final backup = File('${target.path}.rollback');
    if (!backup.existsSync() || _timeLeft(deadline) == Duration.zero) return false;
    try {
      if (!restart) await stopDaemon();
      if (target.existsSync()) await target.delete();
      await backup.rename(target.path);
      if (!_isWindows) {
        final chmod = await Process.run('chmod', ['700', target.path]);
        if (chmod.exitCode != 0) return false;
      }
      return restart ? await _startDaemon(deadline: deadline) : true;
    } catch (error) {
      _logger.severe(
        'Could not restore the previous agent after a failed update (${error.runtimeType}).',
      );
      return false;
    }
  }

  Future<AgentLifecycleResult> _waitForTargetVersion(
    String targetVersion, {
    DateTime? deadline,
  }) async {
    var sawHealth = false;
    for (var attempt = 0; attempt <= targetVersionProbeDelays.length; attempt++) {
      if (attempt > 0) {
        final left = _timeLeft(deadline);
        if (left != null && left <= Duration.zero) break;
        final delay = targetVersionProbeDelays[attempt - 1];
        await Future<void>.delayed(left != null && left < delay ? left : delay);
      }
      final health = await _getDaemonHealth(deadline: deadline);
      if (health == null) continue;
      sawHealth = true;
      final version = health['version']?.toString();
      if (version == targetVersion) {
        return const AgentLifecycleResult(AgentLifecycleStatus.ready);
      }
      if (version != null && _compareVersions(version, targetVersion) > 0) {
        return const AgentLifecycleResult(
          AgentLifecycleStatus.downgradeRejected,
        );
      }
    }
    return AgentLifecycleResult(
      sawHealth ? AgentLifecycleStatus.versionFailed : AgentLifecycleStatus.healthFailed,
    );
  }

  static int _compareVersions(String left, String right) =>
      ReleaseVersion.parse(left).compareTo(ReleaseVersion.parse(right));

  static AgentLifecycleResult _bootstrapResult(
    AgentBootstrapResult result,
  ) => AgentLifecycleResult(switch (result.status) {
    AgentBootstrapStatus.networkFailed || AgentBootstrapStatus.downloadFailed => AgentLifecycleStatus.networkFailed,
    AgentBootstrapStatus.tlsTrustFailed => AgentLifecycleStatus.tlsTrustFailed,
    AgentBootstrapStatus.manifestInvalid => AgentLifecycleStatus.manifestInvalid,
    AgentBootstrapStatus.targetMismatch => AgentLifecycleStatus.targetMismatch,
    AgentBootstrapStatus.unsupportedTarget => AgentLifecycleStatus.unsupportedTarget,
    AgentBootstrapStatus.checksumFailed => AgentLifecycleStatus.checksumFailed,
    AgentBootstrapStatus.trustFailed => AgentLifecycleStatus.trustFailed,
    AgentBootstrapStatus.replacementFailed => AgentLifecycleStatus.replacementFailed,
    AgentBootstrapStatus.installed => AgentLifecycleStatus.ready,
  }, message: result.message);

  static AgentLifecycleStatus _agentStatus(String status) => switch (status) {
    'network_failed' => AgentLifecycleStatus.networkFailed,
    'manifest_invalid' => AgentLifecycleStatus.manifestInvalid,
    'target_mismatch' => AgentLifecycleStatus.targetMismatch,
    'downgrade_rejected' => AgentLifecycleStatus.downgradeRejected,
    'unsupported_target' => AgentLifecycleStatus.unsupportedTarget,
    'trust_failed' => AgentLifecycleStatus.trustFailed,
    'checksum_failed' => AgentLifecycleStatus.checksumFailed,
    'rollback_completed' => AgentLifecycleStatus.rollbackCompleted,
    'start_failed' => AgentLifecycleStatus.startFailed,
    'auth_failed' => AgentLifecycleStatus.authFailed,
    _ => AgentLifecycleStatus.replacementFailed,
  };

  @override
  bool isServiceInstalled() {
    if (Platform.environment.containsKey('FLUTTER_TEST') && platformOverride == null) {
      return false;
    }
    if (_isWindows) {
      try {
        final result = Process.runSync('schtasks', [
          '/Query',
          '/TN',
          _windowsTaskName,
        ]);
        return result.exitCode == 0;
      } catch (_) {
        return false;
      }
    }
    final configPath = getServiceConfigPath();
    return File(configPath).existsSync();
  }

  String get _windowsTaskName {
    final instance = _serviceInstance();
    return instance.isEmpty ? 'SanadAgent' : 'SanadAgent-$instance';
  }

  @override
  bool get shouldAutoStart => isServiceInstalled();

  Future<ServiceRegistrationResult> registerService() async {
    try {
      final execPath = getExecutablePath();
      if (!File(execPath).existsSync()) {
        _logger.info(
          'Agent executable is not present yet; service registration is deferred.',
        );
        return const ServiceRegistrationResult(succeeded: true);
      }
      if (!await validateServiceInstallCompatibility()) {
        _logger.warning('Daemon service registration rejected: the installed agent lacks required service options.');
        return const ServiceRegistrationResult(
          succeeded: false,
          diagnostic: ServiceRegistrationResult.incompatibleExecutableDiagnostic,
        );
      }
      final result = await _runAgent(execPath, serviceInstallArguments);
      if (result.exitCode != 0) {
        final detail = sanitizeServiceRegistrationOutput(
          stderr: result.stderr.toString(),
          stdout: result.stdout.toString(),
        );
        _logger.warning(
          'Daemon service registration failed (exitCode=${result.exitCode}, hasDiagnostic=${detail != null})',
        );
        return ServiceRegistrationResult(
          succeeded: false,
          diagnostic: detail,
        );
      }
      _logger.info('Installed daemon service: exitCode=0');
      return const ServiceRegistrationResult(succeeded: true);
    } catch (e) {
      final detail = sanitizeServiceRegistrationText(e.toString());
      _logger.warning(
        'Failed to install service config (hasDiagnostic=${detail != null})',
      );
      return ServiceRegistrationResult(
        succeeded: false,
        diagnostic: detail,
      );
    }
  }

  @override
  Future<bool> install() async {
    final result = await registerService();
    return result.succeeded;
  }

  static String? sanitizeServiceRegistrationOutput({
    String? stderr,
    String? stdout,
  }) {
    final raw = (stderr != null && stderr.trim().isNotEmpty)
        ? stderr
        : (stdout != null && stdout.trim().isNotEmpty)
        ? stdout
        : null;
    if (raw == null) return null;
    return sanitizeServiceRegistrationText(raw);
  }

  static String? sanitizeServiceRegistrationText(String raw) {
    final noAnsi = raw.replaceAll(
      RegExp(r'\x1B\[[0-9;]*[a-zA-Z]|\x1B[@-Z\\-_]'),
      '',
    );
    final noControl = noAnsi.replaceAll(
      RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]'),
      ' ',
    );
    final lines = noControl.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    if (lines.isEmpty) return null;

    String candidate = lines.first;
    for (final line in lines) {
      if (line.toLowerCase().startsWith('service operation failed:')) {
        candidate = line;
        break;
      }
    }

    if (candidate.toLowerCase().startsWith('service operation failed:')) {
      candidate = candidate.substring(candidate.indexOf(':') + 1).trim();
    }

    if (RegExp(
      r'(#\d+\s+|dart:|package:|Unhandled exception:|Exception:|Traceback|at\s+[\w\.]+)',
      caseSensitive: false,
    ).hasMatch(candidate)) {
      return null;
    }
    if (RegExp(
      r'(token|bearer|password|secret|private[_-]?key)',
      caseSensitive: false,
    ).hasMatch(candidate)) {
      return null;
    }
    if (RegExp(
      r'(sudo\s|systemctl\s|rc-service\s|powershell|launchctl|install\s+-m|useradd\s|chown\s|chmod\s)',
      caseSensitive: false,
    ).hasMatch(candidate)) {
      return null;
    }
    if (candidate.startsWith('{') ||
        candidate.startsWith('[') ||
        candidate.startsWith('<') ||
        candidate.contains('```')) {
      return null;
    }

    candidate = candidate.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (candidate.isEmpty) return null;

    if (candidate.length > 120) {
      candidate = candidate.substring(0, 120).trim();
    }
    return candidate;
  }
}

enum _ReplacementActivity { active, finished, unknown }

class ServiceRegistrationResult {
  const ServiceRegistrationResult({
    required this.succeeded,
    this.diagnostic,
  });

  static const String incompatibleExecutableDiagnostic =
      'The installed agent does not support the required service options. Update the agent and try again.';

  static const String defaultFailureMessage =
      'The agent was downloaded but its background service could not be registered.';

  final bool succeeded;
  final String? diagnostic;

  String get failureMessage {
    final diag = diagnostic?.trim();
    if (diag != null && diag.isNotEmpty) {
      final base = defaultFailureMessage.endsWith('.')
          ? defaultFailureMessage.substring(0, defaultFailureMessage.length - 1)
          : defaultFailureMessage;
      final cleanDiag = diag.endsWith('.') ? diag.substring(0, diag.length - 1) : diag;
      return '$base: $cleanDiag.';
    }
    return defaultFailureMessage;
  }
}
