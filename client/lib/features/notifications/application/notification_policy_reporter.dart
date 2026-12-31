import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/notifications/application/notification_seen_owner.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_presence.dart';

/// Sends the Client's additive notification reports to a policy-capable Agent.
///
/// It resolves the Agent for an item's session (or the currently used device),
/// checks the advertised capability, and never sends a report an older Agent
/// would not understand. Transport failures are logged and ignored: reporting
/// is advisory, never a path that blocks the display pipeline.
class NotificationPolicyReporter {
  NotificationPolicyReporter({
    required ConversationRepository conversations,
    required List<DeviceConfig> Function() readDevices,
    required String? Function() activeDeviceId,
    required Iterable<String> Function(String deviceId) sessionIdsForDevice,
    required DeviceConnectionCoordinator coordinator,
    required NotificationPresence Function() readPresence,
    required bool Function() isMounted,
    DeviceCapabilitiesStore? capabilities,
  }) : _conversations = conversations,
       _readDevices = readDevices,
       _activeDeviceId = activeDeviceId,
       _sessionIdsForDevice = sessionIdsForDevice,
       _coordinator = coordinator,
       _readPresence = readPresence,
       _isMounted = isMounted,
       _capabilities = capabilities {
    _changesSubscription = coordinator.changes.listen((_) => unawaited(_retryPendingSeen()));
    _capabilitiesSubscription = capabilities?.onUpdate.listen((_) => unawaited(_retryPendingSeen()));
  }

  static final Logger _logger = Logger('notifications.reporter');

  final ConversationRepository _conversations;
  final List<DeviceConfig> Function() _readDevices;
  final String? Function() _activeDeviceId;
  final Iterable<String> Function(String deviceId) _sessionIdsForDevice;
  final DeviceConnectionCoordinator _coordinator;
  final NotificationPresence Function() _readPresence;
  final bool Function() _isMounted;
  final DeviceCapabilitiesStore? _capabilities;
  StreamSubscription<void>? _changesSubscription;
  StreamSubscription<Map<String, Capability>>? _capabilitiesSubscription;
  final Map<String, NotificationSeenItem> _pendingSeen = {};
  bool _retrying = false;
  bool _disposed = false;

  /// The seen owner check used before retrying an unsent seen report. An item
  /// the user already left must not ring the Agent's state later.
  bool Function(NotificationSeenItem item)? isStillSeen;

  /// Called when a report is dropped because the user already left (or
  /// returned), so the seen owner can report again on the next transition.
  void Function(NotificationSeenItem item)? onSeenReportDropped;

  Future<void> reportItemSeen(NotificationSeenItem item, bool seen) async {
    if (!_isMounted() || _disposed) return;
    final requestId = item.requestId ?? '';
    if (requestId.isEmpty) return;
    if (!seen) _pendingSeen.remove(item.identity);
    final agent = _agentForSession(item.sessionId);
    if (agent == null) {
      if (seen) _queueSeen(item);
      return;
    }
    if (!_coordinator.isTransportReadyForAgent(agent)) {
      if (seen) _queueSeen(item);
      return;
    }
    final supported = await _capabilityFor(agent);
    if (!_isMounted() || _disposed) return;
    if (supported == null) {
      if (seen) _queueSeen(item);
      return;
    }
    if (!supported) return;
    if (!_coordinator.isTransportReadyForAgent(agent)) {
      if (seen) _queueSeen(item);
      return;
    }
    if (seen) _pendingSeen.remove(item.identity);
    await _sendSeen(agent, item, seen);
  }

  Future<void> _retryPendingSeen() async {
    if (_disposed || _retrying || _pendingSeen.isEmpty) return;
    _retrying = true;
    try {
      for (final entry in Map<String, NotificationSeenItem>.of(_pendingSeen).entries) {
        if (_disposed) return;
        final item = entry.value;
        final still = isStillSeen?.call(item);
        if (still != true) {
          _pendingSeen.remove(entry.key);
          onSeenReportDropped?.call(item);
          continue;
        }
        final agent = _agentForSession(item.sessionId);
        if (agent == null) continue;
        final supported = await _capabilityFor(agent);
        if (supported != true) {
          if (supported == false) _pendingSeen.remove(entry.key);
          continue;
        }
        if (!_coordinator.isTransportReadyForAgent(agent)) continue;
        _pendingSeen.remove(entry.key);
        await _sendSeen(agent, item, true);
      }
    } finally {
      _retrying = false;
    }
  }

  void _queueSeen(NotificationSeenItem item) {
    if (isStillSeen?.call(item) == false) {
      onSeenReportDropped?.call(item);
      return;
    }
    _pendingSeen[item.identity] = item;
  }

  bool _isStale(NotificationSeenItem item, bool seen) {
    final still = isStillSeen?.call(item);
    return still != null && still != seen;
  }

  Future<void> _sendSeen(DeviceConfig agent, NotificationSeenItem item, bool seen) async {
    final requestId = item.requestId ?? '';
    if (requestId.isEmpty) return;
    if (_isStale(item, seen)) {
      if (seen) _pendingSeen.remove(item.identity);
      onSeenReportDropped?.call(item);
      return;
    }
    try {
      await _conversations.reportNotificationItemSeen(
        agent,
        sessionId: item.sessionId,
        requestId: requestId,
        kind: item.kind.wire,
        eventId: item.eventId ?? '',
        seen: seen,
      );
    } catch (error) {
      _logger.fine('could not report notification item seen: $error');
      if (seen) _queueSeen(item);
    }
  }

  /// Returns true/false for a known capability, or null when the capability
  /// could not be learned yet so the report can be retried when it arrives.
  Future<bool?> _capabilityFor(DeviceConfig agent) async {
    final store = _capabilities;
    if (store == null) return false;
    if (store.capabilitiesByAgentId.containsKey(agent.id)) {
      return store.getForAgent(agent.id).supportsNotificationPolicy;
    }
    try {
      final fresh = await store.ensureFreshForAgent(agent);
      if (fresh.supportsNotificationPolicy) return true;
    } catch (_) {
      return null;
    }
    // No cached entry after the fetch means the capability answer never
    // arrived; keep the report pending until the store publishes one.
    return store.capabilitiesByAgentId.containsKey(agent.id) ? false : null;
  }

  void dispose() {
    _disposed = true;
    unawaited(_changesSubscription?.cancel());
    unawaited(_capabilitiesSubscription?.cancel());
    _pendingSeen.clear();
  }

  Future<void> reportDeviceUsed({
    String? deviceId,
    bool announceOnly = false,
  }) async {
    if (!_isMounted()) return;
    final agent = deviceId != null && deviceId.isNotEmpty
        ? _agentById(deviceId)
        : _agentForUsage();
    if (agent == null) return;
    if (!await _supportsNotificationPolicy(agent)) return;
    if (!_isMounted()) return;
    if (!_coordinator.isTransportReadyForAgent(agent)) return;
    try {
      await _conversations.reportNotificationDeviceUsed(
        agent,
        announceOnly: announceOnly,
      );
    } catch (error) {
      _logger.fine('could not report notification device used: $error');
    }
  }

  Future<void> reportVisibilityAnswer(
    String queryId,
    String sessionId,
    String kind,
    String? requestId,
    String? eventId,
    bool seen,
  ) async {
    if (!_isMounted()) return;
    final agent = _agentForSession(sessionId);
    if (agent == null) return;
    if (!await _supportsNotificationPolicy(agent)) return;
    if (!_isMounted()) return;
    if (!_coordinator.isTransportReadyForAgent(agent)) return;
    try {
      await _conversations.reportNotificationVisibilityAnswer(
        agent,
        queryId: queryId,
        sessionId: sessionId,
        requestId: requestId,
        kind: kind,
        eventId: eventId,
        seen: seen,
      );
    } catch (error) {
      _logger.fine('could not report notification visibility answer: $error');
    }
  }

  Future<bool> _supportsNotificationPolicy(DeviceConfig agent) async {
    final store = _capabilities;
    if (store == null) return false;
    if (store.getForAgent(agent.id).supportsNotificationPolicy) return true;
    try {
      final fresh = await store.ensureFreshForAgent(agent);
      return fresh.supportsNotificationPolicy;
    } catch (_) {
      return false;
    }
  }

  DeviceConfig? _agentForSession(String sessionId) {
    final devices = _readDevices();
    for (final device in devices) {
      if (_sessionIdsForDevice(device.id).contains(sessionId)) {
        return device;
      }
    }
    final activeId = _activeDeviceId();
    for (final device in devices) {
      if (device.id == activeId) return device;
    }
    return null;
  }

  DeviceConfig? _agentById(String id) {
    for (final device in _readDevices()) {
      if (device.id == id || device.representsDeviceId(id)) return device;
    }
    return null;
  }

  DeviceConfig? _agentForUsage() {
    final presence = _readPresence();
    final sessionId = presence.sessionId;
    if (sessionId != null && sessionId.isNotEmpty) {
      final bySession = _agentForSession(sessionId);
      if (bySession != null) return bySession;
    }
    final deviceId = presence.deviceId;
    if (deviceId != null && deviceId.isNotEmpty) {
      for (final device in _readDevices()) {
        if (device.id == deviceId || device.representsDeviceId(deviceId)) {
          return device;
        }
      }
    }
    final activeId = _activeDeviceId();
    for (final device in _readDevices()) {
      if (device.id == activeId) return device;
    }
    return null;
  }
}
