import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_menu_entry.dart';

/// A right panel registry with one simple body and label per tab kind, so
/// widget tests can exercise the presentation without the real tabs.
RightPanelTabRegistry buildTestRightPanelRegistry() {
  return RightPanelTabRegistry()
    ..register(
      RightPanelTabKind.conversationDetails,
      builder: (context, tab) => const Text('details body'),
      label: (context, tab) => 'Details',
      menu: const RightPanelTabMenuEntry(
        icon: Symbols.info,
        tab: RightPanelTab.conversationDetails(),
      ),
    )
    ..register(
      RightPanelTabKind.files,
      builder: (context, tab) => const Text('files body'),
      label: (context, tab) => 'Files',
      menu: const RightPanelTabMenuEntry(
        icon: Symbols.folder,
        tab: RightPanelTab.files(),
      ),
    )
    ..register(
      RightPanelTabKind.file,
      builder: (context, tab) => Text('file body ${tab.id}'),
      label: (context, tab) => tab.id,
    )
    ..register(
      RightPanelTabKind.backgroundTasks,
      builder: (context, tab) => const Text('background tasks body'),
      label: (context, tab) => 'Background tasks',
      menu: backgroundTasksMenuEntry(),
    );
}

/// Wraps [child] with the scopes the plus-menu capability gate reads: the
/// selected session's Agent and that Agent's advertised capabilities.
Widget withRightPanelMenuScopes(
  Widget child, {
  required String deviceId,
  required bool backgroundCapable,
  bool includeSession = true,
  bool includeCapabilities = true,
}) {
  final capability = backgroundCapable
      ? const Capability(backgroundCapableTools: {'shell_execute'})
      : const Capability();
  final providers = <BlocProvider<dynamic>>[
    if (includeSession)
      BlocProvider<SessionCubit>.value(value: _StubSessionCubit(deviceId)),
    if (includeCapabilities)
      BlocProvider<DeviceCapabilitiesCubit>.value(
        value: _StaticCapabilitiesCubit({deviceId: capability}),
      ),
  ];
  if (providers.isEmpty) return child;
  return MultiBlocProvider(providers: providers, child: child);
}

class _StubSessionCubit extends Cubit<SessionState> implements SessionCubit {
  _StubSessionCubit(String deviceId)
    : super(
        SessionState(
          selectedSession: Session(
            id: 'session-1',
            title: 'Session',
            deviceId: deviceId,
            createdAt: DateTime.utc(2026, 1, 1),
            updatedAt: DateTime.utc(2026, 1, 1),
          ),
        ),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StaticCapabilitiesCubit extends Cubit<DeviceCapabilitiesState> implements DeviceCapabilitiesCubit {
  _StaticCapabilitiesCubit(Map<String, Capability> capabilitiesByAgentId)
    : super(DeviceCapabilitiesState(capabilitiesByAgentId: capabilitiesByAgentId));

  @override
  Future<void> ensureFreshForAgent(DeviceConfig agent, {bool force = false}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
