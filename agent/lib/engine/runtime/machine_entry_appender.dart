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

/// The live-turn half of the machine entry write.
///
/// A machine entry that settles while a turn is running is never inserted
/// straight into history: it is queued and flushed by the turn owner at a safe
/// point (between provider requests, never between a tool call message and its
/// tool results), and the turn then makes one more request so the model reads
/// the result.
abstract interface class MachineEntryTurnQueue {
  bool get hasPendingMachineEntries;

  /// Queues [message] for the running turn's next safe point.
  ///
  /// [onAppended] runs only after the entry is in history and saved, so a
  /// durable record is never marked delivered before its row exists.
  void queueMachineEntry(Message message, {void Function()? onAppended});

  /// Appends every queued entry and saves history once; returns how many rows
  /// were added or rewritten.
  Future<int> flushPendingMachineEntries();
}

/// The runner-side write owner of the machine entry.
///
/// A runner mixes this in to satisfy [MachineEntryAppender] through its own
/// in-memory history instead of inserting a row behind itself. Idempotency is
/// by `message_id`, so a crash between the append and the durable `delivered`
/// transition replays into the same row, and a differing payload is rewritten
/// in place rather than duplicated.
mixin RunnerMachineEntry
    implements MachineEntryAppender, MachineEntryTurnQueue {
  List<Message> get history;

  PluginManager get pluginManager;

  void saveHistory();

  final List<MachineEntryPending> _pendingMachineEntries = [];
  bool _machineContinuation = false;

  /// Whether the running turn continues from a machine entry already in
  /// history; such a turn has no new user root to commit.
  bool get machineContinuation => _machineContinuation;

  void beginMachineContinuation() => _machineContinuation = true;

  void endMachineContinuation() => _machineContinuation = false;

  @override
  bool get hasPendingMachineEntries => _pendingMachineEntries.isNotEmpty;

  @override
  void queueMachineEntry(Message message, {void Function()? onAppended}) {
    final messageId = _messageIdOf(message);
    final existing = _pendingMachineEntries.indexWhere(
      (pending) => pending.messageId == messageId,
    );
    final pending = MachineEntryPending(message, onAppended);
    if (existing == -1) {
      _pendingMachineEntries.add(pending);
    } else {
      _pendingMachineEntries[existing] = pending;
    }
  }

  @override
  Future<int> flushPendingMachineEntries() async {
    if (_pendingMachineEntries.isEmpty) return 0;
    final batch = List<MachineEntryPending>.of(_pendingMachineEntries);
    _pendingMachineEntries.clear();
    final added = <Message>[];
    final rewritten = <int, Message>{};
    try {
      for (final pending in batch) {
        final message = pending.message;
        final existing = history.indexWhere(
          (candidate) =>
              candidate.metadata?['message_id']?.toString() ==
              pending.messageId,
        );
        if (existing == -1) {
          history.add(message);
          added.add(message);
        } else if (history[existing].content != message.content) {
          rewritten[existing] = history[existing];
          history[existing] = message;
        }
      }
      // A rewrite is a durable change too: without the save a retry would call
      // onAppended and mark the record delivered with no durable row.
      if (added.isNotEmpty || rewritten.isNotEmpty) {
        saveHistory();
      }
    } catch (error) {
      // The save did not land: undo the in-memory rows so the retry saves them
      // again instead of finding them present and skipping the save.
      for (final message in added) {
        history.remove(message);
      }
      rewritten.forEach((index, previous) => history[index] = previous);
      _pendingMachineEntries.insertAll(0, batch);
      rethrow;
    }
    for (final pending in batch) {
      pending.onAppended?.call();
    }
    for (final message in added) {
      try {
        await pluginManager.notifyMessage(message);
      } catch (error) {
        Logger('AgentRunner').fine('Background entry notification failed: $error');
      }
    }
    return added.length;
  }

  @override
  Future<void> appendMachineEntry(Message message) async {
    final id = _messageIdOf(message);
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

  String _messageIdOf(Message message) {
    final id = message.metadata?['message_id']?.toString();
    if (id == null || id.isEmpty) {
      throw ArgumentError.value(message, 'message', 'requires message_id');
    }
    return id;
  }
}

/// One machine entry waiting for the running turn's safe point.
class MachineEntryPending {
  const MachineEntryPending(this.message, this.onAppended);

  final Message message;
  final void Function()? onAppended;

  String get messageId => message.metadata!['message_id'] as String;
}
