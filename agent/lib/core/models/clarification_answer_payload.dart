import 'dart:convert';

/// One question/answer pair of a clarification answer payload.
typedef ClarificationAnswer = ({String question, String answer});

/// Encodes the canonical clarification `answer` payload.
///
/// The answer crosses the gateway as one free-form string
/// (`tool_permission_response.answer`), so every producer shares this shape: a
/// JSON array of `{question, answer}` objects. A multi-question answer keeps
/// each answer with its own question instead of collapsing into free text.
String encodeClarificationAnswer(Iterable<ClarificationAnswer> answers) =>
    jsonEncode([
      for (final answer in answers)
        {'question': answer.question, 'answer': answer.answer},
    ]);

/// Parses [raw] when it already carries the canonical answer payload.
///
/// Returns `null` for any other shape, so a caller forwards text it did not
/// produce unchanged rather than rewriting it.
List<ClarificationAnswer>? parseClarificationAnswer(String raw) {
  final text = raw.trim();
  if (!text.startsWith('[')) return null;

  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (_) {
    return null;
  }
  if (decoded is! List) return null;

  final answers = <ClarificationAnswer>[];
  for (final item in decoded) {
    if (item is! Map || !item.containsKey('answer')) return null;
    answers.add((
      question: item['question']?.toString().trim() ?? '',
      answer: item['answer']?.toString().trim() ?? '',
    ));
  }
  return answers;
}
