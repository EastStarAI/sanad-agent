import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/tool_presentation_helper.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/conversation_image_catalog.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/image_lightbox.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/generic_tool_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Generated pictures of one run, standing outside every tool group.
///
/// One picture takes the width of the reply; several sit two in a row in call
/// order. Each picture shows an empty frame of the shape its `size` argument
/// promised while it is generated, then the picture in the same place. A failed
/// call keeps its present error message under the pictures and no frame.
class GeneratedPicturesTile extends StatelessWidget {
  const GeneratedPicturesTile({
    super.key,
    required this.events,
    this.viewImageMediaLoader,
  });

  final List<CanonicalEvent> events;
  final ViewImageMediaLoader? viewImageMediaLoader;

  static const double spacing = 8;
  static const double radius = 12;

  @override
  Widget build(BuildContext context) {
    final pictures = [
      for (final event in events)
        if (!event.isError && event.status != EventStatus.cancelled) event,
    ];
    final failures = [
      for (final event in events)
        if (event.isError) event,
    ];
    final cancelled = [
      for (final event in events)
        if (event.status == EventStatus.cancelled) event,
    ];
    final columns = pictures.length > 1 ? 2 : 1;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (pictures.isNotEmpty)
            LayoutBuilder(
              builder: (context, constraints) {
                final width =
                    (constraints.maxWidth - spacing * (columns - 1)) / columns;
                return Wrap(
                  spacing: spacing,
                  runSpacing: spacing,
                  children: [
                    for (final event in pictures)
                      SizedBox(
                        key: ValueKey('generated_picture_slot_${event.id}'),
                        width: width,
                        child: _GeneratedPicture(
                          event: event,
                          loader: viewImageMediaLoader,
                        ),
                      ),
                  ],
                );
              },
            ),
          for (final event in failures)
            Padding(
              key: ValueKey('generated_picture_error_${event.id}'),
              padding: const EdgeInsets.only(top: 8),
              child: _GeneratedFailureTile(event: event),
            ),
          for (final event in cancelled)
            Padding(
              key: ValueKey('generated_picture_cancelled_${event.id}'),
              padding: const EdgeInsets.only(top: 8),
              child: GenericToolTile(event: event),
            ),
        ],
      ),
    );
  }
}

/// A failed call under the pictures: the failed row's localized title, then
/// the present message, and no frame. The model-directed follow-up sentence
/// the Agent appends for refusals is never shown as user copy.
class _GeneratedFailureTile extends StatelessWidget {
  const _GeneratedFailureTile({required this.event});

  static const String _modelFollowUp =
      'Ask the user to resolve this before trying again.';

  final CanonicalEvent event;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final raw = event.text.isNotEmpty
        ? event.text
        : (event.toolOutput?.toString() ?? '');
    final text = raw.replaceAll(_modelFollowUp, '').trim();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.errorContainer.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: colors.error.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.error_outline, size: 16, color: colors.error),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.imageGenerationFailed,
                  style: AppTypography.text(
                    context,
                    color: colors.error,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            text.isEmpty ? l10n.toolExecutionFailed : text,
            style: AppTypography.mono(fontSize: 11, color: colors.error),
          ),
        ],
      ),
    );
  }
}

class _GeneratedPicture extends StatefulWidget {
  const _GeneratedPicture({required this.event, required this.loader});

  final CanonicalEvent event;
  final ViewImageMediaLoader? loader;

  @override
  State<_GeneratedPicture> createState() => _GeneratedPictureState();
}

class _GeneratedPictureState extends State<_GeneratedPicture> {
  ViewImageMediaLoad? _load;

  @override
  void initState() {
    super.initState();
    _startLoad();
  }

  @override
  void didUpdateWidget(covariant _GeneratedPicture oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.event;
    final event = widget.event;
    if (previous.id != event.id ||
        previous.viewImageMedia?.mediaId != event.viewImageMedia?.mediaId ||
        previous.viewImageMedia?.isAvailable != event.viewImageMedia?.isAvailable ||
        previous.sessionId != event.sessionId ||
        previous.status != event.status) {
      _load?.cancel();
      _startLoad();
    }
  }

  void _startLoad() {
    _load = null;
    final event = widget.event;
    final media = event.viewImageMedia;
    final sessionId = event.sessionId ?? '';
    if (event.status == EventStatus.running || event.isError) return;
    if (media == null || !media.isAvailable || sessionId.isEmpty) return;
    _load = (widget.loader ?? ViewImageMediaRepository.local()).load(
      media: media,
      sessionId: sessionId,
    );
  }

  @override
  void dispose() {
    _load?.cancel();
    super.dispose();
  }

  /// The finished picture's own shape, or the shape the `size` argument
  /// promised while the call runs so nothing jumps when the picture lands.
  double _aspectRatio() {
    final event = widget.event;
    final media = event.viewImageMedia;
    if (event.status != EventStatus.running && media != null) {
      return media.width / media.height;
    }
    final size = ToolPresentationHelper.resolveToolCall(event).arguments['size'];
    return switch (size) {
      'portrait' => 2 / 3,
      'landscape' => 3 / 2,
      _ => 1.0,
    };
  }

  BorderRadius get _radius => BorderRadius.circular(GeneratedPicturesTile.radius);

  @override
  Widget build(BuildContext context) {
    final event = widget.event;
    if (event.status == EventStatus.running) {
      return AspectRatio(
        aspectRatio: _aspectRatio(),
        child: _LoadingFrame(key: ValueKey('generated_picture_loading_${event.id}')),
      );
    }
    final media = event.viewImageMedia;
    final load = _load;
    if (media == null || load == null) {
      return const SizedBox.shrink();
    }
    return AspectRatio(
      aspectRatio: _aspectRatio(),
      child: FutureBuilder<Uint8List>(
        future: load.bytes,
        initialData: load.cachedBytes,
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          if (snapshot.hasError) return const SizedBox.shrink();
          if (bytes == null) {
            return _LoadingFrame(key: ValueKey('generated_picture_loading_${event.id}'));
          }
          return Semantics(
            button: true,
            label: AppLocalizations.of(context)!.openViewImagePreview,
            child: InkWell(
              key: ValueKey('generated_picture_${event.id}'),
              borderRadius: _radius,
              onTap: () => showConversationImageLightbox(
                context,
                imageId: ConversationImageCatalog.mediaImageId(event.id),
                self: LightboxImage(
                  semanticLabel: viewImageLightboxLabel,
                  cachedBytes: bytes,
                ),
                dialogKey: const Key('generated_picture_lightbox'),
                closeKey: const Key('generated_picture_lightbox_close'),
              ),
              child: ClipRRect(
                borderRadius: _radius,
                child: Image.memory(
                  bytes,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The waiting frame of one generated picture: a faint border with a moving
/// light and the app's loading ring, so the picture lands without a jump.
class _LoadingFrame extends StatefulWidget {
  const _LoadingFrame({super.key});

  @override
  State<_LoadingFrame> createState() => _LoadingFrameState();
}

class _LoadingFrameState extends State<_LoadingFrame> with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(GeneratedPicturesTile.radius);
    return Container(
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: colors.outline.withValues(alpha: 0.20)),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: LayoutBuilder(
          builder: (context, constraints) => Stack(
            fit: StackFit.expand,
            children: [
              AnimatedBuilder(
                animation: _sweep,
                builder: (context, child) => Transform.translate(
                  offset: Offset((_sweep.value * 2 - 1) * constraints.maxWidth, 0),
                  child: child,
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        colors.onSurface.withValues(alpha: 0),
                        colors.onSurface.withValues(alpha: 0.06),
                        colors.onSurface.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
              ),
              const Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: AppProgressIndicator(strokeWidth: 2.5),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
