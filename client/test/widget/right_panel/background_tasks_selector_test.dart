import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_projection.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_tab_host.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Holds the state and publishes it on a stream, like the real cubit: the
/// selector watches the stream, not a parent widget rebuild.
class _FakeMessagesCubit extends Fake implements SessionMessagesCubit {
  _FakeMessagesCubit(this._state);

  final _states = StreamController<SessionMessagesState>.broadcast();
  SessionMessagesState _state;

  @override
  SessionMessagesState get state => _state;

  @override
  Stream<SessionMessagesState> get stream => _states.stream;

  void publish(SessionMessagesState next) {
    _state = next;
    _states.add(next);
  }
}

CanonicalEvent movedCall({
  required String taskId,
  required String toolCallId,
  DateTime? at,
}) {
  final movedAt = at ?? DateTime.utc(2026, 1, 1, 12);
  return CanonicalEvent(
    id: 'tool-$taskId',
    kind: EventKind.toolCall,
    status: EventStatus.done,
    timestamp: movedAt,
    toolCallId: toolCallId,
    tool: {
      'name': 'shell_execute',
      'input': {'command': 'sleep 10'},
      'output': 'partial output',
    },
    metadata: {
      'background': {
        'state': 'running',
        'task_id': taskId,
        'moved_at': movedAt.toIso8601String(),
      },
    },
  );
}

CanonicalEvent streamedText(String text, int index) => CanonicalEvent(
  id: 'text-$index',
  kind: EventKind.finalAnswer,
  status: EventStatus.running,
  timestamp: DateTime.utc(2026, 1, 1, 12, 0, index),
  text: text,
);

DeviceSuspendedRequest pendingAskUser(String toolCallId) =>
    DeviceSuspendedRequest.fromJson({
      'request_id': 'req-1',
      'session_id': 'session-1',
      'tool_call_id': toolCallId,
      'tool_name': 'ask_user',
      'permission_class': 'user_interaction',
      'scope': 'once',
      'tool_input': {
        'questions': [
          {'question': 'Continue?', 'options': <String>[]},
        ],
      },
    });

void main() {
  testWidgets('a streamed text delta neither rebuilds nor re-projects the background tab', (
    tester,
  ) async {
    final projection = BackgroundTasksProjection();
    final cubit = _FakeMessagesCubit(
      SessionMessagesState(messages: [movedCall(taskId: 'task-a', toolCallId: 'call-a')]),
    );
    addTearDown(cubit._states.close);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BlocProvider<SessionMessagesCubit>.value(
          value: cubit,
          child: Scaffold(body: BackgroundTasksTabHost(projection: projection)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    BackgroundTasksTab tab() =>
        tester.widget<BackgroundTasksTab>(find.byType(BackgroundTasksTab));
    final before = tab();
    expect(projection.projectionCount, 1);

    // A streamed delta: the store publishes a new list, the view is equal.
    cubit.publish(
      cubit.state.copyWith(
        messages: [...cubit.state.messages, streamedText('hello', 1)],
      ),
    );
    await tester.pumpAndSettle();
    expect(
      identical(tab(), before),
      isTrue,
      reason: 'a text delta changes no background task, so the tab is not rebuilt',
    );
    expect(
      projection.projectionCount,
      1,
      reason: 'the projection is gated on background and pending changes, not run on every emission',
    );

    // A new waiting card is a pending change: it projects again.
    cubit.publish(
      cubit.state.copyWith(pendingSuspendedRequests: [pendingAskUser('call-a')]),
    );
    await tester.pumpAndSettle();
    expect(projection.projectionCount, 2);

    // A real background change still rebuilds it.
    cubit.publish(
      cubit.state.copyWith(
        messages: [
          ...cubit.state.messages,
          movedCall(
            taskId: 'task-b',
            toolCallId: 'call-b',
            at: DateTime.utc(2026, 1, 1, 12, 2),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(identical(tab(), before), isFalse);
    expect(find.byKey(const Key('background_task_task-b')), findsOneWidget);
    expect(projection.projectionCount, 3);
  });

  testWidgets('awaiting_user row moves to running and done live through the projection gate', (
    tester,
  ) async {
    final projection = BackgroundTasksProjection();
    final awaiting = CanonicalEvent(
      id: 'tool-task-w',
      kind: EventKind.toolCall,
      status: EventStatus.done,
      timestamp: DateTime.utc(2026, 1, 1, 12),
      toolCallId: 'call-w',
      tool: const {'name': 'system_ask_user', 'output': 'waiting'},
      metadata: const {
        'background': {
          'state': 'awaiting_user',
          'task_id': 'task-w',
        },
      },
    );
    final cubit = _FakeMessagesCubit(
      SessionMessagesState(
        messages: [awaiting],
        pendingSuspendedRequests: [pendingAskUser('call-w')],
      ),
    );
    addTearDown(cubit._states.close);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BlocProvider<SessionMessagesCubit>.value(
          value: cubit,
          child: Scaffold(body: BackgroundTasksTabHost(projection: projection)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('waiting_request_req-1')), findsOneWidget);
    expect(find.byKey(const Key('background_task_task-w')), findsNothing);
    expect(projection.projectionCount, 1);

    // Streamed text delta projects nothing.
    cubit.publish(
      cubit.state.copyWith(messages: [...cubit.state.messages, streamedText('hi', 1)]),
    );
    await tester.pumpAndSettle();
    expect(projection.projectionCount, 1);

    // Answered: card cleared and moved row transitions to running.
    final running = awaiting.copyWith(
      metadata: const {
        'background': {'state': 'running', 'task_id': 'task-w'},
      },
    );
    cubit.publish(
      cubit.state.copyWith(
        messages: [running, cubit.state.messages.last],
        pendingSuspendedRequests: const [],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('background_task_title_task-w')), findsOneWidget);
    expect(find.text('Waiting for you'), findsNothing);
    expect(projection.projectionCount, 2);

    // Settled: background_result flips the row to Finished live.
    cubit.publish(
      cubit.state.copyWith(
        messages: [
          ...cubit.state.messages,
          CanonicalEvent(
            id: 'background:task-w',
            kind: EventKind.informational,
            status: EventStatus.done,
            timestamp: DateTime.utc(2026, 1, 1, 12, 1),
            text: 'Background task task-w finished.',
            metadata: const {
              'origin_kind': 'background_result',
              'background_task_id': 'task-w',
              'background_task_status': 'done',
            },
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('background_task_task-w')),
      findsNothing,
      reason: 'a finished task leaves the list and stays in the conversation',
    );
    expect(projection.projectionCount, 3);
  });
}
