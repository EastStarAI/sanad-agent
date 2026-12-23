import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_projection.dart';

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

void main() {
  testWidgets('a streamed text delta does not rebuild the background tab', (tester) async {
    final cubit = _FakeMessagesCubit(
      SessionMessagesState(messages: [movedCall(taskId: 'task-a', toolCallId: 'call-a')]),
    );
    addTearDown(cubit._states.close);
    var builds = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider<SessionMessagesCubit>.value(
          value: cubit,
          child: BlocSelector<SessionMessagesCubit, SessionMessagesState, BackgroundTasksView>(
            selector: (state) =>
                BackgroundTasksView.fromState(state.messages),
            builder: (context, view) {
              builds++;
              return Text('${view.tasks.length}');
            },
          ),
        ),
      ),
    );
    expect(builds, 1);

    // A streamed delta: the store publishes a new list, the view is equal.
    cubit.publish(
      cubit.state.copyWith(
        messages: [...cubit.state.messages, streamedText('hello', 1)],
      ),
    );
    await tester.pumpAndSettle();
    expect(
      builds,
      1,
      reason: 'a text delta changes no background task, so nothing rebuilds',
    );

    // A real background change still rebuilds.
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
    expect(builds, 2);
  });
}
