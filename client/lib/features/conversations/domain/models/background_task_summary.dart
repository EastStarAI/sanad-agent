import 'package:equatable/equatable.dart';

/// One session's background task counts as the Agent reports them
/// (`sessions_list` rows and `session.background_tasks_changed`, Task 927).
///
/// Both zero is the default: an Agent without the capability never sends the
/// object, and a capable Agent omits it when both counts are zero.
class BackgroundTaskSummary extends Equatable {
  const BackgroundTaskSummary({this.running = 0, this.awaiting = 0});

  static const zero = BackgroundTaskSummary();

  final int running;
  final int awaiting;

  bool get isEmpty => running <= 0 && awaiting <= 0;

  /// Reads the wire object defensively; a malformed or missing value is zero.
  static BackgroundTaskSummary fromWire(dynamic raw) {
    if (raw is! Map) return zero;
    int read(dynamic value) => value is num && value.isFinite && value > 0 ? value.toInt() : 0;
    return BackgroundTaskSummary(running: read(raw['running']), awaiting: read(raw['awaiting']));
  }

  @override
  List<Object?> get props => [running, awaiting];
}
