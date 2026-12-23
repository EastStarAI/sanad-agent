import 'package:logging/logging.dart';

import '../../core/models/message.dart';
import '../../plugins/plugin_manager.dart';

/// The runner surface the background second-entry delivery writes through.
///
/// The delivery lives in the runtime layer but must never insert a history row
/// behind the runner: it appends to the runner's own in-memory history and lets
/// the runner save it, so the next history replacement keeps the row.
abstract interface class MachineEntryAppender {
  /// Appends one machine-origin entry and saves history.
  ///
  /// Idempotent by `message_id`: a retry of the same delivery finds the entry
  /// already in memory and writes nothing.
  Future<void> appendMachineEntry(Message message);
}

/// The runner-side write owner of the machine entry.
///
/// A runner mixes this in to satisfy [MachineEntryAppender] through its own
/// in-memory history instead of inserting a row behind itself. Idempotency is
/// by `message_id`, so a crash between the append and the durable `delivered`
/// transition replays into the same row, and a differing payload is rewritten
/// in place rather than duplicated.
mixin RunnerMachineEntry implements MachineEntryAppender {
  List<Message> get history;

  PluginManager get pluginManager;

  void saveHistory();

  @override
  Future<void> appendMachineEntry(Message message) async {
    final id = message.metadata?['message_id']?.toString();
    if (id == null || id.isEmpty) {
      throw ArgumentError.value(message, 'message', 'requires message_id');
    }
    final existing = history.indexWhere(
      (candidate) => candidate.metadata?['message_id']?.toString() == id,
    );
    if (existing == -1) {
      history.add(message);
      saveHistory();
      try {
        await pluginManager.notifyMessage(message);
      } catch (error) {
        Logger('AgentRunner').fine('Background entry notification failed: $error');
      }
      return;
    }
    // A retry after a crash between append and delivered: the row is already
    // in memory and durable; only a differing payload is rewritten in place.
    if (history[existing].content != message.content) {
      history[existing] = message;
      saveHistory();
    }
  }
}
