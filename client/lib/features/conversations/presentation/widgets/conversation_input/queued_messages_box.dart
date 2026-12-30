import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:flutter/material.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/conversations/presentation/utils/file_reference_link.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/user_message_link_builder.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';

class QueuedMessagesBox extends StatelessWidget {
  final List<CanonicalEvent> messages;
  final Color borderColor;
  final Color inputBgColor;
  final Color dimTextColor;
  final void Function(String text, {required String requestId}) onSteer;
  final void Function({required String requestId}) onDelete;
  final Set<String> pendingRequestIds;

  /// Whether a live owner can accept a Steer right now. Callers hide the
  /// action when the conversation is parked or blocked; standalone rows keep
  /// it by default.
  final bool canSteer;

  const QueuedMessagesBox({
    super.key,
    required this.messages,
    required this.borderColor,
    required this.inputBgColor,
    required this.dimTextColor,
    required this.onSteer,
    required this.onDelete,
    this.pendingRequestIds = const {},
    this.canSteer = true,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: inputBgColor.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.schedule_send_outlined,
                    size: 14,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
Text(
            AppLocalizations.of(context)!.queuedMessagesHeader(messages.length),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: colorScheme.primary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 120),
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: messages.length,
                  separatorBuilder: (context, index) => Divider(
                    color: borderColor,
                    height: 1,
                  ),
                  itemBuilder: (context, index) {
                    final msg = messages[index];
                    final requestId = msg.requestId;
                    final isPending = requestId != null && pendingRequestIds.contains(requestId);
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: QueuedMessageRow(
                        message: msg,
                        isPending: isPending,
                        canSteer: canSteer,
                        onSteer: onSteer,
                        onDelete: onDelete,
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Minimum row width that keeps the queued-message actions inline beside the
/// preview; narrower rows move the actions beneath the preview and let them
/// wrap instead of overflowing.
const double _inlineQueuedActionsMinWidth = 280;

/// One queued-message preview with its Steer, Copy, and Delete actions.
class QueuedMessageRow extends StatelessWidget {
  final CanonicalEvent message;
  final bool isPending;
  final void Function(String text, {required String requestId}) onSteer;
  final void Function({required String requestId}) onDelete;
  final bool canSteer;

  const QueuedMessageRow({
    super.key,
    required this.message,
    required this.isPending,
    required this.onSteer,
    required this.onDelete,
    this.canSteer = true,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final msg = message;
    final requestId = msg.requestId;
    // Keep the plain-text preview; only composer file references become chips.
    final spans = <InlineSpan>[];
    var offset = 0;
    for (final match in FileReferenceLink.pattern.allMatches(msg.text)) {
      final file = FileReferenceLink.parse(match);
      if (file == null) continue;
      spans.add(TextSpan(text: msg.text.substring(offset, match.start)));
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: UserMessageFileChip(fileName: file.fileName, fullPath: file.path),
        ),
      );
      offset = match.end;
    }
    final preview = Text.rich(
      TextSpan(children: [...spans, TextSpan(text: msg.text.substring(offset))]),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 13, color: colorScheme.onSurface),
    );

    if (isPending) {
      return Row(
        children: [
          Expanded(child: preview),
          const SizedBox(width: 8),
          const SizedBox(
            width: 18,
            height: 18,
            child: AppProgressIndicator(strokeWidth: 2),
          ),
        ],
      );
    }

    final actions = <Widget>[
      if (canSteer)
        TextButton.icon(
          onPressed: requestId == null ? null : () => onSteer(msg.text, requestId: requestId),
          icon: const Icon(Icons.explore_outlined, size: 13),
          label: Text(l10n.steer),
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            textStyle: AppTypography.text(context,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      CopyButton(
        text: msg.text,
        successMessage: l10n.messageCopiedToClipboard,
        errorMessage: l10n.copyFailedToClipboard,
      ),
      Semantics(
        label: l10n.deleteQueuedMessage,
        child: IconButton(
          tooltip: l10n.deleteQueuedMessage,
          onPressed: requestId == null ? null : () => onDelete(requestId: requestId),
          icon: const Icon(Icons.delete_outline, size: 16),
          visualDensity: VisualDensity.compact,
        ),
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= _inlineQueuedActionsMinWidth) {
          return Row(
            children: [
              Expanded(child: preview),
              const SizedBox(width: 8),
              ...actions,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            preview,
            const SizedBox(height: 4),
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: actions,
              ),
            ),
          ],
        );
      },
    );
  }
}
