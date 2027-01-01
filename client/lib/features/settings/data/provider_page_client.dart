import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';

/// What one read of `provider.instances.list` answered.
class ProviderPageSnapshot {
  final List<ProviderInstanceDto> instances;
  final ProviderPageDto? page;

  const ProviderPageSnapshot({required this.instances, this.page});
}

/// Reads the Models and Providers answer without writing anything.
///
/// The page projection rides additively inside the existing
/// `provider.instances.list` result. An older Agent sends the same result
/// without `page`, which is reported as `page == null` so the page can render
/// the chat-only fallback from [ProviderPageSnapshot.instances].
class ProviderPageClient extends ChangeNotifier {
  ProviderPageClient(this._commands);

  /// Optional request flag that opts into the additive `page` projection.
  static const includePageField = 'include_page';

  final DeviceCommandClient _commands;

  /// The last answer read for a device in this run of the app, per device.
  /// A picker window opens on it at once and re-reads quietly behind the
  /// progress line; null until the first successful read for that device.
  final Map<String, ProviderPageSnapshot> _lastByDevice = {};
  final Map<String, Future<ProviderPageSnapshot>> _inFlight = {};
  final Map<String, int> _deviceEpoch = {};
  Set<String>? _liveDeviceIds;
  int _pickerSession = 0;

  /// Invalidates outstanding picker reads across account resets.
  int get pickerSession => _pickerSession;

  /// True while [deviceId] has not been dropped by the inventory boundary.
  bool isLive(String deviceId) => _liveDeviceIds?.contains(deviceId) ?? true;

  ProviderPageSnapshot? cachedSnapshotFor(DeviceConfig device) => _lastByDevice[device.id];

  /// Drops the kept answers of every device not in [liveDeviceIds], and all
  /// answers on [reset]. In-flight reads of dropped devices become fenced so
  /// their late answers neither refill this cache nor outlive the boundary.
  void retainDevices(Set<String> liveDeviceIds, {bool reset = false}) {
    if (reset) _pickerSession++;
    _liveDeviceIds = Set<String>.unmodifiable(liveDeviceIds);
    final droppedIds = <String>{
      ..._lastByDevice.keys.where((id) => reset || !liveDeviceIds.contains(id)),
      ..._inFlight.keys.where((id) => reset || !liveDeviceIds.contains(id)),
    };
    for (final id in droppedIds) {
      _lastByDevice.remove(id);
      _inFlight.remove(id)?.ignore();
      _deviceEpoch[id] = (_deviceEpoch[id] ?? 0) + 1;
    }
    notifyListeners();
  }

  Future<ProviderPageSnapshot> load(DeviceConfig device) {
    final inFlight = _inFlight[device.id];
    if (inFlight != null) return inFlight;
    final session = _pickerSession;
    final epoch = _deviceEpoch[device.id] ?? 0;
    final tracked = _loadOnce(device, session: session, epoch: epoch);
    _inFlight[device.id] = tracked;
    unawaited(
      tracked.then<void>((_) {
        if (identical(_inFlight[device.id], tracked)) {
          _inFlight.remove(device.id)?.ignore();
        }
      }, onError: (Object _, StackTrace __) {
        if (identical(_inFlight[device.id], tracked)) {
          _inFlight.remove(device.id)?.ignore();
        }
      }),
    );
    return tracked;
  }

  Future<ProviderPageSnapshot> _loadOnce(
    DeviceConfig device, {
    required int session,
    required int epoch,
  }) async {
    final payload = await _commands.request(
      device: device,
      command: 'provider.instances.list',
      expectedEvent: 'provider.instances.result',
      payload: const {includePageField: true},
    );
    final rawInstances = payload['instances'];
    final instances = rawInstances is List
        ? rawInstances
              .whereType<Map>()
              .map(
                (entry) => ProviderInstanceDto.fromJson(Map<String, dynamic>.from(entry)),
              )
              .toList(growable: false)
        : const <ProviderInstanceDto>[];
    final rawPage = payload['page'];
    final page = rawPage is Map ? ProviderPageDto.fromJson(Map<String, dynamic>.from(rawPage)) : null;
    final snapshot = ProviderPageSnapshot(instances: instances, page: page);
    if (_pickerSession == session &&
        (_deviceEpoch[device.id] ?? 0) == epoch &&
        isLive(device.id)) {
      _lastByDevice[device.id] = snapshot;
    }
    return snapshot;
  }
}
