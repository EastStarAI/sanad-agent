import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_clock_scope.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/format_utils.dart';

/// The ticking duration of one still-running tool.
///
/// The conversation row and the Background tasks list read the one
/// [ConversationClockScope] and format it the same way, so the two surfaces
/// never disagree and no second clock runs. [start] is the call's own start
/// when known, else the move time, exactly what the durable task records.
class RunningDurationText extends StatelessWidget {
  const RunningDurationText({super.key, required this.start, this.textKey});

  final DateTime start;

  /// The key of the formatted text, so each surface keeps its own stable id.
  final Key? textKey;

  @override
  Widget build(BuildContext context) {
    final style = AppTypography.text(
      context,
      fontSize: 11.5,
      fontWeight: FontWeight.w500,
      height: 1.15,
      fontFeatures: const [FontFeature.tabularFigures()],
      color: Theme.of(
        context,
      ).colorScheme.onSurfaceVariant.withValues(alpha: 0.65),
    );

    Widget text(DateTime now) {
      final diff = now.difference(start);
      final formatted = EventMetadataFormatter.formatRuntime(
        diff.inMilliseconds < 0 ? 0 : diff.inMilliseconds,
      );
      return Text(
        formatted.isEmpty ? AppLocalizations.of(context)!.zeroSeconds : formatted,
        key: textKey,
        maxLines: 1,
        softWrap: false,
        style: style,
      );
    }

    final clock = ConversationClockScope.maybeOf(context);
    if (clock == null) return text(DateTime.now());
    return ValueListenableBuilder<DateTime>(
      valueListenable: clock,
      builder: (context, now, _) => text(now),
    );
  }
}
