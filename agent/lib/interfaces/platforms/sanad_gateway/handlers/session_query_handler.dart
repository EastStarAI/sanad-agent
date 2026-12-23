import 'package:logging/logging.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/provider_usage/provider_usage_service.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_route_preference_store.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_route_session_sync.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_selection_errors.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_selection_resolver.dart';
import 'package:sanad_agent/evolution/models/session_query.dart';
import 'package:sanad_agent/evolution/models/session_search.dart';
import 'package:sanad_agent/evolution/models/session_history_page.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_route_mutation_coordinator.dart';
import 'package:sanad_agent/evolution/db/runtime/session_route_transition_repository.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/compaction/model_context_projection.dart';
import 'package:sanad_agent/evolution/models/session_route_transition.dart';
import 'package:sanad_agent/evolution/models/compaction_operation_record.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/evolution/search/session_search_executor.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/interfaces/session_payload_builder.dart';

import '../sanad_protocol_bridge.dart';
import 'session_history/history_row_placement.dart';
import 'session_history/session_history_projector.dart';
import 'support/session_notification_preference.dart';
import 'support/session_provider_usage_projection.dart';
import 'support/session_runtime_projection.dart';

/// Handles session-level queries and lightweight mutations from the Sanad
/// protocol: session history, session list, title updates, deletion, and
/// model preference updates.
///
/// Optional dependencies (`orchestrator`, `runtimeRecovery`) are passed
/// explicitly by the [SanadProtocolBridge] rather than resolved via the service
/// locator, so the handler stays decoupled from other runtime owners.
class SessionQueryHandler {
  final SessionManager _sessionManager;
  final SanadProtocolBridge _bridge;
  final void Function(CanonicalEvent event)? _broadcastFamilyEvent;
  final SessionRunOrchestrator? _orchestrator;
  final RuntimeRecoveryService? _runtimeRecovery;
  final PersistedRuntimeStateRepository? _persistedState;
  final SessionRouteMutationCoordinator? _routeCoordinator;
  final SessionRouteTransitionRepository? _routeTransitions;
  final ThinkingSelectionResolver? _thinkingSelectionResolver;
  final ThinkingRouteSessionSync? _thinkingRouteSessionSync;
  final CompactionBoundaryRepository? _compactionBoundaries;
  final PlatformRuntimeBridge? _runtimeBridge;
  final SessionHistoryProjector _historyProjector;
  final SessionSearchExecutor? _searchExecutor;
  final ProviderUsageService? _usageService;
  final SessionRuntimeProjection _runtimeProjection;
  final NotificationDispatcher? _notifications;

  static final Logger _logger = Logger('SessionQueryHandler');

  SessionQueryHandler({
    required SessionManager sessionManager,
    required SanadProtocolBridge bridge,
    void Function(CanonicalEvent event)? broadcastFamilyEvent,
    SessionRunOrchestrator? orchestrator,
    RuntimeRecoveryService? runtimeRecovery,
    PersistedRuntimeStateRepository? persistedState,
    SessionRouteMutationCoordinator? routeCoordinator,
    SessionRouteTransitionRepository? routeTransitions,
    ThinkingSelectionResolver? thinkingSelectionResolver,
    ThinkingRoutePreferenceStore? thinkingPreferenceStore,
    ThinkingRouteSessionSync? thinkingRouteSessionSync,
    CompactionBoundaryRepository? compactionBoundaries,
    SessionSearchExecutor? searchExecutor,
    PlatformRuntimeBridge? runtimeBridge,
    ProviderUsageService? usageService,
    NotificationDispatcher? notifications,
  }) : _sessionManager = sessionManager,
       _bridge = bridge,
       _broadcastFamilyEvent = broadcastFamilyEvent,
       _orchestrator = orchestrator,
       _runtimeRecovery = runtimeRecovery,
       _persistedState = persistedState,
       _routeCoordinator = routeCoordinator,
       _routeTransitions = routeTransitions,
       _thinkingSelectionResolver = thinkingSelectionResolver,
       _thinkingRouteSessionSync = thinkingRouteSessionSync,
       _compactionBoundaries = compactionBoundaries,
       _searchExecutor = searchExecutor,
       _runtimeBridge = runtimeBridge,
       _usageService = usageService,
       _notifications = notifications,
       _runtimeProjection = SessionRuntimeProjection(
         sessionManager: sessionManager,
         orchestrator: orchestrator,
         runtimeRecovery: runtimeRecovery,
         persistedState: persistedState,
         thinkingSelectionResolver: thinkingSelectionResolver,
         thinkingPreferenceStore: thinkingPreferenceStore,
         runtimeBridge: runtimeBridge,
       ),
       _historyProjector = SessionHistoryProjector(
         toolCallOriginLookup: sessionManager.db.findOriginatingToolCall,
         backgroundBlocksLookup: persistedState == null
             ? null
             : (sessionId) => {
                 for (final task in persistedState.backgroundTasks
                     .findTasksForSession(sessionId))
                   task.toolCallId: task.toEventBlock(),
               },
       );

  Map<String, dynamic> buildHistoryEnvelope(CanonicalEvent event) {
    try {
      return _buildHistoryEnvelope(event);
    } on SessionHistoryCursorFormatException catch (error) {
      return _buildHistoryErrorEnvelope(event, 'invalid_cursor', error.message);
    } on SessionHistoryCursorStaleException catch (error) {
      return _buildHistoryErrorEnvelope(event, 'stale_cursor', error.reason);
    } on SessionHistoryAnchorNotFoundException {
      return _buildHistoryErrorEnvelope(
        event,
        'anchor_not_found',
        'The requested history anchor is unavailable.',
      );
    } on RangeError catch (error) {
      return _buildHistoryErrorEnvelope(
        event,
        'invalid_limit',
        error.message.toString(),
      );
    } on FormatException catch (error) {
      return _buildHistoryErrorEnvelope(
        event,
        'invalid_request',
        error.message.toString(),
      );
    }
  }

  /// History envelope with optional explicit CLI usage enrichment.
  ///
  /// The plain [buildHistoryEnvelope] path performs zero provider I/O. Only a
  /// request carrying `include_usage: true` on its runtime-state (tail) page
  /// resolves the session's authoritative provider route and attaches the
  /// daemon's allowlisted `provider_usage` projection. A missing session, a
  /// non-tail page, or an error envelope is returned unchanged.
  Future<Map<String, dynamic>> buildHistoryEnvelopeAsync(
    CanonicalEvent event,
  ) async {
    final envelope = buildHistoryEnvelope(event);
    if (event.payload['include_usage'] != true) return envelope;
    final payload = envelope['payload'];
    if (payload is! Map) return envelope;
    // Only the tail page carries the session payload/runtime state; paginated
    // older/newer pages never trigger a provider read.
    if (!payload.containsKey('execution_snapshot')) return envelope;
    final sessionId = event.sessionId ?? payload['session_id']?.toString();
    if (sessionId == null || sessionId.trim().isEmpty) return envelope;
    if (_sessionManager.getSessionRecord(sessionId.trim()) == null) {
      return envelope;
    }
    final usage = await projectSessionProviderUsage(
      usageService: _usageService,
      sessionPayload: Map<String, dynamic>.from(payload),
    );
    if (usage == null) return envelope;
    return {
      ...envelope,
      'payload': {...Map<String, dynamic>.from(payload), 'provider_usage': usage},
    };
  }

  Map<String, dynamic> _buildHistoryErrorEnvelope(
    CanonicalEvent event,
    String code,
    String message,
  ) {
    final sessionId =
        event.sessionId ?? event.payload['session_id']?.toString();
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.sessionHistory,
        sessionId: sessionId,
        payload: {
          'request_id': event.payload['request_id'],
          'session_id': ?sessionId,
          'error': {'code': code, 'message': message},
        },
      ),
    );
  }

  /// Answers `session.stream_state` from the in-memory in-flight projection
  /// only.
  ///
  /// This owner deliberately projects nothing durable: no history page, no row
  /// mapping, no cursor. A consumer uses it to adopt authoritative text for one
  /// running assistant stream after losing or misordering deltas, so the answer
  /// is either that one snapshot or an explicit `absent` — never a rebuilt
  /// history and never an inferred partial row.
  Map<String, dynamic> buildStreamStateEnvelope(CanonicalEvent event) {
    final sessionId = event.payload['session_id']?.toString().trim() ?? '';
    if (sessionId.isEmpty) {
      return _buildStreamStateErrorEnvelope(
        event,
        'invalid_request',
        'session_id is required',
      );
    }
    if (_sessionManager.getSession(sessionId) == null) {
      return _buildStreamStateAbsentEnvelope(
        event,
        sessionId,
        'unknown_session',
      );
    }
    final snapshot = _sessionManager.getInFlightSnapshot(sessionId);
    if (snapshot == null) {
      return _buildStreamStateAbsentEnvelope(event, sessionId, 'idle');
    }
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.sessionStreamStateResult,
        sessionId: sessionId,
        payload: {
          'request_id': event.payload['request_id'],
          'session_id': sessionId,
          'state': 'streaming',
          'stream': snapshot,
        },
      ),
    );
  }

  Map<String, dynamic> _buildStreamStateAbsentEnvelope(
    CanonicalEvent event,
    String sessionId,
    String reason,
  ) {
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.sessionStreamStateResult,
        sessionId: sessionId,
        payload: {
          'request_id': event.payload['request_id'],
          'session_id': sessionId,
          'state': 'absent',
          'reason': reason,
        },
      ),
    );
  }

  Map<String, dynamic> _buildStreamStateErrorEnvelope(
    CanonicalEvent event,
    String code,
    String message,
  ) {
    final sessionId = event.payload['session_id']?.toString().trim();
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.sessionStreamStateResult,
        sessionId: sessionId == null || sessionId.isEmpty ? null : sessionId,
        payload: {
          'request_id': event.payload['request_id'],
          'error': {'code': code, 'message': message},
        },
      ),
    );
  }

  Map<String, dynamic> _buildHistoryEnvelope(CanonicalEvent event) {
    final sessionId = event.sessionId ?? 'default';
    // History envelope needs only the session record (metadata, fork marker,
    // revision); the page read below supplies the message rows.
    final session = _sessionManager.getSessionRecord(sessionId);
    final sessionMetadata = _sessionManager.getSessionMetadata(sessionId);
    final pendingPermissionRequest =
        _runtimeProjection.pendingPermissionRequest(sessionId);
    final request = SessionHistoryRequest.fromPayload(event.payload);
    final cursor = request.cursor;
    final cursorDirection = cursor == null
        ? null
        : SessionHistoryCursor.decode(cursor).direction;
    final anchorRowId = request.anchorRowIdForSession(sessionId);
    final page = session == null
        ? const SessionHistoryPage(
            messages: <PersistedMessage>[],
            hasMore: false,
            nextCursor: null,
            historyRevision: 0,
          )
        : _sessionManager.getPersistedMessagePage(
            sessionId,
            limit: request.limit,
            cursor: cursor,
            anchorRowId: anchorRowId,
          );
    final persistedMessages = page.messages;
    final pageKind = anchorRowId != null
        ? 'anchor'
        : cursor == null
        ? 'tail'
        : cursorDirection == SessionHistoryCursorDirection.newer
        ? 'newer'
        : 'older';
    final includesRuntimeState = cursor == null;
    final isTailPage = pageKind == 'tail';
    final requestId = event.payload['request_id'] as String?;
    final baseTime =
        session?.createdAt ??
        DateTime.now().subtract(Duration(seconds: persistedMessages.length));

    final projection = _historyProjector.project(
      sessionId: sessionId,
      persistedMessages: persistedMessages,
      followingMessage: page.followingMessage,
      baseTime: baseTime,
      sessionMetadata: sessionMetadata,
      activeContinuation:
          _persistedState
              ?.findActiveWorkItem(sessionId)
              ?.continuationMetadata ??
          const {},
    );
    final historyMessages = projection.messages;
    final latestContextUsage = projection.latestContextUsage;
    final includePersistedContext =
        event.payload['include_persisted_context'] == true;
    final persistedContextUsage = includePersistedContext && session != null
        ? persistedContextUsageFor(sessionMetadata)
        : null;

    final placement = HistoryPagePlacement(
      persistedMessages: persistedMessages,
      historyMessages: historyMessages,
      historyStartByMessageRowId: projection.historyStartByMessageRowId,
      isTailPage: isTailPage,
    );
    placement.insertCompactionLifecycleRows(
      _compactionBoundaries?.listLifecycleForSession(sessionId) ??
          const <CompactionOperationRecord>[],
    );

    if (session != null &&
        session.forkSequence > 0 &&
        session.forkedFromMessageId != null &&
        session.forkedFromTurnId != null) {
      placement.insertForkMarker(
        session,
        copiedPrefixEndRowId: _sessionManager.lastActiveForkCopiedRowId(
          sessionId,
        ),
      );
    }

    // Only automatic failover is rendered live (the Client turns
    // `session_preferences_updated` into a timeline tile for that source
    // alone), so history projects the same set for parity.
    for (final transition
        in _routeTransitions?.findForSession(sessionId) ??
            const <SessionRouteTransition>[]) {
      if (transition.source != SessionRouteSource.autoFailover) continue;
      placement.insertRouteTransitionNotice(
        transition,
        anchorRowId: _routeNoticeAnchorRowId(sessionId, transition),
      );
    }

    final inFlight = _sessionManager.getInFlightSnapshot(sessionId);
    final queuedEvents = _orchestrator?.getQueuedEvents(sessionId) ?? const [];
    final runtimeNotice = _runtimeProjection.runtimeNotice(sessionId);
    final pendingSteers =
        _persistedState?.pendingInputs
            .findForSession(sessionId)
            .map((record) => record.toPayload())
            .toList() ??
        const <Map<String, dynamic>>[];
    final stopRecovery = _persistedState?.pendingInputs
        .findUnacknowledgedForSession(sessionId);

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.sessionHistory,
        sessionId: sessionId,
        payload: {
          'request_id': requestId,
          'session_id': sessionId,
          'page_kind': pageKind,
          'has_more': page.hasMore,
          if (page.nextCursor != null) 'next_cursor': page.nextCursor,
          'has_newer': page.hasNewer,
          if (page.nextNewerCursor != null)
            'next_newer_cursor': page.nextNewerCursor,
          'history_revision': page.historyRevision,
          'displayed_history_generation': page.displayedHistoryGeneration,
          'messages': historyMessages,
          if (includesRuntimeState) ...{
            'execution_snapshot': _runtimeProjection
                .executionSnapshot(sessionId)
                .toPayload(),
            if (session != null)
              ..._runtimeProjection.sessionPayloadFor(
                session: session,
                sessionMetadata: sessionMetadata,
                metadataOverrides: includePersistedContext
                    ? {'context_usage': ?persistedContextUsage}
                    : {'context_usage': ?latestContextUsage},
              ),
            // Plain history keeps its existing enriched projection. An explicit
            // `include_persisted_context` caller (CLI `session show`) receives
            // the persisted metadata reading and its source marker instead of
            // a row-derived value, so a history-row fallback can never be
            // reported as the last persisted reading.
            if (includePersistedContext) ...{
              'context_usage': ?persistedContextUsage,
              if (persistedContextUsage != null)
                'context_usage_source': persistedContextUsageSource,
            } else ...{
              'context_usage': ?latestContextUsage,
            },
            'queued_messages': queuedEvents
                .map(
                  (e) => {
                    'sender': 'user',
                    'type': 'user_message',
                    'content': e.message.content ?? '',
                    'session_id': sessionId,
                    'metadata': {
                      'queued': true,
                      'request_id': _queuedRequestIdFor(e),
                    },
                  },
                )
                .toList(),
            'pending_steers': pendingSteers,
            if (stopRecovery != null)
              'stop_draft_recovery': stopRecovery.toPayload(),
            ...?runtimeNotice == null
                ? null
                : {'runtime_notice': runtimeNotice},
            'pending_permission_request': pendingPermissionRequest,
            'pending_permission_request_ids': _runtimeProjection
                .pendingPermissionRequestIds(sessionId),
            'in_flight': inFlight,
          },
        },
      ),
    );
  }

  /// Resolves the durable row an automatic-failover notice follows: its
  /// explicit `anchor_message_id`, else its request turn's newest tool result
  /// finished by then (else the turn's root user row).
  int? _routeNoticeAnchorRowId(
    String sessionId,
    SessionRouteTransition transition,
  ) {
    final anchorMessageId = transition.anchorMessageId;
    final anchorRowId = anchorMessageId == null
        ? null
        : _sessionManager.activeRowIdForMessageId(sessionId, anchorMessageId);
    if (anchorRowId != null) return anchorRowId;
    final requestId = transition.requestId;
    if (requestId == null || requestId.isEmpty) return null;
    return _sessionManager.legacyRouteNoticeAnchorRowId(
      sessionId,
      requestId,
      transition.createdAt,
    );
  }

  Map<String, dynamic> buildThreadsEnvelope(CanonicalEvent event) {
    final requestId = event.payload['request_id'];
    try {
      final query = SessionQueryRequest.fromMap(event.payload);
      final result = _sessionManager.getSessions(query);

      final pendingSessionIds = <String>{
        ..._sessionManager
            .listSuspendedCheckpoints(status: 'awaiting_permission')
            .map((checkpoint) => checkpoint.sessionId),
        ...?_runtimeBridge?.pendingPermissionSessionIds,
      };
      final executionSnapshots = _persistedState?.executionSnapshots
          .findSnapshots(result.sessions.map((session) => session.sessionId));

      final serializedSessions = result.sessions.map((session) {
        final runtimeNotice = _runtimeRecovery?.activeNotice(session.sessionId);
        final payload = _runtimeProjection.sessionPayloadFor(
          session: session,
          sessionMetadata: _sessionManager.getSessionMetadata(
            session.sessionId,
          ),
          metadataOverrides: {
            'has_pending_permission_request': pendingSessionIds.contains(
              session.sessionId,
            ),
            'has_runtime_recovery_notice': runtimeNotice != null,
            if (runtimeNotice != null)
              'runtime_recovery_status': runtimeNotice.status.name,
          },
        );
        payload['execution_snapshot'] =
            (executionSnapshots?[session.sessionId] ??
                    SessionExecutionSnapshot.virtualIdle(session.sessionId))
                .toPayload();
        return payload;
      }).toList();

      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.sessionsList,
          payload: {
            'request_id': requestId,
            'sessions': serializedSessions,
            'next_cursor': result.nextCursor,
            'has_more': result.hasMore,
          },
        ),
      );
    } on ArgumentError catch (e) {
      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: 'error',
          payload: {
            'request_id': requestId,
            'message': 'Failed to query sessions: ${e.toString()}',
            'code': 'INVALID_QUERY_PARAMETERS',
          },
        ),
      );
    } catch (e) {
      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: 'error',
          payload: {
            'request_id': requestId,
            'message': 'Failed to query sessions.',
            'code': 'SESSION_QUERY_FAILED',
          },
        ),
      );
    }
  }

  /// Answers one `search_sessions` command.
  ///
  /// The search itself runs through the injected executor, which keeps a long
  /// statement off the canonical event pump. A superseded request (one the user
  /// already replaced) is answered with a typed, counted event and no results;
  /// it is never retried and never becomes a user-visible failure.
  Future<Map<String, dynamic>> buildSearchEnvelopeAsync(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'];
    final SessionSearchRequest request;
    try {
      request = SessionSearchRequest.fromMap(event.payload);
    } on ArgumentError catch (error) {
      return _buildSearchErrorEnvelope(
        requestId,
        'invalid_search_request',
        error.message?.toString() ?? 'Invalid search request.',
      );
    }
    final stopwatch = Stopwatch()..start();
    final executor = _searchExecutor;
    try {
      final result = executor == null
          ? _sessionManager.searchSessions(request)
          : await executor.search(request);
      final hits = result.hits.map((hit) {
        return {
          'session': buildSessionPayload(
            session: hit.session,
            sessionMetadata: _sessionManager.getSessionMetadata(
              hit.session.sessionId,
            ),
          ),
          'match_kind': hit.matchKind.wireValue,
          'snippet': hit.snippet,
          'anchor_event_id': hit.anchorEventId,
        };
      }).toList();
      _logSearchOutcome(
        durationMs: stopwatch.elapsedMilliseconds,
        hits: hits.length,
        limit: request.limit,
        hasCursor: request.cursor != null,
        outcome: 'ok',
        arm: result.arm,
        pendingSessions: result.pendingSessions,
      );
      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.sessionSearchResults,
          payload: {
            'request_id': requestId,
            'results': hits,
            'next_cursor': result.nextCursor,
            'has_more': result.hasMore,
          },
        ),
      );
    } on SearchSupersededException {
      _logSearchOutcome(
        durationMs: stopwatch.elapsedMilliseconds,
        hits: 0,
        limit: request.limit,
        hasCursor: request.cursor != null,
        outcome: 'superseded',
      );
      return _buildSearchErrorEnvelope(
        requestId,
        'search_superseded',
        'Search superseded by a newer request.',
      );
    } on SearchFailedException {
      _logSearchOutcome(
        durationMs: stopwatch.elapsedMilliseconds,
        hits: 0,
        limit: request.limit,
        hasCursor: request.cursor != null,
        outcome: 'failed',
      );
      return _buildSearchErrorEnvelope(
        requestId,
        'session_search_failed',
        'Conversation search failed.',
      );
    } catch (_) {
      _logSearchOutcome(
        durationMs: stopwatch.elapsedMilliseconds,
        hits: 0,
        limit: request.limit,
        hasCursor: request.cursor != null,
        outcome: 'failed',
      );
      return _buildSearchErrorEnvelope(
        requestId,
        'session_search_failed',
        'Conversation search failed.',
      );
    }
  }

  /// One lifecycle line per search: duration, counts, and the arm that served
  /// it. It never carries the query text, a title, a snippet, or an id.
  void _logSearchOutcome({
    required int durationMs,
    required int hits,
    required int limit,
    required bool hasCursor,
    required String outcome,
    SessionSearchArm arm = SessionSearchArm.none,
    int pendingSessions = 0,
  }) {
    _logger.info(
      'session_search duration_ms=$durationMs hits=$hits limit=$limit '
      'cursor=${hasCursor ? 1 : 0} outcome=$outcome arm=${arm.name} '
      'pending_sessions=$pendingSessions',
    );
  }

  Map<String, dynamic> _buildSearchErrorEnvelope(
    Object? requestId,
    String code,
    String message,
  ) {
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.sessionSearchResults,
        payload: {
          'request_id': requestId,
          'results': const <Object>[],
          'has_more': false,
          'error': {'code': code, 'message': message},
        },
      ),
    );
  }

  /// Projection keys a `session_updated` always restates from the stored row:
  /// the session's targeting and the permission pair the Agent enforces.
  static const List<String> _sessionUpdateAuthorityKeys = <String>[
    'workspace_id',
    'workspace_name',
    'workspace_path',
    'workspace_trust_state',
    'permission_mode',
    'metadata',
  ];

  /// Builds a `session_updated` projection: what the command changed, plus the
  /// authority the Agent enforces.
  ///
  /// [partial] carries only the fields the command itself changed (a title, a
  /// route, a permission choice). The targeting and the permission pair
  /// (`metadata.allow_all_tools` and `metadata.permission_mode`) are read from the
  /// stored row and metadata at build time, so no `session_updated` can describe
  /// an older authority than the durable one. A client that applies any session
  /// event therefore converges on the stored mode instead of keeping a stale copy
  /// that makes the next picker choice look like a no-op.
  Map<String, dynamic>? _sessionUpdatedEnvelope(
    String sessionId, {
    required String? requestId,
    Map<String, dynamic> partial = const <String, dynamic>{},
  }) {
    final session = _sessionManager.getSession(sessionId);
    if (session == null) return null;
    final projection = _runtimeProjection.sessionPayloadFor(
      session: session,
      sessionMetadata: _sessionManager.getSessionMetadata(sessionId),
    );
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.sessionUpdated,
        sessionId: sessionId,
        payload: {
          'request_id': requestId,
          'session_id': sessionId,
          ...partial,
          // Last, so a command can never restate an authority it did not read.
          for (final key in _sessionUpdateAuthorityKeys)
            if (projection.containsKey(key)) key: projection[key],
        },
      ),
    );
  }

  Map<String, dynamic>? buildUpdateSessionTitleEnvelope(CanonicalEvent event) {
    final sessionId = event.sessionId;
    final title = event.payload['title'] as String?;
    final requestId = event.payload['request_id'] as String?;

    if (sessionId == null || title == null) {
      return null;
    }

    _sessionManager.updateSessionTitle(sessionId, title);

    return _sessionUpdatedEnvelope(
      sessionId,
      requestId: requestId,
      partial: {'title': title},
    );
  }

  /// Applies an explicit session-level permission choice.
  ///
  /// A session started with `sanad run --allow-all-tools` carries its authority
  /// in its own metadata, so a workspace policy change alone can never switch it
  /// off. This command writes the session's own override and republishes the
  /// complete projection, so every Client renders the mode the Agent will
  /// actually enforce instead of a display-only downgrade.
  Map<String, dynamic>? buildSetSessionPermissionModeEnvelope(
    CanonicalEvent event,
  ) {
    final sessionId = event.sessionId;
    final requestId = event.payload['request_id'] as String?;
    final requestedMode = (event.payload['permission_mode'] as String?)?.trim();
    final permissionMode = WorkspacePermissionMode.tryParse(requestedMode);
    if (sessionId == null || permissionMode == null) {
      return null;
    }
    final session = _sessionManager.getSession(sessionId);
    if (session == null) {
      return null;
    }
    final fullAccess = permissionMode == WorkspacePermissionMode.fullAccess;
    final authority = CommandAuthority.fromStamped(
      event.payload[CommandAuthority.payloadKey],
    );
    if (fullAccess && !authority.isOwner) {
      // Granting full access is owner-only; a downgrade is always allowed.
      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: 'error',
          sessionId: sessionId,
          payload: {
            'request_id': requestId,
            'code': 'permission_denied',
            'message': 'Only the device owner may grant full access.',
          },
        ),
      );
    }

    final metadata = Map<String, dynamic>.from(
      _sessionManager.getSessionMetadata(sessionId) ?? const <String, dynamic>{},
    );
    metadata['allow_all_tools'] = fullAccess;
    metadata['permission_mode'] = fullAccess ? 'full_access' : 'default_mode';
    _sessionManager.saveSessionMetadata(sessionId, metadata);

    return _sessionUpdatedEnvelope(sessionId, requestId: requestId);
  }

  /// Deletes a session and announces the deletion to the client family.
  ///
  /// A deletion is not a detail of the requesting transport: a session removed
  /// by the CLI, by another device, or by any other client must disappear from
  /// every connected client, so the family announcement is published beside
  /// the requester's own correlated acknowledgement instead of relying on
  /// origin delivery.
  Map<String, dynamic>? buildDeleteSessionEnvelope(CanonicalEvent event) {
    final sessionId = event.sessionId;
    final requestId = event.payload['request_id'] as String?;

    if (sessionId == null) {
      return null;
    }

    _sessionManager.deleteSession(sessionId);
    _broadcastFamilyEvent?.call(
      CanonicalEvent(
        type: CanonicalEventTypes.sessionDeleted,
        sessionId: sessionId,
        payload: {'session_id': sessionId},
      ),
    );

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.sessionDeleted,
        sessionId: sessionId,
        payload: {'request_id': requestId, 'session_id': sessionId},
      ),
    );
  }

  bool _routeOffersThinkingSelection({
    required String providerInstanceId,
    required String modelId,
    required String selectionId,
  }) {
    final resolver = _thinkingSelectionResolver;
    if (resolver == null) return false;
    try {
      resolver.resolve(
        providerInstanceId: providerInstanceId,
        modelId: modelId,
        selectionId: selectionId,
      );
      return true;
    } on ThinkingSelectionException {
      return false;
    }
  }

  Map<String, dynamic>? buildSessionPreferencesEnvelope(CanonicalEvent event) {
    final sessionId = event.sessionId;
    final model = event.payload['model'] as String?;
    final requestedProvider =
        (event.payload['provider_instance_id'] ?? event.payload['provider_id'])
            as String?;
    final thinkingMode = event.payload['thinking_mode'] as String?;
    final hasThinkingModeKey = event.payload.containsKey('thinking_mode');
    final notificationsEnabled = event.payload['notifications_enabled'];
    final requestId = event.payload['request_id'] as String?;

    if (sessionId == null) {
      return null;
    }
    if (model == null &&
        !hasThinkingModeKey &&
        requestedProvider == null &&
        notificationsEnabled is! bool) {
      return null;
    }

    final session = _sessionManager.getSession(sessionId);
    if (session == null) {
      return null;
    }

    if (notificationsEnabled is bool) {
      applySessionNotificationPreference(
        sessionManager: _sessionManager,
        notifications: _notifications,
        sessionId: sessionId,
        enabled: notificationsEnabled,
      );
    }

    String? effectiveThinkingMode;
    if (hasThinkingModeKey) {
      final normalizedThinking = thinkingMode?.trim();
      final clearThinking =
          normalizedThinking == null || normalizedThinking.isEmpty;
      effectiveThinkingMode = clearThinking ? null : normalizedThinking;
      // The choice applies to the route this request leaves the session on.
      final routeProvider = (requestedProvider ?? session.providerId)?.trim();
      final routeModel = (model ?? session.model).trim();
      final sync = _thinkingRouteSessionSync;
      final hasRoute =
          routeProvider != null &&
          routeProvider.isNotEmpty &&
          routeModel.isNotEmpty;
      if (sync != null &&
          hasRoute &&
          (clearThinking ||
              _routeOffersThinkingSelection(
                providerInstanceId: routeProvider,
                modelId: routeModel,
                selectionId: effectiveThinkingMode!,
              ))) {
        // Explicit client sets and clears are route-scoped: record them in the
        // route preference store so neither the next turn nor a later route
        // round trip restores an older stored choice for this route.
        effectiveThinkingMode = sync
            .revalidateAndApplySession(
              sessionId: sessionId,
              providerInstanceId: routeProvider,
              modelId: routeModel,
              selectionId: effectiveThinkingMode,
              restorePreserved: false,
            )
            .selectionId;
      } else {
        // No route-scoped sync, or an option the route does not offer: keep the
        // row-only write so turn admission validates and corrects it as before.
        _sessionManager.updateSessionModeling(
          sessionId,
          thinkingMode: effectiveThinkingMode,
          clearThinkingMode: clearThinking,
        );
      }
    }

    final coordinator = _routeCoordinator;
    final provider = requestedProvider ?? session.providerId;
    if (model != null &&
        coordinator != null &&
        provider != null &&
        provider.isNotEmpty) {
      final route = coordinator.mutate(
        sessionId: sessionId,
        providerInstanceId: provider,
        model: model,
        source: SessionRouteSource.user,
        reason: 'preferences_updated',
        requestId: requestId,
      );
      if (route.changed && route.eventId != null) {
        return _bridge.buildAgentEventEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.sessionPreferencesUpdated,
            sessionId: sessionId,
            payload: {
              ...route.toPayload(),
              if (hasThinkingModeKey) 'thinking_mode': effectiveThinkingMode,
            },
            eventId: route.eventId!,
            delivery: const DeliveryPolicy.platformFamily(
              PlatformFamily.sanadClient,
            ),
          ),
        );
      }
    } else {
      if (model != null) {
        _sessionManager.updateSessionModel(sessionId, model);
      }
      if (requestedProvider != null) {
        _sessionManager.updateSessionProviderId(sessionId, requestedProvider);
      }
    }

    return _sessionUpdatedEnvelope(
      sessionId,
      requestId: requestId,
      partial: {
        'model': ?model,
        'provider_id': ?requestedProvider,
        'provider_instance_id': ?requestedProvider,
        if (hasThinkingModeKey) 'thinking_mode': effectiveThinkingMode,
      },
    );
  }

  String? _queuedRequestIdFor(GatewayEvent event) {
    final turnRequestId = event.turnRequest?.requestId;
    if (turnRequestId != null && turnRequestId.isNotEmpty) {
      return turnRequestId;
    }
    final payload = event.metadata['payload'];
    if (payload is Map) {
      final requestId = payload['request_id']?.toString();
      if (requestId != null && requestId.isNotEmpty) {
        return requestId;
      }
    }
    return event.runId;
  }

}
