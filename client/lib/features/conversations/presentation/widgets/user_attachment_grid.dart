import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/conversation_image_catalog.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/image_lightbox.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/media_failure_surface.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/file_extension_icon.dart';

/// Attachment grid of one user message. Its image cards open the conversation's
/// viewer at their own picture.
class UserAttachmentGrid extends StatefulWidget {
  const UserAttachmentGrid({
    required this.attachments,
    required this.sessionId,
    this.messageId,
    this.loader,
  });

  final List<UserMessageAttachment> attachments;
  final String sessionId;

  /// The user message event these attachments belong to: the conversation
  /// image catalog keys each picture by its message and attachment id.
  final String? messageId;
  final UserAttachmentMediaLoader? loader;

  @override
  State<UserAttachmentGrid> createState() => _UserAttachmentGridState();
}

class _UserAttachmentGridState extends State<UserAttachmentGrid> {
  List<UserMessageAttachment> get attachments => widget.attachments;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => GridView.builder(
      key: const Key('user_attachment_grid'),
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: constraints.maxWidth < 360 ? 2 : 3,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
        childAspectRatio: 1.15,
      ),
      itemCount: attachments.length,
      itemBuilder: (context, index) => UserAttachmentCard(
        key: ValueKey('user_attachment_${attachments[index].id}'),
        attachment: attachments[index],
        sessionId: widget.sessionId,
        messageId: widget.messageId,
        loader: widget.loader,
      ),
    ),
  );
}

class UserAttachmentCard extends StatefulWidget {
  const UserAttachmentCard({
    super.key,
    required this.attachment,
    required this.sessionId,
    this.messageId,
    this.loader,
  });

  final UserMessageAttachment attachment;
  final String sessionId;
  final String? messageId;
  final UserAttachmentMediaLoader? loader;

  @override
  State<UserAttachmentCard> createState() => _UserAttachmentCardState();
}

class _UserAttachmentCardState extends State<UserAttachmentCard> {
  ViewImageMediaLoad? _load;
  ViewImageMediaLoad? _fileLoad;
  bool _isOpeningFile = false;
  bool _fileUnavailable = false;

  /// Why this image has no load at all, so a permanent condition is stated as
  /// such instead of being reported like a transport failure.
  MediaLoadFailure? _blocked;

  @override
  void initState() {
    super.initState();
    _startLoad();
  }

  @override
  void didUpdateWidget(covariant UserAttachmentCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachment.mediaId != widget.attachment.mediaId ||
        oldWidget.attachment.isAvailable != widget.attachment.isAvailable ||
        oldWidget.sessionId != widget.sessionId) {
      _load?.cancel();
      _fileLoad?.cancel();
      _isOpeningFile = false;
      _fileUnavailable = false;
      _startLoad();
    }
  }

  void _startLoad() {
    _load = null;
    _blocked = null;
    if (!widget.attachment.isImage) return;
    if (!widget.attachment.isAvailable) {
      _blocked = MediaLoadFailure.permanentlyMissing;
      return;
    }
    if (widget.sessionId.isEmpty) {
      _blocked = MediaLoadFailure.unavailable;
      return;
    }
    final loader = widget.loader ?? ViewImageMediaRepository.local();
    _load = loader.loadAttachment(
      attachment: widget.attachment,
      sessionId: widget.sessionId,
    );
  }

  /// Re-runs hydration after a temporary failure; the retry is user-initiated
  /// and admitted like any other load.
  void _retry() {
    if (!mounted) return;
    _load?.cancel();
    setState(_startLoad);
  }

  Widget _failureCard(BuildContext context, MediaLoadFailure failure) => switch (failure) {
    MediaLoadFailure.temporarilyUnavailable => Card(
      key: ValueKey('user_attachment_temporary_${widget.attachment.id}'),
      child: TemporaryMediaSurface(
        message: AppLocalizations.of(context)!.mediaAttachmentTemporaryFailure,
        retryKey: ValueKey('user_attachment_retry_${widget.attachment.id}'),
        onRetry: _retry,
      ),
    ),
    MediaLoadFailure.permanentlyMissing => _unavailableCard(context, permanentlyMissing: true),
    MediaLoadFailure.unavailable => _unavailableCard(context),
  };

  @override
  void dispose() {
    _load?.cancel();
    _fileLoad?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.attachment.isImage) return _fileCard(context);
    final load = _load;
    if (load == null) return _failureCard(context, _blocked ?? MediaLoadFailure.unavailable);
    return FutureBuilder<Uint8List>(
      future: load.bytes,
      initialData: load.cachedBytes,
      builder: (context, snapshot) {
        final error = snapshot.error;
        if (error != null) return _failureCard(context, classifyMediaLoadFailure(error));
        final bytes = snapshot.data;
        if (bytes == null) {
          return const Card(
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        return Semantics(
          button: true,
          label: AppLocalizations.of(
            context,
          )!.openAttachedImageSemantics(widget.attachment.safeName),
          child: InkWell(
            key: ValueKey('open_user_attachment_${widget.attachment.id}'),
            onTap: () => _showImage(context, bytes),
            borderRadius: BorderRadius.circular(12),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image.memory(
                bytes,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                semanticLabel: 'Attached image ${widget.attachment.safeName}',
                errorBuilder: (_, _, _) => _unavailableCard(context),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _fileCard(BuildContext context) {
    final available = widget.attachment.isAvailable && !_fileUnavailable;
    return Semantics(
      button: available,
      label: available
          ? AppLocalizations.of(
              context,
            )!.openAttachedFileSemantics(widget.attachment.safeName)
          : AppLocalizations.of(context)!.attachedFileUnavailable,
      child: Card(
        key: ValueKey('user_file_attachment_${widget.attachment.id}'),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: available && !_isOpeningFile ? () => unawaited(_openFile(context)) : null,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (_isOpeningFile)
                  const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  FileExtensionIcon(fileName: widget.attachment.safeName, size: 28),
                const SizedBox(height: 6),
                Text(
                  widget.attachment.safeName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                ),
                if (!available)
                  Text(
                    AppLocalizations.of(context)!.unavailable,
                    style: const TextStyle(fontSize: 11),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openFile(BuildContext context) async {
    final loader = widget.loader ?? ViewImageMediaRepository.local();
    final load = loader.loadAttachment(
      attachment: widget.attachment,
      sessionId: widget.sessionId,
    );
    _fileLoad?.cancel();
    _fileLoad = load;
    setState(() => _isOpeningFile = true);
    try {
      final bytes = await load.bytes;
      if (!mounted || !identical(_fileLoad, load)) return;
      if (widget.attachment.mimeType.startsWith('text/') && bytes.length <= 256 * 1024) {
        await _showTextPreview(context, utf8.decode(bytes, allowMalformed: true));
      } else {
        final location = await getSaveLocation(
          suggestedName: widget.attachment.safeName,
        );
        if (location != null) {
          await XFile.fromData(
            bytes,
            mimeType: widget.attachment.mimeType,
            name: widget.attachment.safeName,
          ).saveTo(location.path);
        }
      }
    } catch (_) {
      if (mounted && identical(_fileLoad, load)) {
        setState(() => _fileUnavailable = true);
      }
    } finally {
      if (mounted && identical(_fileLoad, load)) {
        setState(() => _isOpeningFile = false);
      }
    }
  }

  Future<void> _showTextPreview(BuildContext context, String text) => showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      key: const Key('user_attachment_text_preview'),
      title: Text(widget.attachment.safeName),
      content: SizedBox(
        width: 600,
        child: SingleChildScrollView(child: SelectableText(text)),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text(AppLocalizations.of(context)!.close),
        ),
      ],
    ),
  );

  Widget _unavailableCard(BuildContext context, {bool permanentlyMissing = false}) {
    final l10n = AppLocalizations.of(context)!;
    final label = permanentlyMissing
        ? l10n.mediaAttachmentNoLongerAvailable
        : l10n.mediaAttachmentUnavailable;
    return Card(
      key: ValueKey(
        permanentlyMissing
            ? 'user_attachment_no_longer_available_${widget.attachment.id}'
            : 'user_attachment_unavailable_${widget.attachment.id}',
      ),
      child: Semantics(
        label: label,
        child: Center(child: Text(label, textAlign: TextAlign.center)),
      ),
    );
  }

  Future<void> _showImage(BuildContext context, Uint8List bytes) {
    return showConversationImageLightbox(
      context,
      imageId: ConversationImageCatalog.attachmentImageId(widget.messageId ?? '', widget.attachment.id),
      self: LightboxImage(
        semanticLabel: attachedImageLightboxLabel(widget.attachment.safeName),
        preferredFileName: widget.attachment.safeName,
        cachedBytes: bytes,
      ),
      dialogKey: const Key('user_attachment_lightbox'),
      closeKey: const Key('user_attachment_lightbox_close'),
    );
  }
}
