import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/interfaces/session_payload_builder.dart';
import 'package:test/test.dart';

void main() {
  SessionState session({String? thinkingMode}) {
    final now = DateTime.utc(2026, 7, 16);
    return SessionState(
      sessionId: 'session-1',
      model: 'model-1',
      thinkingMode: thinkingMode,
      createdAt: now,
      updatedAt: now,
    );
  }

  test('session payload writes canonical thinking_mode', () {
    final payload = buildSessionPayload(session: session(thinkingMode: 'deep'));

    expect(payload['thinking_mode'], 'deep');
    expect(payload['lineage_id'], 'session-1');
    expect(payload['fork_sequence'], 0);
  });

  test(
    'session payload reads canonical thinking_mode from persisted metadata',
    () {
      final payload = buildSessionPayload(
        session: session(),
        sessionMetadata: const {'thinking_mode': 'fast'},
      );

      expect(payload['thinking_mode'], 'fast');
      expect((payload['metadata'] as Map)['thinking_mode'], 'fast');
    },
  );

  test('session payload never projects conversation hook commands', () {
    const hooks = {
      'hooks': {
        'SessionStart': [
          {
            'hooks': [
              {'type': 'command', 'command': 'echo secret-command'},
            ],
          },
        ],
      },
    };
    final payload = buildSessionPayload(
      session: session(),
      sessionMetadata: const {
        'conversation_hooks': hooks,
        'conversation_hooks_admitted_v1': hooks,
        'model': 'model-1',
      },
      metadataOverrides: const {
        'conversation_hooks': hooks,
        'conversation_hooks_admitted_v1': hooks,
      },
    );

    expect(payload['metadata'], isNot(contains('conversation_hooks')));
    expect(
      payload['metadata'],
      isNot(contains('conversation_hooks_admitted_v1')),
    );
    expect(payload.toString(), isNot(contains('echo secret-command')));
  });

  test('session payload encodes local instants as UTC with Z', () {
    final local = DateTime(2026, 11, 13, 14, 50, 20);
    final localSession = SessionState(
      sessionId: 'session-local',
      model: 'model-1',
      createdAt: local,
      updatedAt: local,
      lastUserMessageAt: local,
    );

    final payload = buildSessionPayload(session: localSession);

    for (final key in const [
      'created_at',
      'updated_at',
      'last_user_message_at',
    ]) {
      final text = payload[key] as String;
      expect(text, endsWith('Z'), reason: '$key must end with Z: $text');
      expect(DateTime.parse(text), local.toUtc());
    }
  });
}
