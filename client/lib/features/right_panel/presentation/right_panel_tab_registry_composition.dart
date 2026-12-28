import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/background_task_source_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_workspace_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../domain/right_panel_tab.dart';
import 'right_panel_controller.dart';
import 'right_panel_registry.dart';
import 'tabs/background_tasks_menu_entry.dart';
import 'tabs/background_tasks_projection.dart';
import 'tabs/background_tasks_tab_host.dart';
import 'tabs/conversation_details_connector.dart';
import 'tabs/file_viewer_tab.dart';
import 'tabs/files_tab.dart';

/// The production tab set of the right panel: Conversation details, Files and
/// Background tasks, each with its body, localized label and plus-menu entry.
/// The host and the sheet render whatever this registry holds, so the panel's
/// tab composition stays in one place instead of in its caller.
RightPanelTabRegistry composeRightPanelTabRegistry({
  required RightPanelController controller,
  required FilesTreeController filesTreeController,
  required FileViewerStore fileViewerStore,
  required Future<bool> Function(String) onCancelBackgroundTask,
  required Future<bool> Function(DeviceSuspendedRequest) onSkipWaitingRequest,
  void Function(String sessionId, String requestId)? onOpenPendingCard,
  BackgroundTasksProjection? backgroundTasksProjection,
  BackgroundTaskSourceCubit? backgroundTaskSource,
}) {
  return RightPanelTabRegistry()
    ..register(
      RightPanelTabKind.conversationDetails,
      builder: (context, tab) => const ConversationDetailsConnector(),
      label: (context, tab) => AppLocalizations.of(context)!.rightPanelDetailsTabTitle,
      menu: const RightPanelTabMenuEntry(
        icon: Symbols.info,
        tab: RightPanelTab.conversationDetails(),
      ),
    )
    ..register(
      RightPanelTabKind.files,
      builder: (context, tab) => Builder(
        builder: (context) {
          final session = context.select<SessionCubit, Session?>((cubit) => cubit.state.selectedSession);
          final device = context.select<DeviceCubit, DeviceConfig?>(
            (cubit) => switch (cubit.state) {
              DeviceActive(:final agents) => agents.where((agent) => agent.id == session?.deviceId).firstOrNull,
              _ => null,
            },
          );
          return FilesTab(
            treeController: filesTreeController,
            fileStore: fileViewerStore,
            panel: controller,
            device: device,
            sessionId: session?.id,
            workspaceId: session?.groupWorkspaceId,
            workspaceRootPath: session?.workspacePath,
            tab: tab,
          );
        },
      ),
      label: (context, tab) =>
          tab.filePath != null ? fileTabLabel(tab.filePath!) : AppLocalizations.of(context)!.rightPanelFilesTabTitle,
      menu: const RightPanelTabMenuEntry(
        icon: Symbols.folder,
        tab: RightPanelTab.files(),
      ),
    )
    ..register(
      RightPanelTabKind.backgroundTasks,
      builder: (context, tab) {
        final session = context.select<SessionCubit, Session?>((cubit) => cubit.state.selectedSession);
        final device = context.select<DeviceCubit, DeviceConfig?>(
          (cubit) => switch (cubit.state) {
            DeviceActive(:final agents) =>
              agents.where((agent) => SessionWorkspaceCoordinator.sessionMatchesAgent(session, agent)).firstOrNull,
            _ => null,
          },
        );
        return BackgroundTasksTabHost(
          onCancelTask: onCancelBackgroundTask,
          onSkipRequest: onSkipWaitingRequest,
          onOpenCard: onOpenPendingCard,
          onDismissSheet: controller.dismiss,
          online: device?.isOnline ?? false,
          source: backgroundTaskSource,
        );
      },
      label: (context, tab) => AppLocalizations.of(context)!.rightPanelBackgroundTasksTabTitle,
      menu: backgroundTasksMenuEntry(),
    );
}
