import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart' show MethodCall, MethodChannel;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
import 'package:sanad_client/features/notifications/application/notification_service.dart';
import 'package:sanad_client/features/notifications/domain/models/delivered_push_ask.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_copy.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_permission_status.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_platform_adapter.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_preferences.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_presence.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_urgency.dart';
import 'package:sanad_client/features/notifications/infrastructure/darwin_action_categories.dart';
import 'package:sanad_client/features/notifications/infrastructure/notification_backend_native.dart';

const Map<NotificationActionIntent, String> _localized = <NotificationActionIntent, String>{
  NotificationActionIntent.allowOnce: 'Autoriser une fois',
  NotificationActionIntent.allowSession: 'Autoriser pour la session',
  NotificationActionIntent.deny: 'Refuser',
  NotificationActionIntent.open: 'Ouvrir',
};

NotificationPresentationRequest _request({
  List<NotificationPresentationAction> actions = const <NotificationPresentationAction>[],
  bool offersApprovalActions = true,
}) {
  return NotificationPresentationRequest(
    id: 1,
    title: 'Approve the command?',
    body: 'shell wants to run ls',
    urgency: NotificationUrgency.high,
    payload: '{}',
    actions: actions,
    offersApprovalActions: offersApprovalActions,
  );
}

NotificationPresentationAction _action(NotificationAction action) =>
    NotificationPresentationAction(id: action.id, label: action.intent.name);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('macOS authorization', () {
    const channel = MethodChannel('com.eaststarai.sanad/permissions');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late FlutterLocalNotificationsAdapter adapter;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      adapter = FlutterLocalNotificationsAdapter();
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'),
        null,
      );
    });

    void answer(String? value) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'checkNotificationAuthorization');
        return value;
      });
    }

    test('notDetermined is not asked, denied is a refusal', () async {
      answer('notDetermined');
      expect(await adapter.checkPermission(), NotificationPermissionStatus.unknown);

      answer('denied');
      expect(await adapter.checkPermission(), NotificationPermissionStatus.denied);
    });

    test('follows a grant and a later removal in System Settings', () async {
      answer('granted');
      expect(await adapter.checkPermission(), NotificationPermissionStatus.granted);

      answer('denied');
      expect(await adapter.checkPermission(), NotificationPermissionStatus.denied);
    });

    test('an unrecognized native status is unavailable, not denied', () async {
      answer('futureStatus');
      expect(await adapter.checkPermission(), NotificationPermissionStatus.unavailable);
    });

    testWidgets('a silent runner channel cannot stall the permission read', (tester) async {
      final reply = Completer<String>();
      messenger.setMockMethodCallHandler(channel, (_) => reply.future);
      NotificationPermissionStatus? status;
      final read = adapter.checkPermission().then((value) => status = value);
      await tester.pump(const Duration(seconds: 5));
      try {
        expect(status, NotificationPermissionStatus.unavailable);
      } finally {
        reply.complete('granted');
        await read;
        debugDefaultTargetPlatformOverride = null;
      }
      expect(status, NotificationPermissionStatus.unavailable);
    });

    test('a missing native answer keeps the plugin answer in charge', () async {
      // No handler: this runner does not implement the method. The plugin is
      // then the only answer, exactly as before the native read existed.
      MacOSFlutterLocalNotificationsPlugin.registerWith();
      messenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'),
        (call) async =>
            call.method == 'checkPermissions' ? <String, dynamic>{'isEnabled': false} : null,
      );

      expect(await adapter.checkPermission(), NotificationPermissionStatus.denied);
      expect(adapter.lastFailure, isNull);
    });
  });

  group('iOS authorization', () {
    const channel = MethodChannel('com.eaststarai.sanad/permissions');
    const pluginChannel = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late FlutterLocalNotificationsAdapter adapter;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      adapter = FlutterLocalNotificationsAdapter(platform: TargetPlatform.iOS);
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(pluginChannel, null);
    });

    void answer(String? value) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'checkNotificationAuthorization');
        return value;
      });
    }

    test('maps notDetermined, denied, and granted from the native channel', () async {
      answer('notDetermined');
      expect(await adapter.checkPermission(), NotificationPermissionStatus.unknown);

      answer('denied');
      expect(await adapter.checkPermission(), NotificationPermissionStatus.denied);

      answer('granted');
      expect(await adapter.checkPermission(), NotificationPermissionStatus.granted);
    });

    test('a missing native answer keeps the iOS plugin answer in charge', () async {
      IOSFlutterLocalNotificationsPlugin.registerWith();
      messenger.setMockMethodCallHandler(
        pluginChannel,
        (call) async =>
            call.method == 'checkPermissions' ? <String, dynamic>{'isEnabled': false} : null,
      );

      expect(await adapter.checkPermission(), NotificationPermissionStatus.denied);
      expect(adapter.lastFailure, isNull);
    });
  });

  group('Android authorization', () {
    const channel = MethodChannel('com.eaststarai.sanad/permissions');
    const pluginChannel = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late FlutterLocalNotificationsAdapter adapter;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      adapter = FlutterLocalNotificationsAdapter(platform: TargetPlatform.android);
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(pluginChannel, null);
    });

    void answer(String? value) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'checkNotificationAuthorization');
        return value;
      });
    }

    test('maps notDetermined, denied, and granted from the native channel', () async {
      answer('notDetermined');
      expect(await adapter.checkPermission(), NotificationPermissionStatus.unknown);

      answer('denied');
      expect(await adapter.checkPermission(), NotificationPermissionStatus.denied);

      answer('granted');
      expect(await adapter.checkPermission(), NotificationPermissionStatus.granted);
    });

    test('a missing native answer keeps areNotificationsEnabled in charge', () async {
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      messenger.setMockMethodCallHandler(
        pluginChannel,
        (call) async => call.method == 'areNotificationsEnabled' ? false : null,
      );

      expect(await adapter.checkPermission(), NotificationPermissionStatus.denied);
      expect(adapter.lastFailure, isNull);
    });

    test('requestPermission returns the direct Android refusal result', () async {
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      answer('notDetermined');
      messenger.setMockMethodCallHandler(
        pluginChannel,
        (call) async => call.method == 'requestNotificationsPermission' ? false : null,
      );

      expect(await adapter.requestPermission(), NotificationPermissionStatus.denied);
    });
  });

  group('native adapter registration', () {
    test('registers the localized action copy with the platform', () {
      final settings = FlutterLocalNotificationsAdapter.buildSettings(
        approvalActionLabels: _localized,
      );

      expect(
        settings.linux!.defaultActionName,
        _localized[NotificationActionIntent.open],
        reason: 'the freedesktop default action is localized, not a literal',
      );

      final categories = settings.macOS!.notificationCategories;
      expect(categories, hasLength(DarwinActionCategories.registeredActionSets.length));
      final full = categories.firstWhere(
        (category) => category.identifier == DarwinActionCategories.baseCategoryId,
      );
      expect(
        <String>[for (final action in full.actions) action.identifier],
        <String>[for (final action in NotificationAction.approvalActions) action.id],
      );
      expect(
        <String>[for (final action in full.actions) action.title],
        <String>[
          _localized[NotificationActionIntent.allowOnce]!,
          _localized[NotificationActionIntent.allowSession]!,
          _localized[NotificationActionIntent.deny]!,
        ],
      );
    });

    test('registers English fallback copy only when no labels are supplied', () {
      final settings = FlutterLocalNotificationsAdapter.buildSettings();

      expect(settings.linux!.defaultActionName, 'Open');
      final categories = settings.macOS!.notificationCategories;
      final titles = <String>[
        for (final category in categories)
          for (final action in category.actions) action.title,
      ];
      expect(titles, isNotEmpty);
      for (final title in titles) {
        expect(title.trim(), isNotEmpty);
        // A raw intent name is protocol vocabulary, never button copy.
        for (final intent in NotificationActionIntent.values) {
          expect(title, isNot(intent.name));
        }
      }
    });

    test('every registered category carries the actions its identifier names', () {
      final categories = FlutterLocalNotificationsAdapter.buildSettings().macOS!
          .notificationCategories;

      for (final category in categories) {
        final actions = <String>[for (final action in category.actions) action.identifier];
        expect(actions, isNotEmpty);
        // The category id encodes exactly the registered set, and the request
        // selects the category by that same derivation.
        expect(
          category.identifier,
          DarwinActionCategories.idFor(<NotificationAction>[
            for (final id in actions) NotificationAction(id: id, intent: NotificationAction.intentForWireId(id)!),
          ]),
        );
      }
    });

    test('iOS decision actions require the phone to be unlocked', () {
      final categories = FlutterLocalNotificationsAdapter.buildSettings().iOS!
          .notificationCategories;
      final decisionActions = <DarwinNotificationAction>[
        for (final category in categories)
          if (category.actions.isNotEmpty) ...category.actions,
      ];

      expect(decisionActions, isNotEmpty);
      for (final action in decisionActions) {
        expect(
          action.options,
          contains(DarwinNotificationActionOption.authenticationRequired),
          reason: 'a decision pressed on a locked phone must not be delivered',
        );
      }
    });
  });

  group('native adapter presentation', () {
    test('selects the category matching the actions the payload offered', () {
      final offered = <NotificationPresentationAction>[
        _action(NotificationAction.approvalActions[0]),
        _action(NotificationAction.approvalActions[2]),
      ];

      final category = FlutterLocalNotificationsAdapter.approvalCategoryFor(
        _request(actions: offered),
      );

      expect(category, isNotNull);
      expect(category, isNot(DarwinActionCategories.baseCategoryId));
      final registered = FlutterLocalNotificationsAdapter.buildSettings()
          .macOS!
          .notificationCategories
          .firstWhere((entry) => entry.identifier == category);
      expect(
        <String>[for (final action in registered.actions) action.identifier],
        offered.map((action) => action.id).toList(),
        reason: 'the presented category cannot add the action the payload omitted',
      );
    });

    test('selects no category when the payload offered no action', () {
      expect(FlutterLocalNotificationsAdapter.approvalCategoryFor(_request()), isNull);
    });

    test('selects no category when the request is not an approval answer', () {
      expect(
        FlutterLocalNotificationsAdapter.approvalCategoryFor(
          _request(
            actions: <NotificationPresentationAction>[_action(NotificationAction.approvalActions[0])],
            offersApprovalActions: false,
          ),
        ),
        isNull,
      );
    });

    test('two concurrent Android fallback asks keep distinct ids and withdraw by shared tag', () async {
      const pluginChannel = MethodChannel('dexterous.com/flutter/local_notifications');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      final openedSessions = <String>[];
      final now = DateTime.utc(2026, 1, 1, 12);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      messenger.setMockMethodCallHandler(pluginChannel, (call) async {
        calls.add(call);
        if (call.method == 'initialize') return true;
        return null;
      });
      try {
        final adapter = FlutterLocalNotificationsAdapter(platform: TargetPlatform.android);
        final router = NotificationActionRouter(
          readPendingAsk: (_, {deviceId}) => null,
          openSession: (payload) async {
            openedSessions.add(payload.sessionId);
            return true;
          },
          respondToAsk: (_, __, ___) async => true,
          clock: () => now,
        );
        final service = NotificationService(
          adapter: adapter,
          eventStreams: const <Stream<Map<String, dynamic>>>[],
          copyResolver: (_) => const NotificationCopy(
            title: 'Approve',
            body: 'Body',
            actionLabels: <NotificationActionIntent, String>{},
          ),
          readPreferences: () => const NotificationPreferences(),
          readPermission: () => NotificationPermissionStatus.granted,
          readPresence: () => NotificationPresence.none,
          actionRouter: router,
          clock: () => now,
        );
        await service.start();

        Map<String, dynamic> askEvent(String eventId, String sessionId) => <String, dynamic>{
              'event': 'notification.dispatch',
              'event_id': eventId,
              'session_id': sessionId,
              'payload': <String, dynamic>{
                'kind': 'permission_request',
                'urgency': 'high',
                'title': 'Approve $sessionId',
                'body': 'shell wants to run ls',
                'deep_link': <String, dynamic>{'session_id': sessionId, 'request_id': 'r-$sessionId'},
                'expires_at': now.add(const Duration(minutes: 5)).toIso8601String(),
              },
            };

        await service.handleEvent(askEvent('evt-old', 's-old'));
        await service.handleEvent(askEvent('evt-new', 's-new'));

        final shows = calls.where((call) => call.method == 'show').toList();
        expect(shows, hasLength(2));
        final first = Map<String, Object?>.from(shows[0].arguments as Map);
        final second = Map<String, Object?>.from(shows[1].arguments as Map);
        final olderId = first['id'] as int;
        final newerId = second['id'] as int;
        expect(olderId, isNot(equals(newerId)));
        expect(olderId, isNot(0));
        expect(newerId, isNot(0));
        expect(
          Map<String, Object?>.from(first['platformSpecifics'] as Map)['tag'],
          's-old:permission_request@r-s-old',
          reason: 'a locally presented ask carries its ask identity, not the shared prefix',
        );
        expect(
          Map<String, Object?>.from(second['platformSpecifics'] as Map)['tag'],
          's-new:permission_request@r-s-new',
        );

        // Tapping older opens older; tapping newer opens newer.
        for (final entry in <Map<String, Object?>>[first, second]) {
          final encoded = pluginChannel.codec.encodeMethodCall(
            MethodCall('didReceiveNotificationResponse', <String, Object?>{
              'notificationResponseType': 0,
              'id': entry['id'],
              'payload': entry['payload'],
            }),
          );
          await messenger.handlePlatformMessage(pluginChannel.name, encoded, (_) {});
        }
        await Future<void>.delayed(Duration.zero);
        expect(openedSessions, <String>['s-old', 's-new']);

        // Withdrawing the older ask retires the shared tray identity and its
        // fallback numeric id, and leaves the newer banner.
        await service.handleEvent(<String, dynamic>{
          'event': 'notification.withdraw',
          'event_id': 'evt-withdraw-old',
          'session_id': 's-old',
          'payload': <String, dynamic>{
            'notification': <String, dynamic>{
              'instruction': 'withdraw',
              'event_id': 'evt-old',
              'kind': 'permission_request',
              'reason': 'resolved',
            },
          },
        });
        final cancels = calls.where((call) => call.method == 'cancel').toList();
        expect(cancels, hasLength(2));
        expect(
          <Object?>[for (final call in cancels) (call.arguments as Map)['id']],
          <Object?>[DeliveredPushAsk.trayId, olderId],
        );
        expect(
          <Object?>[for (final call in cancels) (call.arguments as Map)['tag']],
          <Object?>['s-old:permission_request@r-s-old', 's-old:permission_request@r-s-old'],
        );

        await service.dispose();
        await adapter.dispose();
      } finally {
        messenger.setMockMethodCallHandler(pluginChannel, null);
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('native adapter launch interaction', () {
    test('maps the interaction that launched the process', () {
      final details = NotificationAppLaunchDetails(
        true,
        notificationResponse: const NotificationResponse(
          notificationResponseType: NotificationResponseType.selectedNotificationAction,
          id: 1,
          actionId: NotificationAction.allowOnceId,
          payload: '{"session_id":"s1"}',
          data: <String, dynamic>{'extra': 7},
        ),
      );

      final mapped = FlutterLocalNotificationsAdapter.launchResponseFrom(details);

      expect(mapped, isNotNull);
      expect(mapped!.actionId, NotificationAction.allowOnceId);
      expect(mapped.payload, '{"session_id":"s1"}');
      expect(mapped.data, <String, String>{'extra': '7'});
    });

    test('reports no launch interaction when the process was not started by one', () {
      expect(FlutterLocalNotificationsAdapter.launchResponseFrom(null), isNull);
      expect(
        FlutterLocalNotificationsAdapter.launchResponseFrom(
          const NotificationAppLaunchDetails(false),
        ),
        isNull,
      );
      expect(
        FlutterLocalNotificationsAdapter.launchResponseFrom(
          const NotificationAppLaunchDetails(true),
        ),
        isNull,
        reason: 'a launch without a response is not an interaction',
      );
    });
  });

  group('iOS native ask copy presenter and identity models', () {
    test('DeliveredPushAsk.matches compares device, session, kind, event id, then request id', () {
      const delivered = DeliveredPushAsk(
        handle: 's1:permission_request',
        sessionId: 's1',
        kind: 'permission_request',
        eventId: 'evt-1',
        requestId: 'r1',
        deviceId: 'dev-a',
      );

      expect(delivered.matches(sessionId: 's1', kind: 'permission_request', eventId: 'evt-1', deviceId: 'dev-a'), isTrue);
      expect(delivered.matches(sessionId: 's1', kind: 'permission_request', eventId: 'evt-2', requestId: 'r1', deviceId: 'dev-a'), isFalse);
      expect(delivered.matches(sessionId: 's1', kind: 'permission_request', eventId: 'evt-1', deviceId: 'dev-b'), isFalse);
      expect(delivered.matches(sessionId: 's1', kind: 'permission_request'), isFalse);
      expect(
        const DeliveredPushAsk(handle: 'h', sessionId: 's1', kind: 'permission_request', requestId: 'r1')
            .matches(sessionId: 's1', kind: 'permission_request', requestId: 'r1'),
        isTrue,
      );
    });

    test('NotificationPayload.relayCollapseKey falls back to session:kind and rejects control chars', () {
      final fallback = NotificationPayload.fromEvent(<String, dynamic>{
        'event': 'notification.dispatch',
        'event_id': 'e1',
        'payload': <String, dynamic>{
          'kind': 'permission_request',
          'deep_link': <String, dynamic>{'session_id': 's1', 'request_id': 'r1'},
        },
      });
      expect(fallback?.relayCollapseKey, 's1:permission_request');

      final control = NotificationPayload.fromEvent(<String, dynamic>{
        'event': 'notification.dispatch',
        'event_id': 'e1',
        'payload': <String, dynamic>{
          'kind': 'permission_request',
          'collapse_key': 's1\u0000permission_request',
          'deep_link': <String, dynamic>{'session_id': 's1', 'request_id': 'r1'},
        },
      });
      expect(control?.relayCollapseKey, isNull);
    });

    test('presentAskCopy and removeAskCopies route through the iOS mobilePush channel', () async {
      const pushChannel = MethodChannel('com.eaststarai.sanad/mobilePush');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      var nextReply = 'posted';
      messenger.setMockMethodCallHandler(pushChannel, (call) async {
        calls.add(call);
        if (call.method == 'postAskCopy') return nextReply;
        return null;
      });
      try {
        final adapter = FlutterLocalNotificationsAdapter(platform: TargetPlatform.iOS);
        const req = NotificationPresentationRequest(
          id: 42,
          title: 'Approve',
          body: 'Run ls',
          urgency: NotificationUrgency.high,
          payload: '{}',
          iosCategoryId: 'SANAD_PERMISSION_REQUEST',
          threadId: 's1',
          iosIdentifier: 's1:permission_request',
          nativeEnvelope: '{"event":"notification.dispatch"}',
        );

        expect(await adapter.presentAskCopy(req), NotificationAskCopyOutcome.posted);
        nextReply = 'cancelled';
        expect(await adapter.presentAskCopy(req), NotificationAskCopyOutcome.cancelled);
        nextReply = 'superseded';
        expect(await adapter.presentAskCopy(req), NotificationAskCopyOutcome.superseded);
        nextReply = 'unexpected';
        expect(await adapter.presentAskCopy(req), NotificationAskCopyOutcome.failed);

        await adapter.removeAskCopies(
          const NotificationAskCopyIdentity(
            sessionId: 's1',
            kind: 'permission_request',
            eventId: 'evt-1',
            requestId: 'r1',
            deviceId: 'dev-a',
          ),
        );

        final postArgs = Map<String, Object?>.from(calls.first.arguments as Map);
        expect(postArgs['identifier'], 's1:permission_request');
        expect(postArgs['envelope'], '{"event":"notification.dispatch"}');
        expect(postArgs['sound'], isTrue);

        final removeArgs = Map<String, Object?>.from(calls.last.arguments as Map);
        expect(removeArgs['session_id'], 's1');
        expect(removeArgs['kind'], 'permission_request');
        expect(removeArgs['event_id'], 'evt-1');
        expect(removeArgs['request_id'], 'r1');
        expect(removeArgs['device_id'], 'dev-a');
        expect(removeArgs['allow_whole_session'], isFalse);

        await adapter.removeAskCopies(
          const NotificationAskCopyIdentity(
            sessionId: 's1',
            deviceId: 'dev-a',
            allowWholeSession: true,
          ),
        );
        final wholeArgs = Map<String, Object?>.from(calls.last.arguments as Map);
        expect(wholeArgs['session_id'], 's1');
        expect(wholeArgs['device_id'], 'dev-a');
        expect(wholeArgs['event_id'], '');
        expect(wholeArgs['request_id'], '');
        expect(wholeArgs['allow_whole_session'], isTrue);
      } finally {
        messenger.setMockMethodCallHandler(pushChannel, null);
      }
    });
  });

  group('Android plugin fallback', () {
    const pluginChannel = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(pluginChannel, null);
    });

    test('shows no approval buttons', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(pluginChannel, (call) async {
        calls.add(call);
        return call.method == 'initialize' ? true : null;
      });

      final adapter = FlutterLocalNotificationsAdapter(platform: TargetPlatform.android);
      await adapter.initialize();
      await adapter.show(
        _request(
          actions: <NotificationPresentationAction>[
            _action(NotificationAction.approvalActions[0]),
            _action(NotificationAction.approvalActions[2]),
          ],
        ),
      );

      final show = calls.singleWhere((call) => call.method == 'show');
      final specifics = Map<String, Object?>.from((show.arguments as Map)['platformSpecifics'] as Map);
      expect(
        specifics['actions'] ?? const <Object?>[],
        isEmpty,
        reason: 'the unverified plugin fallback must not offer a decision',
      );
    });

    test('an action only opens the conversation, never answers an approval', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      messenger.setMockMethodCallHandler(pluginChannel, (call) async {
        return call.method == 'initialize' ? true : null;
      });
      final delivered = <NotificationPlatformResponse>[];
      final adapter = FlutterLocalNotificationsAdapter(platform: TargetPlatform.android);
      await adapter.initialize(onResponse: delivered.add);

      final encoded = pluginChannel.codec.encodeMethodCall(
        MethodCall('didReceiveNotificationResponse', <String, Object?>{
          'notificationResponseType': 1,
          'notificationId': 7,
          'actionId': NotificationAction.allowOnceId,
          'payload': '{"session_id":"s1","request_id":"r1"}',
        }),
      );
      await messenger.handlePlatformMessage(pluginChannel.name, encoded, (_) {});
      await Future<void>.delayed(Duration.zero);

      expect(delivered, hasLength(1));
      expect(
        delivered.single.actionId,
        isNull,
        reason: 'a fallback action has no proof of source, so it only opens the conversation',
      );
      expect(delivered.single.data, isEmpty);
    });
  });

  group('Android shared ask identity', () {
    const pushChannel = MethodChannel('com.eaststarai.sanad/mobilePush');
    const pluginChannel = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(pushChannel, null);
      messenger.setMockMethodCallHandler(pluginChannel, null);
    });

    test('the Client ask copy takes the relay tray identity, not the plugin id', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(pushChannel, (call) async {
        calls.add(call);
        return call.method == 'postAskCopy' ? 'posted' : null;
      });

      final adapter = FlutterLocalNotificationsAdapter(platform: TargetPlatform.android);
      final outcome = await adapter.presentAskCopy(
        const NotificationPresentationRequest(
          id: 42,
          title: 'Approve',
          body: 'Run ls',
          urgency: NotificationUrgency.high,
          payload: '{}',
          tag: 's1:permission_request@r1',
          androidChannelId: 'sanad_permission_request_high',
          threadId: 's1',
          nativeEnvelope: '{"event":"notification.dispatch"}',
          actions: <NotificationPresentationAction>[
            NotificationPresentationAction(id: 'allow_once', label: 'Allow'),
          ],
        ),
      );

      expect(outcome, NotificationAskCopyOutcome.posted);
      final call = calls.single;
      expect(call.method, 'postAskCopy');
      final args = Map<String, Object?>.from(call.arguments as Map);
      expect(args['tag'], 's1:permission_request@r1');
      expect(args['envelope'], '{"event":"notification.dispatch"}');
      expect(args['channel_id'], 'sanad_permission_request_high');
      expect(args['sound'], isTrue);
      expect(args['actions'], <Map<String, String>>[
        <String, String>{'id': 'allow_once', 'label': 'Allow'},
      ]);
    });

    test('a tagged Android ask is withdrawn under the shared tray identity', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(pluginChannel, (call) async {
        calls.add(call);
        return true;
      });

      final adapter = FlutterLocalNotificationsAdapter(platform: TargetPlatform.android);
      await adapter.initialize();
      await adapter.cancel(42, tag: 's1:permission_request@r1');

      final cancels = calls.where((call) => call.method == 'cancel').toList();
      expect(
        <Object?>[for (final call in cancels) (call.arguments as Map)['id']],
        <Object?>[DeliveredPushAsk.trayId, 42],
        reason: 'the relay copy and the plugin fallback copy are both retired',
      );
      expect(
        <Object?>[for (final call in cancels) (call.arguments as Map)['tag']],
        <Object?>['s1:permission_request@r1', 's1:permission_request@r1'],
      );
    });
  });
}
