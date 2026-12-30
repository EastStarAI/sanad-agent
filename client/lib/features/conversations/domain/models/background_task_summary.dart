import 'package:equatable/equatable.dart';

/// One session's background task counts as the Agent reports them
/// (`sessions_list` rows and `session.background_tasks_changed`, Task 927).
///
/// Both zero is the default: an Agent without the capability never sends the
/// object, and a capable Agent omits it when both counts are zero.
class BackgroundTaskSummary extends Equatable {
  const BackgroundTaskSummary({
    this.running = 0,
    this.awaiting = 0,
    this.awaitingToolCallIds = const [],
  });

  static const zero = BackgroundTaskSummary();

  final int running;
  final int awaiting;

  /// The tool-call identities of the awaiting tasks, when the Agent sends
  /// them; empty on an older Agent.
  final List<String> awaitingToolCallIds;

  bool get isEmpty => running <= 0 && awaiting <= 0;

  /// Reads the wire object defensively; a malformed or missing value is zero.
  static BackgroundTaskSummary fromWire(dynamic raw) {
    if (raw is! Map) return zero;
    int read(dynamic value) => value is num && value.isFinite && value > 0 ? value.toInt() : 0;
    final rawIds = raw['awaiting_tool_call_ids'];
    final ids = <String>[];
    if (rawIds is List) {
      final seen = <String>{};
      for (final rawId in rawIds) {
        if (rawId is! String) continue;
        final id = rawId.trim();
        if (id.isNotEmpty && seen.add(id)) ids.add(id);
      }
    }
    return BackgroundTaskSummary(
      running: read(raw['running']),
      awaiting: read(raw['awaiting']),
      awaitingToolCallIds: List<String>.unmodifiable(ids),
    );
  }

  @override
  List<Object?> get props => [running, awaiting, awaitingToolCallIds];
}
