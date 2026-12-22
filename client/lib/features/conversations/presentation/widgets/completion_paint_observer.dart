import 'package:flutter/widgets.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';

/// Widget contract exposing the execution snapshot and session ownership a
/// conversation view uses to observe completion paint.
abstract class CompletionPaintTrackedWidget extends StatefulWidget {
  const CompletionPaintTrackedWidget({super.key});

  String? get sessionId;
  String? get composerSessionId;
  bool get activityEligible;
  SessionExecutionSnapshot? get executionSnapshot;
}

/// Schedules completion-paint observation when the matching authoritative idle
/// revision is applied to the view. The post-frame runs after the frame that
/// rendered that idle state, and records paint only while the rendered session,
/// composer owner, idle revision, and activity-bar absence still match.
mixin CompletionPaintObserver<T extends CompletionPaintTrackedWidget> on State<T> {
  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!ConversationLatencyTrace.instance.enabled) return;
    if (oldWidget.sessionId != widget.sessionId ||
        oldWidget.composerSessionId != widget.composerSessionId) {
      return;
    }
    _scheduleIfAppliedIdle(oldWidget.executionSnapshot, widget.executionSnapshot);
  }

  void _scheduleIfAppliedIdle(
    SessionExecutionSnapshot? previousSnapshot,
    SessionExecutionSnapshot? currentSnapshot,
  ) {
    if (currentSnapshot == null ||
        currentSnapshot.state != SessionExecutionState.idle ||
        currentSnapshot.sessionId != widget.sessionId) {
      return;
    }
    if (previousSnapshot != null &&
        previousSnapshot.sessionId == currentSnapshot.sessionId &&
        previousSnapshot.revision == currentSnapshot.revision &&
        previousSnapshot.state == SessionExecutionState.idle) {
      return;
    }
    final sessionId = currentSnapshot.sessionId;
    final revision = currentSnapshot.revision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.sessionId != sessionId) return;
      if (widget.composerSessionId != sessionId) return;
      final rendered = widget.executionSnapshot;
      if (rendered == null ||
          rendered.sessionId != sessionId ||
          rendered.state != SessionExecutionState.idle ||
          rendered.revision != revision) {
        return;
      }
      final barVisible = widget.activityEligible &&
          widget.sessionId != null &&
          widget.sessionId == widget.composerSessionId;
      if (barVisible) return;
      ConversationLatencyTrace.instance.recordCompletionPaint(
        sessionId,
        revision: revision,
      );
    });
  }
}
