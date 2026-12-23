import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/capabilities_page.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The capabilities page hosted in the main pane of the device chrome.
///
/// It is the content slot of `/conversations/:deviceId/capabilities`, the same
/// way `SchedulesRouteSurface` is the content slot of the schedule routes: the
/// page keeps the real sidebar and this screen's provider tree. The surface
/// also records itself in the conversation history, so the sidebar's Back and
/// Forward buttons move between the capabilities page and conversations like
/// any other page instead of skipping over it.
class CapabilitiesRouteSurface extends StatefulWidget {
  const CapabilitiesRouteSurface({
    super.key,
    required this.deviceId,
    this.initialTab = CapabilityTab.connectors,
  });

  final String deviceId;

  /// The tab the page opens on. A route may name one; Connectors is the
  /// default because it is the page's first tab.
  final CapabilityTab initialTab;

  @override
  State<CapabilitiesRouteSurface> createState() =>
      _CapabilitiesRouteSurfaceState();
}

class _CapabilitiesRouteSurfaceState extends State<CapabilitiesRouteSurface> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.deviceId.isEmpty) return;
      final deviceCubit = context.read<DeviceCubit>();
      final active = switch (deviceCubit.state) {
        DeviceActive(:final activeAgent) => activeAgent,
        _ => null,
      };
      if (active?.id != widget.deviceId) {
        unawaited(deviceCubit.setActiveAgent(widget.deviceId));
      }
      if (getIt.isRegistered<ConversationHistoryController>()) {
        getIt<ConversationHistoryController>().reconcile(
          ConversationDestination.capabilities(deviceId: widget.deviceId),
        );
      }
    });
  }

  /// Leaves the surface through the history the sidebar shows.
  ///
  /// Back pops to the page the user came from; with nothing behind it the
  /// device's conversation surface is the honest fallback.
  void _goBack() {
    final history = getIt.isRegistered<ConversationHistoryController>()
        ? getIt<ConversationHistoryController>()
        : null;
    final destination = history != null && history.snapshot.canGoBack
        ? history.goBack()
        : ConversationDestination.conversationsList(deviceId: widget.deviceId);
    if (destination != null) context.go(destination.routePath);
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<DeviceCubit, DeviceState>(
      builder: (context, state) {
        final devices = switch (state) {
          DeviceActive(:final agents) => agents,
          DeviceNoActive(:final agents) => agents,
          _ => const <DeviceConfig>[],
        };
        final active = state is DeviceActive ? state.activeAgent : null;
        final device = devices
                .where((candidate) => candidate.id == widget.deviceId)
                .firstOrNull ??
            active ??
            devices.firstOrNull;
        if (device == null) {
          return const SizedBox.shrink();
        }
        return LayoutBuilder(
          builder: (context, constraints) {
            final compact = SettingsLayout.isCompact(constraints.maxWidth);
            return CapabilitiesPage(
              key: ValueKey('capabilities-surface-${device.id}'),
              device: device,
              initialTab: widget.initialTab,
              headerLeading: compact
                  ? IconButton(
                      key: const Key('capabilities_back_btn'),
                      tooltip: AppLocalizations.of(context)!.backToConversations,
                      onPressed: _goBack,
                      icon: const Icon(Symbols.arrow_back_rounded, size: 20),
                    )
                  : null,
            );
          },
        );
      },
    );
  }
}
