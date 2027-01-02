import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_flow.dart';
import 'package:sanad_client/features/read_aloud/presentation/read_aloud_cubit.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_read_aloud_change_sheet.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';

/// The one read-aloud control of a final answer: speaker, loading, pause and
/// resume. Absent while the connected Agent does not know read-aloud. While
/// no voice is ready, a press opens the voice choice instead of speaking,
/// like a long press in any state; a running reading goes on while it is open.
class ReadAloudButton extends StatelessWidget {
  const ReadAloudButton({super.key, required this.answerId, required this.drawnBlocks});

  final String answerId;

  /// The parsed blocks currently drawn for this answer, read on press.
  final List<List<md.Node>> Function() drawnBlocks;

  @override
  Widget build(BuildContext context) {
    final selection = context.select<ReadAloudCubit?, (ReadAloudStatus, bool)?>((cubit) {
      final state = cubit?.state;
      if (state == null || !state.available) return null;
      return (state.answerId == answerId ? state.status : ReadAloudStatus.idle, state.ready);
    });
    if (selection == null) return const SizedBox.shrink();
    final (status, ready) = selection;
    final cubit = context.read<ReadAloudCubit>();
    final l10n = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final (tooltip, icon, onPressed) = switch (status) {
      ReadAloudStatus.idle => (
        l10n.readAloud,
        Icons.volume_up_outlined,
        () => ready ? cubit.start(answerId, drawnBlocks()) : unawaited(_openSheet(context, cubit)),
      ),
      ReadAloudStatus.loading => (l10n.readAloudLoading, null, cubit.pause),
      ReadAloudStatus.playing => (l10n.readAloudPause, Icons.pause_circle_outline, cubit.pause),
      ReadAloudStatus.paused => (l10n.readAloudResume, Icons.play_circle_outline, cubit.resume),
    };
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: IconButton(
        key: const Key('read_aloud_button'),
        tooltip: tooltip,
        style: ConversationActionStyle.buttonStyle.copyWith(
          splashFactory: NoSplash.splashFactory,
          overlayColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.hovered)) return colors.onSurface.withValues(alpha: 0.08);
            if (states.contains(WidgetState.focused)) return colors.primary.withValues(alpha: 0.12);
            return Colors.transparent;
          }),
        ),
        visualDensity: VisualDensity.compact,
        constraints: ConversationActionStyle.constraints,
        padding: EdgeInsets.zero,
        onPressed: onPressed,
        onLongPress: () => unawaited(_openSheet(context, cubit)),
        icon: icon == null
            ? SizedBox(width: 14, height: 14, child: AppProgressIndicator(strokeWidth: 2, color: colors.primary))
            : Icon(
                icon,
                size: status == ReadAloudStatus.idle ? ConversationActionStyle.iconSize : 18,
                color: status == ReadAloudStatus.idle ? ConversationActionStyle.iconColor(context) : colors.primary,
              ),
      ),
    );
  }

  Future<void> _openSheet(BuildContext context, ReadAloudCubit cubit) async {
    final device = cubit.device;
    if (device == null || !context.mounted) return;
    // A paused reading owns no sound: opening the choice stops it, so the
    // window never opens on a paused reading it would only refuse samples
    // for. A playing or loading reading goes on while the window is open.
    if (cubit.state.status == ReadAloudStatus.paused) cubit.stop();
    // The choice as this device's Agent states it now, so the sheet marks
    // the stored voice. An unanswered state marks nothing: the sheet
    // reads a null provider as the local choice, so it gets an empty id
    // no row matches instead.
    final choice = await cubit.refreshChoice(device);
    if (!context.mounted || cubit.device?.id != device.id) return;
    final changed = await showReadAloudChangeSheet(
      context,
      device: device,
      client: cubit.client,
      isCurrent: () => cubit.device?.id == device.id,
      cubit: cubit,
      currentProviderId: choice?.providerId ?? '',
      currentModel: choice?.model,
      currentVoice: choice?.voice,
      onAddProvider: () => unawaited(_openAddProvider(context, device)),
    );
    // Learn what the sheet stored, so the next reading speaks it.
    if (changed && context.mounted) await cubit.refreshChoice(device);
  }

  /// The same Add provider flow the Models page opens, for this device.
  Future<void> _openAddProvider(BuildContext context, DeviceConfig device) async {
    if (!context.mounted || !getIt.isRegistered<ProviderSetupClient>()) return;
    final cubit = ProviderSetupCubit(
      client: getIt<ProviderSetupClient>(),
      agent: device,
      addFlow: true,
    );
    try {
      final supportsSelection = getIt.isRegistered<DeviceCapabilitiesStore>()
          ? getIt<DeviceCapabilitiesStore>().getForAgent(device.id).supportsDictationSourceSelection
          : false;
      DictationCubit? dictation;
      try {
        dictation = supportsSelection ? context.read<DictationCubit>() : null;
      } on ProviderNotFoundException {
        dictation = null;
      }
      await showAddProviderSheet(
        context: context,
        cubit: cubit,
        deviceName: device.name,
        tasks: const [],
        initialAbility: 'read_aloud',
        supportsDictationSourceSelection: supportsSelection,
        onUseTranscriptionSource: dictation == null
            ? null
            : (providerId, mode) => dictation!.selectTranscriptionSource(
                device: device,
                providerId: providerId,
                mode: mode,
              ),
      );
    } finally {
      await cubit.close();
    }
  }
}
