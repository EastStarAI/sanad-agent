import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/timeline_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/utils/timeline_apply_plan.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';

class _StoreBackedRepository extends FakeConversationRepository {
  _StoreBackedRepository(this.store);
  final DeviceConversationStore store;

  @override
  Stream<List<CanonicalEvent>> watchMessages(DeviceConfig agent) =>
      store.messages;

  @override
  List<CanonicalEvent> currentMessages(DeviceConfig agent) =>
      store.currentMessages;
}

class _CubitTimelineHost extends StatefulWidget {
  const _CubitTimelineHost({required this.cubit});
  final SessionMessagesCubit cubit;

  @override
  State<_CubitTimelineHost> createState() => _CubitTimelineHostState();
}

class _CubitTimelineHostState extends State<_CubitTimelineHost> {
  late final Stream<List<CanonicalEvent>> _messagesStream;

  @override
  void initState() {
    super.initState();
    _messagesStream = widget.cubit.stream.map((state) => state.messages);
  }

  @override
  Widget build(BuildContext context) {
    return BrainActivityView(
      messagesStream: _messagesStream,
      initialMessages: widget.cubit.state.messages,
      onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
      sessionId: 'session-1',
      composerSessionId: 'session-1',
    );
  }
}

CanonicalEvent _answer(
  int index, {
  EventStatus status = EventStatus.done,
  String? text,
}) => CanonicalEvent(
  id: 'answer-$index',
  kind: EventKind.finalAnswer,
  status: status,
  text: text ?? 'answer-$index',
  timestamp: DateTime.utc(2026, 12, 17, 0, 0, index),
  sessionId: 'session-1',
);

CanonicalEvent _tool(String id, {EventStatus status = EventStatus.running}) =>
    CanonicalEvent(
      id: id,
      kind: EventKind.toolCall,
      status: status,
      timestamp: DateTime.utc(2026, 12, 17, 1),
      sessionId: 'session-1',
      tool: <String, dynamic>{'name': 'read_file', 'input': <String, dynamic>{'path': '/tmp/$id'}},
    );

void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry clientRegistry;
  late TestDeviceCubit agentCubit;
  late DeviceCapabilitiesStore capabilities;
  late DeviceConnectionCoordinator resolver;
  late DeviceConversationStore store;
  late _StoreBackedRepository conversationRepository;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit messagesCubit;
  late DeviceConfig agent;
  late List<TimelineApplyPlan> plans;

  setUp(() {
    socket = FakeSanadSocketService();
    agentRepository = FakeDeviceRepository();
    clientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: clientRegistry,
    );
    resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    capabilities = DeviceCapabilitiesStore(resolver);
    store = DeviceConversationStore();
    conversationRepository = _StoreBackedRepository(store);
    agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    plans = <TimelineApplyPlan>[];
    timelineApplyPlanObserver = plans.add;
  });

  tearDown(() async {
    timelineApplyPlanObserver = null;
    await messagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    await conversationRepository.dispose();
    store.dispose();
    capabilities.dispose();
    resolver.dispose();
    socket.dispose();
  });

  testWidgets(
    'real store to cubit to view shares snapshots and reports fallback reasons',
    (tester) async {
      store.activateSession('session-1');
      store.setHistory(List<CanonicalEvent>.generate(65, _answer));
      await pumpTestApp(
        tester,
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        sessionMessagesCubit: messagesCubit,
        capabilities: capabilities,
        child: SizedBox(
          width: 800,
          height: 600,
          child: _CubitTimelineHost(cubit: messagesCubit),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(messagesCubit.state.messages.length, 65);

      Future<void> deliver(VoidCallback update) async {
        await tester.runAsync(() async {
          update();
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
      }

      final countBeforeTool = plans.length;
      await deliver(() => store.apply(_tool('tool-1')));
      expect(store.currentMessages.length, 66);
      expect(messagesCubit.state.messages.length, 66);
      expect(find.byType(BrainActivityView), findsOneWidget);
      expect(plans.length, greaterThan(countBeforeTool));
      final afterFirstTool = plans.last;
      expect(afterFirstTool.work.fastPath, TimelineFastPath.newItemAppend);
      expect(afterFirstTool.work.fallbackReason, isNull);
      final firstToolItems =
          afterFirstTool.items as TimelineSnapshot<ConversationTimelineItem>;
      expect(firstToolItems.length, 66);
      expect(firstToolItems.directoryCopyEntries, 2);

      final countBeforeSecond = plans.length;
      await deliver(() => store.apply(_tool('tool-2')));
      expect(messagesCubit.state.messages.length, 67);
      expect(plans.length, greaterThan(countBeforeSecond));
      final afterSecondTool = plans.last;
      expect(afterSecondTool.work.fastPath, TimelineFastPath.newItemAppend);
      expect(afterSecondTool.work.fallbackReason, isNull);
      expect(afterSecondTool.work.eventIdIndexBuilds, 0);
      expect(afterSecondTool.work.eventIdIndexExtends, greaterThan(0));
      expect(afterSecondTool.work.itemIndexExtends, greaterThan(0));
      expect(afterSecondTool.work.previousIdSetRebuilt, isFalse);
      expect(
        afterSecondTool.work.snapshotDirectoryCopies,
        afterSecondTool.work.nextSnapshotLogicalDirectoryEntries,
      );
      expect(afterSecondTool.work.snapshotDirectoryCopies, greaterThan(0));
      final secondItems =
          afterSecondTool.items as TimelineSnapshot<ConversationTimelineItem>;
      expect(secondItems.length, 66);
      expect(
        identical(secondItems.chunksCopy[0], firstToolItems.chunksCopy[0]),
        isTrue,
      );
      expect(identical(secondItems.chunksCopy[1], firstToolItems.chunksCopy[1]), isFalse);
      expect(afterSecondTool.work.itemSnapshotDirectoryCopies, 2);
      expect(afterSecondTool.work.itemSnapshotElementCopies, lessThanOrEqualTo(2));
      expect(afterSecondTool.work.itemSnapshotLogicalDirectoryEntries, 2);

      final countBeforeThird = plans.length;
      await deliver(() => store.apply(_tool('tool-3')));
      expect(plans.length, greaterThan(countBeforeThird));
      final afterThirdTool = plans.last;
      expect(afterThirdTool.work.fastPath, TimelineFastPath.newItemAppend);
      expect(afterThirdTool.work.eventIdIndexBuilds, 0);
      expect(afterThirdTool.work.itemIndexBuilds, 0);
      expect(afterThirdTool.work.previousIdSetRebuilt, isFalse);

      final countBeforeFirstUpdate = plans.length;
      await deliver(
        () => store.apply(_tool('tool-2', status: EventStatus.done)),
      );
      expect(plans.length, greaterThan(countBeforeFirstUpdate));
      final afterFirstUpdate = plans.last;
      expect(afterFirstUpdate.work.fastPath, TimelineFastPath.sameIdUpdate);
      expect(afterFirstUpdate.work.itemIndexBuilds, 0);
      expect(afterFirstUpdate.work.eventIdIndexBuilds, 0);

      final countBeforeSecondUpdate = plans.length;
      await deliver(
        () => store.apply(_tool('tool-3', status: EventStatus.done)),
      );
      expect(plans.length, greaterThan(countBeforeSecondUpdate));
      final afterSecondUpdate = plans.last;
      expect(afterSecondUpdate.work.fastPath, TimelineFastPath.sameIdUpdate);
      expect(afterSecondUpdate.work.itemIndexBuilds, 0);
      expect(afterSecondUpdate.work.itemIndexReuses, 1);
      expect(afterSecondUpdate.work.eventIdIndexBuilds, 0);
      expect(afterSecondUpdate.work.previousIdSetRebuilt, isFalse);

      final beforeReplace = plans.length;
      await deliver(
        () => store.setHistory(List<CanonicalEvent>.generate(10, _answer)),
      );
      expect(plans.length, greaterThan(beforeReplace));
      final replacePlan = plans.last;
      expect(replacePlan.work.fastPath, TimelineFastPath.fullFallback);
      expect(replacePlan.work.fallbackReason, TimelineFallbackReason.lineageMismatch);
    },
  );

  testWidgets(
    'plain stream delta keeps publication identity and bounded snapshot copies through store-cubit-view',
    (tester) async {
      Future<void> deliver(VoidCallback update) async {
        await tester.runAsync(() async {
          update();
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
      }

      store.activateSession('session-1');
      await pumpTestApp(
        tester,
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        sessionMessagesCubit: messagesCubit,
        capabilities: capabilities,
        child: SizedBox(
          width: 800,
          height: 600,
          child: _CubitTimelineHost(cubit: messagesCubit),
        ),
      );
      await tester.pump();
      final published = <List<CanonicalEvent>>[];
      final subscription = store.messages.listen(published.add);
      addTearDown(subscription.cancel);

      final history = List<CanonicalEvent>.generate(
        100,
        (index) => _answer(
          index,
          status: index == 5 ? EventStatus.running : EventStatus.done,
        ),
      );
      await deliver(() => store.setHistory(history));
      expect(plans, isNotEmpty);
      final historyPlan = plans.last;
      final historySnapshot =
          store.currentMessages as TimelineSnapshot<CanonicalEvent>;
      expect(identical(historyPlan.nextEvents, historySnapshot), isTrue);
      expect(identical(published.last, historySnapshot), isTrue);
      expect(identical(messagesCubit.state.messages, historySnapshot), isTrue);
      final historyItems =
          historyPlan.items as TimelineSnapshot<ConversationTimelineItem>;
      expect(historyItems.length, 100);

      final beforePublications = store.work.messagePublications;
      final beforePlans = plans.length;
      final beforePublished = published.length;
      final beforeSnapshot =
          store.currentMessages as TimelineSnapshot<CanonicalEvent>;
      final beforeItems = historyItems;

      await deliver(
        () => store.apply(
          _answer(5, status: EventStatus.running, text: 'stream delta'),
        ),
      );
      expect(plans.length, beforePlans + 1);
      expect(store.work.messagePublications, beforePublications + 1);
      expect(published.length, beforePublished + 1);
      final afterSnapshot =
          store.currentMessages as TimelineSnapshot<CanonicalEvent>;
      expect(identical(published.last, afterSnapshot), isTrue);
      expect(identical(messagesCubit.state.messages, afterSnapshot), isTrue);
      expect(identical(afterSnapshot, beforeSnapshot), isFalse);
      expect(afterSnapshot.length, beforeSnapshot.length);
      expect(
        identical(afterSnapshot.chunksCopy[1], beforeSnapshot.chunksCopy[1]),
        isTrue,
      );
      final plan = plans.last;
      expect(identical(plan.nextEvents, afterSnapshot), isTrue);
      expect(plan.work.fastPath, TimelineFastPath.sameIdUpdate);
      expect(plan.work.previousIdSetRebuilt, isFalse);
      expect(plan.work.eventIdIndexBuilds, 0);
      expect(plan.work.itemIndexBuilds, 0);
      expect(plan.work.snapshotDirectoryCopies, afterSnapshot.directoryCopyEntries);
      expect(plan.work.snapshotElementCopies, afterSnapshot.elementCopyEntries);
      expect(plan.work.snapshotDirectoryCopies, greaterThan(0));
      expect(
        plan.work.snapshotElementCopies,
        lessThanOrEqualTo(TimelineSnapshot.chunkSize),
      );
      expect(plan.work.snapshotElementCopies, lessThan(afterSnapshot.length));
      final afterItems =
          plan.items as TimelineSnapshot<ConversationTimelineItem>;
      expect(afterItems.length, beforeItems.length);
      expect(
        identical(afterItems.chunksCopy[1], beforeItems.chunksCopy[1]),
        isTrue,
      );
      expect(plan.work.itemSnapshotDirectoryCopies, greaterThan(0));
      expect(
        plan.work.itemSnapshotElementCopies,
        lessThanOrEqualTo(TimelineSnapshot.chunkSize),
      );
      expect(plan.work.itemSnapshotElementCopies, lessThan(afterItems.length));
    },
  );

  test('real store append at exact chunk boundary copies only the new element', () {
    store.activateSession('session-1');
    store.setHistory(List<CanonicalEvent>.generate(64, _answer));
    final before = store.currentMessages as TimelineSnapshot<CanonicalEvent>;
    expect(before.length, 64);
    store.apply(_answer(64));
    final after = store.currentMessages as TimelineSnapshot<CanonicalEvent>;
    expect(after.length, 65);
    expect(identical(after.chunksCopy[0], before.chunksCopy[0]), isTrue);
    expect(identical(after.chunksCopy[1], before.chunksCopy[0]), isFalse);
    expect(after.elementCopyEntries, 1);
  });
}
