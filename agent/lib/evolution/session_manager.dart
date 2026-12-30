import 'dart:collection';

import 'package:meta/meta.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:uuid/uuid.dart';

import 'attachments/attachment_store.dart';
import 'media/tool_result_media_store.dart';
import 'cron_scheduler.dart';
import 'db/agent_state_database.dart';
import 'db/session_db.dart';
import 'db/session_history_summary.dart';
import 'models/compaction_operation_record.dart';
import 'models/session_query.dart';
import 'models/session_search.dart';
import 'models/session_history_page.dart';
import 'models/session_state.dart';
import 'models/suspended_checkpoint.dart';
import 'compaction/model_context_projection.dart';
import '../core/models/message.dart';
import '../core/utils/turn_stage_trace.dart';

/// Result of one session history read, for turn-stage attribution only.
class SessionHistoryReadInfo {
  final bool cacheHit;
  final int rows;
  final int chars;

  const SessionHistoryReadInfo({
    required this.cacheHit,
    required this.rows,
    required this.chars,
  });
}

class SessionManager {
  static SessionManager? _instance;
  static const int _maxHistorySnapshots = 8;

  /// Retained-text budget for the whole history snapshot cache.
  ///
  /// Eight ordinary sessions fit comfortably; a pathological history is evicted
  /// rather than pinning the daemon's heap, because a miss re-reads state.db.
  static const int _maxHistorySnapshotChars = 32 * 1024 * 1024;

  late final SessionDB _db;

  /// Daemon-readiness hook for the search projection.
  ///
  /// Deliberately a fire-and-forget call: the build is chunked and yields between
  /// chunks, so it starts behind the already-serving daemon instead of in front of
  /// it. Returns whether a build was actually started, which is `false` for an
  /// in-memory database and for one that is already fully projected.
  bool startSearchPrewarmBeforeNeed() => _db.startSearchPrewarmBeforeNeed();
  final Map<String, Map<String, dynamic>> _inFlightSnapshots = {};
  final Map<String, _InFlightStream> _inFlightStreams = {};
  final LinkedHashMap<String, _SessionHistorySnapshot> _historySnapshots =
      LinkedHashMap<String, _SessionHistorySnapshot>();
  int _historySnapshotChars = 0;

  SessionDB get db => _db;

  @visibleForTesting
  int get historySnapshotCount => _historySnapshots.length;

  @visibleForTesting
  bool hasHistorySnapshot(String sessionId) =>
      _historySnapshots.containsKey(sessionId);

  /// Approximate retained characters of every cached history snapshot.
  @visibleForTesting
  int get historySnapshotChars => _historySnapshotChars;

  /// Inserts one history into the cache exactly as a read would, so the cache's
  /// count and retained-text bounds are testable without a database round trip.
  @visibleForTesting
  void cacheHistoryForTesting(
    String sessionId,
    int historyRevision,
    List<Message> messages,
  ) => _cacheHistory(sessionId, historyRevision, messages);

  void saveInFlightSnapshot(String sessionId, Map<String, dynamic> snapshot) {
    _inFlightStreams.remove(sessionId);
    _inFlightSnapshots[sessionId] = snapshot;
  }

  /// Appends one streamed delta to the session's in-memory in-flight
  /// projection, starting a new projection whenever the run, turn, model step,
  /// or stream type changes.
  ///
  /// The projection keeps the whole partial answer so a reconnecting Client can
  /// restore it, but the text lives in a growable buffer that is materialized
  /// only when [getInFlightSnapshot] reads it. Rebuilding the accumulated
  /// string on every delta would copy the entire prefix per token.
  ///
  /// [seq] is the run-owned `stream_seq` of this delta. It is recorded so the
  /// projection can state which deltas its text already contains; it is
  /// projection metadata only and never becomes durable state.
  void appendInFlightDelta({
    required String sessionId,
    required String runId,
    required String? turnId,
    required String? modelStepId,
    required String type,
    required String delta,
    int? seq,
  }) {
    final existing = _inFlightStreams[sessionId];
    if (existing != null &&
        existing.matches(
          type: type,
          runId: runId,
          turnId: turnId,
          modelStepId: modelStepId,
        )) {
      existing.append(delta, seq: seq);
      return;
    }
    // A snapshot written whole by a caller is the seed for this stream only
    // when it names the same run identity; otherwise it is superseded.
    final seeded = _inFlightSnapshots.remove(sessionId);
    final seedContent = seeded != null &&
        seeded['type'] == type &&
            seeded['run_id'] == runId &&
            seeded['turn_id'] == turnId &&
            seeded['model_step_id'] == modelStepId &&
            seeded['content'] is String
        ? seeded['content'] as String
        : '';
    _inFlightStreams[sessionId] = _InFlightStream(
      sessionId: sessionId,
      type: type,
      runId: runId,
      turnId: turnId,
      modelStepId: modelStepId,
      seed: seedContent,
    )..append(delta, seq: seq);
  }

  Map<String, dynamic>? getInFlightSnapshot(String sessionId) {
    final stream = _inFlightStreams[sessionId];
    if (stream != null) {
      return stream.toSnapshot();
    }
    return _inFlightSnapshots[sessionId];
  }

  /// Whether the session has an in-memory in-flight projection, without
  /// materializing its accumulated text.
  bool hasInFlightSnapshot(String sessionId) =>
      _inFlightStreams.containsKey(sessionId) ||
      _inFlightSnapshots.containsKey(sessionId);

  /// Run id of the session's in-memory in-flight projection, without
  /// materializing its accumulated text.
  String? inFlightRunId(String sessionId) =>
      _inFlightStreams[sessionId]?.runId ??
      _inFlightSnapshots[sessionId]?['run_id']?.toString();

  void clearInFlightSnapshot(String sessionId) {
    _inFlightStreams.remove(sessionId);
    _inFlightSnapshots.remove(sessionId);
  }

  factory SessionManager() {
    _instance ??= SessionManager._internal();
    return _instance!;
  }

  SessionManager._internal() {
    // Share the single AgentStateDatabase connection with
    // ProviderInstanceRepository so state.db is never opened twice. Falls back
    // to a standalone SessionDB when DI is not initialized (isolated tests).
    if (getIt.isRegistered<AgentStateDatabase>()) {
      _db = SessionDB.fromState(
        getIt<AgentStateDatabase>(),
        attachmentStore: _registeredAttachmentStore,
        toolResultMediaStore: _registeredToolResultMediaStore,
      );
    } else {
      _db = SessionDB();
    }
  }

  static AttachmentStore? _registeredAttachmentStore() =>
      getIt.isRegistered<AttachmentStore>() ? getIt<AttachmentStore>() : null;

  static ToolResultMediaStore? _registeredToolResultMediaStore() =>
      getIt.isRegistered<ToolResultMediaStore>()
      ? getIt<ToolResultMediaStore>()
      : null;

  @visibleForTesting
  static void resetForTesting() {
    _instance?._db.dispose();
    _instance = null;
  }

  SessionState createSession(
    String model, {
    String? providerId,
    String? thinkingMode,
  }) {
    final sessionId = const Uuid().v4();

    var resolvedProviderId = providerId;
    if (resolvedProviderId == null || resolvedProviderId.isEmpty) {
      if (getIt.isRegistered<Config>()) {
        resolvedProviderId = getIt<Config>().activeProvider;
      }
    }

    final session = SessionState(
      sessionId: sessionId,
      model: model,
      providerId: resolvedProviderId,
      thinkingMode: thinkingMode,
      titleStatus: SessionTitleStatus.pending,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    _db.saveSession(session);
    return session;
  }

  /// Reads session metadata without querying or decoding history rows.
  SessionState? getSessionRecord(String sessionId) {
    return _db.getSessionRecord(sessionId);
  }

  /// The session title, read from the single session row.
  ///
  /// This is the only title lookup a display-only caller needs. It must never
  /// route through [getSession]: that read decodes the whole message history
  /// and inserts or evicts an entry of the bounded history snapshot cache, so
  /// asking for a title would perturb the cache the conversation read depends
  /// on.
  String? getSessionTitle(String sessionId) {
    return _db.getSessionRecord(sessionId)?.title;
  }

  SessionState? getSession(
    String sessionId, {
    void Function(SessionHistoryReadInfo info)? onHistoryRead,
    String? traceStage,
  }) {
    final trace = traceStage == null ? null : TurnStageTrace.current;
    final watch = trace?.begin();
    final reportsRead = onHistoryRead != null || trace != null;
    void recordRead(SessionHistoryReadInfo info) {
      onHistoryRead?.call(info);
      if (trace != null && traceStage != null) {
        trace.stage(
          traceStage,
          watch: watch,
          fields: {
            'cache': info.cacheHit
                ? TurnStageToken.hit
                : TurnStageToken.miss,
            'rows': info.rows,
            'chars': info.chars,
          },
        );
        if (traceStage == 'reload_history') {
          trace.notePreparationPart('reload', watch?.finish());
        }
      }
    }
    final record = _db.getSessionRecord(sessionId);
    if (record == null) {
      _historySnapshots.remove(sessionId);
      if (reportsRead) {
        recordRead(
          const SessionHistoryReadInfo(cacheHit: false, rows: 0, chars: 0),
        );
      }
      return null;
    }
    final cached = _historySnapshots.remove(sessionId);
    if (cached != null && cached.historyRevision == record.historyRevision) {
      _historySnapshots[sessionId] = cached;
      if (reportsRead) {
        recordRead(
          SessionHistoryReadInfo(
            cacheHit: true,
            rows: cached.messages.length,
            chars: cached.retainedChars,
          ),
        );
      }
      return _withMessages(record, cached.messages);
    }
    final messages = _db.getMessages(sessionId);
    _cacheHistory(sessionId, record.historyRevision, messages);
    if (reportsRead) {
      recordRead(
        SessionHistoryReadInfo(
          cacheHit: false,
          rows: messages.length,
          chars: _historySnapshots[sessionId]?.retainedChars ?? 0,
        ),
      );
    }
    return _withMessages(record, messages);
  }

  List<SessionState> getAllSessions() {
    return _db.getAllSessions();
  }

  SessionQueryResult getSessions(SessionQueryRequest query) {
    return _db.getSessions(query);
  }

  SessionSearchResult searchSessions(SessionSearchRequest request) {
    return _db.searchSessions(request);
  }

  void updateSessionTitle(String sessionId, String title) {
    _db.updateSessionTitle(sessionId, title);
  }

  bool updateSessionTitleIfCurrent(
    String sessionId, {
    required String? expectedTitle,
    required String title,
  }) {
    return _db.finalizePendingSessionTitle(
      sessionId,
      expectedTitle: expectedTitle,
      title: title,
    );
  }

  List<SessionState> getPendingTitleSessions() {
    return _db.getPendingTitleSessions();
  }

  void deleteSession(String sessionId) {
    if (getIt.isRegistered<CronScheduler>()) {
      getIt<CronScheduler>().pauseForDeletedSession(sessionId);
    }
    final attachments = _registeredAttachmentStore();
    if (attachments != null) {
      attachments.deleteSessionSync(sessionId);
    } else {
      _db.deleteSession(sessionId);
    }
    _releaseDurableToolMedia(sessionId);
    _historySnapshots.remove(sessionId);
  }

  /// Releases only the durable media this conversation owns. A surviving fork
  /// keeps its own copied bytes, so nothing another message references is lost.
  void _releaseDurableToolMedia(String sessionId) {
    if (getIt.isRegistered<ToolResultMediaStore>()) {
      getIt<ToolResultMediaStore>().deleteSessionSync(sessionId);
    }
  }

  void updateSessionModel(String sessionId, String model) {
    updateSessionModeling(sessionId, model: model);
  }

  /// Plan 30: updates the persisted provider instance id for a session (used
  /// by `session.runtime_continue_with_provider`). The model is preserved.
  void updateSessionProviderId(String sessionId, String providerInstanceId) {
    updateSessionModeling(sessionId, providerId: providerInstanceId);
  }

  /// Updates the persisted provider/model/thinking-mode for a session. Any
  /// field left null is preserved (partial update). These are the last values
  /// the user used in this session, restored when the session is reopened.
  void updateSessionModeling(
    String sessionId, {
    String? providerId,
    String? model,
    String? thinkingMode,
    bool clearThinkingMode = false,
  }) {
    final session = _db.getSessionRecord(sessionId);
    if (session != null) {
      final updatedSession = SessionState(
        sessionId: session.sessionId,
        model: model ?? session.model,
        providerId: providerId ?? session.providerId,
        thinkingMode: clearThinkingMode
            ? null
            : (thinkingMode ?? session.thinkingMode),
        title: session.title,
        titleStatus: session.titleStatus,
        workspaceId: session.workspaceId,
        createdAt: session.createdAt,
        updatedAt: DateTime.now(),
        lastUserMessageAt: session.lastUserMessageAt,
        routeRevision: session.routeRevision,
        routeUpdatedAt: session.routeUpdatedAt,
        historyRevision: session.historyRevision,
        messages: session.messages,
      );
      _db.saveSession(updatedSession);
    }
  }

  /// Drops the cached history snapshot for [sessionId] after another owner
  /// committed rows in its own transaction.
  void invalidateHistorySnapshot(String sessionId) {
    _historySnapshots.remove(sessionId);
  }

  void saveSessionHistory(String sessionId, List<Message> messages) {
    commitHistory(sessionId, messages, null);
  }

  /// Commits history and the deletion of an answered request's checkpoint in
  /// one transaction, so a tool result can never commit while its answered
  /// checkpoint survives to be resumed again.
  void commitHistory(
    String sessionId,
    List<Message> messages,
    String? checkpointToolCallId,
  ) {
    final session = _db.getSessionRecord(sessionId);
    if (session != null) {
      final updatedSession = SessionState(
        sessionId: session.sessionId,
        model: session.model,
        providerId: session.providerId,
        thinkingMode: session.thinkingMode,
        title: session.title,
        titleStatus: session.titleStatus,
        workspaceId: session.workspaceId,
        createdAt: session.createdAt,
        updatedAt: DateTime.now(),
        lastUserMessageAt: session.lastUserMessageAt,
        routeRevision: session.routeRevision,
        routeUpdatedAt: session.routeUpdatedAt,
        historyRevision: session.historyRevision,
        messages: messages,
      );
      if (checkpointToolCallId == null) {
        // Keep the ordinary history save at its two-write lock scope; only a
        // tool result that must retire its answered checkpoint needs one
        // aggregate transaction.
        _db.saveSession(updatedSession);
        _db.replaceMessages(sessionId, messages);
      } else {
        _db.state.transaction((transaction) {
          _db.saveSession(updatedSession);
          _db.replaceMessagesInTransaction(sessionId, messages, transaction);
          _db.deleteAnsweredSuspendedCheckpointByToolCallId(
            checkpointToolCallId,
          );
        });
      }
      final persisted = _db.getMessages(sessionId);
      final revision = _db.getSessionRecord(sessionId)?.historyRevision;
      if (revision == null) {
        _historySnapshots.remove(sessionId);
      } else {
        _cacheHistory(sessionId, revision, persisted);
      }
      // A model step that committed its assistant row has no answer in flight:
      // retire the memory-only projection so a late Stop never stores the text
      // it already committed.
      if (messages.isNotEmpty && messages.last.role == MessageRole.assistant) {
        clearInFlightSnapshot(sessionId);
      }
    }
  }

  RootUserMessageCommit appendRootUserMessage(
    String sessionId,
    Message message,
  ) {
    final commit = _db.appendRootUserMessage(sessionId, message);
    final cached = _historySnapshots.remove(sessionId);
    if (commit.inserted &&
        cached != null &&
        cached.historyRevision + 1 == commit.historyRevision) {
      _cacheHistory(sessionId, commit.historyRevision, [
        ...cached.messages,
        commit.message,
      ]);
    } else if (!commit.inserted &&
        cached != null &&
        cached.historyRevision == commit.historyRevision) {
      _cacheHistory(sessionId, cached.historyRevision, cached.messages);
    }
    return commit;
  }

  List<Message> saveSessionHistoryInTransaction(
    String sessionId,
    List<Message> messages,
    AgentStateTransaction transaction,
  ) {
    _historySnapshots.remove(sessionId);
    return _db.replaceMessagesInTransaction(sessionId, messages, transaction);
  }

  SoftRewindAdmissionCommit? commitSoftRewindAdmission({
    required String sessionId,
    required int expectedHistoryRevision,
    required String targetMessageId,
    required String targetTurnId,
    required String targetRequestId,
    required Message replacement,
  }) {
    return _db.commitSoftRewindAdmission(
      sessionId: sessionId,
      expectedHistoryRevision: expectedHistoryRevision,
      targetMessageId: targetMessageId,
      targetTurnId: targetTurnId,
      targetRequestId: targetRequestId,
      replacement: replacement,
    );
  }

  SessionForkCommit commitFork({
    required String sourceSessionId,
    required String requestId,
    required String targetMessageId,
    required String targetTurnId,
  }) {
    return _db.commitFork(
      sourceSessionId: sourceSessionId,
      requestId: requestId,
      targetMessageId: targetMessageId,
      targetTurnId: targetTurnId,
    );
  }

  void recordCanonicalUserMessageAccepted(
    String sessionId,
    DateTime receivedAt,
  ) {
    _db.updateSessionLastUserMessageAt(sessionId, receivedAt);
  }

  List<Message> getMessages(
    String sessionId, {
    bool includeSuperseded = false,
  }) {
    return _db.getMessages(sessionId, includeSuperseded: includeSuperseded);
  }

  List<PersistedMessage> getPersistedMessages(String sessionId) {
    return _db.getPersistedMessages(sessionId);
  }

  /// Whole-session projected history counts without reading a history page.
  SessionHistorySummary summarizeHistory(String sessionId) =>
      _db.messageRepository.summarizeProjectedHistory(sessionId);

  /// Whole-session status history projection: summary plus latest visible
  /// compaction operation.
  SessionHistoryStatusProjection projectStatusHistory(
    String sessionId,
    Iterable<CompactionOperationRecord> compactionOperations,
  ) => _db.messageRepository.projectStatusHistory(
    sessionId,
    compactionOperations,
  );

  SessionHistoryPage getPersistedMessagePage(
    String sessionId, {
    int limit = defaultSessionHistoryPageSize,
    String? cursor,
    int? anchorRowId,
  }) {
    return _db.getPersistedMessagePage(
      sessionId,
      limit: limit,
      cursor: cursor,
      anchorRowId: anchorRowId,
    );
  }

  String? latestActiveMessageId(String sessionId) =>
      _db.latestActiveMessageId(sessionId);

  int? activeRowIdForMessageId(String sessionId, String messageId) =>
      _db.activeRowIdForMessageId(sessionId, messageId);

  Message? latestActiveDurableMessage({
    required String sessionId,
    required MessageRole role,
    String? requestId,
    String? runId,
  }) => _db.latestActiveDurableMessage(
    sessionId: sessionId,
    role: role,
    requestId: requestId,
    runId: runId,
  );

  String? latestActiveTurnId(String sessionId) =>
      _db.latestActiveTurnId(sessionId);

  int? legacyRouteNoticeAnchorRowId(
    String sessionId,
    String requestId,
    DateTime at,
  ) => _db.legacyRouteNoticeAnchorRowId(sessionId, requestId, at);

  int? lastActiveForkCopiedRowId(String sessionId) =>
      _db.lastActiveForkCopiedRowId(sessionId);

  /// Persists last-turn metrics (usage, model, context_tokens, etc.) alongside
  /// the session so they are returned with thread history.
  void saveSessionMetadata(String sessionId, Map<String, dynamic> metadata) {
    _db.saveSessionMetadata(sessionId, metadata);
  }

  Map<String, dynamic>? getSessionMetadata(String sessionId) {
    return _db.getSessionMetadata(sessionId);
  }

  void saveSuspendedCheckpoint(SuspendedCheckpoint checkpoint) {
    _db.saveSuspendedCheckpoint(checkpoint);
  }

  SuspendedCheckpoint? getSuspendedCheckpointByRequestId(String requestId) {
    return _db.getSuspendedCheckpointByRequestId(requestId);
  }

  /// Whether a request is still waiting for its answer in the session.
  bool isRequestOpen(String sessionId, String requestId) {
    return _db.suspendedCheckpoints.isRequestOpen(sessionId, requestId);
  }

  List<SuspendedCheckpoint> listSuspendedCheckpoints({String? status}) {
    return _db.listSuspendedCheckpoints(status: status);
  }

  void updateSuspendedCheckpointStatus({
    required String requestId,
    required String status,
  }) {
    _db.updateSuspendedCheckpointStatus(requestId: requestId, status: status);
  }

  bool claimSuspendedCheckpointDecision({
    required String requestId,
    required String status,
    Map<String, dynamic>? resolvedDecision,
  }) {
    return _db.claimSuspendedCheckpointDecision(
      requestId: requestId,
      status: status,
      resolvedDecision: resolvedDecision,
    );
  }

  void updateSuspendedCheckpointResolvedDecision({
    required String requestId,
    required Map<String, dynamic> resolvedDecision,
  }) {
    _db.updateSuspendedCheckpointResolvedDecision(
      requestId: requestId,
      resolvedDecision: resolvedDecision,
    );
  }

  void deleteSuspendedCheckpointByRequestId(String requestId) {
    _db.deleteSuspendedCheckpointByRequestId(requestId);
  }

  bool deleteUnresolvedSuspendedCheckpointByRequestId(String requestId) {
    return _db.deleteUnresolvedSuspendedCheckpointByRequestId(requestId);
  }

  void deleteSuspendedCheckpointByToolCallId(String toolCallId) {
    _db.deleteSuspendedCheckpointByToolCallId(toolCallId);
  }

  void deleteAnsweredSuspendedCheckpointByToolCallId(String toolCallId) {
    _db.deleteAnsweredSuspendedCheckpointByToolCallId(toolCallId);
  }

  SessionState _withMessages(SessionState record, List<Message> messages) {
    return SessionState.fromMap(
      record.toMap(),
      messages.toList(growable: false),
    );
  }

  void _cacheHistory(
    String sessionId,
    int historyRevision,
    List<Message> messages,
  ) {
    final previous = _historySnapshots.remove(sessionId);
    if (previous != null) {
      _historySnapshotChars -= previous.retainedChars;
    }
    final snapshot = _SessionHistorySnapshot(
      historyRevision: historyRevision,
      messages: List<Message>.unmodifiable(messages),
    );
    _historySnapshots[sessionId] = snapshot;
    _historySnapshotChars += snapshot.retainedChars;
    // The cache is bounded by retained text as well as by session count: one
    // long session's history can be tens of megabytes, so a count-only bound
    // would let eight of them pin hundreds of megabytes for the life of the
    // daemon. Evicting a snapshot only costs a re-read from state.db.
    while (_historySnapshots.length > _maxHistorySnapshots ||
        (_historySnapshotChars > _maxHistorySnapshotChars &&
            _historySnapshots.length > 1)) {
      final evicted = _historySnapshots.remove(_historySnapshots.keys.first);
      if (evicted == null) break;
      _historySnapshotChars -= evicted.retainedChars;
    }
  }
}

/// The in-memory in-flight projection of one streaming model step.
///
/// The accumulated text is kept in a growable buffer and materialized only when
/// a reader asks for the snapshot, so appending a delta is amortized O(1)
/// instead of a full copy of the answer so far.
class _InFlightStream {
  _InFlightStream({
    required this.sessionId,
    required this.type,
    required this.runId,
    required this.turnId,
    required this.modelStepId,
    required String seed,
  }) : _buffer = StringBuffer(seed);

  final String sessionId;
  final String type;
  final String runId;
  final String? turnId;
  final String? modelStepId;
  final StringBuffer _buffer;
  String? _materialized;
  int _materializedLength = -1;
  int? _lastSeq;
  DateTime _updatedAt = DateTime.now();

  bool matches({
    required String type,
    required String runId,
    required String? turnId,
    required String? modelStepId,
  }) =>
      this.type == type &&
      this.runId == runId &&
      this.turnId == turnId &&
      this.modelStepId == modelStepId;

  void append(String delta, {int? seq}) {
    if (delta.isEmpty) return;
    _buffer.write(delta);
    if (seq != null) _lastSeq = seq;
    _updatedAt = DateTime.now();
  }

  Map<String, dynamic> toSnapshot() {
    final length = _buffer.length;
    if (_materialized == null || _materializedLength != length) {
      _materialized = _buffer.toString();
      _materializedLength = length;
    }
    final timestamp = _updatedAt.millisecondsSinceEpoch;
    return {
      'type': type,
      'status': 'running',
      'session_id': sessionId,
      'run_id': runId,
      'turn_id': ?turnId,
      'model_step_id': modelStepId,
      'content': _materialized!,
      'timestamp': timestamp,
      'updated_at': timestamp,
      // A whole-text projection, not a delta: a consumer adopts it as
      // authoritative and reads [stream_seq] as the watermark its text covers.
      'snapshot': true,
      'stream_seq': ?_lastSeq,
    };
  }
}

class _SessionHistorySnapshot {
  final int historyRevision;
  final List<Message> messages;

  /// Dominant retained size of this snapshot: the message text it pins.
  ///
  /// Tool results and answers are message content, so this is the term that
  /// grows with a long session; tool-call arguments and metadata are small in
  /// comparison and are deliberately not walked here.
  final int retainedChars;

  _SessionHistorySnapshot({
    required this.historyRevision,
    required this.messages,
  }) : retainedChars = _retainedCharsOf(messages);

  static int _retainedCharsOf(List<Message> messages) {
    var total = 0;
    for (final message in messages) {
      total += message.content?.length ?? 0;
    }
    return total;
  }
}
