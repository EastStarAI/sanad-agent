import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_client.dart';
import 'package:sanad_client/features/read_aloud/domain/read_aloud_catalogue.dart';

String _codeOf(Object error) => error is DeviceCommandException ? (error.code ?? 'failed') : 'failed';

/// Follows the daemon-owned Egyptian voice package install for one window:
/// the running install, its failure, and the actions that drive it
/// (download, cancel, delete). Progress ticks rebuild the row whatever
/// request started them, so a window opened mid-download keeps its bar;
/// the one terminal ending calls [onSettled] so the window re-reads its
/// catalogue. Silence from the Agent means an older Agent without the
/// package actions, which keeps its coming-soon row.
class ReadAloudPackageFollow {
  ReadAloudInstall? install;
  String? errorCode;
  bool oldAgent = false;
  bool busy = false;
  bool cancelling = false;

  DeviceConfig? _device;
  ReadAloudClient? _client;
  bool Function()? _isCurrent;
  VoidCallback? _onChanged;
  Future<void> Function()? _onSettled;
  StreamSubscription<Map<String, dynamic>>? _events;
  bool _settledHandled = false;
  bool _disposed = false;

  bool get _current => !_disposed && (_isCurrent?.call() ?? false);

  void _notify() {
    if (!_disposed) _onChanged?.call();
  }

  /// Starts following [device]'s package events, seeded with the install
  /// snapshot the cached catalogue already states, when there is one.
  void attach({
    required DeviceConfig device,
    required ReadAloudClient client,
    required bool Function() isCurrent,
    required VoidCallback onChanged,
    required Future<void> Function() onSettled,
    ReadAloudInstall? seed,
  }) {
    _device = device;
    _client = client;
    _isCurrent = isCurrent;
    _onChanged = onChanged;
    _onSettled = onSettled;
    install = seed;
    _listenIfLive();
  }

  /// Subscribes once the route is live, so a window opened offline still
  /// follows the install after its retry reconnects.
  void _listenIfLive() {
    if (_events != null || _client == null || _device == null) return;
    if (!_client!.isLive(_device!)) return;
    _events = _client!.deviceEvents(_device!).listen(_onEvent);
  }

  void dispose() {
    _disposed = true;
    unawaited(_events?.cancel());
    _events = null;
  }

  /// Keeps the followed install in step with a catalogue answer: the Agent
  /// states the live snapshot while an install runs, so its absence clears
  /// a snapshot left from a finished or failed install.
  void syncCatalogue(ReadAloudLocal? local) {
    _listenIfLive();
    if (local == null) return;
    install = local.install;
  }

  void _onEvent(Map<String, dynamic> event) {
    if (!_current) return;
    final device = _device!;
    final eventDevice = event['device_id'];
    if (eventDevice is String &&
        eventDevice.isNotEmpty &&
        eventDevice != device.id &&
        eventDevice != device.hardwareId &&
        eventDevice != device.accountDeviceId) {
      return;
    }
    final payload = event['payload'] is Map
        ? Map<String, dynamic>.from(event['payload'] as Map)
        : const <String, dynamic>{};
    switch (event['event']) {
      case 'read_aloud.package_progress':
        final tick = parseReadAloudInstall(payload);
        if (tick == null) return;
        install = tick;
        errorCode = null;
        _settledHandled = false;
        _notify();
      case 'read_aloud.package_status':
        if (payload['installing'] == true) {
          final tick = parseReadAloudInstall(payload['install']);
          if (tick != null) {
            install = tick;
            _notify();
          }
          return;
        }
        // The Agent answers every observing channel; settle once.
        if (_settledHandled) return;
        _settledHandled = true;
        install = null;
        errorCode = null;
        _notify();
        unawaited(_settle());
    }
  }

  Future<void> _settle() async {
    final settled = _onSettled;
    if (settled != null && _current) await settled();
  }

  bool get _inFlight => busy || _client == null || _device == null;

  /// Downloads the package; the Agent's first tick states the bar and its
  /// ending re-reads the catalogue through [onSettled].
  Future<void> download() async {
    if (_inFlight || !_current) return;
    busy = true;
    errorCode = null;
    _settledHandled = false;
    _notify();
    try {
      final status = await _client!.packageAction(_device!, 'install');
      if (!_current) return;
      if (status['installing'] == true) {
        install = parseReadAloudInstall(status['install']) ?? install;
        _notify();
      } else {
        _settledHandled = true;
        install = null;
        _notify();
        await _settle();
      }
    } on Object catch (error) {
      if (!_current) return;
      install = null;
      final code = _codeOf(error);
      if (code == 'timeout') {
        oldAgent = true;
      } else {
        errorCode = code;
      }
      _notify();
    } finally {
      busy = false;
      _notify();
    }
  }

  /// Cancels the running install; the partial stays for a later resume and
  /// the install's own ending settles the row.
  Future<void> cancel() async {
    if (cancelling || _client == null || _device == null || !_current) return;
    cancelling = true;
    _notify();
    try {
      final status = await _client!.packageAction(_device!, 'cancel');
      if (!_current) return;
      if (status['installing'] != true) {
        _settledHandled = true;
        install = null;
        _notify();
        await _settle();
      }
    } on Object {
      // The install itself still owns the row; its ending settles it.
    } finally {
      cancelling = false;
      _notify();
    }
  }

  /// Deletes the installed package. Returns the failure code for the
  /// window to pin, or null once the catalogue re-read is asked for.
  Future<String?> delete() async {
    if (_inFlight || !_current) return 'busy';
    busy = true;
    _notify();
    try {
      await _client!.packageAction(_device!, 'delete');
      if (!_current) return null;
      await _settle();
      return null;
    } on Object catch (error) {
      return _current ? _codeOf(error) : null;
    } finally {
      busy = false;
      _notify();
    }
  }
}
