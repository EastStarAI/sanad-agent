import 'package:sanad_client/core/config/app_config.dart';

enum AgentLifecycleStatus {
  ready,
  upToDate,
  sourceManaged,

  /// An installed agent newer than this client was kept and is running.
  newerAgentInUse,
  networkFailed,

  /// The release chain could not be verified, so nothing was downloaded.
  ///
  /// The transport reached the release host and its certificate was refused.
  /// Callers render a cause-and-remedy message for this outcome instead of a
  /// retry prompt, because retrying cannot change a machine's trust set.
  tlsTrustFailed,
  manifestInvalid,
  targetMismatch,
  downgradeRejected,
  unsupportedTarget,
  trustFailed,
  checksumFailed,
  replacementFailed,
  rollbackCompleted,
  serviceRegistrationFailed,
  startFailed,
  healthFailed,
  versionFailed,
  authFailed,
}

class AgentLifecycleResult {
  const AgentLifecycleResult(
    this.status, {
    this.message,
    this.agentVersion,
    this.updateAttempted = false,
  });

  final AgentLifecycleStatus status;
  final String? message;

  /// The agent version in use when it differs from the client's target.
  final String? agentVersion;

  /// Whether an update actually began before this outcome.
  ///
  /// Set by the caller from the controller's `onUpdateStarted` signal, so an
  /// up-to-date, newer, source-managed, or first-install answer — and a
  /// request refused before updating began — never reads as a failed update.
  final bool updateAttempted;

  /// An update began, failed, and the previous agent is still running.
  bool get isFailedUpdate => !isSuccess && updateAttempted && agentVersion != null && agentVersion!.isNotEmpty;

  bool get isSuccess => switch (status) {
    AgentLifecycleStatus.ready ||
    AgentLifecycleStatus.upToDate ||
    AgentLifecycleStatus.sourceManaged ||
    AgentLifecycleStatus.newerAgentInUse => true,
    _ => false,
  };

  String get actionableMessage =>
      message ??
      switch (status) {
        AgentLifecycleStatus.networkFailed =>
          'Could not reach the official release service. Try again when the network is available.',
        AgentLifecycleStatus.tlsTrustFailed =>
          'The secure connection to the release service could not be verified on this computer.',
        AgentLifecycleStatus.manifestInvalid => 'The official release metadata is invalid. Try again later.',
        AgentLifecycleStatus.targetMismatch => 'The available agent does not match this Sanad Client version.',
        AgentLifecycleStatus.newerAgentInUse =>
          'A newer installed agent was kept and is in use. Update the client when convenient.',
        AgentLifecycleStatus.downgradeRejected =>
          'The installed agent is newer than this client. Update the client or use recovery.',
        AgentLifecycleStatus.unsupportedTarget => 'No compatible agent is published for this computer.',
        AgentLifecycleStatus.trustFailed => 'The downloaded agent did not pass platform trust verification.',
        AgentLifecycleStatus.checksumFailed => 'The downloaded agent was incomplete or corrupted. Try again.',
        AgentLifecycleStatus.replacementFailed =>
          'The verified agent could not replace the installed copy; the previous copy was kept.',
        AgentLifecycleStatus.rollbackCompleted => 'The update failed and the previous agent was restored.',
        AgentLifecycleStatus.serviceRegistrationFailed =>
          'The agent was downloaded but its background service could not be registered.',
        AgentLifecycleStatus.startFailed => 'The agent service could not be started.',
        AgentLifecycleStatus.healthFailed => 'The agent did not become healthy before the timeout.',
        AgentLifecycleStatus.versionFailed => 'The agent started, but it did not report the required version.',
        AgentLifecycleStatus.authFailed => 'The local agent rejected the client credential.',
        _ => 'The agent is ready.',
      };
}

abstract class LocalDaemonController {
  static const int defaultPort = 58085;
  static const String defaultHost = '127.0.0.1';
  static const Duration restartSafetyTimeout = Duration(minutes: 1);
  static const Duration restartRequestTimeout = Duration(seconds: 65);
  static String get defaultUrl => AppConfig.localGatewayUrl;

  Future<bool> isDaemonRunning();
  Future<Map<String, dynamic>?> getDaemonHealth();
  Future<String?> getDaemonVersion();
  Future<bool> startDaemon();
  Future<bool> stopDaemon();
  Future<bool> restartDaemon();

  /// Delays between health probes while a restarted Agent comes back.
  ///
  /// The first probe waits past the old process's exit, because it answers
  /// `/health` for a moment after accepting the restart. The rest give the
  /// replacement time to open its gateway. The schedule is bounded so a failed
  /// start is reported instead of waited on forever.
  static const List<Duration> defaultRestartProbeDelays = [
    Duration(milliseconds: 1500),
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 3),
    Duration(seconds: 3),
    Duration(seconds: 3),
    Duration(seconds: 3),
  ];

  /// Delays between health probes while a requested update waits for the
  /// target version to answer. The first probe runs immediately.
  static const List<Duration> defaultTargetVersionProbeDelays = [
    Duration(milliseconds: 550),
    Duration(milliseconds: 800),
    Duration(milliseconds: 1050),
    Duration(milliseconds: 1300),
    Duration(milliseconds: 1550),
    Duration(milliseconds: 1800),
    Duration(milliseconds: 2050),
    Duration(milliseconds: 2300),
    Duration(milliseconds: 2300),
    Duration(milliseconds: 2300),
    Duration(milliseconds: 2300),
    Duration(milliseconds: 2300),
    Duration(milliseconds: 2300),
    Duration(milliseconds: 2300),
  ];

  /// Elapsed time Windows waits out a legacy replacement script's 120 s swap
  /// loop, measured from the start of the whole recovery.
  static const Duration defaultLegacyWindowsSwapDeadline = Duration(seconds: 125);

  /// Delay between probes during the elapsed Windows legacy wait.
  static const Duration defaultLegacyWindowsSwapPollInterval = Duration(seconds: 5);

  /// Updates (or installs) the agent at [targetVersion].
  ///
  /// [onUpdateStarted] fires once when an update really begins: a running
  /// older agent is asked to replace itself, or an older installed
  /// executable is about to be replaced. It never fires for an up-to-date,
  /// newer, source-managed, or first-install answer.
  Future<AgentLifecycleResult> updateDaemon({
    required String targetVersion,
    void Function(double progress)? onProgress,
    void Function()? onUpdateStarted,
  }) async => const AgentLifecycleResult(
    AgentLifecycleStatus.sourceManaged,
    message: 'Source agent updates remain developer-managed.',
  );

  bool isServiceInstalled();
  bool get shouldAutoStart;
  Future<bool> install();

  /// Whether [updateDaemon] owns the complete lifecycle of a stopped agent:
  /// inspecting the installed executable, replacing an outdated or
  /// incompatible one, registering the service, and starting it.
  ///
  /// When false, callers start the registered service before asking for an
  /// update, which keeps source-managed agents under developer control.
  bool get ownsStoppedAgentLifecycle => false;
}

/// Bounded recovery wait shared by the daemon controllers.
extension LocalDaemonRecovery on LocalDaemonController {
  /// Waits for a restarted Agent to answer health again.
  ///
  /// [delays] bounds the wait: one health probe per entry. The default first
  /// probe waits past the old process's exit, because it answers `/health` for
  /// a moment after accepting the restart.
  Future<bool> waitForDaemonRecovery({
    List<Duration> delays = LocalDaemonController.defaultRestartProbeDelays,
  }) async {
    for (final delay in delays) {
      await Future<void>.delayed(delay);
      if (await isDaemonRunning()) return true;
    }
    return false;
  }
}
