import 'dart:async';

import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_workspace_coordinator.dart';
import 'package:sanad_client/features/devices/domain/device_preferences_repository.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

/// Owns per-session pending route selections, confirmed route revisions, and
/// deferred placeholder route context for [SessionMessagesCubit].
///
/// Device-level next-send maps stay owned by the cubit and are updated through
/// the supplied callbacks, matching the host cubit's preference ownership.
class SessionRouteContextCoordinator {
  final DeviceConfig? Function() getCurrentAgent;
  final IDevicePreferencesRepository preferencesRepository;
  final Map<String, String> nextMessageProviderByAgentId;
  final Map<String, String> nextMessageModelByAgentId;
  final Map<String, String> nextMessageThinkingByAgentId;
  final void Function(String deviceId, String? value, bool explicit) setThinking;

  final Map<String, String> _pendingRouteProviderBySessionId = {};
  final Map<String, String> _pendingRouteModelBySessionId = {};
  final Map<String, int> _confirmedRouteRevisionBySessionId = {};

  /// Sessions selected as an identity-only startup placeholder whose route
  /// context replacement was deferred until their authoritative summary.
  final Set<String> _deferredRouteContextSessionIds = {};

  SessionRouteContextCoordinator({
    required this.getCurrentAgent,
    required this.preferencesRepository,
    required this.nextMessageProviderByAgentId,
    required this.nextMessageModelByAgentId,
    required this.nextMessageThinkingByAgentId,
    required this.setThinking,
  });

  String? pendingProviderForSession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) {
      return null;
    }
    return _pendingRouteProviderBySessionId[sessionId];
  }

  String? pendingModelForSession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) {
      return null;
    }
    return _pendingRouteModelBySessionId[sessionId];
  }

  void replaceSessionRouteContext(String deviceId, Session? session) {
    final providerId = session?.modelProvider?.trim();
    final modelId = session?.model?.trim();
    final hasCompleteRoute = providerId?.isNotEmpty == true && modelId?.isNotEmpty == true;
    final hasAuthoritativeRouteRevision = session?.routeRevision != null;
    if (!hasCompleteRoute && !hasAuthoritativeRouteRevision && _isIdentityOnlySessionPlaceholder(session)) {
      // Startup may restore the selected session as an identity-only
      // placeholder before its authoritative summary/history arrives. It must
      // not erase the persisted device route during that transient window.
      final sessionId = session?.id;
      if (sessionId != null && sessionId.isNotEmpty) {
        _deferredRouteContextSessionIds.add(sessionId);
      }
      return;
    }
    if (session != null) {
      _deferredRouteContextSessionIds.remove(session.id);
    }

    void replace(Map<String, String> values, String? value) {
      final normalized = value?.trim();
      if (normalized == null || normalized.isEmpty) {
        values.remove(deviceId);
      } else {
        values[deviceId] = normalized;
      }
    }

    replace(nextMessageProviderByAgentId, providerId);
    replace(nextMessageModelByAgentId, modelId);
    setThinking(deviceId, session?.thinkingMode, true);
  }

  /// Completes a deferred placeholder replacement once the same session's
  /// authoritative summary arrives: the conversation's own stored thinking
  /// selection (or its absence) becomes the next-send value, in memory only.
  /// The device preference written by another conversation must never stand in
  /// for this conversation's stored pick after a Client restart. The route
  /// itself is confirmed by [syncConfirmedRouteFromSession].
  bool adoptDeferredSessionThinking(Session? session) {
    final agent = getCurrentAgent();
    if (agent == null || session == null || !_deferredRouteContextSessionIds.contains(session.id)) {
      return false;
    }
    final hasCompleteRoute =
        session.modelProvider?.trim().isNotEmpty == true && session.model?.trim().isNotEmpty == true;
    if (!hasCompleteRoute && session.routeRevision == null && _isIdentityOnlySessionPlaceholder(session)) {
      return false;
    }
    _deferredRouteContextSessionIds.remove(session.id);
    final stored = session.thinkingMode?.trim();
    final previous = nextMessageThinkingByAgentId[agent.id];
    if (stored == null || stored.isEmpty) {
      setThinking(agent.id, null, true);
    } else {
      setThinking(agent.id, stored, true);
    }
    return previous != nextMessageThinkingByAgentId[agent.id];
  }

  bool _isIdentityOnlySessionPlaceholder(Session? session) {
    final title = session?.title.trim();
    return title == 'Loading...' || title == 'Loading…';
  }

  void setPendingRouteSelection({
    required String sessionId,
    String? providerId,
    String? modelId,
  }) {
    final trimmedProviderId = providerId?.trim();
    final trimmedModelId = modelId?.trim();
    if (trimmedProviderId != null) {
      if (trimmedProviderId.isEmpty) {
        _pendingRouteProviderBySessionId.remove(sessionId);
      } else {
        _pendingRouteProviderBySessionId[sessionId] = trimmedProviderId;
      }
    }
    if (trimmedModelId != null) {
      if (trimmedModelId.isEmpty) {
        _pendingRouteModelBySessionId.remove(sessionId);
      } else {
        _pendingRouteModelBySessionId[sessionId] = trimmedModelId;
      }
    }
  }

  bool syncConfirmedRouteFromSession(Session? session) {
    final agent = getCurrentAgent();
    if (agent == null || session == null || !SessionWorkspaceCoordinator.sessionMatchesAgent(session, agent)) {
      return false;
    }
    var changed = false;
    final provider = session.modelProvider?.trim();
    final model = session.model?.trim();
    final routeRevision = session.routeRevision;
    final previousRevision = _confirmedRouteRevisionBySessionId[session.id];
    if (routeRevision != null && previousRevision != null && routeRevision < previousRevision) {
      return false;
    }
    if (routeRevision != null && routeRevision == previousRevision) {
      // A repeated authoritative snapshot is still allowed to repair a route
      // field lost from local projection during client reconstruction. It must
      // not overwrite a non-empty value because that may represent newer local
      // intent awaiting confirmation.
      if (provider != null && provider.isNotEmpty && nextMessageProviderByAgentId[agent.id]?.isNotEmpty != true) {
        nextMessageProviderByAgentId[agent.id] = provider;
        unawaited(preferencesRepository.setLastProvider(agent.id, provider));
        changed = true;
      }
      if (model != null && model.isNotEmpty && nextMessageModelByAgentId[agent.id]?.isNotEmpty != true) {
        nextMessageModelByAgentId[agent.id] = model;
        unawaited(preferencesRepository.setLastModel(agent.id, model));
        changed = true;
      }
      return changed;
    }
    final hadPendingSelection =
        _pendingRouteProviderBySessionId.containsKey(session.id) ||
        _pendingRouteModelBySessionId.containsKey(session.id);
    if (provider != null && provider.isNotEmpty && nextMessageProviderByAgentId[agent.id] != provider) {
      nextMessageProviderByAgentId[agent.id] = provider;
      unawaited(preferencesRepository.setLastProvider(agent.id, provider));
      changed = true;
    }
    if (model != null && model.isNotEmpty && nextMessageModelByAgentId[agent.id] != model) {
      nextMessageModelByAgentId[agent.id] = model;
      unawaited(preferencesRepository.setLastModel(agent.id, model));
      changed = true;
    }
    final isAuthoritativeConfirmation = routeRevision != null;
    if (isAuthoritativeConfirmation) {
      _confirmedRouteRevisionBySessionId[session.id] = routeRevision;
    }
    if (isAuthoritativeConfirmation && hadPendingSelection) {
      _pendingRouteProviderBySessionId.remove(session.id);
      _pendingRouteModelBySessionId.remove(session.id);
      changed = true;
    }
    return changed;
  }
}
