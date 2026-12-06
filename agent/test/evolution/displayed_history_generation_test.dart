import 'dart:io';

import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

/// Issue 516: the displayed-history generation is the rewrite proof a Client
/// uses to decide whether its retained window is still current.
void main() {
  late Directory tempDir;
  late SessionDB db;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('sanad-displayed-generation');
    setSanadHomeOverride(tempDir.path);
    db = SessionDB();
    db.saveSession(
      SessionState(
        sessionId: 'session-1',
        model: 'model-1',
        title: 'Conversation',
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      ),
    );
  });

  tearDown(() async {
    db.dispose();
    setSanadHomeOverride(null);
    await tempDir.delete(recursive: true);
  });

  List<Message> messages(int count, {String prefix = 'message'}) => [
    for (var index = 1; index <= count; index++)
      Message(role: MessageRole.user, content: '$prefix-$index'),
  ];

  Message identified(String id, String content) => Message(
    role: MessageRole.user,
    content: content,
    metadata: {
      'message_id': id,
      'turn_id': 'turn-$id',
      'request_id': 'request-$id',
      'history_status': MessageHistoryIdentity.active,
      'input_kind': MessageHistoryIdentity.rootTurn,
    },
  );

  Map<String, int> rowIdsByMessageId() => {
    for (final entry
        in db.getPersistedMessagePage('session-1', limit: 200).messages)
      MessageHistoryIdentity.read(entry.message).messageId: entry.rowId,
  };

  int generation() =>
      db.getPersistedMessagePage('session-1', limit: 200).displayedHistoryGeneration;

  test('a middle-only rewrite moves the generation when both limits match', () {
    final history = messages(5);
    db.replaceMessages('session-1', history);
    expect(generation(), 0);

    // Same length, same identities, same newest row: only a middle row changed.
    final rewritten = [...history];
    rewritten[2] = Message(role: MessageRole.user, content: 'rewritten-3');
    db.replaceMessages('session-1', rewritten);

    expect(generation(), 1);
    final page = db.getPersistedMessagePage('session-1', limit: 200);
    expect(page.messages.map((entry) => entry.message.content), [
      'message-1',
      'message-2',
      'rewritten-3',
      'message-4',
      'message-5',
    ]);
  });

  test('an append-only save never moves the generation', () {
    final history = messages(5);
    db.replaceMessages('session-1', history);

    db.replaceMessages('session-1', [...history, ...messages(2, prefix: 'appended')]);
    db.replaceMessages('session-1', [
      ...history,
      ...messages(2, prefix: 'appended'),
      ...messages(1, prefix: 'later'),
    ]);

    expect(generation(), 0);
  });

  test('rewriting only the newest row keeps the generation still', () {
    final history = messages(5);
    db.replaceMessages('session-1', history);

    // The terminal stamp of a turn updates the newest displayed row.
    final stamped = [...history];
    stamped[4] = Message(role: MessageRole.user, content: 'message-5-final');
    db.replaceMessages('session-1', stamped);

    expect(generation(), 0);
    expect(
      db.getPersistedMessagePage('session-1', limit: 200).messages.last.message.content,
      'message-5-final',
    );
  });

  test('dropping displayed rows moves the generation', () {
    final history = messages(5);
    db.replaceMessages('session-1', history);

    db.replaceMessages('session-1', history.take(3).toList());

    expect(generation(), 1);
    expect(
      db.getPersistedMessagePage('session-1', limit: 200).messages,
      hasLength(3),
    );
  });

  test('history_revision moves on an append while the generation does not', () {
    db.replaceMessages('session-1', messages(3));
    final beforeAppend = db.getSessionRecord('session-1')!.historyRevision;
    expect(generation(), 0);

    db.replaceMessages('session-1', [...messages(3), ...messages(1, prefix: 'appended')]);

    expect(db.getSessionRecord('session-1')!.historyRevision, greaterThan(beforeAppend));
    expect(generation(), 0);
  });

  test('the generation survives a daemon restart', () async {
    final history = messages(4);
    db.replaceMessages('session-1', history);
    final rewritten = [...history];
    rewritten[1] = Message(role: MessageRole.user, content: 'rewritten-2');
    db.replaceMessages('session-1', rewritten);
    expect(generation(), 1);

    // A restart reopens the same durable state: a Client window loaded before
    // the restart still compares equal and is not reset for the restart itself.
    db.dispose();
    db = SessionDB();

    expect(generation(), 1);
    // Appends after the restart stay append-only.
    db.replaceMessages('session-1', [...rewritten, ...messages(1, prefix: 'after')]);
    expect(generation(), 1);
  });

  test('a mid-history insert moves the generation when every surviving id remains', () {
    final a = identified('msg-a', 'a');
    final b = identified('msg-b', 'b');
    final c = identified('msg-c', 'c');
    final d = identified('msg-d', 'd');
    db.replaceMessages('session-1', [a, b, c, d]);
    expect(generation(), 0);
    final before = rowIdsByMessageId();

    // A healed tool result lands mid-history. Every surviving message keeps its
    // message_id, but the suffix is deleted and re-inserted, so `messages.id` --
    // the ordering, pagination, and cursor-boundary key -- changes underneath
    // every retained cursor that points into it.
    db.replaceMessages('session-1', [
      a,
      b,
      identified('msg-x', 'healed'),
      c,
      d,
    ]);

    expect(generation(), 1);
    final after = rowIdsByMessageId();
    expect(after.keys, containsAll(['msg-a', 'msg-b', 'msg-c', 'msg-d', 'msg-x']));
    expect(after['msg-a'], before['msg-a']);
    expect(after['msg-b'], before['msg-b']);
    expect(after['msg-c'], isNot(before['msg-c']));
    expect(after['msg-d'], isNot(before['msg-d']));
  });

  test('a page reads its rows and its generation from one snapshot', () {
    db.replaceMessages('session-1', messages(4));
    final databaseFile = Directory(tempDir.path)
        .listSync(recursive: true)
        .whereType<File>()
        .firstWhere(
          (file) =>
              file.path.endsWith(AgentStateDatabase.stateDatabaseFileName),
        );
    final rival = sqlite3.open(databaseFile.path);
    addTearDown(rival.dispose);

    final page = db.messageRepository.getPersistedMessagePage(
      'session-1',
      limit: 200,
      // Another connection commits a rewrite between this page's row read and
      // its generation read. Without one snapshot, the page would describe the
      // rows from one state with a generation from the next, and a retained
      // window could compare equal to a generation its rows never had.
      debugBeforeGenerationRead: () {
        rival.execute(
          'UPDATE sessions '
          'SET displayed_history_generation = displayed_history_generation + 1 '
          "WHERE session_id = 'session-1'",
        );
      },
    );

    expect(page.messages, hasLength(4));
    expect(page.displayedHistoryGeneration, 0);
    // The competing write still committed and is visible to the next read.
    expect(generation(), 1);
  });
}
