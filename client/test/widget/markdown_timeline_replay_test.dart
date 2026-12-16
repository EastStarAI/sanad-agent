import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_state.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_block_cache.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

CanonicalEvent _user({
  required String id,
  required String requestId,
  String? messageId,
  String? turnId,
  String? sessionId,
  bool steer = false,
}) {
  return CanonicalEvent(
    id: id,
    kind: EventKind.userMessage,
    text: id,
    timestamp: DateTime.utc(2026, 12, 17),
    sessionId: sessionId,
    metadata: {
      'request_id': requestId,
      if (messageId != null) 'message_id': messageId,
      if (turnId != null) 'turn_id': turnId,
      if (steer) 'steer': true,
    },
  );
}

CanonicalEvent _answer({
  required String id,
  required String text,
  required String turnId,
  String? messageId,
  EventStatus status = EventStatus.done,
  bool supersededBySteer = false,
  Map<String, dynamic>? extra,
}) {
  return CanonicalEvent(
    id: id,
    kind: EventKind.finalAnswer,
    status: status,
    text: text,
    timestamp: DateTime.utc(2026, 12, 17),
    sessionId: 'session-1',
    metadata: {
      'turn_id': turnId,
      if (messageId != null) 'message_id': messageId,
      if (supersededBySteer) 'superseded_by_steer': true,
      ...?extra,
    },
  );
}

Future<void> _pumpRows(
  WidgetTester tester, {
  required List<CanonicalEvent> events,
  required MarkdownRenderProbe probe,
  MarkdownBlockCache? cache,
  String scopeKey = 'device-1|session-1|0|user-1',
}) {
  return tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          width: 500,
          child: MarkdownRenderScope(
            scopeKey: scopeKey,
            probe: probe,
            cache: cache,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final event in events)
                  EventTile(
                    key: ValueKey(event.id),
                    event: event,
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  test('interior terminal insertion under its root keeps canonical order', () {
    final state = ConversationState();
    state.setHistory([
      _user(
        id: 'root-1',
        requestId: 'request-1',
        messageId: 'msg-1',
        turnId: 'turn-1',
        sessionId: 'session-1',
      ),
      _user(
        id: 'root-2',
        requestId: 'request-2',
        messageId: 'msg-2',
        turnId: 'turn-2',
        sessionId: 'session-1',
      ),
    ]);
    state.apply(
      _answer(
        id: 'answer_step-1',
        text: 'First turn answer.',
        turnId: 'turn-1',
        messageId: 'msg-1-answer',
      ),
    );
    expect(
      state.events.map((event) => event.id),
      ['root-1', 'answer_step-1', 'root-2'],
      reason: 'terminal inserts under its own root ahead of a later root',
    );
  });

  testWidgets('interior terminal rows keep canonical order, keys, and isolated state', (
    tester,
  ) async {
    final events = <CanonicalEvent>[
      _user(
        id: 'root-1',
        requestId: 'request-1',
        messageId: 'msg-1',
        turnId: 'turn-1',
        sessionId: 'session-1',
      ),
      _answer(
        id: 'answer_step-1',
        text: 'Shared paragraph.\n\nFirst turn tail.',
        turnId: 'turn-1',
        messageId: 'msg-1-answer',
      ),
      _user(
        id: 'root-2',
        requestId: 'request-2',
        messageId: 'msg-2',
        turnId: 'turn-2',
        sessionId: 'session-1',
      ),
      _answer(
        id: 'answer_step-2',
        text: 'Shared paragraph.\n\nSecond turn tail.',
        turnId: 'turn-2',
        messageId: 'msg-2-answer',
      ),
    ];
    final probe = MarkdownRenderProbe();
    final cache = MarkdownBlockCache(probe: probe);

    await _pumpRows(tester, events: events, probe: probe, cache: cache);

    final tiles = tester.widgetList<EventTile>(find.byType(EventTile)).toList();
    expect(tiles.map((tile) => tile.event.id).toList(), [
      'root-1',
      'answer_step-1',
      'root-2',
      'answer_step-2',
    ]);
    expect(
      find.byKey(const Key('assistant_message_body:answer_step-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('assistant_message_body:answer_step-2')),
      findsOneWidget,
    );

    // Duplicate equal blocks share parse data across rows but keep identity.
    final sharedEntries = cache.entries
        .where((entry) => entry.source == 'Shared paragraph.')
        .toList();
    expect(sharedEntries, hasLength(1));
    expect(sharedEntries.single.cloneCount, 2);
    final duplicates = find.byWidgetPredicate(
      (widget) =>
          widget is RichText &&
          widget.text.toPlainText() == 'Shared paragraph.',
    );
    expect(duplicates, findsNWidgets(2));
    expect(
      identical(
        tester.widget<RichText>(duplicates.at(0)),
        tester.widget<RichText>(duplicates.at(1)),
      ),
      isFalse,
    );

    // Reorder/unrelated update keeps earlier turn rows and texts intact.
    final updated = [
      events[0],
      events[1],
      events[2],
      events[3].copyWith(text: 'Shared paragraph.\n\nSecond turn changed.'),
    ];
    await _pumpRows(tester, events: updated, probe: probe, cache: cache);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is RichText &&
            widget.text.toPlainText().contains('First turn tail.'),
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is RichText &&
            widget.text.toPlainText().contains('Second turn changed.'),
      ),
      findsOneWidget,
    );
  });

  test('scoped replay retains earlier-turn rows after the boundary', () {
    final state = ConversationState();
    state.setHistory([
      _user(
        id: 'user-1',
        requestId: 'request-1',
        messageId: 'msg-1',
        turnId: 'turn-1',
        sessionId: 'session-1',
      ),
      _user(
        id: 'user-2',
        requestId: 'request-2',
        messageId: 'msg-2',
        turnId: 'turn-2',
        sessionId: 'session-1',
      ),
      _answer(
        id: 'answer-1',
        text: 'First turn answer stays.',
        turnId: 'turn-1',
        messageId: 'msg-1-answer',
      ),
      _answer(
        id: 'answer-2',
        text: 'Second turn answer superseded.',
        turnId: 'turn-2',
        messageId: 'msg-2-answer',
      ),
    ]);

    final changed = state.hideSupersededTail(
      sessionId: 'session-1',
      targetRequestId: 'request-2',
      turnId: 'turn-2',
      messageId: 'msg-2',
    );
    expect(changed, isTrue);
    expect(
      state.events.map((event) => event.id),
      ['user-1', 'answer-1'],
      reason: 'earlier turn rows after the boundary are retained',
    );
    expect(state.events[1].text, 'First turn answer stays.');
  });

  testWidgets('replayed retained rows render exact text and scoped handoff', (
    tester,
  ) async {
    final state = ConversationState();
    state.setHistory([
      _user(
        id: 'user-1',
        requestId: 'request-1',
        messageId: 'msg-1',
        turnId: 'turn-1',
        sessionId: 'session-1',
      ),
      _answer(
        id: 'answer-1',
        text: 'Retained first answer.\n\nShared block.',
        turnId: 'turn-1',
        messageId: 'msg-1-answer',
      ),
    ]);
    final retained = state.events;
    final probe = MarkdownRenderProbe();
    final cache = MarkdownBlockCache(probe: probe);
    await _pumpRows(tester, events: retained, probe: probe, cache: cache);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is RichText &&
            widget.text.toPlainText() == 'Retained first answer.',
      ),
      findsOneWidget,
    );

    // Scope change clears the handoff without changing the row identity.
    final otherScopeProbe = MarkdownRenderProbe();
    await _pumpRows(
      tester,
      events: retained,
      probe: otherScopeProbe,
      cache: cache,
      scopeKey: 'device-1|session-1|0|user-2',
    );
    expect(cache.entryCount, greaterThan(0));
    expect(otherScopeProbe.parseCalls, greaterThan(0));
    expect(
      find.byKey(const Key('assistant_message_body:answer-1')),
      findsOneWidget,
    );
  });

  testWidgets('fork uses canonical durable identities only', (tester) async {
    final forkable = _answer(
      id: 'answer-1',
      text: 'Durable answer.',
      turnId: 'turn-1',
      messageId: 'msg-1-answer',
    );
    final thought = CanonicalEvent(
      id: 'thinking_step-1',
      kind: EventKind.thinking,
      status: EventStatus.done,
      text: 'Thought text.',
      timestamp: DateTime.utc(2026, 12, 17),
      metadata: const {'turn_id': 'turn-1'},
    );
    final superseded = _answer(
      id: 'answer-2',
      text: 'Superseded answer.',
      turnId: 'turn-2',
      messageId: 'msg-2-answer',
      supersededBySteer: true,
    );
    expect(forkable.isForkableFinalAnswer, isTrue);
    expect(thought.isForkableFinalAnswer, isFalse);
    expect(superseded.isForkableFinalAnswer, isFalse);

    final probe = MarkdownRenderProbe();
    await _pumpRows(tester, events: [forkable], probe: probe);
    expect(
      find.byKey(const Key('assistant_message_body:answer-1')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('fork_conversation_button')), findsNothing);
  });

  testWidgets('renderer owns no timeline scroll or animation widget', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    await _pumpRows(
      tester,
      events: [
        _answer(
          id: 'answer-1',
          text: 'First paragraph.\n\nSecond paragraph with `inline`.',
          turnId: 'turn-1',
          messageId: 'msg-1-answer',
        ),
      ],
      probe: probe,
    );
    final body = find.byKey(const Key('assistant_message_body:answer-1'));
    expect(
      find.descendant(of: body, matching: find.byType(Scrollable)),
      findsNothing,
    );
    expect(
      find.descendant(of: body, matching: find.byType(TickerProvider)),
      findsNothing,
    );
  });
}
