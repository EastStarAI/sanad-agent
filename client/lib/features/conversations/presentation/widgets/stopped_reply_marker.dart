import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The quiet line under a reply the user stopped: the stop button's square as
/// an outline and one muted sentence.
///
/// It is a statement, never a control: no background, no hover or pressed
/// state, no tooltip, and it cannot take focus.
class StoppedReplyMarker extends StatelessWidget {
  const StoppedReplyMarker({super.key});

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(
      context,
    ).colorScheme.onSurfaceVariant.withValues(alpha: 0.8);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.stop_outlined, size: 12, color: color),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              AppLocalizations.of(context)!.replyStoppedHere,
              style: AppTypography.text(context, fontSize: 11, color: color),
            ),
          ),
        ],
      ),
    );
  }
}
