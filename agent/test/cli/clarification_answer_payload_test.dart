import 'dart:convert';

import 'package:sanad_agent/core/models/clarification_answer_payload.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

void main() {
  useIsolatedSanadTestHome();

  test('encodes every answer with its own question', () {
    final payload = encodeClarificationAnswer([
      (question: 'Which database?', answer: 'SQLite'),
      (question: 'Which region?', answer: 'EU'),
    ]);

    expect(
      jsonDecode(payload),
      [
        {'question': 'Which database?', 'answer': 'SQLite'},
        {'question': 'Which region?', 'answer': 'EU'},
      ],
    );
  });

  test('parses the canonical payload', () {
    expect(
      parseClarificationAnswer(
        '[{"question":"Which database?","answer":"SQLite"}]',
      ),
      [(question: 'Which database?', answer: 'SQLite')],
    );
  });

  test('rejects nothing it did not produce', () {
    expect(parseClarificationAnswer('PostgreSQL'), isNull);
    expect(parseClarificationAnswer('{"answer":"PostgreSQL"}'), isNull);
    expect(parseClarificationAnswer('["PostgreSQL"]'), isNull);
    expect(parseClarificationAnswer('[{"question":"q"}]'), isNull);
    expect(parseClarificationAnswer('[{"answer":"a"'), isNull);
  });
}
