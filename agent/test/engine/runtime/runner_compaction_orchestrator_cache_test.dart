import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/engine/context/context.dart';
import 'package:sanad_agent/engine/runtime/compaction_coordinator.dart';
import 'package:sanad_agent/engine/runtime/runner_compaction_orchestrator.dart';
import 'package:sanad_agent/engine/runtime/turn_route_state.dart';
import 'package:sanad_agent/evolution/compaction/compaction_activation_service.dart';
import 'package:sanad_agent/evolution/compaction/model_projection_builder.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/db/session_projection_revision_repository.dart';
import 'package:sanad_agent/evolution/models/compaction_operation_record.dart';
import 'package:test/test.dart';

const _routeSignature = RouteSignature(
  providerInstanceId: 'provider-1',
  templateId: 'openai',
  protocol: 'openai_compatible',
  normalizedBaseUrl: 'https://api.example.com/v1',
  modelId: 'gpt-4o',
  configRevision: 1,
  credentialRevision: 1,
);

class _FakeTurnRoute implements TurnRouteState {
  @override
  String? turnRequestId = 'turn-cache';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHost implements RunnerCompactionHost {
  _FakeHost({required this.turnRoute});

  @override
  final TurnRouteState turnRoute;

  @override
  CompactionOperationRecord? activeProjectionBoundary;

  @override
  String? currentModelStepId;

  @override
  String get sessionId => 'session-cache';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingCompactionCoordinator extends CompactionCoordinator {
  _RecordingCompactionCoordinator({
    required super.engine,
    required super.boundaries,
    required super.activation,
    required super.projectionBuilder,
  });

  final List<({String compactionId, String requestId, int inputTokens})> calls =
      [];
  final List<bool> outcomes = [];
  int _nextOutcome = 0;

  @override
  bool reconcilePostBoundaryUsage({
    required String compactionId,
    required String requestId,
    required DateTime observedAt,
    required int inputTokens,
    int? cachedTokens,
    required RouteSignature routeSignature,
  }) {
    calls.add((
      compactionId: compactionId,
      requestId: requestId,
      inputTokens: inputTokens,
    ));
    if (_nextOutcome >= outcomes.length) return false;
    return outcomes[_nextOutcome++];
  }
}

CompactionOperationRecord _boundary(String compactionId) {
  return CompactionOperationRecord(
    compactionId: compactionId,
    sessionId: 'session-cache',
    trigger: CompactionTrigger.auto,
    status: CompactionStatus.completed,
    sourceHistoryRevision: const CompactionHistoryRevision(1),
    sourceRange: CompactionMessageRange(
      start: const CompactionMessageIdentity(1),
      end: const CompactionMessageIdentity(2),
    ),
    retainedTailRange: CompactionMessageRange(
      start: const CompactionMessageIdentity(3),
      end: const CompactionMessageIdentity(4),
    ),
    routeSignature: _routeSignature,
    metrics: CompactionMetrics(
      contextWindowTokens: 100_000,
      estimatedRequestTokensBefore: 10_000,
      estimatedRequestTokensAfter: 2_000,
      retainedTailTokens: 1_000,
    ),
    internalSummary: const CompactionInternalSummary(
      currentGoal: 'goal',
      remainingWork: 'remaining',
    ),
    startedAt: DateTime.utc(2026, 8, 29, 1),
    completedAt: DateTime.utc(2026, 8, 29, 2),
  );
}

void main() {
  late AgentStateDatabase state;
  late SessionDB sessions;
  late _RecordingCompactionCoordinator recorder;
  late _FakeTurnRoute turnRoute;
  late _FakeHost host;
  late RunnerCompactionOrchestrator orchestrator;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    sessions = SessionDB.fromState(state);
    final historyRevisions = SessionHistoryRevisionRepository(state);
    final boundaries = CompactionBoundaryRepository(state, historyRevisions);
    final activation = CompactionActivationService(
      boundaries: boundaries,
      projectionRevisions: SessionProjectionRevisionRepository(state),
    );
    final projectionBuilder = ModelProjectionBuilder(
      sessions: sessions,
      boundaries: boundaries,
    );
    final engine = ContextCompactionEngine(
      summarizer: StructuredCompactionSummarizer(),
    );
    recorder = _RecordingCompactionCoordinator(
      engine: engine,
      boundaries: boundaries,
      activation: activation,
      projectionBuilder: projectionBuilder,
    );
    getIt.registerSingleton<CompactionCoordinator>(recorder);
    turnRoute = _FakeTurnRoute();
    host = _FakeHost(turnRoute: turnRoute);
    orchestrator = RunnerCompactionOrchestrator(host);
  });

  tearDown(() {
    getIt.reset();
    sessions.dispose();
    state.dispose();
  });

  void prepareStep({
    String compactionId = 'cmp-cache',
    String modelStepId = 'step-1',
    String turnRequestId = 'turn-cache',
  }) {
    turnRoute.turnRequestId = turnRequestId;
    host.currentModelStepId = modelStepId;
    host.activeProjectionBoundary = _boundary(compactionId);
    orchestrator.pendingInputUsageBaseline = ConfirmedInputUsageBaseline(
      routeSignature: _routeSignature,
      inputTokens: 0,
      conversationMessages: const [],
      systemPrompt: '',
      runtimeContext: '',
      toolSchemas: const [],
    );
  }

  test('same key rejection does not cache, and the later eligible chunk still tries', () {
    prepareStep();
    recorder.outcomes.addAll([false, true]);
    orchestrator.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(1));
    orchestrator.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(2));
    expect(recorder.calls.last.requestId, 'turn-cache:step-1');
    orchestrator.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(2));
  });

  test('changed step and changed boundary are misses, while the confirmed key is reused', () {
    prepareStep();
    recorder.outcomes.addAll([true, true, true]);
    orchestrator.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(1));

    host.currentModelStepId = 'step-2';
    orchestrator.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(2));
    expect(recorder.calls.last.requestId, 'turn-cache:step-2');

    host.activeProjectionBoundary = _boundary('cmp-cache-next');
    orchestrator.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(3));
    expect(recorder.calls.last.compactionId, 'cmp-cache-next');

    orchestrator.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(3));
  });

  test('staging a new attempt and resetRunFlags each clear a confirmed hit', () async {
    prepareStep();
    recorder.outcomes.addAll([true, true, true]);
    orchestrator.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(1));

    await orchestrator.stageInputUsageBaseline(
      requestMessages: const [],
      toolSchemas: const [],
      providerId: null,
      modelId: null,
    );
    prepareStep();
    orchestrator.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(2));
    orchestrator.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(2));

    orchestrator.resetRunFlags();
    orchestrator.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(3));
    orchestrator.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(3));
  });

  test('separate orchestrator instances do not share the confirmed cache', () {
    prepareStep();
    recorder.outcomes.addAll([true, true]);
    orchestrator.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(1));

    final otherRoute = _FakeTurnRoute();
    final otherHost = _FakeHost(turnRoute: otherRoute);
    final other = RunnerCompactionOrchestrator(otherHost);
    otherHost.currentModelStepId = 'step-1';
    otherHost.activeProjectionBoundary = _boundary('cmp-cache');
    other.pendingInputUsageBaseline = ConfirmedInputUsageBaseline(
      routeSignature: _routeSignature,
      inputTokens: 0,
      conversationMessages: const [],
      systemPrompt: '',
      runtimeContext: '',
      toolSchemas: const [],
    );
    other.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(2));
    other.confirmInputUsageBaseline(const {'prompt_tokens': 1000});
    expect(recorder.calls, hasLength(2));
  });
}
