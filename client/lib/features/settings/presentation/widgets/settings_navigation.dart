import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:sanad_client/core/navigation/account_landing.dart';
import 'package:sanad_client/core/navigation/app_routes.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/devices/presentation/utils/device_ui_mapper.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

enum SettingsDestination {
  profile,
  general,
  notifications,
  sessionsDevices,
  overview,
  providers,
  capabilities,
  privacySecurity,
  workspace,
}

class SettingsNavigation extends StatelessWidget {
  const SettingsNavigation({
    super.key,
    required this.devices,
    required this.activeDeviceId,
    required this.selectedDevice,
    required this.selectedDestination,
    required this.workspaces,
    required this.selectedWorkspaceId,
    required this.showAllWorkspaces,
    required this.onSelectPersonal,
    required this.onSelectDevice,
    required this.onSelectDeviceSection,
    required this.onSelectWorkspace,
    required this.onToggleWorkspaces,
  });

  final List<DeviceConfig> devices;
  final String? activeDeviceId;
  final DeviceConfig? selectedDevice;
  final SettingsDestination selectedDestination;
  final List<DeviceWorkspace> workspaces;
  final String? selectedWorkspaceId;
  final bool showAllWorkspaces;
  final ValueChanged<SettingsDestination> onSelectPersonal;
  final ValueChanged<DeviceConfig> onSelectDevice;
  final ValueChanged<SettingsDestination> onSelectDeviceSection;
  final ValueChanged<DeviceWorkspace> onSelectWorkspace;
  final VoidCallback onToggleWorkspaces;

  @override
  Widget build(BuildContext context) {
    final visibleWorkspaces = showAllWorkspaces ? workspaces : workspaces.take(6).toList();
    return Material(
      color: Colors.transparent, // Background handled by parent container
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The back action is fixed at the top of the page: it stays reachable
          // while the destination list scrolls.
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 24, 4, 8),
            child: Row(
              children: [
                IconButton(
                  key: const Key('settings_back_to_conversations_btn'),
                  icon: const Icon(Icons.arrow_back_rounded),
                  tooltip: AppLocalizations.of(context)!.backToConversations,
                  // Back goes where this account is eligible to be: a zero-device
                  // account returns to the zero-device surface, not to a
                  // device-less Home it cannot leave.
                  onPressed: () => context.go(AccountLanding.forCurrentAccount(context)),
                ),
                Text(
                  AppLocalizations.of(context)!.settings,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              children: [
                NavigationLabel(AppLocalizations.of(context)!.personal),
          NavigationTile(
            icon: Icons.person_outline,
            label: AppLocalizations.of(context)!.profile,
            navKey: 'profile',
            selected: selectedDestination == SettingsDestination.profile,
            onTap: () => onSelectPersonal(SettingsDestination.profile),
          ),
          NavigationTile(
            icon: Icons.tune,
            label: AppLocalizations.of(context)!.general,
            navKey: 'general',
            selected: selectedDestination == SettingsDestination.general,
            onTap: () => onSelectPersonal(SettingsDestination.general),
          ),
          NavigationTile(
            icon: Icons.notifications_none_rounded,
            label: AppLocalizations.of(context)!.notifications,
            navKey: 'notifications',
            selected: selectedDestination == SettingsDestination.notifications,
            onTap: () => onSelectPersonal(SettingsDestination.notifications),
          ),
          NavigationTile(
            icon: Icons.devices_other_outlined,
            label: AppLocalizations.of(context)!.sessionsDevices,
            navKey: 'sessions_devices',
            selected: selectedDestination == SettingsDestination.sessionsDevices,
            onTap: () => onSelectPersonal(SettingsDestination.sessionsDevices),
          ),
          Row(
            children: [
              Expanded(child: NavigationLabel(AppLocalizations.of(context)!.devices)),
              IconButton(
                onPressed: () => context.push(AppRoutes.addAgent),
                icon: const Icon(Icons.add, size: 19),
                tooltip: AppLocalizations.of(context)!.addDeviceTooltip,
              ),
            ],
          ),
          if (devices.isEmpty)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(AppLocalizations.of(context)!.noDevicesAvailable),
            ),
          for (final device in devices)
            DeviceNavigationTile(
              device: device,
              active: device.id == activeDeviceId,
              selected: device.id == selectedDevice?.id,
              onTap: () => onSelectDevice(device),
            ),
          const SizedBox(height: 18),
          if (selectedDevice != null) ...[
            NavigationLabel(
              AppLocalizations.of(context)!.deviceSettings(
                selectedDevice!.displayName(AppLocalizations.of(context)!),
              ),
            ),
            for (final item in [
              (SettingsDestination.overview, Icons.dashboard_outlined, AppLocalizations.of(context)!.overview, 'overview'),
              (SettingsDestination.providers, Icons.hub_outlined, AppLocalizations.of(context)!.providers, 'providers'),
            ])
              Padding(
                padding: const EdgeInsets.only(left: 0),
                child: NavigationTile(
                  icon: item.$2,
                  label: item.$3,
                  navKey: item.$4,
                  selected: selectedDestination == item.$1,
                  onTap: () => onSelectDeviceSection(item.$1),
                ),
              ),
            NavigationLabel(AppLocalizations.of(context)!.privacyAndSecurity),
            NavigationTile(
              icon: Icons.shield_outlined,
              label: AppLocalizations.of(context)!.secrets,
              navKey: 'privacy_security',
              selected: selectedDestination == SettingsDestination.privacySecurity,
              onTap: () => onSelectDeviceSection(SettingsDestination.privacySecurity),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 30),
              child: NavigationLabel(AppLocalizations.of(context)!.workspaces),
            ),
            for (final workspace in visibleWorkspaces)
              Padding(
                padding: const EdgeInsets.only(left: 18),
                child: NavigationTile(
                  key: Key('nav_workspace_${workspace.name}'),
                  icon: Icons.folder_outlined,
                  label: workspace.name,
                  navKey: 'workspace_${workspace.id}',
                  selected: selectedDestination == SettingsDestination.workspace && workspace.id == selectedWorkspaceId,
                  onTap: () => onSelectWorkspace(workspace),
                ),
              ),
            if (workspaces.length > 6)
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: TextButton(
                  key: const Key('settings_show_all_workspaces_btn'),
                  onPressed: onToggleWorkspaces,
                  child: Text(
                    showAllWorkspaces
                        ? AppLocalizations.of(context)!.showLess
                        : AppLocalizations.of(context)!.showAll(workspaces.length),
                  ),
                ),
              ),
          ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class NavigationLabel extends StatelessWidget {
  const NavigationLabel(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 18, 12, 6),
      child: Text(
        label,
        style: TextStyle(
          color: theme.colorScheme.onSurfaceVariant,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

class NavigationTile extends StatelessWidget {
  const NavigationTile({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    required this.navKey,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// Stable locale-independent identifier for driver/UI automation. Required:
  /// a key must never be derived from a localized label (issue 339 review 2).
  final String navKey;

  @override
  Widget build(BuildContext context) => ListTile(
    key: Key('nav_tile_$navKey'),
    dense: true,
    selected: selected,
    selectedTileColor: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.15),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    leading: Icon(icon, size: 20),
    title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    onTap: onTap,
  );
}

class DeviceNavigationTile extends StatelessWidget {
  const DeviceNavigationTile({
    super.key,
    required this.device,
    required this.active,
    required this.selected,
    required this.onTap,
  });

  final DeviceConfig device;
  final bool active;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textStyle = device.isOnline
        ? null
        : TextStyle(color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6));

    return ListTile(
      key: Key('nav_device_${device.name}'),
      dense: true,
      selected: selected,
      selectedTileColor: theme.colorScheme.secondaryContainer.withValues(alpha: 0.15),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      leading: device.buildIcon(context, size: 16),
      title: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Expanded(
            child: Text(
              device.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textStyle,
            ),
          ),
          if (device.isOnline) ...[
            const SizedBox(width: 6),
            Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(
                color: Colors.green,
                shape: BoxShape.circle,
              ),
            ),
          ],
          if (device.isLocalReachable) ...[
            const SizedBox(width: 6),
            const _LocalBadge(),
          ],
          if (active) ...[
            const SizedBox(width: 8),
            Icon(Icons.check, size: 12, color: theme.colorScheme.primary),
          ],
        ],
      ),
      trailing: selected ? const Icon(Icons.expand_more) : null,
      onTap: onTap,
    );
  }
}

class _LocalBadge extends StatelessWidget {
  const _LocalBadge();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondary.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        AppLocalizations.of(context)!.localBadge,
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w600,
          color: theme.colorScheme.secondary,
        ),
      ),
    );
  }
}
