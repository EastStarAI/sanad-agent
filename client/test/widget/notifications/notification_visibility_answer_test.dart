import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
import 'package:sanad_client/features/notifications/application/notification_presence_store.dart';
import 'package:sanad_client/features/notifications/application/notification_seen_owner.dart';
import 'package:sanad_client/features/notifications/application/notification_service.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_copy.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_permission_status.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_platform_adapter.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_preferences.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_quiet_window.dart';

class _FakeAdapter implements NotificationPlatformAdapter {
  final List<NotificationPresentationRequest> shown = [];

  @override
  bool get isSupported => true;

  @override
  bool get supportsApprovalActions => true;

  @override
  bool get canOpenSystemSettings => false;

  @override
  Future<void> initialize({
    NotificationPlatformResponseCallback? onResponse,
    Map<NotificationActionIntent, String> approvalActionLabels = const {},
    Map<NotificationKind, String> kindLabels = const {},
  }) async {}

  @override
  Future<NotificationPermissionStatus> checkPermission() async =>
      NotificationPermissionStatus.granted;

  @override
  Future<NotificationPermissionStatus> requestPermission() async =>
      NotificationPermissionStatus.granted;

  @override
  Future<NotificationPlatformResponse?> readLaunchResponse() async => null;

  @override
  Future<void> show(NotificationPresentationRequest request) async =>
      shown.add(request);

  @override
  Future<bool> cancel(int notificationId, {String? tag}) async => true;

  @override
  Future<bool> openSystemSettings() async => false;

  @override
  Future<void> dispose() async {}
}

final NotificationCopy _copy = NotificationCopy(
  title: 'Fallback title',
  body: 'Fallback body',
  actionLabels: {
    NotificationActionIntent.allowOnce: 'Allow once',
    NotificationActionIntent.allowSession: 'Allow for this session',
    NotificationActionIntent.deny: 'Deny',
    NotificationActionIntent.open: 'Open',
  },
);

Map<String, dynamic> _query({String queryId = 'visibility-1'}) => {
  'type': 'device_event',
  'event': 'notification.visibility_check',
  'event_id': 'env-visibility',
  'session_id': 's1',
  'payload': {
    'protocol': 'sanad.notification',
    'version': 1,
    'session_id': 's1',
    'query_id': queryId,
    'event_id': 'evt-reply',
    'request_id': 'result-1',
    'kind': 'completed',
  },
};

void main() {
  test('a silent visibility question answers without showing anything', () async {
    final adapter = _FakeAdapter();
    final store = NotificationPresenceStore()
      ..setWindowVisible(true)
      ..reportConversationSurface(deviceId: 'd1', sessionId: 's1')
      ..reportConversationTail(true);
    final owner = NotificationSeenOwner(
      presence: store,
      clock: () => DateTime.utc(2026, 1, 1, 12),
    )..recordDeviceUsed();
    addTearDown(() {
      owner.dispose();
      unawaited(store.dispose());
    });
    final answers = <(String, bool)>[];
    final service = NotificationService(
      adapter: adapter,
      eventStreams: const [],
      copyResolver: (NotificationKind kind) => _copy,
      readPreferences: () => const NotificationPreferences(),
      readPermission: () => NotificationPermissionStatus.granted,
      readPresence: () => store.presence,
      actionRouter: NotificationActionRouter(
        readPendingAsk: (String sessionId, {String? deviceId}) => null,
        openSession: (payload) async => true,
        respondToAsk: (
          DeviceSuspendedRequest request,
          NotificationActionIntent intent,
          NotificationPayload payload,
        ) async => true,
      ),
      seenOwner: owner,
      quietWindow: NotificationQuietWindow(
        duration: Duration.zero,
        clock: () => DateTime.utc(2026, 1, 1, 12),
      ),
      onVisibilityCheck: (query, seen) {
        answers.add((query.queryId, seen));
      },
      clock: () => DateTime.utc(2026, 1, 1, 12),
    );
    addTearDown(service.dispose);

    final decision = await service.handleEvent(_query());

    expect(decision, isNull);
    expect(adapter.shown, isEmpty);
    expect(answers, [('visibility-1', true)]);
  });

  test('scrolled up or hidden answers not seen', () async {
    final store = NotificationPresenceStore()
      ..setWindowVisible(true)
      ..reportConversationSurface(deviceId: 'd1', sessionId: 's1')
      ..reportConversationTail(false);
    final owner = NotificationSeenOwner(presence: store);
    addTearDown(() {
      owner.dispose();
      unawaited(store.dispose());
    });
    final answers = <bool>[];
    final service = NotificationService(
      adapter: _FakeAdapter(),
      eventStreams: const [],
      copyResolver: (NotificationKind kind) => _copy,
      readPreferences: () => const NotificationPreferences(),
      readPermission: () => NotificationPermissionStatus.granted,
      readPresence: () => store.presence,
      actionRouter: NotificationActionRouter(
        readPendingAsk: (String sessionId, {String? deviceId}) => null,
        openSession: (payload) async => true,
        respondToAsk: (
          DeviceSuspendedRequest request,
          NotificationActionIntent intent,
          NotificationPayload payload,
        ) async => true,
      ),
      seenOwner: owner,
      quietWindow: NotificationQuietWindow(
        duration: Duration.zero,
        clock: () => DateTime.utc(2026, 1, 1, 12),
      ),
      onVisibilityCheck: (query, seen) => answers.add(seen),
      clock: () => DateTime.utc(2026, 1, 1, 12),
    );
    addTearDown(service.dispose);

    await service.handleEvent(_query());

    expect(answers, [false]);
  });
}
