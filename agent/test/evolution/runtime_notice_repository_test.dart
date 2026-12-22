/// Card 63 rework 1 D6: runtime-notice writes join an aggregate transaction
/// when one is open and otherwise take card 184's bounded `BEGIN` retry, so a
/// notice and the work item it describes can never commit apart.
library;

import 'dart:io';

import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/busy_retry_policy.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/runtime_notice_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

void main() {
  useIsolatedSanadTestHome();

  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late RuntimeNoticeRepository notices;
  late String sessionId;

  setUp(() {
    state = AgentStateDatabase();
    getIt.registerSingleton<AgentStateDatabase>(state);
    runtime = PersistedRuntimeStateRepository.fromState(state);
    notices = runtime.notices;
    sessionId = SessionManager().createSession('model-63').sessionId;
  });

  tearDown(() {
    state.dispose();
  });

  void upsertNotice({String status = 'blocked'}) {
    notices.upsertNotice(
      sessionId: sessionId,
      requestId: 'req-owner',
      runId: 'run-owner',
      status: status,
      reason: 'auth',
      severity: 'error',
      title: 'Authentication failed',
      message: 'The API key is invalid.',
      actions: const ['stop', 'retry'],
    );
  }

  test('a busy notice upsert and clear retry the BEGIN once and then win',
      () {
    final path = state.databasePath;
    expect(path, isNotNull);
    final holder = sqlite3.open(path!)
      ..execute('PRAGMA busy_timeout = 50');
    addTearDown(holder.dispose);
    state.db.execute('PRAGMA busy_timeout = 50');

    final waits = <Duration>[];
    BusyRetryPolicy.defaultWait = (delay) {
      waits.add(delay);
      holder.execute('ROLLBACK');
    };
    addTearDown(() => BusyRetryPolicy.defaultWait = sleep);

    holder.execute('BEGIN IMMEDIATE');
    upsertNotice();
    expect(waits, [const Duration(milliseconds: 50)]);
    expect(notices.findNotice(sessionId)?.requestId, 'req-owner');

    waits.clear();
    holder.execute('BEGIN IMMEDIATE');
    notices.deleteNotice(sessionId);
    expect(waits, [const Duration(milliseconds: 50)]);
    expect(notices.findNotice(sessionId), isNull);
  });

  test('notice and owner work item roll back together or commit together',
      () {
    runtime.enqueueWorkItem(
      workItemId: 'work-owner',
      sessionId: sessionId,
      requestId: 'req-owner',
      state: SessionWorkState.running,
    );
    final before = runtime.findWorkItem('work-owner')!.state;

    expect(
      () => state.transaction((tx) {
        runtime.workItems.transitionWorkItemState(
          workItemId: 'work-owner',
          fromState: before,
          toState: SessionWorkState.blocked,
          transaction: tx,
        );
        upsertNotice();
        throw StateError('injected failure after both writes');
      }),
      throwsStateError,
    );
    expect(runtime.findWorkItem('work-owner')!.state, before);
    expect(notices.findNotice(sessionId), isNull);

    state.transaction((tx) {
      runtime.workItems.transitionWorkItemState(
        workItemId: 'work-owner',
        fromState: before,
        toState: SessionWorkState.blocked,
        transaction: tx,
      );
      upsertNotice();
    });
    expect(
      runtime.findWorkItem('work-owner')!.state,
      SessionWorkState.blocked,
    );
    expect(notices.findNotice(sessionId)?.requestId, 'req-owner');
  });
}
