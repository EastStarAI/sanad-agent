import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/timeline_snapshot.dart';

/// Owns the per-cubit timeline lineage used to snapshot-adopt plain listener
/// message lists while forwarding owned snapshots unchanged.
class MessageTimelineAdopter {
  final Object _lineage = Object();

  List<CanonicalEvent> adopt(List<CanonicalEvent> messages) {
    return messages is TimelineSnapshot<CanonicalEvent>
        ? messages
        : TimelineSnapshot<CanonicalEvent>.fromList(
            messages,
            lineage: _lineage,
          );
  }
}
