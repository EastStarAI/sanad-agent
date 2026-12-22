import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/pending_steer_record.dart';
import 'package:sanad_agent/evolution/models/pending_steer_send_now.dart';

/// Whether [item] carries the daemon promoted-batch marker together with the
/// durable Send now promotion that wrote it.
///
/// The marker is daemon-owned: Client metadata alone never arms the
/// continuation, and a restored request re-derives it from the claimed row.
bool isPromotedBatchContinuation(
  SessionWorkItem? item,
  PersistedRuntimeStateRepository? store,
) {
  if (item == null) return false;
  final eventMetadata = item.payload['eventMetadata'];
  if (eventMetadata is! Map ||
      eventMetadata[compactionCancelPromotedKey] != true) {
    return false;
  }
  final requestId = item.requestId;
  if (requestId == null || store == null) return false;
  final record = store.pendingInputs.find(item.sessionId, requestId);
  return record != null &&
      record.state == PendingSteerState.delivered &&
      record.sendNowRequestId != null;
}
