import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_summary.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';

void main() {
  test('applies the canonical attention priority', () {
    final blocked = _attention(
      SessionExecutionState.running,
      notice: const RuntimeNotice(
        sessionId: 'session-1',
        status: 'blocked',
        reason: 'network',
        title: 'Blocked',
      ),
    );
    expect(blocked.visualState, SessionAttentionVisualState.blockedOrFatal);

    final permission = SessionAttentionState(
      sessionId: 'session-1',
      executionSnapshot: blocked.executionSnapshot,
      runtimeNotice: blocked.runtimeNotice,
      pendingSuspendedRequest: DeviceSuspendedRequest.fromJson({
        'session_id': 'session-1',
        'request_id': 'permission-1',
        'tool_name': 'shell_execute',
      }),
    );
    expect(
      permission.visualState,
      SessionAttentionVisualState.userQuestionOrPermission,
    );
  });

  test('a running background task lifts only a stopped conversation to the pulse, never over a question', () {
    final idle = _attention(SessionExecutionState.idle);
    expect(idle.showsBackgroundPulse, isFalse);

    final stoppedWithTask = SessionAttentionState(
      sessionId: 'session-1',
      executionSnapshot: idle.executionSnapshot,
      runtimeNotice: null,
      backgroundSummary: const BackgroundTaskSummary(running: 1),
    );
    expect(stoppedWithTask.visualState, SessionAttentionVisualState.normal);
    expect(stoppedWithTask.showsBackgroundPulse, isTrue);

    final runningWithTask = SessionAttentionState(
      sessionId: 'session-1',
      executionSnapshot: _attention(SessionExecutionState.running).executionSnapshot,
      runtimeNotice: null,
      backgroundSummary: const BackgroundTaskSummary(running: 1),
    );
    expect(runningWithTask.visualState, SessionAttentionVisualState.runningOrResuming);
    expect(runningWithTask.showsBackgroundPulse, isFalse, reason: 'a running turn stays as today');

    final questionWithTask = SessionAttentionState(
      sessionId: 'session-1',
      executionSnapshot: idle.executionSnapshot,
      runtimeNotice: null,
      pendingSuspendedRequest: DeviceSuspendedRequest.fromJson({
        'session_id': 'session-1',
        'request_id': 'question-1',
        'tool_name': 'system_ask_user',
      }),
      backgroundSummary: const BackgroundTaskSummary(running: 1, awaiting: 1),
    );
    expect(questionWithTask.visualState, SessionAttentionVisualState.userQuestionOrPermission);
    expect(questionWithTask.showsBackgroundPulse, isFalse, reason: 'the question keeps priority');
  });

  for (final entry in const {
    SessionExecutionState.idle: SessionAttentionVisualState.normal,
    SessionExecutionState.queued: SessionAttentionVisualState.queued,
    SessionExecutionState.running: SessionAttentionVisualState.runningOrResuming,
    SessionExecutionState.waiting: SessionAttentionVisualState.waiting,
    SessionExecutionState.blocked: SessionAttentionVisualState.blockedOrFatal,
    SessionExecutionState.resuming: SessionAttentionVisualState.runningOrResuming,
    SessionExecutionState.stopping: SessionAttentionVisualState.stopping,
  }.entries) {
    test('maps ${entry.key.name} to ${entry.value.name}', () {
      expect(_attention(entry.key).visualState, entry.value);
    });
  }
}

SessionAttentionState _attention(
  SessionExecutionState state, {
  RuntimeNotice? notice,
}) => SessionAttentionState(
  sessionId: 'session-1',
  executionSnapshot: SessionExecutionSnapshot(
    sessionId: 'session-1',
    state: state,
    workItemId: state == SessionExecutionState.idle ? null : 'work-1',
    requestId: state == SessionExecutionState.idle ? null : 'request-1',
    revision: 1,
    updatedAt: DateTime.utc(2026, 7, 15),
  ),
  runtimeNotice: notice,
  pendingSuspendedRequest: null,
);
