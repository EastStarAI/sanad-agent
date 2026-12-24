import 'dart:async';

import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';

/// Resolves one ask against its own origin device's authoritative state.
///
/// A notification decision can start the app, so the ask it answers may not
/// have been replayed yet. This authority waits, bounded, for that device's
/// complete pending-ask snapshot and reports what it proved:
///
/// - the snapshot holds the request: [PendingAskResolution.matching];
/// - the snapshot is complete and does not hold it:
///   [PendingAskResolution.provenResolved];
/// - no snapshot arrived within [bound], or the device cannot be asked right
///   now (offline or unknown): [PendingAskResolution.unknown];
/// - the account or the origin device changed while waiting:
///   [PendingAskResolution.dropped].
///
/// Absence alone is never proof: only a complete snapshot decides, and an
/// incomplete or missing one stays unknown.
class PendingAskAuthority {
  PendingAskAuthority({
    required DeviceConfig? Function(String deviceId) readDevice,
    required bool Function(DeviceConfig device) isDeviceConnected,
    required Map<String, SessionAttentionState> Function(DeviceConfig device) readAttention,
    required Stream<Map<String, SessionAttentionState>> Function(DeviceConfig device) watchAttention,
    required String? Function() readAccountKey,
    this.bound = const Duration(seconds: 4),
  })  : _readDevice = readDevice,
        _isDeviceConnected = isDeviceConnected,
        _readAttention = readAttention,
        _watchAttention = watchAttention,
        _readAccountKey = readAccountKey;

  /// How long a cold-start decision may wait for authoritative state.
  ///
  /// Long enough to cover a cold start's first history hydration, short enough
  /// that the serial interaction lane is not held indefinitely.
  final Duration bound;

  final DeviceConfig? Function(String deviceId) _readDevice;
  final bool Function(DeviceConfig device) _isDeviceConnected;
  final Map<String, SessionAttentionState> Function(DeviceConfig device) _readAttention;
  final Stream<Map<String, SessionAttentionState>> Function(DeviceConfig device) _watchAttention;
  final String? Function() _readAccountKey;

  Future<PendingAskResolution> awaitAsk(
    String sessionId, {
    String? deviceId,
    String? requestId,
  }) async {
    final identity = deviceId ?? '';
    final device = _readDevice(identity);
    // No origin, no authority: the caller decides from what it already knows.
    if (device == null || !_isDeviceConnected(device)) {
      return PendingAskResolution.unknown;
    }
    final accountKey = _readAccountKey();
    final completer = Completer<PendingAskResolution>();
    void evaluate(Map<String, SessionAttentionState> attention) {
      if (completer.isCompleted) return;
      final state = attention[sessionId];
      if (state == null || !state.pendingStateKnown) return;
      completer.complete(
        state.pendingSuspendedRequests.any((request) => request.requestId == requestId)
            ? PendingAskResolution.matching
            : PendingAskResolution.provenResolved,
      );
    }

    final subscription = _watchAttention(device).listen(evaluate);
    evaluate(_readAttention(device));
    final resolution = await completer.future.timeout(
      bound,
      onTimeout: () => PendingAskResolution.unknown,
    );
    await subscription.cancel();
    if (_readAccountKey() != accountKey || _readDevice(identity) == null) {
      return PendingAskResolution.dropped;
    }
    return resolution;
  }
}
