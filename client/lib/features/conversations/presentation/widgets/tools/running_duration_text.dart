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
      final label = formatted.isEmpty
          ? AppLocalizations.of(context)!.zeroSeconds
          : formatted;
      final body = Text(
        label,
        key: textKey,
        maxLines: 1,
        softWrap: false,
        textAlign: TextAlign.end,
        style: style,
      );
      // Keep the width of the widest tick in the current units, end-aligned,
      // so a tick that gains a digit never shrinks the title or moves the
      // controls. A settled duration is a plain Text and reserves nothing.
      final widest = _twoDigitFields(label);
      if (widest == label) return body;
      return SizedBox(width: _textWidth(context, widest, style), child: body);
    }

    final clock = ConversationClockScope.maybeOf(context);
    if (clock == null) return text(DateTime.now());
    return ValueListenableBuilder<DateTime>(
      valueListenable: clock,
      builder: (context, now, _) => text(now),
    );
  }

  /// The same label with the minutes and seconds fields at two digits.
  ///
  /// Digits are tabular, so this is the widest tick until a new unit appears
  /// (`59s` to `1m 0s`, `59m` to `1h`). A sub-second decimal and the hours
  /// field keep their own width.
  static String _twoDigitFields(String label) => label.replaceAllMapped(
    RegExp(r'(?<!\.)(\d+)(?=m|s)'),
    (match) => match[1]!.padLeft(2, '0'),
  );

  static double _textWidth(BuildContext context, String text, TextStyle style) {
    // The Text merges its style over the ambient default, so the measurement
    // must include the same inherited attributes (letter spacing, height).
    final effective = DefaultTextStyle.of(context).style.merge(style);
    final painter = TextPainter(
      text: TextSpan(text: text, style: effective),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }
}
