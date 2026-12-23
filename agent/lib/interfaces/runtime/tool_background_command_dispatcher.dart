import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

/// Dispatches the two background tool commands a Client sends into the one
/// daemon-wide [ToolBackgroundRegistry].
///
/// It is the platform bridge's command seam, not a task owner: a move request
/// detaches a still-foreground call at once, a cancel request stops exactly one
/// call, and a malformed, unknown or terminal call id is a no-op with no error
/// event. A dispatcher built without a registry answers the same way.
class ToolBackgroundCommandDispatcher {
  ToolBackgroundCommandDispatcher(this._registry);

  static final Logger _logger = Logger('ToolBackgroundCommandDispatcher');

  final ToolBackgroundRegistry? _registry;

  /// The daemon-wide registry this dispatcher was built with, if any.
  ToolBackgroundRegistry? get registry => _registry;

  /// Handles [event] when it is one of the two background commands.
  ///
  /// Returns whether the event belonged here, so the bridge's canonical event
  /// switch keeps its single dispatch point.
  bool handle(CanonicalEvent event) {
    switch (event.type) {
      case CanonicalEventTypes.toolBackgroundRequest:
        _handleToolBackgroundRequest(event);
        return true;
      case CanonicalEventTypes.toolCancelRequest:
        unawaited(_handleToolCancelRequest(event));
        return true;
    }
    return false;
  }

  /// The session and call a background command names, or null when the
  /// payload is incomplete. A malformed request changes nothing.
  ({String sessionId, String toolCallId})? _target(CanonicalEvent event) {
    final sessionId =
        event.sessionId ?? event.payload['session_id']?.toString();
    final toolCallId = event.payload['tool_call_id']?.toString();
    if (sessionId == null ||
        sessionId.isEmpty ||
        toolCallId == null ||
        toolCallId.isEmpty) {
      return null;
    }
    return (sessionId: sessionId, toolCallId: toolCallId);
  }

  /// Moves one running call now; unknown or terminal ids change nothing.
  void _handleToolBackgroundRequest(CanonicalEvent event) {
    final target = _target(event);
    if (target == null) return;
    try {
      _registry?.requestMove(target.sessionId, target.toolCallId);
    } catch (error) {
      _logger.warning('Background move request failed: ${error.runtimeType}');
    }
  }

  /// Cancels exactly one live call; unknown or terminal ids change nothing.
  Future<void> _handleToolCancelRequest(CanonicalEvent event) async {
    final target = _target(event);
    if (target == null) return;
    try {
      await _registry?.cancelToolCall(target.sessionId, target.toolCallId);
    } catch (error) {
      _logger.warning('Background cancel request failed: ${error.runtimeType}');
    }
  }
}
