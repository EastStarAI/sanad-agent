import 'dart:async';
import 'dart:convert';

import 'package:logging/logging.dart';
import '../core/agent_runtime_service.dart';
import '../core/di.dart';
import '../core/models/agent_response.dart';
import '../core/models/message.dart';
import '../core/models/user_attachment.dart';
import '../engine/adapters/llm_adapter.dart';
import '../engine/adapters/llm_http_exception.dart';
import '../engine/adapters/llm_request_options.dart';
import '../engine/runtime/run_cancellation_scope.dart';
import 'db/message_history_identity.dart';
import 'db/persisted_runtime_state_repository.dart';
import 'models/session_state.dart';
import 'session_manager.dart';
import 'title_attempt_gate.dart';

export 'title_attempt_gate.dart' show TitleAttemptGate;

/// The exact provider-bound route one title request must use.
///
/// [adapter] is the provider adapter that owns the session's model, and
/// [providerInstanceId] keeps usage and thinking attribution on that same
/// instance. [routeKey] is the stable identity of that route — provider
/// instance, model, and protocol — so a capability learned about the route
/// survives a fresh per-request adapter wrapper. A title request is never sent
/// when this route cannot be resolved.
typedef TitleRoute = ({
  LLMAdapter adapter,
  String? modelOverride,
  String? providerInstanceId,
  String routeKey,
});

/// Why one title attempt ended.
///
/// Only [generated] carries a title that may be written. Every other outcome
/// means no write at all, so the persisted placeholder keeps its `pending`
/// status and a later eligible attempt may still upgrade it. That is
/// deliberate: a failed call must never finalize a conversation under a
/// guessed name.
enum TitleAttemptOutcome {
  /// A cleaned title was produced and may be applied through compare-and-set.
  generated,

  /// The opener is a bare greeting. No provider request was made, and the
  /// conversation keeps its predictable provisional (placeholder) title.
  bareGreeting,

  /// The opener carries neither text nor a usable attachment preview.
  noInput,

  /// The session's own provider route could not be resolved, so no request was
  /// sent. The title stays eligible.
  noRoute,

  /// The provider answered, but nothing usable survived extraction/cleaning.
  emptyOutput,

  /// The provider answered with answer-shaped output, an echo of the prompt's
  /// own examples, or an unparseable structured fragment.
  rejectedOutput,

  /// The request failed.
  unavailable,

  /// The request consumed its full timeout budget.
  timedOut,
}

/// One title attempt: the title to write (only for
/// [TitleAttemptOutcome.generated]) plus the route identity that produced it.
typedef TitleAttempt = ({
  String? title,
  TitleAttemptOutcome outcome,
  String? providerInstanceId,
});

/// Records [attempt] in the shared title attempt [gate] for [sessionId].
///
/// Only an attempt that actually reached the provider spends budget; greeting,
/// no-input, no-route, and generated outcomes charge nothing. A full timeout
/// also records the provider that consumed it for later suppression.
void recordTitleAttempt(
  TitleAttemptGate gate,
  String sessionId,
  TitleAttempt attempt,
) {
  switch (attempt.outcome) {
    case TitleAttemptOutcome.generated:
    case TitleAttemptOutcome.bareGreeting:
    case TitleAttemptOutcome.noInput:
    case TitleAttemptOutcome.noRoute:
      return;
    case TitleAttemptOutcome.timedOut:
      gate.charge(sessionId);
      gate.recordTimedOutProvider(sessionId, attempt.providerInstanceId);
    case TitleAttemptOutcome.unavailable:
    case TitleAttemptOutcome.emptyOutput:
    case TitleAttemptOutcome.rejectedOutput:
      gate.charge(sessionId);
  }
}

class TitleService {
  static final Logger _logger = Logger('TitleService');
  static const Duration _defaultRequestTimeout = Duration(seconds: 30);
  static const int _maxOutputTokens = 500;

  /// Stored titles never exceed this, untouched by the new input shape.
  static const int _maxStoredTitleLength = 80;

  /// The opener is the only input, so the prompt carries at most this much of
  /// it. It is deliberately larger than one line: a short multi-line request is
  /// still one message.
  static const int _maxOpenerCharacters = 500;

  /// Output longer than this is an answer to the opener, not a name for it.
  static const int _maxTitleWords = 12;

  /// The examples in the prompt. A reply that repeats one of them is a model
  /// echo, never a title for this conversation.
  static const List<String> _promptExamples = [
    'Fix flaky daemon restart test',
    'Help with code',
    'How to debug the failing macOS dictation test',
  ];

  static const String _systemPrompt =
      'You name chat sessions. Given the user\'s opening message, write a '
      'title that lets them find this conversation again in a list.\n'
      '\n'
      'Rules:\n'
      '- 3 to 7 words, sentence case '
      '(capitalize only the first word and proper nouns).\n'
      '- Name what the user wants DONE, not that they asked a question.\n'
      '- Keep technical terms, filenames, numbers, and error codes exact.\n'
      '- Drop filler words: the, this, my, a, an.\n'
      '- No trailing punctuation, no quotes, no tool names, '
      'no \'Title:\' prefix.\n'
      '- Never answer the message. Name it.\n'
      '- Always produce something, even for a bare greeting.\n'
      '- Write the title in the same language as the user\'s message.\n'
      'Good: {"title": "Fix flaky daemon restart test"}\n'
      'Too vague: {"title": "Help with code"}\n'
      'Too long: {"title": "How to debug the failing macOS dictation test"}\n'
      '\n'
      'Reply with JSON only: {"title": "..."}';

  /// The words a bare greeting may be built from (English and Arabic).
  ///
  /// A greeting opener cannot be named, so it is not worth a provider request:
  /// the placeholder it already has is its predictable provisional title.
  static const Set<String> _greetingWords = {
    'hi',
    'hii',
    'hello',
    'helo',
    'hey',
    'heya',
    'hiya',
    'howdy',
    'yo',
    'sup',
    'greetings',
    'morning',
    'afternoon',
    'evening',
    'good',
    'night',
    'thanks',
    'thank',
    'you',
    'thx',
    'ok',
    'okay',
    'k',
    'kk',
    'test',
    'testing',
    'ping',
    'salam',
    'salaam',
    'salamu',
    'alaykum',
    'alaikum',
    'as',
    'assalamu',
    'مرحبا',
    'مرحباً',
    'أهلا',
    'أهلاً',
    'اهلا',
    'اهلاً',
    'هلا',
    'السلام',
    'عليكم',
    'صباح',
    'مساء',
    'الخير',
    'هاي',
    'شكرا',
    'شكراً',
    'تمام',
  };

  final LLMAdapter? _adapter;
  final Duration _requestTimeout;
  final Map<String, bool> _omitsUnsupportedOutputBound = {};

  /// Process-wide in-memory guard and retry budget shared with the live title
  /// refresher, so startup recovery and admission never race one session and
  /// spend one budget. [TitleService] is a DI singleton in the daemon.
  final TitleAttemptGate titleAttempts = TitleAttemptGate();

  TitleService({
    LLMAdapter? adapter,
    Duration requestTimeout = _defaultRequestTimeout,
  }) : _adapter = adapter,
       _requestTimeout = requestTimeout;

  /// Produces the model title of [sessionId] from its opening message alone.
  ///
  /// The request runs on the session's own provider route, is bounded by
  /// [_requestTimeout] and [_maxOutputTokens], and never returns a title for a
  /// greeting, an unresolved route, a rejected answer-shaped reply, or a
  /// failure. Callers therefore write only [TitleAttemptOutcome.generated], and
  /// every other outcome keeps the durable placeholder `pending`.
  Future<TitleAttempt> generateTitle({
    required String sessionId,
    required Message openingMessage,
  }) async {
    final resolvedRoute = _resolveSessionRoute(sessionId);
    if (resolvedRoute == null) {
      _logger.info(
        'Skipping title generation for session $sessionId: '
        'no provider route is resolvable.',
      );
      return (
        title: null,
        outcome: TitleAttemptOutcome.noRoute,
        providerInstanceId: null,
      );
    }

    final providerInstanceId = resolvedRoute.providerInstanceId;
    final input = _titleInput(openingMessage);
    if (input.isEmpty) {
      _logger.info(
        'Skipping title generation for session $sessionId: no input.',
      );
      return (
        title: null,
        outcome: TitleAttemptOutcome.noInput,
        providerInstanceId: providerInstanceId,
      );
    }
    if (_isBareGreeting(input)) {
      // The greeting is not a nameable request: keep the provisional title the
      // session already has, and stay eligible for a later substantive message.
      _logger.info(
        'Keeping the provisional title for session $sessionId: bare greeting.',
      );
      return (
        title: null,
        outcome: TitleAttemptOutcome.bareGreeting,
        providerInstanceId: providerInstanceId,
      );
    }

    try {
      _logger.info('🏷️ Generating intelligent title for session: $sessionId');

      final messages = [
        Message(role: MessageRole.system, content: _systemPrompt),
        Message(role: MessageRole.user, content: input),
      ];

      final response = await _generateBoundedResponse(
        adapter: resolvedRoute.adapter,
        messages: messages,
        modelOverride: resolvedRoute.modelOverride,
        sessionId: sessionId,
        providerInstanceId: providerInstanceId,
        routeKey: resolvedRoute.routeKey,
      );

      final extraction = _extractTitle(
        response.message.content ?? '',
        opener: openingMessage.content ?? '',
      );
      final title = extraction.title;
      if (title == null) {
        // Never log the reply: it is derived from the conversation.
        _logger.info(
          'Discarded title output for session $sessionId: '
          '${extraction.rejection.name}.',
        );
        return (
          title: null,
          outcome: extraction.rejection == _TitleRejection.empty
              ? TitleAttemptOutcome.emptyOutput
              : TitleAttemptOutcome.rejectedOutput,
          providerInstanceId: providerInstanceId,
        );
      }

      // Never log the title text: it is derived from the conversation.
      _logger.info('🏷️ Generated session title (${title.length} chars)');
      return (
        title: title,
        outcome: TitleAttemptOutcome.generated,
        providerInstanceId: providerInstanceId,
      );
    } on TimeoutException {
      // A full-budget timeout is not retried on the same provider: the caller
      // records it and refuses another attempt on that route.
      _logger.info(
        'Title request for session $sessionId exhausted its '
        '${_requestTimeout.inSeconds}s budget.',
      );
      return (
        title: null,
        outcome: TitleAttemptOutcome.timedOut,
        providerInstanceId: providerInstanceId,
      );
    } catch (error) {
      // The error type only: a provider error body can echo the prompt.
      _logger.warning(
        '⚠️ Title generation failed for session $sessionId: '
        '${error.runtimeType}',
      );
      return (
        title: null,
        outcome: TitleAttemptOutcome.unavailable,
        providerInstanceId: providerInstanceId,
      );
    }
  }

  Future<AgentResponse> _generateBoundedResponse({
    required LLMAdapter adapter,
    required List<Message> messages,
    required String? modelOverride,
    required String sessionId,
    required String? providerInstanceId,
    required String routeKey,
  }) async {
    final shouldBoundOutput = _omitsUnsupportedOutputBound[routeKey] != true;
    try {
      return await _requestTitleResponse(
        adapter: adapter,
        messages: messages,
        modelOverride: modelOverride,
        sessionId: sessionId,
        providerInstanceId: providerInstanceId,
        maxOutputTokens: shouldBoundOutput ? _maxOutputTokens : null,
      );
    } on LlmHttpException catch (error) {
      if (!shouldBoundOutput || !_rejectsOutputTokenParameter(error)) {
        rethrow;
      }
      _omitsUnsupportedOutputBound[routeKey] = true;
      _logger.info(
        'Title provider rejected its output-token parameter; retrying once without the optional bound.',
      );
      return _requestTitleResponse(
        adapter: adapter,
        messages: messages,
        modelOverride: modelOverride,
        sessionId: sessionId,
        providerInstanceId: providerInstanceId,
        maxOutputTokens: null,
      );
    }
  }

  Future<AgentResponse> _requestTitleResponse({
    required LLMAdapter adapter,
    required List<Message> messages,
    required String? modelOverride,
    required String sessionId,
    required String? providerInstanceId,
    required int? maxOutputTokens,
  }) async {
    // Every title request owns a title-scoped cancellation scope. The limiter
    // and transport observe it, so when the request budget expires the waiter
    // is cancelled and can never acquire a permit and send a ghost request
    // later; the finally closes it on every other exit too.
    final scope = RunCancellationScope(
      sessionId: sessionId,
      runId: 'title_request',
      workItemId: null,
      generation: 0,
    );
    try {
      return await adapter
          .generateResponse(
            messages,
            modelOverride: modelOverride,
            options: LLMRequestOptions(
              sessionId: sessionId,
              providerInstanceId: providerInstanceId,
              timeout: _requestTimeout,
              maxOutputTokens: maxOutputTokens,
              cancellationScope: scope,
            ),
          )
          .timeout(_requestTimeout);
    } on TimeoutException {
      unawaited(scope.cancel(reason: RunCancellationReason.timeout));
      rethrow;
    } finally {
      unawaited(scope.cancel());
    }
  }

  bool _rejectsOutputTokenParameter(LlmHttpException error) {
    if (error.statusCode != 400) return false;
    final body = error.body.toLowerCase();
    final rejectsParameter =
        body.contains('unsupported parameter') ||
        body.contains('unknown parameter') ||
        body.contains('unrecognized parameter');
    return rejectsParameter &&
        (body.contains('max_output_tokens') ||
            body.contains('max_completion_tokens') ||
            body.contains('max_tokens'));
  }

  /// Restores title work interrupted before its request landed.
  ///
  /// A title now starts from the user's opening message, so recovery builds it
  /// from the first persisted user message alone — text, or the attachment
  /// preview when that message is attachment-only. It never invents a title: a
  /// session without a usable opener, without its own resolvable route, or
  /// whose opener is a bare greeting keeps its placeholder and its `pending`
  /// status. Existing and manual titles stay protected by the compare-and-set.
  Future<int> recoverPendingTitles() async {
    if (!getIt.isRegistered<SessionManager>()) return 0;
    final sessionManager = getIt<SessionManager>();
    final gate = titleAttempts;
    var updatedCount = 0;
    for (final session in sessionManager.getPendingTitleSessions()) {
      final sessionId = session.sessionId;
      // A live turn owns its own admission-time title attempt; waiting or
      // blocked durable work has no live turn, so recovery may title it. The
      // shared gate covers a live attempt that is not visible as running work.
      if (_hasLiveOwnedDurableWork(sessionId)) continue;
      final opener = _firstPersistedOpener(session);
      if (opener == null) continue;
      if (gate.isInFlight(sessionId) ||
          gate.isExhausted(sessionId) ||
          (gate.hasTimedOutProvider(sessionId) &&
              gate.suppressedForProvider(
                sessionId,
                titleProviderInstanceId(sessionId),
              ))) {
        continue;
      }
      if (!gate.enter(sessionId)) continue;
      try {
        final expectedTitle = session.title;
        final attempt = await generateTitle(
          sessionId: sessionId,
          openingMessage: opener,
        );
        recordTitleAttempt(gate, sessionId, attempt);
        final title = attempt.title;
        if (title == null) continue;
        final updated = sessionManager.updateSessionTitleIfCurrent(
          sessionId,
          expectedTitle: expectedTitle,
          title: title,
        );
        gate.prune(sessionId);
        if (updated) updatedCount++;
      } finally {
        gate.leave(sessionId);
      }
    }
    if (updatedCount > 0) {
      _logger.info('Recovered $updatedCount pending session title(s).');
    }
    return updatedCount;
  }

  /// Whether [sessionId] has a durable work item owned by a live turn
  /// (`running` or `resuming`). `waiting` and `blocked` work has no live turn
  /// and does not block recovery.
  bool _hasLiveOwnedDurableWork(String sessionId) {
    if (!getIt.isRegistered<PersistedRuntimeStateRepository>()) return false;
    return getIt<PersistedRuntimeStateRepository>()
        .findAllWorkItems(sessionId)
        .any(
          (item) =>
              item.state == SessionWorkState.running ||
              item.state == SessionWorkState.resuming,
        );
  }

  /// The user's opening message as persisted, including attachments so an
  /// attachment-only opener still has a preview to name.
  Message? _firstPersistedOpener(SessionState session) {
    for (final message in session.messages) {
      if (message.role != MessageRole.user) continue;
      if (MessageHistoryIdentity.isMachineOrigin(message)) continue;
      final content = message.content?.trim();
      if ((content == null || content.isEmpty) && message.attachments.isEmpty) {
        continue;
      }
      return message;
    }
    return null;
  }

  /// Whether [input] is a bare greeting, which is never worth a provider
  /// request: the placeholder is already the best available name for it.
  bool _isBareGreeting(String input) {
    final normalized = _normalizeForGreeting(input);
    if (normalized.isEmpty) return true;
    final words = normalized.split(' ');
    if (words.length > 4) return false;
    return words.every(_greetingWords.contains);
  }

  String _normalizeForGreeting(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'''[\u061F?.,!~…،؛;:"'()\[\]{}*_/\\-]+'''), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// The bounded title input for one opener: its own text, or — when the user
  /// attached files without writing anything — a preview built from each
  /// attachment's safe basename and kind. The attachment's Agent-local
  /// filesystem reference is never read, so no path can become a title.
  String _titleInput(Message openingMessage) {
    final text = openingMessage.content?.trim();
    if (text != null && text.isNotEmpty) {
      return _bounded(text);
    }
    final preview = _attachmentPreview(openingMessage.attachments);
    return preview;
  }

  String _attachmentPreview(List<UserAttachment> attachments) {
    if (attachments.isEmpty) return '';
    final described = attachments
        .map((attachment) => '${attachment.safeName} (${attachment.kind.name})')
        .join(', ');
    return _bounded('Attached: $described');
  }

  String _bounded(String value) => value.length > _maxOpenerCharacters
      ? _truncate(value, _maxOpenerCharacters).trim()
      : value.trim();

  /// Truncates without splitting a surrogate pair, so an emoji or a non-BMP
  /// character at the boundary is dropped whole instead of becoming garbage.
  String _truncate(String value, int limit) {
    if (value.length <= limit) return value;
    var end = limit;
    if (end > 0 && _isHighSurrogate(value.codeUnitAt(end - 1))) {
      end -= 1;
    }
    return value.substring(0, end);
  }

  bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;

  /// Extracts one title from a provider reply.
  ///
  /// Tolerant by design: every opening brace is tried in turn, a prose preamble
  /// ending in a title label is stripped to the labelled text, and an empty
  /// remainder is rejected. A reply that opens a structured `"title"` object
  /// without closing it is rejected outright — a truncated fragment must never
  /// become a name — and a reply that reads like an answer, or that repeats one
  /// of the prompt's own examples (unless the user's own [opener] says exactly
  /// that text), is rejected too.
  _TitleExtraction _extractTitle(String rawContent, {String opener = ''}) {
    final stripped = _stripReasoningAndMarkup(rawContent);
    if (stripped.isEmpty) {
      return const _TitleExtraction.reject(_TitleRejection.empty);
    }

    final structured = _structuredTitle(stripped);
    if (structured.isStructured) {
      if (structured.title == null) {
        return const _TitleExtraction.reject(_TitleRejection.fragment);
      }
      return _validate(structured.title!, opener: opener);
    }

    final line = _firstProseLine(stripped);
    if (line.isEmpty) {
      return const _TitleExtraction.reject(_TitleRejection.empty);
    }
    if (_looksTruncatedStructured(line)) {
      return const _TitleExtraction.reject(_TitleRejection.fragment);
    }
    return _validate(line, opener: opener);
  }

  _TitleExtraction _validate(String candidate, {String opener = ''}) {
    final cleaned = _cleanTitle(candidate);
    if (cleaned.isEmpty) {
      return const _TitleExtraction.reject(_TitleRejection.empty);
    }
    if (_wordCount(cleaned) > _maxTitleWords) {
      return const _TitleExtraction.reject(_TitleRejection.answerShaped);
    }
    final normalized = _normalizeForComparison(cleaned);
    final normalizedOpener = _normalizeForComparison(opener);
    for (final example in _promptExamples) {
      final normalizedExample = _normalizeForComparison(example);
      // A reply that repeats an example is a model echo — unless the user's own
      // opener is that text, where the same words are a legitimate title.
      if (normalized == normalizedExample &&
          normalizedOpener != normalizedExample) {
        return const _TitleExtraction.reject(_TitleRejection.exampleEcho);
      }
    }
    return _TitleExtraction.title(cleaned);
  }

  String _normalizeForComparison(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  int _wordCount(String value) => RegExp(r'\S+').allMatches(value).length;

  /// Reads a JSON object that carries `title`.
  ///
  /// [_StructuredTitle.isStructured] is true when the reply looks like a
  /// JSON-style reply at all; [title] is then the extracted title, or null when
  /// the object could not be parsed (a fragment) or carried no title.
  _StructuredTitle _structuredTitle(String content) {
    final unfenced = content
        .replaceAll(RegExp(r'```[a-zA-Z]*'), '')
        .replaceAll('```', '')
        .trim();
    if (!unfenced.contains('{')) {
      return unfenced.contains('"title"')
          ? const _StructuredTitle.structured(null)
          : const _StructuredTitle.notStructured();
    }
    // A preamble may carry its own brace (a code sample, a `{` in prose), so
    // every opening brace is tried in turn until one parses into a title.
    // A brace that is never closed marks the rest as broken and ends the scan.
    var unterminated = false;
    var sawTitleKey = false;
    for (
      var start = unfenced.indexOf('{');
      start >= 0;
      start = unfenced.indexOf('{', start + 1)
    ) {
      final object = _balancedJsonObject(unfenced, start);
      if (object == null) {
        if (unfenced.substring(start).contains('"title"')) unterminated = true;
        break;
      }
      final decoded = _tryDecode(object);
      if (decoded == null) {
        sawTitleKey = sawTitleKey || object.contains('"title"');
        continue;
      }
      final title = decoded['title'];
      if (title is String && title.trim().isNotEmpty) {
        return _StructuredTitle.structured(title);
      }
      sawTitleKey = true;
    }
    if (unterminated) return const _StructuredTitle.structured(null);
    return sawTitleKey
        ? const _StructuredTitle.structured(null)
        : const _StructuredTitle.notStructured();
  }

  /// The first balanced `{...}` object starting at [start], respecting quoted
  /// strings so a brace inside a title cannot unbalance it.
  String? _balancedJsonObject(String value, int start) {
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var index = start; index < value.length; index++) {
      final char = value[index];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (char == r'\') {
          escaped = true;
        } else if (char == '"') {
          inString = false;
        }
        continue;
      }
      if (char == '"') {
        inString = true;
      } else if (char == '{') {
        depth++;
      } else if (char == '}') {
        depth--;
        if (depth == 0) return value.substring(start, index + 1);
      }
    }
    return null;
  }

  Map<String, dynamic>? _tryDecode(String value) {
    try {
      final decoded = jsonDecode(value);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return null;
  }

  /// The first line of prose in [value], with common labels removed.
  String _firstProseLine(String value) {
    for (final line in value.split('\n')) {
      var candidate = line.trim();
      if (candidate.isEmpty) continue;
      candidate = candidate.replaceAll(RegExp(r'^[-*•]\s*'), '').trim();
      // A reply that opens with a lead-in sentence ending in a title label
      // ("Here is a title for this conversation: ...") still names the title
      // after the label. The lead-in must begin the line, so a real title that
      // merely mentions a title label ("Fix the title: update README") stays
      // whole. A label with nothing after it is a reply with no title at all.
      final preamble = RegExp(
        r"^(?:here(?:'s|’s| is)|this is|that is|it is|below is|"
        r"the following is|the title (?:is|would be|could be|should be))"
        r'\b[^:\n]{0,60}:\s*',
        caseSensitive: false,
      ).firstMatch(candidate);
      if (preamble != null) {
        return candidate.substring(preamble.end).trim();
      }
      candidate = candidate.replaceFirst(
        RegExp(r'^(?:title|thread title)\s*[:\-—]\s*', caseSensitive: false),
        '',
      );
      if (candidate.isEmpty) continue;
      return candidate;
    }
    return '';
  }

  bool _looksTruncatedStructured(String value) {
    final trimmed = value.trimLeft();
    return trimmed.startsWith('{') || trimmed.startsWith('"title"');
  }

  /// Removes reasoning blocks and markup, keeping the reply itself.
  String _stripReasoningAndMarkup(String rawContent) {
    var title = rawContent.replaceAll(
      RegExp(
        r'<(?:mm:)?(think|thinking|thought|reasoning)\b[^>]*>.*?</(?:mm:)?\1>',
        caseSensitive: false,
        dotAll: true,
      ),
      '',
    );
    title = title.replaceAll(RegExp(r'<[^>]*>'), '');
    return title.trim();
  }

  /// Cleans one extracted title: quotes, prefix labels, spacing, trailing
  /// punctuation, and the 80-character storage cap.
  String _cleanTitle(String rawContent) {
    var title = rawContent;

    // 1. Strip quotes/punctuation first so that ^ anchor matches prefix labels inside quotes
    title = title
        .replaceAll(
          RegExp(r'^[\u0022\u0027“‘”“‘’]+|[\u0022\u0027”’”“‘’]+$'),
          '',
        )
        .trim();

    // 2. Strip prefix labels like 'Title:', 'العنوان:', 'Thread Title:'
    title = title
        .replaceAll(
          RegExp(
            r'^\s*(title|thread title|العنوان)\s*[:：-]\s*',
            caseSensitive: false,
          ),
          '',
        )
        .trim();

    // 3. Normalize spaces and strip quotes/punctuation again
    title = title.replaceAll(RegExp(r'\s+'), ' ').trim();
    title = title
        .replaceAll(
          RegExp(r'^[\u0022\u0027“‘”“‘’]+|[\u0022\u0027”’”“‘’]+$'),
          '',
        )
        .trim();

    // 4. Trim trailing punctuation
    title = title.replaceAll(RegExp(r'[ .،,؛;:：-]+$'), '').trim();

    if (title.length > _maxStoredTitleLength) {
      title = _truncate(title, _maxStoredTitleLength).trim();
    }
    return title;
  }

  /// The provider instance a title request for [sessionId] would be sent to,
  /// or null when no route resolves (or an adapter was injected).
  String? titleProviderInstanceId(String sessionId) {
    if (_adapter != null || !getIt.isRegistered<AgentRuntimeService>()) {
      return null;
    }
    return _sessionSignature(
      getIt<AgentRuntimeService>(),
      sessionId,
    )?.providerInstanceId;
  }

  /// Resolves the provider-bound route a title request must use.
  ///
  /// The session's persisted provider instance and model are authoritative:
  /// they are what admission just wrote, and after a restart they are the only
  /// record of the route. The live completed-turn signature is a fallback for a
  /// row without one. [AgentRuntimeService.defaultAdapter] is never used,
  /// because a default provider cannot serve another instance's model. Returns
  /// `null` when the session's own route cannot be resolved, so the caller skips
  /// the request and the title stays eligible.
  TitleRoute? _resolveSessionRoute(String sessionId) {
    // When an explicit adapter was injected (tests), use it directly.
    if (_adapter != null) {
      return (
        adapter: _adapter,
        modelOverride: null,
        providerInstanceId: null,
        routeKey: 'injected',
      );
    }
    if (!getIt.isRegistered<AgentRuntimeService>()) {
      _logger.warning(
        'No AgentRuntimeService available for title generation; skipping.',
      );
      return null;
    }

    final runtime = getIt<AgentRuntimeService>();
    final signature = _sessionSignature(runtime, sessionId);
    if (signature == null) return null;

    try {
      return (
        adapter: runtime.titleAdapterFor(signature),
        modelOverride: signature.modelId,
        providerInstanceId: signature.providerInstanceId,
        routeKey:
            '${signature.providerInstanceId}|${signature.modelId}|'
            '${signature.protocol}',
      );
    } catch (error) {
      _logger.warning(
        'Title route for session $sessionId could not be built: '
        '${error.runtimeType}',
      );
      return null;
    }
  }

  /// The session's route. Persisted provider and model metadata is
  /// authoritative: a row that carries it never falls back to the live
  /// signature when that route fails to resolve (a deleted instance or a failed
  /// adapter build is no route). The live completed-turn signature is a
  /// fallback only for a row that lacks route metadata.
  RouteSignature? _sessionSignature(
    AgentRuntimeService runtime,
    String sessionId,
  ) {
    final persisted = _persistedRoute(runtime, sessionId);
    if (persisted.hasRouteMetadata) return persisted.signature;
    return runtime.sessionSignature(sessionId);
  }

  /// Rebuilds the signature from the provider instance and model the session
  /// persisted, and reports whether the row carried that route metadata at all.
  ({bool hasRouteMetadata, RouteSignature? signature}) _persistedRoute(
    AgentRuntimeService runtime,
    String sessionId,
  ) {
    if (!getIt.isRegistered<SessionManager>()) {
      return (hasRouteMetadata: false, signature: null);
    }
    final session = getIt<SessionManager>().getSessionRecord(sessionId);
    final providerInstanceId = session?.providerId?.trim();
    final modelId = session?.model.trim();
    if (providerInstanceId == null ||
        providerInstanceId.isEmpty ||
        modelId == null ||
        modelId.isEmpty) {
      return (hasRouteMetadata: false, signature: null);
    }
    try {
      return (
        hasRouteMetadata: true,
        signature: runtime.resolveSignature(
          providerId: providerInstanceId,
          modelId: modelId,
        ),
      );
    } catch (error) {
      _logger.warning(
        'Session $sessionId provider route is unavailable: '
        '${error.runtimeType}',
      );
      return (hasRouteMetadata: true, signature: null);
    }
  }
}

enum _TitleRejection { none, empty, fragment, answerShaped, exampleEcho }

class _TitleExtraction {
  const _TitleExtraction.title(this.title) : rejection = _TitleRejection.none;

  const _TitleExtraction.reject(this.rejection) : title = null;

  final String? title;
  final _TitleRejection rejection;
}

class _StructuredTitle {
  const _StructuredTitle.structured(this.title) : isStructured = true;

  const _StructuredTitle.notStructured() : title = null, isStructured = false;

  final String? title;
  final bool isStructured;
}
