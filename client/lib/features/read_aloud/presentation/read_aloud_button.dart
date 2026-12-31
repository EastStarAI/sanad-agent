import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/read_aloud/presentation/read_aloud_cubit.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';

/// The one read-aloud control of a final answer: speaker, loading, pause and
/// resume. Absent while the connected Agent cannot read aloud.
class ReadAloudButton extends StatelessWidget {
  const ReadAloudButton({super.key, required this.answerId, required this.drawnBlocks});

  final String answerId;

  /// The parsed blocks currently drawn for this answer, read on press.
  final List<List<md.Node>> Function() drawnBlocks;

  @override
  Widget build(BuildContext context) {
    final status = context.select<ReadAloudCubit?, ReadAloudStatus?>((cubit) {
      final state = cubit?.state;
      if (state == null || !state.available) return null;
      return state.answerId == answerId ? state.status : ReadAloudStatus.idle;
    });
    if (status == null) return const SizedBox.shrink();
    final cubit = context.read<ReadAloudCubit>();
    final l10n = AppLocalizations.of(context)!;
    final (tooltip, icon, onPressed) = switch (status) {
      ReadAloudStatus.idle => (
        l10n.readAloud,
        Icons.volume_up_outlined,
        () => cubit.start(answerId, drawnBlocks()),
      ),
      ReadAloudStatus.loading => (l10n.readAloudLoading, null, cubit.pause),
      ReadAloudStatus.playing => (l10n.readAloudPause, Icons.pause_rounded, cubit.pause),
      ReadAloudStatus.paused => (l10n.readAloudResume, Icons.play_arrow_rounded, cubit.resume),
    };
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: IconButton(
        key: const Key('read_aloud_button'),
        tooltip: tooltip,
        style: ConversationActionStyle.buttonStyle,
        visualDensity: VisualDensity.compact,
        constraints: ConversationActionStyle.constraints,
        padding: EdgeInsets.zero,
        onPressed: onPressed,
        icon: icon == null
            ? const SizedBox(width: 14, height: 14, child: AppProgressIndicator(strokeWidth: 2))
            : Icon(
                icon,
                size: ConversationActionStyle.iconSize,
                color: ConversationActionStyle.iconColor(context),
              ),
      ),
    );
  }
}
