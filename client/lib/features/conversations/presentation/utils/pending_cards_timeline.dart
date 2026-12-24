import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../domain/models/canonical_event.dart';
import '../../domain/models/device_suspended_request.dart';
import 'conversation_timeline_projection.dart';
import 'pending_card_reveal_controller.dart';

/// The waiting-card state of one conversation timeline.
///
/// It owns which requests the timeline shows, the request a Background tasks
/// reveal named, and the reveal revision the card widgets compare, so the
/// timeline view only projects and builds rows. Placement itself belongs to
/// [projectConversationTimeline], which joins a request to its tool call.
class PendingCardsTimeline {
  List<DeviceSuspendedRequest> _requests = const [];
  String? _highlightedRequestId;
  int _revealRevision = 0;
  final Map<String, GlobalKey> _cardKeys = {};

  /// The waiting requests of this conversation, in request order.
  List<DeviceSuspendedRequest> get requests => _requests;

  /// One stable place per waiting request, so a card keeps its state (and a
  /// typed secret) when its row is rebuilt or it moves between the tail run and
  /// its call's row.
  Map<String, GlobalKey> get cardKeys => _cardKeys;

  /// Creates the place of every request that has none yet.
  void ensureCardKeys(Iterable<DeviceSuspendedRequest> requests) {
    for (final request in requests) {
      _cardKeys.putIfAbsent(request.requestId, () => GlobalKey());
    }
  }

  /// Forgets the places of requests that are no longer waiting.
  void pruneCardKeys() {
    final live = {for (final request in _requests) request.requestId};
    _cardKeys.removeWhere((requestId, _) => !live.contains(requestId));
  }

  /// Drops every place when the conversation changes.
  void clearCardKeys() => _cardKeys.clear();

  /// The request whose card is outlined and scrolled into view, if any.
  String? get highlightedRequestId => _highlightedRequestId;

  /// Monotonic reveal counter, so the same card can be revealed twice.
  int get revealRevision => _revealRevision;

  bool get isEmpty => _requests.isEmpty;

  /// Stores [requests]; true when the set changed.
  bool apply(List<DeviceSuspendedRequest> requests) {
    if (listEquals(requests, _requests)) return false;
    _requests = List<DeviceSuspendedRequest>.unmodifiable(requests);
    return true;
  }

  /// Applies one reveal intent at [revision] over [items] and returns the row
  /// id to mount, or null when no row holds the named request.
  String? applyReveal(
    PendingCardRevealIntent? intent,
    String? sessionId,
    List<ConversationTimelineItem> items,
    int revision,
  ) {
    if (intent == null || intent.sessionId != sessionId) return null;
    final index = items.indexWhere(
      (item) => item.pendingCards.any(
        (request) => request.requestId == intent.requestId,
      ),
    );
    if (index < 0) return null;
    _highlightedRequestId = intent.requestId;
    _revealRevision = revision;
    return items[index].id;
  }

  /// Applies the current reveal intent of [reveal] and returns the row id to
  /// mount, or null when there is nothing to reveal.
  String? reveal(
    PendingCardRevealController? reveal,
    String? sessionId,
    List<ConversationTimelineItem> items,
  ) => applyReveal(
    reveal?.intent,
    sessionId,
    items,
    reveal?.revision ?? 0,
  );

  /// The anchor row for a timeline opened at the tail: the newest row that is
  /// not a waiting card, so the card stays below its call instead of pushing
  /// the call off-screen.
  int contentAnchorIndex(List<ConversationTimelineItem> items) {
    for (var index = items.length - 1; index > 0; index--) {
      if (!items[index].isPendingCards) return index;
    }
    return 0;
  }

  /// Follows a waiting-card layout change: jump while the reader follows the
  /// tail, else leave the place to the anchor and let follow decide later.
  void settleLayout({
    required bool followingTail,
    required VoidCallback jumpToTail,
    required VoidCallback scheduleFollow,
  }) {
    if (followingTail) {
      jumpToTail();
    } else {
      scheduleFollow();
    }
  }

  /// Marks the intent delivered once its card is actually revealed.
  void consume(PendingCardRevealController? reveal) {
    final intent = reveal?.intent;
    if (intent != null) reveal!.consume(intent);
  }

  /// Forgets a reveal that belongs to a conversation no longer shown.
  void resetReveal() {
    _highlightedRequestId = null;
    _revealRevision = 0;
  }

  /// Projects the timeline with this owner's waiting-card rows.
  List<ConversationTimelineItem> project(
    List<CanonicalEvent> messages,
    List<ConversationTimelineItem> previous, {
    required bool activityEligible,
  }) => projectConversationTimeline(
    messages,
    previousItems: previous,
    activityEligible: activityEligible,
    includeActivityItem: false,
    pendingCards: _requests,
  );

  /// Projects and keeps [anchorIndex] on the same row identity, so adding or
  /// answering a card never moves the reader.
  ({List<ConversationTimelineItem> items, int anchorIndex}) projectKeepingAnchor(
    List<CanonicalEvent> messages,
    List<ConversationTimelineItem> previous,
    int anchorIndex, {
    required bool activityEligible,
  }) {
    final anchor = anchorIndex >= 0 && anchorIndex < previous.length
        ? previous[anchorIndex]
        : null;
    final items = project(messages, previous, activityEligible: activityEligible);
    final remapped = anchor == null
        ? -1
        : items.indexWhere((item) => item.id == anchor.id);
    return (
      items: items,
      anchorIndex: remapped >= 0
          ? remapped
          : (items.isEmpty ? 0 : anchorIndex.clamp(0, items.length).toInt()),
    );
  }
}
