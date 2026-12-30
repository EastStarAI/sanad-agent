import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/utils/draft_attachment_error_text.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/l10n/app_localizations_en.dart';
import 'package:sanad_client/shared/widgets/file_extension_icon.dart';

import 'composer_helpers.dart';

class ComposerAttachmentRail extends StatelessWidget {
  const ComposerAttachmentRail({
    required this.attachments,
    required this.error,
    required this.borderColor,
    required this.dimTextColor,
    this.onRetry,
  });

  final List<DraftAttachment> attachments;
  final DraftAttachmentError? error;
  final Color borderColor;
  final Color dimTextColor;

  /// Manual retry for a failed image: the composer re-dispatches the full
  /// retained submission through the same save/acceptance path as Send.
  final void Function(String id)? onRetry;

  @override
  Widget build(BuildContext context) {
    if (attachments.isEmpty && error == null) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context) ?? AppLocalizationsEn();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (attachments.isNotEmpty)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final attachment in attachments)
                  Container(
                    key: ValueKey('draft_attachment_${attachment.id}'),
                    width: 180,
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      border: Border.all(color: borderColor),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 32,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 32,
                                height: 32,
                                child: attachment.isImage && attachment.bytes.isNotEmpty
                                    ? ClipRRect(
                                        borderRadius: BorderRadius.circular(4),
                                        child: Image.memory(
                                          attachment.bytes,
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, _, _) => const Icon(Symbols.image, size: 20),
                                        ),
                                      )
                                    : Center(child: FileExtensionIcon(fileName: attachment.name, size: 20)),
                              ),
                              if (attachment.status == DraftAttachmentStatus.uploading)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: LinearProgressIndicator(
                                    key: ValueKey('attachment_upload_progress_${attachment.id}'),
                                    value: attachment.uploadProgress,
                                    minHeight: 3,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                attachment.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                [
                                  formatAttachmentBytes(attachment.sizeBytes),
                                  _statusLabel(l10n, attachment),
                                ].where((part) => part.isNotEmpty).join(' · '),
                                style: TextStyle(fontSize: 11, color: dimTextColor),
                              ),
                            ],
                          ),
                        ),
                        if (attachment.status == DraftAttachmentStatus.failed && attachment.bytes.isNotEmpty)
                          IconButton(
                            key: ValueKey('retry_attachment_${attachment.id}'),
                            tooltip: l10n.retryAttachment,
                            onPressed: onRetry == null
                                ? null
                                : () => onRetry!(attachment.id),
                            icon: const Icon(Symbols.refresh, size: 18),
                            visualDensity: VisualDensity.compact,
                          ),
                        IconButton(
                          key: ValueKey('remove_attachment_${attachment.id}'),
                          tooltip: l10n.removeAttachment,
                          onPressed: () => context.read<ConversationInputCubit>().removeDraftAttachment(attachment.id),
                          icon: const Icon(Symbols.close, size: 18),
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          if (error case final error?) ...[
            const SizedBox(height: 6),
            ComposerAttachmentErrorLine(
              error: error,
              onDismiss: () => context.read<ConversationInputCubit>().clearAttachmentError(),
            ),
          ],
        ],
      ),
    );
  }

  static String _statusLabel(AppLocalizations l10n, DraftAttachment attachment) {
    switch (attachment.status) {
      case DraftAttachmentStatus.uploading:
        final progress = attachment.uploadProgress;
        return progress == null
            ? l10n.attachmentUploading
            : l10n.attachmentUploadingPercent((progress.clamp(0.0, 1.0) * 100).round());
      case DraftAttachmentStatus.failed:
        return attachment.bytes.isEmpty ? l10n.mediaAttachmentUnavailable : l10n.attachmentUploadFailed;
      case DraftAttachmentStatus.validating:
      case DraftAttachmentStatus.ready:
        return '';
    }
  }
}

/// Transient attachment rejection with an explicit dismiss control.
class ComposerAttachmentErrorLine extends StatelessWidget {
  const ComposerAttachmentErrorLine({required this.error, required this.onDismiss});

  final DraftAttachmentError error;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context) ?? AppLocalizationsEn();
    final color = Theme.of(context).colorScheme.error;
    return Row(
      children: [
        Expanded(
          child: Text(
            DraftAttachmentErrorText.describe(l10n, error),
            key: const Key('attachment_error'),
            style: TextStyle(color: color, fontSize: 12),
          ),
        ),
        IconButton(
          key: const Key('attachment_error_dismiss'),
          tooltip: l10n.attachmentErrorDismiss,
          onPressed: onDismiss,
          icon: Icon(Symbols.close, size: 16, color: color),
          visualDensity: VisualDensity.compact,
        ),
      ],
    );
  }
}
