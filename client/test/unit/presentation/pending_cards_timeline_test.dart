import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/utils/pending_cards_timeline.dart';

void main() {
  final tool = CanonicalEvent(
    id: 't1',
    kind: EventKind.toolCall,
    status: EventStatus.running,
    timestamp: DateTime.utc(2026, 12, 22, 10, 1),
    sessionId: 'session-1',
    toolCallId: 'call-1',
    tool: const {'name': 'shell_execute'},
  );
  final answer = CanonicalEvent(
    id: 'a1',
    kind: EventKind.finalAnswer,
    status: EventStatus.done,
    timestamp: DateTime.utc(2026, 12, 22, 10, 2),
    sessionId: 'session-1',
    text: 'Done',
  );
  final request = DeviceSuspendedRequest(
    requestId: 'perm-1',
    sessionId: 'session-1',
    toolCallId: 'call-1',
    toolName: 'shell_execute',
    permissionClass: 'shell_execution',
    scope: 'once',
    workspaceId: 'ws-1',
    workspaceName: 'repo',
    workspacePath: '/repo',
    toolInput: const {'command': 'echo 1'},
    tool: const {'name': 'shell_execute'},
  );

  test('answering a placed card keeps the anchor at its row boundary', () {
    final owner = PendingCardsTimeline()..apply([request]);
    final placed = owner.project([tool, answer], const [], activityEligible: false);
    final cardIndex = placed.indexWhere((item) => item.isPendingCards);
    expect(cardIndex, 1);

    // The reader's anchor sits on the card that is about to be answered.
    final kept = owner.projectKeepingAnchor(
      [tool, answer],
      placed,
      cardIndex,
      activityEligible: false,
    );
    owner.apply(const []);
    final answered = owner.projectKeepingAnchor(
      [tool, answer],
      kept.items,
      kept.anchorIndex,
      activityEligible: false,
    );

    expect(answered.items.any((item) => item.isPendingCards), isFalse);
    // The boundary stays where it was: nothing above it moves across it.
    expect(answered.anchorIndex, cardIndex);
    expect(answered.items[answered.anchorIndex].id, answer.id);
  });

  test('answering a card below the anchor keeps the same anchor row', () {
    final owner = PendingCardsTimeline()..apply([request]);
    final placed = owner.project([tool, answer], const [], activityEligible: false);
    final kept = owner.projectKeepingAnchor(
      [tool, answer],
      placed,
      0,
      activityEligible: false,
    );
    owner.apply(const []);
    final answered = owner.projectKeepingAnchor(
      [tool, answer],
      kept.items,
      kept.anchorIndex,
      activityEligible: false,
    );

    expect(answered.items.any((item) => item.isPendingCards), isFalse);
    expect(answered.items[answered.anchorIndex].id, tool.id);
  });
}
