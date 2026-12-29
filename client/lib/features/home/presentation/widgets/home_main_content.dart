import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_state.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_media_loader_resolver.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_workspace_scope.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/background_task_source_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/conversations/presentation/utils/pending_card_reveal_controller.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_app_bar.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/background_tool_controls.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/home/presentation/widgets/history_transition_overlay.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_projection.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/background_tasks_status_indicator.dart';

// ─── Main content ─────────────────────────────────────────────────────────────

class HomeMainContent extends StatelessWidget {
  final bool isMobile;

  /// Whether the one fixed panel toggle exists; the app bar reserves its space
  /// only while it does.
  final bool showRightPanelToggle;
  final RightPanelController? rightPanelController;
  final ValueChanged<String>? onOpenFile;
  final PendingCardRevealController pendingCardReveal;
  final BackgroundTasksProjection backgroundTasksProjection;

  /// The Agent's own task list of the shown conversation; `null` on an Agent
  /// without `background_tools_v1.task_source`.
  final BackgroundTaskSourceCubit? backgroundTaskSource;

  const HomeMainContent({
    required this.isMobile,
    required this.pendingCardReveal,
    required this.backgroundTasksProjection,
    this.backgroundTaskSource,
    this.showRightPanelToggle = true,
    this.rightPanelController,
    this.onOpenFile,
  });

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<DeviceCubit, DeviceState>(
      builder: (context, deviceState) {
        return BlocBuilder<SessionMessagesCubit, SessionMessagesState>(
          builder: (context, messagesState) {
            return BlocBuilder<SessionCubit, SessionState>(
              builder: (context, sessionState) {
                final visualState = messagesState.visualState;
                final activeDevice = deviceState is DeviceActive ? deviceState.activeAgent : null;
                final presentedSession = _resolvePresentedSession(
                  activeSessionId: messagesState.activeSessionId,
                  requestedSessionId: messagesState.requestedSessionId,
                  selectedSession: sessionState.selectedSession,
                  agentSessions: sessionState.agentSessions,
                );
                // The tool row of a background task is the remaining entry
                // point; it reads the presented Agent's capability here and
                // the plus menu reads the same capability through its
                // registry entry.
                final backgroundTasksAvailable = context.select<DeviceCapabilitiesCubit, bool>(
                  (cubit) => cubit.state
                      .getForAgent(presentedSession?.deviceId ?? '')
                      .backgroundCapableTools
                      .isNotEmpty,
                );
                final mainContent = _buildChatWithSource(
                  context,
                  presentedDeviceId: presentedSession?.deviceId,
                  messagesState: messagesState,
                  visualState: visualState,
                  backgroundTasksAvailable: backgroundTasksAvailable,
                );

                final conversation = Stack(
                  children: [
                    Positioned.fill(child: mainContent),
                    if (visualState.showAppBar)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: ConversationAppBar(
                          key: ValueKey('app_bar_${presentedSession?.id ?? 'pending'}'),
                          sessionTitle: presentedSession?.title,
                          workspace: _workspaceFromSession(presentedSession),
                          device: activeDevice,
                          isMobile: isMobile,
                          showRightPanelToggle: showRightPanelToggle,
                          onMenuPressed: isMobile ? () => Scaffold.of(context).openDrawer() : null,
                        ),
                      ),
                  ],
                );
                return Stack(
                  children: [
                    Positioned.fill(child: conversation),
                    if (messagesState.showDelayedLoading || messagesState.historyLoadError != null)
                      HistoryTransitionOverlay(
                        error: messagesState.historyLoadError,
                        onRetry: messagesState.historyLoadError == null
                            ? null
                            : context.read<SessionMessagesCubit>().retryHistoryLoad,
                      ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  DeviceWorkspace? _workspaceFromSession(Session? session) {
    if (session == null) return null;
    final workspaceId = session.workspaceId?.trim();
    final execRoot =
        session.metadata?['execution_root']?.toString().trim() ??
        (session.workspacePath?.trim().isNotEmpty == true ? session.workspacePath!.trim() : null);

    if (workspaceId == null || workspaceId.isEmpty) {
      if (execRoot != null && execRoot.isNotEmpty) {
        final folderName = execRoot.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).lastOrNull ?? 'Workspace';
        return DeviceWorkspace(
          id: execRootWorkspaceId(execRoot),
          name: folderName,
          path: execRoot,
          trustState: 'untrusted',
        );
      }
      return null;
    }

    final folderName = session.workspaceName?.trim().isNotEmpty == true
        ? session.workspaceName!.trim()
        : (execRoot != null && execRoot.isNotEmpty
              ? execRoot.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).lastOrNull ?? 'Workspace'
              : workspaceId);

    return DeviceWorkspace(
      id: workspaceId,
      name: folderName,
      path: session.workspacePath ?? (execRoot ?? ''),
      trustState: session.workspaceTrustState ?? 'untrusted',
    );
  }

  Session? _resolvePresentedSession({
    required String? activeSessionId,
    String? requestedSessionId,
    required Session? selectedSession,
    required Map<String, List<Session>> agentSessions,
  }) {
    final targetId = activeSessionId ?? requestedSessionId ?? selectedSession?.id;
    if (targetId == null) return null;
    if (selectedSession?.id == targetId) return selectedSession;
    for (final sessions in agentSessions.values) {
      final match = sessions.where((s) => s.id == targetId).firstOrNull;
      if (match != null) return match;
    }
    return selectedSession;
  }

  Widget _buildChatWithSource(
    BuildContext context, {
    required String? presentedDeviceId,
    required SessionMessagesState messagesState,
    required ConversationVisualState visualState,
    required bool backgroundTasksAvailable,
  }) {
    final source = backgroundTaskSource;
    if (source == null) {
      return _buildChat(
        context,
        presentedDeviceId: presentedDeviceId,
        messagesState: messagesState,
        visualState: visualState,
        backgroundTasksAvailable: backgroundTasksAvailable,
      );
    }
    return BlocBuilder<BackgroundTaskSourceCubit, BackgroundTaskSourceState>(
      bloc: source,
      builder: (context, sourceState) => _buildChat(
        context,
        presentedDeviceId: presentedDeviceId,
        messagesState: messagesState,
        visualState: visualState,
        backgroundTasksAvailable: backgroundTasksAvailable,
        agentSource: sourceState,
      ),
    );
  }

  Widget _buildChat(
    BuildContext context, {
    required String? presentedDeviceId,
    required SessionMessagesState messagesState,
    required ConversationVisualState visualState,
    required bool backgroundTasksAvailable,
    BackgroundTaskSourceState? agentSource,
  }) {
    final inputCubit = context.read<ConversationInputCubit>();
    final messagesCubit = context.read<SessionMessagesCubit>();
    final cacheRepository = context.read<ConversationCacheRepository>();
    final sessionId = messagesState.activeSessionId;
    final composerSessionId = messagesState.requestedSessionId ?? sessionId;
    final viewportAnchorEventId = presentedDeviceId == null || sessionId == null
        ? null
        : cacheRepository.sessionViewportAnchor(presentedDeviceId, sessionId);
    final hasActiveWork = messagesState.executionSnapshot?.hasActiveWork ?? messagesState.isProcessing;
    final activityEligible =
        messagesState.error == null &&
        messagesState.attentionState?.visualState == SessionAttentionVisualState.runningOrResuming;
    // The same projection the Background tasks tab renders: the indicator only
    // reads its counts, so there is no second waiting list or store. With the
    // Agent's own list the pill and the panel count the same Agent-sourced view.
    final backgroundTasks =
        agentSource != null && sessionId != null && agentSource.sessionId == sessionId
        ? BackgroundTasksView.fromAgentTasks(
            live: agentSource.live,
            finished: agentSource.finished,
            hasMoreFinished: agentSource.hasMore,
            pendingRequests: messagesState.effectivePendingSuspendedRequests,
            sessionId: sessionId,
          )
        : backgroundTasksProjection.viewFor(
            messagesState.messages,
            pendingRequests: messagesState.effectivePendingSuspendedRequests,
            sessionId: sessionId,
          );
    final waitingIndicator = !backgroundTasks.hasCounts
        ? null
        : BackgroundTasksStatusIndicator(
            runningCount: backgroundTasks.runningCount,
            waitingCount: backgroundTasks.waitingCount,
            onTap: rightPanelController == null
                ? null
                : () => rightPanelController!.open(const RightPanelTab.backgroundTasks()),
          );
    final mediaLoaders = getIt<ConversationMediaLoaderResolver>().resolve(
      presentedDeviceId,
    );
    final supportsPendingSteerSendNow = context.select<DeviceCapabilitiesCubit, bool>(
      (cubit) => cubit.state.getForAgent(presentedDeviceId ?? '').supportsPendingSteerSendNow,
    );

    final authOwnershipEpoch = context.select<AuthCubit?, String>((auth) {
      if (auth == null) return 'anonymous';
      final ownership = auth.ownershipGeneration;
      final state = auth.state;
      return state is AuthAuthenticated ? 'user:${state.userId}:$ownership' : 'anonymous:$ownership';
    });
    final markdownScopeKey =
        '${presentedDeviceId ?? ''}|${sessionId ?? ''}|'
        '${messagesState.historyOpenRevision}|$authOwnershipEpoch';

    final conversation = MarkdownRenderScope(
      scopeKey: markdownScopeKey,
      child: BackgroundToolControlsHost(
        deviceId: presentedDeviceId,
        child: BrainActivityView(
        key: ValueKey('$sessionId:${messagesState.historyOpenRevision}'),
        messagesStream: null,
        initialMessages: messagesState.messages,
        sessionId: sessionId,
        composerSessionId: composerSessionId,
        pendingCardReveal: pendingCardReveal,
        viewImageMediaLoader: mediaLoaders.viewImage,
        userAttachmentMediaLoader: mediaLoaders.attachment,
        attachmentCapability: () => context.read<DeviceCapabilitiesCubit>().state.getForAgent(presentedDeviceId ?? ''),
        initialViewportAnchorEventId: viewportAnchorEventId,
        followLatestOnOpen: hasActiveWork,
        activityEligible: activityEligible,
        waitingIndicator: waitingIndicator,
        waitingCount: backgroundTasks.waitingCount,
        executionSnapshot: messagesState.executionSnapshot,
        onViewportAnchorChanged: presentedDeviceId == null || sessionId == null
            ? null
            : (eventId) => cacheRepository.recordSessionViewportAnchor(
                presentedDeviceId,
                sessionId,
                eventId,
              ),
        visualState: visualState,
        pendingSteerCancellationRequestIds: messagesState.pendingSteerCancellationRequestIds,
        pendingSteerSendNowInFlightMessageIds: messagesState.pendingSteerSendNowInFlightMessageIds,
        supportsPendingSteerSendNow: supportsPendingSteerSendNow,
        hasOlderHistory: messagesState.hasOlderHistory,
        isOlderHistoryLoading: messagesState.isOlderHistoryLoading,
        olderHistoryError: messagesState.olderHistoryError,
        onLoadOlderHistory: messagesState.isHistoryLoading || messagesState.requestedSessionId != null
            ? null
            : messagesCubit.loadOlderHistory,
        hasNewerHistory: messagesState.hasNewerHistory,
        isNewerHistoryLoading: messagesState.isNewerHistoryLoading,
        newerHistoryError: messagesState.newerHistoryError,
        onLoadNewerHistory: messagesState.isHistoryLoading || messagesState.requestedSessionId != null
            ? null
            : messagesCubit.loadNewerHistory,
        onLoadAnchoredHistory: messagesState.isHistoryLoading || messagesState.requestedSessionId != null
            ? null
            : messagesCubit.loadAnchoredHistory,
        onSendMessage: (text, {intent = MessageDeliveryIntent.auto, sendStamp}) async {
          await inputCubit.sendMessage(text, intent: intent, sendStamp: sendStamp);
        },
        onStop: () async {
          await inputCubit.stop();
        },
      ),
      ),
    );
    return RightPanelOpenIntent(
      openFile: rightPanelController == null ? null : onOpenFile,
      openBackgroundTasks: rightPanelController == null || !backgroundTasksAvailable
          ? null
          : () => rightPanelController!.open(const RightPanelTab.backgroundTasks()),
      child: conversation,
    );
  }
}
