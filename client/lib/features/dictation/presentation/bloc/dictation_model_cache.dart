import 'package:flutter/foundation.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';

/// Per-device dictation model answers remembered for this run of the app.
///
/// One owner shared with `DeviceCubit` (task 1436): the same retention and
/// logout boundary that drops read-aloud, settings and provider-page answers
/// also drops these and fences their late replies. Picker windows bind to one
/// device and one [pickerSession]; a retention change closes them instead of
/// letting another device's answers land in a window that no longer owns it.
class DictationModelCache extends ChangeNotifier {
  final Map<String, DictationModelStatus> _models = {};
  Set<String>? _liveDeviceIds;
  int _pickerSession = 0;

  /// Invalidates outstanding picker reads across account resets.
  int get pickerSession => _pickerSession;

  /// True while [deviceId] has not been dropped by the inventory boundary.
  /// Before the first retention update every device is considered live.
  bool isLive(String deviceId) => _liveDeviceIds?.contains(deviceId) ?? true;

  /// The live device ids from the last retention update, or null before the
  /// first one. `DictationCubit` diffs successive values to raise its
  /// per-device generations on removal and re-adding.
  Set<String>? get liveDeviceIds => _liveDeviceIds;

  /// The last status answer read for [deviceId] in this run, or null when
  /// nothing was ever read for that device.
  DictationModelStatus? modelFor(String deviceId) => _models[deviceId];

  /// Keeps [model] as [deviceId]'s answer; a departed device is never refilled.
  void remember(String deviceId, DictationModelStatus model) {
    if (!isLive(deviceId)) return;
    _models[deviceId] = model;
    notifyListeners();
  }

  /// Drops every device not in [liveDeviceIds], and all devices on [reset].
  void retainDevices(Set<String> liveDeviceIds, {bool reset = false}) {
    if (reset) _pickerSession++;
    final previous = _liveDeviceIds;
    _liveDeviceIds = Set<String>.unmodifiable(liveDeviceIds);
    final hadDropped =
        reset || previous == null || !setEquals(previous, _liveDeviceIds);
    if (reset) {
      _models.clear();
    } else {
      _models.removeWhere((id, _) => !liveDeviceIds.contains(id));
    }
    if (hadDropped || reset) notifyListeners();
  }
}
