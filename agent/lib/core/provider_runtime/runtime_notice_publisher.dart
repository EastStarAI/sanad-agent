import 'package:logging/logging.dart';

import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';

import 'runtime_notice.dart';

/// Delivers one runtime notice to every observer of a recovery state: the
/// daemon log, the durable mirror a restart restores from, and the transport
/// sink that reaches clients.
///
/// The recovery service decides *what* a notice says; this owner only decides
/// where it goes and how it is shaped for transport.
class RuntimeNoticePublisher {
  final Logger _logger;

  RuntimeNoticePublisher(this._logger);

  /// Sink for emitting notice/cleared events to clients. Called with the
  /// transport-safe payload. The runtime wires this to the gateway.
  void Function(Map<String, dynamic> payload)? _noticeSink;

  void attachSink(void Function(Map<String, dynamic> payload)? sink) {
    _noticeSink = sink;
  }

  /// Publishes [notice] to the log, the durable [store] and the attached sink.
  ///
  /// [reasonOverride] replaces the notice reason in the transport payload
  /// only. [persist] false keeps a transient wait out of the durable store.
  void publish(
    RuntimeNotice notice, {
    required PersistedRuntimeStateRepository? store,
    String? reasonOverride,
    bool persist = true,
  }) {
    // Always log the lifecycle transition so recovery states are visible in
    // daemon logs without noisy per-tick output (Plan 30 §3.19).
    _logger.info(
      'RuntimeNotice [${notice.status.name}] session=${notice.sessionId} '
      "reason=${notice.reason.name} provider=${notice.providerDisplayName ?? '-'} "
      "title='${notice.title}'",
    );
    final payload = notice.toPayload();
    final executionRevision = store?.executionSnapshots
        .getSnapshot(notice.sessionId)
        .revision;
    if (executionRevision != null) {
      payload['execution_revision'] = executionRevision;
    }
    if (reasonOverride != null && reasonOverride.isNotEmpty) {
      payload['reason'] = reasonOverride;
    }
    if (persist) _persist(notice, store);
    final sink = _noticeSink;
    if (sink == null) return;
    try {
      sink(payload);
    } catch (e, st) {
      _logger.warning('Failed to emit runtime notice: $e', e, st);
    }
  }

  /// Mirrors a non-cleared notice into SQLite (write-through). Cleared
  /// notices delete the row instead.
  void _persist(RuntimeNotice notice, PersistedRuntimeStateRepository? store) {
    if (store == null) return;
    try {
      if (notice.status == RuntimeNoticeStatus.cleared) {
        store.deleteNotice(notice.sessionId);
        return;
      }
      store.upsertNotice(
        sessionId: notice.sessionId,
        requestId: notice.requestId,
        runId: notice.runId,
        status: notice.status.name,
        reason: notice.reason.name,
        severity: notice.severity.name,
        title: notice.title,
        message: notice.message,
        providerMessage: notice.providerMessage,
        providerInstanceId: notice.providerInstanceId,
        providerDisplayName: notice.providerDisplayName,
        retryAfterMs: notice.retryAfterMs,
        resumeAt: notice.resumeAt?.toUtc().toIso8601String(),
        limitRpm: notice.limit,
        retryAttempt: notice.retryAttempt,
        retryBudget: notice.retryBudget,
        waitKind: notice.waitKind,
        actions: notice.actions.map((a) => a.name).toList(),
        createdAt: notice.createdAt,
      );
    } catch (e, st) {
      _logger.warning('Failed to persist runtime notice: $e', e, st);
    }
  }
}
