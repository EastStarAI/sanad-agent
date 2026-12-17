import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sanad_client/features/conversations/data/persistence/shared_preferences_composer_outbox_persistence.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/stores/composer_outbox.dart';

class _FakePersistence implements ComposerOutboxPersistence {
  List<ComposerOutboxEntry> stored = [];
  int saves = 0;

  @override
  Future<List<ComposerOutboxEntry>> load() async => List.of(stored);

  @override
  Future<void> save(List<ComposerOutboxEntry> entries) async {
    stored = List.of(entries);
    saves += 1;
  }
}

void main() {
  late _FakePersistence persistence;
  late ComposerOutbox outbox;
  final now = DateTime.utc(2026, 12, 17, 10);

  setUp(() {
    persistence = _FakePersistence();
    outbox = ComposerOutbox(persistence: persistence);
  });

  test('beginLocalSend journals in memory synchronously and marks the draft', () {
    final marked = <String>[];
    outbox.onDraftPendingMarker = (deviceId, sessionId, requestId) => marked.add(requestId);

    outbox.beginLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'r1', text: 'hi', now: now);

    expect(outbox.hasLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'r1'), isTrue);
    expect(marked, ['r1']);
    expect(outbox.entryFor('r1')!.state, ComposerOutboxState.sending);
  });

  test('ordered durable write is enqueued immediately and flush persists', () async {
    outbox.beginLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'r1', text: 'hi', now: now);
    await outbox.flush();
    expect(persistence.saves, greaterThanOrEqualTo(1));
    expect(persistence.stored.single.requestId, 'r1');
  });

  test('hydrate restores a persisted sending entry before any consumer resolves', () async {
    persistence.stored = [
      ComposerOutboxEntry(
        deviceId: 'd1',
        sessionId: 's1',
        requestId: 'r1',
        text: 'hi',
        state: ComposerOutboxState.sending,
        shownAt: now,
      ),
    ];
    await outbox.hydrate();
    expect(outbox.hasLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'r1'), isTrue);
    expect(outbox.entryFor('r1')!.text, 'hi');
  });

  test('retire removes the entry after the canonical echo', () async {
    outbox.beginLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'r1', text: 'hi', now: now);
    outbox.retire(requestId: 'r1', finalState: ComposerOutboxState.sent);
    expect(outbox.hasLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'r1'), isFalse);
    await outbox.flush();
    expect(persistence.stored, isEmpty);
  });

  test('global cap evicts oldest entries first', () async {
    for (var i = 0; i < ComposerOutbox.globalCap + 3; i++) {
      outbox.beginLocalSend(
        deviceId: 'd1',
        sessionId: 's$i',
        requestId: 'r$i',
        text: 't$i',
        now: now.add(Duration(seconds: i)),
      );
    }
    expect(outbox.entries.length, ComposerOutbox.globalCap);
    expect(outbox.entryFor('r0'), isNull);
    expect(outbox.entryFor('r${ComposerOutbox.globalCap + 2}'), isNotNull);
  });

  test('only authoritative session deletion retires a session entries', () async {
    outbox.beginLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'r1', text: 'hi', now: now);
    outbox.retireSession('d1', 's1');
    expect(outbox.entries, isEmpty);
  });

  test('no entry is created for an ineligible send', () async {
    expect(outbox.hasLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'none'), isFalse);
  });

  test('shared preferences persistence restores the journal after a restart', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final first = ComposerOutbox(persistence: SharedPreferencesComposerOutboxPersistence(prefs));
    first.beginLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'r1', text: 'persisted', now: now);
    await first.flush();
    first.dispose();

    final second = ComposerOutbox(persistence: SharedPreferencesComposerOutboxPersistence(prefs));
    await second.hydrate();
    expect(second.entryFor('r1')!.text, 'persisted');
    expect(second.entryFor('r1')!.state, ComposerOutboxState.sending);
    second.dispose();
  });

  test('failure-answer classification keeps the row; a plain error refusal withdraws it', () {
    CanonicalEvent event({required EventKind kind, EventStatus status = EventStatus.done, Map<String, dynamic>? metadata}) =>
        CanonicalEvent(
          id: 'e1',
          kind: kind,
          status: status,
          text: 'x',
          timestamp: now,
          sessionId: 's1',
          metadata: {'request_id': 'r1', ...?metadata},
        );

    expect(
      ComposerOutbox.isProvenPreAcceptRefusal(
        event(kind: EventKind.finalAnswer, metadata: const {'failure_answer': true, 'origin_message_id': 'm1'}),
      ),
      isFalse,
    );
    expect(
      ComposerOutbox.isProvenPreAcceptRefusal(
        event(kind: EventKind.finalAnswer, metadata: const {'origin_message_id': 'm1'}),
      ),
      isFalse,
    );
    expect(
      ComposerOutbox.isProvenPreAcceptRefusal(event(kind: EventKind.error, status: EventStatus.error)),
      isTrue,
    );
  });

  group('history completeness', () {
    CanonicalEvent row(String requestId, {required DateTime at, Map<String, dynamic>? metadata}) => CanonicalEvent(
      id: 'user_$requestId',
      kind: EventKind.userMessage,
      status: EventStatus.done,
      text: 'hi',
      timestamp: at,
      sessionId: 's1',
      metadata: {'request_id': requestId, 'input_kind': 'root_turn', ...?metadata},
    );

    test('a durable row in history retires the sending entry', () async {
      outbox.beginLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'r1', text: 'hi', now: now);
      final withdrawn = outbox.settleHistoryPage(
        deviceId: 'd1',
        sessionId: 's1',
        events: [row('r1', at: now)],
        hasMore: false,
        hasNewer: false,
      );
      expect(withdrawn, isEmpty);
      expect(outbox.hasLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'r1'), isFalse);
      expect(outbox.entryFor('r1'), isNull);
    });

    test('a partial page without the request keeps the entry sending', () async {
      outbox.beginLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'r1', text: 'hi', now: now);
      final withdrawn = outbox.settleHistoryPage(
        deviceId: 'd1',
        sessionId: 's1',
        events: [row('other', at: now.subtract(const Duration(hours: 1)))],
        hasMore: true,
        hasNewer: false,
      );
      expect(withdrawn, isEmpty);
      expect(outbox.entryFor('r1')!.state, ComposerOutboxState.sending);
    });

    test('an exhausted page whose oldest row predates shownAt proves absence', () async {
      outbox.beginLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'r1', text: 'hi', now: now);
      final withdrawn = outbox.settleHistoryPage(
        deviceId: 'd1',
        sessionId: 's1',
        events: [row('older', at: now.subtract(const Duration(hours: 1)))],
        hasMore: false,
        hasNewer: false,
      );
      expect(withdrawn, ['r1']);
      expect(outbox.entryFor('r1')!.state, ComposerOutboxState.failed);
    });

    test('an exhausted page whose oldest row does not predate shownAt fails closed', () async {
      outbox.beginLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'r1', text: 'hi', now: now);
      final withdrawn = outbox.settleHistoryPage(
        deviceId: 'd1',
        sessionId: 's1',
        events: [row('newer', at: now.add(const Duration(seconds: 5)))],
        hasMore: false,
        hasNewer: false,
      );
      expect(withdrawn, isEmpty);
      expect(outbox.entryFor('r1')!.state, ComposerOutboxState.sending);
    });

    test('settlement never touches another device or session entry', () async {
      outbox.beginLocalSend(deviceId: 'd2', sessionId: 's2', requestId: 'r1', text: 'hi', now: now);
      outbox.settleHistoryPage(
        deviceId: 'd1',
        sessionId: 's1',
        events: [row('r1', at: now), row('old', at: now.subtract(const Duration(hours: 1)))],
        hasMore: false,
        hasNewer: false,
      );
      expect(outbox.entryFor('r1')!.state, ComposerOutboxState.sending);
    });
  });

  test('retire and markFailed touch only the scoped device and session', () async {
    outbox.beginLocalSend(deviceId: 'd1', sessionId: 's1', requestId: 'r1', text: 'one', now: now);
    outbox.beginLocalSend(deviceId: 'd2', sessionId: 's2', requestId: 'r1', text: 'two', now: now);

    outbox.markFailed('r1', deviceId: 'd1', sessionId: 's1');
    expect(outbox.entriesForSession('d1', 's1').single.state, ComposerOutboxState.failed);
    expect(outbox.entriesForSession('d2', 's2').single.state, ComposerOutboxState.sending);

    outbox.retire(requestId: 'r1', deviceId: 'd1', sessionId: 's1');
    expect(outbox.entriesForSession('d1', 's1'), isEmpty);
    expect(outbox.entriesForSession('d2', 's2').single.state, ComposerOutboxState.sending);
  });
}
