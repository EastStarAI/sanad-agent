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

  final String state;
  final String taskId;
  final DateTime? movedAt;
  final DateTime? deadlineAt;

  /// Whether the task still owns live work (running or waiting for the user).
  bool get isRunning => state == running || state == awaitingUser;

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
