import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
import 'package:sanad_client/features/notifications/application/notification_service.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_copy.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_permission_status.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_platform_adapter.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_preferences.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_presence.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_urgency.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_ask_registry.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_display_policy.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_quiet_window.dart';

/// Records what the operating system was actually asked to present.
class _FakeAdapter implements NotificationPlatformAdapter {
  _FakeAdapter();

  final List<NotificationPresentationRequest> shown = <NotificationPresentationRequest>[];
  final List<int> cancelled = <int>[];
  final List<String?> cancelledTags = <String?>[];
  NotificationPermissionStatus permission = NotificationPermissionStatus.granted;
  bool initialized = false;
  NotificationPlatformResponseCallback? onResponse;

  /// Makes the next platform call fail, so the pipeline's failure reporting is
  /// exercised through the real adapter boundary instead of a stub.
  bool failShow = false;

  @override
  bool get isSupported => true;

  @override
  bool get supportsApprovalActions => true;

  @override
  bool get canOpenSystemSettings => false;

  @override
  Future<void> initialize({
    NotificationPlatformResponseCallback? onResponse,
    Map<NotificationActionIntent, String> approvalActionLabels = const <NotificationActionIntent, String>{},
    Map<NotificationKind, String> kindLabels = const <NotificationKind, String>{},
  }) async {
    initialized = true;
    this.onResponse = onResponse;
  }

  @override
  Future<NotificationPermissionStatus> checkPermission() async => permission;

  @override
  Future<NotificationPermissionStatus> requestPermission() async => permission;

  @override
  Future<NotificationPlatformResponse?> readLaunchResponse() async => null;

  @override
  Future<void> show(NotificationPresentationRequest request) async {
    if (failShow) throw StateError('platform channel closed');
    shown.add(request);
  }

  @override
  Future<bool> cancel(int notificationId, {String? tag}) async {
    cancelled.add(notificationId);
    cancelledTags.add(tag);
    return true;
  }

  @override
  Future<bool> openSystemSettings() async => false;

  @override
  Future<void> dispose() async {}
}

/// Records native ask-copy posts the way the Android bridge receives them.
class _NativeCopyAdapter extends _FakeAdapter implements NativeAskCopyPresenter {
  final List<NotificationPresentationRequest> nativeShown = <NotificationPresentationRequest>[];

  @override
  Future<NotificationAskCopyOutcome?> presentAskCopy(NotificationPresentationRequest request) async {
    nativeShown.add(request);
    return NotificationAskCopyOutcome.posted;
  }

  @override
  Future<void> removeAskCopies(NotificationAskCopyIdentity identity) async {}
}

/// The pipeline under test never routes an interaction; the action tests own
/// that path with their own recorder.
NotificationActionRouter _idleActionRouter(DateTime Function() clock) {
  return NotificationActionRouter(
    readPendingAsk: (String sessionId, {String? deviceId}) => null,
    openSession: (payload) async => true,
    respondToAsk:
        (DeviceSuspendedRequest request, NotificationActionIntent intent, NotificationPayload payload) async => true,
    clock: clock,
  );
}

final NotificationCopy _copy = NotificationCopy(
  title: 'Fallback title',
  body: 'Fallback body',
  actionLabels: <NotificationActionIntent, String>{
    NotificationActionIntent.allowOnce: 'Allow once',
    NotificationActionIntent.allowSession: 'Allow for this session',
    NotificationActionIntent.deny: 'Deny',
    NotificationActionIntent.open: 'Open',
  },
);

Map<String, dynamic> _ask({
  String eventId = 'evt-1',
  String sessionId = 's1',
  String requestId = 'r1',
  String? name = 'notification.dispatch',
  String kind = 'permission_request',
  Map<String, dynamic>? target,
  String? step,
}) {
  return <String, dynamic>{
    'type': 'device_event',
    'event': name,
    'event_id': eventId,
    'session_id': sessionId,
    'request_id': requestId,
    'payload': <String, dynamic>{
      'event_id': eventId,
      'kind': kind,
      'urgency': 'high',
      'title': 'Approve the command?',
      'body': 'shell wants to run ls',
      'deep_link': <String, dynamic>{'session_id': sessionId, 'request_id': requestId},
      if (target != null) 'target': target,
      if (step != null) 'step': step,
    },
  };
}

/// Two Client instance identities and the Agent's two target shapes.
const String _mine = '11111111-1111-4111-8111-111111111111';
const String _other = '22222222-2222-4222-8222-222222222222';
Map<String, dynamic> _toInstance(String id) => <String, dynamic>{'scope': 'client_instance', 'client_instance_id': id};
const Map<String, dynamic> _toAccount = <String, dynamic>{'scope': 'account'};

/// The Agent's withdrawal of one ask, carrying its exact identity.
Map<String, dynamic> _withdraw({
  String eventId = 'ask-1',
  String sessionId = 's1',
  String requestId = 'r1',
  String kind = 'permission_request',
  String reason = 'resolved',
}) {
  return <String, dynamic>{
    'type': 'device_event',
    'event': 'notification.withdraw',
    'event_id': 'env-withdraw',
    'session_id': sessionId,
    'payload': <String, dynamic>{
      'notification': <String, dynamic>{
        'instruction': 'withdraw',
        'event_id': eventId,
        'request_id': requestId,
        'kind': kind,
        'reason': reason,
      },
    },
  };
}

/// The existing canonical ask event. It never raises a notification by itself;
/// it is what makes the Client consider the request answerable.
Map<String, dynamic> _permissionRequest({
  String eventId = 'evt-ask',
  String sessionId = 's1',
  String requestId = 'r1',
}) {
  return <String, dynamic>{
    'type': 'device_event',
    'event': 'tool_permission_request',
    'event_id': eventId,
    'session_id': sessionId,
    'request_id': requestId,
    'payload': <String, dynamic>{
      'request_id': requestId,
      'session_id': sessionId,
      'tool_name': 'shell',
      'permission_class': 'execute',
      'scope': 'once',
    },
  };
}

class _Harness extends StatefulWidget {
  const _Harness({required this.build, required this.onService});

  final NotificationService Function() build;
  final void Function(NotificationService service) onService;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  late final NotificationService _service = widget.build();

  @override
  void initState() {
    super.initState();
    widget.onService(_service);
    unawaited(_service.start());
  }

  @override
  void dispose() {
    unawaited(_service.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

void main() {
  late _FakeAdapter adapter;
  late NotificationService service;
  late NotificationPresence presence;
  late NotificationPreferences preferences;
  late NotificationPermissionStatus permission;
  late DateTime now;

  Future<void> mount(
    WidgetTester tester, {
    String? clientInstanceId,
    Duration quietWindowDuration = Duration.zero,
    Set<String> seenEventIds = const <String>{},
    bool nativeCopy = false,
    List<Map<String, Object?>>? withdrawals,
  }) async {
    now = DateTime.utc(2026, 1, 1, 12);
    presence = NotificationPresence.none;
    preferences = const NotificationPreferences();
    permission = NotificationPermissionStatus.granted;
    adapter = nativeCopy ? _NativeCopyAdapter() : _FakeAdapter();
    final events = StreamController<Map<String, dynamic>>.broadcast();
    addTearDown(events.close);

    await tester.pumpWidget(
      _Harness(
        build: () => NotificationService(
          adapter: adapter,
          clientInstanceId: clientInstanceId,
          eventStreams: <Stream<Map<String, dynamic>>>[events.stream],
          copyResolver: (NotificationKind kind) => _copy,
          readPreferences: () => preferences,
          readPermission: () => permission,
          readPresence: () => presence,
          readApprovalActionLabels: () => _copy.actionLabels,
          actionRouter: _idleActionRouter(() => now),
          // A long window keeps the decision independent of wall-clock timing;
          // the quiet-window and expiry tests drive these values themselves.
          quietWindow: NotificationQuietWindow(
            duration: quietWindowDuration,
            clock: () => now,
          ),
          onWithdrawAsk: withdrawals == null
              ? null
              : (sessionId, {kind, eventId, requestId, deviceId, allowWholeSession = false}) async {
                  withdrawals.add(<String, Object?>{
                    'session_id': sessionId,
                    'kind': kind,
                    'event_id': eventId,
                    'request_id': requestId,
                    'device_id': deviceId,
                    'allow_whole_session': allowWholeSession,
                  });
                },
          initialSeenEventIds: seenEventIds,
          clock: () => now,
        ),
        onService: (value) => service = value,
      ),
    );
    await tester.pump();
    expect(adapter.initialized, isTrue, reason: 'the bridge initializes the platform adapter');
  }

  group('notification display matrix', () {
    testWidgets('raises one OS notification while the window is hidden', (tester) async {
      await mount(tester);

      final decision = await service.handleEvent(_ask());

      expect(decision!.outcome.name, 'display');
      expect(adapter.shown, hasLength(1));
      expect(adapter.shown.single.title, 'Approve the command?');
      expect(adapter.shown.single.body, 'shell wants to run ls');
    });

    testWidgets('suppresses the ask that is already on screen', (tester) async {
      await mount(tester);
      presence = const NotificationPresence(
        windowVisible: true,
        deviceId: 'd1',
        sessionId: 's1',
        requestId: 'r1',
        atEnd: true,
      );

      final decision = await service.handleEvent(_ask());

      expect(decision!.outcome.name, 'suppressedOnScreen');
      expect(adapter.shown, isEmpty);
    });

    testWidgets('an unreported timeline position does not suppress the alert', (tester) async {
      await mount(tester);
      presence = const NotificationPresence(
        windowVisible: true,
        deviceId: 'd1',
        sessionId: 's1',
      );

      final decision = await service.handleEvent(_ask());

      expect(decision!.outcome.name, 'display');
    });

    testWidgets('raises when the focused window shows a different session', (tester) async {
      await mount(tester);
      presence = const NotificationPresence(
        windowVisible: true,
        deviceId: 'd1',
        sessionId: 'another-session',
      );

      final decision = await service.handleEvent(_ask());

      expect(decision!.outcome.name, 'display');
      expect(adapter.shown, hasLength(1));
    });

    testWidgets('raises even when the selected session is hidden in the tray', (tester) async {
      await mount(tester);
      presence = const NotificationPresence(
        windowVisible: false,
        deviceId: 'd1',
        sessionId: 's1',
        requestId: 'r1',
      );

      final decision = await service.handleEvent(_ask());

      expect(decision!.outcome.name, 'display');
      expect(adapter.shown, hasLength(1));
    });

    testWidgets('deduplicates the same event delivered over both routes', (tester) async {
      await mount(tester);

      final first = await service.handleEvent(_ask());
      // The cloud copy carries the same canonical event id.
      final second = await service.handleEvent(_ask());

      expect(first!.outcome.name, 'display');
      expect(second!.outcome.name, 'dropDuplicate');
      expect(adapter.shown, hasLength(1));
    });

    testWidgets('replaces rather than stacks a repeated ask in one session', (tester) async {
      await mount(tester);

      await service.handleEvent(_ask(eventId: 'evt-1', requestId: 'r1'));
      await service.handleEvent(_ask(eventId: 'evt-2', requestId: 'r2'));

      expect(adapter.shown, hasLength(2));
      expect(
        adapter.shown.first.id,
        adapter.shown.last.id,
        reason: 'session + kind collapses to one OS notification id',
      );
    });

    testWidgets('suppresses a replay restored by a reconnect', (tester) async {
      await mount(tester);
      final events = NotificationQuietWindow(
        duration: const Duration(seconds: 10),
        clock: () => now,
      );
      final replayService = NotificationService(
        adapter: adapter,
        eventStreams: const <Stream<Map<String, dynamic>>>[],
        copyResolver: (NotificationKind kind) => _copy,
        readPreferences: () => preferences,
        readPermission: () => permission,
        readPresence: () => presence,
        actionRouter: _idleActionRouter(() => now),
        quietWindow: events,
        clock: () => now,
      );
      addTearDown(replayService.dispose);

      replayService.onTransportConnected();
      final decision = await replayService.handleEvent(_ask(eventId: 'replayed-ask'));

      expect(decision!.outcome.name, 'suppressedQuietWindow');
      expect(adapter.shown, isEmpty);
    });

    testWidgets('raises a genuinely new ask after the quiet window closes', (tester) async {
      await mount(tester);
      final window = NotificationQuietWindow(
        duration: const Duration(seconds: 10),
        clock: () => now,
      );
      final replayService = NotificationService(
        adapter: adapter,
        eventStreams: const <Stream<Map<String, dynamic>>>[],
        copyResolver: (NotificationKind kind) => _copy,
        readPreferences: () => preferences,
        readPermission: () => permission,
        readPresence: () => presence,
        actionRouter: _idleActionRouter(() => now),
        quietWindow: window,
        clock: () => now,
      );
      addTearDown(replayService.dispose);

      replayService.onTransportConnected();
      now = now.add(const Duration(seconds: 11));
      final decision = await replayService.handleEvent(_ask(eventId: 'fresh-ask'));

      expect(decision!.outcome.name, 'display');
      expect(adapter.shown, hasLength(1));
    });

    testWidgets('withdraws the ask notification once the request resolves', (tester) async {
      await mount(tester);
      await service.handleEvent(_permissionRequest());
      final decision = await service.handleEvent(_ask());
      expect(decision!.outcome.name, 'display');
      final presentedId = adapter.shown.single.id;

      await service.handleEvent(<String, dynamic>{
        'type': 'device_event',
        'event': 'tool_permission_resolved',
        'event_id': 'evt-resolved',
        'session_id': 's1',
        'request_id': 'r1',
        'payload': <String, dynamic>{'request_id': 'r1', 'session_id': 's1'},
      });

      expect(adapter.cancelled, <int>[presentedId]);
    });

    testWidgets('withdraws a user-question ask notification once the request resolves', (tester) async {
      await mount(tester);
      await service.handleEvent(_permissionRequest());
      final decision = await service.handleEvent(_ask(kind: 'user_question'));
      expect(decision!.outcome.name, 'display');
      final presentedId = adapter.shown.single.id;

      await service.handleEvent(<String, dynamic>{
        'type': 'device_event',
        'event': 'tool_permission_resolved',
        'event_id': 'evt-resolved',
        'session_id': 's1',
        'request_id': 'r1',
        'payload': <String, dynamic>{'request_id': 'r1', 'session_id': 's1'},
      });

      expect(adapter.cancelled, <int>[presentedId]);
    });

    testWidgets('withdraws an ask notification on canonical notification.withdraw', (tester) async {
      await mount(tester);
      await service.handleEvent(_permissionRequest());
      final decision = await service.handleEvent(_ask(eventId: 'ask-1'));
      expect(decision!.outcome.name, 'display');
      final presentedId = adapter.shown.single.id;
      expect(
        adapter.shown.single.tag,
        's1:permission_request@r1',
        reason: 'the locally presented ask carries the same identity the relay tags a push with',
      );

      await service.handleEvent(<String, dynamic>{
        'type': 'device_event',
        'event': 'notification.withdraw',
        'event_id': 'evt-withdraw',
        'session_id': 's1',
        'payload': <String, dynamic>{
          'protocol': 'sanad.notification',
          'version': 1,
          'session_id': 's1',
          'notification': <String, dynamic>{
            'instruction': 'withdraw',
            'event_id': 'ask-1',
            'request_id': 'r1',
            'kind': 'permission_request',
            'reason': 'resolved',
          },
        },
      });

      expect(adapter.cancelled, <int>[presentedId]);
      expect(adapter.cancelledTags, <String?>['s1:permission_request@r1']);
    });

    testWidgets('a seen withdrawal keeps the ask identity reusable when the Agent resumes it', (tester) async {
      await mount(tester);
      await service.handleEvent(_permissionRequest());
      await service.handleEvent(_ask(eventId: 'ask-1'));
      expect(adapter.shown, hasLength(1));
      final firstId = adapter.shown.single.id;

      await service.handleEvent(<String, dynamic>{
        'type': 'device_event',
        'event': 'notification.withdraw',
        'event_id': 'evt-withdraw-seen',
        'session_id': 's1',
        'payload': <String, dynamic>{
          'notification': <String, dynamic>{
            'instruction': 'withdraw',
            'event_id': 'ask-1',
            'request_id': 'r1',
            'kind': 'permission_request',
            'reason': 'seen',
          },
        },
      });
      expect(adapter.cancelled, <int>[firstId]);

      final resumed = await service.handleEvent(_ask(eventId: 'ask-1'));
      expect(
        resumed!.outcome.name,
        'display',
        reason: 'a temporary seen withdrawal must not retire the ask identity',
      );
      expect(adapter.shown, hasLength(2));
    });

    testWidgets('a seen withdrawal retires a result so a late copy cannot ring', (tester) async {
      await mount(tester, clientInstanceId: _mine);
      final shown = await service.handleEvent(
        _ask(eventId: 'result-1', kind: 'completed', target: _toAccount),
      );
      expect(shown!.outcome, NotificationDisplayOutcome.display);
      expect(adapter.shown, hasLength(1));

      await service.handleEvent(
        _withdraw(
          eventId: 'result-1',
          requestId: 'r1',
          kind: 'completed',
          reason: 'seen',
        ),
      );
      final lateCopy = await service.handleEvent(
        _ask(
          eventId: 'result-1',
          kind: 'completed',
          target: _toAccount,
          step: 'escalation',
        ),
      );

      expect(lateCopy!.outcome, NotificationDisplayOutcome.dropDuplicate);
      expect(adapter.shown, hasLength(1), reason: 'the result is finished once seen');
    });

    testWidgets('a withdrawal for another ask never cancels the newer ask of the session', (tester) async {
      await mount(tester);
      await service.handleEvent(_permissionRequest());
      final first = await service.handleEvent(_ask(eventId: 'ask-1'));
      expect(first!.outcome.name, 'display');
      final second = await service.handleEvent(_ask(eventId: 'ask-2', requestId: 'r2'));
      expect(second!.outcome.name, 'display');
      final newerId = adapter.shown.last.id;

      await service.handleEvent(<String, dynamic>{
        'type': 'device_event',
        'event': 'notification.withdraw',
        'event_id': 'evt-withdraw-stale',
        'session_id': 's1',
        'payload': <String, dynamic>{
          'notification': <String, dynamic>{
            'instruction': 'withdraw',
            'event_id': 'ask-1',
            'request_id': 'r1',
            'kind': 'permission_request',
            'reason': 'resolved',
          },
        },
      });
      expect(adapter.cancelled, isEmpty, reason: 'the stale id names an older ask');

      await service.handleEvent(<String, dynamic>{
        'type': 'device_event',
        'event': 'notification.withdraw',
        'event_id': 'evt-withdraw-current',
        'session_id': 's1',
        'payload': <String, dynamic>{
          'notification': <String, dynamic>{
            'instruction': 'withdraw',
            'event_id': 'ask-2',
            'request_id': 'r2',
            'kind': 'permission_request',
            'reason': 'resolved',
          },
        },
      });
      expect(adapter.cancelled, <int>[newerId]);
      expect(adapter.cancelledTags, <String?>['s1:permission_request@r2']);
    });

    testWidgets('an approval pressed on the notification reaches the ask responder', (tester) async {
      await mount(tester);
      // The action path is wired exactly as the bridge wires it: the router
      // answers through the pending ask, never from the notification payload.
      final responses = <NotificationActionIntent>[];
      DeviceSuspendedRequest? pending;
      final router = NotificationActionRouter(
        readPendingAsk: (sessionId, {deviceId}) => pending?.sessionId == sessionId ? pending : null,
        openSession: (payload) async => true,
        respondToAsk: (request, intent, payload) async {
          responses.add(intent);
          return true;
        },
        clock: () => DateTime.utc(2026, 1, 1, 12),
      );
      final events = StreamController<Map<String, dynamic>>.broadcast();
      addTearDown(events.close);
      final actionService = NotificationService(
        adapter: adapter,
        eventStreams: <Stream<Map<String, dynamic>>>[events.stream],
        copyResolver: (NotificationKind kind) => _copy,
        readPreferences: () => preferences,
        readPermission: () => permission,
        readPresence: () => presence,
        actionRouter: router,
        quietWindow: NotificationQuietWindow(duration: Duration.zero, clock: () => now),
        clock: () => now,
      );
      addTearDown(actionService.dispose);
      await actionService.start();
      await actionService.handleEvent(_permissionRequest());
      pending = DeviceSuspendedRequest.fromJson(<String, dynamic>{
        'request_id': 'r1',
        'session_id': 's1',
        'tool_name': 'shell',
        'permission_class': 'execute',
        'scope': 'once',
      });
      await actionService.handleEvent(_ask());
      final presented = adapter.shown.single;

      adapter.onResponse!(
        NotificationPlatformResponse(
          payload: presented.payload,
          actionId: NotificationAction.allowOnceId,
        ),
      );
      await tester.pump();

      expect(responses, <NotificationActionIntent>[NotificationActionIntent.allowOnce]);
    });

    testWidgets('real device_id envelopes approve and deny the exact Agent ask on desktop', (tester) async {
      await mount(tester);
      final asks = NotificationAskRegistry();
      final responded = <String>[];
      final router = NotificationActionRouter(
        readPendingAsk: asks.pendingFor,
        askRegistry: asks,
        openSession: (payload) async => true,
        respondToAsk: (request, intent, payload) async {
          responded.add('${payload.deviceId}|${request.sessionId}|${request.requestId}|${intent.name}');
          return true;
        },
        clock: () => now,
      );
      final desktop = NotificationService(
        adapter: adapter,
        eventStreams: const <Stream<Map<String, dynamic>>>[],
        copyResolver: (NotificationKind kind) => _copy,
        readPreferences: () => preferences,
        readPermission: () => permission,
        readPresence: () => presence,
        askRegistry: asks,
        actionRouter: router,
        quietWindow: NotificationQuietWindow(duration: Duration.zero, clock: () => now),
        clock: () => now,
      );
      addTearDown(desktop.dispose);
      await desktop.start();

      // Server gateway shape (server_sanad_gateway_platform.dart:934-936).
      final serverAsk = <String, dynamic>{
        'event': 'tool_permission_request',
        'event_id': 'evt-req-a',
        'session_id': 's1',
        'request_id': 'r-a',
        'device_id': 'dev-a',
        'hardware_id': 'hw-a',
        'payload': <String, dynamic>{
          'request_id': 'r-a',
          'session_id': 's1',
          'tool_name': 'shell',
          'permission_class': 'execute',
          'scope': 'once',
        },
      };
      // Local daemon shape (local_daemon_server_platform.dart:766-770).
      final localAsk = <String, dynamic>{
        'type': 'device_event',
        'message_type': 'event',
        'event': 'tool_permission_request',
        'event_id': 'evt-req-b',
        'session_id': 's1',
        'request_id': 'r-b',
        'device_id': 'dev-b',
        'hardware_id': 'hw-b',
        'payload': <String, dynamic>{
          'request_id': 'r-b',
          'session_id': 's1',
          'tool_name': 'shell',
          'permission_class': 'execute',
          'scope': 'once',
        },
      };
      Map<String, dynamic> dispatch(String eventId, String deviceId, String hardwareId, String requestId) =>
          <String, dynamic>{
            'type': 'device_event',
            'event': 'notification.dispatch',
            'event_id': eventId,
            'session_id': 's1',
            'device_id': deviceId,
            'hardware_id': hardwareId,
            'payload': <String, dynamic>{
              'notification': <String, dynamic>{
                'instruction': 'dispatch',
                'event_id': eventId,
                'request_id': requestId,
                'kind': 'permission_request',
                'urgency': 'high',
                'title': 'Approve',
                'body': 'Run ls',
                'deep_link': <String, dynamic>{'session_id': 's1', 'request_id': requestId},
                'expires_at': now.add(const Duration(minutes: 5)).toIso8601String(),
              },
            },
          };

      await desktop.handleEvent(serverAsk);
      await desktop.handleEvent(localAsk);
      await desktop.handleEvent(dispatch('evt-a', 'dev-a', 'hw-a', 'r-a'));
      final presentedA = adapter.shown.last;
      await desktop.handleEvent(dispatch('evt-b', 'dev-b', 'hw-b', 'r-b'));
      final presentedB = adapter.shown.last;

      // A desktop decision for an ask that is not pending answers nothing and
      // keeps the zero-wait path from opening a conversation.
      final unknown = await router.handle(
        NotificationPayload.fromEvent(dispatch('evt-x', 'dev-a', 'hw-a', 'r-unknown'))!,
        NotificationAction.allowOnceId,
      );
      expect(unknown, NotificationActionOutcome.stale);

      adapter.onResponse!(
        NotificationPlatformResponse(payload: presentedA.payload, actionId: NotificationAction.allowOnceId),
      );
      adapter.onResponse!(
        NotificationPlatformResponse(payload: presentedB.payload, actionId: NotificationAction.denyId),
      );
      await tester.pump();

      expect(responded, <String>[
        'dev-a|s1|r-a|allowOnce',
        'dev-b|s1|r-b|deny',
      ]);
    });

    testWidgets('an approval with no pending ask sends nothing', (tester) async {
      await mount(tester);
      final responses = <NotificationActionIntent>[];
      final router = NotificationActionRouter(
        readPendingAsk: (sessionId, {deviceId}) => null,
        openSession: (payload) async => true,
        respondToAsk: (request, intent, payload) async {
          responses.add(intent);
          return true;
        },
        clock: () => now,
      );
      final events = StreamController<Map<String, dynamic>>.broadcast();
      addTearDown(events.close);
      final staleService = NotificationService(
        adapter: adapter,
        eventStreams: <Stream<Map<String, dynamic>>>[events.stream],
        copyResolver: (NotificationKind kind) => _copy,
        readPreferences: () => preferences,
        readPermission: () => permission,
        readPresence: () => presence,
        actionRouter: router,
        quietWindow: NotificationQuietWindow(duration: Duration.zero, clock: () => now),
        clock: () => now,
      );
      addTearDown(staleService.dispose);
      await staleService.start();
      await staleService.handleEvent(_ask());
      final presented = adapter.shown.single;

      adapter.onResponse!(
        NotificationPlatformResponse(payload: presented.payload, actionId: NotificationAction.denyId),
      );
      await tester.pump();

      expect(responses, isEmpty);
    });

    testWidgets('does not raise anything after the service is disposed', (tester) async {
      await mount(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      final decision = await service.handleEvent(_ask());

      expect(decision, isNull);
      expect(adapter.shown, isEmpty);
    });
  });

  group('origin-first addressing', () {
    testWidgets('an instruction addressed to another instance is not shown', (tester) async {
      await mount(tester, clientInstanceId: _mine);

      final decision = await service.handleEvent(_ask(target: _toInstance(_other)));

      expect(decision!.outcome, NotificationDisplayOutcome.suppressedOtherTarget);
      expect(adapter.shown, isEmpty);
    });

    testWidgets('the escalation of the ask still reaches a device that ignored the origin step', (tester) async {
      await mount(tester, clientInstanceId: _mine);

      final origin = await service.handleEvent(_ask(eventId: 'ask-1', target: _toInstance(_other)));
      final escalation = await service.handleEvent(_ask(eventId: 'ask-1', target: _toAccount));

      expect(origin!.outcome, NotificationDisplayOutcome.suppressedOtherTarget);
      expect(
        escalation!.outcome,
        NotificationDisplayOutcome.display,
        reason: 'an ignored step must not consume the ask identity the escalation carries',
      );
      expect(adapter.shown, hasLength(1));
    });

    testWidgets('an instruction addressed to this instance is shown at once', (tester) async {
      await mount(tester, clientInstanceId: _mine);

      final decision = await service.handleEvent(_ask(target: _toInstance(_mine.toUpperCase())));

      expect(decision!.outcome, NotificationDisplayOutcome.display);
      expect(adapter.shown, hasLength(1));
    });

    testWidgets('an answer before the escalation leaves this device showing nothing', (tester) async {
      await mount(tester, clientInstanceId: _mine);
      await service.handleEvent(_permissionRequest());
      await service.handleEvent(_ask(eventId: 'ask-1', target: _toInstance(_other)));

      await service.handleEvent(<String, dynamic>{
        'type': 'device_event',
        'event': 'tool_permission_resolved',
        'event_id': 'evt-resolved',
        'session_id': 's1',
        'request_id': 'r1',
        'payload': <String, dynamic>{'request_id': 'r1', 'session_id': 's1'},
      });

      expect(adapter.shown, isEmpty);
      expect(adapter.cancelled, isEmpty);
    });

    testWidgets('an account step from an unattached origin reaches every device', (tester) async {
      await mount(tester, clientInstanceId: _mine);

      final decision = await service.handleEvent(_ask(target: _toAccount));

      expect(decision!.outcome, NotificationDisplayOutcome.display);
      expect(adapter.shown, hasLength(1));
    });

    testWidgets('an older Agent that names no target still reaches this device', (tester) async {
      await mount(tester, clientInstanceId: _mine);

      final decision = await service.handleEvent(_ask());

      expect(decision!.outcome, NotificationDisplayOutcome.display);
      expect(adapter.shown, hasLength(1));
    });

    testWidgets('an unknown target scope is kept rather than dropped', (tester) async {
      await mount(tester, clientInstanceId: _mine);

      final decision = await service.handleEvent(
        _ask(target: <String, dynamic>{'scope': 'future_scope'}),
      );

      expect(decision!.outcome, NotificationDisplayOutcome.display);
    });

    testWidgets('a client_instance target with no id is kept', (tester) async {
      await mount(tester, clientInstanceId: _mine);

      final decision = await service.handleEvent(
        _ask(target: <String, dynamic>{'scope': 'client_instance'}),
      );

      expect(decision!.outcome, NotificationDisplayOutcome.display);
    });

    testWidgets('a device that does not know its own instance id keeps every instruction', (tester) async {
      await mount(tester);

      final decision = await service.handleEvent(_ask(target: _toInstance(_other)));

      expect(decision!.outcome, NotificationDisplayOutcome.display);
      expect(adapter.shown, hasLength(1));
    });
  });

  group('identity and replay', () {
    testWidgets('a suppressed origin does not consume the ask, so the escalation displays later', (tester) async {
      await mount(tester, clientInstanceId: _mine);
      presence = const NotificationPresence(
        windowVisible: true,
        deviceId: 'd1',
        sessionId: 's1',
        requestId: 'r1',
        atEnd: true,
      );

      final origin = await service.handleEvent(_ask(eventId: 'ask-1', target: _toInstance(_mine)));
      expect(origin!.outcome, NotificationDisplayOutcome.suppressedOnScreen);
      expect(adapter.shown, isEmpty);

      presence = NotificationPresence.none;
      final escalation = await service.handleEvent(
        _ask(eventId: 'ask-1', target: _toAccount, step: 'escalation'),
      );

      expect(
        escalation!.outcome,
        NotificationDisplayOutcome.display,
        reason: 'a step nobody saw must not own the ask identity',
      );
      expect(adapter.shown, hasLength(1));
    });

    testWidgets('a live escalation is not mistaken for a replay after a connect', (tester) async {
      await mount(
        tester,
        clientInstanceId: _mine,
        quietWindowDuration: const Duration(seconds: 10),
      );
      service.onTransportConnected();

      final escalation = await service.handleEvent(
        _ask(eventId: 'ask-1', target: _toAccount, step: 'escalation'),
      );

      expect(
        escalation!.outcome,
        NotificationDisplayOutcome.display,
        reason: 'the 90-second step is sent once, so a replay window would lose it forever',
      );
      expect(adapter.shown, hasLength(1));
    });

    testWidgets('a replayed origin step after a connect stays silent', (tester) async {
      await mount(
        tester,
        clientInstanceId: _mine,
        quietWindowDuration: const Duration(seconds: 10),
      );
      service.onTransportConnected();

      final replay = await service.handleEvent(
        _ask(eventId: 'ask-1', target: _toInstance(_mine), step: 'origin'),
      );

      expect(replay!.outcome, NotificationDisplayOutcome.suppressedQuietWindow);
      expect(adapter.shown, isEmpty);
    });

    testWidgets('an ask that was shown is never shown twice by its escalation', (tester) async {
      await mount(tester, clientInstanceId: _mine);
      final origin = await service.handleEvent(_ask(eventId: 'ask-1', target: _toInstance(_mine)));
      expect(origin!.outcome, NotificationDisplayOutcome.display);

      final escalation = await service.handleEvent(
        _ask(eventId: 'ask-1', target: _toAccount, step: 'escalation'),
      );

      expect(escalation!.outcome, NotificationDisplayOutcome.dropDuplicate);
      expect(adapter.shown, hasLength(1));
    });

    testWidgets('an ask shown before a restart stays silent', (tester) async {
      await mount(tester, clientInstanceId: _mine, seenEventIds: {'ask-1'});

      final decision = await service.handleEvent(
        _ask(eventId: 'ask-1', target: _toAccount, step: 'escalation'),
      );

      expect(decision!.outcome, NotificationDisplayOutcome.dropDuplicate);
      expect(adapter.shown, isEmpty);
    });

    testWidgets('a result that was shown is never shown twice by its escalation', (tester) async {
      await mount(tester, clientInstanceId: _mine);
      final origin = await service.handleEvent(
        _ask(eventId: 'result-1', kind: 'completed', target: _toInstance(_mine)),
      );
      expect(origin!.outcome, NotificationDisplayOutcome.display);

      final escalation = await service.handleEvent(
        _ask(eventId: 'result-1', kind: 'completed', target: _toAccount, step: 'escalation'),
      );

      expect(escalation!.outcome, NotificationDisplayOutcome.dropDuplicate);
      expect(adapter.shown, hasLength(1));
    });

    testWidgets('a tagged finished-work result posts one native tray copy', (tester) async {
      final withdrawals = <Map<String, Object?>>[];
      await mount(tester, clientInstanceId: _mine, nativeCopy: true, withdrawals: withdrawals);
      final native = adapter as _NativeCopyAdapter;

      final decision = await service.handleEvent(
        _ask(eventId: 'result-1', kind: 'completed', target: _toInstance(_mine)),
      );

      expect(decision!.outcome, NotificationDisplayOutcome.display);
      expect(adapter.shown, isEmpty, reason: 'no second plugin copy may stack beside the relay tray entry');
      expect(native.nativeShown, hasLength(1));
      final request = native.nativeShown.single;
      expect(request.tag, 's1:completed@r1');
      expect(request.actions, isEmpty, reason: 'results carry no action buttons');
      expect(request.nativeEnvelope, isNotNull);
      expect(
        request.iosIdentifier,
        's1:completed',
        reason: 'iOS local copy shares the relay collapse key so no second entry stacks',
      );

      // The withdrawal retires the tagged copy (and any numeric-id copy a
      // fallback or older version left) by the same tag, and asks the mobile
      // transport to remove push copies of the result too.
      await service.handleEvent(_withdraw(eventId: 'result-1', requestId: 'r1', kind: 'completed'));
      expect(adapter.cancelledTags, contains('s1:completed@r1'));
      expect(withdrawals, hasLength(1));
      expect(withdrawals.single['kind'], 'completed');
      expect(withdrawals.single['event_id'], 'result-1');
      expect(withdrawals.single['request_id'], 'r1');
      expect(withdrawals.single['allow_whole_session'], isFalse);
    });

    testWidgets('an untagged result kind keeps the plugin copy', (tester) async {
      await mount(tester, clientInstanceId: _mine, nativeCopy: true);
      preferences = const NotificationPreferences(
        kindOverrides: <NotificationKind, bool>{NotificationKind.backgroundTaskDone: true},
      );
      final native = adapter as _NativeCopyAdapter;

      final decision = await service.handleEvent(
        _ask(eventId: 'bg-1', kind: 'background_task_done', target: _toInstance(_mine)),
      );

      expect(decision!.outcome, NotificationDisplayOutcome.display);
      expect(native.nativeShown, isEmpty);
      expect(adapter.shown, hasLength(1));
      expect(adapter.shown.single.tag, isNull);
    });

    testWidgets('a result scrolled out of view is not on screen', (tester) async {
      await mount(tester, clientInstanceId: _mine);
      presence = const NotificationPresence(
        windowVisible: true,
        deviceId: 'd1',
        sessionId: 's1',
        atEnd: false,
      );

      final decision = await service.handleEvent(
        _ask(eventId: 'result-1', kind: 'completed', target: _toInstance(_mine)),
      );

      expect(decision!.outcome, NotificationDisplayOutcome.display);
      expect(adapter.shown, hasLength(1));
    });

    testWidgets('a result shown before a restart stays silent and the seen memory is bounded', (tester) async {
      final seen = <String>{'evt-0', for (var i = 1; i < 128; i++) 'evt-$i', 'result-1'};
      await mount(tester, clientInstanceId: _mine, seenEventIds: seen);

      final replay = await service.handleEvent(
        _ask(eventId: 'result-1', kind: 'completed', target: _toAccount, step: 'escalation'),
      );
      expect(replay!.outcome, NotificationDisplayOutcome.dropDuplicate);
      expect(adapter.shown, isEmpty);

      // The oldest id was trimmed when the 129th was remembered, so its late
      // copy is eligible again; the newest still dedupes.
      final trimmed = await service.handleEvent(
        _ask(eventId: 'evt-0', kind: 'completed', target: _toAccount, step: 'escalation'),
      );
      expect(trimmed!.outcome, NotificationDisplayOutcome.display);
    });

    testWidgets('an answer retires the exact ask even if it was never shown', (tester) async {
      await mount(tester, clientInstanceId: _mine);

      await service.handleEvent(_withdraw(eventId: 'ask-1', requestId: 'r1'));
      final lateCopy = await service.handleEvent(
        _ask(eventId: 'ask-1', requestId: 'r1', target: _toAccount, step: 'escalation'),
      );

      expect(
        lateCopy!.outcome,
        NotificationDisplayOutcome.dropDuplicate,
        reason: 'the answer already ended this ask on this device',
      );
      expect(adapter.shown, isEmpty);

      final newer = await service.handleEvent(
        _ask(eventId: 'ask-2', requestId: 'r2', target: _toAccount, step: 'escalation'),
      );
      expect(newer!.outcome, NotificationDisplayOutcome.display);
      expect(adapter.shown, hasLength(1));
    });
  });

  group('per-device urgency ceiling on a real dispatch', () {
    testWidgets('a lowered kind reaches the platform at the ceiling, not the Agent value', (tester) async {
      await mount(tester);
      preferences = const NotificationPreferences().withKindUrgency(
        NotificationKind.permissionRequest,
        NotificationUrgency.normal,
      );

      final decision = await service.handleEvent(_ask());

      expect(decision!.shouldDisplay, isTrue);
      expect(
        adapter.shown.single.urgency,
        NotificationUrgency.normal,
        reason: 'the device ceiling is applied where every route converges',
      );
    });

    testWidgets('an untouched kind keeps the Agent urgency', (tester) async {
      await mount(tester);

      await service.handleEvent(_ask());

      expect(adapter.shown.single.urgency, NotificationUrgency.high);
    });
  });

  group('user test notification', () {
    testWidgets('runs the real pipeline and reaches the platform once', (tester) async {
      await mount(tester);

      final decision = await service.raiseTestNotification(title: 'Test title', body: 'Test body');

      expect(decision!.shouldDisplay, isTrue);
      expect(adapter.shown, hasLength(1));
      expect(adapter.shown.single.title, 'Test title');
      expect(adapter.shown.single.body, 'Test body');
      expect(adapter.shown.single.id, isNonZero);
    });

    testWidgets('a second press replaces the same banner instead of stacking', (tester) async {
      await mount(tester);

      await service.raiseTestNotification(title: 'First', body: 'One');
      await service.raiseTestNotification(title: 'Second', body: 'Two');

      expect(adapter.shown, hasLength(2));
      expect(adapter.shown.first.id, adapter.shown.last.id);
    });

    testWidgets('reports the user setting that suppresses it', (tester) async {
      await mount(tester);
      preferences = const NotificationPreferences().withKind(NotificationKind.completed, false);

      final decision = await service.raiseTestNotification(title: 'Test title', body: 'Test body');

      expect(decision!.outcome.name, 'suppressedDisabled');
      expect(adapter.shown, isEmpty);
    });

    testWidgets('reports a missing OS permission instead of pretending', (tester) async {
      await mount(tester);
      permission = NotificationPermissionStatus.denied;

      final decision = await service.raiseTestNotification(title: 'Test title', body: 'Test body');

      expect(decision!.outcome.name, 'suppressedPermission');
      expect(adapter.shown, isEmpty);
    });

    testWidgets('is not silenced by the post-connect quiet window', (tester) async {
      await mount(tester);
      service.onTransportConnected();

      final decision = await service.raiseTestNotification(title: 'Test title', body: 'Test body');

      expect(decision!.shouldDisplay, isTrue, reason: 'the user asked for this notification right now');
      expect(adapter.shown, hasLength(1));
    });

    testWidgets('reports a refused platform call as a failed presentation', (tester) async {
      await mount(tester);
      adapter.failShow = true;

      final decision = await service.raiseTestNotification(title: 'Test title', body: 'Test body');

      expect(decision!.outcome, NotificationDisplayOutcome.presentationFailed);
      expect(
        decision.shouldDisplay,
        isFalse,
        reason: 'the settings allowed it and the platform still refused, so nothing was shown',
      );
      expect(adapter.shown, isEmpty);
      expect(service.presentedCount, 0, reason: 'a failed call is not a presented notification');
    });

    testWidgets('an arrival the platform refuses is not reported as displayed', (tester) async {
      await mount(tester);
      adapter.failShow = true;

      final decision = await service.handleEvent(_ask());

      expect(decision!.outcome, NotificationDisplayOutcome.presentationFailed);
      expect(adapter.shown, isEmpty);
    });
  });
}

/// Matcher for the 31-bit notification id the collapse key derives.
final Matcher isNonZero = isNot(0);
