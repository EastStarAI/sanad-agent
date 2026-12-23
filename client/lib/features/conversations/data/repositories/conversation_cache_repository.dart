import 'dart:async';

import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_resource_state.dart';
import 'package:sanad_client/features/conversations/domain/models/device_conversation_cache_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/device_sidebar_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/conversation_client.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

/// Intent-based facade over [ConversationCacheStore] plus the daemon-backed
/// [ConversationRepository].
///
/// This is the single consumer-facing API described in Plan 32 §"API المقدم
/// للواجهة". Widgets and cubits call intent methods here; they never touch the
/// store's pagination merging, cursor arithmetic, serialization, or generation
/// tokens directly.
///
/// The repository owns the transport (daemon is authoritative); the cache store
/// owns the client memory/persistent snapshot. This facade coordinates the two:
/// it issues transport requests, feeds the results into the cache store, and
/// exposes immutable snapshots for the UI.
class ConversationCacheRepository {
  final ConversationCacheStore _cache;
  final ConversationRepository _transport;
  final Future<void> Function()? _flushPersistence;
  final Duration debounceDuration;

  final Map<String, Future<void>> _workspacesRefreshInFlight = {};
  final Map<String, Future<void>> _deviceSidebarRefreshInFlight = {};
  final Map<String, Future<void>> _sectionRefreshInFlight = {};
  final Map<String, Future<void>> _loadMoreInFlight = {};
  final Map<(String, String, String), Future<WorkspaceTreeSnapshot>> _workspaceTreeInFlight = {};
  final Map<String, DateTime> _lastSectionRefreshStartedAt = {};
  final Map<String, DateTime> _lastDeviceSidebarRefreshStartedAt = {};
  final Map<String, StreamSubscription<List<Session>>> _sessionPublications = {};
  final Map<String, DeviceConfig> _latestDevices = {};
  final Set<String> _unscopedAdmissionSeen = {};
  final Set<String> _pendingUnknownSessionRevalidations = {};
  StreamSubscription<DeviceConfig>? _resynchronizationsSubscription;

  ConversationCacheRepository({
    required ConversationCacheStore cache,
    required ConversationRepository transport,
    Future<void> Function()? flushPersistence,
    this.debounceDuration = Duration.zero,
  }) : _cache = cache,
       _transport = transport,
       _flushPersistence = flushPersistence {
    final source = _transport;
    if (source is ConversationResynchronizationSource) {
      _resynchronizationsSubscription = (source as ConversationResynchronizationSource).resynchronizations.listen(
        _onDeviceResynchronized,
      );
    }
  }

  static String _sectionKey(String deviceId, String? workspaceId) => '$deviceId:${workspaceId ?? ''}';

  // ---------------------------------------------------------------------------
  // Device context
  // ---------------------------------------------------------------------------

  String? get activeDeviceId => _cache.activeDeviceId;

  Stream<DeviceConversationCacheSnapshot> get snapshotStream => _cache.snapshotStream;

  Stream<String?> get activeDeviceStream => _cache.activeDeviceStream;

  DeviceConversationCacheSnapshot get snapshot => _cache.snapshot;

  /// Switch the active device context. Renders the cached slice instantly;
  /// caller may follow with [refreshWorkspaces] / [refreshUnscopedConversations].
  void selectDevice(String? deviceId) {
    _cache.setActiveDevice(deviceId);
    _retirePendingUnknownSessionRevalidationsForOtherDevices(deviceId);
  }

  DeviceSidebarSnapshot? sidebarSnapshotFor(String deviceId) => _cache.sidebarSnapshotFor(deviceId);

  List<Session> sessionsForDevice(String deviceId) => _cache.sessionsForDevice(deviceId);

  String? sessionViewportAnchor(String deviceId, String sessionId) => _cache.sessionViewportAnchor(deviceId, sessionId);

  void recordSessionViewportAnchor(String deviceId, String sessionId, String eventId) {
    _cache.recordSessionViewportAnchor(deviceId, sessionId, eventId);
  }

  // ---------------------------------------------------------------------------
  // Workspaces
  // ---------------------------------------------------------------------------

  Future<void> refreshWorkspaces(DeviceConfig device, {bool force = false}) {
    final existing = _workspacesRefreshInFlight[device.id];
    if (existing != null) return existing;

    final future = _runRefreshWorkspaces(device);
    _workspacesRefreshInFlight[device.id] = future;
    return future.whenComplete(() {
      if (identical(_workspacesRefreshInFlight[device.id], future)) {
        unawaited(_workspacesRefreshInFlight.remove(device.id));
      }
    });
  }

  Future<void> _runRefreshWorkspaces(DeviceConfig device) async {
    final generation = _cache.advanceWorkspacesGeneration(device.id);
    _cache.setWorkspacesLoading(device.id);
    try {
      final workspaces = await _transport.getWorkspaces(device);
      _cache.applyWorkspacesRefreshed(device.id, workspaces, generation: generation);
      _recoverStaleAfterSuccess(device);
    } catch (e) {
      _cache.applyWorkspacesError(device.id, e.toString(), generation: generation);
    }
  }

  /// Refresh all sidebar resources for one device while preserving its cached
  /// snapshot until each authoritative response arrives.
  Future<void> refreshDeviceSidebar(DeviceConfig device, {bool force = false}) {
    _watchSessionPublications(device);
    final existing = _deviceSidebarRefreshInFlight[device.id];
    if (existing != null) return existing;

    if (!force && debounceDuration > Duration.zero) {
      final last = _lastDeviceSidebarRefreshStartedAt[device.id];
      if (last != null && DateTime.now().difference(last) < debounceDuration) {
        return Future.value();
      }
    }

    _lastDeviceSidebarRefreshStartedAt[device.id] = DateTime.now();
    final future = _runRefreshDeviceSidebar(device, force: force);
    _deviceSidebarRefreshInFlight[device.id] = future;
    return future.whenComplete(() {
      if (identical(_deviceSidebarRefreshInFlight[device.id], future)) {
        unawaited(_deviceSidebarRefreshInFlight.remove(device.id));
      }
    });
  }

  Future<void> _runRefreshDeviceSidebar(DeviceConfig device, {bool force = false}) async {
    await refreshWorkspaces(device, force: force);
    final context = _cache.snapshot.contexts[device.id];
    final workspaceIds =
        context?.workspaces.workspaces
            .where((workspace) {
              final isExpanded = context.workspaceExpansion[workspace.id] ?? true;
              return isExpanded;
            })
            .map((workspace) => workspace.id)
            .toList(growable: false) ??
        const <String>[];
    await Future.wait([
      refreshUnscopedConversations(device, force: force),
      for (final workspaceId in workspaceIds) refreshWorkspaceConversations(device, workspaceId, force: force),
    ]);
  }

  /// A device session-list publication (for example the reconnect re-sync)
  /// proves the device answers again, so resources whose last refresh failed
  /// are refreshed once instead of keeping their stale error until the user
  /// retries. A closed publication stream (its client was replaced) is
  /// re-watched on the next sidebar refresh.
  void _watchSessionPublications(DeviceConfig device) {
    _latestDevices[device.id] = device;
    if (_sessionPublications.containsKey(device.id)) return;
    _sessionPublications[device.id] = _transport
        .watchSessions(device)
        .listen(
          (_) => unawaited(refreshStaleResources(_latestDevices[device.id] ?? device)),
          onDone: () => _sessionPublications.remove(device.id),
        );
  }

  /// Any successful sidebar fetch for [device] proves it answers again, so the
  /// other resources still in `staleError` are refreshed once.
  void _recoverStaleAfterSuccess(DeviceConfig device) {
    unawaited(refreshStaleResources(_latestDevices[device.id] ?? device));
  }

  /// Refreshes, once each, the workspace list and the conversation sections of
  /// [device] whose last refresh failed (`staleError`). Resources that are not
  /// stale, or already refreshing, issue no request. Callers use it when the
  /// device is known to answer again: a successful fetch, a session-list
  /// publication, or the device coming back Online.
  Future<void> refreshStaleResources(DeviceConfig device) async {
    _latestDevices[device.id] = device;
    bool isStale(ConversationResourceState state) => state == ConversationResourceState.staleError;
    final before = _cache.snapshot.contexts[device.id];
    if (before == null) return;
    if (isStale(before.workspaces.state)) {
      await refreshWorkspaces(device, force: true);
    }
    final context = _cache.snapshot.contexts[device.id];
    if (context == null) return;
    final staleSections = <String?>[
      if (isStale(context.unscopedConversations.state)) null,
      for (final entry in context.workspaceConversationPages.entries)
        if (isStale(entry.value.state)) entry.key,
    ];
    await Future.wait([
      for (final workspaceId in staleSections) _refreshSection(device, workspaceId: workspaceId, force: true),
    ]);
  }

  /// A proven-ready registry resynchronization (transport reconnect or Online
  /// re-announce) revalidates the always-visible no-workspace section with one
  /// bounded scoped first page. Before the section's first admission a
  /// resynchronization is ignored so cold start still issues exactly one
  /// unscoped request; an in-flight refresh coalesces a later event.
  void _onDeviceResynchronized(DeviceConfig device) {
    _latestDevices[device.id] = device;
    final admitted = _unscopedAdmissionSeen.contains(device.id);
    var deferUnscopedReadForPendingLoadMore = false;
    if (admitted) {
      final unscopedKey = _sectionKey(device.id, null);
      final unscopedRefreshInFlight = _sectionRefreshInFlight.containsKey(unscopedKey);
      final unscopedLoadMoreInFlight = _loadMoreInFlight.containsKey(unscopedKey);
      final unscopedIdle = !unscopedRefreshInFlight && !unscopedLoadMoreInFlight;
      final hasPendingUnscoped = _pendingUnknownSessionRevalidations.contains(unscopedKey);
      if (hasPendingUnscoped && unscopedIdle) {
        // The reconnect's own qualifying unscoped read satisfies a pending
        // unscoped intent; never add a duplicate follow-up for the same read.
        _pendingUnknownSessionRevalidations.remove(unscopedKey);
      } else if (hasPendingUnscoped && unscopedLoadMoreInFlight && !unscopedRefreshInFlight) {
        // A first page started now would run in parallel with the held cursor
        // read and advance its generation. Let the pending drain admit one
        // trailing first page when the Load more slot releases.
        deferUnscopedReadForPendingLoadMore = true;
      }
    }
    _drainPendingUnknownSessionRevalidationsForDevice(device);
    if (!admitted) return;
    if (!deferUnscopedReadForPendingLoadMore) {
      unawaited(_refreshSection(device, workspaceId: null, force: true));
    }
    // Keep stale workspace resources recovering on the same resynchronization
    // trigger instead of waiting for a later section success.
    final context = _cache.snapshot.contexts[device.id];
    final hasStaleWorkspaceResources =
        context != null &&
        (context.workspaces.state == ConversationResourceState.staleError ||
            context.workspaceConversationPages.values.any(
              (page) => page.state == ConversationResourceState.staleError,
            ));
    if (hasStaleWorkspaceResources) {
      unawaited(refreshStaleResources(device));
    }
  }

  /// Cancels the session-list publication and resynchronization subscriptions.
  void dispose() {
    final resynchronizationsSubscription = _resynchronizationsSubscription;
    if (resynchronizationsSubscription != null) {
      unawaited(resynchronizationsSubscription.cancel());
    }
    _resynchronizationsSubscription = null;
    for (final subscription in _sessionPublications.values) {
      unawaited(subscription.cancel());
    }
    _sessionPublications.clear();
    _unscopedAdmissionSeen.clear();
    _pendingUnknownSessionRevalidations.clear();
    _latestDevices.clear();
  }

  // ---------------------------------------------------------------------------
  // Conversation sections
  // ---------------------------------------------------------------------------

  Future<void> refreshUnscopedConversations(DeviceConfig device, {bool force = false}) async {
    await _refreshSection(device, workspaceId: null, force: force);
  }

  Future<void> refreshWorkspaceConversations(
    DeviceConfig device,
    String workspaceId, {
    bool force = false,
  }) async {
    await _refreshSection(device, workspaceId: workspaceId, force: force);
  }

  Future<void> _refreshSection(
    DeviceConfig device, {
    required String? workspaceId,
    bool force = false,
    bool recoverStaleOnSuccess = true,
  }) {
    _latestDevices[device.id] = device;
    final key = _sectionKey(device.id, workspaceId);
    final existing = _sectionRefreshInFlight[key];
    if (existing != null) return existing;

    if (!force && debounceDuration > Duration.zero) {
      final last = _lastSectionRefreshStartedAt[key];
      if (last != null && DateTime.now().difference(last) < debounceDuration) {
        return Future.value();
      }
    }

    if (workspaceId == null) {
      _unscopedAdmissionSeen.add(device.id);
    }
    _lastSectionRefreshStartedAt[key] = DateTime.now();
    late final Future<void> tracked;
    final run = _runRefreshSection(
      device,
      workspaceId: workspaceId,
      key: key,
      recoverStaleOnSuccess: recoverStaleOnSuccess,
    );
    tracked = run.whenComplete(() {
      if (identical(_sectionRefreshInFlight[key], tracked)) {
        unawaited(_sectionRefreshInFlight.remove(key));
        _drainPendingUnknownSessionRevalidation(device.id, workspaceId);
      }
    });
    _sectionRefreshInFlight[key] = tracked;
    return tracked;
  }

  Future<void> _runRefreshSection(
    DeviceConfig device, {
    required String? workspaceId,
    required String key,
    required bool recoverStaleOnSuccess,
  }) async {
    final generation = _cache.advanceGeneration(device.id, workspaceId);
    _cache.setSectionLoading(device.id, workspaceId);
    try {
      final result = await _transport.refreshSessions(
        device,
        query: SessionQueryRequest(
          workspaceId: workspaceId,
          unscopedOnly: workspaceId == null,
          limit: _firstPageSize,
        ),
      );
      _cache.applySectionRefreshed(
        device.id,
        workspaceId,
        result.sessions,
        nextCursor: result.nextCursor,
        hasMore: result.hasMore,
        generation: generation,
      );
      if (recoverStaleOnSuccess) {
        _recoverStaleAfterSuccess(device);
      }
    } catch (e) {
      _cache.applySectionError(device.id, workspaceId, e.toString(), generation: generation);
    }
  }

  /// Load the next page for a section (unscoped if [workspaceId] is null).
  Future<void> loadMore(
    DeviceConfig device, {
    required String? workspaceId,
  }) {
    final key = _sectionKey(device.id, workspaceId);
    final existingLoadMore = _loadMoreInFlight[key];
    if (existingLoadMore != null) {
      return existingLoadMore;
    }

    final page = _cache.snapshot.contexts[device.id];
    final section = workspaceId == null ? page?.unscopedConversations : page?.workspaceConversationPages[workspaceId];
    if (section == null ||
        !section.hasMore ||
        section.nextCursor == null ||
        section.state.isLoading ||
        _cache.isSectionLoadingMore(device.id, workspaceId)) {
      return Future.value();
    }
    final future = _runLoadMore(
      device,
      workspaceId: workspaceId,
      key: key,
      cursor: section.nextCursor!,
    );
    late final Future<void> tracked;
    tracked = future.whenComplete(() {
      if (identical(_loadMoreInFlight[key], tracked)) {
        unawaited(_loadMoreInFlight.remove(key));
        _drainPendingUnknownSessionRevalidation(device.id, workspaceId);
      }
    });
    _loadMoreInFlight[key] = tracked;
    return tracked;
  }

  Future<void> _runLoadMore(
    DeviceConfig device, {
    required String? workspaceId,
    required String key,
    required String cursor,
  }) async {
    final generation = _cache.advanceGeneration(device.id, workspaceId);
    _cache.setSectionLoadMoreInProgress(device.id, workspaceId);
    try {
      final result = await _transport.getSessions(
        device,
        query: SessionQueryRequest(
          workspaceId: workspaceId,
          unscopedOnly: workspaceId == null,
          limit: _nextPageSize,
          cursor: cursor,
        ),
      );
      _cache.applySectionPageAppended(
        device.id,
        workspaceId,
        result.sessions,
        nextCursor: result.nextCursor,
        hasMore: result.hasMore,
        generation: generation,
      );
      _recoverStaleAfterSuccess(device);
    } catch (e) {
      _cache.applySectionError(device.id, workspaceId, e.toString(), generation: generation);
    }
  }

  // ---------------------------------------------------------------------------
  // Workspace creation, expansion + last session
  // ---------------------------------------------------------------------------

  /// Create a workspace via the transport and optimistically place it in the
  /// cache so the sidebar renders it before the next refresh. Returns the
  /// created [DeviceWorkspace], or `null` if the transport call failed.
  ///
  /// The canonical list is owned by the daemon; a subsequent
  /// [refreshWorkspaces] replaces the optimistic entry. This facade mirrors
  /// the legacy `SessionMessagesCubit.createWorkspace` path so the sidebar can
  /// trigger workspace creation without going through the input cubit.
  Future<DeviceWorkspace?> createWorkspace(
    DeviceConfig device, {
    String? path,
    String? name,
    String? description,
  }) async {
    try {
      final workspace = await _transport.createWorkspace(
        device,
        path: path,
        name: name,
        description: description,
      );
      _cache.applyWorkspaceCreated(device.id, workspace);
      return workspace;
    } catch (_) {
      return null;
    }
  }

  Future<DeviceWorkspace> renameWorkspace(
    DeviceConfig device, {
    required String workspaceId,
    required String displayName,
  }) async {
    final workspace = await _transport.renameWorkspace(
      device,
      workspaceId: workspaceId,
      displayName: displayName,
    );
    _cache.applyWorkspaceUpdated(device.id, workspace);
    return workspace;
  }

  Future<void> removeWorkspace(
    DeviceConfig device, {
    required String workspaceId,
  }) async {
    await _transport.removeWorkspace(device, workspaceId: workspaceId);
    _cache.applyWorkspaceRemoved(device.id, workspaceId);
  }

  Future<DeviceWorkspace> relocateWorkspace(
    DeviceConfig device, {
    required String workspaceId,
    required String newPath,
  }) async {
    final workspace = await _transport.relocateWorkspace(
      device,
      workspaceId: workspaceId,
      newPath: newPath,
    );
    _cache.applyWorkspaceUpdated(device.id, workspace);
    return workspace;
  }

  Future<WorkspaceTreeSnapshot> browseWorkspaceTree(
    DeviceConfig device, {
    String? workspaceId,
    String? path,
  }) {
    final normalizedWorkspaceId = workspaceId?.trim() ?? '';
    final normalizedPath = path?.trim() ?? '';
    final key = (device.id, normalizedWorkspaceId, normalizedPath);
    final existing = _workspaceTreeInFlight[key];
    if (existing != null) return existing;

    final future = _transport.browseWorkspaceTree(
      device,
      workspaceId: normalizedWorkspaceId.isEmpty ? null : normalizedWorkspaceId,
      path: normalizedPath.isEmpty ? null : normalizedPath,
    );
    _workspaceTreeInFlight[key] = future;
    return future.whenComplete(() {
      if (identical(_workspaceTreeInFlight[key], future)) {
        unawaited(_workspaceTreeInFlight.remove(key));
      }
    });
  }

  Future<WorkspaceFileContent> readWorkspaceFile(
    DeviceConfig device,
    String sessionId, {
    required String workspaceId,
    required String path,
    int offset = 0,
    int? limit,
    String? expectedRevision,
  }) {
    return _transport.readWorkspaceFile(
      device,
      sessionId,
      workspaceId: workspaceId,
      path: path,
      offset: offset,
      limit: limit,
      expectedRevision: expectedRevision,
    );
  }

  Future<void> createFolder(
    DeviceConfig device, {
    required String parentPath,
    required String name,
  }) {
    return _transport.createFolder(
      device,
      parentPath: parentPath,
      name: name,
    );
  }

  Future<void> renameFolder(
    DeviceConfig device, {
    required String path,
    required String newName,
  }) {
    return _transport.renameFolder(
      device,
      path: path,
      newName: newName,
    );
  }

  Future<void> deleteFolder(
    DeviceConfig device, {
    required String path,
  }) {
    return _transport.deleteFolder(device, path: path);
  }

  void setWorkspaceExpansion(String deviceId, String workspaceId, bool expanded) {
    _cache.setWorkspaceExpansion(deviceId, workspaceId, expanded);
  }

  void recordLastDestination(ConversationDestination destination) {
    _cache.recordLastDestination(destination);
  }

  ConversationDestination? lastDestination(String deviceId) => _cache.snapshot.contexts[deviceId]?.lastDestination;

  ConversationDestination restartDestination(String deviceId) {
    final destination = lastDestination(deviceId);
    if (destination == null || destination.isConversationsList) {
      return ConversationDestination.newConversation(deviceId: deviceId);
    }
    final workspaceId = destination.workspaceId;
    if (destination.isNewConversation && workspaceId != null && isWorkspaceKnownMissing(deviceId, workspaceId)) {
      return ConversationDestination.newConversation(deviceId: deviceId);
    }
    return destination;
  }

  bool containsWorkspace(String deviceId, String workspaceId) {
    final workspaces = _cache.snapshot.contexts[deviceId]?.workspaces.workspaces;
    return workspaces?.any((workspace) => workspace.id == workspaceId) ?? false;
  }

  bool isWorkspaceKnownMissing(String deviceId, String workspaceId) {
    final section = _cache.snapshot.contexts[deviceId]?.workspaces;
    if (section == null || section.state != ConversationResourceState.ready) {
      return false;
    }
    return section.workspaces.every((workspace) => workspace.id != workspaceId);
  }

  Session? lastSelectedSession(String deviceId) {
    final context = _cache.snapshot.contexts[deviceId];
    final sessionId = context?.lastSelectedSessionId;
    if (context == null || sessionId == null) return null;

    for (final session in context.unscopedConversations.sessions) {
      if (session.id == sessionId) return session;
    }
    for (final page in context.workspaceConversationPages.values) {
      for (final session in page.sessions) {
        if (session.id == sessionId) return session;
      }
    }
    return null;
  }

  bool isSectionLoadingMore(String deviceId, String? workspaceId) => _cache.isSectionLoadingMore(deviceId, workspaceId);

  // ---------------------------------------------------------------------------
  // Drafts
  // ---------------------------------------------------------------------------

  ConversationDraft? sessionDraft(String deviceId, String sessionId) => _cache.sessionDraft(deviceId, sessionId);

  void setSessionDraft(String deviceId, String sessionId, ConversationDraft draft) {
    _cache.setSessionDraft(deviceId, sessionId, draft);
  }

  void markSessionDraftAwaitingAcceptance(
    String deviceId,
    String sessionId,
    String requestId,
  ) {
    _cache.markSessionDraftAwaitingAcceptance(deviceId, sessionId, requestId);
  }

  void clearSessionDraft(String deviceId, String sessionId) {
    _cache.clearSessionDraft(deviceId, sessionId);
  }

  bool prependStopRecovery(
    String deviceId,
    String sessionId, {
    required String stopRequestId,
    required Iterable<String> texts,
  }) => _cache.prependStopRecovery(
    deviceId,
    sessionId,
    stopRequestId: stopRequestId,
    texts: texts,
  );

  Future<bool> prependStopRecoveryAndFlush(
    String deviceId,
    String sessionId, {
    required String stopRequestId,
    required Iterable<String> texts,
  }) async {
    final changed = prependStopRecovery(
      deviceId,
      sessionId,
      stopRequestId: stopRequestId,
      texts: texts,
    );
    if (!changed) return false;
    await _flushPersistence?.call();
    return true;
  }

  /// Retries persisting an already-applied recovery draft without prepending
  /// again; callers must only acknowledge after this flush succeeds.
  Future<void> flushStopRecoveryDraft() async {
    await _flushPersistence?.call();
  }

  void markStopRecoveryPending(
    String deviceId,
    String sessionId,
    String stopRequestId, {
    String? ownerToken,
  }) => _cache.markStopRecoveryPending(
    deviceId,
    sessionId,
    stopRequestId,
    ownerToken: ownerToken,
  );

  Future<void> markStopRecoveryPendingAndFlush(
    String deviceId,
    String sessionId,
    String stopRequestId, {
    String? ownerToken,
  }) async {
    _cache.markStopRecoveryPending(
      deviceId,
      sessionId,
      stopRequestId,
      ownerToken: ownerToken,
    );
    await _flushPersistence?.call();
  }

  Future<void> clearStopRecoveryOwnerTokenAndFlush(
    String deviceId,
    String sessionId,
    String stopRequestId,
  ) async {
    _cache.clearStopRecoveryOwnerToken(deviceId, sessionId, stopRequestId);
    await _flushPersistence?.call();
  }

  Future<void> unmarkStopRecoveryPendingAndFlush(String deviceId, String sessionId, String stopRequestId) async {
    _cache.unmarkStopRecoveryPending(deviceId, sessionId, stopRequestId);
    await _flushPersistence?.call();
  }

  Future<void> setStopRecoveryClaimAndFlush(
    String deviceId,
    String sessionId,
    String stopRequestId,
    String claimId,
  ) async {
    _cache.setStopRecoveryClaim(deviceId, sessionId, stopRequestId, claimId);
    await _flushPersistence?.call();
  }

  Future<void> clearStopRecoveryClaimAndFlush(
    String deviceId,
    String sessionId,
    String stopRequestId,
  ) async {
    _cache.clearStopRecoveryClaim(deviceId, sessionId, stopRequestId);
    await _flushPersistence?.call();
  }

  ConversationDraft newConversationDraft(String deviceId) {
    final context = _cache.snapshot.contexts[deviceId];
    if (context == null) return ConversationDraft.empty();
    return ConversationDraft(
      text: context.newConversationDraftText,
      workspaceId: context.newConversationDraftWorkspaceId,
      providerId: context.newConversationDraftProviderId,
      model: context.newConversationDraftModel,
      thinkingMode: context.newConversationDraftThinkingMode,
      permissionMode: context.newConversationDraftPermissionMode,
      pendingRequestId: context.newConversationDraftPendingRequestId,
      updatedAt: context.newConversationDraftUpdatedAt,
    );
  }

  void setNewConversationDraft(
    String deviceId, {
    String? text,
    String? workspaceId,
    String? providerId,
    String? model,
    String? thinkingMode,
    String? permissionMode,
    bool clearWorkspace = false,
    bool clearProvider = false,
    bool clearModel = false,
    bool clearThinkingMode = false,
    bool clearPermissionMode = false,
    bool clearPendingRequest = false,
  }) {
    _cache.setNewConversationDraft(
      deviceId,
      text: text,
      workspaceId: workspaceId,
      providerId: providerId,
      model: model,
      thinkingMode: thinkingMode,
      permissionMode: permissionMode,
      clearWorkspace: clearWorkspace,
      clearProvider: clearProvider,
      clearModel: clearModel,
      clearThinkingMode: clearThinkingMode,
      clearPermissionMode: clearPermissionMode,
      clearPendingRequest: clearPendingRequest,
    );
  }

  void clearNewConversationDraft(String deviceId) {
    _cache.clearNewConversationDraft(deviceId);
  }

  void markNewConversationDraftAwaitingAcceptance(
    String deviceId,
    String requestId,
  ) {
    _cache.markNewConversationDraftAwaitingAcceptance(deviceId, requestId);
  }

  /// Move the New Conversation draft binding to a newly created session.
  void transferNewConversationDraftToSession(String deviceId, String sessionId) {
    _cache.transferNewConversationDraftToSession(deviceId, sessionId);
  }

  /// End an acceptance wait whose request the daemon refused before it started.
  ///
  /// The draft keeps its text so the composer stays editable; only the wait for
  /// a canonical `user_message` that will never arrive is released. A refusal
  /// that names another request never releases this wait, and [sessionScoped]
  /// covers an older agent that reports no identity for a refused turn.
  bool releaseRefusedDraft(
    String deviceId,
    String sessionId,
    String? requestId, {
    bool sessionScoped = false,
  }) {
    return _cache.releasePendingRequest(
      deviceId,
      sessionId,
      requestId,
      sessionScoped: sessionScoped,
    );
  }

  // ---------------------------------------------------------------------------
  // Canonical session events (applied to cache only; transport owns authority)
  // ---------------------------------------------------------------------------

  void applySessionCreated(String deviceId, Session session) {
    _cache.applySessionCreated(deviceId, session);
  }

  void applySessionUpdated(String deviceId, Session updated) {
    _cache.applySessionUpdated(deviceId, updated);
  }

  void applySessionDeleted(String deviceId, String sessionId) {
    _cache.applySessionDeleted(deviceId, sessionId);
  }

  void applyUserMessageAccepted(
    String deviceId,
    String sessionId, {
    DateTime? timestamp,
    String? requestId,
    bool liveUserMessage = false,
  }) {
    final locallyOwnedAcceptance =
        requestId != null &&
        (sessionDraft(deviceId, sessionId)?.pendingRequestId == requestId ||
            newConversationDraft(deviceId).pendingRequestId == requestId);
    final found = _cache.applyUserMessageAccepted(
      deviceId,
      sessionId,
      timestamp: timestamp,
      requestId: requestId,
    );
    if (found || !liveUserMessage || locallyOwnedAcceptance) return;
    _scheduleUnknownSessionRevalidation(deviceId);
  }

  // ---------------------------------------------------------------------------
  // Resumed-session visibility trigger (bounded, scoped, per section)
  // ---------------------------------------------------------------------------

  /// A live `user_message` arrived for a session no loaded section holds.
  /// Arm one bounded trailing first-page revalidation for each loaded,
  /// expanded, visible section of the active device. Collapsed or never-loaded
  /// sections stay untouched.
  void _scheduleUnknownSessionRevalidation(String deviceId) {
    final snapshot = _cache.snapshot;
    if (snapshot.activeDeviceId != deviceId) return;
    final context = snapshot.contexts[deviceId];
    if (context == null) return;
    final targets = <String?>[
      if (_isLoadedExpandedSection(deviceId, null)) null,
      for (final workspaceId in context.workspaceConversationPages.keys)
        if (_isLoadedExpandedSection(deviceId, workspaceId)) workspaceId,
    ];
    if (targets.isEmpty) return;
    for (final workspaceId in targets) {
      _pendingUnknownSessionRevalidations.add(_sectionKey(deviceId, workspaceId));
    }
    for (final workspaceId in targets) {
      _drainPendingUnknownSessionRevalidation(deviceId, workspaceId);
    }
  }

  /// Whether [workspaceId] is a loaded, expanded, visible section right now.
  /// A section still on its first load (no usable snapshot yet) is ineligible.
  bool _isLoadedExpandedSection(String deviceId, String? workspaceId) {
    final context = _cache.snapshot.contexts[deviceId];
    if (context == null) return false;
    if (workspaceId == null) {
      return context.unscopedConversations.state.hasUsableSnapshot;
    }
    final page = context.workspaceConversationPages[workspaceId];
    if (page == null || !page.state.hasUsableSnapshot) return false;
    if (context.workspaceExpansion[workspaceId] == false) return false;
    final workspaces = context.workspaces;
    if (workspaces.state.hasUsableSnapshot &&
        workspaces.workspaces.every((workspace) => workspace.id != workspaceId)) {
      return false;
    }
    return true;
  }

  bool _isDeviceReadyForRefresh(DeviceConfig device) {
    final transport = _transport;
    if (transport is ConversationDeviceReadinessSource) {
      return (transport as ConversationDeviceReadinessSource).isDeviceReadyForRefresh(device);
    }
    return true;
  }

  /// Consume one pending resumed-session intent for a single section: clear it
  /// at admission of the trailing read, never at event time, and retain it
  /// while the section is busy, collapsed, hidden, or the device is not ready.
  void _drainPendingUnknownSessionRevalidation(String deviceId, String? workspaceId) {
    final key = _sectionKey(deviceId, workspaceId);
    if (!_pendingUnknownSessionRevalidations.contains(key)) return;
    if (_cache.snapshot.activeDeviceId != deviceId) {
      _pendingUnknownSessionRevalidations.remove(key);
      return;
    }
    if (!_isLoadedExpandedSection(deviceId, workspaceId)) {
      _pendingUnknownSessionRevalidations.remove(key);
      return;
    }
    final device = _latestDevices[deviceId];
    if (device == null) return;
    if (!_isDeviceReadyForRefresh(device)) return;
    if (_sectionRefreshInFlight.containsKey(key) ||
        _loadMoreInFlight.containsKey(key) ||
        _cache.isSectionLoadingMore(deviceId, workspaceId)) {
      return;
    }
    _pendingUnknownSessionRevalidations.remove(key);
    unawaited(
      _refreshSection(
        device,
        workspaceId: workspaceId,
        force: true,
        recoverStaleOnSuccess: false,
      ),
    );
  }

  void _drainPendingUnknownSessionRevalidationsForDevice(DeviceConfig device) {
    final prefix = '${device.id}:';
    final pendingWorkspaceIds = <String?>[];
    for (final key in _pendingUnknownSessionRevalidations) {
      if (!key.startsWith(prefix)) continue;
      final suffix = key.substring(prefix.length);
      pendingWorkspaceIds.add(suffix.isEmpty ? null : suffix);
    }
    for (final workspaceId in pendingWorkspaceIds) {
      _drainPendingUnknownSessionRevalidation(device.id, workspaceId);
    }
  }

  void _retirePendingUnknownSessionRevalidationsForOtherDevices(String? activeDeviceId) {
    if (activeDeviceId == null) {
      _pendingUnknownSessionRevalidations.clear();
      return;
    }
    final prefix = '$activeDeviceId:';
    _pendingUnknownSessionRevalidations.removeWhere((key) => !key.startsWith(prefix));
  }

  // ---------------------------------------------------------------------------
  // Logout / cleanup
  // ---------------------------------------------------------------------------

  void clearDevice(String deviceId) {
    unawaited(_workspacesRefreshInFlight.remove(deviceId));
    unawaited(_deviceSidebarRefreshInFlight.remove(deviceId));
    _lastDeviceSidebarRefreshStartedAt.remove(deviceId);
    final prefix = '$deviceId:';
    _sectionRefreshInFlight.removeWhere((k, _) => k.startsWith(prefix));
    _loadMoreInFlight.removeWhere((k, _) => k.startsWith(prefix));
    _lastSectionRefreshStartedAt.removeWhere((k, _) => k.startsWith(prefix));
    _pendingUnknownSessionRevalidations.removeWhere((k) => k.startsWith(prefix));
    _unscopedAdmissionSeen.remove(deviceId);
    _cache.clearDevice(deviceId);
  }

  void clearCloudUserScope(Set<String> cloudDeviceIds) {
    for (final id in cloudDeviceIds) {
      clearDevice(id);
    }
    _cache.clearCloudUserScope(cloudDeviceIds);
  }

  // ---------------------------------------------------------------------------
  // Constants
  // ---------------------------------------------------------------------------

  /// Initial page size for a section refresh (Plan 32 §5: six sessions).
  static const int _firstPageSize = 6;

  /// Page size for "load more" (Plan 32 §5: ten additional sessions).
  static const int _nextPageSize = 10;
}
