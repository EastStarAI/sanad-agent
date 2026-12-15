import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/conversation_client.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_preferences_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';

/// Issue #521: a resume/reconnect refresh of the open conversation reuses the
/// existing delayed-loading timer, overlay error flag, and retry entry point.
void main() {
  test('a resume refresh shows the delayed indicator only after 300 ms and clears on settle', () {
    fakeAsync((async) {
      final h = _Harness();
      try {
        h.selectSession(async);
        h.repository.emitResync(h.agent);
        async.flushMicrotasks();
        expect(h.repository.awaitedAgentIds, [h.agent.id]);
        expect(h.repository.awaitedSessionIds, [h.session.id]);
        expect(h.messagesCubit.state.showDelayedLoading, isFalse);
        expect(h.messagesCubit.state.historyLoadError, isNull);

        async.elapse(const Duration(milliseconds: 299));
        expect(h.messagesCubit.state.showDelayedLoading, isFalse);
        async.elapse(const Duration(milliseconds: 1));
        expect(h.messagesCubit.state.showDelayedLoading, isTrue);

        h.repository.awaitCompleters.single.complete();
        async.flushMicrotasks();
        expect(h.messagesCubit.state.showDelayedLoading, isFalse);
        expect(h.messagesCubit.state.historyLoadError, isNull);

        async.elapse(const Duration(milliseconds: 300));
        expect(h.messagesCubit.state.showDelayedLoading, isFalse);
      } finally {
        h.dispose(async);
      }
    });
  });

  test('a resume refresh that settles within 300 ms leaves showDelayedLoading false', () {
    fakeAsync((async) {
      final h = _Harness();
      try {
        h.selectSession(async);
        h.repository.emitResync(h.agent);
        async.flushMicrotasks();
        h.repository.awaitCompleters.single.complete();
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 100));
        expect(h.messagesCubit.state.showDelayedLoading, isFalse);

        async.elapse(const Duration(milliseconds: 300));
        expect(h.messagesCubit.state.showDelayedLoading, isFalse);
      } finally {
        h.dispose(async);
      }
    });
  });

  test('a failed resume refresh sets historyLoadError and retry delegates to the reconcile-tail source', () {
    fakeAsync((async) {
      final h = _Harness();
      try {
        h.selectSession(async);
        h.repository.emitResync(h.agent);
        async.flushMicrotasks();
        h.repository.awaitCompleters.single.completeError(StateError('refresh failed'));
        async.flushMicrotasks();
        expect(h.messagesCubit.state.historyLoadError, 'Could not load this conversation.');
        expect(h.messagesCubit.state.showDelayedLoading, isFalse);

        h.messagesCubit.retryHistoryLoad();
        async.flushMicrotasks();
        expect(h.repository.retriedAgentIds, [h.agent.id]);
        expect(h.repository.retriedSessionIds, [h.session.id]);
        expect(h.repository.awaitedSessionIds, [h.session.id]);
        expect(h.messagesCubit.state.historyLoadError, isNull);
        expect(h.messagesCubit.state.showDelayedLoading, isFalse);

        async.elapse(const Duration(milliseconds: 300));
        expect(h.messagesCubit.state.showDelayedLoading, isTrue);
        h.repository.retryCompleters.single.complete();
        async.flushMicrotasks();
        expect(h.messagesCubit.state.showDelayedLoading, isFalse);
        expect(h.messagesCubit.state.historyLoadError, isNull);

        h.messagesCubit.retryHistoryLoad();
        async.flushMicrotasks();
        expect(h.repository.retryCompleters, hasLength(2));
        h.repository.retryCompleters.last.completeError(StateError('retry failed'));
        async.flushMicrotasks();
        expect(h.messagesCubit.state.historyLoadError, 'Could not load this conversation.');
        expect(h.messagesCubit.state.showDelayedLoading, isFalse);
      } finally {
        h.dispose(async);
      }
    });
  });

  test('a resume refresh ignores non-matching agents, no active session, and in-flight navigation', () {
    fakeAsync((async) {
      final h = _Harness();
      try {
        h.repository.emitResync(h.agent);
        async.flushMicrotasks();
        expect(h.repository.awaitedSessionIds, isEmpty);
        expect(h.messagesCubit.state.showDelayedLoading, isFalse);

        h.selectSession(async);
        h.repository.emitResync(h.agent.copyWith(id: 'other-agent'));
        async.flushMicrotasks();
        expect(h.repository.awaitedSessionIds, isEmpty);

        final pendingNavigation = Completer<void>();
        h.repository.pendingHistoryLoad = pendingNavigation;
        final other = Session(
          id: 'session-2',
          title: 'Session 2',
          deviceId: h.agent.id,
          createdAt: DateTime(2026, 1, 2),
          updatedAt: DateTime(2026, 1, 2),
        );
        unawaited(h.sessionCubit.selectSession(other));
        async.flushMicrotasks();
        expect(h.messagesCubit.state.requestedSessionId, other.id);
        h.repository.emitResync(h.agent);
        async.flushMicrotasks();
        expect(h.repository.awaitedSessionIds, isEmpty);

        // The existing navigation timer still renders; the resume hook neither
        // replaces it nor widens the overlay.
        async.elapse(const Duration(milliseconds: 300));
        expect(h.messagesCubit.state.showDelayedLoading, isTrue);
        pendingNavigation.complete();
        async.flushMicrotasks();
        expect(h.messagesCubit.state.activeSessionId, other.id);
        expect(h.messagesCubit.state.requestedSessionId, isNull);
        expect(h.messagesCubit.state.showDelayedLoading, isFalse);
      } finally {
        h.dispose(async);
      }
    });
  });

  test('a stale resume refresh token cannot clear or overwrite a newer attempt', () {
    fakeAsync((async) {
      final h = _Harness();
      try {
        h.selectSession(async);
        h.repository.emitResync(h.agent);
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 300));
        expect(h.messagesCubit.state.showDelayedLoading, isTrue);

        h.repository.emitResync(h.agent);
        async.flushMicrotasks();
        expect(h.repository.awaitCompleters, hasLength(2));
        h.repository.awaitCompleters.first.completeError(StateError('stale'));
        async.flushMicrotasks();
        expect(h.messagesCubit.state.showDelayedLoading, isTrue);
        expect(h.messagesCubit.state.historyLoadError, isNull);

        h.repository.awaitCompleters.last.complete();
        async.flushMicrotasks();
        expect(h.messagesCubit.state.showDelayedLoading, isFalse);
        expect(h.messagesCubit.state.historyLoadError, isNull);
      } finally {
        h.dispose(async);
      }
    });
  });

  test('closing the cubit cancels the resume timer and disposes the resync subscription', () {
    fakeAsync((async) {
      final h = _Harness();
      try {
        h.selectSession(async);
        h.repository.emitResync(h.agent);
        async.flushMicrotasks();
        expect(h.repository.awaitedSessionIds, hasLength(1));

        unawaited(h.messagesCubit.close());
        async.flushMicrotasks();
        expect(h.repository.hasResyncListener, isFalse);
        h.repository.emitResync(h.agent);
        async.elapse(const Duration(milliseconds: 300));
        expect(h.repository.awaitedSessionIds, hasLength(1));
        expect(async.pendingTimers, isEmpty);
      } finally {
        h.dispose(async);
      }
    });
  });
}

class _Harness {
  _Harness() {
    socket = FakeSanadSocketService()..setConnected(true);
    final agentRepository = FakeDeviceRepository();
    final agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    repository = _ResyncFakeRepository();
    agent = DeviceConfig(id: 'agent-1', name: 'Agent 1', isOnline: true);
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    session = Session(
      id: 'session-1',
      title: 'Session 1',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    repository.seedSessions(agent, [session]);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: repository,
    );
    messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: repository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
  }

  late final FakeSanadSocketService socket;
  late final _ResyncFakeRepository repository;
  late final TestDeviceCubit agentCubit;
  late final SessionCubit sessionCubit;
  late final SessionMessagesCubit messagesCubit;
  late final DeviceConfig agent;
  late final Session session;

  void selectSession(FakeAsync async) {
    unawaited(sessionCubit.selectSession(session));
    async.flushMicrotasks();
    expect(messagesCubit.state.activeSessionId, session.id);
    expect(messagesCubit.state.requestedSessionId, isNull);
  }

  void dispose(FakeAsync async) {
    if (!messagesCubit.isClosed) unawaited(messagesCubit.close());
    if (!sessionCubit.isClosed) unawaited(sessionCubit.close());
    if (!agentCubit.isClosed) unawaited(agentCubit.close());
    unawaited(repository.dispose());
    socket.dispose();
    async.flushMicrotasks();
  }
}

class _ResyncFakeRepository extends FakeConversationRepository
    implements ConversationResynchronizationSource, ConversationOpenHistoryRefreshSource {
  final StreamController<DeviceConfig> _resyncController = StreamController<DeviceConfig>.broadcast();
  final List<Completer<void>> awaitCompleters = [];
  final List<Completer<void>> retryCompleters = [];
  final List<String> awaitedAgentIds = [];
  final List<String> awaitedSessionIds = [];
  final List<String> retriedAgentIds = [];
  final List<String> retriedSessionIds = [];
  Completer<void>? pendingHistoryLoad;

  bool get hasResyncListener => _resyncController.hasListener;

  @override
  Stream<DeviceConfig> get resynchronizations => _resyncController.stream;

  @override
  Future<void> awaitOpenHistoryRefresh(DeviceConfig agent, String sessionId) {
    awaitedAgentIds.add(agent.id);
    awaitedSessionIds.add(sessionId);
    final completer = Completer<void>();
    awaitCompleters.add(completer);
    return completer.future;
  }

  @override
  Future<void> retryOpenConversationHistoryRefresh(DeviceConfig agent, String sessionId) {
    retriedAgentIds.add(agent.id);
    retriedSessionIds.add(sessionId);
    final completer = Completer<void>();
    retryCompleters.add(completer);
    return completer.future;
  }

  @override
  Future<List<CanonicalEvent>> loadSessionHistory(DeviceConfig agent, String sessionId) async {
    loadedHistorySessionIds.add(sessionId);
    final pending = pendingHistoryLoad;
    if (pending != null) await pending.future;
    return const [];
  }

  void emitResync(DeviceConfig agent) => _resyncController.add(agent);

  @override
  Future<void> dispose() async {
    if (!_resyncController.isClosed) {
      await _resyncController.close();
    }
    await super.dispose();
  }
}
