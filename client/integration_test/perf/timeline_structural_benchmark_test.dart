import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import '../../test/helpers/fake_conversation_repository.dart';
import '../../test/helpers/fake_device_preferences_repository.dart';
import '../../test/helpers/fake_device_repository.dart';
import '../../test/helpers/fake_socket.dart';
import '../../test/helpers/pump_app.dart';
import 'timeline_bench_arm.dart';
import 'timeline_bench_fixture.dart';
import 'timeline_bench_metrics.dart';
import 'timeline_bench_view_probe.dart';

class _StoreBackedBenchRepository extends FakeConversationRepository {
  _StoreBackedBenchRepository(this.store);

  final DeviceConversationStore store;

  @override
  Stream<List<CanonicalEvent>> watchMessages(DeviceConfig agent) => store.messages;

  @override
  List<CanonicalEvent> currentMessages(DeviceConfig agent) => store.currentMessages;

  @override
  Stream<List<CanonicalEvent>> watchQueuedMessages(DeviceConfig agent) => store.queuedMessages;

  @override
  List<CanonicalEvent> currentQueuedMessages(DeviceConfig agent) => store.currentQueuedMessages;
}

class _BenchTimelineHost extends StatefulWidget {
  const _BenchTimelineHost({
    required this.cubit,
    required this.sessionId,
    required this.epoch,
    required this.onMessagesDelivered,
  });

  final SessionMessagesCubit cubit;
  final String sessionId;
  final DateTime epoch;
  final void Function() onMessagesDelivered;

  @override
  State<_BenchTimelineHost> createState() => _BenchTimelineHostState();
}

class _BenchTimelineHostState extends State<_BenchTimelineHost> {
  late final Stream<List<CanonicalEvent>> _messagesStream;

  @override
  void initState() {
    super.initState();
    _messagesStream = widget.cubit.stream.map((state) {
      widget.onMessagesDelivered();
      return state.messages;
    });
  }

  @override
  Widget build(BuildContext context) {
    return BrainActivityView(
      messagesStream: _messagesStream,
      initialMessages: widget.cubit.state.messages,
      onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
      sessionId: widget.sessionId,
      composerSessionId: widget.sessionId,
      activityEligible: false,
      executionSnapshot: SessionExecutionSnapshot(
        sessionId: widget.sessionId,
        state: SessionExecutionState.idle,
        workItemId: null,
        requestId: null,
        revision: 1,
        updatedAt: widget.epoch,
      ),
      visualState: ConversationVisualState.activeSession,
    );
  }
}

Map<String, int> _storeCounters(DeviceConversationStore store) {
  try {
    final dynamic dynamicStore = store;
    final dynamic work = dynamicStore.work;
    final dynamic counters = work.counters();
    if (counters is Map) {
      return <String, int>{
        for (final entry in counters.entries)
          if (entry.value is int) entry.key.toString(): entry.value as int,
      };
    }
  } catch (_) {
    // Pinned-base checkouts predate store owner-work counters; report absence
    // rather than inventing zero counters.
  }
  return const <String, int>{};
}

bool _messagesSynchronized({
  required bool supportsOwnerWork,
  required List<CanonicalEvent> cubitMessages,
  required List<CanonicalEvent> storeMessages,
}) {
  if (identical(cubitMessages, storeMessages)) return true;
  if (supportsOwnerWork || cubitMessages.length != storeMessages.length) {
    return false;
  }
  for (var index = 0; index < cubitMessages.length; index++) {
    if (cubitMessages[index].id != storeMessages[index].id) return false;
  }
  return true;
}

void _applyOperation(
  DeviceConversationStore store,
  TimelineBenchOperation operation, {
  required int index,
  required String sessionId,
  required DateTime epoch,
}) {
  switch (operation.op) {
    case 'history':
      store.setHistory(
        materializeBenchHistory(
          operation,
          index: index,
          sessionId: sessionId,
          epoch: epoch,
        ),
      );
    case 'append':
    case 'update':
      store.apply(
        materializeBenchOperationEvent(
          operation,
          index: index,
          sessionId: sessionId,
          epoch: epoch,
        ),
      );
    case 'replay':
      final accepted = store.applyTurnReplayAccepted(
        sessionId: sessionId,
        targetRequestId: operation.targetRequestId!,
        targetTurnId: operation.targetTurnId,
        targetRunId: operation.targetRunId,
        targetMessageId: operation.targetMessageId,
      );
      if (!accepted) {
        throw StateError('replay operation was not accepted');
      }
    default:
      throw StateError('unsupported operation ${operation.op}');
  }
}

/// Standalone Flutter profile-mode timeline benchmark (Issue #528 G5).
///
/// Coordinator-run only. Drives the real `DeviceConversationStore` through an
/// offline repository into `SessionMessagesCubit` and `BrainActivityView`; no
/// live Agent, provider, or network. Run with `flutter drive --profile` and
/// `--dart-define=SANAD_TIMELINE_BENCH_FIXTURE=<absolute path>`.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const fixturePath = String.fromEnvironment('SANAD_TIMELINE_BENCH_FIXTURE');
  const outputPath = String.fromEnvironment('SANAD_TIMELINE_BENCH_OUT');
  const requestedArm = String.fromEnvironment(
    'SANAD_TIMELINE_BENCH_ARM',
    defaultValue: 'after',
  );
  const legacyDefine = bool.fromEnvironment('SANAD_TIMELINE_BENCH_LEGACY');
  const legacyBeforeFlag = bool.fromEnvironment('SANAD_TIMELINE_BENCH_BEFORE');

  testWidgets('timeline structural sharing profile benchmark', (tester) async {
    final probe = TimelineBenchViewProbe();
    final armDecision = decideTimelineBenchArm(
      releaseMode: kReleaseMode,
      legacyCompiled: probe.legacyCompiled,
      legacyDefine: legacyDefine,
      requestedArm: requestedArm,
      legacyBeforeFlag: legacyBeforeFlag,
      pinnedBase: probe.isPinnedBase,
    );
    if (armDecision.isBlocked) {
      writeTimelineBenchJson(
        <String, Object?>{
          'status': armDecision.blockedStatus,
          'arm': armDecision.requestedArm,
          'legacyPath': false,
          'baseline': armDecision.baseline,
          'probeLabel': armDecision.probeLabel,
          'reason': armDecision.blockedReason,
        },
        outputPath,
      );
      return;
    }
    if (fixturePath.isEmpty || !File(fixturePath).existsSync()) {
      writeTimelineBenchJson(
        <String, Object?>{
          'status': fixturePath.isEmpty ? 'blocked-missing-fixture-define' : 'blocked-missing-fixture',
          'arm': armDecision.arm,
          'legacyPath': armDecision.legacyPath,
          'baseline': armDecision.baseline,
          'probeLabel': armDecision.probeLabel,
        },
        outputPath,
      );
      return;
    }
    final TimelineBenchFixture fixture;
    try {
      fixture = loadTimelineBenchFixture(fixturePath);
    } catch (_) {
      writeTimelineBenchJson(
        <String, Object?>{
          'status': 'blocked-invalid-fixture',
          'arm': armDecision.arm,
          'legacyPath': armDecision.legacyPath,
          'baseline': armDecision.baseline,
          'probeLabel': armDecision.probeLabel,
        },
        outputPath,
      );
      return;
    }

    final metrics = TimelineBenchMetrics()..setExpectedOperations(fixture.operations.length);
    binding.addTimingsCallback(metrics.onTimings);
    const sessionId = 'bench-session';
    final epoch = DateTime.utc(2026, 1, 1);
    final store = DeviceConversationStore()..activateSession(sessionId);
    final socket = FakeSanadSocketService();
    final agentRepository = FakeDeviceRepository();
    final agentClientRegistry = FakeDeviceClientRegistry();
    final agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    final resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    final capabilities = DeviceCapabilitiesStore(resolver);
    final conversationRepository = _StoreBackedBenchRepository(store);
    final agent = DeviceConfig(id: 'agent-bench', name: 'SanadAgent', isOnline: true);
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final sessionMessagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    var viewPublications = 0;
    final baselineStoreCounters = _storeCounters(store);
    metrics.setOwnerInstrumentation(
      view: probe.supportsOwnerWork,
      store: baselineStoreCounters.isNotEmpty,
    );
    probe.start();

    try {
      await pumpTestApp(
        tester,
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        sessionMessagesCubit: sessionMessagesCubit,
        capabilities: capabilities,
        child: SizedBox(
          width: 800,
          height: 600,
          child: _BenchTimelineHost(
            cubit: sessionMessagesCubit,
            sessionId: sessionId,
            epoch: epoch,
            onMessagesDelivered: () => viewPublications += 1,
          ),
        ),
      );
      await tester.pump();
      metrics.recordStoreBaseline(baselineStoreCounters);
      final budgetMs = 1000 / 60;
      String? validationFailure;
      for (var index = 0; index < fixture.operations.length; index++) {
        final operation = fixture.operations[index];
        final beforeView = viewPublications;
        final beforePlans = probe.observedPlans;
        Object? failure;
        await tester.runAsync(() async {
          try {
            _applyOperation(
              store,
              operation,
              index: index,
              sessionId: sessionId,
              epoch: epoch,
            );
          } catch (error) {
            failure = error;
          }
          for (
            var attempt = 0;
            attempt < 10 &&
                (viewPublications == beforeView || (probe.supportsOwnerWork && probe.observedPlans == beforePlans));
            attempt++
          ) {
            await Future<void>.delayed(Duration.zero);
          }
        });
        await tester.pump(const Duration(milliseconds: 16));
        final deliveredToStream = viewPublications > beforeView;
        final deliveredToPlan = !probe.supportsOwnerWork || probe.observedPlans > beforePlans;
        final work = probe.supportsOwnerWork && probe.observedPlans > beforePlans ? probe.latestWork() : null;
        final delivered = deliveredToStream && deliveredToPlan;
        final retainedEvents = store.currentMessages.length;
        final cubitSynchronized = _messagesSynchronized(
          supportsOwnerWork: probe.supportsOwnerWork,
          cubitMessages: sessionMessagesCubit.state.messages,
          storeMessages: store.currentMessages,
        );
        metrics.recordOperation(
          work: work,
          retainedEvents: retainedEvents,
          expectedRetained: operation.expectedRetained,
          delivered: delivered,
          cubitSynchronized: cubitSynchronized,
          storeCounters: _storeCounters(store),
        );
        metrics.sampleMemory();
        if (failure != null ||
            !delivered ||
            (probe.supportsOwnerWork && work == null) ||
            !cubitSynchronized ||
            retainedEvents != operation.expectedRetained) {
          validationFailure = 'operation $index failed delivery or retained-window verification';
          break;
        }
      }
      // Let trailing profile frame timings flush before aggregation.
      await tester.pump(const Duration(milliseconds: 200));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump();
      metrics.sampleMemory();
      final payload = metrics.toJson(
        arm: armDecision.arm,
        legacyPath: armDecision.legacyPath,
        fixtureName: fixture.name,
        eventCount: fixture.expectedRetainedEvents,
        refreshBudgetMs: budgetMs,
        baseline: armDecision.baseline,
        probeLabel: armDecision.probeLabel,
      );
      if (validationFailure != null) {
        payload['status'] = 'blocked-harness-validation';
        payload['reason'] = validationFailure;
      }
      writeTimelineBenchJson(payload, outputPath);
    } finally {
      probe.stop();
      binding.removeTimingsCallback(metrics.onTimings);
      await sessionMessagesCubit.close();
      await sessionCubit.close();
      await agentCubit.close();
      await conversationRepository.dispose();
      store.dispose();
      capabilities.dispose();
      resolver.dispose();
      socket.dispose();
    }
  });
}
