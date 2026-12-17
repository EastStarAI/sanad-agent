import 'package:flutter/widgets.dart';

import 'package:sanad_client/features/conversations/presentation/utils/conversation_tail_follow.dart';

/// Detects viewport shrinking while the timeline remains within tail-follow distance.
class TimelineScrollMetricsTracker {
  ScrollMetrics? _lastMetrics;

  bool record(ScrollMetrics metrics) {
    final previous = _lastMetrics;
    _lastMetrics = metrics;
    return previous != null &&
        metrics.viewportDimension < previous.viewportDimension &&
        previous.maxScrollExtent - previous.pixels <= ConversationTailFollow.bottomFollowThreshold;
  }
}
