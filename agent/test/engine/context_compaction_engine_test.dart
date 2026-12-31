import 'dart:async';
import 'dart:convert';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/models/llm_provider_state.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/context/context.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/evolution/compaction/compaction_summary_projection.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/models/compaction_operation_codec.dart';
import 'package:test/test.dart';

RouteSignature _route() => const RouteSignature(
  providerInstanceId: 'provider-1',
  templateId: 'openai',
  protocol: 'openai_compatible',
  normalizedBaseUrl: 'https://api.example.com/v1',
  modelId: 'gpt-4o',
  configRevision: 1,
  credentialRevision: 1,
);

List<IndexedConversationMessage> _timeline() {
  return [
    IndexedConversationMessage(
      rowId: 1,
      message: Message(
        role: MessageRole.user,
        content: 'goal: ship compaction safely',
      ),
    ),
    IndexedConversationMessage(
      rowId: 2,
      message: Message(role: MessageRole.assistant, content: 'Acknowledged.'),
    ),
    IndexedConversationMessage(
      rowId: 3,
      message: Message(
        role: MessageRole.user,
        content:
            'path: agent/lib/engine/context/context_compaction_engine.dart',
      ),
    ),
    IndexedConversationMessage(
      rowId: 4,
      message: Message(role: MessageRole.assistant, content: 'Working on it.'),
    ),
    for (var i = 5; i <= 40; i++)
      IndexedConversationMessage(
        rowId: i,
        message: Message(
          role: MessageRole.user,
          content: 'filler message $i ${'x' * 120}',
        ),
      ),
  ];
}

CompactionEngineRequest _request({
  required List<IndexedConversationMessage> timeline,
  CompactionInternalSummary? previousSummary,
  CompactionMessageRange? previousSourceRange,
  List<Message>? providerProjection,
  int targetRequestTokens = 500,
  LLMRequestOptions providerRequestOptions = const LLMRequestOptions(),
  int? outputReservationTokens,
  int contextWindowTokens = 3_000,
}) {
  return CompactionEngineRequest(
    compactionId: 'cmp-engine',
    sessionId: 'session-1',
    trigger: CompactionTrigger.auto,
    sourceRevision: const CompactionHistoryRevision(1),
    routeSignature: _route(),
    contextWindowTokens: contextWindowTokens,
    timeline: timeline,
    systemPrompt: 'system prompt',
    runtimeContext: 'runtime',
    toolSchemas: const [],
    providerProjection: providerProjection,
    previousSummary: previousSummary,
    previousSourceRange: previousSourceRange,
    targetRequestTokens: targetRequestTokens,
    thresholdRatio: 0.10,
    providerRequestOptions: providerRequestOptions,
    outputReservationTokens: outputReservationTokens,
  );
}

IndexedConversationMessage _toolCall(
  int rowId,
  String callId,
  String name,
  Map<String, dynamic> arguments,
) => IndexedConversationMessage(
  rowId: rowId,
  message: Message(
    role: MessageRole.assistant,
    content: '',
    toolCalls: [ToolCall(id: callId, name: name, arguments: arguments)],
  ),
);

IndexedConversationMessage _toolResult(
  int rowId,
  String callId, {
  bool isError = false,
  String source = 'skills/x/SKILL.md',
}) => IndexedConversationMessage(
  rowId: rowId,
  message: Message(
    role: MessageRole.tool,
    toolCallId: callId,
    toolResult: isError
        ? ToolExecutionResult.text(
            'Unknown skill: missing',
            isError: true,
            errorCode: ToolResultErrorCode.notFound,
          )
        : ToolExecutionResult.text('Skill source: $source\n\n# X'),
  ),
);

List<String> _removed({
  required List<IndexedConversationMessage> source,
  List<IndexedConversationMessage> tail = const [],
}) => SkillReminder.attach(
  const CompactionInternalSummary(currentGoal: 'goal'),
  CompactionRangeSelection(
    sourceRange: CompactionMessageRange(
      start: const CompactionMessageIdentity(1),
      end: const CompactionMessageIdentity(1),
    ),
    retainedTailRange: CompactionMessageRange(
      start: const CompactionMessageIdentity(2),
      end: const CompactionMessageIdentity(2),
    ),
    sourceMessages: source,
    tailMessages: tail,
  ),
).loadedSkillNames;

List<IndexedConversationMessage> _skillTimeline({
  int rows = 40,
  bool loaded = true,
  bool retainedReload = false,
}) => [
  IndexedConversationMessage(
    rowId: 1,
    message: Message(
      role: MessageRole.user,
      content: 'goal: ship compaction safely',
    ),
  ),
  _toolCall(2, 's1', 'skill_load', const {'skill': 'alpha'}),
  _toolResult(3, 's1', isError: !loaded, source: 'skills/alpha/SKILL.md'),
  _toolCall(4, 's2', 'skill_load', const {'skill': 'alpha'}),
  _toolResult(5, 's2', isError: !loaded, source: 'skills/alpha/SKILL.md'),
  _toolCall(6, 's3', 'skill_load', const {'skill': 'beta'}),
  _toolResult(7, 's3', isError: !loaded, source: 'skills/beta/SKILL.md'),
  _toolCall(8, 's4', 'skill_load', const {'skill': 'failed'}),
  _toolResult(9, 's4', isError: true),
  for (var i = 10; i <= rows; i++)
    IndexedConversationMessage(
      rowId: i,
      message: Message(
        role: MessageRole.user,
        content: 'filler message $i ${'x' * 120}',
      ),
    ),
  if (retainedReload) ...[
    _toolCall(rows + 1, 's5', 'skill_load', const {'skill': 'beta'}),
    _toolResult(rows + 2, 's5', source: 'skills/beta/SKILL.md'),
  ],
];

void main() {
  group('RequestPressureEvaluator', () {
    test(
      'uses adapter wire estimate instead of double-counting replay state',
      () {
        final evaluator = RequestPressureEvaluator();
        final beforeMessage = Message(
          role: MessageRole.assistant,
          content: 'c' * (359_000 * 4),
          reasoning: 'r' * (104_000 * 4),
        );
        final afterMessage = Message(
          role: MessageRole.assistant,
          content: 'c' * (82_000 * 4),
          reasoning: 'r' * (34_000 * 4),
        );
        final before = evaluator.evaluate(
          routeSignature: _route(),
          contextWindowTokens: 500_000,
          conversationMessages: [beforeMessage],
          systemPrompt: '',
          runtimeContext: '',
          toolSchemas: const [],
          wireEstimatedInputTokens: 359_000,
        );
        final after = evaluator.evaluate(
          routeSignature: _route(),
          contextWindowTokens: 500_000,
          conversationMessages: [afterMessage],
          systemPrompt: '',
          runtimeContext: '',
          toolSchemas: const [],
          wireEstimatedInputTokens: 82_000,
        );

        expect(before.estimatedRequestTokens, 359_000);
        expect(after.estimatedRequestTokens, 82_000);
        expect(before.components.historyTokens, 359_000);
        expect(after.components.historyTokens, 82_000);
        expect(before.components.providerReplayTokens, greaterThanOrEqualTo(0));
        expect(before.components.reasoningTokens, 0);
      },
    );

    test(
      'applies ratio threshold to the full window, capped by usable input',
      () {
        final evaluator = RequestPressureEvaluator(
          outputReservationTokens: 100,
          safetyBufferTokens: 100,
        );
        RequestPressureSnapshot snapshot(int tokens, double threshold) =>
            evaluator.evaluate(
              routeSignature: _route(),
              contextWindowTokens: 1_200,
              conversationMessages: const [],
              systemPrompt: '',
              runtimeContext: '',
              toolSchemas: const [],
              wireEstimatedInputTokens: tokens,
              thresholdRatio: threshold,
            );

        // W=1200, usable input 1000: 80% of W is 960 (Task 118).
        expect(snapshot(959, 0.80).exceedsThreshold, isFalse);
        expect(snapshot(960, 0.80).exceedsThreshold, isFalse);
        expect(snapshot(961, 0.80).exceedsThreshold, isTrue);
        // 85% of W is 1020 > usable 1000, so usable input protects instead.
        expect(snapshot(1_000, 0.85).exceedsThreshold, isFalse);
        expect(snapshot(1_001, 0.85).exceedsThreshold, isTrue);
        expect(snapshot(0, 0.85).thresholdCappedByUsableBudget, isTrue);
      },
    );

    // Task 118 Stage3B: the nominal threshold is the policy ratio of the
    // full resolved window W; the usable input budget only caps it.
    test('threshold uses the full window W, not usable input', () {
      final evaluator = RequestPressureEvaluator();
      RequestPressureSnapshot snapshot(int tokens, {double ratio = 0.90}) =>
          evaluator.evaluate(
            routeSignature: _route(),
            contextWindowTokens: 258_000,
            conversationMessages: const [],
            systemPrompt: '',
            runtimeContext: '',
            toolSchemas: const [],
            wireEstimatedInputTokens: tokens,
            thresholdRatio: ratio,
          );

      expect(snapshot(0).effectiveInputBudget, 252_880);
      expect(snapshot(0).thresholdTokens, 232_200);
      expect(snapshot(0).thresholdCappedByUsableBudget, isFalse);
      // Production observation 0572d8c2: 231735 lies between the internal
      // 227592 and the nominal 232200 and is below the nominal threshold.
      expect(snapshot(231_735).exceedsThreshold, isFalse);
      expect(snapshot(232_200).exceedsThreshold, isFalse);
      expect(snapshot(232_201).exceedsThreshold, isTrue);
      // Earlier auto b9992c3d: 235008 exceeds both thresholds.
      expect(snapshot(235_008).exceedsThreshold, isTrue);

      // A ratio whose nominal threshold exceeds usable input is capped and
      // reported as the internal protection, not as the nominal threshold.
      final capped = snapshot(0, ratio: 0.99);
      expect(capped.thresholdTokens, 252_880);
      expect(capped.thresholdCappedByUsableBudget, isTrue);
    });

    test('flags request above effective input budget', () {
      final evaluator = RequestPressureEvaluator(
        outputReservationTokens: 1000,
        safetyBufferTokens: 500,
      );
      final snapshot = evaluator.evaluate(
        routeSignature: _route(),
        contextWindowTokens: 4000,
        conversationMessages: [
          Message(role: MessageRole.user, content: 'x' * 20_000),
        ],
        systemPrompt: 'system',
        runtimeContext: 'runtime',
        toolSchemas: const [],
      );
      expect(snapshot.exceedsThreshold, isTrue);
      expect(snapshot.measurementKind, CompactionMeasurementKind.estimated);
    });

    test('is deterministic for under, at, and over threshold', () {
      final evaluator = RequestPressureEvaluator(
        outputReservationTokens: 100,
        safetyBufferTokens: 50,
      );
      // effectiveInputBudget = 1000 - 100 - 50 = 850
      RequestPressureSnapshot snap(String content) => evaluator.evaluate(
        routeSignature: _route(),
        contextWindowTokens: 1000,
        conversationMessages: [
          Message(role: MessageRole.user, content: content),
        ],
        systemPrompt: '',
        runtimeContext: '',
        toolSchemas: const [],
      );

      final under = snap('x' * 400); // ~100 tokens
      expect(under.exceedsThreshold, isFalse);
      expect(
        under.estimatedRequestTokens,
        lessThan(under.effectiveInputBudget),
      );

      final over = snap('x' * 4000); // ~1000 tokens
      expect(over.exceedsThreshold, isTrue);

      final atBoundary = evaluator.evaluate(
        routeSignature: _route(),
        contextWindowTokens: 1000,
        conversationMessages: const [],
        systemPrompt: 'y' * (850 * 4), // exactly 850 tokens
        runtimeContext: '',
        toolSchemas: const [],
      );
      expect(
        atBoundary.estimatedRequestTokens,
        atBoundary.effectiveInputBudget,
      );
      expect(atBoundary.exceedsThreshold, isFalse);
    });

    test('uses inputLimitTokens when distinct from context window', () {
      final evaluator = RequestPressureEvaluator(
        outputReservationTokens: 100,
        safetyBufferTokens: 50,
      );
      final snapshot = evaluator.evaluate(
        routeSignature: _route(),
        contextWindowTokens: 100_000,
        inputLimitTokens: 1000,
        conversationMessages: [
          Message(role: MessageRole.user, content: 'x' * 4000),
        ],
        systemPrompt: '',
        runtimeContext: '',
        toolSchemas: const [],
      );
      expect(snapshot.effectiveInputBudget, 850);
      expect(snapshot.exceedsThreshold, isTrue);
    });

    test('calculateEffectiveInputWindow contracts', () {
      // Default reservation is 4096 + 1024 = 5120
      // For window = 8192, 5120 < 8192, returns 8192 - 5120 = 3072
      expect(calculateEffectiveInputWindow(8192), 3072);

      // For window <= 5120, returns (window * 0.75).floor()
      expect(calculateEffectiveInputWindow(4000), 3000);

      // For window = 128000, normal reservation used
      expect(calculateEffectiveInputWindow(128000), 128000 - 5120);

      // Non-positive window returns 0
      expect(calculateEffectiveInputWindow(0), 0);
      expect(calculateEffectiveInputWindow(-10), 0);
    });

    test('route signature owns the evaluated window and schema cache key', () {
      final cache = <String, int>{};
      final evaluator = RequestPressureEvaluator(toolSchemaTokenCache: cache);
      const schemas = [
        {
          'name': 'read_file',
          'parameters': {'type': 'object'},
        },
      ];
      final openai = evaluator.evaluate(
        routeSignature: _route(),
        contextWindowTokens: 8_000,
        conversationMessages: const [],
        systemPrompt: '',
        runtimeContext: '',
        toolSchemas: schemas,
      );
      final anthropicRoute = RouteSignature(
        providerInstanceId: 'provider-2',
        templateId: 'anthropic',
        protocol: 'anthropic_compatible',
        normalizedBaseUrl: 'https://api.anthropic.example/v1',
        modelId: 'claude-sonnet',
        configRevision: 1,
        credentialRevision: 1,
      );
      final anthropic = evaluator.evaluate(
        routeSignature: anthropicRoute,
        contextWindowTokens: 200_000,
        conversationMessages: const [],
        systemPrompt: '',
        runtimeContext: '',
        toolSchemas: schemas,
      );
      expect(openai.routeSignature.modelId, 'gpt-4o');
      expect(openai.contextWindowTokens, 8_000);
      expect(anthropic.contextWindowTokens, 200_000);
      expect(cache.length, 2);
      expect(
        openai.components.toolSchemaTokens,
        anthropic.components.toolSchemaTokens,
      );
    });

    test('counts declared media bytes without treating base64 as text', () {
      final evaluator = RequestPressureEvaluator();
      final base64Blob = 'A' * 800;
      final snapshot = evaluator.evaluate(
        routeSignature: _route(),
        contextWindowTokens: 8_000,
        conversationMessages: [
          Message(
            role: MessageRole.user,
            content: 'data:image/png;base64,$base64Blob',
            metadata: const {'media_bytes': 2048},
          ),
        ],
        systemPrompt: '',
        runtimeContext: '',
        toolSchemas: const [],
      );
      expect(snapshot.components.historyTokens, 0);
      expect(snapshot.components.mediaTokens, greaterThan(0));
      expect(
        snapshot.components.mediaTokens,
        lessThan(CompactionTokenEstimator.estimateText(base64Blob)),
      );
      expect(snapshot.measurementKind, CompactionMeasurementKind.estimated);
    });
  });

  group('CompactionTailSelector', () {
    test('keeps tool call and result pair inside retained tail', () {
      const selector = CompactionTailSelector(minimumRecentMessages: 1);
      final timeline = [
        IndexedConversationMessage(
          rowId: 1,
          message: Message(role: MessageRole.user, content: 'run'),
        ),
        IndexedConversationMessage(
          rowId: 2,
          message: Message(
            role: MessageRole.assistant,
            content: '',
            toolCalls: [
              ToolCall(id: 't1', name: 'read', arguments: {'path': 'a.txt'}),
            ],
          ),
        ),
        IndexedConversationMessage(
          rowId: 3,
          message: Message(
            role: MessageRole.tool,
            content: 'ok',
            toolCallId: 't1',
          ),
        ),
        IndexedConversationMessage(
          rowId: 4,
          message: Message(role: MessageRole.user, content: 'thanks'),
        ),
      ];
      final selection = selector.select(
        timeline: timeline,
        tailTokenBudget: 80,
      );
      expect(selection.tailMessages.first.rowId, 2);
      expect(
        selection.tailMessages.any((m) => m.message.role == MessageRole.tool),
        isTrue,
      );
      expect(
        selection.sourceRange.end.rowId <
            selection.retainedTailRange.start.rowId,
        isTrue,
      );
      expect(selection.sourceRange.start.rowId, 1);
    });

    test('keeps owning assistant when tail starts inside tool batch', () {
      const selector = CompactionTailSelector(minimumRecentMessages: 4);
      final timeline = [
        IndexedConversationMessage(
          rowId: 1,
          message: Message(role: MessageRole.user, content: 'run batch'),
        ),
        IndexedConversationMessage(
          rowId: 2,
          message: Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(id: 't1', name: 'read', arguments: const {}),
              ToolCall(id: 't2', name: 'search', arguments: const {}),
              ToolCall(id: 't3', name: 'write', arguments: const {}),
            ],
          ),
        ),
        for (final entry in const [
          ('t1', 'first'),
          ('t2', 'second'),
          ('t3', 'third'),
        ])
          IndexedConversationMessage(
            rowId:
                3 +
                const [
                  ('t1', 'first'),
                  ('t2', 'second'),
                  ('t3', 'third'),
                ].indexOf(entry),
            message: Message(
              role: MessageRole.tool,
              content: entry.$2,
              toolCallId: entry.$1,
            ),
          ),
        IndexedConversationMessage(
          rowId: 6,
          message: Message(role: MessageRole.assistant, content: 'done'),
        ),
        IndexedConversationMessage(
          rowId: 7,
          message: Message(role: MessageRole.user, content: 'continue'),
        ),
      ];

      final selection = selector.select(timeline: timeline, tailTokenBudget: 0);

      expect(selection.tailMessages.first.rowId, 2);
      expect(
        selection.tailMessages
            .where((entry) => entry.message.role == MessageRole.tool)
            .map((entry) => entry.message.toolCallId),
        ['t1', 't2', 't3'],
      );
    });

    test('a trailing hook entry is never the newest exchange or the '
        'whole retained tail', () {
      const selector = CompactionTailSelector(minimumRecentMessages: 1);
      final timeline = [
        IndexedConversationMessage(
          rowId: 1,
          message: Message(role: MessageRole.user, content: 'older request'),
        ),
        IndexedConversationMessage(
          rowId: 2,
          message: Message(role: MessageRole.assistant, content: 'older reply'),
        ),
        IndexedConversationMessage(
          rowId: 3,
          message: Message(role: MessageRole.user, content: 'current request'),
        ),
        IndexedConversationMessage(
          rowId: 4,
          message: Message(role: MessageRole.assistant, content: 'current reply'),
        ),
        IndexedConversationMessage(
          rowId: 5,
          message: Message(
            role: MessageRole.user,
            content: 'hook context after compaction',
            metadata: const {
              'message_id': 'hook:tail-1',
              MessageHistoryIdentity.originKindKey:
                  MessageHistoryIdentity.hookOriginKind,
            },
          ),
        ),
      ];

      final selection = selector.select(timeline: timeline, tailTokenBudget: 0);

      expect(selection.retainedTailRange.start.rowId, 3);
      expect(selection.tailMessages.map((entry) => entry.rowId), [3, 4, 5]);
      expect(selection.sourceRange.end.rowId, 2);
    });

    test('a hook row between the user and assistant rows does not replace '
        'the real exchange in the retained tail', () {
      const selector = CompactionTailSelector(minimumRecentMessages: 1);
      final timeline = [
        IndexedConversationMessage(
          rowId: 1,
          message: Message(role: MessageRole.user, content: 'older request'),
        ),
        IndexedConversationMessage(
          rowId: 2,
          message: Message(role: MessageRole.assistant, content: 'older reply'),
        ),
        IndexedConversationMessage(
          rowId: 3,
          message: Message(role: MessageRole.user, content: 'current request'),
        ),
        IndexedConversationMessage(
          rowId: 4,
          message: Message(
            role: MessageRole.user,
            content: 'hook context before the reply',
            metadata: const {
              'message_id': 'hook:tail-2',
              MessageHistoryIdentity.originKindKey:
                  MessageHistoryIdentity.hookOriginKind,
            },
          ),
        ),
        IndexedConversationMessage(
          rowId: 5,
          message: Message(role: MessageRole.assistant, content: 'current reply'),
        ),
      ];

      final selection = selector.select(timeline: timeline, tailTokenBudget: 0);

      expect(selection.retainedTailRange.start.rowId, 3);
      expect(selection.tailMessages.map((entry) => entry.rowId), [3, 4, 5]);
      expect(selection.sourceRange.end.rowId, 2);
    });

    test('uses durable row identities independent of list indices', () {
      const selector = CompactionTailSelector(minimumRecentMessages: 2);
      final timeline = [
        IndexedConversationMessage(
          rowId: 100,
          message: Message(role: MessageRole.user, content: 'old ${'x' * 80}'),
        ),
        IndexedConversationMessage(
          rowId: 200,
          message: Message(
            role: MessageRole.assistant,
            content: 'mid ${'y' * 80}',
          ),
        ),
        IndexedConversationMessage(
          rowId: 300,
          message: Message(role: MessageRole.user, content: 'recent-a'),
        ),
        IndexedConversationMessage(
          rowId: 400,
          message: Message(role: MessageRole.user, content: 'recent-b'),
        ),
      ];
      final selection = selector.select(
        timeline: timeline,
        tailTokenBudget: 40,
      );
      expect(selection.retainedTailRange.end.rowId, 400);
      expect(selection.retainedTailRange.start.rowId, isNot(0));
      expect(selection.retainedTailRange.start.rowId, isNot(1));
      expect(
        selection.sourceRange.end.rowId <
            selection.retainedTailRange.start.rowId,
        isTrue,
      );
      expect(
        {100, 200, 300, 400}.contains(selection.sourceRange.start.rowId),
        isTrue,
      );
    });
  });

  group('CompactionToolPruner', () {
    test('keeps a generated picture link for the summary and the tail', () {
      const link = 'file:///home/.sanad/tool-media/s1/abc.png';
      const text =
          'Generated image (1024×1024, image/png, quality low, size square). '
          'Saved file: $link';
      final entry = IndexedConversationMessage(
        rowId: 1,
        message: Message(
          role: MessageRole.tool,
          toolCallId: 'call-1',
          content: text,
          toolResult: ToolExecutionResult(
            blocks: [
              ToolTextBlock(text: text),
              ToolImageBlock(
                dataBase64: 'iVBORw0KGgo=',
                mimeType: 'image/png',
                width: 1,
                height: 1,
                detail: ToolImageDetail.auto,
              ),
            ],
          ),
        ),
      );
      const pruner = CompactionToolPruner();
      for (final pruned in [
        pruner.pruneSourceMessages([entry], protectedTailStartRowId: 2),
        pruner.pruneOversizedForProjection([entry]),
      ]) {
        expect(pruned.single.message.toolResult!.displayText, contains(link));
      }
    });

    test('truncates old tool results without touching protected tail', () {
      const pruner = CompactionToolPruner(maxToolResultChars: 20);
      final messages = [
        IndexedConversationMessage(
          rowId: 1,
          message: Message(role: MessageRole.tool, content: 'x' * 100),
        ),
        IndexedConversationMessage(
          rowId: 5,
          message: Message(role: MessageRole.tool, content: 'keep verbatim'),
        ),
      ];
      final pruned = pruner.pruneSourceMessages(
        messages,
        protectedTailStartRowId: 5,
      );
      expect(pruned.first.message.content, contains('[truncated'));
      expect(pruned.last.message.content, 'keep verbatim');
      expect(pruner.estimatePruningSavings(messages, pruned), greaterThan(0));
    });

    test('describes media payloads for summarizer input', () {
      const pruner = CompactionToolPruner();
      final pruned = pruner.pruneSourceMessages([
        IndexedConversationMessage(
          rowId: 1,
          message: Message(
            role: MessageRole.user,
            content: 'data:image/png;base64,${'A' * 80}',
          ),
        ),
      ], protectedTailStartRowId: 99);
      expect(pruned.single.message.content, contains('media omitted'));
      expect(pruned.single.message.content, isNot(contains('AAAA')));
    });

    test(
      'preserves tool identity and provider state while pruning arguments',
      () {
        const pruner = CompactionToolPruner(maxArgumentChars: 20);
        const providerState = LLMProviderState(
          namespace: 'test',
          data: {'opaque_id': 'provider-call-1'},
        );
        final original = Message(
          role: MessageRole.assistant,
          toolCalls: [
            ToolCall(
              id: 'call-1',
              name: 'write_file',
              arguments: {'path': 'important.txt', 'payload': 'x' * 200},
              providerState: providerState,
            ),
          ],
        );

        final pruned = pruner.pruneSourceMessages([
          IndexedConversationMessage(rowId: 1, message: original),
        ], protectedTailStartRowId: 2);
        final call = pruned.single.message.toolCalls!.single;

        expect(call.id, 'call-1');
        expect(call.name, 'write_file');
        expect(call.providerState, same(providerState));
        expect(call.arguments['_truncated'], isTrue);
        expect(call.arguments['preview'], isA<String>());
        expect(original.toolCalls!.single.arguments, contains('payload'));
      },
    );
  });

  group('CompactionContinuityValidator', () {
    test('ignores semantic labels quoted by tool output', () {
      final validator = CompactionContinuityValidator();

      final anchors = validator.extractAnchors([
        IndexedConversationMessage(
          rowId: 1,
          message: Message(
            role: MessageRole.tool,
            content: 'goal: fixture goal\nblocker: fixture blocker',
            toolCallId: 'call-read-source',
          ),
        ),
      ]);

      expect(
        anchors,
        contains(
          isA<CompactionContinuityAnchor>()
              .having((anchor) => anchor.key, 'key', 'tool_side_effect')
              .having((anchor) => anchor.value, 'value', 'call-read-source'),
        ),
      );
      expect(
        anchors.where((anchor) => anchor.key != 'tool_side_effect'),
        isEmpty,
      );
    });

    test('ignores semantic labels from a machine-origin hook entry', () {
      final validator = CompactionContinuityValidator();

      final anchors = validator.extractAnchors([
        IndexedConversationMessage(
          rowId: 1,
          message: Message(
            role: MessageRole.user,
            content: 'goal: hook text\nblocker: hook blocker',
            metadata: const {
              'message_id': 'hook:anchor-1',
              MessageHistoryIdentity.originKindKey:
                  MessageHistoryIdentity.hookOriginKind,
            },
          ),
        ),
      ]);

      expect(anchors, isEmpty);
    });

    test('keeps user-authored semantic labels as continuity anchors', () {
      final validator = CompactionContinuityValidator();

      final anchors = validator.extractAnchors([
        IndexedConversationMessage(
          rowId: 1,
          message: Message(
            role: MessageRole.user,
            content: 'goal: preserve drafts\nblocker: stale composer state',
          ),
        ),
      ]);

      expect(
        anchors.where((anchor) => anchor.critical).map((anchor) => anchor.key),
        containsAll(['goal', 'blocker']),
      );
    });

    test('a label inside another word never arms an anchor', () {
      final validator = CompactionContinuityValidator();

      final anchors = validator.extractAnchors([
        IndexedConversationMessage(
          rowId: 1,
          message: Message(
            role: MessageRole.user,
            content:
                'Task: fix GitHub issue #338 - "Installer rollback on Linux". '
                'The installer copies files and then fails in the rollback '
                'path, so the daemon must self-heal on the next start.',
          ),
        ),
        IndexedConversationMessage(
          rowId: 2,
          message: Message(
            role: MessageRole.user,
            content: 'mask: 0.0.0.0/0\nasked about: the rollback ordering',
          ),
        ),
      ]);

      expect(anchors.where((anchor) => anchor.key == 'ask'), isEmpty);
      expect(anchors.where((anchor) => anchor.key == 'blocker'), isEmpty);
      expect(anchors, isEmpty);
    });

    test('a label owns its line, with list and heading prefixes allowed', () {
      final validator = CompactionContinuityValidator();

      final anchors = validator.extractAnchors([
        IndexedConversationMessage(
          rowId: 1,
          message: Message(
            role: MessageRole.user,
            content:
                'Goal: ship the anchored extraction\n'
                '> - pending ask: finish the regression\n'
                '## Blocker: rollback leaves state on disk\n'
                'We agreed that goal: mid-paragraph text is prose, not a label.',
          ),
        ),
      ]);

      final byKey = {for (final anchor in anchors) anchor.key: anchor};
      expect(byKey.keys, containsAll(['goal', 'pending ask', 'blocker']));
      expect(byKey['goal']!.value, 'ship the anchored extraction');
      expect(byKey['pending ask']!.value, 'finish the regression');
      expect(byKey['blocker']!.value, 'rollback leaves state on disk');
      expect(byKey['goal']!.critical, isTrue);
      // The mid-paragraph occurrence is not a second goal anchor.
      expect(anchors.where((anchor) => anchor.key == 'goal'), hasLength(1));
      expect(anchors.where((anchor) => anchor.key == 'ask'), isEmpty);
    });

    test('duplicate labels keep one anchor per key', () {
      final validator = CompactionContinuityValidator();

      final anchors = validator.extractAnchors([
        IndexedConversationMessage(
          rowId: 1,
          message: Message(
            role: MessageRole.user,
            content: 'goal: first statement of intent',
          ),
        ),
        IndexedConversationMessage(
          rowId: 2,
          message: Message(
            role: MessageRole.user,
            content: 'goal: second statement of intent',
          ),
        ),
      ]);

      expect(anchors, hasLength(1));
      expect(anchors.single.key, 'goal');
      expect(anchors.single.value, 'first statement of intent');
    });

    test('an overlong label value is reported but never critical', () {
      final validator = CompactionContinuityValidator();
      final overlong = 'x' * 400;

      final anchors = validator.extractAnchors([
        IndexedConversationMessage(
          rowId: 1,
          message: Message(role: MessageRole.user, content: 'goal: $overlong'),
        ),
      ]);

      expect(anchors, hasLength(1));
      expect(anchors.single.key, 'goal');
      expect(anchors.single.critical, isFalse);

      final result = validator.validate(
        summary: const CompactionInternalSummary(
          currentGoal: 'a short restatement',
          remainingWork: 'continue',
        ),
        anchors: anchors,
      );
      expect(result.passed, isTrue);
      expect(result.missingAnchors, isEmpty);
    });

    test('redacts secret-like tokens before anchor validation', () {
      final validator = CompactionContinuityValidator();
      const secret = 'sk-ant-api03-test-secret-value';
      final result = validator.validate(
        summary: CompactionInternalSummary(
          currentGoal: 'Continue OAuth rollout',
          remainingWork: 'Rotate credentials safely',
          constraints: secret,
        ),
        anchors: const [
          CompactionContinuityAnchor(key: 'goal', value: 'OAuth rollout'),
        ],
      );

      expect(result.passed, isTrue);
      expect(result.missingAnchors, isEmpty);
    });
  });

  group('CompactionSummaryPrompt', () {
    test('bounds prompt passes and redacts source material', () {
      final passes = CompactionSummaryPrompt.buildPasses(
        sourceMessages: [
          for (var index = 0; index < 12; index++)
            IndexedConversationMessage(
              rowId: index + 1,
              message: Message(
                role: MessageRole.user,
                content:
                    'goal: retain context $index sk-ant-api03-test-secret-value ${'x' * 100}',
              ),
            ),
        ],
        previousSummary: const CompactionInternalSummary(
          currentGoal: 'Previous goal',
          remainingWork: 'Previous pending work',
        ),
        maxPromptTokens: 120,
        maxPasses: 3,
      );

      expect(passes, hasLength(3));
      expect(passes.first, contains('Previous summary anchor'));
      expect(passes.join(), isNot(contains('sk-ant-api03-test-secret-value')));
    });

    test('strips provider reasoning markup before parsing', () {
      final summary = CompactionSummaryParser.parse('''
<reasoning>private provider reasoning</reasoning>
{"schemaVersion":1,"currentGoal":"Ship safely","latestUserRequest":"Finish the task","successCriteria":"Tests pass","constraints":"none","completedWork":"Implementation","activeState":"Verification","criticalContext":"Preserve route","decisions":"none","blockers":"none","filesAndPaths":"none","pendingAsks":"Finish","remainingWork":"Run verification"}
''');

      expect(summary.currentGoal, 'Ship safely');
      expect(summary.remainingWork, 'Run verification');
      expect(
        CompactionSummaryPrompt.formatSummary(summary),
        isNot(contains('private provider reasoning')),
      );
    });
  });

  group('Compaction skill reminder', () {
    test('names loads and SKILL.md paths from any tool, deduplicated', () {
      expect(
        _removed(
          source: [
            _toolCall(1, 't', 'terminal', const {
              'command':
                  'cat /skills/alpha/SKILL.md\n'
                  '/skills/next/SKILL.md\n'
                  'cat /a/SKILL.md/child /b/SKILL.md.bak\n'
                  r'cat $HOME/skills/SKILL.md /skills/*/SKILL.md',
            }),
            _toolResult(2, 't'),
            _toolCall(3, 'r', 'file_read', const {
              'path': '/skills/beta/SKILL.md',
            }),
            _toolResult(4, 'r'),
            _toolCall(5, 'l', 'skill_load', const {'skill': 'gamma'}),
            _toolResult(6, 'l', source: '/skills/gamma/SKILL.md'),
            _toolCall(7, 'again', 'terminal', const {
              'command': 'cat /skills/alpha/SKILL.md',
            }),
            _toolResult(8, 'again'),
            _toolCall(9, 'n', 'file_read', const {
              'path': '/skills/delta/not-a-skill.md',
            }),
            _toolResult(10, 'n'),
            _toolCall(11, 'large', 'terminal', {
              'nonJson': double.nan,
              'command': '${'x' * (200 * 1024)}\ncat /skills/large/SKILL.md',
            }),
          ],
        ),
        ['alpha', 'next', 'beta', 'gamma', 'large'],
      );
    });

    test('a loaded and read skill is named once by its folder', () {
      for (final loadFirst in [true, false]) {
        final load = _toolCall(1, 'l', 'skill_load', const {
          'skill': 'graphify',
        });
        final loadResult = _toolResult(
          2,
          'l',
          source: '/repo/.agents/skills/graphify/SKILL.md',
        );
        final read = _toolCall(3, 'r', 'file_read', const {
          'path': '/repo/.agents/skills/graphify/SKILL.md',
        });
        final readResult = _toolResult(4, 'r');
        expect(
          _removed(
            source: loadFirst
                ? [load, loadResult, read, readResult]
                : [read, readResult, load, loadResult],
          ),
          ['graphify'],
          reason: 'loadFirst: $loadFirst',
        );
      }
    });

    test('a skill whose declared name differs from its folder is named by folder', () {
      final load = _toolCall(1, 'l', 'skill_load', const {
        'skill': 'Sanad Pull Request Review',
      });
      final loadResult = _toolResult(
        2,
        'l',
        source:
            '/repo/.agents/skills/sanad-pull-request-review/SKILL.md',
      );
      expect(
        _removed(source: [load, loadResult]),
        ['sanad-pull-request-review'],
      );
      expect(
        _removed(
          source: [
            load,
            loadResult,
            _toolCall(3, 'r', 'file_read', const {
              'path':
                  '/repo/.agents/skills/sanad-pull-request-review/SKILL.md',
            }),
            _toolResult(4, 'r'),
          ],
        ),
        ['sanad-pull-request-review'],
      );
    });

    test('a loaded and a read root of the same name stay distinguishable', () {
      expect(
        _removed(
          source: [
            _toolCall(1, 'l', 'skill_load', const {'skill': 'graphify'}),
            _toolResult(
              2,
              'l',
              source: '/repo/.agents/skills/graphify/SKILL.md',
            ),
            _toolCall(3, 'r', 'file_read', const {
              'path': '/home/.sanad/skills/graphify/SKILL.md',
            }),
            _toolResult(4, 'r'),
          ],
        ),
        [
          '/repo/.agents/skills/graphify/SKILL.md',
          '/home/.sanad/skills/graphify/SKILL.md',
        ],
      );
    });

    test('a tail skill in another root does not hide the removed load', () {
      expect(
        _removed(
          source: [
            _toolCall(1, 'l', 'skill_load', const {'skill': 'graphify'}),
            _toolResult(
              2,
              'l',
              source: '/repo/.agents/skills/graphify/SKILL.md',
            ),
          ],
          tail: [
            _toolCall(3, 'r', 'file_read', const {
              'path': '/home/.sanad/skills/graphify/SKILL.md',
            }),
            _toolResult(4, 'r'),
          ],
        ),
        ['/repo/.agents/skills/graphify/SKILL.md'],
      );
    });

    test('a path outside any skill root keeps its path', () {
      expect(
        _removed(
          source: [
            _toolCall(1, 'r', 'file_read', const {
              'path': '/tmp/foo/SKILL.md',
            }),
            _toolResult(2, 'r'),
          ],
        ),
        ['/tmp/foo/SKILL.md'],
      );
    });

    test('the same folder name in two roots stays distinguishable', () {
      expect(
        _removed(
          source: [
            _toolCall(1, 'a', 'file_read', const {
              'path': '/repo/.agents/skills/graphify/SKILL.md',
            }),
            _toolResult(2, 'a'),
            _toolCall(3, 'b', 'file_read', const {
              'path': '/home/.sanad/skills/graphify/SKILL.md',
            }),
            _toolResult(4, 'b'),
          ],
        ),
        [
          '/repo/.agents/skills/graphify/SKILL.md',
          '/home/.sanad/skills/graphify/SKILL.md',
        ],
      );
    });

    test('skips variable paths and failed loads and subtracts the tail', () {
      expect(
        _removed(
          source: [
            _toolCall(1, 'v', 'terminal', const {
              'command': r'cat $HOME/skills/alpha/SKILL.md',
            }),
            _toolResult(2, 'v'),
            _toolCall(3, 'f', 'skill_load', const {'skill': 'failed'}),
            _toolResult(4, 'f', isError: true),
            _toolCall(5, 'k', 'skill_load', const {'skill': 'kept'}),
            _toolResult(6, 'k', source: '/skills/kept/SKILL.md'),
            _toolCall(7, 'a', 'file_read', const {
              'path': '/skills/alpha/SKILL.md',
            }),
            _toolResult(8, 'a'),
          ],
          tail: [
            _toolCall(9, 't', 'skill_load', const {'skill': 'kept'}),
            _toolResult(10, 't', source: '/skills/kept/SKILL.md'),
          ],
        ),
        ['alpha'],
      );
    });

    test('reminder is the last line, absent without names, and single-line', () {
      const withSkills = CompactionInternalSummary(
        currentGoal: 'goal',
        loadedSkillNames: ['A', 'multi\nline', 'B'],
      );
      const withoutSkills = CompactionInternalSummary(currentGoal: 'goal');
      final formatted = CompactionSummaryProjection.format(
        withSkills,
        names: true,
      );

      expect(
        formatted.split('\n').last,
        'Skills loaded earlier in this conversation; compaction removed their '
        'text: `A`, `B`. Before you continue, reload the ones that define your '
        'current role or that your current task needs. Skip those that only '
        'served finished side work.',
      );
      expect(
        CompactionSummaryProjection.format(withoutSkills, names: true),
        isNot(contains('Skills loaded earlier')),
      );
      expect(
        CompactionSummaryProjection.format(withSkills),
        isNot(contains('Skills loaded earlier')),
        reason: 'plain rendering takes no names',
      );
      expect(
        formatted,
        isNot(contains('multi')),
        reason: 'a multiline name is skipped, never split across lines',
      );
    });

    test('a summary row written before the skill list still reads', () {
      final legacy = CompactionOperationCodec.decodeSummary(
        '{"currentGoal":"Old goal","latestUserRequest":"u",'
        '"activeState":"a","criticalContext":"c","remainingWork":"r"}',
      );
      expect(legacy.loadedSkillNames, isEmpty);

      final roundTrip = CompactionOperationCodec.decodeSummary(
        CompactionOperationCodec.encodeSummary(
          const CompactionInternalSummary(
            currentGoal: 'Goal',
            loadedSkillNames: ['alpha', 'skills/beta/SKILL.md'],
          ),
        ),
      );
      expect(roundTrip.loadedSkillNames, ['alpha', 'skills/beta/SKILL.md']);
    });
  });

  group('ContextCompactionEngine', () {
    test('rejects empty summary sections', () async {
      final engine = ContextCompactionEngine(
        summarizer: _EmptySummarySummarizer(),
      );
      await expectLater(
        engine.buildCandidate(_request(timeline: _timeline())),
        throwsA(isA<CompactionEngineFailure>()),
      );
    });

    test('adds only a new suffix to provider-confirmed input usage', () {
      final evaluator = RequestPressureEvaluator();
      final measured = Message(
        role: MessageRole.user,
        content: 'already measured',
      );
      final snapshot = evaluator.evaluate(
        routeSignature: _route(),
        contextWindowTokens: 8_000,
        conversationMessages: [
          measured,
          Message(role: MessageRole.tool, content: 'new suffix'),
        ],
        systemPrompt: 'system',
        runtimeContext: 'runtime',
        toolSchemas: const [],
        confirmedInputUsage: ConfirmedInputUsageBaseline(
          routeSignature: _route(),
          inputTokens: 7_500,
          conversationMessages: [measured],
          systemPrompt: 'system',
          runtimeContext: 'runtime',
          toolSchemas: const [],
        ),
      );
      expect(snapshot.measurementKind, CompactionMeasurementKind.mixed);
      expect(snapshot.confirmedInputTokens, 7_500);
      expect(snapshot.estimatedRequestTokens, greaterThan(7_500));
    });

    test('uses provider input usage as baseline for unchanged request', () {
      final evaluator = RequestPressureEvaluator();
      final snapshot = evaluator.evaluate(
        routeSignature: _route(),
        contextWindowTokens: 8_000,
        conversationMessages: [
          Message(role: MessageRole.user, content: 'already measured'),
        ],
        systemPrompt: 'system',
        runtimeContext: 'runtime',
        toolSchemas: const [],
        confirmedInputUsage: ConfirmedInputUsageBaseline(
          routeSignature: _route(),
          inputTokens: 7_500,
          conversationMessages: [
            Message(role: MessageRole.user, content: 'already measured'),
          ],
          systemPrompt: 'system',
          runtimeContext: 'runtime',
          toolSchemas: const [],
        ),
      );

      expect(snapshot.estimatedRequestTokens, 7_500);
      expect(snapshot.measurementKind, CompactionMeasurementKind.confirmed);
      expect(snapshot.exceedsThreshold, isTrue);
    });

    test(
      'provider-confirmed usage outranks an inflated full-wire estimate',
      () {
        final evaluator = RequestPressureEvaluator();
        final baselineWire = WireInputMeasurement(
          estimatedTokens: 315_700,
          stableMaterialFingerprint: 'instructions-and-tools',
          inputItemFingerprints: ['measured-prefix'],
        );
        final nextWire = WireInputMeasurement(
          estimatedTokens: 316_900,
          stableMaterialFingerprint: 'instructions-and-tools',
          inputItemFingerprints: ['measured-prefix', 'small-tool-suffix'],
        );
        final snapshot = evaluator.evaluate(
          routeSignature: _route(),
          contextWindowTokens: 400_000,
          conversationMessages: [
            Message(role: MessageRole.user, content: 'local metadata changed'),
          ],
          systemPrompt: '',
          runtimeContext: '',
          toolSchemas: const [],
          confirmedInputUsage: ConfirmedInputUsageBaseline(
            routeSignature: _route(),
            inputTokens: 260_537,
            conversationMessages: [
              Message(role: MessageRole.user, content: 'older local form'),
            ],
            systemPrompt: '',
            runtimeContext: '',
            toolSchemas: const [],
            wireMeasurement: baselineWire,
          ),
          wireEstimatedInputTokens: nextWire.estimatedTokens,
          wireMeasurement: nextWire,
          thresholdRatio: 0.80,
        );

        expect(snapshot.measurementKind, CompactionMeasurementKind.mixed);
        expect(snapshot.confirmedInputTokens, 260_537);
        expect(snapshot.estimatedRequestTokens, 261_737);
        expect(snapshot.exceedsThreshold, isFalse);
      },
    );

    test(
      'invalidates confirmed usage after route or measured-prefix change',
      () {
        final evaluator = RequestPressureEvaluator();
        final measured = Message(
          role: MessageRole.user,
          content: 'measured prefix',
        );
        final baseline = ConfirmedInputUsageBaseline(
          routeSignature: _route(),
          inputTokens: 7_500,
          conversationMessages: [measured],
          systemPrompt: 'system',
          runtimeContext: 'runtime',
          toolSchemas: const [],
        );

        final changedPrefix = evaluator.evaluate(
          routeSignature: _route(),
          contextWindowTokens: 8_000,
          conversationMessages: [
            Message(role: MessageRole.user, content: 'replaced prefix'),
          ],
          systemPrompt: 'system',
          runtimeContext: 'runtime',
          toolSchemas: const [],
          confirmedInputUsage: baseline,
        );
        final changedRoute = evaluator.evaluate(
          routeSignature: RouteSignature(
            providerInstanceId: 'provider-1',
            templateId: 'openai',
            protocol: 'openai_compatible',
            normalizedBaseUrl: 'https://api.example.com/v1',
            modelId: 'gpt-4.1',
            configRevision: 1,
            credentialRevision: 1,
          ),
          contextWindowTokens: 8_000,
          conversationMessages: [measured],
          systemPrompt: 'system',
          runtimeContext: 'runtime',
          toolSchemas: const [],
          confirmedInputUsage: baseline,
        );

        for (final snapshot in [changedPrefix, changedRoute]) {
          expect(snapshot.measurementKind, CompactionMeasurementKind.estimated);
          expect(snapshot.confirmedInputTokens, isNull);
          expect(snapshot.estimatedRequestTokens, isNot(7_500));
        }
      },
    );

    group('ContextCompactionEngine core', () {
      test('returns null when pressure is below threshold', () async {
        final engine = ContextCompactionEngine();
        final candidate = await engine.buildCandidate(
          CompactionEngineRequest(
            compactionId: 'cmp-small',
            sessionId: 'session-1',
            trigger: CompactionTrigger.auto,
            sourceRevision: const CompactionHistoryRevision(1),
            routeSignature: _route(),
            contextWindowTokens: 128_000,
            timeline: [
              IndexedConversationMessage(
                rowId: 1,
                message: Message(role: MessageRole.user, content: 'short'),
              ),
            ],
            systemPrompt: 'system prompt',
            runtimeContext: 'runtime',
            toolSchemas: const [],
            targetRequestTokens: 2_000,
          ),
        );
        expect(candidate, isNull);
      });

      test(
        'returns null when forced pressure has no compressible head',
        () async {
          final engine = ContextCompactionEngine();
          final candidate = await engine.buildCandidate(
            CompactionEngineRequest(
              compactionId: 'cmp-no-head',
              sessionId: 'session-1',
              trigger: CompactionTrigger.auto,
              sourceRevision: const CompactionHistoryRevision(1),
              routeSignature: _route(),
              contextWindowTokens: 4_000,
              timeline: [
                IndexedConversationMessage(
                  rowId: 1,
                  message: Message(
                    role: MessageRole.user,
                    content: 'new conversation ${'x' * 20_000}',
                  ),
                ),
              ],
              systemPrompt: 'system prompt',
              runtimeContext: 'runtime',
              toolSchemas: const [],
              targetRequestTokens: 300,
            ),
            force: true,
          );

          expect(candidate, isNull);
        },
      );

      test('builds validated candidate under target budget', () async {
        final engine = ContextCompactionEngine();
        final candidate = await engine.buildCandidate(
          _request(timeline: _timeline()),
        );
        expect(candidate, isNotNull);
        expect(candidate!.continuityResult.passed, isTrue);
        expect(
          candidate.metrics.estimatedRequestTokensAfter,
          lessThan(candidate.metrics.estimatedRequestTokensBefore),
        );
        expect(candidate.metrics.retainedTailTokens, lessThanOrEqualTo(500));
        expect(
          candidate.internalSummary.currentGoal,
          contains('ship compaction'),
        );
      });

      test('tool output labels do not fail candidate continuity', () async {
        final timeline = <IndexedConversationMessage>[
          ..._timeline().take(4),
          IndexedConversationMessage(
            rowId: 5,
            message: Message(
              role: MessageRole.assistant,
              toolCalls: [
                ToolCall(
                  id: 'call-read-plan',
                  name: 'file_read',
                  arguments: const {'path': 'docs/plan.md'},
                ),
              ],
            ),
          ),
          IndexedConversationMessage(
            rowId: 6,
            message: Message(
              role: MessageRole.tool,
              toolCallId: 'call-read-plan',
              content:
                  'goal: quoted fixture goal\nblocker: quoted fixture blocker',
            ),
          ),
          for (var rowId = 7; rowId <= 42; rowId++)
            IndexedConversationMessage(
              rowId: rowId,
              message: Message(
                role: MessageRole.user,
                content: 'filler message $rowId ${'x' * 120}',
              ),
            ),
        ];

        final candidate = await ContextCompactionEngine().buildCandidate(
          _request(timeline: timeline),
        );

        expect(candidate, isNotNull);
        expect(candidate!.continuityResult.passed, isTrue);
        expect(
          candidate.internalSummary.currentGoal,
          contains('ship compaction'),
        );
      });

      test('rejects candidate when critical anchor is dropped', () async {
        final summarizer = _DropGoalSummarizer();
        final engine = ContextCompactionEngine(summarizer: summarizer);
        await expectLater(
          engine.buildCandidate(_request(timeline: _timeline())),
          throwsA(
            isA<CompactionEngineFailure>()
                .having(
                  (failure) => failure.reason,
                  'reason',
                  CompactionFailureReason.continuityValidationFailed,
                )
                .having(
                  (failure) => failure.antiThrashing?.repairAttempts,
                  'repair attempts',
                  1,
                )
                .having(
                  (failure) => failure.antiThrashing?.noProgress,
                  'no progress',
                  isTrue,
                ),
          ),
        );
        expect(summarizer.calls, 2);
      });

      test(
        'rejects a summary projection that makes no budget progress',
        () async {
          final engine = ContextCompactionEngine(
            summarizer: _NoProgressSummarizer(),
          );

          await expectLater(
            engine.buildCandidate(_request(timeline: _timeline())),
            throwsA(
              isA<CompactionEngineFailure>().having(
                (failure) => failure.reason,
                'reason',
                CompactionFailureReason.projectionStillOverBudget,
              ),
            ),
          );
        },
      );

      test(
        'repeated compaction keeps goal anchor with previous summary',
        () async {
          final engine = ContextCompactionEngine();
          // The complete-request target must leave room for a multi-row tail
          // next to the 4096 summary reservation, so the repeat has a head
          // left.
          final first = await engine.buildCandidate(
            _request(timeline: _timeline(), targetRequestTokens: 4_700),
          );
          expect(first, isNotNull);
          // Pressure measures the active projection (previous summary plus the
          // rows after its source range), so the repeat is forced here rather
          // than triggered by the canonical head behind the boundary.
          final second = await engine.buildCandidate(
            _request(
              timeline: _timeline(),
              previousSummary: first!.internalSummary,
              previousSourceRange: first.sourceRange,
              targetRequestTokens: 4_700,
            ),
            force: true,
          );
          expect(second, isNotNull);
          expect(
            second!.sourceRange.start.rowId,
            greaterThan(first.sourceRange.end.rowId),
          );
          expect(
            second.internalSummary.currentGoal,
            contains('ship compaction'),
          );
          expect(
            second.internalSummary.remainingWork,
            isNot(contains('unrelated task')),
          );
        },
      );

      test('candidate reminder names this source range', () async {
        final candidate = await ContextCompactionEngine().buildCandidate(
          _request(
            timeline: _skillTimeline(retainedReload: true),
            targetRequestTokens: 2_600,
          ),
        );

        expect(candidate, isNotNull);
        expect(candidate!.internalSummary.loadedSkillNames, ['alpha']);
      });

      test('candidate measurement counts the reminder line exactly', () async {
        Future<CompactionCandidate?> build({required bool loaded}) =>
            ContextCompactionEngine().buildCandidate(
              _request(
                timeline: _skillTimeline(loaded: loaded),
                targetRequestTokens: 2_600,
              ),
            );
        final withLine = await build(loaded: true);
        final withoutLine = await build(loaded: false);

        expect(withLine, isNotNull);
        expect(withoutLine, isNotNull);
        expect(withLine!.internalSummary.loadedSkillNames, ['alpha', 'beta']);
        expect(withoutLine!.internalSummary.loadedSkillNames, isEmpty);
        // The two requests differ only in the tool results of the source
        // range, so their measured size differs exactly by the reminder line.
        expect(
          withLine.metrics.estimatedRequestTokensAfter -
              withoutLine.metrics.estimatedRequestTokensAfter,
          CompactionTokenEstimator.estimateText(
                CompactionSummaryProjection.format(
                  withLine.internalSummary,
                  names: true,
                ),
              ) -
              CompactionTokenEstimator.estimateText(
                CompactionSummaryProjection.format(withoutLine.internalSummary),
              ),
        );
      });

      test('a later compaction keeps the prior prose and hides the reminder '
          'from fit and send', () async {
        const previous = CompactionInternalSummary(
          currentGoal: 'ship compaction safely',
          latestUserRequest: 'continue',
          activeState: 'running',
          criticalContext: 'context',
          remainingWork:
              'keep this. Skills loaded earlier in this conversation; '
              'compaction removed their text:',
          loadedSkillNames: ['alpha'],
        );
        final history = [
          Message(role: MessageRole.system, content: 'system prompt'),
          Message(
            role: MessageRole.user,
            content: CompactionSummaryProjection.format(previous, names: true),
            metadata: const {
              CompactionSummaryProjection.projectionMetadataKey: true,
            },
          ),
        ];
        final instruction = CompactionSummaryPrompt.buildJsonInstruction();
        final plainBase = summaryPassBase(history, previous);
        final passTokens = CompactionTokenEstimator.estimateMessages([
          ...plainBase,
          Message(role: MessageRole.user, content: instruction),
        ]);
        // The plain base fits and the rendered line does not: a fit check on
        // the rendered history would skip the full pass.
        final window = (passTokens / 0.75).ceil() + 1;

        final summarizer = _TestProviderSummarizer([
          (request) => CompactionProviderResult(
            content: jsonEncode(
              CompactionSummaryPrompt.toJsonMap(
                const CompactionInternalSummary(
                  currentGoal: 'ship compaction safely',
                  latestUserRequest: 'continue',
                  activeState: 'running',
                  criticalContext: 'context',
                  remainingWork: 'verify',
                ),
              ),
            ),
            usage: const {},
            duration: Duration.zero,
          ),
        ]);
        final second = await ContextCompactionEngine(summarizer: summarizer)
            .buildCandidate(
              _request(
                timeline: _timeline(),
                previousSummary: previous,
                previousSourceRange: CompactionMessageRange(
                  start: const CompactionMessageIdentity(1),
                  end: const CompactionMessageIdentity(10),
                ),
                providerProjection: history,
                contextWindowTokens: window,
                targetRequestTokens: 300,
              ),
              force: true,
            );

        expect(second, isNotNull);
        expect(second!.internalSummary.loadedSkillNames, isEmpty);
        final decision = second.diagnostics?.decisionSnapshot;
        expect(decision, isNotNull);
        expect(
          decision!['full_pass_skipped'],
          isNull,
          reason: 'fit must price the same base that is sent',
        );
        final sentText = summarizer.recordedRequests.single.appendedProjection
            .map((message) => message.content ?? '')
            .join('\n');
        expect(sentText, contains('keep this.'));
        expect(sentText, isNot(contains('`alpha`')));
      });

      test(
        'huge recent tool output still yields measurable candidate',
        () async {
          final timeline = [
            ..._timeline(),
            IndexedConversationMessage(
              rowId: 41,
              message: Message(
                role: MessageRole.assistant,
                content: '',
                toolCalls: [
                  ToolCall(
                    id: 'huge',
                    name: 'read',
                    arguments: {'path': 'big.txt'},
                  ),
                ],
              ),
            ),
            IndexedConversationMessage(
              rowId: 42,
              message: Message(
                role: MessageRole.tool,
                content: 'PAYLOAD ${'z' * 20_000}',
                toolCallId: 'huge',
              ),
            ),
          ];
          final engine = ContextCompactionEngine(
            toolPruner: const CompactionToolPruner(maxToolResultChars: 80),
          );
          final candidate = await engine.buildCandidate(
            _request(timeline: timeline),
          );
          expect(candidate, isNotNull);
          expect(candidate!.retainedTailRange.end.rowId, 42);
          expect(
            candidate.metrics.estimatedRequestTokensAfter,
            lessThan(candidate.metrics.estimatedRequestTokensBefore),
          );
        },
      );

      test(
        'per-attempt summarization ledger records per-call usage, duration, pass kind, and outcome separately from aggregate',
        () async {
          final summarizer = _TestProviderSummarizer([
            (req) => CompactionProviderResult(
              content: jsonEncode(
                CompactionSummaryPrompt.toJsonMap(
                  const CompactionInternalSummary(
                    currentGoal: 'unrelated',
                    latestUserRequest: 'acknowledge',
                    activeState: 'running',
                    criticalContext: 'some context',
                    remainingWork: 'do stuff',
                  ),
                ),
              ),
              usage: const {
                'input_tokens': 1500,
                'cached_input_tokens': 500,
                'output_tokens': 80,
                'reasoning_tokens': 20,
              },
              duration: const Duration(milliseconds: 250),
            ),
            (req) => CompactionProviderResult(
              content: jsonEncode(
                CompactionSummaryPrompt.toJsonMap(
                  const CompactionInternalSummary(
                    currentGoal: 'ship compaction safely',
                    latestUserRequest: 'acknowledge',
                    activeState: 'running',
                    criticalContext: 'some context',
                    remainingWork: 'verify ledger',
                  ),
                ),
              ),
              usage: const {
                'input_tokens': 1200,
                'cached_input_tokens': 600,
                'output_tokens': 90,
                'reasoning_tokens': 30,
              },
              duration: const Duration(milliseconds: 300),
            ),
          ]);

          final engine = ContextCompactionEngine(summarizer: summarizer);
          final timeline = _timeline();
          final projection = [
            Message(role: MessageRole.system, content: 'system prompt'),
            for (final item in timeline) item.message,
          ];

          final candidate = await engine.buildCandidate(
            _request(timeline: timeline, providerProjection: projection),
          );

          expect(candidate, isNotNull);
          expect(candidate!.metrics.summarizationAttempts, 2);
          // Legacy aggregate semantics: CompactionMetrics records aggregate processing cost
          expect(candidate.metrics.summarizationInputTokens, 2700);
          expect(candidate.metrics.summarizationCachedInputTokens, 1100);
          expect(candidate.metrics.summarizationOutputTokens, 170);
          expect(candidate.metrics.summarizationReasoningTokens, 50);

          // Aggregate work is recorded separately in diagnostics
          final diag = candidate.diagnostics;
          expect(diag, isNotNull);
          expect(diag!.aggregateUsage['input_tokens'], 2700);
          expect(diag.aggregateUsage['cached_input_tokens'], 1100);
          expect(diag.aggregateUsage['output_tokens'], 170);
          expect(diag.aggregateUsage['reasoning_tokens'], 50);

          // Ledger has distinguishable per-attempt entries
          expect(diag.attempts, hasLength(2));
          final attempt0 = diag.attempts[0];
          expect(attempt0.passKind, 'full');
          expect(attempt0.requestId, 'compaction:cmp-engine:full:0');
          expect(attempt0.duration, const Duration(milliseconds: 250));
          expect(attempt0.inputTokens, 1500);
          expect(attempt0.cachedInputTokens, 500);
          expect(attempt0.outputTokens, 80);
          expect(attempt0.reasoningTokens, 20);
          expect(attempt0.outcome, 'validation_failed');
          expect(attempt0.failureReason, isNotNull);

          final attempt1 = diag.attempts[1];
          expect(attempt1.passKind, 'repair');
          expect(attempt1.requestId, 'compaction:cmp-engine:repair:1');
          expect(attempt1.duration, const Duration(milliseconds: 300));
          expect(attempt1.inputTokens, 1200);
          expect(attempt1.cachedInputTokens, 600);
          expect(attempt1.outputTokens, 90);
          expect(attempt1.reasoningTokens, 30);
          expect(attempt1.outcome, 'success');
          expect(attempt1.failureReason, isNull);
        },
      );

      test('the owning scope reaches every full and repair attempt', () async {
        final scope = RunCancellationScope(
          sessionId: 'session-1',
          runId: 'run-1',
          workItemId: 'work-1',
          generation: 1,
        );
        final summarizer = _TestProviderSummarizer([
          (req) => CompactionProviderResult(
            content: jsonEncode(
              CompactionSummaryPrompt.toJsonMap(
                const CompactionInternalSummary(
                  currentGoal: 'unrelated',
                  latestUserRequest: 'acknowledge',
                  activeState: 'running',
                  criticalContext: 'some context',
                  remainingWork: 'do stuff',
                ),
              ),
            ),
            usage: const {},
            duration: Duration.zero,
          ),
          (req) => CompactionProviderResult(
            content: jsonEncode(
              CompactionSummaryPrompt.toJsonMap(
                const CompactionInternalSummary(
                  currentGoal: 'ship compaction safely',
                  latestUserRequest: 'acknowledge',
                  activeState: 'running',
                  criticalContext: 'some context',
                  remainingWork: 'verify scope',
                ),
              ),
            ),
            usage: const {},
            duration: Duration.zero,
          ),
        ]);
        final engine = ContextCompactionEngine(summarizer: summarizer);
        final timeline = _timeline();
        final candidate = await engine.buildCandidate(
          _request(
            timeline: timeline,
            providerProjection: [
              Message(role: MessageRole.system, content: 'system prompt'),
              for (final item in timeline) item.message,
            ],
            providerRequestOptions: LLMRequestOptions(
              sessionId: 'session-1',
              cancellationScope: scope,
            ),
          ),
        );

        expect(candidate, isNotNull);
        expect(summarizer.recordedRequests, hasLength(2));
        for (final request in summarizer.recordedRequests) {
          expect(request.options.cancellationScope, same(scope));
        }
      });

      test('the owning scope reaches recovery chunk attempts', () async {
        final scope = RunCancellationScope(
          sessionId: 'session-1',
          runId: 'run-1',
          workItemId: 'work-1',
          generation: 1,
        );
        final summarizer = _AlwaysValidProviderSummarizer();
        final engine = ContextCompactionEngine(summarizer: summarizer);
        final timeline = _timeline();
        final candidate = await engine.buildCandidate(
          _request(
            timeline: timeline,
            providerProjection: [
              Message(role: MessageRole.system, content: 'system prompt'),
              for (final item in timeline) item.message,
            ],
            providerRequestOptions: LLMRequestOptions(
              sessionId: 'session-1',
              cancellationScope: scope,
              maxOutputTokens: 2_900,
            ),
          ),
          force: true,
        );

        expect(candidate, isNotNull);
        expect(
          summarizer.requests.any(
            (request) => request.options.requestId!.contains(':chunk:'),
          ),
          isTrue,
          reason: 'the full pass cannot fit, so recovery chunks run',
        );
        for (final request in summarizer.requests) {
          expect(request.options.cancellationScope, same(scope));
        }
      });

      test('a scope closed during a pass stops the repair attempt', () async {
        final scope = RunCancellationScope(
          sessionId: 'session-1',
          runId: 'run-1',
          workItemId: 'work-1',
          generation: 1,
        );
        final summarizer = _TestProviderSummarizer([
          (req) {
            scope.invalidate();
            return CompactionProviderResult(
              content: jsonEncode(
                CompactionSummaryPrompt.toJsonMap(
                  const CompactionInternalSummary(
                    currentGoal: 'unrelated',
                    latestUserRequest: 'acknowledge',
                    activeState: 'running',
                    criticalContext: 'some context',
                    remainingWork: 'do stuff',
                  ),
                ),
              ),
              usage: const {},
              duration: Duration.zero,
            );
          },
        ]);
        final engine = ContextCompactionEngine(summarizer: summarizer);
        final timeline = _timeline();

        await expectLater(
          engine.buildCandidate(
            _request(
              timeline: timeline,
              providerProjection: [
                Message(role: MessageRole.system, content: 'system prompt'),
                for (final item in timeline) item.message,
              ],
              providerRequestOptions: LLMRequestOptions(
                sessionId: 'session-1',
                cancellationScope: scope,
              ),
            ),
          ),
          throwsA(isA<CompactionCancelled>()),
        );
        expect(summarizer.recordedRequests, hasLength(1));
      });

      test(
        'per-attempt summarization ledger records provider error and timeout attempts with pass kind and diagnostics',
        () async {
          final timeoutSummarizer = _TestProviderSummarizer([
            (req) => throw TimeoutException('gateway timed out after 30s'),
          ]);

          final engine = ContextCompactionEngine(summarizer: timeoutSummarizer);
          final timeline = _timeline();
          final projection = [
            Message(role: MessageRole.system, content: 'system prompt'),
            for (final item in timeline) item.message,
          ];

          CompactionEngineFailure? capturedFailure;
          try {
            await engine.buildCandidate(
              _request(timeline: timeline, providerProjection: projection),
            );
          } on CompactionEngineFailure catch (failure) {
            capturedFailure = failure;
          }

          expect(capturedFailure, isNotNull);
          expect(capturedFailure!.stage, CompactionFailureStage.provider);
          expect(capturedFailure.cause, CompactionFailureCause.timeout);

          final diag = capturedFailure.diagnostics;
          expect(diag, isNotNull);
          expect(diag!.attempts, hasLength(1));

          final attempt = diag.attempts.first;
          expect(attempt.passKind, 'full');
          expect(attempt.requestId, 'compaction:cmp-engine:full:0');
          expect(attempt.outcome, 'error');
          expect(attempt.failureReason, 'timeout');
          expect(attempt.inputTokens, isNull);
          expect(attempt.outputTokens, isNull);
        },
      );
    });
  });
}

class _DropGoalSummarizer implements CompactionSummarizer {
  int calls = 0;

  @override
  Future<String> summarize({required String prompt}) async {
    calls++;
    return '''
Current Goal and Success Criteria: unrelated task
Remaining Work and Safest Next Action: do something else
''';
  }
}

class _NoProgressSummarizer implements CompactionSummarizer {
  @override
  Future<String> summarize({required String prompt}) async {
    return '''
Current Goal and Success Criteria: ship compaction safely
Remaining Work and Safest Next Action: ${'still pending ' * 2_000}
''';
  }
}

class _EmptySummarySummarizer implements CompactionSummarizer {
  @override
  Future<String> summarize({required String prompt}) async {
    return '''
Current Goal and Success Criteria:
Remaining Work and Safest Next Action:
''';
  }
}

class _AlwaysValidProviderSummarizer
    implements CompactionSummarizer, ProviderProjectionCompactionSummarizer {
  final requests = <CompactionProviderRequest>[];

  @override
  Future<String> summarize({required String prompt}) async =>
      throw UnimplementedError();

  @override
  Future<CompactionProviderResult> summarizeProvider(
    CompactionProviderRequest request,
  ) async {
    requests.add(request);
    return CompactionProviderResult(
      content: jsonEncode(
        CompactionSummaryPrompt.toJsonMap(
          const CompactionInternalSummary(
            currentGoal: 'ship compaction safely',
            latestUserRequest: 'acknowledge',
            activeState: 'running',
            criticalContext: 'some context',
            remainingWork: 'verify scope',
          ),
        ),
      ),
      usage: const {},
      duration: Duration.zero,
    );
  }
}

class _TestProviderSummarizer
    implements CompactionSummarizer, ProviderProjectionCompactionSummarizer {
  final List<CompactionProviderResult Function(CompactionProviderRequest)>
  handlers;
  int callIndex = 0;
  final List<CompactionProviderRequest> recordedRequests = [];

  _TestProviderSummarizer(this.handlers);

  @override
  Future<String> summarize({required String prompt}) async =>
      throw UnimplementedError();

  @override
  Future<CompactionProviderResult> summarizeProvider(
    CompactionProviderRequest request,
  ) async {
    recordedRequests.add(request);
    if (callIndex < handlers.length) {
      return handlers[callIndex++](request);
    }
    throw StateError('Unexpected call $callIndex');
  }
}
