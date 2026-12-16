import 'package:flutter/material.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Separates stacked replay warnings without translating punctuation.
const String _warningSeparator = '\n\n';

Future<bool> showTurnReplayConfirmation({
  required BuildContext context,
  required TurnReplayAction action,
  required TurnReplaySafety safety,
  required bool confirmsUnsafe,
  required bool confirmsSteerDrop,
}) async {
  return await showDialog<bool>(
        context: context,
        builder: (_) => TurnReplayConfirmationDialog(
          action: action,
          safety: safety,
          confirmsUnsafe: confirmsUnsafe,
          confirmsSteerDrop: confirmsSteerDrop,
        ),
      ) ??
      false;
}

class TurnReplayConfirmationDialog extends StatelessWidget {
  final TurnReplayAction action;
  final TurnReplaySafety safety;
  final bool confirmsUnsafe;
  final bool confirmsSteerDrop;

  const TurnReplayConfirmationDialog({
    required this.action,
    required this.safety,
    required this.confirmsUnsafe,
    required this.confirmsSteerDrop,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final warnings = <String>[
      if (confirmsUnsafe)
        safety == TurnReplaySafety.unknown
            ? l10n.turnReplayUnsafeUnknown
            : l10n.turnReplayUnsafeKnown,
      if (confirmsSteerDrop) l10n.turnReplaySteerDrop,
    ];
    return AlertDialog(
      title: Text(
        action == TurnReplayAction.edit
            ? l10n.turnReplayEditTitle
            : l10n.turnReplayRetryTitle,
      ),
      content: Text(warnings.join(_warningSeparator)),
      actions: [
        TextButton(
          key: const Key('turn_replay_cancel_button'),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(AppLocalizations.of(context)!.cancel),
        ),
        FilledButton(
          key: const Key('turn_replay_confirm_button'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(AppLocalizations.of(context)!.continueLabel),
        ),
      ],
    );
  }
}
