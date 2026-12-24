import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_command_gateway.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_commands.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/history_hydration_intent.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

import '../../mocks/mock_socket_service.dart';

/// Issue 516: the shared resume/reconnect reconciliation re-anchors the open
/// conversation at the durable tail through the real transport handler.
void main() {
  late FakeSanadSocketService socket;
  late SocketConversationCommandGateway gateway;
  late DeviceConversationStore store;
  late ConversationCommands commands;

  setUp(() {
    socket = FakeSanadSocketService()..setConnected(true);
    gateway = SocketConversationCommandGateway(
      config: DeviceConfig(id: 'agent-1', name: 'SanadAgent'),
      controller: socket,
    );
    store = DeviceConversationStore();
    commands = ConversationCommands(
      gateway: gateway,
      conversationStore: store,
      mapper: UnifiedDeviceMapper(),
    );
  });

  tearDown(() {
    gateway.dispose();
    store.dispose();
    socket.dispose();
  });

  void answer({
    required List<Map<String, dynamic>> rows,
    bool hasMore = false,
    String? nextCursor,
    bool hasNewer = false,
    String? nextNewerCursor,
    int? generation = 0,
    String? requestId,
    Map<String, dynamic> extra = const {},
  }) {
    final Map<String, dynamic> payload = requestId == null
        ? socket.capturedCommands.last['payload'] as Map<String, dynamic>
        : socket.capturedCommands
              .map((command) => command['payload'] as Map<String, dynamic>)
              .firstWhere((candidate) => candidate['request_id'] == requestId);
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'session_id': 'session-1',
        'page_kind': payload.containsKey('anchor_event_id')
            ? 'anchor'
            : payload.containsKey('cursor')
            ? 'older'
            : 'tail',
        'has_more': hasMore,
        if (nextCursor != null) 'next_cursor': nextCursor,
        'has_newer': hasNewer,
        if (nextNewerCursor != null) 'next_newer_cursor': nextNewerCursor,
        if (generation != null) 'displayed_history_generation': generation,
        'messages': rows,
        ...extra,
      },
    });
  }

  /// Loads 300 messages the way the app does: one tail page and two older pages.
  Future<void> loadWindow() async {
    final tail = commands.loadSessionHistory('session-1');
    answer(
      rows: [for (var id = 201; id <= 300; id++) _row(id)],
      hasMore: true,
      nextCursor: 'cursor-201',
    );
    await tail;

    final firstOlder = commands.loadOlderSessionHistory('session-1');
    answer(
      rows: [for (var id = 101; id <= 200; id++) _row(id)],
      hasMore: true,
      nextCursor: 'cursor-101',
    );
    await firstOlder;

    final secondOlder = commands.loadOlderSessionHistory('session-1');
    answer(
      rows: [for (var id = 1; id <= 100; id++) _row(id)],
      hasMore: true,
      nextCursor: 'cursor-1',
    );
    await secondOlder;
  }

  Future<void> reconcile({
    required List<Map<String, dynamic>> rows,
    bool hasMore = false,
    String? nextCursor,
    bool hasNewer = false,
    String? nextNewerCursor,
    int? generation = 0,
  }) async {
    final request = commands.loadSessionHistory(
      'session-1',
      intent: HistoryHydrationIntent.reconcileTail,
    );
    answer(
      rows: rows,
      hasMore: hasMore,
      nextCursor: nextCursor,
      hasNewer: hasNewer,
      nextNewerCursor: nextNewerCursor,
      generation: generation,
    );
    await request;
  }

  group('generation-gated reconcile', () {
    test('a middle-only rewrite resets even when both limits still match', () async {
      await loadWindow();
      expect(store.displayedHistoryGeneration, 0);

      // Same visible tip, same pagination shape: only a rewrite happened, and
      // only the generation can prove it.
      await reconcile(
        rows: [for (var id = 202; id <= 300; id++) _row(id)],
        hasMore: true,
        nextCursor: 'cursor-202',
        generation: 1,
      );

      expect(store.currentMessages, hasLength(99));
      expect(store.currentMessages.first.id, 'evt-202');
      expect(
        store.currentMessages.any((event) => event.id == 'evt-1'),
        isFalse,
        reason: 'a proven rewrite makes every retained row unverifiable',
      );
      expect(store.displayedHistoryGeneration, 1);
    });

    test('an add-only page keeps the window at the same generation', () async {
      await loadWindow();

      await reconcile(
        rows: [for (var id = 202; id <= 300; id++) _row(id), _row(301)],
        hasMore: true,
        nextCursor: 'cursor-202',
        generation: 0,
      );

      expect(store.currentMessages, hasLength(301));
      expect(store.currentMessages.first.id, 'evt-1');
      expect(store.historyNextCursor, 'cursor-1');
      expect(store.displayedHistoryGeneration, 0);
    });

    test('a gap inside the repair bound merges the bridged pages', () async {
      await loadWindow();

      final request = commands.loadSessionHistory(
        'session-1',
        intent: HistoryHydrationIntent.reconcileTail,
      );
      answer(
        rows: [for (var id = 301; id <= 400; id++) _row(id)],
        hasMore: true,
        nextCursor: 'cursor-301',
        generation: 0,
      );
      await Future<void>.delayed(Duration.zero);
      expect(socket.capturedCommands.last['payload']['cursor'], 'cursor-301');
      answer(
        rows: [for (var id = 201; id <= 300; id++) _row(id)],
        hasMore: true,
        nextCursor: 'cursor-201',
        generation: 0,
      );
      await request;

      expect(store.currentMessages, hasLength(400));
      expect(store.currentMessages.first.id, 'evt-1');
      expect(store.historyNextCursor, 'cursor-1');
      expect(store.displayedHistoryGeneration, 0);
    });

    test('a bridged gap whose pages disagree on the generation resets', () async {
      await loadWindow();

      final request = commands.loadSessionHistory(
        'session-1',
        intent: HistoryHydrationIntent.reconcileTail,
      );
      answer(
        rows: [for (var id = 401; id <= 500; id++) _row(id)],
        hasMore: true,
        nextCursor: 'cursor-401',
        generation: 0,
      );
      await Future<void>.delayed(Duration.zero);
      answer(
        rows: [for (var id = 301; id <= 400; id++) _row(id)],
        hasMore: true,
        nextCursor: 'cursor-301',
        generation: 0,
      );
      await Future<void>.delayed(Duration.zero);

      // A rewrite commits between the tail read and this bridge, so the slice
      // that finally touches the retained window describes a different state.
      // Folding it in would label mixed rows with the tail page's generation.
      answer(
        rows: [for (var id = 201; id <= 300; id++) _row(id)],
        hasMore: true,
        nextCursor: 'cursor-201',
        generation: 1,
      );
      await request;

      expect(store.currentMessages, hasLength(100));
      expect(store.currentMessages.first.id, 'evt-401');
      expect(store.currentMessages.last.id, 'evt-500');
      expect(store.historyNextCursor, 'cursor-401');
      expect(store.displayedHistoryGeneration, 0);
    });

    test('a gap past the repair bound resets instead of showing a hole', () async {
      await loadWindow();

      await reconcile(
        rows: [for (var id = 401; id <= 500; id++) _row(id)],
        hasMore: false,
        generation: 0,
      );

      expect(store.currentMessages, hasLength(100));
      expect(store.currentMessages.first.id, 'evt-401');
      expect(store.historyNextCursor, isNull);
    });

    test('a superseded reconcile never mutates the store', () async {
      await loadWindow();
      final before = store.currentMessages.map((event) => event.id).toList();

      final stale = commands.loadSessionHistory(
        'session-1',
        intent: HistoryHydrationIntent.reconcileTail,
      );
      final staleRequestId =
          (socket.capturedCommands.last['payload'] as Map)['request_id'] as String;
      // A navigation hydration supersedes the in-flight reconcile.
      final navigation = commands.loadSessionHistory('session-1');
      answer(
        rows: [for (var id = 202; id <= 300; id++) _row(id)],
        hasMore: true,
        nextCursor: 'cursor-202',
        generation: 5,
      );
      await navigation;
      answer(
        rows: [for (var id = 401; id <= 500; id++) _row(id)],
        hasMore: true,
        nextCursor: 'cursor-401',
        generation: 5,
        requestId: staleRequestId,
      );
      await stale;

      expect(store.currentMessages, hasLength(99));
      expect(store.currentMessages.first.id, 'evt-202');
      expect(store.currentMessages, isNot(equals(before)));
    });
  });

  group('unproven window revalidation (mixed versions)', () {
    Future<void> loadVersionlessWindow() async {
      final tail = commands.loadSessionHistory('session-1');
      answer(
        rows: [for (var id = 201; id <= 300; id++) _historyRow(id)],
        hasMore: true,
        nextCursor: 'cursor-201',
        generation: null,
      );
      await tail;
      final older = commands.loadOlderSessionHistory('session-1');
      answer(
        rows: [for (var id = 1; id <= 200; id++) _historyRow(id)],
        hasMore: false,
        generation: null,
      );
      await older;
      expect(store.displayedHistoryGeneration, isNull);
      expect(store.currentMessages, hasLength(300));
    }

    test('upgrades a restored window only from a matching authoritative range', () async {
      await loadVersionlessWindow();

      final request = commands.loadSessionHistory(
        'session-1',
        intent: HistoryHydrationIntent.reconcileTail,
      );
      answer(
        rows: [
          for (var id = 202; id <= 300; id++) _historyRow(id),
          _historyRow(301),
        ],
        hasMore: true,
        nextCursor: 'cursor-202',
        generation: 3,
      );
      await Future<void>.delayed(Duration.zero);

      // The window was restored from disk, so it carries no generation. Identity
      // overlap alone cannot prove it: the daemon's bounded range from the
      // oldest displayed row must report the same generation and reach the merge
      // boundary.
      expect(
        socket.capturedCommands.last['payload']['anchor_event_id'],
        _historyEventId(1),
      );
      answer(
        rows: [for (var id = 1; id <= 100; id++) _historyRow(id)],
        hasMore: true,
        nextCursor: 'cursor-1',
        hasNewer: true,
        nextNewerCursor: 'newer-100',
        generation: 3,
      );
      await Future<void>.delayed(Duration.zero);
      answer(
        rows: [for (var id = 101; id <= 200; id++) _historyRow(id)],
        hasNewer: true,
        nextNewerCursor: 'newer-200',
        generation: 3,
      );
      await Future<void>.delayed(Duration.zero);
      answer(
        rows: [for (var id = 201; id <= 300; id++) _historyRow(id)],
        generation: 3,
      );
      await request;

      expect(store.currentMessages, hasLength(301));
      expect(store.currentMessages.first.id, _historyEventId(1));
      expect(store.currentMessages.last.id, _historyEventId(301));
      expect(store.displayedHistoryGeneration, 3);

      // Proven once, the window carries the daemon's generation, so the next
      // reconnect compares generations and needs no range read at all.
      final issuedBefore = socket.capturedCommands.length;
      final second = commands.loadSessionHistory(
        'session-1',
        intent: HistoryHydrationIntent.reconcileTail,
      );
      answer(
        rows: [
          for (var id = 202; id <= 300; id++) _historyRow(id),
          _historyRow(301),
        ],
        hasMore: true,
        nextCursor: 'cursor-202',
        generation: 3,
      );
      await second;

      expect(socket.capturedCommands.length - issuedBefore, 1);
      expect(store.currentMessages, hasLength(301));
      expect(store.displayedHistoryGeneration, 3);
    });

    test('stops the provenance range at four reads and adopts the page', () async {
      // A 450-row restored window needs five 100-row reads to cover it, so the
      // fourth read still leaves the range short of the merge boundary.
      final tail = commands.loadSessionHistory('session-1');
      answer(
        rows: [for (var id = 401; id <= 450; id++) _historyRow(id)],
        hasMore: true,
        nextCursor: 'cursor-401',
        generation: null,
      );
      await tail;
      for (final range in [(301, 400), (201, 300), (101, 200), (1, 100)]) {
        final older = commands.loadOlderSessionHistory('session-1');
        answer(
          rows: [for (var id = range.$1; id <= range.$2; id++) _historyRow(id)],
          hasMore: range.$1 > 1,
          nextCursor: range.$1 > 1 ? 'cursor-${range.$1}' : null,
          generation: null,
        );
        await older;
      }
      expect(store.currentMessages, hasLength(450));
      expect(store.currentMessages.first.id, _historyEventId(1));

      final issuedBefore = socket.capturedCommands.length;
      final request = commands.loadSessionHistory(
        'session-1',
        intent: HistoryHydrationIntent.reconcileTail,
      );
      answer(
        rows: [
          for (var id = 351; id <= 450; id++) _historyRow(id),
          _historyRow(451),
        ],
        hasMore: true,
        nextCursor: 'cursor-351',
        generation: 3,
      );
      for (final range in [(1, 100), (101, 200), (201, 300), (301, 400)]) {
        await Future<void>.delayed(Duration.zero);
        answer(
          rows: [for (var id = range.$1; id <= range.$2; id++) _historyRow(id)],
          hasNewer: true,
          nextNewerCursor: 'newer-${range.$1}',
          generation: 3,
        );
      }

      // The fifth read is never spent: with the range still short of the merge
      // boundary the authoritative page replaces the window.
      await request.timeout(
        const Duration(milliseconds: 300),
        onTimeout: () => store.currentMessages,
      );

      // One reconcile read plus exactly four provenance reads.
      expect(socket.capturedCommands.length - issuedBefore, 5);
      expect(store.currentMessages, hasLength(101));
      expect(store.currentMessages.first.id, _historyEventId(351));
      expect(store.displayedHistoryGeneration, 3);
    });

    test('adopts the page when the range reports another generation', () async {
      await loadVersionlessWindow();

      final request = commands.loadSessionHistory(
        'session-1',
        intent: HistoryHydrationIntent.reconcileTail,
      );
      answer(
        rows: [for (var id = 202; id <= 300; id++) _historyRow(id)],
        hasMore: true,
        nextCursor: 'cursor-202',
        generation: 3,
      );
      await Future<void>.delayed(Duration.zero);
      // The range was read after another rewrite, so it cannot prove the window
      // at the page's generation.
      answer(
        rows: [for (var id = 1; id <= 100; id++) _historyRow(id)],
        hasNewer: true,
        nextNewerCursor: 'newer-100',
        generation: 4,
      );
      await request;

      expect(store.currentMessages, hasLength(99));
      expect(store.currentMessages.first.id, _historyEventId(202));
      expect(store.displayedHistoryGeneration, 3);
    });

    test('adopts the page when the range refuses the oldest row', () async {
      await loadVersionlessWindow();

      final request = commands.loadSessionHistory(
        'session-1',
        intent: HistoryHydrationIntent.reconcileTail,
      );
      answer(
        rows: [for (var id = 202; id <= 300; id++) _historyRow(id)],
        hasMore: true,
        nextCursor: 'cursor-202',
        generation: 3,
      );
      await Future<void>.delayed(Duration.zero);
      final probe = socket.capturedCommands.last['payload'] as Map<String, dynamic>;
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'error',
        'payload': {
          'request_id': probe['request_id'],
          'code': 'anchor_not_found',
          'message': 'The anchor row is gone.',
        },
      });
      await request;

      expect(store.currentMessages, hasLength(99));
      expect(store.currentMessages.first.id, _historyEventId(202));
    });

    test('holds the displayed window while the range read is pending', () async {
      await loadVersionlessWindow();

      final request = commands.loadSessionHistory(
        'session-1',
        intent: HistoryHydrationIntent.reconcileTail,
      );
      answer(
        rows: [for (var id = 202; id <= 300; id++) _historyRow(id)],
        hasMore: true,
        nextCursor: 'cursor-202',
        generation: 3,
      );
      await Future<void>.delayed(Duration.zero);

      // The range read is still in flight, so nothing is merged or promoted: the
      // window keeps its previous untagged state. The transport's own timeout
      // resolves `null` to the authoritative page.
      await request.timeout(
        const Duration(milliseconds: 50),
        onTimeout: () => store.currentMessages,
      );

      expect(store.currentMessages, hasLength(300));
      expect(store.currentMessages.first.id, _historyEventId(1));
      expect(store.displayedHistoryGeneration, isNull);
    });

    test('adopts the page when the oldest displayed row has no durable anchor', () async {
      // A foreground resume can land while the oldest visible row is still an
      // optimistic event, so the retained window has no Agent-issued anchor to
      // probe.
      final tail = commands.loadSessionHistory('session-1');
      answer(
        rows: [
          _localRow(1),
          for (var id = 2; id <= 300; id++) _historyRow(id),
        ],
        hasMore: true,
        nextCursor: 'cursor-local',
        generation: null,
      );
      await tail;
      expect(store.currentMessages.first.id, 'evt-local-1');

      await reconcile(
        rows: [
          for (var id = 202; id <= 300; id++) _historyRow(id),
          _historyRow(301),
        ],
        hasMore: true,
        nextCursor: 'cursor-202',
        generation: 3,
      );

      // Nothing can prove the window, so the coherent authoritative page replaces
      // it: no unverified older row survives under any generation.
      expect(
        socket.capturedCommands.where(
          (command) => (command['payload'] as Map).containsKey('anchor_event_id'),
        ),
        isEmpty,
      );
      expect(store.currentMessages, hasLength(100));
      expect(store.currentMessages.first.id, _historyEventId(202));
      expect(store.currentMessages.last.id, _historyEventId(301));
      expect(store.displayedHistoryGeneration, 3);
    });

    test('adopts the page when no side publishes a generation', () async {
      await loadVersionlessWindow();

      final issuedBefore = socket.capturedCommands.length;
      await reconcile(
        rows: [for (var id = 202; id <= 300; id++) _historyRow(id)],
        hasMore: true,
        nextCursor: 'cursor-202',
        generation: null,
      );

      // The peer served no provenance at all, so there is nothing to compare and
      // the window is not kept on identity overlap.
      expect(
        socket.capturedCommands.length - issuedBefore,
        1,
      );
      expect(store.currentMessages, hasLength(99));
      expect(store.currentMessages.first.id, _historyEventId(202));
      expect(store.displayedHistoryGeneration, isNull);
    });

    test('a rewritten boundary row adopts the page so no cursor stays stuck', () async {
      // A restored window whose oldest row was rewritten in place: the row id
      // survives, so the anchor and the ordered overlap still resolve, but the
      // cursor fingerprint the daemon validates no longer matches that row and the
      // page does not cover it.
      final tail = commands.loadSessionHistory('session-1');
      answer(
        rows: [_historyRow(1), _historyRow(2), _historyRow(3)],
        hasMore: true,
        nextCursor: 'cursor-1',
        generation: null,
      );
      await tail;
      expect(store.displayedHistoryGeneration, isNull);

      final request = commands.loadSessionHistory(
        'session-1',
        intent: HistoryHydrationIntent.reconcileTail,
      );
      answer(
        rows: [_historyRow(2), _historyRow(3), _historyRow(4)],
        hasMore: true,
        nextCursor: 'cursor-2',
        generation: 2,
      );
      await Future<void>.delayed(Duration.zero);
      answer(
        rows: [
          {..._historyRow(1), 'content': 'rewritten 1'},
          _historyRow(2),
          _historyRow(3),
        ],
        generation: 2,
      );
      await request;

      expect(store.currentMessages, hasLength(3));
      expect(store.currentMessages.first.id, _historyEventId(2));
      expect(store.currentMessages.last.id, _historyEventId(4));
      expect(store.historyNextCursor, 'cursor-2');
      expect(store.displayedHistoryGeneration, 2);

      // Paging continues from the page's own cursor, so the rewrite cannot leave
      // an older request bound to a boundary the daemon would refuse.
      final older = commands.loadOlderSessionHistory('session-1');
      expect(socket.capturedCommands.last['payload']['cursor'], 'cursor-2');
      answer(rows: [_historyRow(1)]);
      await older;
      expect(store.currentMessages.first.id, _historyEventId(1));
    });
  });

  group('resume and reconnect tail reconcile', () {
    test('keeps the loaded window, its cursor, and one copy of the new tip', () async {
      await loadWindow();

      expect(store.currentMessages, hasLength(300));
      expect(store.currentMessages.first.id, 'evt-1');
      expect(store.historyNextCursor, 'cursor-1');

      await reconcile(
        rows: [for (var id = 202; id <= 300; id++) _row(id), _row(301)],
        hasMore: true,
        nextCursor: 'cursor-202',
      );

      expect(store.currentMessages.length, greaterThanOrEqualTo(300));
      expect(store.currentMessages.first.id, 'evt-1');
      expect(store.historyNextCursor, 'cursor-1');
      expect(store.historyHasMore, isTrue);
      expect(
        store.currentMessages.where((event) => event.id == 'evt-301'),
        hasLength(1),
      );
      expect(store.currentMessages.last.id, 'evt-301');
    });

    test('recomputes both pagination edges from the merged window', () async {
      await loadWindow();

      await reconcile(
        rows: [for (var id = 202; id <= 300; id++) _row(id), _row(301)],
        hasMore: true,
        nextCursor: 'cursor-202',
      );

      expect(store.historyHasMore, isTrue);
      expect(store.historyNextCursor, 'cursor-1');
      expect(store.historyHasNewer, isFalse);
      expect(store.historyNextNewerCursor, isNull);
    });

    test('a scroll-up after the reconcile uses the preserved cursor', () async {
      await loadWindow();
      await reconcile(
        rows: [for (var id = 202; id <= 300; id++) _row(id), _row(301)],
        hasMore: true,
        nextCursor: 'cursor-202',
      );

      final older = commands.loadOlderSessionHistory('session-1');
      final payload = socket.capturedCommands.last['payload'] as Map<String, dynamic>;
      expect(payload['cursor'], 'cursor-1');
      answer(rows: [for (var id = 1; id <= 100; id++) _row(id)]);
      await older;

      expect(store.currentMessages.first.id, 'evt-1');
      final ids = store.currentMessages.map((event) => event.id).toList();
      expect(ids.toSet(), hasLength(ids.length));
    });

    test('adopts the authoritative page for a mid-slice window', () async {
      final anchored = commands.loadAnchoredSessionHistory('session-1', 'evt-150');
      answer(
        rows: [for (var id = 150; id <= 249; id++) _row(id)],
        hasMore: true,
        nextCursor: 'cursor-150',
        hasNewer: true,
        nextNewerCursor: 'newer-249',
      );
      await anchored;
      expect(store.historyHasNewer, isTrue);

      await reconcile(
        rows: [for (var id = 201; id <= 300; id++) _row(id)],
        hasMore: true,
        nextCursor: 'cursor-201',
      );

      expect(store.currentMessages, hasLength(100));
      expect(store.currentMessages.first.id, 'evt-201');
      expect(store.historyNextCursor, 'cursor-201');
      expect(store.historyHasNewer, isFalse);
    });

    test('adopts the authoritative page when the retained tip is not in it', () async {
      await loadWindow();

      await reconcile(
        rows: [for (var id = 401; id <= 500; id++) _row(id)],
        hasMore: false,
        generation: 0,
      );

      expect(store.currentMessages, hasLength(100));
      expect(store.currentMessages.first.id, 'evt-401');
      expect(
        store.currentMessages.any((event) => event.id == 'evt-1'),
        isFalse,
        reason: 'an unproven merge must never splice retained rows',
      );
      expect(store.historyNextCursor, isNull);
    });

    test('adopts the authoritative page when it introduces a compaction row', () async {
      await loadWindow();

      await reconcile(
        rows: [
          _compactionRow('cmp-1'),
          for (var id = 202; id <= 300; id++) _row(id),
          _row(301),
        ],
        hasMore: true,
        nextCursor: 'cursor-202',
      );

      expect(
        store.currentMessages.any((event) => event.id == 'evt-1'),
        isFalse,
        reason: 'a compaction rewrites durable rows the retained window cannot prove',
      );
      expect(store.currentMessages.any((event) => event.id == 'evt-301'), isTrue);
      expect(store.historyNextCursor, 'cursor-202');
    });

    test('keeps a compaction row the retained window already carries', () async {
      await loadWindow();
      await reconcile(
        rows: [
          _compactionRow('cmp-1'),
          for (var id = 202; id <= 300; id++) _row(id),
        ],
        hasMore: true,
        nextCursor: 'cursor-202',
      );
      // The first reconcile adopts the page, so the window now carries cmp-1.
      expect(store.currentMessages.any((event) => event.id == 'evt-1'), isFalse);

      await reconcile(
        rows: [
          _compactionRow('cmp-1'),
          for (var id = 202; id <= 300; id++) _row(id),
          _row(301),
        ],
        hasMore: true,
        nextCursor: 'cursor-202',
      );

      expect(store.currentMessages.any((event) => event.id == 'evt-301'), isTrue);
      expect(store.currentMessages.last.id, 'evt-301');
    });

    test('takes the page older cursor when the page covers the retained window', () async {
      final tail = commands.loadSessionHistory('session-1');
      answer(
        rows: [for (var id = 251; id <= 300; id++) _row(id)],
        hasMore: true,
        nextCursor: 'cursor-251',
      );
      await tail;
      expect(store.historyNextCursor, 'cursor-251');

      await reconcile(
        rows: [for (var id = 201; id <= 300; id++) _row(id)],
        hasMore: true,
        nextCursor: 'cursor-201',
      );

      expect(store.currentMessages, hasLength(100));
      expect(store.historyNextCursor, 'cursor-201');
      expect(store.currentMessages.first.id, 'evt-201');
    });

    test('does not retain a live row past the last proven durable row', () async {
      await loadWindow();
      store.apply(
        CanonicalEvent(
          id: 'live-thinking',
          kind: EventKind.thinking,
          status: EventStatus.running,
          text: 'still streaming',
          timestamp: DateTime(2026, 1, 1),
          modelStepId: 'step-9',
        ),
      );
      expect(store.currentMessages.last.id, 'live-thinking');

      await reconcile(
        rows: [for (var id = 202; id <= 300; id++) _row(id), _row(301)],
        hasMore: true,
        nextCursor: 'cursor-202',
      );

      expect(store.currentMessages.last.id, 'evt-301');
      expect(
        store.currentMessages.where((event) => event.id == 'live-thinking'),
        isEmpty,
        reason: 'the authoritative page owns a row that has no durable identity',
      );
    });

    test('keeps a live completion received during a follow-up reconnect read', () async {
      final initial = commands.loadSessionHistory('session-1');
      answer(
        rows: [_toolUseRow('call-1', status: 'running')],
        hasMore: true,
        nextCursor: 'cursor-tool',
        generation: 0,
      );
      await initial;
      expect(store.currentMessages.single.id, 'tool_call-1');

      final request = commands.loadSessionHistory(
        'session-1',
        intent: HistoryHydrationIntent.reconcileTail,
      );
      // The reconnect page slid past the retained tip, forcing a bridging read
      // that stays in flight.
      answer(
        rows: [_toolUseRow('call-2', status: 'running')],
        hasMore: true,
        nextCursor: 'cursor-gap',
        generation: 0,
      );
      await Future<void>.delayed(Duration.zero);
      final bridge = socket.capturedCommands.last['payload'] as Map<String, dynamic>;
      expect(bridge['cursor'], 'cursor-gap');

      // The live completion merges into the visible row under the same id while
      // the follow-up snapshot is still on the wire.
      store.apply(
        CanonicalEvent(
          id: 'tool_call-1',
          kind: EventKind.toolCall,
          status: EventStatus.done,
          tool: const {
            'output': 'needle.txt:1:match',
            'isError': false,
          },
          timestamp: DateTime.parse('2026-08-14T12:00:01Z'),
          sessionId: 'session-1',
          runId: 'run-1',
          toolCallId: 'call-1',
        ),
      );

      // The held snapshot predates the completion: result-less done tool_use.
      answer(
        rows: [
          _toolUseRow('call-1', status: 'done'),
          _toolUseRow('call-2', status: 'running'),
        ],
        hasMore: true,
        nextCursor: 'cursor-1',
        generation: 0,
        requestId: bridge['request_id'] as String,
      );
      await request;

      final tools = store.currentMessages
          .where((event) => event.kind == EventKind.toolCall)
          .toList();
      expect(tools, hasLength(2));
      final row = tools.firstWhere((event) => event.toolCallId == 'call-1');
      expect(row.status, EventStatus.done);
      expect(row.toolInput, {'pattern': 'needle'});
      expect(row.toolOutput, 'needle.txt:1:match');
    });

    test('a history page that settles the task ends its waiting card', () async {
      // The first read shows the moved call still waiting for the user.
      const awaiting = {'state': 'awaiting_user', 'task_id': 'task-bg'};
      final first = commands.loadSessionHistory('session-1');
      answer(
        rows: [_toolUseRow('call-bg', status: 'running', background: awaiting)],
        extra: {
          'pending_permission_request_ids': ['perm-bg'],
          'pending_permission_request': {
            'request_id': 'perm-bg',
            'session_id': 'session-1',
            'tool_call_id': 'call-bg',
            'tool_name': 'shell_execute',
          },
        },
      );
      await first;
      expect(store.attentionStateFor('session-1').pendingSuspendedRequests, hasLength(1));

      // The durable row now proves the task settled, and the Agent lists no wait.
      final second = commands.loadSessionHistory('session-1');
      answer(
        rows: [
          _toolUseRow('call-bg', status: 'running', background: {'state': 'done', 'task_id': 'task-bg'}),
        ],
        extra: {'pending_permission_request_ids': <String>[]},
      );
      await second;

      expect(
        store.attentionStateFor('session-1').pendingSuspendedRequests,
        isEmpty,
        reason: 'the fresh page proves the task settled, so its card ends in the same pass',
      );
    });

    test('the complete pending list alone decides when the settled row is off-page', () async {
      // Two moved calls wait, and the Client holds a card for each.
      const awaitingA = {'state': 'awaiting_user', 'task_id': 'task-a'};
      const awaitingB = {'state': 'awaiting_user', 'task_id': 'task-b'};
      final first = commands.loadSessionHistory('session-1');
      answer(
        rows: [
          _toolUseRow('call-a', status: 'running', background: awaitingA),
          _toolUseRow('call-b', status: 'running', background: awaitingB),
        ],
        extra: {
          'pending_permission_requests': [
            {
              'request_id': 'perm-a',
              'session_id': 'session-1',
              'tool_call_id': 'call-a',
              'tool_name': 'shell_execute',
            },
            {
              'request_id': 'perm-b',
              'session_id': 'session-1',
              'tool_call_id': 'call-b',
              'tool_name': 'ask_user',
              'tool_input': {
                'questions': [
                  {'question': 'Continue?', 'options': <String>[]},
                ],
              },
            },
          ],
        },
      );
      await first;
      expect(
        store.attentionStateFor('session-1').pendingSuspendedRequests.map(
          (request) => request.requestId,
        ),
        ['perm-a', 'perm-b'],
      );

      // While offline, task-a settled. The next page does not contain call-a's
      // moved row (it is outside the fetched window), so the retained timeline
      // still looks live; the sibling call-b still waits, and the complete
      // list names only perm-b.
      final second = commands.loadSessionHistory('session-1');
      answer(
        rows: [_toolUseRow('call-b', status: 'running', background: awaitingB)],
        extra: {
          // A disagreeing legacy field never wins over the complete list.
          'pending_permission_request_ids': ['perm-a'],
          'pending_permission_requests': [
            {
              'request_id': 'perm-b',
              'session_id': 'session-1',
              'tool_call_id': 'call-b',
              'tool_name': 'ask_user',
              'tool_input': {
                'questions': [
                  {'question': 'Continue?', 'options': <String>[]},
                ],
              },
            },
          ],
        },
      );
      await second;

      final cards = store.attentionStateFor('session-1').pendingSuspendedRequests;
      expect(
        cards.map((request) => request.requestId),
        ['perm-b'],
        reason:
            'the complete list is the whole waiting set, so a retained live-looking row '
            'cannot keep a card the list does not name',
      );
      expect(
        cards.single.toolInput['questions'],
        isNotEmpty,
        reason: 'the sibling stays answerable with the payload the list carried',
      );
    });

    test('a navigate hydration on the open session still replaces the window', () async {
      await loadWindow();

      final refresh = commands.loadSessionHistory('session-1');
      answer(
        rows: [for (var id = 202; id <= 300; id++) _row(id), _row(301)],
        hasMore: true,
        nextCursor: 'cursor-202',
      );
      await refresh;

      expect(store.currentMessages, hasLength(100));
      expect(store.currentMessages.first.id, 'evt-202');
      expect(store.historyNextCursor, 'cursor-202');
    });
  });
}

Map<String, dynamic> _row(int id) => {
  'id': 'evt-$id',
  'event_id': 'evt-$id',
  'message_id': 'msg-$id',
  'sender': 'user',
  'type': 'user_message',
  'content': 'message $id',
  'created_at': '2026-01-01T00:00:00.000Z',
  'session_id': 'session-1',
};

/// An Agent-issued history event id, which is the only id a revalidation probe
/// may send as `anchor_event_id`.
String _historyEventId(int id) => 'history:session-1:$id:user_message:0';

Map<String, dynamic> _historyRow(int id) => {
  'id': _historyEventId(id),
  'event_id': _historyEventId(id),
  'message_id': 'msg-$id',
  'sender': 'user',
  'type': 'user_message',
  'content': 'message $id',
  'created_at': '2026-01-01T00:00:00.000Z',
  'session_id': 'session-1',
};

Map<String, dynamic> _toolUseRow(String callId, {required String status, Map<String, dynamic>? background}) => {
  'id': 'hist-$callId',
  'event_id': 'hist-$callId',
  'sender': 'ai',
  'type': 'tool_use',
  'tool': 'search_grep',
  'input': {'pattern': 'needle'},
  'status': status,
  'tool_call_id': callId,
  'run_id': 'run-1',
  'session_id': 'session-1',
  'created_at': '2026-08-14T12:00:00.000Z',
  if (background != null) 'background': background,
};

Map<String, dynamic> _localRow(int id) => {
  'id': 'evt-local-$id',
  'event_id': 'evt-local-$id',
  'message_id': 'msg-local-$id',
  'sender': 'user',
  'type': 'user_message',
  'content': 'optimistic $id',
  'created_at': '2026-01-01T00:00:00.000Z',
  'session_id': 'session-1',
};

Map<String, dynamic> _compactionRow(String compactionId) => {
  'id': 'evt-$compactionId',
  'event_id': 'evt-$compactionId',
  'sender': 'system',
  'type': 'context_compaction.completed',
  'content': '',
  'created_at': '2026-01-01T00:00:00.000Z',
  'session_id': 'session-1',
  'compaction_id': compactionId,
  'status': 'completed',
  'trigger': 'auto',
};
