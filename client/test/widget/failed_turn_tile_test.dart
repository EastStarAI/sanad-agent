import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_picker_dialog.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/failed_turn_tile.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';

class _FakeProviderClient extends ProviderSetupClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    return const ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-new',
          displayName: 'Provider New',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'model-new')],
        ),
      ],
      recent: [],
    );
  }

  @override
  Stream<ModelCacheUpdateEvent> get modelUpdates => const Stream<ModelCacheUpdateEvent>.empty();

  @override
  Future<List<RecentModelDto>> modelRecentList({DeviceConfig? agent}) async => const [];

  @override
  Future<void> modelRecentRecord({
    required String providerInstanceId,
    required String modelId,
    DeviceConfig? agent,
  }) async {}

  @override
  Future<ProviderUsageSupportDto> usageSupport({
    required List<String> providerInstanceIds,
    DeviceConfig? agent,
  }) async => const ProviderUsageSupportDto(support: {});

  @override
  Future<ProviderUsageResultDto> usageGet({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async => const ProviderUsageResultDto(status: 'unavailable');
}

CanonicalEvent _failedEvent({
  String id = 'failed-1',
  bool retryable = true,
  List<String> actions = const ['retry', 'change_provider'],
  String reason = 'invalid_request',
  String? title = 'Provider request failed',
  String message = 'The provider rejected the request.',
  String? providerMessage = 'Rate limit exceeded for this model.',
  String requestId = 'req-root-1',
  String turnId = 'turn-root-1',
  String rootMessageId = 'msg-root-1',
}) {
  return CanonicalEvent(
    id: id,
    kind: EventKind.error,
    status: EventStatus.error,
    text: message,
    timestamp: DateTime.utc(2026, 12, 17, 10),
    metadata: {
      'display_kind': 'failed_turn',
      'request_id': requestId,
      'message_id': id,
      'turn_id': turnId,
      'replies_to_message_id': rootMessageId,
      'provider_instance_id': 'provider-1',
      'provider_display_name': 'Provider One',
      'model': 'model-1',
      'reason': reason,
      'retryable': retryable,
      'title': ?title,
      'message': message,
      'provider_message': ?providerMessage,
      'actions': actions,
    },
  );
}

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

void main() {
  group('FailedTurnTile', () {
    testWidgets('shows daemon message primary and provider message secondary', (
      tester,
    ) async {
      final event = _failedEvent(title: null);
      await pumpTestApp(
        tester,
        child: FailedTurnTile(
          event: event,
          isLatestRoot: true,
          onRetry: () async {},
          onChangeModelProvider: () async {},
        ),
      );

      expect(find.byKey(const Key('failed_turn_card_failed-1')), findsOneWidget);
      expect(find.text('Turn failed'), findsOneWidget);
      expect(
        find.byKey(const Key('failed_turn_message_failed-1')),
        findsOneWidget,
      );
      expect(find.text('The provider rejected the request.'), findsOneWidget);
      expect(find.text('Provider message'), findsOneWidget);
      expect(
        find.text('Rate limit exceeded for this model.'),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('failed_turn_retry_button_failed-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const Key('failed_turn_change_provider_button_failed-1'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('invokes Retry and Change model/provider callbacks', (
      tester,
    ) async {
      var retries = 0;
      var changes = 0;
      await pumpTestApp(
        tester,
        child: FailedTurnTile(
          event: _failedEvent(),
          isLatestRoot: true,
          onRetry: () async {
            retries += 1;
          },
          onChangeModelProvider: () async {
            changes += 1;
          },
        ),
      );

      await tester.tap(
        find.byKey(const Key('failed_turn_retry_button_failed-1')),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(
          const Key('failed_turn_change_provider_button_failed-1'),
        ),
      );
      await tester.pump();

      expect(retries, 1);
      expect(changes, 1);
    });

    testWidgets(
      'older failed cards stay read-only with a localized unavailable '
      'tooltip and label',
      (tester) async {
        var retries = 0;
        var changes = 0;
        await pumpTestApp(
          tester,
          child: FailedTurnTile(
            event: _failedEvent(),
            isLatestRoot: false,
            onRetry: () async {
              retries += 1;
            },
            onChangeModelProvider: () async {
              changes += 1;
            },
          ),
        );

        const unavailable =
            'Only the latest failed turn can be retried or rerun with '
            'another model.';
        expect(
          find.byKey(const Key('failed_turn_retry_button_failed-1')),
          findsNothing,
        );
        expect(
          find.byKey(
            const Key('failed_turn_change_provider_button_failed-1'),
          ),
          findsNothing,
        );
        expect(
          find.byKey(
            const Key('failed_turn_actions_unavailable_failed-1'),
          ),
          findsOneWidget,
        );
        expect(find.text(unavailable), findsOneWidget);
        expect(find.byTooltip(unavailable), findsOneWidget);
        expect(retries, 0);
        expect(changes, 0);
      },
    );

    testWidgets(
      'shows and dispatches Retry for a non-retryable failure class',
      (tester) async {
        var retries = 0;
        await pumpTestApp(
          tester,
          child: FailedTurnTile(
            event: _failedEvent(
              reason: 'auth',
              retryable: false,
              actions: const ['change_provider', 'open_provider_settings'],
            ),
            isLatestRoot: true,
            onRetry: () async {
              retries += 1;
            },
            onChangeModelProvider: () async {},
          ),
        );

        expect(
          find.byKey(const Key('failed_turn_retry_button_failed-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const Key('failed_turn_change_provider_button_failed-1'),
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('failed_turn_retry_button_failed-1')),
        );
        await tester.pump();
        expect(retries, 1);
      },
    );

    testWidgets(
      'shows Retry without adding Change provider when its action is absent',
      (tester) async {
        await pumpTestApp(
          tester,
          child: FailedTurnTile(
            event: _failedEvent(
              reason: 'auth',
              retryable: false,
              actions: const [],
            ),
            isLatestRoot: true,
            onRetry: () async {},
            onChangeModelProvider: () async {},
          ),
        );

        expect(
          find.byKey(const Key('failed_turn_retry_button_failed-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const Key('failed_turn_change_provider_button_failed-1'),
          ),
          findsNothing,
        );
      },
    );

    testWidgets('renders Arabic localized labels', (tester) async {
      await pumpTestApp(
        tester,
        locale: const Locale('ar'),
        child: FailedTurnTile(
          event: _failedEvent(title: null),
          isLatestRoot: true,
          onRetry: () async {},
          onChangeModelProvider: () async {},
        ),
      );

      expect(find.text('فشلت الجولة'), findsOneWidget);
      expect(find.text('رسالة المزوّد'), findsOneWidget);
      expect(find.text('إعادة محاولة الجولة'), findsOneWidget);
      expect(find.text('تغيير النموذج/المزوّد'), findsOneWidget);
    });

    testWidgets('an older failed card stays read-only in Arabic', (
      tester,
    ) async {
      final ar = lookupAppLocalizations(const Locale('ar'));
      var retries = 0;
      var changes = 0;
      await pumpTestApp(
        tester,
        locale: const Locale('ar'),
        child: FailedTurnTile(
          event: _failedEvent(),
          isLatestRoot: false,
          onRetry: () async {
            retries += 1;
          },
          onChangeModelProvider: () async {
            changes += 1;
          },
        ),
      );

      expect(
        find.byKey(const Key('failed_turn_retry_button_failed-1')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('failed_turn_change_provider_button_failed-1')),
        findsNothing,
      );
      expect(find.text(ar.failedTurnActionsUnavailable), findsOneWidget);
      expect(retries, 0);
      expect(changes, 0);
    });
  });

  group('BrainActivityView failed turn', () {
    late FakeSanadSocketService socket;
    late FakeDeviceRepository agentRepository;
    late FakeDeviceClientRegistry agentClientRegistry;
    late TestDeviceCubit agentCubit;
    late DeviceCapabilitiesStore capabilities;
    late FakeConversationRepository conversationRepository;
    late SessionCubit sessionCubit;
    late SessionMessagesCubit sessionMessagesCubit;
    late DeviceConfig agent;
    late StreamController<List<CanonicalEvent>> messagesController;
    late _FakeProviderClient providerClient;
    late ProviderUsageCubit providerUsageCubit;

    setUp(() async {
      await GetIt.instance.reset();
      GetIt.instance.registerSingleton<String>(
        'hardware-1',
        instanceName: 'hardwareId',
      );
      providerClient = _FakeProviderClient();
      GetIt.instance.registerSingleton<ProviderSetupClient>(providerClient);
      providerUsageCubit = ProviderUsageCubit(
        client: providerClient,
        localDeviceId: 'hardware-1',
      );
      GetIt.instance.registerSingleton<ProviderUsageCubit>(providerUsageCubit);
      socket = FakeSanadSocketService();
      agentRepository = FakeDeviceRepository();
      agentClientRegistry = FakeDeviceClientRegistry();
      agentCubit = TestDeviceCubit(
        socketService: socket,
        agentRepository: agentRepository,
        agentClientRegistry: agentClientRegistry,
      );
      final resolver = createTestResolver(
        cloudSocket: socket,
        localSocket: socket,
      );
      capabilities = DeviceCapabilitiesStore(resolver);
      conversationRepository = FakeConversationRepository();
      agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
      agentRepository.seedAgents([agent], activeAgentId: agent.id);
      agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));

      final session = Session(
        id: 'session-1',
        title: 'Session 1',
        deviceId: agent.id,
        createdAt: DateTime.utc(2026, 12, 17),
        updatedAt: DateTime.utc(2026, 12, 17),
        model: 'model-session',
        modelProvider: 'provider-session',
        historyRevision: 11,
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
      messagesController = StreamController<List<CanonicalEvent>>.broadcast();
    });

    tearDown(() async {
      BrainActivityView.debugOnReplayError = null;
      ToastUtils.debugOnShowError = null;
      await messagesController.close();
      await sessionMessagesCubit.close();
      await sessionCubit.close();
      await agentCubit.close();
      capabilities.dispose();
      await providerUsageCubit.close();
      await conversationRepository.dispose();
      socket.dispose();
      await GetIt.instance.reset();
    });

    Future<void> pumpFailedView(
      WidgetTester tester, {
      required List<CanonicalEvent> messages,
      bool hasNewerHistory = false,
    }) async {
      await pumpTestApp(
        tester,
        child: BrainActivityView(
          messagesStream: messagesController.stream,
          initialMessages: messages,
          onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
          sessionId: 'session-1',
          composerSessionId: 'session-1',
          visualState: ConversationVisualState.activeSession,
          hasNewerHistory: hasNewerHistory,
        ),
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        sessionMessagesCubit: sessionMessagesCubit,
        capabilities: capabilities,
        wrapWithToastification: true,
      );
      await tester.pumpAndSettle();
    }

    testWidgets('Retry dispatches replay with root ids and history revision', (
      tester,
    ) async {
      await pumpFailedView(
        tester,
        messages: [_rootEvent(), _failedEvent(title: null)],
      );

      expect(find.byKey(const Key('failed_turn_card_failed-1')), findsOneWidget);
      expect(find.text('Error'), findsNothing);
      expect(find.text('The provider rejected the request.'), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('failed_turn_retry_button_failed-1')),
      );
      await tester.pumpAndSettle();

      expect(conversationRepository.replayRequests, hasLength(1));
      final request = conversationRepository.replayRequests.single;
      expect(request['session_id'], 'session-1');
      expect(request['target_request_id'], 'req-root-1');
      expect(request['target_message_id'], 'msg-root-1');
      expect(request['target_turn_id'], 'turn-root-1');
      expect(request['expected_history_revision'], 11);
      expect(request['action'], TurnReplayAction.retry);
      expect(request['message'], isNull);
      expect(request['attachment_edits'], isNull);
    });

    testWidgets(
      'Change model/provider selects route then replays with the selected '
      'provider instance and model',
      (tester) async {
        await pumpFailedView(
          tester,
          messages: [_rootEvent(), _failedEvent(title: null)],
        );

        await tester.tap(
          find.byKey(
            const Key('failed_turn_change_provider_button_failed-1'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ModelPickerDialog), findsOneWidget);

        await tester.tap(find.text('model-new'));
        await tester.pumpAndSettle();
        expect(find.byType(ModelPickerDialog), findsNothing);

        expect(
          conversationRepository.updatedSessionPreferences,
          hasLength(1),
        );
        final preference = conversationRepository.updatedSessionPreferences.single;
        expect(preference['provider_id'], 'provider-new');
        expect(preference['model'], 'model-new');

        expect(conversationRepository.replayRequests, hasLength(1));
        final replay = conversationRepository.replayRequests.single;
        expect(replay['target_request_id'], 'req-root-1');
        expect(replay['target_message_id'], 'msg-root-1');
        expect(replay['target_turn_id'], 'turn-root-1');
        expect(replay['expected_history_revision'], 11);
        expect(replay['action'], TurnReplayAction.retry);
        expect(replay['provider_instance_id'], 'provider-new');
        expect(replay['model_id'], 'model-new');
      },
    );

    testWidgets('older failed root hides Retry and Change model/provider', (
      tester,
    ) async {
      await pumpFailedView(
        tester,
        messages: [
          _rootEvent(),
          _failedEvent(),
          _rootEvent(
            id: 'user-msg-2',
            requestId: 'req-root-2',
            messageId: 'msg-root-2',
            turnId: 'turn-root-2',
          ),
        ],
      );

      expect(
        find.byKey(const Key('failed_turn_retry_button_failed-1')),
        findsNothing,
      );
      expect(
        find.byKey(
          const Key('failed_turn_change_provider_button_failed-1'),
        ),
        findsNothing,
      );
      expect(
        find.byKey(const Key('failed_turn_actions_unavailable_failed-1')),
        findsOneWidget,
      );
    });

    testWidgets('non-retryable failed root still dispatches Retry', (
      tester,
    ) async {
      await pumpFailedView(
        tester,
        messages: [
          _rootEvent(),
          _failedEvent(
            reason: 'auth',
            retryable: false,
            actions: const ['change_provider', 'open_provider_settings'],
          ),
        ],
      );

      await tester.tap(
        find.byKey(const Key('failed_turn_retry_button_failed-1')),
      );
      await tester.pumpAndSettle();

      expect(conversationRepository.replayRequests, hasLength(1));
      final request = conversationRepository.replayRequests.single;
      expect(request['target_request_id'], 'req-root-1');
      expect(request['target_message_id'], 'msg-root-1');
      expect(request['action'], TurnReplayAction.retry);
    });
  });
}
