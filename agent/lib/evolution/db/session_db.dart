import '../../core/models/message.dart';
import '../attachments/attachment_store.dart';
import '../compaction/model_context_projection.dart';
import '../media/tool_result_media_store.dart';
import '../models/session_history_page.dart';
import '../models/session_query.dart';
import '../models/session_search.dart';
import '../models/session_state.dart';
import '../models/suspended_checkpoint.dart';
import 'agent_state_database.dart';
import 'scheduled_task_repository.dart';
import 'scheduled_task_run_repository.dart';
import 'session_fork_commit_repository.dart';
import 'session_message_repository.dart';
import 'session_repository.dart';
import 'suspended_checkpoint_repository.dart';

export 'scheduled_task_repository.dart';
export 'scheduled_task_run_repository.dart';
export 'session_fork_commit_repository.dart';
export 'session_message_repository.dart';
export 'session_repository.dart';
export 'suspended_checkpoint_repository.dart';

/// Facade for session storage, message persistence, scheduled tasks, and
/// suspended checkpoints.
///
/// Delegates all operations to cohesive repository owners:
/// - [SessionRepository]: session lifecycle, metadata, titles, and workspaces.
/// - [SessionMessageRepository]: message append/read, history projection, tool results.
/// - [ScheduledTaskRepository]: scheduled task persistence.
/// - [ScheduledTaskRunRepository]: per-run history of a schedule.
/// - [SuspendedCheckpointRepository]: suspended checkpoints and work-item state.
/// - [SessionForkCommitRepository]: fork, soft-rewind, and root-user commit records.
class SessionDB {
  final AgentStateDatabase? _disposeOwnedState;

  /// The shared connection every repository of this facade uses. Aggregate
  /// owners compose cross-table transactions on it.
  final AgentStateDatabase state;

  final SessionRepository _sessionRepository;
  final SessionMessageRepository _messageRepository;
  final ScheduledTaskRepository _scheduledTaskRepository;
  final ScheduledTaskRunRepository _scheduledTaskRunRepository;
  final SuspendedCheckpointRepository _suspendedCheckpointRepository;
  final SessionForkCommitRepository _forkCommitRepository;

  SessionDB() : this._owned(AgentStateDatabase());

  SessionDB._owned(AgentStateDatabase state) : this._create(state, state);

  /// Shares a single [AgentStateDatabase] connection without taking
  /// ownership. The caller disposes [state]; this [SessionDB] will not close
  /// it. Used by the DI production path so `SessionDB` and
  /// `ProviderInstanceRepository` share one `state.db` connection.
  SessionDB.fromState(
    AgentStateDatabase state, {
    AttachmentStore? Function()? attachmentStore,
    ToolResultMediaStore? Function()? toolResultMediaStore,
  }) : this._create(
         state,
         null,
         attachmentStore: attachmentStore,
         toolResultMediaStore: toolResultMediaStore,
       );

  SessionDB._create(
    AgentStateDatabase state,
    AgentStateDatabase? disposeOwnedState, {
    AttachmentStore? Function()? attachmentStore,
    ToolResultMediaStore? Function()? toolResultMediaStore,
  }) : this._wire(
         state,
         disposeOwnedState,
         SessionMessageRepository(state),
         attachmentStore: attachmentStore,
         toolResultMediaStore: toolResultMediaStore,
       );

  SessionDB._wire(
    AgentStateDatabase state,
    AgentStateDatabase? disposeOwnedState,
    SessionMessageRepository messages, {
    AttachmentStore? Function()? attachmentStore,
    ToolResultMediaStore? Function()? toolResultMediaStore,
  }) : this._wireWithSessions(
         state,
         disposeOwnedState,
         messages,
         SessionRepository(state, messages),
         attachmentStore: attachmentStore,
         toolResultMediaStore: toolResultMediaStore,
       );

  SessionDB._wireWithSessions(
    AgentStateDatabase state,
    AgentStateDatabase? disposeOwnedState,
    SessionMessageRepository messages,
    SessionRepository sessions, {
    AttachmentStore? Function()? attachmentStore,
    ToolResultMediaStore? Function()? toolResultMediaStore,
  }) : this._internal(
         state: state,
         disposeOwnedState: disposeOwnedState,
         sessionRepository: sessions,
         messageRepository: messages,
         scheduledTaskRepository: ScheduledTaskRepository(state),
         scheduledTaskRunRepository: ScheduledTaskRunRepository(state),
         suspendedCheckpointRepository: SuspendedCheckpointRepository(state),
         forkCommitRepository: SessionForkCommitRepository(
           state: state,
           sessions: sessions,
           messages: messages,
           attachmentStore: attachmentStore,
           toolResultMediaStore: toolResultMediaStore,
         ),
       );

  SessionDB._internal({
    required this.state,
    required AgentStateDatabase? disposeOwnedState,
    required SessionRepository sessionRepository,
    required SessionMessageRepository messageRepository,
    required ScheduledTaskRepository scheduledTaskRepository,
    required ScheduledTaskRunRepository scheduledTaskRunRepository,
    required SuspendedCheckpointRepository suspendedCheckpointRepository,
    required SessionForkCommitRepository forkCommitRepository,
  })  : _disposeOwnedState = disposeOwnedState,
        _sessionRepository = sessionRepository,
        _messageRepository = messageRepository,
        _scheduledTaskRepository = scheduledTaskRepository,
        _scheduledTaskRunRepository = scheduledTaskRunRepository,
        _suspendedCheckpointRepository = suspendedCheckpointRepository,
        _forkCommitRepository = forkCommitRepository;

  SessionRepository get sessionRepository => _sessionRepository;
  SessionMessageRepository get messageRepository => _messageRepository;
  ScheduledTaskRepository get scheduledTaskRepository =>
      _scheduledTaskRepository;
  ScheduledTaskRunRepository get scheduledTaskRunRepository =>
      _scheduledTaskRunRepository;
  SuspendedCheckpointRepository get suspendedCheckpointRepository =>
      _suspendedCheckpointRepository;
  SessionForkCommitRepository get forkCommitRepository =>
      _forkCommitRepository;

  SessionRepository get sessions => _sessionRepository;
  SessionMessageRepository get messages => _messageRepository;
  ScheduledTaskRepository get scheduledTasks => _scheduledTaskRepository;
  ScheduledTaskRunRepository get scheduledTaskRuns =>
      _scheduledTaskRunRepository;
  SuspendedCheckpointRepository get suspendedCheckpoints =>
      _suspendedCheckpointRepository;
  SessionForkCommitRepository get forkCommits => _forkCommitRepository;

  void dispose() {
    _disposeOwnedState?.dispose();
  }

  void saveWorkspace({
    required String path,
    required String source,
    String? updatedAt,
  }) => _sessionRepository.saveWorkspace(
    path: path,
    source: source,
    updatedAt: updatedAt,
  );

  Map<String, dynamic> createOrGetWorkspace({
    String? id,
    String? displayName,
    required String path,
    required String source,
    String? updatedAt,
  }) => _sessionRepository.createOrGetWorkspace(
    id: id,
    displayName: displayName,
    path: path,
    source: source,
    updatedAt: updatedAt,
  );

  List<Map<String, dynamic>> getStoredWorkspaces() =>
      _sessionRepository.getStoredWorkspaces();

  Map<String, dynamic>? getWorkspaceById(String id) =>
      _sessionRepository.getWorkspaceById(id);

  Map<String, dynamic>? getWorkspaceByPath(String path) =>
      _sessionRepository.getWorkspaceByPath(path);

  Map<String, dynamic>? renameWorkspace(String id, String displayName) =>
      _sessionRepository.renameWorkspace(id, displayName);

  Map<String, dynamic>? relocateWorkspace(String id, String path) =>
      _sessionRepository.relocateWorkspace(id, path);

  bool removeWorkspace(String id) => _sessionRepository.removeWorkspace(id);

  void saveSession(SessionState session) =>
      _sessionRepository.saveSession(session);

  void updateSessionLastUserMessageAt(String sessionId, DateTime timestamp) =>
      _sessionRepository.updateSessionLastUserMessageAt(sessionId, timestamp);

  SessionQueryResult getSessions(SessionQueryRequest query) =>
      _sessionRepository.getSessions(query);

  SessionSearchResult searchSessions(SessionSearchRequest request) =>
      _sessionRepository.searchSessions(request);

  /// Daemon-readiness hook: begins the projection build now, without waiting for
  /// the first search. Off the readiness path and off the request pump.
  bool startSearchPrewarmBeforeNeed() =>
      _sessionRepository.startSearchPrewarmBeforeNeed();

  SessionState? getSessionRecord(String sessionId) =>
      _sessionRepository.getSessionRecord(sessionId);

  SessionState? getSession(String sessionId) =>
      _sessionRepository.getSession(sessionId);

  List<SessionState> getAllSessions() => _sessionRepository.getAllSessions();

  void updateSessionTitle(String sessionId, String title) =>
      _sessionRepository.updateSessionTitle(sessionId, title);

  bool updateSessionTitleIfCurrent(
    String sessionId, {
    required String? expectedTitle,
    required String title,
  }) => _sessionRepository.updateSessionTitleIfCurrent(
    sessionId,
    expectedTitle: expectedTitle,
    title: title,
  );

  bool finalizePendingSessionTitle(
    String sessionId, {
    required String? expectedTitle,
    required String title,
  }) => _sessionRepository.finalizePendingSessionTitle(
    sessionId,
    expectedTitle: expectedTitle,
    title: title,
  );

  List<SessionState> getPendingTitleSessions() =>
      _sessionRepository.getPendingTitleSessions();

  void deleteSession(String sessionId) =>
      _sessionRepository.deleteSession(sessionId);

  void saveSessionMetadata(String sessionId, Map<String, dynamic> metadata) =>
      _sessionRepository.saveSessionMetadata(sessionId, metadata);

  Map<String, dynamic>? getSessionMetadata(String sessionId) =>
      _sessionRepository.getSessionMetadata(sessionId);

  RootUserMessageCommit appendRootUserMessage(
    String sessionId,
    Message message,
  ) => _forkCommitRepository.appendRootUserMessage(sessionId, message);

  void replaceMessages(String sessionId, List<Message> messages) =>
      _messageRepository.replaceMessages(sessionId, messages);

  List<Message> replaceMessagesInTransaction(
    String sessionId,
    List<Message> messages,
    AgentStateTransaction transaction,
  ) => _messageRepository.replaceMessagesInTransaction(
    sessionId,
    messages,
    transaction,
  );

  SoftRewindAdmissionCommit? commitSoftRewindAdmission({
    required String sessionId,
    required int expectedHistoryRevision,
    required String targetMessageId,
    required String targetTurnId,
    required String targetRequestId,
    required Message replacement,
  }) => _forkCommitRepository.commitSoftRewindAdmission(
    sessionId: sessionId,
    expectedHistoryRevision: expectedHistoryRevision,
    targetMessageId: targetMessageId,
    targetTurnId: targetTurnId,
    targetRequestId: targetRequestId,
    replacement: replacement,
  );

  List<Message> getMessages(
    String sessionId, {
    bool includeSuperseded = false,
  }) => _messageRepository.getMessages(
    sessionId,
    includeSuperseded: includeSuperseded,
  );

  List<PersistedMessage> getPersistedMessages(
    String sessionId, {
    bool includeSuperseded = false,
  }) => _messageRepository.getPersistedMessages(
    sessionId,
    includeSuperseded: includeSuperseded,
  );

  SessionHistoryPage getPersistedMessagePage(
    String sessionId, {
    int limit = defaultSessionHistoryPageSize,
    String? cursor,
    int? anchorRowId,
    int maxPersistedBytes = defaultSessionHistoryPageBytes,
  }) => _messageRepository.getPersistedMessagePage(
    sessionId,
    limit: limit,
    cursor: cursor,
    anchorRowId: anchorRowId,
    maxPersistedBytes: maxPersistedBytes,
  );

  String? latestActiveMessageId(String sessionId) =>
      _messageRepository.latestActiveMessageId(sessionId);

  int? activeRowIdForMessageId(String sessionId, String messageId) =>
      _messageRepository.activeRowIdForMessageId(sessionId, messageId);

  Message? latestActiveDurableMessage({
    required String sessionId,
    required MessageRole role,
    String? requestId,
    String? runId,
  }) => _messageRepository.latestActiveDurableMessage(
    sessionId: sessionId,
    role: role,
    requestId: requestId,
    runId: runId,
  );

  String? latestActiveTurnId(String sessionId) =>
      _messageRepository.latestActiveTurnId(sessionId);

  int? legacyRouteNoticeAnchorRowId(
    String sessionId,
    String requestId,
    DateTime at,
  ) => _messageRepository.legacyRouteNoticeAnchorRowId(
    sessionId,
    requestId,
    at,
  );

  int? lastActiveForkCopiedRowId(String sessionId) =>
      _messageRepository.lastActiveForkCopiedRowId(sessionId);

  OriginatingToolCallContext? findOriginatingToolCall(
    String sessionId, {
    required String toolCallId,
    String? turnId,
  }) => _messageRepository.findOriginatingToolCall(
    sessionId,
    toolCallId: toolCallId,
    turnId: turnId,
  );

  Map<String, Message> activeMessagesByMessageIds(
    String sessionId,
    Iterable<String> messageIds,
  ) => _messageRepository.activeMessagesByMessageIds(sessionId, messageIds);

  void saveScheduledTask(
    String id,
    String task,
    DateTime nextRunAt,
    String sessionId, {
    String kind = 'once',
    int? intervalMinutes,
    String? atTime,
    String? weekdays,
    int? monthDay,
    String zone = 'local',
    DateTime? updatedAt,
    DateTime? lastRunAt,
    String? lastStatus,
    bool enabled = true,
    String? name,
    String ownerKind = 'model',
    String conversationMode = 'continuous',
    String? runSessionId,
    String? workspaceId,
    String? providerInstanceId,
    String? model,
  }) => _scheduledTaskRepository.saveScheduledTask(
    id,
    task,
    nextRunAt,
    sessionId,
    kind: kind,
    intervalMinutes: intervalMinutes,
    atTime: atTime,
    weekdays: weekdays,
    monthDay: monthDay,
    zone: zone,
    updatedAt: updatedAt,
    lastRunAt: lastRunAt,
    lastStatus: lastStatus,
    enabled: enabled,
    name: name,
    ownerKind: ownerKind,
    conversationMode: conversationMode,
    runSessionId: runSessionId,
    workspaceId: workspaceId,
    providerInstanceId: providerInstanceId,
    model: model,
  );

  Map<String, dynamic>? getScheduledTask(String id) =>
      _scheduledTaskRepository.getScheduledTask(id);

  bool updateScheduleSettings(
    String id, {
    Object? name = ScheduledTaskRepository.unset,
    Object? conversationMode = ScheduledTaskRepository.unset,
    Object? runSessionId = ScheduledTaskRepository.unset,
    Object? workspaceId = ScheduledTaskRepository.unset,
    Object? providerInstanceId = ScheduledTaskRepository.unset,
    Object? model = ScheduledTaskRepository.unset,
  }) => _scheduledTaskRepository.updateScheduleSettings(
    id,
    name: name,
    conversationMode: conversationMode,
    runSessionId: runSessionId,
    workspaceId: workspaceId,
    providerInstanceId: providerInstanceId,
    model: model,
  );

  List<Map<String, dynamic>> getAllScheduledTasks() =>
      _scheduledTaskRepository.getAllScheduledTasks();

  void deleteScheduledTask(String id) =>
      _scheduledTaskRepository.deleteScheduledTask(id);

  void saveSuspendedCheckpoint(SuspendedCheckpoint checkpoint) =>
      _suspendedCheckpointRepository.saveSuspendedCheckpoint(checkpoint);

  SuspendedCheckpoint? getSuspendedCheckpointByRequestId(String requestId) =>
      _suspendedCheckpointRepository.getSuspendedCheckpointByRequestId(
        requestId,
      );

  List<SuspendedCheckpoint> listSuspendedCheckpoints({String? status}) =>
      _suspendedCheckpointRepository.listSuspendedCheckpoints(status: status);

  void updateSuspendedCheckpointStatus({
    required String requestId,
    required String status,
  }) => _suspendedCheckpointRepository.updateSuspendedCheckpointStatus(
    requestId: requestId,
    status: status,
  );

  bool claimSuspendedCheckpointDecision({
    required String requestId,
    required String status,
    Map<String, dynamic>? resolvedDecision,
  }) => _suspendedCheckpointRepository.claimSuspendedCheckpointDecision(
    requestId: requestId,
    status: status,
    resolvedDecision: resolvedDecision,
  );

  void updateSuspendedCheckpointResolvedDecision({
    required String requestId,
    required Map<String, dynamic> resolvedDecision,
  }) => _suspendedCheckpointRepository.updateResolvedDecision(
    requestId: requestId,
    resolvedDecision: resolvedDecision,
  );

  bool deleteUnresolvedSuspendedCheckpointByRequestId(String requestId) =>
      _suspendedCheckpointRepository
          .deleteUnresolvedSuspendedCheckpointByRequestId(requestId);

  void deleteSuspendedCheckpointByRequestId(String requestId) =>
      _suspendedCheckpointRepository.deleteSuspendedCheckpointByRequestId(
        requestId,
      );

  void deleteSuspendedCheckpointByToolCallId(String toolCallId) =>
      _suspendedCheckpointRepository.deleteSuspendedCheckpointByToolCallId(
        toolCallId,
      );

  void deleteAnsweredSuspendedCheckpointByToolCallId(String toolCallId) =>
      _suspendedCheckpointRepository
          .deleteAnsweredSuspendedCheckpointByToolCallId(toolCallId);

  SessionForkCommit commitFork({
    required String sourceSessionId,
    required String requestId,
    required String targetMessageId,
    required String targetTurnId,
  }) => _forkCommitRepository.commitFork(
    sourceSessionId: sourceSessionId,
    requestId: requestId,
    targetMessageId: targetMessageId,
    targetTurnId: targetTurnId,
  );
}
