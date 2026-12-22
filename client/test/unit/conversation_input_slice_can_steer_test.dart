import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_slices.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';

void main() {
  ConversationInputSlice slice({
    RuntimeNotice? notice,
    SessionExecutionSnapshot? execution,
  }) => ConversationInputSlice(
    isProcessing: true,
    nextMessageModel: null,
    nextMessageProviderId: null,
    nextMessageThinkingMode: null,
    availableWorkspaces: const [],
    selectedWorkspace: null,
    isLoadingWorkspaces: false,
    requiresWorkspace: false,
    permissionMode: WorkspacePermissionMode.defaultMode,
    isLoadingPermissionMode: false,
    pendingSuspendedRequest: null,
    runtimeNotice: notice,
    executionSnapshot: execution,
    queuedMessages: const [],
  );

  RuntimeNotice notice(String status) => RuntimeNotice(
    sessionId: 'session-1',
    status: status,
    reason: 'rate_limit',
    title: 'Failure',
  );

  SessionExecutionSnapshot execution(SessionExecutionState state) =>
      SessionExecutionSnapshot(
        sessionId: 'session-1',
        state: state,
        workItemId: null,
        requestId: null,
        revision: 1,
        updatedAt: DateTime.utc(2026, 12, 22),
      );

  test('Steer needs a live owner: no parked notice and no blocked execution', () {
    expect(slice().canSteer, isTrue);
    expect(
      slice(notice: notice('waiting'), execution: execution(SessionExecutionState.running)).canSteer,
      isTrue,
    );
    expect(slice(notice: notice('blocked')).canSteer, isFalse);
    expect(slice(notice: notice('fatal')).canSteer, isFalse);
    expect(slice(execution: execution(SessionExecutionState.blocked)).canSteer, isFalse);
    expect(
      slice(notice: notice('blocked'), execution: execution(SessionExecutionState.running)).canSteer,
      isFalse,
    );
  });
}
