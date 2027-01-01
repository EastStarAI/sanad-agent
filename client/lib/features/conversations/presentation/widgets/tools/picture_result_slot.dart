import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/tool_presentation_helper.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/conversation_image_catalog.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/image_lightbox.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/media_hydration.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/picture_result_loading_frame.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/generic_tool_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// One generated picture slot: the waiting frame while the call runs, then the
/// picture in the same place, sharing the media hydration states (unavailable,
/// temporary failure with retry) of the standalone media card. Its details
/// chevron reveals the call's whole tool output.
class GeneratedPictureSlot extends StatelessWidget {
  const GeneratedPictureSlot({
    super.key,
    required this.event,
    required this.expanded,
    required this.onToggleDetails,
    this.loader,
  });

  final CanonicalEvent event;
  final bool expanded;
  final VoidCallback onToggleDetails;
  final ViewImageMediaLoader? loader;

  /// The finished picture's own shape, or the shape the `size` argument
  /// promised while the call runs so nothing jumps when the picture lands.
  double _aspectRatio() {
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

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(generatedPictureRadius);
    final shown =
        ToolPresentationHelper.resolveToolCall(event).name == 'show_image';
    if (event.status == EventStatus.running) {
      return AspectRatio(
        aspectRatio: _aspectRatio(),
        child: GeneratedPictureLoadingFrame(
          key: ValueKey('generated_picture_loading_${event.id}'),
          animated: !shown,
        ),
      );
    }
    return AspectRatio(
      aspectRatio: _aspectRatio(),
      child: MediaHydration(
        media: event.viewImageMedia,
        sessionId: event.sessionId ?? '',
        statusToken: event.status,
        loader: loader,
        retryKey: ValueKey('generated_picture_retry_${event.id}'),
        loadingBuilder: (_) => GeneratedPictureLoadingFrame(
          key: ValueKey('generated_picture_loading_${event.id}'),
          animated: !shown,
        ),
        builder: (context, bytes) => Semantics(
          button: true,
          label: AppLocalizations.of(context)!.openViewImagePreview,
          child: InkWell(
            key: ValueKey('generated_picture_${event.id}'),
            borderRadius: radius,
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
              borderRadius: radius,
              child: Image.memory(
                bytes,
                fit: BoxFit.cover,
                gaplessPlayback: true,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// An unsuccessful call under the pictures, with no frame. For cancellation
/// only the localized status is shown; the details reveal the raw output.
class GeneratedPictureUnsuccessfulTile extends StatelessWidget {
  const GeneratedPictureUnsuccessfulTile({
    super.key,
    required this.event,
    required this.expanded,
    required this.onToggleDetails,
  });

  final CanonicalEvent event;
  final bool expanded;
  final VoidCallback onToggleDetails;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final cancelled = event.status == EventStatus.cancelled;
    final displayError = event.tool?['displayError'];
    final raw = displayError is String && displayError.trim().isNotEmpty
        ? displayError
        : (event.text.isNotEmpty
              ? event.text
              : (event.toolOutput?.toString() ?? ''));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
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
                      cancelled ? l10n.imageGenerationCancelled : l10n.imageGenerationFailed,
                      style: AppTypography.text(
                        context,
                        color: colors.error,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    key: ValueKey('generated_picture_details_${event.id}'),
                    onPressed: onToggleDetails,
                    tooltip: l10n.imageGenerationDetails,
                    icon: Icon(expanded ? Icons.expand_less : Icons.expand_more, size: 18),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 32, minHeight: 24),
                    color: colors.error,
                  ),
                ],
              ),
              if (!cancelled) ...[
                const SizedBox(height: 6),
                Text(
                  raw.isEmpty ? l10n.toolExecutionFailed : raw,
                  style: AppTypography.mono(fontSize: 11, color: colors.error),
                ),
              ],
            ],
          ),
        ),
        if (expanded) GenericToolTile(event: event),
      ],
    );
  }
}

/// Details chevron under one generated picture; reveals its whole tool output.
class GeneratedPictureDetailsToggle extends StatelessWidget {
  const GeneratedPictureDetailsToggle({
    super.key,
    required this.buttonKey,
    required this.expanded,
    required this.onTap,
  });

  final Key buttonKey;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: IconButton(
        key: buttonKey,
        onPressed: onTap,
        tooltip: AppLocalizations.of(context)!.imageGenerationDetails,
        icon: Icon(expanded ? Icons.expand_less : Icons.expand_more, size: 18),
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 32, minHeight: 24),
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
      ),
    );
  }
}
