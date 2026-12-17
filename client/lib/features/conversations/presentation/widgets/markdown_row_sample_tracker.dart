import 'package:flutter/widgets.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_arm.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_row_completion_witness.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_row_measurement.dart';

/// Owns the per-row assistant Markdown measurement lifecycle and completion
/// witness qualification for one mounted [EventTile] state.
///
/// A row-local [MarkdownRowMeasurement] is bound to one scope probe, scope
/// completion witness, and event identity. Finished-row emission requires a
/// mounted live-to-terminal transition (same event ID) or a distinct-ID
/// final-answer settle consumed from the scope witness. Unmounting a running
/// row, unmounting a completed row, and mounting/remounting completed history
/// never schedule a finished sample.
class MarkdownRowSampleTracker {
  MarkdownRowMeasurement? _measurement;
  MarkdownRenderProbe? _rootProbe;
  MarkdownRowCompletionWitness? _scopeWitness;
  String? _eventId;
  EventStatus? _eventStatus;
  bool _sawRunning = false;
  bool _completionWitness = false;
  MarkdownRowMeasurement? _finishScheduled;

  /// Binds or reuses the row measurement for this build and records a mounted
  /// completion witness when the row is running, just reached terminal, or is
  /// a distinct-ID terminal settle.
  MarkdownRowMeasurement? sync({
    required MarkdownRenderScopeHandle? scope,
    required CanonicalEvent event,
    required bool Function() isMounted,
    required RenderObject? Function() renderObject,
  }) {
    final scopeProbe = scope?.probe;
    if (scope == null || scopeProbe == null) {
      _reset();
      return null;
    }
    final scopeWitness = scope.completionWitness;
    final measurement = _bind(
      scopeProbe: scopeProbe,
      scopeWitness: scopeWitness,
      eventId: event.id,
    );
    _eventStatus = event.status;
    if (event.status == EventStatus.running) {
      _sawRunning = true;
      scopeWitness.noteLiveRow(
        eventId: event.id,
        sessionId: event.sessionId,
        runId: event.runId,
        modelStepId: event.modelStepId,
      );
      return measurement;
    }
    if (_sawRunning) {
      _completionWitness = true;
      scopeWitness.forgetLiveRow(event.id);
    } else if (event.kind == EventKind.finalAnswer &&
        event.status == EventStatus.done &&
        scopeWitness.consumeDistinctIdSettle(
          eventId: event.id,
          isTerminalFinalAnswer: true,
          sessionId: event.sessionId,
          runId: event.runId,
          modelStepId: event.modelStepId,
        )) {
      _completionWitness = true;
    }
    if (_completionWitness) {
      _scheduleFinish(measurement, isMounted: isMounted, renderObject: renderObject);
    }
    return measurement;
  }

  MarkdownRowMeasurement _bind({
    required MarkdownRenderProbe scopeProbe,
    required MarkdownRowCompletionWitness scopeWitness,
    required String eventId,
  }) {
    final existing = _measurement;
    if (existing != null &&
        identical(_rootProbe, scopeProbe) &&
        identical(_scopeWitness, scopeWitness) &&
        _eventId == eventId) {
      return existing;
    }
    // Replacing the row/scope drops the old local measurement without emitting:
    // disposal is not a completion witness.
    _rootProbe = scopeProbe;
    _scopeWitness = scopeWitness;
    _eventId = eventId;
    _sawRunning = false;
    _completionWitness = false;
    _finishScheduled = null;
    final measurement = MarkdownRowMeasurement(
      rootProbe: scopeProbe,
      lockedArm: useLockedMarkdownArm,
    );
    _measurement = measurement;
    return measurement;
  }

  void _scheduleFinish(
    MarkdownRowMeasurement measurement, {
    required bool Function() isMounted,
    required RenderObject? Function() renderObject,
  }) {
    if (identical(_finishScheduled, measurement)) return;
    _finishScheduled = measurement;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isMounted()) return;
      if (!identical(_measurement, measurement)) return;
      if (!_completionWitness) return;
      if (_eventStatus == EventStatus.running) return;
      final box = renderObject();
      if (box is! RenderBox ||
          !box.attached ||
          !box.hasSize ||
          box.size.height <= 0) {
        return;
      }
      measurement.finish();
    });
  }

  void _reset() {
    _measurement = null;
    _rootProbe = null;
    _scopeWitness = null;
    _eventId = null;
    _eventStatus = null;
    _sawRunning = false;
    _completionWitness = false;
    _finishScheduled = null;
  }
}
