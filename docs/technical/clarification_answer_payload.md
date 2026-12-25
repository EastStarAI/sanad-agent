---
title: "Clarification Answer Payload"
description: "The `answer` shape of a `system_ask_user` clarification over the shared gateway envelope, its producers, its tolerant consumers, and the no-migration rule for recorded rows."
---

# Clarification Answer Payload

## Transport

A clarification decision is one `tool_permission_response` device command carrying
`session_id`, the raw `request_id`, and one free-form `answer` string (see
[Communication Protocols](communication_protocols.md) §5.1). The envelope is
unchanged: `answer` stays an opaque string, and the daemon validates only that it
is non-empty (`PlatformRuntimeBridge._validateClarificationDecision`). No layer
enforces a payload shape, so the shape below is a producer/consumer agreement, not
a versioned protocol revision.

## Canonical Shape

Every producer emits one JSON array of objects, one entry per asked question, in
question order:

```json
[
  {"question": "Which database dialect should we target?", "answer": "PostgreSQL"},
  {"question": "Which region should it run in?", "answer": "EU"}
]
```

`question` is the question sentence the prompt carried; `answer` is the text the
user chose or typed. A multi-question answer therefore keeps each answer with its
own question, which newline-joined free text cannot express.

The shared CLI encoder/parser is
`agent/lib/core/models/clarification_answer_payload.dart`; the runtime answer
owner (`agent/lib/capabilities/runtime/interactive_request_answer.dart`) reads
and writes the same shape.

## Producers

| Producer | Owner | Emitted `answer` |
|---|---|---|
| Client question card | `client/lib/features/conversations/presentation/widgets/conversation_input/clarifying_question_card.dart` | The canonical array, built from the presented questions on answer and single Skip; the small-text Skip all action sends `allowed: true` with one `user skipped this questions` entry per presented question. The Background tasks list Skip all uses the same all-questions payload for question requests. |
| CLI REPL clarification prompt | `agent/lib/cli/repl/interactive_ask_user.dart` | The canonical array, one entry per answered question. An answer left empty is not recorded; when nothing was answered the empty string is returned so the daemon's empty-answer refusal still applies. |
| `sanad session answer` | `agent/lib/cli/runner/commands/session/answer_command.dart` | The canonical array. Plain `--answer` text is paired with the pending request's question sentences read from the daemon's own projection; an answer that already carries the canonical shape is forwarded unchanged; a question the caller cannot read is never invented, and the text is then sent as written. |
| Answer file reader | `agent/lib/cli/runner/commands/session/session_subcommand_base.dart` (`readAnswerFile`) | Unwraps `{"answer": ...}` / `{"text": ...}` and forwards a JSON array, or a structured field value, as valid JSON. |

The `--file` rules are:

- plain text, or a canonical JSON array, becomes the answer unchanged;
- `{"answer": ...}` / `{"text": ...}` is unwrapped to that value;
- a structured value is re-encoded with `jsonEncode`, never with `toString()` —
  `toString()` produced a Dart map literal that is not JSON at all and lost every
  question-to-answer association.

## Client card layout

`ClarifyingQuestionCard` renders through the shared `WaitingCardFrame` with the
localized `Clarifying question` title, the `current/total` progress beside the
title, and a small-text Skip all action (`dismiss_all_clarifying_questions_btn`)
instead of a close X. Options start-align and wrap within bounded card
constraints; long options take full-width lines. The custom-answer control has
a dashed outline, is compact for short options, and becomes full width when an
option is long. Skip is the last action and shares the last row beside the
custom-answer control when it fits, or beside Submit in custom-answer mode,
dropping to its own row only when the width cannot fit it. Custom-answer mode
keeps Back to previous, Back to options, Submit (emphasised icon) and Skip with
the same answer payload as option selection.

## Consumer

`client/lib/features/conversations/presentation/widgets/tools/ask_user_tool_tile.dart`
renders a completed call from two fields: `input` (the tool arguments, always
JSON-encoded) and `output` (the recorded `answer` string).

- A JSON array of `{question, answer}` objects renders one question/answer pair per entry.
- Any other non-empty value (plain text, a JSON object with `answer`/`text`/`value`,
  or a JSON array of scalars) renders as question text plus answer text.
- The question sentence is read from the decoded tool arguments. Encoded arguments
  are never printed as text: an input the tile cannot read yields no question line
  instead of an argument dump.

Reading every shape is a render property only. It also makes a row recorded by an
earlier producer readable, without touching the stored value.

## No Migration

Newly produced answers use the canonical shape; rows already recorded by an
earlier producer stay exactly as recorded. There is no backfill, no rewrite, no
migration, and no daemon-side normalization of a stored clarification answer: the
tolerant render is what makes such a row readable.

## Compatibility

- Consumers accept every recorded shape, so a producer never has to know which build wrote an older row.
- `answer` stays one string on the wire, so the local and cloud transports keep the same envelope and a client that never inspects the payload is unaffected.
- Daemon validation remains shape-agnostic: an empty answer is the only refusal, and
  the pending request is otherwise untouched.
