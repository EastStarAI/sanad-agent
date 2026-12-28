import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/utils/tool_presentation_helper.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The localized line a moved tool row shows while its task waits for the user.
///
/// A moved call's first entry is written for the model: it names the task and
/// tells the model not to wait. The user gets this line instead, chosen from
/// the structured `background` block - never from that notice text - because
/// the same block says which kind of input is pending.
class MovedToolWaitingView extends StatelessWidget {
  const MovedToolWaitingView({super.key, required this.event});

  final CanonicalEvent event;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final isSecret =
        ToolPresentationHelper.resolveToolCall(event).name ==
            DeviceSuspendedRequest.secretRequestToolName;
    return Row(
      key: const Key('moved_tool_waiting'),
      children: [
        Icon(
          isSecret ? Icons.key_outlined : Icons.shield_outlined,
          size: 15,
          color: scheme.tertiary,
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            isSecret ? l10n.waitingForAnswer : l10n.waitingForPermission,
            style: AppTypography.text(
              context,
              fontSize: 13,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}
