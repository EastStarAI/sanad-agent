import 'package:sanad_client/features/conversations/domain/models/optimistic_user_row.dart';
import 'package:sanad_client/features/conversations/domain/stores/composer_outbox.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';

/// Restores projected local rows from the hydrated outbox when a device/session
/// becomes active or a history page is applied. Entries whose request id is
/// already represented by a durable or projected row are skipped.
class LocalSendRowRestore {
  const LocalSendRowRestore._();

  static void restore({
    required DeviceConversationStore store,
    required ComposerOutbox? outbox,
    required String? deviceId,
    required String? sessionId,
  }) {
    if (outbox == null || deviceId == null || sessionId == null || sessionId.isEmpty) return;
    final requestIds = store.currentMessages
        .map((event) => event.requestId)
        .whereType<String>()
        .toSet();
    for (final entry in outbox.sendingEntriesFor(deviceId, sessionId)) {
      if (!requestIds.add(entry.requestId)) continue;
      store.projectLocalUserMessage(
        OptimisticUserRow.build(
          requestId: entry.requestId,
          sessionId: sessionId,
          text: entry.text,
          timestamp: entry.shownAt,
        ),
      );
    }
  }
}
