import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_state.dart';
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
import 'timeline_bench_fixture.dart';
import 'timeline_bench_metrics.dart';

/// Standalone Flutter profile-mode timeline benchmark (Issue #528 G5).
///
/// Coordinator-run only. Drives the real domain timeline (`ConversationState`)
/// and real `BrainActivityView` with a synthetic fixture; no live Agent,
/// provider, or network. Run with `flutter drive --profile` and
/// `--dart-define=SANAD_TIMELINE_BENCH_FIXTURE=<absolute path>`.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const fixturePath = String.fromEnvironment('SANAD_TIMELINE_BENCH_FIXTURE');
  const outputPath = String.fromEnvironment('SANAD_TIMELINE_BENCH_OUT');
  const armName = String.fromEnvironment(
    'SANAD_TIMELINE_BENCH_ARM',
    defaultValue: 'after',
  );
  const beforeRequested = bool.fromEnvironment('SANAD_TIMELINE_BENCH_BEFORE');
  // BEFORE selection is compile-time, default-off, and forced off in release.
  final beforeArm = beforeRequested && !kReleaseMode;

  testWidgets('timeline structural sharing profile benchmark', (tester) async {
    final metrics = TimelineBenchMetrics();
    binding.addTimingsCallback(metrics.onTimings);

    if (fixturePath.isEmpty || !File(fixturePath).existsSync()) {
      writeTimelineBenchJson(
        <String, Object?>{
          'status': fixturePath.isEmpty ? 'blocked-missing-fixture-define' : 'blocked-missing-fixture',
          'arm': beforeArm ? 'before' : 'after',
        },
        outputPath,
      );
      return;
    }
    final fixture = loadTimelineBenchFixture(fixturePath);
    final sessionId = 'bench-session';
    final epoch = DateTime.utc(2026, 1, 1);
    final state = ConversationState();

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
    final conversationRepository = FakeConversationRepository();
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
    final messages = ValueNotifier<List<CanonicalEvent>>(state.events);
    final controller = StreamController<List<CanonicalEvent>>.broadcast();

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
          child: ValueListenableBuilder<List<CanonicalEvent>>(
            valueListenable: messages,
            builder: (_, current, _) => BrainActivityView(
              messagesStream: controller.stream,
              initialMessages: current,
              onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
              sessionId: sessionId,
              composerSessionId: sessionId,
              activityEligible: false,
              executionSnapshot: SessionExecutionSnapshot(
                sessionId: sessionId,
                state: SessionExecutionState.idle,
                workItemId: null,
                requestId: null,
                revision: 1,
                updatedAt: epoch,
              ),
              visualState: ConversationVisualState.activeSession,
            ),
          ),
        ),
      );

      final budgetMs = 1000 / 60;
      for (var index = 0; index < fixture.events.length; index++) {
        final page = fixture.events[index];
        if (page.op == 'history') {
          final history = <CanonicalEvent>[
            for (var i = index; i < fixture.events.length; i++)
              materializeBenchEvent(fixture, i, sessionId: sessionId, epoch: epoch),
          ];
          state.setHistory(history);
        } else {
          state.apply(
            materializeBenchEvent(fixture, index, sessionId: sessionId, epoch: epoch),
          );
        }
        metrics.recordPublication(state.events);
        metrics.sampleMemory();
        messages.value = state.events;
        // Fixed cadence: one scripted publication per frame window.
        await tester.pump(const Duration(milliseconds: 16));
      }
      // Let trailing profile frame timings flush before aggregation.
      await tester.pump(const Duration(milliseconds: 200));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
      metrics.sampleMemory();

      writeTimelineBenchJson(
        metrics.toJson(
          arm: beforeArm ? 'before' : armName,
          fixtureName: fixture.name,
          eventCount: fixture.events.length,
          refreshBudgetMs: budgetMs,
        ),
        outputPath,
      );
    } finally {
      binding.removeTimingsCallback(metrics.onTimings);
      await controller.close();
      messages.dispose();
      await sessionMessagesCubit.close();
      await sessionCubit.close();
      await agentCubit.close();
      capabilities.dispose();
      resolver.dispose();
      await conversationRepository.dispose();
    }
  });
}
