import 'package:sanad_client/utils/wire_instant.dart';

/// The additive `background` block the Agent attaches to a tool event.
///
/// It says the call outlived its turn: [state] is the durable task status,
/// [taskId] is the globally unique task id, and the timestamps are optional.
/// An older Agent sends nothing and an older Client ignores the key, so this
/// class never changes the event's own status.
class BackgroundToolState {
  const BackgroundToolState({
    required this.state,
    required this.taskId,
    this.movedAt,
    this.deadlineAt,
  });

  static const String running = 'running';
  static const String awaitingUser = 'awaiting_user';
  static const String done = 'done';
  static const String error = 'error';
  static const String cancelled = 'cancelled';
  static const String timedOut = 'timedOut';
  static const String interrupted = 'interrupted';
  static const String delivered = 'delivered';

  final String state;
  final String taskId;
  final DateTime? movedAt;
  final DateTime? deadlineAt;

  /// The stored token without separators or case, so `awaiting_user`,
  /// `awaitingUser` and the snake-case terminal spellings read the same.
  String get _token => state.replaceAll('_', '').toLowerCase();

  /// Whether the task still owns live work (running or waiting for the user).
  bool get isRunning {
    final token = _token;
    return token == 'running' || token == 'awaitinguser';
  }

  /// Whether the task waits for the user's answer, form or approval.
  bool get isAwaitingUser => _token == 'awaitinguser';

  bool get isCancelled => _token == 'cancelled' || _token == 'canceled';

  bool get isTimedOut => _token == 'timedout' || _token == 'timeout';

  bool get isInterrupted => _token == 'interrupted';

  bool get isFailed => _token == 'error' || _token == 'failed';

  /// Whether the task finished with a result (the durable row may keep
  /// `delivered` after the second entry reached history).
  bool get isFinished =>
      _token == 'done' ||
      _token == 'delivered' ||
      _token == 'finished' ||
      _token == 'completed';

  /// Whether the durable task ended: anything but `running` or `awaiting_user`
  /// means the row can no longer be controlled, exactly as the wire contract
  /// states it.
  bool get isTerminal => !isRunning;

  /// The first entry of a moved call ends with the model-directed notice that
  /// starts with this sentence; it is never user-facing text, so a row shows
  /// only the partial output before it.
  // shortcut: the notice copy is pinned by the plan appendix; if the Agent
  // rewords it, upgrade the block with a structured first-entry flag.
  String withoutModelNotice(String text) {
    final marker = 'Still running in the background as task $taskId.';
    final index = text.lastIndexOf(marker);
    if (index < 0) return text;
    return text.substring(0, index).trimRight();
  }

  /// Parses the block, or null when it is absent or malformed. Capability
  /// parsing never throws on data another device chose.
  static BackgroundToolState? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final state = raw['state']?.toString().trim() ?? '';
    final taskId = raw['task_id']?.toString().trim() ?? '';
    if (state.isEmpty || taskId.isEmpty) return null;
    return BackgroundToolState(
      state: state,
      taskId: taskId,
      movedAt: WireInstant.tryParse(raw['moved_at']),
      deadlineAt: WireInstant.tryParse(raw['deadline_at']),
    );
  }
}
