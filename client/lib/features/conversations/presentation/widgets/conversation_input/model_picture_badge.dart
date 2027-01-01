import 'package:flutter/material.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The picture sign (task 1430, approved-1-chat): a small square frame with
/// a picture glyph, shown at a model row's trailing edge — before the check
/// — only when the Agent answered that the model accepts images. Its meaning
/// is the localized `modelSupportsPictures` line: the [Tooltip] carries it
/// on hover and long press, and the same line is the badge's semantics
/// label, so a screen reader announces it with the row. The glyph itself is
/// excluded from semantics, so the meaning is read once.
class ModelPictureBadge extends StatelessWidget {
  const ModelPictureBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurfaceVariant;
    final label = AppLocalizations.of(context)!.modelSupportsPictures;
    return Tooltip(
      message: label,
      child: Semantics(
        label: label,
        child: ExcludeSemantics(
          child: Container(
            width: 18,
            height: 18,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: muted.withValues(alpha: 0.55)),
            ),
            alignment: Alignment.center,
            child: Icon(Icons.image_outlined, size: 11, color: muted),
          ),
        ),
      ),
    );
  }
}
