import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';

/// One retained conversation window kept while another session is open.
class RetainedSessionHistory {
  final List<CanonicalEvent> messages;
  final bool hasMore;
  final String? nextCursor;
  final bool hasNewer;
  final String? nextNewerCursor;
  final int? displayedHistoryGeneration;

  const RetainedSessionHistory({
    required this.messages,
    required this.hasMore,
    required this.nextCursor,
    required this.hasNewer,
    required this.nextNewerCursor,
    required this.displayedHistoryGeneration,
  });
}
