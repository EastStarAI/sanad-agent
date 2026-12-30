import 'dart:convert';

import 'package:sanad_agent/core/models/clarification_answer_payload.dart';

/// What kind of interactive request a decision answers.
enum InteractiveRequestKind { permission, question, secret }

/// What the user did with an interactive request.
///
/// [cancelled] is a stop, a close or a task cancel, [timedOut] an elapsed
/// deadline.
enum InteractiveRequestOutcome {
  allowed,
  denied,
  skipped,
  answered,
  timedOut,
  cancelled,
}

/// The one model-facing answer to a permission, question or secret request.
///
/// Every path that answers a card - the live tool, a background call, and the
/// restart resume - asks [forDecision]; no path rebuilds a sentence. The text
/// names the request (its command, question or secret field names) and never a
/// value the user submitted.
final class InteractiveRequestAnswer {
  const InteractiveRequestAnswer({
    required this.kind,
    required this.outcome,
    required this.text,
    required this.isError,
    this.reachesModel = true,
  });

  final InteractiveRequestKind kind;
  final InteractiveRequestOutcome outcome;

  /// The message the model reads.
  ///
  /// A permission's message is the message of the exception the live path
  /// throws, so a caller that resumes a permission reads [resultText] instead.
  final String text;

  final bool isError;

  /// Whether there is anything to tell the model at all.
  ///
  /// False only for an allowed permission: the tool still runs, so no result
  /// text exists and the call must not be answered with an empty one.
  final bool reachesModel;

  /// [text] in the tool-result channel.
  ///
  /// A permission failure carries the wrapper the live coordinator adds around
  /// the exception, so a resumed call and a live throw read identically. Only
  /// meaningful when [reachesModel] is true.
  String get resultText => kind == InteractiveRequestKind.permission
      ? 'Error executing tool: Exception: $text'
      : text;

  /// Tool names the owner recognizes; every other tool is a permission.
  static const String askUserToolName = 'system_ask_user';
  static const String secretRequestToolName = 'system_request_secret';

  /// Keys of the bridge-sanitized secret decision.
  static const String secretOutcomeKey = 'secret_outcome';
  static const String secretNamesKey = 'secret_names';

  /// The one text for a request the user cancelled, live or after a restart.
  ///
  /// Timeouts have their own typed branch; a cancel never reads as a denial.
  static const String cancelledText =
      'The user cancelled the task; the request was not answered.';

  /// The Client's current question-skip answers, before a skip field existed.
  static const String legacyQuestionSkipAnswer = 'user skipped this question';
  static const String legacyQuestionDismissAllAnswer =
      'user skipped this questions';

  /// Longest request text (command, question, field list) copied into an
  /// answer. The request is data, not prose: it is bounded before it is quoted.
  static const int maxRequestTextLength = 400;

  static InteractiveRequestKind kindOf(String toolName) =>
      toolName == askUserToolName
      ? InteractiveRequestKind.question
      : toolName == secretRequestToolName
      ? InteractiveRequestKind.secret
      : InteractiveRequestKind.permission;

  /// Whether a decision reports an elapsed deadline.
  ///
  /// The live path knows the cancellation reason and passes [timedOut]
  /// explicitly; a persisted decision can only carry a marker.
  static bool decisionTimedOut(Map<String, dynamic> decision) {
    final outcome = decision['outcome']?.toString();
    return decision['timed_out'] == true ||
        outcome == 'timed_out' ||
        outcome == 'timeout';
  }

  /// The stored decision that settles a request whose time limit elapsed.
  ///
  /// One shape for every path that records a timeout: the live wait claims it
  /// into the checkpoint when its deadline fires, and startup recovery claims
  /// it for a card whose deadline passed while the Agent was off. A secret
  /// settlement also carries the secret outcome key the resume validation
  /// requires; it holds no value.
  static Map<String, dynamic> timedOutDecision(String toolName) => {
    'cancelled': true,
    'allowed': false,
    'outcome': 'timed_out',
    if (kindOf(toolName) == InteractiveRequestKind.secret)
      secretOutcomeKey: 'timed_out',
  };

  /// Whether a decision says what happened without free answer text: a skip.
  static bool isSkipDecision(Map<String, dynamic> decision) =>
      _isSkip(decision);

  /// Whether a decision asks to skip while also claiming the allow bit.
  ///
  /// The allow bit authorizes execution on both the live and the restored
  /// path, so a contradictory reply is refused before it can.
  static bool hasContradictoryPermissionDecision(
    Map<String, dynamic> decision,
  ) => _isSkip(decision) && decision['allowed'] == true;

  /// The answer for a request the user cancelled, live or after a restart.
  ///
  /// A cancel is its own typed outcome, never a denial and never a timeout, so
  /// every path asks the owner for one text.
  static InteractiveRequestAnswer forCancel({
    required String toolName,
    bool byAssistant = false,
  }) {
    final kind = kindOf(toolName);
    return InteractiveRequestAnswer(
      kind: kind,
      outcome: InteractiveRequestOutcome.cancelled,
      text: byAssistant
          ? 'The task was cancelled by the assistant; the request was not answered.'
          : cancelledText,
      isError: kind == InteractiveRequestKind.permission,
    );
  }

  /// The answer to one decision.
  ///
  /// [arguments] are the original tool arguments: they name the command, the
  /// questions and the secret fields. [timedOut] overrides the decision marker
  /// when the caller owns the cancellation reason.
  static InteractiveRequestAnswer forDecision({
    required String toolName,
    Map<String, dynamic> arguments = const {},
    required Map<String, dynamic> decision,
    bool? timedOut,
  }) {
    final kind = kindOf(toolName);
    final isTimeout = timedOut ?? decisionTimedOut(decision);
    return switch (kind) {
      InteractiveRequestKind.permission => _permission(
        toolName,
        arguments,
        decision,
        isTimeout,
      ),
      InteractiveRequestKind.question => _question(
        arguments,
        decision,
        isTimeout,
      ),
      InteractiveRequestKind.secret => _secret(
        arguments,
        decision,
        isTimeout,
      ),
    };
  }

  static InteractiveRequestAnswer _permission(
    String toolName,
    Map<String, dynamic> arguments,
    Map<String, dynamic> decision,
    bool isTimeout,
  ) {
    if (decision['allowed'] == true) {
      return const InteractiveRequestAnswer(
        kind: InteractiveRequestKind.permission,
        outcome: InteractiveRequestOutcome.allowed,
        text: '',
        isError: false,
        reachesModel: false,
      );
    }
    final command = _commandOf(arguments);
    final didNotRun = command == null
        ? 'The tool did not run.'
        : 'The command did not run.';
    final commandLine = command == null
        ? ''
        : '\nCommand: ${_quoted(command)}';
    if (isTimeout) {
      return InteractiveRequestAnswer(
        kind: InteractiveRequestKind.permission,
        outcome: InteractiveRequestOutcome.timedOut,
        text:
            'The permission request for tool $toolName timed out.'
            '$commandLine\n$didNotRun',
        isError: true,
      );
    }
    if (decision['cancelled'] == true) {
      return InteractiveRequestAnswer(
        kind: InteractiveRequestKind.permission,
        outcome: InteractiveRequestOutcome.cancelled,
        text: cancelledText,
        isError: true,
      );
    }
    if (_isSkip(decision)) {
      return InteractiveRequestAnswer(
        kind: InteractiveRequestKind.permission,
        outcome: InteractiveRequestOutcome.skipped,
        text: 'User skipped permission for tool $toolName.$commandLine\n$didNotRun',
        isError: true,
      );
    }
    final comment = decision['comment']?.toString().trim();
    return InteractiveRequestAnswer(
      kind: InteractiveRequestKind.permission,
      outcome: InteractiveRequestOutcome.denied,
      text: [
        'User denied permission for tool $toolName.$commandLine',
        didNotRun,
        if (comment != null && comment.isNotEmpty)
          'User comment: ${_bounded(comment)}',
      ].join('\n'),
      isError: true,
    );
  }

  static InteractiveRequestAnswer _question(
    Map<String, dynamic> arguments,
    Map<String, dynamic> decision,
    bool isTimeout,
  ) {
    final questions = _questionTexts(arguments);
    final raw = decision['answer']?.toString().trim() ?? '';
    final parsed = parseClarificationAnswer(raw);
    if (isTimeout) {
      return InteractiveRequestAnswer(
        kind: InteractiveRequestKind.question,
        outcome: InteractiveRequestOutcome.timedOut,
        text:
            'The ${_questionsPhrase(questions)} timed out; '
            'the user did not answer.',
        isError: true,
      );
    }
    if (decision['cancelled'] == true) {
      return InteractiveRequestAnswer(
        kind: InteractiveRequestKind.question,
        outcome: InteractiveRequestOutcome.cancelled,
        text: cancelledText,
        isError: false,
      );
    }
    if (_isSkip(decision) || _isSkipAnswer(raw, parsed)) {
      return InteractiveRequestAnswer(
        kind: InteractiveRequestKind.question,
        outcome: InteractiveRequestOutcome.skipped,
        text: 'The user skipped the ${_questionsPhrase(questions)}.',
        isError: false,
      );
    }
    return InteractiveRequestAnswer(
      kind: InteractiveRequestKind.question,
      outcome: InteractiveRequestOutcome.answered,
      text: encodeClarificationAnswer(_answeredPairs(raw, parsed, questions)),
      isError: false,
    );
  }

  static InteractiveRequestAnswer _secret(
    Map<String, dynamic> arguments,
    Map<String, dynamic> decision,
    bool isTimeout,
  ) {
    final fields = _secretFieldNames(arguments);
    final status = decision[secretOutcomeKey]?.toString();
    if (status == null && decision['cancelled'] == true && !isTimeout) {
      return InteractiveRequestAnswer(
        kind: InteractiveRequestKind.secret,
        outcome: InteractiveRequestOutcome.cancelled,
        text: cancelledText,
        isError: false,
      );
    }
    if (isTimeout) {
      final listed = _listed(fields);
      final named = listed.isEmpty ? 'the secret' : listed.join(', ');
      return InteractiveRequestAnswer(
        kind: InteractiveRequestKind.secret,
        outcome: InteractiveRequestOutcome.timedOut,
        text: jsonEncode({
          'status': 'timed_out',
          if (fields.isNotEmpty) 'fields': listed,
          if (listed.length < fields.length)
            'omitted_count': fields.length - listed.length,
          'message': 'The user did not provide $named before the time limit.',
        }),
        isError: true,
      );
    }
    switch (status) {
      case 'stored':
        final names = List<String>.from(
          (decision[secretNamesKey] as List? ?? const []).map(
            (name) => '$name',
          ),
        );
        final listed = _listed(names);
        return InteractiveRequestAnswer(
          kind: InteractiveRequestKind.secret,
          outcome: InteractiveRequestOutcome.answered,
          text: jsonEncode({
            'status': 'stored',
            'secrets': listed,
            if (listed.length < names.length)
              'omitted_count': names.length - listed.length,
            'usage':
                'Pass these names in shell_execute "secrets" to use them. '
                'Values are never shown to you.',
          }),
          isError: false,
        );
      case 'failed':
        return InteractiveRequestAnswer(
          kind: InteractiveRequestKind.secret,
          outcome: InteractiveRequestOutcome.answered,
          text: jsonEncode({
            'status': 'failed',
            'message':
                'The secret was not saved in the Agent vault. '
                'Ask the user to provide it again.',
          }),
          isError: true,
        );
      case 'not_saved':
        return InteractiveRequestAnswer(
          kind: InteractiveRequestKind.secret,
          outcome: InteractiveRequestOutcome.answered,
          text: jsonEncode({
            'status': 'not_confirmed',
            'message':
                'The secret could not be confirmed as saved. '
                'Ask the user to provide it again.',
          }),
          isError: true,
        );
      case 'skipped':
        return InteractiveRequestAnswer(
          kind: InteractiveRequestKind.secret,
          outcome: InteractiveRequestOutcome.skipped,
          text: jsonEncode({
            'status': 'skipped',
            if (fields.isNotEmpty) 'fields': _boundedAll(fields),
            'message': fields.isEmpty
                ? 'The user did not provide the secret.'
                : 'The user did not provide: '
                      '${_bounded(fields.join(', '))}.',
          }),
          isError: false,
        );
    }
    // No sanitized outcome: an old bridge answer keeps today's skip text,
    // with the field names the request already knew.
    return InteractiveRequestAnswer(
      kind: InteractiveRequestKind.secret,
      outcome: InteractiveRequestOutcome.skipped,
      text: jsonEncode({
        'status': 'skipped',
        if (fields.isNotEmpty) 'fields': _boundedAll(fields),
        'message': fields.isEmpty
            ? 'The user did not provide the secret.'
            : 'The user did not provide: ${_bounded(fields.join(', '))}.',
      }),
      isError: false,
    );
  }

  static bool _isSkip(Map<String, dynamic> decision) =>
      decision['skipped'] == true ||
      decision['decision']?.toString().toLowerCase().trim() == 'skip';

  static String? _commandOf(Map<String, dynamic> arguments) {
    final command = arguments['command']?.toString().trim();
    return command == null || command.isEmpty ? null : command;
  }

  static List<String> _questionTexts(Map<String, dynamic> arguments) {
    final raw = arguments['questions'];
    if (raw is List) {
      return [
        for (final item in raw)
          if ((item is Map ? item['question'] : item)?.toString().trim()
              case final text? when text.isNotEmpty)
            text,
      ];
    }
    if (raw is String && raw.trim().isNotEmpty) return [raw.trim()];
    final single = arguments['question']?.toString().trim();
    return single == null || single.isEmpty ? const [] : [single];
  }

  static String _questionsPhrase(List<String> questions) {
    if (questions.isEmpty) return 'question';
    if (questions.length == 1) return 'question ${_quoted(questions.single)}';
    return 'questions ${questions.map(_quoted).join('; ')}';
  }

  static bool _isSkipAnswer(
    String raw,
    List<ClarificationAnswer>? parsed,
  ) {
    bool isSkip(String text) =>
        text == legacyQuestionSkipAnswer ||
        text == legacyQuestionDismissAllAnswer;
    if (isSkip(raw)) return true;
    return parsed != null &&
        parsed.isNotEmpty &&
        parsed.every((answer) => isSkip(answer.answer));
  }

  static List<ClarificationAnswer> _answeredPairs(
    String raw,
    List<ClarificationAnswer>? parsed,
    List<String> questions,
  ) {
    final pairs =
        parsed ??
        <ClarificationAnswer>[
          (
            question: questions.isEmpty ? '' : questions.first,
            answer: raw,
          ),
        ];
    return [
      for (var index = 0; index < pairs.length; index++)
        (
          question: _bounded(
            pairs[index].question.isNotEmpty
                ? pairs[index].question
                : index < questions.length
                ? questions[index]
                : '',
          ),
          answer: pairs[index].answer,
        ),
    ];
  }

  static List<String> _secretFieldNames(Map<String, dynamic> arguments) {
    final raw = arguments['fields'];
    if (raw is! List) return const [];
    return [
      for (final field in raw)
        if (field is Map && field['name'] is String) field['name'] as String,
    ];
  }

  /// [value] as bounded, double-quoted data: its own quotes, backslashes and
  /// newlines are escaped, so request content cannot leave the quotation.
  static String _quoted(String value) => jsonEncode(_bounded(value));

  static List<String> _boundedAll(Iterable<String> values) => [
    for (final value in values) _bounded(value),
  ];

  /// Keep whole names within the budget of the serialized JSON array.
  static List<String> _listed(List<String> names) {
    final kept = <String>[];
    var used = 2; // Array brackets.
    for (final name in names) {
      final cost = jsonEncode(name).length + (kept.isEmpty ? 0 : 1);
      if (used + cost > maxRequestTextLength) break;
      kept.add(name);
      used += cost;
    }
    return kept;
  }

  static String _bounded(String value) => boundedRequestText(value);

  /// [value] cut to [limit] code units without splitting a character: an
  /// astral rune (a surrogate pair) is kept whole or dropped whole, so the
  /// result is always valid UTF-16.
  static String boundedRequestText(
    String value, {
    int limit = maxRequestTextLength,
  }) {
    if (value.length <= limit) return value;
    var end = 0;
    for (final rune in value.runes) {
      final width = rune > 0xFFFF ? 2 : 1;
      if (end + width > limit) break;
      end += width;
    }
    return '${value.substring(0, end)}...';
  }
}
