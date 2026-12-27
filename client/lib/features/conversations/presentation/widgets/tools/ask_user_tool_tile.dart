import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/background_tool_state.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../utils/text_utils.dart';

/// One question/answer pair of a completed clarification.
typedef _ClarificationAnswer = ({String question, String answer});

/// Renders a completed `system_ask_user` call as question text plus answer text.
///
/// The clarification answer travels as one opaque string and its producers do
/// not agree on a shape: the Client card emits a JSON array of
/// `{question, answer}` objects, the CLI producers used to emit plain text, and
/// a JSON object is also recorded. The tool *input* is JSON-encoded on every
/// production path, so treating it as display text is what used to print the raw
/// tool arguments where the question sentence belongs. Every non-array answer
/// therefore renders as question text plus answer text, and tool arguments are
/// decoded only to resolve the question they carry.
class AskUserToolTile extends StatelessWidget {
  final CanonicalEvent event;

  const AskUserToolTile({super.key, required this.event});

  @override
  Widget build(BuildContext context) {
    final background = event.background;
    if (background != null) {
      return _buildMoved(context, background);
    }

    if (event.status == EventStatus.running) {
      return _buildRunningIndicator(context);
    }

    if (event.status == EventStatus.error) {
      return _buildErrorState(context);
    }

    // A cancelled call shows its outcome, never whatever text the wait left
    // behind: the cancel notice must not read as the user's answer.
    if (event.status == EventStatus.cancelled) {
      return _buildState(
        context,
        question: _questionText(event.toolInput),
        icon: Icons.cancel_outlined,
        line: AppLocalizations.of(context)!.backgroundResultCancelled,
      );
    }

    final pairs = _answerPairs(event.toolOutput);
    if (pairs.isNotEmpty) {
      return _buildAnswerPairs(context, pairs);
    }

    // Any other answer shape (plain text, a JSON object, or nothing at all)
    // renders as one question line plus one answer line.
    final l10n = AppLocalizations.of(context)!;
    final question = _questionText(event.toolInput);
    final answer =
        _answerText(event.toolOutput) ?? l10n.askUserNoAnswerProvided;

    return _buildTextAnswer(context, question: question, answer: answer);
  }

  /// One moved call, decided only by its structured `background` block.
  ///
  /// A moved call's first entry is written for the model (it names the task
  /// and tells it not to wait), so it is never rendered as the user's answer.
  /// A parsed answer always wins; otherwise the durable state chooses between
  /// waiting, still running, and the terminal outcome lines.
  Widget _buildMoved(BuildContext context, BackgroundToolState background) {
    final l10n = AppLocalizations.of(context)!;
    final question = _questionText(event.toolInput);
    final rawOutput = event.toolOutput;
    final output = rawOutput is String
        ? background.withoutModelNotice(rawOutput)
        : rawOutput;

    final ownPairs = _answerPairs(output);
    if (ownPairs.isNotEmpty) return _buildAnswerPairs(context, ownPairs);

    if (background.isAwaitingUser) {
      return _buildState(
        context,
        question: question,
        icon: Icons.hourglass_top_rounded,
        line: l10n.waitingForAnswer,
        lineKey: const Key('ask_user_waiting_for_answer'),
      );
    }
    if (background.isCancelled) {
      return _buildState(
        context,
        question: question,
        icon: Icons.cancel_outlined,
        line: l10n.backgroundResultCancelled,
      );
    }
    if (background.isTimedOut) {
      return _buildState(
        context,
        question: question,
        icon: Icons.timer_off_outlined,
        line: l10n.backgroundResultTimedOut,
      );
    }
    if (background.isInterrupted) {
      return _buildState(
        context,
        question: question,
        icon: Icons.pause_circle_outline_rounded,
        line: l10n.backgroundResultInterrupted,
      );
    }
    if (background.isFailed) {
      return _buildState(
        context,
        question: question,
        icon: Icons.error_outline_rounded,
        line: l10n.backgroundResultFailed,
      );
    }
    if (background.isFinished) {
      final answer = _answerText(output);
      if (answer != null) {
        return _buildTextAnswer(context, question: question, answer: answer);
      }
      return _buildState(
        context,
        question: question,
        icon: Icons.check_circle_outline_rounded,
        line: l10n.backgroundTaskStateFinished,
      );
    }
    // Still running: answering resumes the task, so the row never claims to
    // wait for the user again while the real result is on its way.
    return _buildState(
      context,
      question: question,
      icon: Icons.hourglass_top_rounded,
      line: l10n.backgroundTaskStateRunning,
    );
  }

  Widget _buildTextAnswer(
    BuildContext context, {
    String? question,
    required String answer,
  }) {
    final l10n = AppLocalizations.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (question != null) ...[
          _labelText(context, l10n.askUserQuestionLabel),
          const SizedBox(height: 4),
          _bodyText(context, question),
          const SizedBox(height: 8),
        ],
        _labelText(context, l10n.askUserAnswerLabel),
        const SizedBox(height: 4),
        _bodyText(context, answer, isAnswer: true),
      ],
    );
  }

  /// The question, when known, plus one localized state line.
  Widget _buildState(
    BuildContext context, {
    String? question,
    required IconData icon,
    required String line,
    Key? lineKey,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (question != null) ...[
          _labelText(context, AppLocalizations.of(context)!.askUserQuestionLabel),
          const SizedBox(height: 4),
          _bodyText(context, question),
          const SizedBox(height: 8),
        ],
        Row(
          children: [
            Icon(icon, size: 15, color: scheme.tertiary),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                line,
                key: lineKey,
                style: AppTypography.text(
                  context,
                  fontSize: 13,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildAnswerPairs(
    BuildContext context,
    List<_ClarificationAnswer> pairs,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: pairs.map((pair) {
        final questionDirection = TextUtils.getTextDirection(pair.question);
        final answerDirection = TextUtils.getTextDirection(pair.answer);

        return Container(
          margin: const EdgeInsets.symmetric(vertical: 4.0),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: Theme.of(context).colorScheme.secondary.withValues(alpha: 0.15),
            ),
          ),
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (pair.question.isNotEmpty) ...[
                Row(
                  textDirection: questionDirection,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.help_outline_rounded,
                      size: 15,
                      color: Theme.of(context).colorScheme.secondary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        pair.question,
                        textDirection: questionDirection,
                        textAlign: questionDirection == TextDirection.rtl ? TextAlign.right : TextAlign.left,
                        style: AppTypography.text(context,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              Row(
                textDirection: answerDirection,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.check_circle_outline_rounded,
                    size: 15,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      pair.answer,
                      textDirection: answerDirection,
                      textAlign: answerDirection == TextDirection.rtl ? TextAlign.right : TextAlign.left,
                      style: AppTypography.text(context,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  /// Question/answer pairs of a JSON-array answer, or an empty list.
  ///
  /// A non-map entry of the array is one answer that carries no question, so it
  /// still renders as text instead of being dropped.
  List<_ClarificationAnswer> _answerPairs(dynamic output) {
    final decoded = _decode(output);
    if (decoded is! List) return const [];

    final pairs = <_ClarificationAnswer>[];
    for (final item in decoded) {
      if (item is Map) {
        final question = _text(item['question']?.toString()) ?? '';
        final answer = _text(item['answer']?.toString()) ?? '';
        if (question.isEmpty && answer.isEmpty) continue;
        pairs.add((question: question, answer: answer));
      } else {
        final answer = _text(item?.toString()) ?? '';
        if (answer.isEmpty) continue;
        pairs.add((question: '', answer: answer));
      }
    }
    return pairs;
  }

  /// The question sentence carried by the tool input, if it carries one.
  ///
  /// The tool input is JSON-encoded in production and decoded in tests. Neither
  /// form is ever returned verbatim: an input this tile cannot read yields no
  /// question line rather than an argument dump.
  String? _questionText(dynamic input) {
    final decoded = _decode(input);
    if (decoded is Map) {
      final questions = decoded['questions'];
      if (questions is List) {
        final asked = questions
            .map((question) => question is Map ? question['question'] : question)
            .map((question) => _text(question?.toString()))
            .whereType<String>()
            .toList();
        if (asked.isNotEmpty) return asked.join('\n');
      }
      return _text(decoded['question']?.toString());
    }
    if (decoded is List) {
      final asked = decoded
          .map((question) => question is Map ? question['question'] : question)
          .map((question) => _text(question?.toString()))
          .whereType<String>()
          .toList();
      return asked.isEmpty ? null : asked.join('\n');
    }
    if (decoded is String) return _text(decoded);

    // The input could not be decoded: human text is usable as a question, while
    // a fragment that still looks like JSON is an argument dump and is not.
    final raw = _text(input?.toString());
    if (raw != null && _looksLikeJson(raw)) return null;
    return raw;
  }

  /// The answer text of a non-array shape, or `null` when the answer is empty.
  String? _answerText(dynamic output) {
    final decoded = _decode(output);
    if (decoded is Map) {
      final answer = decoded['answer'] ?? decoded['text'] ?? decoded['value'];
      if (answer is List) {
        final texts = answer
            .map((item) => item is Map ? item['answer'] : item)
            .map((item) => _text(item?.toString()))
            .whereType<String>()
            .toList();
        return texts.isEmpty ? null : texts.join('\n');
      }
      return _text(answer?.toString());
    }
    if (decoded is String) return _text(decoded);
    return _text(output?.toString());
  }

  /// Decodes a JSON-encoded value; a non-JSON value is not a JSON payload.
  dynamic _decode(dynamic value) {
    if (value is! String) return value;
    final text = value.trim();
    if (text.isEmpty) return null;
    try {
      return jsonDecode(text);
    } catch (_) {
      return null;
    }
  }

  /// Trimmed text, or `null` when the content is empty.
  String? _text(String? text) {
    final trimmed = text?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Whether a value that did not decode still reads as JSON syntax.
  bool _looksLikeJson(String text) =>
      text.startsWith('{') || text.startsWith('[');

  Widget _labelText(BuildContext context, String text) {
    return Text(
      text,
      style: AppTypography.text(context,
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4),
        fontSize: 11,
        fontWeight: FontWeight.bold,
      ),
    );
  }

  Widget _bodyText(BuildContext context, String text, {bool isAnswer = false}) {
    final direction = TextUtils.getTextDirection(text);
    return Text(
      text,
      textDirection: direction,
      textAlign: direction == TextDirection.rtl ? TextAlign.right : TextAlign.left,
      style: isAnswer
          ? AppTypography.text(context,
              fontSize: 13,
              fontWeight: FontWeight.bold,
              color: Theme.of(context).colorScheme.primary,
            )
          : AppTypography.text(context, fontSize: 13),
    );
  }

  Widget _buildRunningIndicator(BuildContext context) {
    return const SizedBox.shrink();
  }

  Widget _buildErrorState(BuildContext context) {
    final errorColor = Theme.of(context).colorScheme.error;
    final fallback = AppLocalizations.of(context)!.askUserFailed;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.errorContainer.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: errorColor.withValues(alpha: 0.2)),
      ),
      child: Text(
        event.text.isNotEmpty ? event.text : (event.toolOutput?.toString() ?? fallback),
        style: AppTypography.mono(fontSize: 11, color: errorColor),
      ),
    );
  }
}
