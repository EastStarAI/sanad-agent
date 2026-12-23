import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../domain/right_panel_tab.dart';
import 'right_panel_controller.dart';
import 'right_panel_registry.dart';
import 'tabs/background_tasks_menu_entry.dart';
import 'tabs/background_tasks_tab_host.dart';
import 'tabs/conversation_details_connector.dart';
import 'tabs/file_viewer_tab.dart';
import 'tabs/files_tab.dart';

/// The production tab set of the right panel: Conversation details, Files,
/// File and Background tasks, each with its body, localized label and plus-menu
/// entry. The host and the sheet render whatever this registry holds, so the
/// panel's tab composition stays in one place instead of in its caller.
RightPanelTabRegistry composeRightPanelTabRegistry({
  required RightPanelController controller,
  required FilesTreeController filesTreeController,
  required FileViewerStore fileViewerStore,
  required ValueChanged<String> onCancelBackgroundTask,
  required void Function(String sessionId, String requestId) onOpenPendingCard,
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
            controller: filesTreeController,
            device: device,
            workspaceId: session?.groupWorkspaceId,
            onOpenFile: (path) => controller.open(RightPanelTab.file(path)),
          );
        },
      ),
      label: (context, tab) => AppLocalizations.of(context)!.rightPanelFilesTabTitle,
      menu: const RightPanelTabMenuEntry(
        icon: Symbols.folder,
        tab: RightPanelTab.files(),
      ),
    )
    ..register(
      RightPanelTabKind.file,
      builder: (context, tab) => Builder(
        builder: (context) {
          final session = context.select<SessionCubit, Session?>((cubit) => cubit.state.selectedSession);
          final device = context.select<DeviceCubit, DeviceConfig?>(
            (cubit) => switch (cubit.state) {
              DeviceActive(:final agents) => agents.where((agent) => agent.id == session?.deviceId).firstOrNull,
              _ => null,
            },
          );
          return FileViewerTab(
            store: fileViewerStore,
            device: device,
            sessionId: session?.id,
            workspaceId: session?.groupWorkspaceId,
            path: tab.id,
            onClose: () => controller.close(tab),
          );
        },
      ),
      label: (context, tab) => fileTabLabel(tab.id),
    )
    ..register(
      RightPanelTabKind.backgroundTasks,
      builder: (context, tab) => BackgroundTasksTabHost(
        onCancelTask: onCancelBackgroundTask,
        onOpenCard: onOpenPendingCard,
        onDismissSheet: controller.dismiss,
      ),
      label: (context, tab) => AppLocalizations.of(context)!.rightPanelBackgroundTasksTabTitle,
      menu: backgroundTasksMenuEntry(),
    );
}
