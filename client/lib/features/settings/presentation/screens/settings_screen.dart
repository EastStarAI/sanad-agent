import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/navigation/account_landing.dart';
import 'package:sanad_client/core/presentation/widgets/workspace_navigation_shortcuts.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/device_conversation_cache_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/workspace_browser_dialog.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/settings/data/tool_groups_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/utils/toast_utils.dart';
import 'package:sanad_client/features/settings/data/account_lifecycle_repository.dart';
import 'package:sanad_client/features/settings/presentation/bloc/account_lifecycle_cubit.dart';

import '../widgets/settings_navigation.dart';
import '../widgets/settings_pages/capabilities_page.dart';
import '../widgets/settings_pages/device_overview_page.dart';
import '../widgets/settings_pages/empty_device_page.dart';
import '../widgets/settings_pages/general_page.dart';
import '../widgets/settings_pages/notifications_page.dart';
import '../widgets/settings_pages/profile_page.dart';
import '../widgets/settings_pages/providers_page.dart';
import '../widgets/settings_pages/secrets_page.dart';
import '../widgets/settings_pages/workspace_change_path.dart';
import '../widgets/settings_pages/workspace_page.dart';
import '../widgets/sessions_devices_page.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import '../widgets/settings_widgets.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _cache = getIt<ConversationCacheRepository>();
  late final CapabilitiesTabMemory _tabMemory;
  SettingsDestination _destination = SettingsDestination.general;
  late CapabilityTab _capabilitiesTab;
  String? _selectedDeviceId;
  String? _selectedWorkspaceId;
  bool _showAllWorkspaces = false;
  bool _appliedRouteIntent = false;
  int _webSearchFocusRequest = 0;
  late final AccountLifecycleCubit _accountLifecycleCubit;

  @override
  void initState() {
    super.initState();
    _accountLifecycleCubit = AccountLifecycleCubit(
      getIt<AccountLifecycleRepository>(),
    );
    _tabMemory = getIt<CapabilitiesTabMemory>();
    _capabilitiesTab = _tabMemory.selected ?? CapabilityTab.connectors;
  }

  @override
  void dispose() {
    unawaited(_accountLifecycleCubit.close());
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_appliedRouteIntent) return;

    // Read route intent without depending on the route-registry scope: a
    // pushed page (for example the custom-server form) must not rebuild the
    // whole Settings tree when it opens or closes.
    final queryParams = GoRouter.maybeOf(context)?.state.uri.queryParameters ?? const <String, String>{};
    final section = queryParams['section'];
    final queryDeviceId = queryParams['device_id'];
    final queryWorkspaceId = queryParams['workspace_id'];

    final state = context.read<DeviceCubit>().state;
    if (state is DeviceActive || state is DeviceNoActive) {
      _appliedRouteIntent = true;
      final agents = state is DeviceActive ? state.agents : (state as DeviceNoActive).agents;
      final activeDevice = state is DeviceActive ? state.activeAgent : null;
      final targetDevice = agents.where((a) => a.id == queryDeviceId).firstOrNull ?? activeDevice ?? agents.firstOrNull;

      if (targetDevice != null) {
        _selectedDeviceId = targetDevice.id;
        unawaited(_cache.refreshWorkspaces(targetDevice));
      }

      // Personal sections resolve without a device: the account owns Profile and
      // General, and a brand-new account has no device to scope them to. A
      // device-scoped section without a device keeps the empty-device page.
      if (section == null) {
        if (targetDevice != null) {
          _destination = SettingsDestination.overview;
        }
      } else if (section == 'device' || section == 'overview') {
        _destination = SettingsDestination.overview;
      } else if (section == 'providers') {
        _destination = SettingsDestination.providers;
      } else if (resolveCapabilityTab(section: section, tab: queryParams['tab']) case final tab?) {
        // Removed destinations keep resolving, on the capabilities tab that
        // owns their content, so no setting is reachable through two entries.
        _destination = SettingsDestination.capabilities;
        _capabilitiesTab =
            namedCapabilityTab(
              section: section,
              tab: queryParams['tab'],
            ) ??
            _tabMemory.selected ??
            tab;
        _tabMemory.remember(_capabilitiesTab);
      } else {
        final matchedDest = SettingsDestination.values.where((d) => d.name == section).firstOrNull;
        if (matchedDest != null) {
          _destination = matchedDest;
        }
      }
      if (_destination == SettingsDestination.workspace &&
          targetDevice != null &&
          queryWorkspaceId != null &&
          queryWorkspaceId.isNotEmpty) {
        _selectedWorkspaceId = queryWorkspaceId;
        _showAllWorkspaces = true;
      }
    }
  }

  void _selectDevice(DeviceConfig device) {
    setState(() {
      _selectedDeviceId = device.id;
      _selectedWorkspaceId = null;
      _destination = SettingsDestination.overview;
      _showAllWorkspaces = false;
    });
    unawaited(_cache.refreshWorkspaces(device));
  }

  void _selectPersonal(SettingsDestination destination) {
    setState(() {
      _destination = destination;
      _selectedWorkspaceId = null;
    });
  }

  /// Hands the Web Search task off to the selected device's overview without
  /// changing device identity and asks that page to reveal its Web Search card.
  void _openWebSearchFromProviders() {
    setState(() {
      _destination = SettingsDestination.overview;
      _selectedWorkspaceId = null;
      _webSearchFocusRequest++;
    });
  }

  /// Switches this page to one capability tab without leaving Settings.
  void _openCapabilityTab(CapabilityTab tab) {
    _tabMemory.remember(tab);
    setState(() {
      _destination = SettingsDestination.capabilities;
      _capabilitiesTab = tab;
    });
  }

  Future<void> _renameWorkspace(
    DeviceConfig device,
    DeviceWorkspace workspace,
  ) async {
    var value = workspace.name;
    final l10n = AppLocalizations.of(context)!;
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.renameWorkspaceTitle),
        content: TextFormField(
          cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,

          initialValue: workspace.name,
          autofocus: true,
          decoration: InputDecoration(labelText: l10n.workspaceNameLabel),
          onChanged: (v) => value = v,
          onFieldSubmitted: (v) => Navigator.of(dialogContext).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(value),
            child: Text(l10n.rename),
          ),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      await _cache.renameWorkspace(
        device,
        workspaceId: workspace.id,
        displayName: name,
      );
    } catch (error) {
      if (mounted) {
        ToastUtils.showError(
          context,
          _workspaceMutationError(error, 'Could not rename workspace.'),
        );
      }
    }
  }

  Future<void> _changeWorkspacePath(
    DeviceConfig device,
    DeviceWorkspace workspace,
  ) async {
    await showWorkspaceChangePathFlow(
      context: context,
      cache: _cache,
      device: device,
      workspace: workspace,
      browser: WorkspaceBrowserCallbacks.forDevice(_cache, device),
    );
  }

  Future<void> _removeWorkspace(
    DeviceConfig device,
    DeviceWorkspace workspace,
  ) async {
    try {
      await _cache.removeWorkspace(device, workspaceId: workspace.id);
      if (!mounted) return;
      setState(() {
        _selectedWorkspaceId = null;
        _destination = SettingsDestination.overview;
      });
      ToastUtils.showSuccess(context, 'Workspace removed from Sanad.');
    } catch (error) {
      if (mounted) {
        ToastUtils.showError(
          context,
          _workspaceMutationError(error, 'Could not remove workspace.'),
        );
      }
    }
  }

  String _workspaceMutationError(Object error, String fallback) {
    return switch (error) {
      StateError() => error.message.toString(),
      FormatException() => error.message,
      _ => fallback,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // The same Back shortcut the conversation workspace answers, so a keyboard
    // user leaves Settings exactly the way the fixed Back button does.
    return WorkspaceNavigationShortcuts(
      onBack: () => context.go(AccountLanding.forCurrentAccount(context)),
      child: BlocBuilder<DeviceCubit, DeviceState>(
        builder: (context, state) {
          final devices = switch (state) {
            DeviceActive() => state.agents,
            DeviceNoActive() => state.agents,
            _ => const <DeviceConfig>[],
          }.where((device) => !device.isLocalInventoryDevice || device.isLocalReachable).toList();
          final activeDevice = state is DeviceActive ? state.activeAgent : null;
          final selected = devices.where((device) => device.id == _selectedDeviceId).firstOrNull;

          return BlocProvider.value(
            value: _accountLifecycleCubit,
            child: StreamBuilder<DeviceConversationCacheSnapshot>(
              stream: _cache.snapshotStream,
              initialData: _cache.snapshot,
              builder: (context, cacheSnapshot) {
                final workspaces = selected == null
                    ? const <DeviceWorkspace>[]
                    : cacheSnapshot.data?.contexts[selected.id]?.workspaces.workspaces ?? const <DeviceWorkspace>[];
                final selectedWorkspace = workspaces
                    .where((workspace) => workspace.id == _selectedWorkspaceId)
                    .firstOrNull;

                return LayoutBuilder(
                  builder: (context, constraints) {
                    final compact = SettingsLayout.isCompact(constraints.maxWidth);
                    final navigation = SettingsNavigation(
                      devices: devices,
                      activeDeviceId: activeDevice?.id,
                      selectedDevice: selected,
                      selectedDestination: _destination,
                      workspaces: workspaces,
                      selectedWorkspaceId: _selectedWorkspaceId,
                      showAllWorkspaces: _showAllWorkspaces,
                      onSelectPersonal: (dest) {
                        _selectPersonal(dest);
                        if (compact) Navigator.of(context).pop();
                      },
                      onSelectDevice: (device) {
                        _selectDevice(device);
                        if (compact) Navigator.of(context).pop();
                      },
                      onSelectDeviceSection: (destination) {
                        setState(() {
                          _destination = destination;
                          _selectedWorkspaceId = null;
                        });
                        if (compact) Navigator.of(context).pop();
                      },
                      onSelectWorkspace: (workspace) {
                        setState(() {
                          _selectedWorkspaceId = workspace.id;
                          _destination = SettingsDestination.workspace;
                        });
                        if (compact) Navigator.of(context).pop();
                      },
                      onToggleWorkspaces: () => setState(() => _showAllWorkspaces = !_showAllWorkspaces),
                    );
                    final content = _buildContent(
                      context,
                      devices,
                      selected,
                      activeDevice,
                      selectedWorkspace,
                    );

                    if (compact) {
                      return Scaffold(
                        backgroundColor: Colors.transparent,
                        appBar: AppBar(
                          backgroundColor: Colors.transparent,
                          title: Text(l10n.settings),
                          leading: IconButton(
                            key: const Key('settings_back_to_conversations_btn'),
                            icon: const Icon(Icons.arrow_back_rounded),
                            tooltip: l10n.backToConversations,
                            // Same eligibility rule as the wide-layout back action:
                            // a zero-device account returns to the zero-device
                            // surface instead of a device-less Home.
                            onPressed: () => context.go(AccountLanding.forCurrentAccount(context)),
                          ),
                          actions: [
                            Builder(
                              builder: (context) {
                                return IconButton(
                                  key: const Key('settings_menu_btn'),
                                  icon: const Icon(Icons.menu_rounded),
                                  tooltip: l10n.openSettingsMenu,
                                  onPressed: () => Scaffold.of(context).openDrawer(),
                                );
                              },
                            ),
                          ],
                        ),
                        drawer: Drawer(
                          backgroundColor: Theme.of(context).colorScheme.surface.withValues(alpha: 0.85),
                          child: SafeArea(child: navigation),
                        ),
                        body: content,
                      );
                    }
                    return Scaffold(
                      backgroundColor: Colors.transparent,
                      body: SafeArea(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: 300,
                              margin: EdgeInsetsDirectional.only(
                                start: AppPlatform.isMacOS ? 8 : 0,
                                top: AppPlatform.isMacOS ? 8 : 0,
                                bottom: AppPlatform.isMacOS ? 8 : 0,
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: GlassBackdropFilter(
                                  filter: ImageFilter.blur(sigmaX: 15, sigmaY: 15),
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.50),
                                      border: Border.all(
                                        color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.25),
                                      ),
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: navigation,
                                  ),
                                ),
                              ),
                            ),
                            Expanded(child: content),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          );
        },
      ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    List<DeviceConfig> devices,
    DeviceConfig? selected,
    DeviceConfig? activeDevice,
    DeviceWorkspace? workspace,
  ) {
    if (_destination == SettingsDestination.profile) return const ProfilePage();
    if (_destination == SettingsDestination.general) return const GeneralPage();
    if (_destination == SettingsDestination.notifications) return const NotificationsPage();
    if (_destination == SettingsDestination.sessionsDevices) {
      return SessionsDevicesPage(
        devices: devices,
        onOpenDevice: _selectDevice,
      );
    }
    if (selected == null) return const EmptyDevicePage();

    return switch (_destination) {
      SettingsDestination.overview => DeviceOverviewPage(
        key: ValueKey('overview-${selected.id}'),
        device: selected,
        isActive: selected.id == activeDevice?.id,
        focusWebSearchRequest: _webSearchFocusRequest,
        onOpenToolGroups: () => _openCapabilityTab(CapabilityTab.tools),
      ),
      SettingsDestination.providers => ProvidersPage(
        key: ValueKey('providers-${selected.id}'),
        device: selected,
        onOpenWebSearch: _openWebSearchFromProviders,
      ),
      SettingsDestination.capabilities => CapabilitiesPage(
        key: ValueKey('capabilities-${selected.id}'),
        device: selected,
        initialTab: _capabilitiesTab,
        scope: ToolControlScope.global,
        onTabChanged: (tab) {
          _capabilitiesTab = tab;
          _tabMemory.remember(tab);
        },
      ),
      SettingsDestination.privacySecurity => SettingsSecretsPage(
        key: ValueKey('secrets-${selected.id}'),
        device: selected,
      ),
      SettingsDestination.workspace when workspace != null => WorkspacePage(
        key: ValueKey('workspace-${selected.id}-${workspace.id}'),
        device: selected,
        workspace: workspace,
        onRename: () => _renameWorkspace(selected, workspace),
        onChangePath: workspaceChangePathAction(
          device: selected,
          action: () => _changeWorkspacePath(selected, workspace),
        ),
        onRemove: selected.isOnline ? () => _removeWorkspace(selected, workspace) : null,
      ),
      _ => const EmptyDevicePage(),
    };
  }
}
