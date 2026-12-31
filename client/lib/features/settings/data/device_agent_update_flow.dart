import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sanad_client/features/devices/domain/device_repository.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/settings/data/device_control_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

enum DeviceAgentUpdatePhase { checking, applying }

/// Outcome of one shared agent-update run (see [DeviceAgentUpdateFlow.update]).
/// Carries its [deviceId] so a caller can never mistake another device's
/// result for its own.
class DeviceAgentUpdateOutcome {
  const DeviceAgentUpdateOutcome({this.deviceId, this.check, this.appliedVersion});

  /// The device this run belonged to.
  final String? deviceId;

  /// The check snapshot this run based its decision on, when one was reached.
  final DeviceUpdateCheckSnapshot? check;

  /// The version applied and reconnected to, when the update completed.
  final String? appliedVersion;
}

/// The one agent-update flow shared by the device overview page and the
/// sidebar old-version notice: check, confirmation dialog, apply, wait for
/// reconnect. Nothing is updated before the dialog is confirmed.
///
/// This flow owns the run state per device and announces changes: different
/// devices may update at the same time, one run per device (a second caller
/// for the same device joins the active run). Widgets only listen
/// ([isRunningFor], [phaseFor], [lastOutcomeFor]) and keep no busy flag of
/// their own, so a surface mounted mid-run reflects the run and clears when
/// it ends. A check that answers `source_managed` is remembered per device
/// so surfaces that can only learn it this way stop offering updates for
/// that device.
class DeviceAgentUpdateFlow extends ChangeNotifier {
  DeviceAgentUpdateFlow(this._runtimeClient);

  final DeviceControlClient _runtimeClient;

  final _runs = <String, Completer<DeviceAgentUpdateOutcome>>{};
  final _runTokens = <String, Object>{};
  final _phases = <String, DeviceAgentUpdatePhase>{};
  final _lastOutcomes = <String, DeviceAgentUpdateOutcome>{};
  final _sourceManagedDeviceIds = <String>{};

  bool isRunningFor(String deviceId) => _runs.containsKey(deviceId);

  DeviceAgentUpdatePhase? phaseFor(String deviceId) => _phases[deviceId];

  /// The most recent finished outcome for [deviceId], kept so a surface
  /// mounted after the run still shows its result. Cleared when a new run
  /// for the device starts.
  DeviceAgentUpdateOutcome? lastOutcomeFor(String deviceId) => _lastOutcomes[deviceId];

  bool isSourceManagedDevice(String deviceId) => _sourceManagedDeviceIds.contains(deviceId);

  /// Checks for an agent update without applying one. Propagates failures to
  /// the caller (the overview page owns its status line for this action).
  Future<DeviceUpdateCheckSnapshot> check(DeviceConfig device) async {
    final result = await _runtimeClient.checkForUpdates(device);
    if (result.sourceManaged) _rememberSourceManaged(device.id);
    return result;
  }

  /// Runs check → confirm → apply → wait-for-reconnect for [device].
  ///
  /// [knownCheck] reuses a fresh `update_available` snapshot the caller
  /// already has (the overview page's cached check).
  Future<DeviceAgentUpdateOutcome> update({
    required BuildContext context,
    required DeviceConfig device,
    required IDeviceRepository inventory,
    DeviceUpdateCheckSnapshot? knownCheck,
  }) async {
    final existing = _runs[device.id];
    if (existing != null) return existing.future;
    _lastOutcomes.remove(device.id);
    return await _runTracked(context: context, device: device, inventory: inventory, knownCheck: knownCheck);
  }

  Future<DeviceAgentUpdateOutcome> _runTracked({
    required BuildContext context,
    required DeviceConfig device,
    required IDeviceRepository inventory,
    DeviceUpdateCheckSnapshot? knownCheck,
  }) async {
    final token = Object();
    final completer = Completer<DeviceAgentUpdateOutcome>();
    _runs[device.id] = completer;
    _runTokens[device.id] = token;
    notifyListeners();
    unawaited(
      _executeRun(
        context: context,
        device: device,
        inventory: inventory,
        knownCheck: knownCheck,
        completer: completer,
        token: token,
      ),
    );
    return await completer.future;
  }

  Future<void> _executeRun({
    required BuildContext context,
    required DeviceConfig device,
    required IDeviceRepository inventory,
    DeviceUpdateCheckSnapshot? knownCheck,
    required Completer<DeviceAgentUpdateOutcome> completer,
    required Object token,
  }) async {
    try {
      final outcome = await _run(context: context, device: device, inventory: inventory, knownCheck: knownCheck);
      _lastOutcomes[device.id] = outcome;
      completer.complete(outcome);
    } catch (error, stackTrace) {
      completer.completeError(error, stackTrace);
    } finally {
      if (identical(_runTokens[device.id], token)) {
        _runs.remove(device.id);
        _runTokens.remove(device.id);
        _phases.remove(device.id);
        notifyListeners();
      }
    }
  }

  void _rememberSourceManaged(String deviceId) {
    if (_sourceManagedDeviceIds.add(deviceId)) notifyListeners();
  }

  void _setPhase(String deviceId, DeviceAgentUpdatePhase phase) {
    _phases[deviceId] = phase;
    notifyListeners();
  }

  void _showError(BuildContext context, DeviceConfig device, String message) {
    if (context.mounted) ToastUtils.showError(context, '${device.name}: $message');
  }

  Future<DeviceAgentUpdateOutcome> _run({
    required BuildContext context,
    required DeviceConfig device,
    required IDeviceRepository inventory,
    DeviceUpdateCheckSnapshot? knownCheck,
  }) async {
    DeviceAgentUpdateOutcome outcome({DeviceUpdateCheckSnapshot? check, String? appliedVersion}) =>
        DeviceAgentUpdateOutcome(deviceId: device.id, check: check, appliedVersion: appliedVersion);

    var snapshot = knownCheck;
    if (snapshot == null || !snapshot.updateAvailable) {
      _setPhase(device.id, DeviceAgentUpdatePhase.checking);
      try {
        snapshot = await this.check(device);
      } catch (error) {
        _showError(context, device, error.toString());
        return outcome();
      }
    }
    final check = snapshot;
    if (check.sourceManaged) {
      _rememberSourceManaged(device.id);
      if (context.mounted) {
        ToastUtils.showError(
          context,
          check.message ?? AppLocalizations.of(context)!.sourceManagedAgent,
        );
      }
      return outcome(check: check);
    }
    if (!check.updateAvailable) {
      if (context.mounted) {
        ToastUtils.showSuccess(
          context,
          check.message ?? AppLocalizations.of(context)!.deviceUpdateAlreadyLatest,
        );
      }
      return outcome(check: check);
    }
    if (!context.mounted) return outcome(check: check);
    // The dialog lives on the root navigator, so a surface that unmounts
    // while it is open (drawer closed) cannot strand a confirmed update.
    final dialogContext = Navigator.of(context).context;
    final l10n = AppLocalizations.of(dialogContext)!;
    final confirmed = await showDialog<bool>(
      context: dialogContext,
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
    if (confirmed != true || !dialogContext.mounted) return outcome(check: check);

    _setPhase(device.id, DeviceAgentUpdatePhase.applying);
    try {
      await _runtimeClient.applyUpdate(device, check: check);
      await _runtimeClient.waitForReconnect(
        inventory: inventory,
        deviceId: device.id,
        expectedVersion: check.availableVersion,
      );
      if (context.mounted) {
        ToastUtils.showSuccess(context, 'Agent on ${device.name} updated to ${check.availableVersion}.');
      }
      return outcome(check: check, appliedVersion: check.availableVersion);
    } catch (error) {
      _showError(context, device, error.toString());
      return outcome(check: check);
    }
  }
}
