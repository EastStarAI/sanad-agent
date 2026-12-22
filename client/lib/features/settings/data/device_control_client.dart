import 'dart:async';

import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/domain/device_repository.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';

class DeviceUpdateCheckSnapshot {
  const DeviceUpdateCheckSnapshot({
    required this.status,
    required this.currentVersion,
    this.availableVersion,
    this.message,
    this.confirmationToken,
    this.manifestRevision,
    this.manifestFingerprint,
  });

  final String status;
  final String currentVersion;
  final String? availableVersion;
  final String? message;
  final String? confirmationToken;
  final String? manifestRevision;
  final String? manifestFingerprint;

  bool get updateAvailable => status == 'update_available';
  bool get sourceManaged => status == 'source_managed';
  bool get upToDate => status == 'up_to_date';

  factory DeviceUpdateCheckSnapshot.fromJson(Map<String, dynamic> json) {
    return DeviceUpdateCheckSnapshot(
      status: json['status']?.toString() ?? 'failed',
      currentVersion: json['current_version']?.toString() ?? '',
      availableVersion: json['available_version']?.toString(),
      message: json['message']?.toString(),
      confirmationToken: json['confirmation_token']?.toString(),
      manifestRevision: json['manifest_revision']?.toString(),
      manifestFingerprint: json['manifest_fingerprint']?.toString(),
    );
  }
}

/// Typed remote update/restart commands for one target device.
///
/// Presentation must not branch on local versus cloud transport, and must not
/// call [LocalDaemonController] for these Overview actions.
class DeviceControlClient {
  DeviceControlClient(
    this._commands, {
    required DeviceCapabilitiesStore capabilities,
  }) : _capabilities = capabilities;

  final DeviceCommandClient _commands;
  final DeviceCapabilitiesStore _capabilities;

  Future<DeviceUpdateCheckSnapshot> checkForUpdates(DeviceConfig device) async {
    final payload = await _commands.request(
      device: device,
      command: 'device.update.check',
      expectedEvent: 'device.update.check.result',
      timeout: const Duration(seconds: 30),
    );
    return DeviceUpdateCheckSnapshot.fromJson(payload);
  }

  Future<Map<String, dynamic>> applyUpdate(
    DeviceConfig device, {
    required DeviceUpdateCheckSnapshot check,
  }) async {
    final token = check.confirmationToken?.trim() ?? '';
    final target = check.availableVersion?.trim() ?? '';
    final revision = check.manifestRevision?.trim() ?? '';
    final fingerprint = check.manifestFingerprint?.trim() ?? '';
    if (token.isEmpty || target.isEmpty || revision.isEmpty || fingerprint.isEmpty) {
      throw StateError('Check for updates before applying an agent update.');
    }
    return _commands.request(
      device: device,
      command: 'device.update.apply',
      expectedEvent: 'device.update.apply.accepted',
      acceptedEvents: const {
        'device.update.apply.accepted',
        'device.update.result',
      },
      timeout: const Duration(minutes: 5),
      payload: {
        'target_version': target,
        'manifest_revision': revision,
        'manifest_fingerprint': fingerprint,
        'confirmation_token': token,
      },
    );
  }

  Future<Map<String, dynamic>> restartAgent(
    DeviceConfig device, {
    bool force = false,
  }) {
    return _commands.request(
      device: device,
      command: 'device.runtime.restart',
      expectedEvent: 'device.runtime.restart.accepted',
      timeout: const Duration(seconds: 90),
      payload: {if (force) 'force': true},
    );
  }

  /// Waits until [deviceId] goes offline and comes back online.
  ///
  /// When [expectedVersion] is set, the reconnected Agent must report that
  /// version. The reported value resolves from the first non-empty source:
  /// inventory `metadata.version`, then the cached capability `agent_version`
  /// that the online transition refreshes through [DeviceCapabilitiesStore].
  /// A reported mismatch keeps waiting. An Agent that reports no version at all
  /// (older Agents) completes only after the online-triggered capability
  /// refresh window settles ([capabilityRefreshTimeout]); the caller's explicit
  /// post-apply update check remains the version confirmation in that case.
  Future<DeviceConfig> waitForReconnect({
    required IDeviceRepository inventory,
    required String deviceId,
    String? expectedVersion,
    Duration timeout = const Duration(minutes: 2),
    Duration capabilityRefreshTimeout = DeviceCapabilitiesStore.requestTimeout,
  }) async {
    final expected = expectedVersion?.trim() ?? '';
    var sawOffline = false;
    final current = _match(inventory.agents, deviceId);
    if (current == null || !current.isOnline) sawOffline = true;

    final completer = Completer<DeviceConfig>();
    StreamSubscription<List<DeviceConfig>>? inventorySubscription;
    StreamSubscription<Map<String, Capability>>? capabilitySubscription;
    Timer? capabilityRefreshTimer;
    DeviceConfig? reconnected;

    void complete(DeviceConfig device) {
      if (!completer.isCompleted) completer.complete(device);
    }

    String? reportedVersion(DeviceConfig device) {
      final metadataVersion = device.metadata?['version']?.toString().trim();
      if (metadataVersion != null && metadataVersion.isNotEmpty) {
        return metadataVersion;
      }
      final capabilityVersion =
          _capabilities.getForAgent(device.id).agentVersion?.trim();
      if (capabilityVersion != null && capabilityVersion.isNotEmpty) {
        return capabilityVersion;
      }
      return null;
    }

    void evaluate(DeviceConfig device, {bool refreshSettled = false}) {
      if (expected.isEmpty) {
        complete(device);
        return;
      }
      final reported = reportedVersion(device);
      if (reported != null) {
        if (reported == expected) complete(device);
        return;
      }
      if (refreshSettled) {
        complete(device);
        return;
      }
      capabilityRefreshTimer ??= Timer(capabilityRefreshTimeout, () {
        final latest = reconnected;
        if (completer.isCompleted || latest == null) return;
        evaluate(latest, refreshSettled: true);
      });
    }

    inventorySubscription = inventory.onAgentsUpdate.listen((agents) {
      final device = _match(agents, deviceId);
      if (device == null) return;
      if (!device.isOnline) {
        sawOffline = true;
        reconnected = null;
        capabilityRefreshTimer?.cancel();
        capabilityRefreshTimer = null;
        return;
      }
      if (!sawOffline) return;
      reconnected = device;
      evaluate(device);
    });
    capabilitySubscription = _capabilities.onUpdate.listen((_) {
      final device = reconnected;
      if (device == null || completer.isCompleted) return;
      evaluate(device);
    });

    try {
      return await completer.future.timeout(timeout);
    } on TimeoutException {
      throw StateError(
        expected.isEmpty
            ? 'Timed out waiting for the device to come back online.'
            : 'Timed out waiting for version $expected to come online.',
      );
    } finally {
      capabilityRefreshTimer?.cancel();
      await inventorySubscription.cancel();
      await capabilitySubscription.cancel();
    }
  }

  DeviceConfig? _match(List<DeviceConfig> agents, String deviceId) {
    for (final agent in agents) {
      if (agent.representsDeviceId(deviceId)) return agent;
    }
    return null;
  }
}
