import 'package:flutter/material.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/picture_result_loading_frame.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/picture_result_slot.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/generic_tool_tile.dart';

/// Generated pictures of one turn, standing outside every tool group.
///
/// One picture takes the width of the reply; several sit two in a row in call
/// order. Each picture shows an empty frame of the shape its `size` argument
/// promised while it is generated, then the picture in the same place. A failed
/// call keeps its localized title and display message under the pictures with
/// no frame, a cancelled call keeps its outside place with its present text,
/// and every call keeps its whole tool output reachable through its details.
class GeneratedPicturesTile extends StatefulWidget {
  const GeneratedPicturesTile({
    super.key,
    required this.events,
    this.viewImageMediaLoader,
  });

  final List<CanonicalEvent> events;
  final ViewImageMediaLoader? viewImageMediaLoader;

  static const double spacing = 8;
  static const double radius = generatedPictureRadius;

  @override
  State<GeneratedPicturesTile> createState() => _GeneratedPicturesTileState();
}

class _GeneratedPicturesTileState extends State<GeneratedPicturesTile> {
  final Set<String> _detailsOpen = {};

  void _toggleDetails(String eventId) {
    setState(() {
      if (!_detailsOpen.remove(eventId)) _detailsOpen.add(eventId);
    });
  }

  @override
  Widget build(BuildContext context) {
    final events = widget.events;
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
                    (constraints.maxWidth - GeneratedPicturesTile.spacing * (columns - 1)) / columns;
                return Wrap(
                  spacing: GeneratedPicturesTile.spacing,
                  runSpacing: GeneratedPicturesTile.spacing,
                  children: [
                    for (final event in pictures)
                      SizedBox(
                        key: ValueKey('generated_picture_slot_${event.id}'),
                        width: width,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            GeneratedPictureSlot(
                              event: event,
                              loader: widget.viewImageMediaLoader,
                              expanded: _detailsOpen.contains(event.id),
                              onToggleDetails: () => _toggleDetails(event.id),
                            ),
                            GeneratedPictureDetailsToggle(
                              buttonKey: ValueKey('generated_picture_details_${event.id}'),
                              expanded: _detailsOpen.contains(event.id),
                              onTap: () => _toggleDetails(event.id),
                            ),
                            if (_detailsOpen.contains(event.id)) GenericToolTile(event: event),
                          ],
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
              child: GeneratedPictureFailureTile(
                event: event,
                expanded: _detailsOpen.contains(event.id),
                onToggleDetails: () => _toggleDetails(event.id),
              ),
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
