import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/turn_replay_actions.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_preferences_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';
import '../../helpers/pump_app.dart';

CanonicalEvent _rootEvent({
  String id = 'user-msg-1',
  String requestId = 'req-root-1',
  String messageId = 'msg-root-1',
  String turnId = 'turn-root-1',
}) {
  return CanonicalEvent(
    id: id,
    kind: EventKind.userMessage,
    text: 'Run the request',
    sessionId: 'session-1',
    timestamp: DateTime.utc(2026, 12, 17, 9, 59),
    metadata: {
      'request_id': requestId,
      'message_id': messageId,
      'turn_id': turnId,
      'input_kind': 'root_turn',
      'history_status': 'active',
      'replay_eligible': true,
    },
  );
}

CanonicalEvent _failedEvent({
  bool retryable = true,
  List<String> actions = const ['retry', 'change_provider'],
  String? providerMessage = 'Invalid request: the request envelope was rejected.',
}) {
  return CanonicalEvent(
    id: 'failed-1',
    kind: EventKind.error,
    status: EventStatus.error,
    text: 'Provider request failed.',
    timestamp: DateTime.utc(2026, 12, 17, 10),
    metadata: {
      'display_kind': 'failed_turn',
      'request_id': 'req-root-1',
      'message_id': 'failed-1',
      'turn_id': 'turn-root-1',
      'replies_to_message_id': 'msg-root-1',
      'provider_instance_id': 'provider-1',
      'provider_display_name': 'Provider One',
      'model': 'model-1',
      'reason': 'invalid_request',
      'retryable': retryable,
      'title': 'Provider request failed',
      'message': 'Provider request failed.',
      'provider_message': ?providerMessage,
      'actions': actions,
    },
  );
}

void main() {
  group('failed_turn mapping', () {
    final mapper = UnifiedDeviceMapper();
    const metadata = <String, dynamic>{
      'display_kind': 'failed_turn',
      'message_id': 'failed-1',
      'turn_id': 'turn-1',
      'history_status': 'active',
      'request_id': 'req-1',
      'replies_to_message_id': 'root-1',
      'provider_instance_id': 'inst-1',
      'provider_display_name': 'Provider One',
      'model': 'model-1',
      'reason': 'invalid_request',
      'retryable': true,
      'title': 'Provider request failed',
      'message': 'Provider request failed.',
      'provider_message': 'Invalid request: the request envelope was rejected.',
      'actions': ['retry', 'change_provider'],
      'created_at': '2026-12-17T10:00:00+02:00',
    };

    test('maps live failed_turn with descriptor and root identity', () {
      final event = mapper.mapLiveEvent({
        'type': 'failed_turn',
        'id': 'failed-1',
        'sender': 'ai',
        'content': 'Provider request failed.',
        'created_at': '2026-12-17T08:00:00.000Z',
        'request_id': 'req-1',
        'message_id': 'failed-1',
        'turn_id': 'turn-1',
        'replies_to_message_id': 'root-1',
        'provider_instance_id': 'inst-1',
        'provider_display_name': 'Provider One',
        'model': 'model-1',
        'reason': 'invalid_request',
        'retryable': true,
        'title': 'Provider request failed',
        'message': 'Provider request failed.',
        'provider_message': 'Invalid request: the request envelope was rejected.',
        'actions': ['retry', 'change_provider'],
        'metadata': metadata,
      })!;

      expect(event.kind, EventKind.error);
      expect(event.status, EventStatus.error);
      expect(event.isFailedTurn, isTrue);
      expect(event.id, 'failed-1');
      expect(event.requestId, 'req-1');
      expect(event.messageId, 'failed-1');
      expect(event.turnId, 'turn-1');
      expect(event.repliesToMessageId, 'root-1');
      expect(event.failedTurnTitle, 'Provider request failed');
      expect(event.failedTurnMessage, 'Provider request failed.');
      expect(
        event.failedTurnProviderMessage,
        'Invalid request: the request envelope was rejected.',
      );
      expect(event.failedTurnProviderInstanceId, 'inst-1');
      expect(event.failedTurnProviderDisplayName, 'Provider One');
      expect(event.failedTurnModel, 'model-1');
      expect(event.failedTurnReason, 'invalid_request');
      expect(event.failedTurnRetryable, isTrue);
      expect(event.failedTurnActions, ['retry', 'change_provider']);
      expect(event.timestamp, DateTime.utc(2026, 12, 17, 8));
    });

    test('maps history failed_turn row with descriptor and metadata', () {
      final event = mapper.mapHistory([
        {
          'id': 2,
          'sender': 'ai',
          'type': 'failed_turn',
          'content': 'Provider request failed.',
          'created_at': '2026-12-17T08:00:00.000Z',
          'request_id': 'req-1',
          'message_id': 'failed-1',
          'turn_id': 'turn-1',
          'replies_to_message_id': 'root-1',
          'provider_instance_id': 'inst-1',
          'provider_display_name': 'Provider One',
          'model': 'model-1',
          'reason': 'invalid_request',
          'retryable': true,
          'title': 'Provider request failed',
          'message': 'Provider request failed.',
          'provider_message': 'Invalid request: the request envelope was rejected.',
          'actions': ['retry', 'change_provider'],
          'metadata': metadata,
        },
      ]).single;

      expect(event.isFailedTurn, isTrue);
      expect(event.kind, EventKind.error);
      expect(event.id, 'failed-1');
      expect(event.requestId, 'req-1');
      expect(event.repliesToMessageId, 'root-1');
      expect(event.failedTurnMessage, 'Provider request failed.');
      expect(event.failedTurnActions, ['retry', 'change_provider']);
      expect(event.metadata?['display_kind'], 'failed_turn');
    });

    test('ignores an unknown newer history row type without failing', () {
      final rows = mapper.mapHistory([
        {
          'id': 1,
          'type': 'future_additive_row',
          'content': 'ignored',
          'created_at': '2026-12-17T08:00:00.000Z',
          'metadata': const <String, dynamic>{},
        },
        {
          'id': 2,
          'type': 'user_message',
          'content': 'Next message',
          'created_at': '2026-12-17T08:01:00.000Z',
          'request_id': 'req-1',
          'message_id': 'root-1',
          'turn_id': 'turn-1',
          'input_kind': 'root_turn',
          'history_status': 'active',
          'replay_eligible': true,
          'metadata': const <String, dynamic>{},
        },
      ]);

      expect(rows, hasLength(1));
      expect(rows.single.kind, EventKind.userMessage);
      expect(rows.single.messageId, 'root-1');
    });
  });

  test('failed turn root is latest only for its latest active root', () {
    final root = _rootEvent();
    final failed = _failedEvent();
    expect(failedTurnRootIsLatest([root, failed], failed), isTrue);
    expect(
      failedTurnRootIsLatest([root, failed], failed, hasNewerHistory: true),
      isFalse,
    );

    final newerRoot = _rootEvent(
      id: 'user-msg-2',
      requestId: 'req-root-2',
      messageId: 'msg-root-2',
      turnId: 'turn-root-2',
    );
    expect(failedTurnRootIsLatest([root, failed, newerRoot], failed), isFalse);

    final wrongRoot = _failedEvent().copyWith(
      metadata: {..._failedEvent().metadata!, 'replies_to_message_id': 'other'},
    );
    expect(failedTurnRootIsLatest([root, failed], wrongRoot), isFalse);
  });

  group('failed_turn timeline', () {
    test('keeps failed turn as a stable standalone terminal row', () {
      final root = _rootEvent();
      final failed = _failedEvent();
      final items = projectConversationTimeline([root, failed]);
      expect(items, hasLength(2));
      expect(items[1].event.id, 'failed-1');
      expect(items[1].isToolGroup, isFalse);
      expect(items[1].events.single.isFailedTurn, isTrue);
      expect(
        resolveCurrentActivity([root, failed], activityEligible: true),
        isNull,
      );

      final reused = projectConversationTimeline(
        [root, failed],
        previousItems: items,
      );
      expect(identical(reused[1], items[1]), isTrue);
    });
  });

  group('TurnReplayActions failed turn', () {
    late FakeSanadSocketService socket;
    late FakeDeviceRepository agentRepository;
    late FakeDeviceClientRegistry agentClientRegistry;
    late TestDeviceCubit agentCubit;
    late FakeConversationRepository conversationRepository;
    late SessionCubit sessionCubit;
    late SessionMessagesCubit sessionMessagesCubit;
    late DeviceConfig agent;
    late Session session;

    setUp(() async {
      await GetIt.instance.reset();
      GetIt.instance.registerSingleton<String>(
        'hardware-1',
        instanceName: 'hardwareId',
      );
      socket = FakeSanadSocketService();
      agentRepository = FakeDeviceRepository();
      agentClientRegistry = FakeDeviceClientRegistry();
      agentCubit = TestDeviceCubit(
        socketService: socket,
        agentRepository: agentRepository,
        agentClientRegistry: agentClientRegistry,
      );
      conversationRepository = FakeConversationRepository();
      agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
      agentRepository.seedAgents([agent], activeAgentId: agent.id);
      agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));

      session = Session(
        id: 'session-1',
        title: 'Session 1',
        deviceId: agent.id,
        createdAt: DateTime.utc(2026, 12, 17),
        updatedAt: DateTime.utc(2026, 12, 17),
        model: 'model-old',
        modelProvider: 'provider-old',
        historyRevision: 21,
      );
      conversationRepository.seedSessions(agent, [session]);
      sessionCubit = SessionCubit(
        agentCubit: agentCubit,
        socketService: socket,
        conversationRepository: conversationRepository,
      );
      sessionMessagesCubit = SessionMessagesCubit(
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        conversationRepository: conversationRepository,
        preferencesRepository: FakeDevicePreferencesRepository(),
      );
      await sessionCubit.selectSession(session);
    });

    tearDown(() async {
      await sessionMessagesCubit.close();
      await sessionCubit.close();
      await agentCubit.close();
      await conversationRepository.dispose();
      socket.dispose();
      await GetIt.instance.reset();
    });

    Future<BuildContext> pumpContext(WidgetTester tester) async {
      await pumpTestApp(
        tester,
        child: const Scaffold(body: Text('ready')),
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        sessionMessagesCubit: sessionMessagesCubit,
      );
      return tester.element(find.text('ready'));
    }

    testWidgets(
      'Change model/provider cancel updates no route and sends no replay',
      (tester) async {
        final context = await pumpContext(tester);
        final pending = <bool>[];
        final errors = <String>[];

        await TurnReplayActions.runFailedTurnChangeRouteAndReplay(
          context: context,
          messagesCubit: sessionMessagesCubit,
          event: _failedEvent(),
          expectedHistoryRevision: 21,
          pickRoute: (_) async => null,
          onPendingChanged: pending.add,
          isMounted: () => context.mounted,
          onError: errors.add,
        );

        expect(conversationRepository.updatedSessionPreferences, isEmpty);
        expect(conversationRepository.replayRequests, isEmpty);
        expect(pending, isEmpty);
        expect(errors, isEmpty);
      },
    );

    testWidgets(
      'Change model/provider updates the route then replays with selected '
      'provider_instance_id and model_id',
      (tester) async {
        final context = await pumpContext(tester);
        final pending = <bool>[];
        final errors = <String>[];

        await TurnReplayActions.runFailedTurnChangeRouteAndReplay(
          context: context,
          messagesCubit: sessionMessagesCubit,
          event: _failedEvent(),
          expectedHistoryRevision: 21,
          pickRoute: (_) async => (providerId: 'provider-new', modelId: 'model-new'),
          onPendingChanged: pending.add,
          isMounted: () => context.mounted,
          onError: errors.add,
        );

        expect(errors, isEmpty);
        expect(pending, [true, false]);
        expect(conversationRepository.updatedSessionPreferences, hasLength(1));
        final preference = conversationRepository.updatedSessionPreferences.single;
        expect(preference['provider_id'], 'provider-new');
        expect(preference['model'], 'model-new');

        expect(conversationRepository.replayRequests, hasLength(1));
        final replay = conversationRepository.replayRequests.single;
        expect(replay['target_request_id'], 'req-root-1');
        expect(replay['target_message_id'], 'msg-root-1');
        expect(replay['target_turn_id'], 'turn-root-1');
        expect(replay['expected_history_revision'], 21);
        expect(replay['action'], TurnReplayAction.retry);
        expect(replay['provider_instance_id'], 'provider-new');
        expect(replay['model_id'], 'model-new');
        expect(replay['message'], isNull);
        expect(replay['attachment_edits'], isNull);
      },
    );

    testWidgets(
      'Retry retries once with the new history revision after a mismatch',
      (tester) async {
        final context = await pumpContext(tester);
        conversationRepository.replayResults.addAll(const [
          TurnReplayResult(
            outcome: 'history_revision_mismatch',
            safety: TurnReplaySafety.safe,
            requiresConfirmation: false,
            historyRevision: 42,
          ),
          TurnReplayResult(
            outcome: 'accepted',
            safety: TurnReplaySafety.safe,
            requiresConfirmation: false,
          ),
        ]);
        final errors = <String>[];
        final event = _failedEvent();

        await TurnReplayActions.run(
          context: context,
          messagesCubit: sessionMessagesCubit,
          event: event,
          request: TurnReplayRequest.forFailedTurn(
            event,
            expectedHistoryRevision: 21,
          ),
          onPendingChanged: (_) {},
          isMounted: () => context.mounted,
          onError: errors.add,
        );

        expect(errors, isEmpty);
        expect(conversationRepository.replayRequests, hasLength(2));
        expect(
          conversationRepository.replayRequests.first['expected_history_revision'],
          21,
        );
        expect(
          conversationRepository.replayRequests.last['expected_history_revision'],
          42,
        );
        expect(
          conversationRepository.replayRequests.last['target_request_id'],
          'req-root-1',
        );
      },
    );

    testWidgets(
      'Retry sends the failed-card latest-root precondition on the revision '
      'retry',
      (tester) async {
        final context = await pumpContext(tester);
        conversationRepository.replayResults.addAll(const [
          TurnReplayResult(
            outcome: 'history_revision_mismatch',
            safety: TurnReplaySafety.safe,
            requiresConfirmation: false,
            historyRevision: 42,
          ),
          TurnReplayResult(
            outcome: 'not_latest_turn',
            safety: TurnReplaySafety.safe,
            requiresConfirmation: false,
          ),
        ]);
        final errors = <String>[];
        final event = _failedEvent();

        await TurnReplayActions.run(
          context: context,
          messagesCubit: sessionMessagesCubit,
          event: event,
          request: TurnReplayRequest.forFailedTurn(
            event,
            expectedHistoryRevision: 21,
          ),
          onPendingChanged: (_) {},
          isMounted: () => context.mounted,
          onError: errors.add,
        );

        expect(errors, hasLength(1));
        expect(conversationRepository.replayRequests, hasLength(2));
        expect(
          conversationRepository.replayRequests.first['require_latest_root'],
          isTrue,
        );
        expect(
          conversationRepository.replayRequests.last['require_latest_root'],
          isTrue,
        );
      },
    );
  });
}
