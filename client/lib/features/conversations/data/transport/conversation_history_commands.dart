import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:sanad_client/features/conversations/data/mappers/device_event_mapper.dart';
import 'package:sanad_client/features/conversations/data/transport/command_response_errors.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_command_gateway.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_request_id.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/history_hydration_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_record.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/stores/canonical_timeline_reconciler.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';

/// One authoritative history slice: the rows plus the pagination truth that
/// describes their older and newer edges, and the daemon's rewrite-only
/// generation for exactly those rows.
typedef _HistorySlice = ({
  List<CanonicalEvent> events,
  bool hasMore,
  String? nextCursor,
  bool hasNewer,
  String? nextNewerCursor,
  int? displayedHistoryGeneration,
});

/// Owns conversation history hydration for `ConversationCommands`: the
/// initial and anchored snapshot, the older and newer page loads, the opaque
/// cursors each direction coalesces on, and the generation that rejects a
/// snapshot or page a newer hydration request already superseded.
///
/// The façade keeps the public methods, so the request identity, payload
/// shape, merge order, and rejection behavior every caller relies on are
/// unchanged.
class ConversationHistoryCommands {
  /// Keeps the façade's log category so the history diagnostics stream is
  /// identical before and after the owner split.
  static final _logger = Logger('ConversationCommands');

  /// How many older pages a reconcile may request to bridge a page that slid
  /// past the retained tip. Bounded because each page is a real transport read;
  /// exceeding it resets instead of showing a hole.
  static const int _maxGapRepairPages = 4;

  /// Total authoritative reads one unproven window may spend proving itself:
  /// the anchored range read plus three forward pages.
  static const int _maxProvenancePages = 4;

  final ConversationCommandGateway _gateway;
  final DeviceConversationStore _conversationStore;
  final DeviceEventMapper _mapper;
  final void Function(String sessionId)? _onSessionHydrated;
  int _historyHydrationGeneration = 0;
  Future<List<CanonicalEvent>>? _olderHistoryLoad;
  String? _olderHistoryCursor;
  Future<List<CanonicalEvent>>? _newerHistoryLoad;
  String? _newerHistoryCursor;

  ConversationHistoryCommands({
    required ConversationCommandGateway gateway,
    required DeviceConversationStore conversationStore,
    required DeviceEventMapper mapper,
    void Function(String sessionId)? onSessionHydrated,
  }) : _gateway = gateway,
       _conversationStore = conversationStore,
       _mapper = mapper,
       _onSessionHydrated = onSessionHydrated;

  Future<List<CanonicalEvent>> loadSessionHistory(
    String sessionId, {
    String? anchorEventId,
    HistoryHydrationIntent intent = HistoryHydrationIntent.navigate,
    bool markConversationOpened = false,
  }) async {
    final generation = ++_historyHydrationGeneration;
    final reconcilingTail =
        intent == HistoryHydrationIntent.reconcileTail && anchorEventId == null;
    final restoredRetainedHistory = _conversationStore.activateSession(
      sessionId,
    );
    final retained = _captureHistorySlice();
    final retainedEvents = retained.events;
    final retainedHistoryIsComplete =
        !reconcilingTail &&
        restoredRetainedHistory &&
        retainedEvents.isNotEmpty &&
        !retained.hasMore &&
        !retained.hasNewer;
    final baselineEventsById = {
      for (final event in retainedEvents) event.id: event,
    };

    final pendingStateSeq = _conversationStore.pendingRequestSeq;
    final backgroundVersion = _conversationStore.backgroundTaskSummaries.version;
    final backgroundEpoch = _conversationStore.backgroundTaskSummaries.epoch;
    final requestId = generateConversationRequestId();
    final result = await _gateway.request(
      command: 'get_session_history',
      payload: {
        'request_id': requestId,
        'session_id': sessionId,
        'limit': 100,
        if (anchorEventId != null) 'anchor_event_id': anchorEventId,
        if (markConversationOpened &&
            intent == HistoryHydrationIntent.navigate)
          'conversation_opened': true,
      },
      requestId: requestId,
    );

    if (result != null) {
      if (generation != _historyHydrationGeneration || _conversationStore.currentSessionId != sessionId) {
        return List<CanonicalEvent>.from(_conversationStore.currentMessages);
      }

      final payload = Map<String, dynamic>.from(
        result['payload'] as Map? ?? {},
      );
      _throwHistoryError(result);
      final backgroundSummaries = _conversationStore.backgroundTaskSummaries;
      if (payload.containsKey('background_tasks') &&
          backgroundSummaries.epoch == backgroundEpoch &&
          backgroundSummaries.versionFor(sessionId) <= backgroundVersion) {
        _conversationStore.applyBackgroundTaskSummary(
          sessionId,
          payload['background_tasks'],
          notify: false,
        );
      }
      final messagesData = payload['messages'] as List? ?? [];
      final queuedMessagesData = payload['queued_messages'] as List? ?? [];
      final pendingSteersData = payload['pending_steers'] as List? ?? [];
      // The page is the freshest authority on the tasks it shows, so the card
      // reconciliation reads it instead of the retained timeline.
      final events = _mapper.mapHistory(messagesData);
      _conversationStore.hydrateSessionState(
        payload,
        sessionId: sessionId,
        source: ExecutionApplySource.reconciliation,
        pendingStateSeq: pendingStateSeq,
        pendingAuthorityEvents: events,
      );
      for (final raw in messagesData.whereType<Map>()) {
        final row = Map<String, dynamic>.from(raw);
        final type = row['type']?.toString();
        if (type != 'session_route_transition' && type != 'session_preferences_updated') {
          continue;
        }
        final metadata = Map<String, dynamic>.from(
          row['metadata'] as Map? ?? const {},
        );
        _conversationStore.applyRoutePayload({
          ...metadata,
          ...row,
          'session_id': row['session_id'] ?? metadata['session_id'] ?? sessionId,
        }, expectedSessionId: sessionId);
      }
      final queuedEvents = _mapper.mapHistory(queuedMessagesData);
      final inFlight = payload['in_flight'];

      if (inFlight is Map) {
        final snapshotEvent = _mapper.mapLiveEvent({
          'device_id': '',
          'event': inFlight['type'] ?? 'thought_stream',
          'payload': Map<String, dynamic>.from(
            inFlight.cast<String, dynamic>(),
          ),
        });
        if (snapshotEvent != null) {
          events.add(snapshotEvent);
        }
      }

      if (_conversationStore.currentSessionId != sessionId) {
        return events;
      }

      final page = (
        events: events,
        hasMore: payload['has_more'] == true,
        nextCursor: payload['next_cursor']?.toString(),
        hasNewer: payload['has_newer'] == true,
        nextNewerCursor: payload['next_newer_cursor']?.toString(),
        displayedHistoryGeneration: _displayedHistoryGenerationOf(payload),
      );
      final resolved = reconcilingTail
          ? await _reconcileRetainedTail(
              sessionId: sessionId,
              retained: retained,
              page: page,
              generation: generation,
            )
          : retainedHistoryIsComplete
          ? (
              events: _mergeRetainedHistoryWithHydration(
                retainedEvents,
                events,
              ),
              hasMore: false,
              nextCursor: null,
              hasNewer: false,
              nextNewerCursor: null,
              // A merged navigation window mixes two reads, so it carries no
              // single provenance.
              displayedHistoryGeneration: null,
            )
          : page;
      if (_hydrationIsStale(generation, sessionId)) {
        return List<CanonicalEvent>.from(_conversationStore.currentMessages);
      }
      // Tail reconciliation can await follow-up reads; a live completion may
      // merge into a visible row during them. Capture transient rows from the
      // live timeline now and gate them against the slice being installed.
      final transientEvents = _conversationStore.currentMessages
          .where((event) => _isTransientOverBaseline(event, baselineEventsById[event.id]))
          .toList(growable: false);
      _conversationStore.setHistory(
        resolved.events,
        hasMore: resolved.hasMore,
        nextCursor: resolved.nextCursor,
        hasNewer: resolved.hasNewer,
        nextNewerCursor: resolved.nextNewerCursor,
        displayedHistoryGeneration: resolved.displayedHistoryGeneration,
      );
      _conversationStore.setQueuedMessages(queuedEvents);
      final rawStopRecovery = payload['stop_draft_recovery'];
      final hasRuntimeState =
          payload.containsKey('execution_snapshot') ||
          payload.containsKey('pending_steers') ||
          payload.containsKey('queued_messages');
      String? authoritativeStopRequestId;
      var malformedStopRecovery = false;
      if (rawStopRecovery is Map) {
        try {
          final recovery = StopDraftRecovery.fromJson({
            ...Map<String, dynamic>.from(rawStopRecovery),
            'session_id': sessionId,
          });
          _conversationStore.applyStopRecovery(recovery);
          authoritativeStopRequestId = recovery.stopRequestId;
        } on FormatException {
          // The durable payload remains available for a later hydration retry.
          malformedStopRecovery = true;
        }
      }
      if (hasRuntimeState && !malformedStopRecovery) {
        _conversationStore.recordStopRecoveryHistory(
          sessionId,
          stopRequestId: authoritativeStopRequestId,
        );
      }
      for (final event in transientEvents) {
        if (_isAlreadyRepresentedInHistory(event, resolved.events)) {
          continue;
        }
        _conversationStore.apply(event);
      }
      _conversationStore.hydratePendingSteers(
        pendingSteersData.whereType<Map>().map(
          (row) => PendingSteerRecord.fromJson(Map<String, dynamic>.from(row)),
        ),
        sessionId: sessionId,
      );
      _onSessionHydrated?.call(sessionId);

      return List<CanonicalEvent>.from(_conversationStore.currentMessages);
    }

    _logger.severe(
      'History hydration failed phase=request session_id=$sessionId request_id=$requestId',
    );
    throw StateError('Session history request failed');
  }

  List<CanonicalEvent> _mergeRetainedHistoryWithHydration(
    List<CanonicalEvent> retained,
    List<CanonicalEvent> hydrated,
  ) => CanonicalTimelineReconciler.mergeAuthoritativeSlice(
    retained,
    hydrated,
  );

  _HistorySlice _captureHistorySlice() => (
    events: List<CanonicalEvent>.from(_conversationStore.currentMessages),
    hasMore: _conversationStore.historyHasMore,
    nextCursor: _conversationStore.historyNextCursor,
    hasNewer: _conversationStore.historyHasNewer,
    nextNewerCursor: _conversationStore.historyNextNewerCursor,
    displayedHistoryGeneration: _conversationStore.displayedHistoryGeneration,
  );

  /// The daemon's rewrite-only generation, or `null` when the peer does not
  /// publish it (an older Agent). Unknown always fails closed toward
  /// revalidation, never toward "merge anyway".
  int? _displayedHistoryGenerationOf(Map<String, dynamic> payload) {
    final raw = payload['displayed_history_generation'];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '');
  }

  bool _hydrationIsStale(int generation, String sessionId) =>
      generation != _historyHydrationGeneration ||
      _conversationStore.currentSessionId != sessionId;

  /// Decides what a resume/reconnect reconcile may keep.
  ///
  /// The generation is the only rewrite proof that separates an append from a
  /// rewrite, so it is compared strictly for equality and never interpreted:
  ///
  /// - equal generation, ordered overlap (or a bounded, fully repaired gap):
  ///   merge and keep the older edge;
  /// - different generation: a rewrite is proven, so every retained row is
  ///   unverifiable and the authoritative page replaces the window;
  /// - generation absent on either side: revalidate the retained window against
  ///   the daemon's own rows before keeping any of it;
  /// - a mid-slice window, an empty window, or a gap that cannot be repaired
  ///   inside the bound: adopt the authoritative page;
  /// - an inconclusive revalidation, or a response a newer hydration already
  ///   superseded: keep what the store shows and never clear for it.
  Future<_HistorySlice> _reconcileRetainedTail({
    required String sessionId,
    required _HistorySlice retained,
    required _HistorySlice page,
    required int generation,
  }) async {
    if (retained.events.isEmpty || page.events.isEmpty) return page;
    if (retained.hasNewer) return page;

    final repaired = await _repairTailGap(
      sessionId: sessionId,
      retained: retained,
      page: page,
      generation: generation,
    );
    if (_hydrationIsStale(generation, sessionId)) return _captureHistorySlice();

    final merged = _mergeProvenTail(retained: retained, page: repaired);
    if (merged == null) return page;

    final retainedGeneration = retained.displayedHistoryGeneration;
    final pageGeneration = repaired.displayedHistoryGeneration;
    if (retainedGeneration != null && pageGeneration != null) {
      return retainedGeneration == pageGeneration ? merged : page;
    }
    return _revalidateRetainedTail(
      sessionId: sessionId,
      retained: retained,
      page: repaired,
      generation: generation,
    );
  }

  /// Proves an unversioned retained window from the daemon's own rows.
  ///
  /// A retained window whose generation is unknown can never be upgraded by
  /// identity overlap alone: matching ids prove existence and order, not
  /// content. It is proven only by a bounded authoritative range read that
  /// starts at the oldest displayed row, every page of which reports the same
  /// generation as the reconcile page and which reaches far enough forward to
  /// cover every retained row the merge would keep. That range's rows become the
  /// displayed prefix, so the window carries no content the daemon did not just
  /// serve.
  ///
  /// Every unproven outcome — no generation on either side, no durable anchor, a
  /// refused or unanswered read, a different generation, insufficient coverage,
  /// a compaction row the window never saw, or a rewritten boundary row whose
  /// cursor fingerprint would no longer match — returns the coherent
  /// authoritative page instead of keeping unverified rows.
  Future<_HistorySlice> _revalidateRetainedTail({
    required String sessionId,
    required _HistorySlice retained,
    required _HistorySlice page,
    required int generation,
  }) async {
    final pageGeneration = page.displayedHistoryGeneration;
    final anchorEventId = retained.events.first.eventId;
    if (pageGeneration == null ||
        anchorEventId == null ||
        !anchorEventId.startsWith('history:')) {
      // Nothing the daemon served can prove these rows.
      return page;
    }
    final pageOverlap = CanonicalTimelineReconciler.proveOrderedOverlap(
      retained.events,
      page.events,
    );
    if (pageOverlap == null) return page;
    final mergeBoundary = pageOverlap.lastRetainedIndex;

    var rangeRows = const <CanonicalEvent>[];
    var covered = -1;
    String? cursor;
    for (var attempt = 0; attempt < _maxProvenancePages; attempt++) {
      final Map<String, dynamic>? result;
      try {
        result = attempt == 0
            ? await _requestHistoryPage(
                sessionId: sessionId,
                anchorEventId: anchorEventId,
              )
            : await _requestHistoryPage(sessionId: sessionId, cursor: cursor);
      } catch (error, stackTrace) {
        _logger.warning(
          'History revalidation failed phase=anchor_probe session_id=$sessionId',
          error,
          stackTrace,
        );
        return page;
      }
      if (_hydrationIsStale(generation, sessionId)) {
        return _captureHistorySlice();
      }
      if (result == null || responseError(result) != null) return page;
      final payload = Map<String, dynamic>.from(result['payload'] as Map? ?? {});
      if (_displayedHistoryGenerationOf(payload) != pageGeneration) return page;
      final rows = _mapper.mapHistory(
        payload['messages'] as List? ?? const [],
      );
      if (rows.isEmpty) return page;
      rangeRows = CanonicalTimelineReconciler.fold(
        [...rangeRows, ...rows],
        allowLegacyUserFallback: true,
      );
      final rangeOverlap = CanonicalTimelineReconciler.proveOrderedOverlap(
        retained.events,
        rangeRows,
      );
      if (rangeOverlap == null) return page;
      covered = rangeOverlap.lastRetainedIndex;
      if (covered >= mergeBoundary) break;
      final nextCursor = payload['next_newer_cursor']?.toString();
      if (payload['has_newer'] != true || nextCursor == null) return page;
      cursor = nextCursor;
    }
    if (covered < mergeBoundary) return page;
    if (_introducesCompactionLifecycle(rangeRows, retained.events)) return page;
    // The retained older cursor is only reusable while the row it points at is
    // unchanged: a rewrite that edited that row in place keeps its row id but
    // changes the fingerprint the daemon validates.
    if (!_sameDurableRow(retained.events.first, rangeRows.first)) return page;

    final proven = (
      events: [
        ...rangeRows,
        ...retained.events.skip(covered + 1),
      ],
      hasMore: retained.hasMore,
      nextCursor: retained.nextCursor,
      hasNewer: page.hasNewer,
      nextNewerCursor: page.nextNewerCursor,
      displayedHistoryGeneration: pageGeneration,
    );
    return _mergeProvenTail(retained: proven, page: page) ?? page;
  }

  /// True when two canonical events describe the same durable row content.
  bool _sameDurableRow(CanonicalEvent retained, CanonicalEvent authoritative) =>
      retained.text == authoritative.text &&
      jsonEncode(retained.metadata) == jsonEncode(authoritative.metadata);

  /// Bridges a page that slid past the retained tip by appends only.
  ///
  /// This is only legal while both sides carry the same non-null generation,
  /// because that proves the missing rows are appends and not deletions, and
  /// every bridged slice must carry that same generation too: a rewrite that
  /// commits between two reads would otherwise be folded into a window this
  /// method labels with the tail page's generation. A refusal, a failed read, a
  /// generation that moved, or exceeding the page bound resets instead of
  /// showing a hole.
  Future<_HistorySlice> _repairTailGap({
    required String sessionId,
    required _HistorySlice retained,
    required _HistorySlice page,
    required int generation,
  }) async {
    final retainedGeneration = retained.displayedHistoryGeneration;
    if (retainedGeneration == null ||
        retainedGeneration != page.displayedHistoryGeneration) {
      return page;
    }
    if (CanonicalTimelineReconciler.proveOrderedOverlap(
          retained.events,
          page.events,
        ) !=
        null) {
      return page;
    }

    var repaired = page;
    for (var attempt = 0; attempt < _maxGapRepairPages; attempt++) {
      final cursor = repaired.nextCursor;
      if (!repaired.hasMore || cursor == null) return page;
      final older = await _loadOlderSlice(
        sessionId: sessionId,
        cursor: cursor,
        generation: generation,
      );
      if (older == null) return page;
      if (older.displayedHistoryGeneration != repaired.displayedHistoryGeneration) {
        return page;
      }
      repaired = (
        events: CanonicalTimelineReconciler.fold(
          [...older.events, ...repaired.events],
          allowLegacyUserFallback: true,
        ),
        hasMore: older.hasMore,
        nextCursor: older.nextCursor,
        hasNewer: repaired.hasNewer,
        nextNewerCursor: repaired.nextNewerCursor,
        displayedHistoryGeneration: repaired.displayedHistoryGeneration,
      );
      if (CanonicalTimelineReconciler.proveOrderedOverlap(
            retained.events,
            repaired.events,
          ) !=
          null) {
        return repaired;
      }
    }
    return page;
  }

  Future<Map<String, dynamic>?> _requestHistoryPage({
    required String sessionId,
    String? cursor,
    String? anchorEventId,
  }) {
    final requestId = generateConversationRequestId();
    return _gateway.request(
      command: 'get_session_history',
      payload: {
        'request_id': requestId,
        'session_id': sessionId,
        'limit': 100,
        if (cursor != null) 'cursor': cursor,
        if (anchorEventId != null) 'anchor_event_id': anchorEventId,
      },
      requestId: requestId,
    );
  }

  Future<_HistorySlice?> _loadOlderSlice({
    required String sessionId,
    required String cursor,
    required int generation,
  }) async {
    final Map<String, dynamic>? result;
    try {
      result = await _requestHistoryPage(sessionId: sessionId, cursor: cursor);
    } catch (error, stackTrace) {
      _logger.warning(
        'History revalidation failed phase=gap_repair session_id=$sessionId',
        error,
        stackTrace,
      );
      return null;
    }
    if (_hydrationIsStale(generation, sessionId)) return null;
    if (result == null || responseError(result) != null) return null;
    final payload = Map<String, dynamic>.from(result['payload'] as Map? ?? {});
    return (
      events: _mapper.mapHistory(payload['messages'] as List? ?? const []),
      hasMore: payload['has_more'] == true,
      nextCursor: payload['next_cursor']?.toString(),
      hasNewer: payload['has_newer'] == true,
      nextNewerCursor: payload['next_newer_cursor']?.toString(),
      displayedHistoryGeneration: _displayedHistoryGenerationOf(payload),
    );
  }

  /// Merges an authoritative tail page into the window the store already shows.
  ///
  /// Returns `null` when the retained window cannot prove the page describes the
  /// same durable history: a window whose newest row is not in the page, a page
  /// that introduces a compaction lifecycle row the window never saw, and a
  /// window whose trailing rows are not live. A reconcile never splices an
  /// unproven gap.
  _HistorySlice? _mergeProvenTail({
    required _HistorySlice retained,
    required _HistorySlice page,
  }) {
    final overlap = CanonicalTimelineReconciler.proveOrderedOverlap(
      retained.events,
      page.events,
    );
    if (overlap == null) return null;

    final window = retained.events.sublist(0, overlap.lastRetainedIndex + 1);
    // Only a live row may trail the last proven durable row: it has no durable
    // identity yet, so the authoritative page (and its in-flight snapshot) owns
    // it instead of the merge.
    final trailing = retained.events.skip(window.length);
    if (trailing.any((event) => event.status != EventStatus.running)) {
      return null;
    }
    if (_introducesCompactionLifecycle(page.events, window)) return null;

    // The page is the durable tail, so its newer edge describes the merged
    // window. The older edge stays with the retained window only while that
    // window provably reaches further back than the page itself.
    final pageCoversOldest = _pageCoversEvent(page.events, window.first);
    return (
      events: CanonicalTimelineReconciler.mergeAuthoritativeSlice(window, page.events),
      hasNewer: page.hasNewer,
      nextNewerCursor: page.nextNewerCursor,
      hasMore: pageCoversOldest ? page.hasMore : retained.hasMore,
      nextCursor: pageCoversOldest ? page.nextCursor : retained.nextCursor,
      displayedHistoryGeneration: page.displayedHistoryGeneration,
    );
  }

  bool _pageCoversEvent(
    List<CanonicalEvent> page,
    CanonicalEvent event,
  ) => page.any(
    (candidate) => CanonicalTimelineReconciler.matches(
      candidate,
      event,
      allowLegacyUserFallback: true,
    ),
  );

  /// A compaction rewrites durable rows, so a lifecycle row the retained window
  /// never saw means the retained rows can no longer be proven current.
  bool _introducesCompactionLifecycle(
    List<CanonicalEvent> page,
    List<CanonicalEvent> window,
  ) {
    String? compactionId(CanonicalEvent event) {
      if (event.metadata?['compaction_event'] != true) return null;
      return event.metadata?['compaction_id']?.toString();
    }

    final known = <String>{
      for (final event in window)
        if (compactionId(event) case final id?) id,
    };
    return page.any((event) {
      final id = compactionId(event);
      return id != null && !known.contains(id);
    });
  }

  /// Reads one `get_session_history` tail page without activating or storing
  /// the session.
  ///
  /// Used by callers that only need the reply on the event stream, such as the
  /// notification ask registry; the conversation store is left untouched.
  Future<void> querySessionHistory(
    String sessionId, {
    bool conversationOpened = false,
  }) async {
    final requestId = generateConversationRequestId();
    final result = await _gateway.request(
      command: 'get_session_history',
      payload: {
        'request_id': requestId,
        'session_id': sessionId,
        'limit': 1,
        if (conversationOpened) 'conversation_opened': true,
      },
      requestId: requestId,
    );
    if (result == null) {
      throw StateError('Session history request failed');
    }
    _throwHistoryError(result);
  }

  Future<List<CanonicalEvent>> loadAnchoredSessionHistory(
    String sessionId,
    String anchorEventId,
  ) {
    return loadSessionHistory(sessionId, anchorEventId: anchorEventId);
  }

  Future<List<CanonicalEvent>> loadOlderSessionHistory(String sessionId) {
    final cursor = _conversationStore.historyNextCursor;
    if (_conversationStore.currentSessionId != sessionId || !_conversationStore.historyHasMore || cursor == null) {
      return Future.value(
        List<CanonicalEvent>.from(_conversationStore.currentMessages),
      );
    }
    final existing = _olderHistoryLoad;
    if (existing != null && _olderHistoryCursor == cursor) return existing;

    final generation = _historyHydrationGeneration;
    final load = _loadOlderSessionHistory(
      sessionId: sessionId,
      cursor: cursor,
      generation: generation,
    );
    _olderHistoryCursor = cursor;
    _olderHistoryLoad = load;
    return load.whenComplete(() {
      if (identical(_olderHistoryLoad, load)) {
        _olderHistoryLoad = null;
        _olderHistoryCursor = null;
      }
    });
  }

  Future<List<CanonicalEvent>> _loadOlderSessionHistory({
    required String sessionId,
    required String cursor,
    required int generation,
  }) async {
    final requestId = generateConversationRequestId();
    final result = await _gateway.request(
      command: 'get_session_history',
      payload: {
        'request_id': requestId,
        'session_id': sessionId,
        'limit': 100,
        'cursor': cursor,
      },
      requestId: requestId,
    );
    if (result == null) {
      throw StateError('Older session history request failed');
    }
    if (generation != _historyHydrationGeneration || _conversationStore.currentSessionId != sessionId) {
      return List<CanonicalEvent>.from(_conversationStore.currentMessages);
    }
    _throwHistoryError(result);
    final payload = Map<String, dynamic>.from(result['payload'] as Map? ?? {});
    final events = _mapper.mapHistory(payload['messages'] as List? ?? const []);
    _conversationStore.prependHistory(
      events,
      hasMore: payload['has_more'] == true,
      nextCursor: payload['next_cursor']?.toString(),
      requestedCursor: cursor,
    );
    return List<CanonicalEvent>.from(_conversationStore.currentMessages);
  }

  Future<List<CanonicalEvent>> loadNewerSessionHistory(String sessionId) {
    final cursor = _conversationStore.historyNextNewerCursor;
    if (_conversationStore.currentSessionId != sessionId || !_conversationStore.historyHasNewer || cursor == null) {
      return Future.value(
        List<CanonicalEvent>.from(_conversationStore.currentMessages),
      );
    }
    final existing = _newerHistoryLoad;
    if (existing != null && _newerHistoryCursor == cursor) return existing;

    final generation = _historyHydrationGeneration;
    final load = _loadNewerSessionHistory(
      sessionId: sessionId,
      cursor: cursor,
      generation: generation,
    );
    _newerHistoryCursor = cursor;
    _newerHistoryLoad = load;
    return load.whenComplete(() {
      if (identical(_newerHistoryLoad, load)) {
        _newerHistoryLoad = null;
        _newerHistoryCursor = null;
      }
    });
  }

  Future<List<CanonicalEvent>> _loadNewerSessionHistory({
    required String sessionId,
    required String cursor,
    required int generation,
  }) async {
    final requestId = generateConversationRequestId();
    final result = await _gateway.request(
      command: 'get_session_history',
      payload: {
        'request_id': requestId,
        'session_id': sessionId,
        'limit': 100,
        'cursor': cursor,
      },
      requestId: requestId,
    );
    if (result == null) {
      throw StateError('Newer session history request failed');
    }
    if (generation != _historyHydrationGeneration || _conversationStore.currentSessionId != sessionId) {
      return List<CanonicalEvent>.from(_conversationStore.currentMessages);
    }
    _throwHistoryError(result);
    final payload = Map<String, dynamic>.from(result['payload'] as Map? ?? {});
    final events = _mapper.mapHistory(
      payload['messages'] as List? ?? const [],
    );
    _conversationStore.appendHistory(
      events,
      hasNewer: payload['has_newer'] == true,
      nextNewerCursor: payload['next_newer_cursor']?.toString(),
      requestedCursor: cursor,
    );
    return List<CanonicalEvent>.from(_conversationStore.currentMessages);
  }

  void _throwHistoryError(Map<String, dynamic> result) {
    final error = responseError(result);
    if (error == null) return;
    throw StateError('${error.code ?? 'history_failed'}: ${error.message ?? 'Session history request failed'}');
  }

  bool _isTransientOverBaseline(
    CanonicalEvent current,
    CanonicalEvent? baseline,
  ) {
    if (baseline == null) return true;
    if (current.kind != EventKind.toolCall ||
        baseline.kind != EventKind.toolCall) {
      return false;
    }
    // A live completion can merge into a row already visible when the fetch
    // started, keeping its id. Capture it when status advanced or a result
    // payload arrived; the canonical terminal gates below still let durable
    // history win.
    return terminalStatusRank(current.status) >
            terminalStatusRank(baseline.status) ||
        (current.tool?.containsKey('isError') == true &&
            baseline.tool?.containsKey('isError') != true);
  }

  bool _isAlreadyRepresentedInHistory(
    CanonicalEvent transient,
    List<CanonicalEvent> history,
  ) {
    final matchingHistory = history.where(
      (persisted) => CanonicalTimelineReconciler.matches(
        persisted,
        transient,
        allowLegacyUserFallback: true,
      ),
    );
    final isRepresented = matchingHistory.isNotEmpty;

    // A live tool result can arrive while the history request is in flight.
    // The returned snapshot may still contain the matching tool as running or
    // as a result-less terminal tool_use (a settled sibling mid parallel group),
    // so identity alone is not enough: reapply the terminal live event to merge
    // its output into the stale or result-less history row.
    if (transient.kind == EventKind.toolCall &&
        transient.status != EventStatus.running &&
        matchingHistory.any(
          (persisted) =>
              persisted.status == EventStatus.running ||
              isNewerToolTerminalEvent(persisted, transient) ||
              canEnrichToolTerminal(persisted, transient),
        )) {
      return false;
    }

    // Running thinking chunks may be newer than the persisted in-flight
    // snapshot and must still merge into it.
    if (transient.kind == EventKind.thinking || transient.kind == EventKind.reasoning) {
      return false;
    }
    return isRepresented;
  }
}
