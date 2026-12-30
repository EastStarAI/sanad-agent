import 'dart:io';

import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/conversation_hooks_repository.dart';
import 'package:sanad_agent/evolution/db/session_message_repository.dart';
import 'package:sanad_agent/evolution/db/session_repository.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

/// Task 720 Round 3: conversation hooks live in their own table keyed by
/// session id — never in session metadata, which generic writes can plant.
void main() {
  setUp(() {
    setSanadHomeOverride(null);
    setSanadStateHomeOverride(null);
  });

  tearDown(() {
    setSanadHomeOverride(null);
    setSanadStateHomeOverride(null);
  });

  const document = {
    'hooks': {
      'SessionStart': [
        {
          'hooks': [
            {'type': 'command', 'command': 'echo conversation'},
          ],
        },
      ],
    },
  };

  test('a fresh database creates the session-keyed table', () {
    final state = AgentStateDatabase.inMemory();
    addTearDown(state.dispose);

    final columns = {
      for (final row in state.db.select('PRAGMA table_info(conversation_hooks)'))
        row['name'] as String: row,
    };
    expect(columns.keys, ['session_id', 'document', 'updated_at']);
    expect(columns['session_id']!['pk'], 1);
    expect(columns['session_id']!['notnull'], 1);
    expect(columns['document']!['notnull'], 1);
  });

  test('a database created before the table gains it empty on next open', () {
    final raw = sqlite3.openInMemory();
    addTearDown(raw.dispose);
    raw.execute('''
      CREATE TABLE sessions (
        session_id TEXT PRIMARY KEY,
        model TEXT NOT NULL,
        title TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      );
    ''');
    raw.execute(
      'INSERT INTO sessions (session_id, model, title, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?)',
      <Object?>[
        'legacy_session',
        'legacy-model',
        'Legacy thread',
        '2026-09-01T08:00:00.000Z',
        '2026-09-01T08:00:00.000Z',
      ],
    );

    AgentStateDatabase.fromConnection(raw);

    expect(
      raw
          .select('SELECT COUNT(*) AS total FROM conversation_hooks')
          .single['total'],
      0,
      reason: 'an existing Home gains an empty table, never a row',
    );
    expect(
      raw.select('SELECT title FROM sessions').single['title'],
      'Legacy thread',
    );
  });

  test('replace, read back, clear, and delete-with-session', () {
    final state = AgentStateDatabase.inMemory();
    addTearDown(state.dispose);
    final hooks = ConversationHooksRepository(state);
    final sessions = SessionRepository(state, SessionMessageRepository(state));
    sessions.saveSession(
      SessionState(
        sessionId: 'hooks-session',
        model: 'model-1',
        createdAt: DateTime.utc(2026, 1, 1),
        updatedAt: DateTime.utc(2026, 1, 1),
      ),
    );

    expect(hooks.documentFor('hooks-session'), isNull);
    hooks.replace('hooks-session', document);
    expect(hooks.documentFor('hooks-session'), document);

    const replacement = {'hooks': <String, dynamic>{}};
    hooks.replace('hooks-session', replacement);
    expect(hooks.documentFor('hooks-session'), replacement);

    hooks.clear('hooks-session');
    expect(hooks.documentFor('hooks-session'), isNull);

    hooks.replace('hooks-session', document);
    sessions.deleteSession('hooks-session');
    expect(hooks.documentFor('hooks-session'), isNull);
    expect(sessions.getSessionRecord('hooks-session'), isNull);
  });

  test('the row cascades when the session is deleted the normal way '
      '(AttachmentStore)', () {
    final state = AgentStateDatabase.inMemory();
    addTearDown(state.dispose);
    // The cascade is only real while foreign keys are enforced.
    expect(
      state.db.select('PRAGMA foreign_keys').single['foreign_keys'],
      1,
    );
    final cascade = state.db
        .select('PRAGMA foreign_key_list(conversation_hooks)')
        .single;
    expect(cascade['table'], 'sessions');
    expect(cascade['on_delete'], 'CASCADE');

    final hooks = ConversationHooksRepository(state);
    final sessions = SessionRepository(state, SessionMessageRepository(state));
    sessions.saveSession(
      SessionState(
        sessionId: 'hooks-cascade',
        model: 'model-1',
        createdAt: DateTime.utc(2026, 1, 1),
        updatedAt: DateTime.utc(2026, 1, 1),
      ),
    );
    hooks.replace('hooks-cascade', document);
    expect(hooks.documentFor('hooks-cascade'), document);

    final attachments = AttachmentStore(
      state,
      stateHome: Directory.systemTemp.createTempSync('sanad-hooks-att-').path,
    );
    attachments.deleteSessionSync('hooks-cascade');

    expect(sessions.getSessionRecord('hooks-cascade'), isNull);
    expect(hooks.documentFor('hooks-cascade'), isNull);
  });

  test('a second open is a schema no-op', () {
    final root = Directory.systemTemp.createTempSync('sanad-hooks-meta-');
    addTearDown(() {
      setSanadHomeOverride(null);
      setSanadStateHomeOverride(null);
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    setSanadHomeOverride(root.path);
    setSanadStateHomeOverride(root.path);

    final first = AgentStateDatabase();
    final firstShape = first.db
        .select('PRAGMA table_info(conversation_hooks)')
        .map((row) => '${row['name']}|${row['type']}|${row['pk']}')
        .join('\n');
    first.dispose();

    final reopened = AgentStateDatabase();
    addTearDown(reopened.dispose);
    final reopenedShape = reopened.db
        .select('PRAGMA table_info(conversation_hooks)')
        .map((row) => '${row['name']}|${row['type']}|${row['pk']}')
        .join('\n');
    expect(reopenedShape, firstShape);
  });
}
