import 'package:flutter/foundation.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_model_cache.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';

/// The opener-owned lifetime of one transcription picker window.
///
/// Closing the session closes the open window and any confirmation under it;
/// a closed session can never grant a first-use continuation.
class TranscriptionPickerSession {
  TranscriptionPickerSession({this.isStillCurrent});

  /// Optional extra ownership check, such as the inspected device and scope.
  final bool Function()? isStillCurrent;

  bool _closed = false;
  final List<VoidCallback> _listeners = [];

  bool get isClosed => _closed;

  /// True while this session was not explicitly closed and its owner still
  /// considers the bound device/account current.
  bool get isCurrent => !_closed && (isStillCurrent?.call() ?? true);

  void addListener(VoidCallback listener) => _listeners.add(listener);

  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  void close() {
    if (_closed) return;
    _closed = true;
    for (final listener in List<VoidCallback>.of(_listeners)) {
      listener();
    }
    _listeners.clear();
  }
}

/// Binds one open window to the device and account it was opened for.
///
/// The per-device picker cache boundary (task 1436: `DeviceCubit` dropping
/// departed devices and resetting on sign-out) and the provider-page cache are
/// the only owners of remembered answers. This object watches both and calls
/// [onClosed] once when the bound device leaves or the account session resets.
class TranscriptionPickerOwnership {
  TranscriptionPickerOwnership({
    required this.device,
    required TranscriptionPickerSession session,
    required DictationCubit cubit,
    ProviderPageClient? pageClient,
  }) : _session = session,
       _cache = cubit.modelCache,
       _pageClient = pageClient,
       _cacheSession = cubit.modelCache.pickerSession,
       _pageSession = pageClient?.pickerSession;

  final DeviceConfig device;
  final TranscriptionPickerSession _session;
  final DictationModelCache _cache;
  final ProviderPageClient? _pageClient;
  final int _cacheSession;
  final int? _pageSession;

  bool _closed = false;
  bool _listening = false;
  VoidCallback? onClosed;

  bool get isActive =>
      !_closed &&
      _session.isCurrent &&
      _cache.pickerSession == _cacheSession &&
      _cache.isLive(device.id) &&
      (_pageClient == null || _pageClient.pickerSession == _pageSession);

  void bind() {
    if (_listening) return;
    _listening = true;
    _session.addListener(_check);
    _cache.addListener(_check);
    _pageClient?.addListener(_check);
  }

  /// Returns false and triggers [onClosed] when this window lost ownership.
  bool ensureActive() {
    if (isActive) return true;
    _close();
    return false;
  }

  /// Closes the window explicitly (a device change or disposal of its owner).
  void invalidate() => _close();

  void _check() {
    if (_closed) return;
    if (!_session.isCurrent ||
        _cache.pickerSession != _cacheSession ||
        !_cache.isLive(device.id) ||
        (_pageClient != null && _pageClient.pickerSession != _pageSession)) {
      _close();
    }
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    onClosed?.call();
  }

  void dispose() {
    if (_listening) {
      _listening = false;
      _session.removeListener(_check);
      _cache.removeListener(_check);
      _pageClient?.removeListener(_check);
    }
    onClosed = null;
  }
}
