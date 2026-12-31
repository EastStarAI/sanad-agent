import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sanad_client/features/devices/domain/device_repository.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/settings/data/device_control_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

enum DeviceAgentUpdatePhase { checking, applying }

/// Outcome of one shared agent-update run (see [DeviceAgentUpdateFlow.update]).
class DeviceAgentUpdateOutcome {
  const DeviceAgentUpdateOutcome({this.check, this.appliedVersion});

  /// The check snapshot this run based its decision on, when one was reached.
  final DeviceUpdateCheckSnapshot? check;

  /// The version applied and reconnected to, when the update completed.
  final String? appliedVersion;
}

/// The one agent-update flow shared by the device overview page and the
/// sidebar old-version notice: check, confirmation dialog, apply, wait for
/// reconnect. Nothing is updated before the dialog is confirmed.
///
/// One run at a time across both surfaces: a second caller joins the active
/// run instead of starting another, whichever device it names. A check that
/// answers `source_managed` is remembered per device so surfaces that can
/// only learn it this way stop offering updates for that device.
class DeviceAgentUpdateFlow {
  DeviceAgentUpdateFlow(this._runtimeClient);

  final DeviceControlClient _runtimeClient;

  static Future<DeviceAgentUpdateOutcome>? _activeRun;
  static String? _activeDeviceId;
  static final Set<String> _sourceManagedDeviceIds = {};

  static bool isRunningFor(String deviceId) => _activeRun != null && _activeDeviceId == deviceId;

  static bool isSourceManagedDevice(String deviceId) => _sourceManagedDeviceIds.contains(deviceId);

  /// Checks for an agent update without applying one. Propagates failures to
  /// the caller (the overview page owns its status line for this action).
  Future<DeviceUpdateCheckSnapshot> check(DeviceConfig device) async {
    final result = await _runtimeClient.checkForUpdates(device);
    if (result.sourceManaged) _sourceManagedDeviceIds.add(device.id);
    return result;
  }

  /// Runs check → confirm → apply → wait-for-reconnect for [device].
  ///
  /// [knownCheck] reuses a fresh `update_available` snapshot the caller
  /// already has (the overview page's cached check). [onPhase] reports the
  /// checking/applying transitions so callers can show their own busy state
  /// for the device they are currently presenting.
  Future<DeviceAgentUpdateOutcome> update({
    required BuildContext context,
    required DeviceConfig device,
    required IDeviceRepository inventory,
    DeviceUpdateCheckSnapshot? knownCheck,
    void Function(DeviceAgentUpdatePhase phase)? onPhase,
  }) {
    final active = _activeRun;
    if (active != null) return active;
    late final Future<DeviceAgentUpdateOutcome> tracked;
    tracked =
        _update(
          context: context,
          device: device,
          inventory: inventory,
          knownCheck: knownCheck,
          onPhase: onPhase,
        ).whenComplete(() {
          if (identical(_activeRun, tracked)) {
            _activeRun = null;
            _activeDeviceId = null;
          }
        });
    _activeRun = tracked;
    _activeDeviceId = device.id;
    return tracked;
  }

  Future<DeviceAgentUpdateOutcome> _update({
    required BuildContext context,
    required DeviceConfig device,
    required IDeviceRepository inventory,
    DeviceUpdateCheckSnapshot? knownCheck,
    void Function(DeviceAgentUpdatePhase phase)? onPhase,
  }) async {
    var snapshot = knownCheck;
    if (snapshot == null || !snapshot.updateAvailable) {
      onPhase?.call(DeviceAgentUpdatePhase.checking);
      try {
        snapshot = await this.check(device);
      } catch (error) {
        if (context.mounted) ToastUtils.showError(context, error.toString());
        return const DeviceAgentUpdateOutcome();
      }
    }
    final check = snapshot;
    if (check.sourceManaged) {
      _sourceManagedDeviceIds.add(device.id);
      if (context.mounted) {
        ToastUtils.showError(
          context,
          check.message ?? AppLocalizations.of(context)!.sourceManagedAgent,
        );
      }
      return DeviceAgentUpdateOutcome(check: check);
    }
    if (!check.updateAvailable) {
      if (context.mounted) {
        ToastUtils.showSuccess(
          context,
          check.message ?? AppLocalizations.of(context)!.deviceUpdateAlreadyLatest,
        );
      }
      return DeviceAgentUpdateOutcome(check: check);
    }
    if (!context.mounted) return DeviceAgentUpdateOutcome(check: check);
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.deviceUpdateTitle),
        content: Text(l10n.deviceUpdateBody(check.availableVersion ?? '', device.name)),
        actions: [
          TextButton(
            key: const Key('dialog_cancel_update_button'),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const Key('dialog_confirm_update_button'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.update),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return DeviceAgentUpdateOutcome(check: check);

    onPhase?.call(DeviceAgentUpdatePhase.applying);
    try {
      await _runtimeClient.applyUpdate(device, check: check);
      await _runtimeClient.waitForReconnect(
        inventory: inventory,
        deviceId: device.id,
        expectedVersion: check.availableVersion,
      );
      if (context.mounted) {
        ToastUtils.showSuccess(context, 'Agent updated to ${check.availableVersion}.');
      }
      return DeviceAgentUpdateOutcome(check: check, appliedVersion: check.availableVersion);
    } catch (error) {
      if (context.mounted) ToastUtils.showError(context, error.toString());
      return DeviceAgentUpdateOutcome(check: check);
    }
  }
}
