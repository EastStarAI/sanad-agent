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
/// Both scopes are required: a missing `SessionCubit` or
/// `DeviceCapabilitiesCubit` fails loudly instead of looking like an Agent
/// without the capability.
bool agentAdvertisesBackgroundTools(BuildContext context) {
  final deviceId = context.select<SessionCubit, String?>(
    (cubit) => cubit.state.selectedSession?.deviceId,
  );
  return context.select<DeviceCapabilitiesCubit, bool>(
    (cubit) => cubit.state.getForAgent(deviceId ?? '').backgroundCapableTools.isNotEmpty,
  );
}
