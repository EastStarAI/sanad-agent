// Synthetic, pre-projection database fixture for the Issue 479 benchmark tests.
//
// It is a real agent-state database written through the production session API,
// with the search projection tables removed afterwards, so the fixture looks
// exactly like a database written before Issue 479: every arm must migrate it and
// every session starts on the fallback path.

import 'dart:io';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sqlite3/sqlite3.dart';

const List<String> benchFixtureSessionIds = ['s1', 's2', 's3'];
const List<String> benchFixtureTitles = [
  'Release notes',
  'Deployment plan',
  'Release checklist',
];
const List<String> benchFixtureContents = [
  'needle release one',
  'needle release two',
  'needle release three',
];

/// Writes a legacy-shaped state database at [path].
void createLegacySearchDatabase(
  String path, {
  List<String> sessionIds = benchFixtureSessionIds,
  List<String> titles = benchFixtureTitles,
  List<String> contents = benchFixtureContents,
}) {
  final state = AgentStateDatabase.externalFile(path);
  try {
    final db = SessionDB.fromState(state);
    final at = DateTime.utc(2026, 1, 1);
    for (var index = 0; index < sessionIds.length; index++) {
      db.saveSession(
        SessionState(
          sessionId: sessionIds[index],
          model: 'model-1',
          title: titles[index],
          createdAt: at,
          updatedAt: at,
          lastUserMessageAt: at,
        ),
      );
      db.replaceMessages(sessionIds[index], [
        Message(role: MessageRole.user, content: contents[index]),
        Message(
          role: MessageRole.assistant,
          content: 'answer ${contents[index]}',
        ),
      ]);
    }
    db.dispose();
  } finally {
    state.dispose();
  }
  final raw = sqlite3.open(path);
  try {
    raw.execute('DROP TABLE IF EXISTS search_surfaces');
    raw.execute('DROP TABLE IF EXISTS search_projection_state');
    raw.execute('PRAGMA journal_mode = DELETE');
  } finally {
    raw.dispose();
  }
  // The WAL -> DELETE conversion leaves a stale shared-memory file behind. It is
  // not a live writer, and `prepare` refuses a live sidecar, so clearing it is
  // what makes the fixture look like an operator's own clean copy.
  for (final suffix in ['-wal', '-shm', '-journal']) {
    final leftover = File('$path$suffix');
    if (leftover.existsSync()) leftover.deleteSync();
  }
}
