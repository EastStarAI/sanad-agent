import '../../core/models/message.dart';

/// One-use handoff of a root committed synchronously before discovery,
/// capability admission and provider dispatch.
class PreparedRootHandoff {
  final String sessionId;
  final String? requestId;
  final String runId;
  final int generation;
  final String? workItemId;
  final Message root;
  final bool echoDelivered;
  bool _consumed = false;

  PreparedRootHandoff({
    required this.sessionId,
    required this.requestId,
    required this.runId,
    required this.generation,
    required this.workItemId,
    required this.root,
    this.echoDelivered = false,
  });

  bool get isConsumed => _consumed;

  Message consume() {
    if (_consumed) {
      throw StateError('Prepared root handoff was already consumed.');
    }
    _consumed = true;
    return root;
  }
}
