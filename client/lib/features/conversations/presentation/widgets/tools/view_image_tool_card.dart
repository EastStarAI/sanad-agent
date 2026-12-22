import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/image_lightbox.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/media_failure_surface.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/core/presentation/activity/activity_dots_indicator.dart';

/// Reusable card widget for presenting image media results (view_image and
/// media-bearing system_screenshot).
///
/// Encapsulates independent hydration, thumbnail aspect-ratio presentation,
/// max-height constraint, tap-to-lightbox, loading progress, and unavailable/error states.
class ViewImageToolCard extends StatefulWidget {
  const ViewImageToolCard({
    super.key,
    required this.event,
    this.loader,
    this.minWidth = 160,
    this.lightboxGroup,
  });

  final CanonicalEvent event;
  final ViewImageMediaLoader? loader;
  final double? minWidth;

  /// The gallery this card belongs to; the lightbox then navigates the
  /// whole group. `null` opens a single-image lightbox.
  final LightboxGroup? lightboxGroup;

  @override
  State<ViewImageToolCard> createState() => _ViewImageToolCardState();
}

class _ViewImageToolCardState extends State<ViewImageToolCard> {
  ViewImageMediaLoad? _load;
  LightboxImage? _lightboxImage;

  /// Why this row has no load at all, so a permanent condition is stated as
  /// such instead of being reported like a transport failure.
  MediaLoadFailure? _blocked;

  @override
  void initState() {
    super.initState();
    _startLoad();
  }

  @override
  void didUpdateWidget(covariant ViewImageToolCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.event.viewImageMedia?.mediaId != widget.event.viewImageMedia?.mediaId ||
        oldWidget.event.viewImageMedia?.isAvailable != widget.event.viewImageMedia?.isAvailable ||
        oldWidget.event.sessionId != widget.event.sessionId ||
        oldWidget.event.status != widget.event.status ||
        oldWidget.event.isError != widget.event.isError) {
      _unregister(oldWidget.lightboxGroup, oldWidget.event.id);
      _load?.cancel();
      _startLoad();
    } else if (oldWidget.lightboxGroup != widget.lightboxGroup || oldWidget.event.id != widget.event.id) {
      _unregister(oldWidget.lightboxGroup, oldWidget.event.id);
      _register();
    }
  }

  void _startLoad() {
    _load = null;
    _lightboxImage = null;
    _blocked = null;
    final media = widget.event.viewImageMedia;
    final sessionId = widget.event.sessionId ?? '';
    if (media == null || sessionId.isEmpty) {
      _blocked = MediaLoadFailure.unavailable;
      return;
    }
    if (!media.isAvailable) {
      // The descriptor is the authoritative statement that the media is gone.
      _blocked = MediaLoadFailure.permanentlyMissing;
      return;
    }
    final loader = widget.loader ?? ViewImageMediaRepository.local();
    final load = loader.load(media: media, sessionId: sessionId);
    _load = load;
    _lightboxImage = LightboxImage(
      bytes: load.bytes,
      cachedBytes: load.cachedBytes,
      semanticLabel: 'View Image full-size preview',
    );
    _register();
  }

  /// Re-runs hydration after a temporary failure. The retry is user-initiated
  /// and goes through the same loader, so it is admitted like any other load.
  void _retry() {
    if (!mounted) return;
    _unregister(widget.lightboxGroup, widget.event.id);
    _load?.cancel();
    setState(_startLoad);
  }

  Widget _failureSurface(BuildContext context, MediaLoadFailure failure) => switch (failure) {
    MediaLoadFailure.temporarilyUnavailable => TemporaryMediaSurface(
      message: AppLocalizations.of(context)!.mediaImageTemporaryFailure,
      retryKey: const Key('view_image_retry'),
      onRetry: _retry,
    ),
    MediaLoadFailure.permanentlyMissing => const UnavailableViewImage(permanentlyMissing: true),
    MediaLoadFailure.unavailable => const UnavailableViewImage(),
  };

  void _register() {
    final image = _lightboxImage;
    if (image != null) widget.lightboxGroup?.register(widget.event.id, image);
  }

  void _unregister(LightboxGroup? group, String id) {
    final image = _lightboxImage;
    if (image != null) group?.unregister(id, image);
  }

  @override
  void dispose() {
    _unregister(widget.lightboxGroup, widget.event.id);
    _load?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.event.status == EventStatus.running) {
      return _buildRunning(context);
    }
    if (widget.event.isError) {
      return _buildError(context);
    }

    final media = widget.event.viewImageMedia;
    if (media != null) {
      return _buildMediaContent(context, media);
    }

    return const UnavailableViewImage();
  }

  Widget _buildRunning(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(8.0),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: kActivityDotsInlineSize,
            height: kActivityDotsInlineSize,
            child: ActivityDotsIndicator(),
          ),
          const SizedBox(width: 12),
          Text(
            AppLocalizations.of(context)!.toolExecuting,
            style: AppTypography.text(context,
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildError(BuildContext context) {
    final errorColor = Theme.of(context).colorScheme.error;
    final message = _safeErrorMessage(widget.event);

    return Container(
      key: const Key('view_image_error'),
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.errorContainer.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: errorColor.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.error_outline_rounded, size: 16, color: errorColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  AppLocalizations.of(context)!.imageInspectionFailed,
                  style: AppTypography.text(context,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: errorColor,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            message,
            key: const Key('view_image_error_message'),
            style: AppTypography.mono(
              fontSize: 11,
              color: errorColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMediaContent(BuildContext context, ViewImageMedia media) {
    final load = _load;
    if (load == null) return _failureSurface(context, _blocked ?? MediaLoadFailure.unavailable);

    return FutureBuilder<Uint8List>(
      future: load.bytes,
      initialData: load.cachedBytes,
      builder: (context, snapshot) {
        final error = snapshot.error;
        if (error != null) return _failureSurface(context, classifyMediaLoadFailure(error));
        final bytes = snapshot.data;
        if (bytes == null) {
          return const SizedBox(
            key: Key('view_image_loading'),
            height: 120,
            child: Center(child: CircularProgressIndicator()),
          );
        }
        return Semantics(
          button: true,
          label: AppLocalizations.of(context)!.openViewImagePreview,
          child: InkWell(
            key: const Key('view_image_thumbnail'),
            borderRadius: BorderRadius.circular(12),
            onTap: () => _showLightbox(context, bytes),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: widget.minWidth ?? 0,
                minHeight: 120,
                maxHeight: 280,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: AspectRatio(
                  aspectRatio: media.width / media.height,
                  child: Image.memory(
                    bytes,
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                    semanticLabel: 'View Image thumbnail',
                    errorBuilder: (_, _, _) => const UnavailableViewImage(),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _showLightbox(BuildContext context, Uint8List bytes) {
    final group = widget.lightboxGroup;
    final self = LightboxImage(
      bytes: Future<Uint8List>.value(bytes),
      cachedBytes: bytes,
      semanticLabel: 'View Image full-size preview',
    );
    final opening = openLightboxGroup(group, widget.event.id, self);
    return showImageLightbox(
      context,
      images: opening.images,
      initialIndex: opening.index,
      dialogKey: const Key('view_image_lightbox'),
      closeKey: const Key('view_image_lightbox_close'),
    );
  }

  static String _safeErrorMessage(CanonicalEvent event) {
    if (event.text.trim().isNotEmpty) {
      final trimmed = event.text.trim();
      if (!_looksLikePayload(trimmed)) {
        return trimmed;
      }
    }
    final toolResult = event.tool?['toolResult'];
    if (toolResult is Map && toolResult['blocks'] is List) {
      final blocks = toolResult['blocks'] as List;
      final textParts = <String>[];
      for (final b in blocks) {
        if (b is Map && b['type'] == 'text' && b['text'] != null) {
          final t = b['text'].toString().trim();
          if (t.isNotEmpty && !_looksLikePayload(t)) textParts.add(t);
        }
      }
      if (textParts.isNotEmpty) return textParts.join('\n');
    }
    final output = event.toolOutput;
    if (output is String && output.trim().isNotEmpty) {
      final trimmed = output.trim();
      if (!_looksLikePayload(trimmed)) {
        return trimmed;
      }
    }
    return 'Image inspection failed.';
  }

  static bool _looksLikePayload(String text) {
    return text.startsWith('{') || text.startsWith('[') || text.startsWith('data:image') || text.startsWith('base64');
  }
}

class UnavailableViewImage extends StatelessWidget {
  const UnavailableViewImage({super.key, this.permanentlyMissing = false});

  /// States a known permanent absence instead of a generic unavailable answer.
  final bool permanentlyMissing;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final label = permanentlyMissing ? l10n.mediaImageNoLongerAvailable : l10n.mediaImageUnavailable;
    return Container(
      key: Key(permanentlyMissing ? 'view_image_no_longer_available' : 'view_image_unavailable'),
      constraints: const BoxConstraints(minHeight: 96),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Semantics(
        label: label,
        child: Text(label),
      ),
    );
  }
}
