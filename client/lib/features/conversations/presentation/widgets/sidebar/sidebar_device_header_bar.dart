import 'package:flutter/material.dart';
import 'package:sanad_client/core/navigation/nav_trace.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/app_menu.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

import '../../../../devices/domain/models/device_config.dart';
import '../../../../devices/presentation/utils/device_ui_mapper.dart';

/// Persistent device selector + settings affordance at the top of the sidebar.
///
/// Gate C0 ownership: this widget reads only the device list and active device
/// from [DeviceCubit]. It emits a [onDeviceSelected] intent and a
/// [onSettingsTapped] intent; it never opens screens or mutates cache itself.
/// Device switching is always available — an offline device still shows its
/// cached sidebar (Plan 32c §behavior).
class SidebarDeviceHeaderBar extends StatelessWidget {
  final List<DeviceConfig> devices;
  final DeviceConfig? activeDevice;
  final ValueChanged<DeviceConfig> onDeviceSelected;
  final VoidCallback onSettingsTapped;
  final bool isDrawerMode;
  final bool isLoadingFromBackend;

  const SidebarDeviceHeaderBar({
    super.key,
    required this.devices,
    required this.activeDevice,
    required this.onDeviceSelected,
    required this.onSettingsTapped,
    this.isDrawerMode = false,
    this.isLoadingFromBackend = false,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              label: l10n.deviceSelector,
              child: _DeviceDropdown(
                devices: devices,
                activeDevice: activeDevice,
                onDeviceSelected: onDeviceSelected,
                onSettingsTapped: onSettingsTapped,
                isLoadingFromBackend: isLoadingFromBackend,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DeviceDropdown extends StatelessWidget {
  final List<DeviceConfig> devices;
  final DeviceConfig? activeDevice;
  final ValueChanged<DeviceConfig> onDeviceSelected;
  final VoidCallback onSettingsTapped;
  final bool isLoadingFromBackend;

  const _DeviceDropdown({
    required this.devices,
    required this.activeDevice,
    required this.onDeviceSelected,
    required this.onSettingsTapped,
    this.isLoadingFromBackend = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;

    // Show loading state while fetching from backend
    if (devices.isEmpty && isLoadingFromBackend) {
      return Row(
        children: [
          SizedBox.square(
            dimension: 16,
            child: AppProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation(theme.colorScheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            l10n.devicesLoading,
            style: TextStyle(
              color: theme.colorScheme.onSurfaceVariant,
              fontSize: 13,
            ),
          ),
        ],
      );
    }

    if (devices.isEmpty) {
      return Text(
        l10n.noDevices,
        style: TextStyle(
          color: theme.colorScheme.onSurfaceVariant,
          fontSize: 13,
        ),
      );
    }

    final displayWidget = Row(
      children: [
        if (activeDevice != null) ...[
          activeDevice!.buildIcon(context, size: 16),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Text(
            activeDevice?.displayName(l10n) ?? l10n.noDevices,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: theme.colorScheme.onSurface,
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        if (activeDevice != null && activeDevice!.isOnline) ...[
          const SizedBox(width: 6),
          _DeviceStatusDot(device: activeDevice!),
        ],
        if (activeDevice?.isLocalReachable == true) ...[
          const SizedBox(width: 6),
          const _LocalBadge(),
        ],
        const SizedBox(width: 6),
        Icon(
          Icons.keyboard_arrow_down_rounded,
          color: theme.colorScheme.onSurfaceVariant,
          size: 18,
        ),
      ],
    );

    return AppMenuButton<Object?>(
      key: const Key('sidebar_device_switcher_btn'),
      scope: (activeDevice?.id, devices.map((d) => '${d.id}:${d.isOnline}:${d.isLocalReachable}').join(',')),
      tooltip: '',
      offset: const Offset(0, 26),
      onSelected: (value) {
        if (value == 'manage_devices') {
          onSettingsTapped();
        } else if (value is DeviceConfig) {
          onDeviceSelected(value);
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: theme.colorScheme.outline.withValues(alpha: 0.4)),
        ),
        child: displayWidget,
      ),
      menuBuilder: (context) {
        navTrace(
          'ui.deviceMenu',
          devices
              .map((device) => '${device.name}[online=${device.isOnline} local=${device.isLocalReachable}]')
              .join(' '),
        );
        final muted = AppGlass.mutedInk(context);
        return AppMenu<Object?>(
          showCheckSlot: true,
          entries: [
            for (final device in devices)
              AppMenuItem<Object?>(
                // The key stays on the stored name, never the translated label, so
                // it does not change identity with the interface language.
                key: Key('sidebar_device_item_${device.name}'),
                value: device,
                label: device.displayName(l10n),
                leading: device.buildIcon(context, size: 20),
                trailing: device.isOnline || device.isLocalReachable
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (device.isOnline) _DeviceStatusDot(device: device),
                          if (device.isOnline && device.isLocalReachable) const SizedBox(width: 6),
                          if (device.isLocalReachable) const _LocalBadge(),
                        ],
                      )
                    : null,
                selected: device.id == activeDevice?.id,
              ),
            const AppMenuDivider<Object?>(),
            AppMenuItem<Object?>(
              key: const Key('sidebar_device_management_btn'),
              value: 'manage_devices',
              label: l10n.deviceSettingsTitle,
              leading: Icon(Icons.settings_outlined, size: 20, color: muted),
            ),
          ],
        );
      },
    );
  }
}

class _DeviceStatusDot extends StatelessWidget {
  final DeviceConfig device;
  const _DeviceStatusDot({required this.device});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        color: device.isOnline ? Colors.green : Colors.grey,
        shape: BoxShape.circle,
      ),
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
