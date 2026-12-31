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

/// The composer's draft attachment rail: one horizontally scrolling row of
/// 72 pt tiles that starts on the reading side.
class ComposerAttachmentRail extends StatelessWidget {
  const ComposerAttachmentRail({
    required this.attachments,
    required this.error,
    required this.borderColor,
    required this.dimTextColor,
    this.onRetry,
  });

  static const double tileSize = 72;
  static const double tileRadius = 12;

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
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (attachments.isNotEmpty)
            SingleChildScrollView(
              key: const Key('attachment_rail_scroll'),
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < attachments.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    _AttachmentTile(
                      attachment: attachments[i],
                      borderColor: borderColor,
                      dimTextColor: dimTextColor,
                      onRetry: onRetry,
                      l10n: l10n,
                    ),
                  ],
                ],
              ),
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
}

class _AttachmentTile extends StatelessWidget {
  const _AttachmentTile({
    required this.attachment,
    required this.borderColor,
    required this.dimTextColor,
    required this.onRetry,
    required this.l10n,
  });

  final DraftAttachment attachment;
  final Color borderColor;
  final Color dimTextColor;
  final void Function(String id)? onRetry;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final failed = attachment.status == DraftAttachmentStatus.failed && !attachment.isUnavailable;
    final unavailable = attachment.isUnavailable;
    final uploading = attachment.status == DraftAttachmentStatus.uploading;
    final isImage = attachment.isImage && attachment.bytes.isNotEmpty;
    final radius = BorderRadius.circular(ComposerAttachmentRail.tileRadius);
    final label = _tileLabel();

    final previewPixels = (ComposerAttachmentRail.tileSize * MediaQuery.devicePixelRatioOf(context)).ceil();
    final body = isImage
        ? Image(
            image: ResizeImage(
              MemoryImage(attachment.bytes),
              width: previewPixels,
              height: previewPixels,
              policy: ResizeImagePolicy.fit,
            ),
            fit: BoxFit.cover,
            width: ComposerAttachmentRail.tileSize,
            height: ComposerAttachmentRail.tileSize,
            errorBuilder: (_, _, _) => const Center(child: Icon(Symbols.image, size: 30)),
          )
        : _FileTileBody(name: attachment.name, dimTextColor: dimTextColor);

    return Tooltip(
      message: label,
      child: Semantics(
        label: label,
        button: failed,
        child: Container(
          key: ValueKey('draft_attachment_${attachment.id}'),
          width: ComposerAttachmentRail.tileSize,
          height: ComposerAttachmentRail.tileSize,
          foregroundDecoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: failed || unavailable ? colors.error : borderColor,
              width: failed || unavailable ? 1.5 : 1,
            ),
          ),
          child: ClipRRect(
            borderRadius: radius,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: colors.surfaceContainerHighest, child: body),
                if (uploading) ...[
                  const IgnorePointer(child: ColoredBox(color: Color(0x88000000))),
                  IgnorePointer(
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 22, left: 22),
                        child: SizedBox(
                          width: 28,
                          height: 28,
                          child: CircularProgressIndicator(
                            key: ValueKey('attachment_upload_progress_${attachment.id}'),
                            value: attachment.uploadProgress,
                            strokeWidth: 3.2,
                            color: Colors.white,
                            backgroundColor: Colors.white.withValues(alpha: 0.27),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                if (failed) ...[
                  const _TileOverlay(icon: Symbols.refresh),
                  Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      key: ValueKey('retry_attachment_${attachment.id}'),
                      onTap: onRetry == null ? null : () => onRetry!(attachment.id),
                    ),
                  ),
                ],
                if (unavailable) const IgnorePointer(child: _TileOverlay(icon: Symbols.block)),
                Positioned(top: 5, left: 5, child: _RemoveButton(attachment.id, l10n)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _tileLabel() {
    final progress = attachment.uploadProgress;
    final status = switch (attachment.status) {
      DraftAttachmentStatus.uploading =>
        progress == null
            ? l10n.attachmentUploading
            : l10n.attachmentUploadingPercent((progress.clamp(0.0, 1.0) * 100).round()),
      DraftAttachmentStatus.failed =>
        attachment.isUnavailable ? l10n.mediaAttachmentUnavailable : l10n.attachmentUploadFailedRetry,
      DraftAttachmentStatus.validating || DraftAttachmentStatus.ready => '',
    };
    return [
      attachment.name,
      formatAttachmentBytes(attachment.sizeBytes),
      if (status.isNotEmpty) status,
    ].join(' · ');
  }
}

class _FileTileBody extends StatelessWidget {
  const _FileTileBody({required this.name, required this.dimTextColor});

  final String name;
  final Color dimTextColor;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned(
          top: 21,
          left: 0,
          right: 0,
          child: Center(child: FileExtensionIcon(fileName: name, size: 30)),
        ),
        Positioned(
          left: 5,
          right: 5,
          bottom: 4,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 9.5, height: 1.1, color: dimTextColor),
            ),
          ),
        ),
      ],
    );
  }
}

/// Dark scrim with a centred glyph for a failed or unavailable tile.
class _TileOverlay extends StatelessWidget {
  const _TileOverlay({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Color(0x99000000)),
        Center(child: Icon(icon, size: 26, color: Colors.white)),
      ],
    );
  }
}

class _RemoveButton extends StatelessWidget {
  const _RemoveButton(this.id, this.l10n);

  final String id;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: l10n.removeAttachment,
      child: Material(
        color: colors.onSurface,
        shape: const CircleBorder(),
        child: InkWell(
          key: ValueKey('remove_attachment_$id'),
          customBorder: const CircleBorder(),
          focusColor: colors.primary,
          onTap: () => context.read<ConversationInputCubit>().removeDraftAttachment(id),
          child: SizedBox.square(
            dimension: 22,
            child: Icon(Symbols.close, size: 15, color: colors.surface),
          ),
        ),
      ),
    );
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
