import 'package:logging/logging.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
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
       _capabilities = capabilities;

  static final Logger _logger = Logger('notifications.reporter');

  final ConversationRepository _conversations;
  final List<DeviceConfig> Function() _readDevices;
  final String? Function() _activeDeviceId;
  final Iterable<String> Function(String deviceId) _sessionIdsForDevice;
  final DeviceConnectionCoordinator _coordinator;
  final NotificationPresence Function() _readPresence;
  final bool Function() _isMounted;
  final DeviceCapabilitiesStore? _capabilities;

  Future<void> reportItemSeen(NotificationSeenItem item, bool seen) async {
    if (!_isMounted()) return;
    final requestId = item.requestId ?? '';
    if (requestId.isEmpty) return;
    final agent = _agentForSession(item.sessionId);
    if (agent == null) return;
    if (!await _supportsNotificationPolicy(agent)) return;
    if (!_isMounted()) return;
    if (!_coordinator.isTransportReadyForAgent(agent)) return;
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
    }
  }

  Future<void> reportDeviceUsed() async {
    if (!_isMounted()) return;
    final agent = _agentForUsage();
    if (agent == null) return;
    if (!await _supportsNotificationPolicy(agent)) return;
    if (!_isMounted()) return;
    if (!_coordinator.isTransportReadyForAgent(agent)) return;
    try {
      await _conversations.reportNotificationDeviceUsed(agent);
    } catch (error) {
      _logger.fine('could not report notification device used: $error');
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
