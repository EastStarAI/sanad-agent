import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';

import '../../domain/right_panel_tab.dart';
import '../right_panel_registry.dart';

/// The plus-menu entry of the Background tasks tab.
RightPanelTabMenuEntry backgroundTasksMenuEntry() => RightPanelTabMenuEntry(
  icon: Symbols.pending_actions,
  tab: const RightPanelTab.backgroundTasks(),
  isAvailable: agentAdvertisesBackgroundTools,
);

/// Whether the presented Agent advertises `background_tools_v1`.
///
/// Both scopes are read as nullable: a surface that carries neither hides the
/// entry instead of throwing, so the menu stays safe in a bare test harness
/// and in the sheet before its scope is provided.
bool agentAdvertisesBackgroundTools(BuildContext context) {
  final deviceId = context.select<SessionCubit?, String?>(
    (cubit) => cubit?.state.selectedSession?.deviceId,
  );
  return context.select<DeviceCapabilitiesCubit?, bool>(
    (cubit) => cubit?.state.getForAgent(deviceId ?? '').backgroundCapableTools.isNotEmpty ?? false,
  );
}
