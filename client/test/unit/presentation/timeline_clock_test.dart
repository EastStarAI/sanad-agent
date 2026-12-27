import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/timeline_clock.dart';

/// One moved call's first row: the turn that started it is over, so its event
/// is settled, and only the structured background block says whether the call
/// still runs or waits.
CanonicalEvent movedCall(String state) => CanonicalEvent(
  id: 'call-1',
  kind: EventKind.toolCall,
  status: EventStatus.done,
  timestamp: DateTime.utc(2026, 1, 1, 12),
  toolCallId: 'call-1',
  metadata: {
    'background': {'state': state, 'task_id': 'task-1'},
  },
  tool: const {
    'name': 'shell_execute',
    'input': {'command': 'sleep 100'},
    'output': 'partial output',
  },
);

void main() {
  for (final state in const ['running', 'awaiting_user']) {
    test('the clock ticks while a moved $state call is live after the reply ended', () {
      fakeAsync((async) {
        final start = DateTime.utc(2026, 1, 1, 12);
        // The production clock with its own one-second timer; the test only
        // supplies the time source, it never sets the notifier.
        final clock = TimelineClock(now: () => start.add(async.elapsed));
        addTearDown(clock.dispose);

        // Foreground work ended: no activity eligibility, no running event.
        clock.syncForActivity(
          activityEligible: false,
          messages: [movedCall(state)],
        );
        expect(async.periodicTimerCount, 1);
        final before = clock.notifier.value;

        async.elapse(const Duration(seconds: 2));

        expect(clock.notifier.value, before.add(const Duration(seconds: 2)));
      });
    });
  }

  test('the clock stops once no background call is left', () {
    fakeAsync((async) {
      final clock = TimelineClock();
      addTearDown(clock.dispose);

      clock.syncForActivity(
        activityEligible: false,
        messages: [movedCall('delivered')],
      );
      expect(async.periodicTimerCount, 0);

      clock.syncForActivity(
        activityEligible: false,
        messages: [movedCall('running')],
      );
      expect(async.periodicTimerCount, 1);

      clock.syncForActivity(
        activityEligible: false,
        messages: [movedCall('delivered')],
      );
      expect(async.periodicTimerCount, 0);
    });
  });
}
