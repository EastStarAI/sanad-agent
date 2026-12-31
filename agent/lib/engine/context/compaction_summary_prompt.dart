import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:sanad_agent/core/secrets_redactor.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';

import 'compaction_tail_selector.dart';
import 'compaction_token_estimator.dart';

/// Versioned provider-backed summary contract (Task 53i).
abstract final class CompactionSummaryPrompt {
  CompactionSummaryPrompt._();

  static const int defaultMaxPromptTokens = 24_000;

  /// Bounds for hook-supplied additional summary instructions (PreCompact
  /// output): at most [maxAdditionalInstructionsChars] characters and at
  /// most [maxAdditionalShare] of the summary request's token budget. Text
  /// over either bound is dropped whole, never truncated, so the fixed
  /// prompt alone carries the compaction.
  static const int maxAdditionalInstructionsChars = 10_000;
  static const double maxAdditionalShare = 0.05;

  static bool additionalInstructionsFit(String text, int budgetTokens) {
    if (text.length > maxAdditionalInstructionsChars) return false;
    final allowance = (budgetTokens * maxAdditionalShare).floor();
    return CompactionTokenEstimator.estimateText(text) <= allowance;
  }

  static final Logger _logger = Logger('CompactionSummaryPrompt');

  /// Warns once that hook-supplied additional instructions are not used by
  /// chunked recovery, which works with the fixed prompt alone so the text
  /// can neither push a chunk below its minimum budget nor add chunks.
  static void warnAdditionalDroppedForRecovery(
    String? additionalInstructions,
  ) {
    if (additionalInstructions == null || additionalInstructions.isEmpty) {
      return;
    }
    _logger.warning(
      'PreCompact instructions are not used in chunked recovery; recovery '
      'continues with the fixed prompt alone.',
    );
  }

  static const SecretsRedactor _redactor = SecretsRedactor();

  static const allowedKeys = <String>{
    'schemaVersion',
    'currentGoal',
    'latestUserRequest',
    'successCriteria',
    'constraints',
    'completedWork',
    'activeState',
    'criticalContext',
    'decisions',
    'blockers',
    'filesAndPaths',
    'pendingAsks',
    'remainingWork',
  };

  /// Continuity anchor keys mapped onto the schema fields that carry them.
  ///
  /// A repair instruction may name a field only from [allowedKeys]: naming an
  /// anchor key such as `ask` or `blocker` invites the provider to add a
  /// top-level key of that name, and the strict parser then rejects the whole
  /// response as an unknown key. Anchor names are therefore translated into
  /// their schema owners and never reach the provider.
  static const Map<String, List<String>> anchorRepairFields = {
    'ask': ['pendingAsks', 'latestUserRequest'],
    'pending ask': ['pendingAsks'],
    'pending_ask': ['pendingAsks'],
    'goal': ['currentGoal'],
    'constraints': ['constraints'],
    'blocker': ['blockers'],
    'path': ['filesAndPaths'],
    'decision': ['decisions'],
  };

  /// The schema fields a repair may ask for, translated from [requested] anchor
  /// or section names and filtered to [allowedKeys].
  ///
  /// Unknown names contribute nothing: a name the schema does not own can only
  /// corrupt the response.
  static List<String> repairFieldsFor(Iterable<String> requested) {
    final fields = <String>{};
    for (final raw in requested) {
      final name = raw.trim();
      final mapped = anchorRepairFields[name.toLowerCase()];
      if (mapped != null) {
        fields.addAll(mapped);
        continue;
      }
      if (allowedKeys.contains(name)) fields.add(name);
    }
    return fields.toList(growable: false);
  }

  /// The only semantic input appended to the ordinary provider projection.
  static String buildJsonInstruction({
    List<String> missingFields = const [],
    List<CompactionSummaryFieldMismatch> typeMismatches = const [],
    bool partial = false,
    String? additionalInstructions,
  }) {
    // A type mismatch names only allowlisted keys and JSON type names, never
    // provider text (Task 118b D3).
    final repairFields = repairFieldsFor(missingFields);
    final repair = typeMismatches.isNotEmpty
        ? ' Your previous attempt was invalid: ${[for (final m in typeMismatches) 'the value of ${m.field} must be a JSON string, not a JSON ${m.actualType}'].join('; ')}. Put that whole content into one string (for example, list items separated by commas) without dropping any of it, and keep every other key unchanged.'
        : repairFields.isEmpty
        ? ''
        : ' Your previous attempt was invalid. Ensure these fields are present and non-empty: ${repairFields.join(', ')}.';
    final scope = partial
        ? 'Summarize only the supplied contiguous conversation span as a partial checkpoint.'
        : 'Summarize the entire conversation visible before this message as one rolling internal checkpoint.';
    final base =
        '''
$scope Preserve the conversation's primary language. Preserve paths, URLs, UUIDs, hashes, ports, numbers, error text, tool outcomes, active constraints, and pending asks literally when needed for continuation. Do not use any tool calls even though the normal tool list remains available. Return only the final JSON object, with no Markdown, reasoning, or surrounding text. Keep it within about two pages of reading.$repair

The JSON schema version is ${CompactionInternalSummary.schemaVersion}. Use exactly these keys. Every value except schemaVersion is a single JSON string, never an object or an array: write lists as separate lines inside that string, for example "filesAndPaths": "agent/lib/a.dart\\nagent/lib/b.dart".
${jsonEncode({'schemaVersion': CompactionInternalSummary.schemaVersion, 'currentGoal': 'goal being pursued now', 'latestUserRequest': 'latest user request that still requires continuation', 'successCriteria': 'observable success criteria, or none', 'constraints': 'active constraints and user preferences, or none', 'completedWork': 'completed work and verified results, or none', 'activeState': 'current state and in-progress work', 'criticalContext': 'facts that must not be lost', 'decisions': 'key decisions and rationale, or none', 'blockers': 'blockers, errors, and unresolved questions, or none', 'filesAndPaths': 'relevant files, symbols, identifiers, and external state, or none', 'pendingAsks': 'pending user asks, or none', 'remainingWork': 'remaining work and safest next action'})}
FINAL REQUIREMENT: Do not use any tool calls; return only the final JSON object.
'''
            .trim();
    final extra = additionalInstructions?.trim() ?? '';
    if (extra.isEmpty) return base;
    // PreCompact hook output is user-configured guidance for this summary
    // pass only. It follows the fixed rules above, which stay in force;
    // the repeated final requirement keeps the output contract last.
    return '$base\n\nAdditional instructions from a PreCompact hook follow. '
        'Follow them only where they do not conflict with the fixed rules '
        'above:\n$extra\n'
        'FINAL REQUIREMENT: Do not use any tool calls; return only the '
        'final JSON object.';
  }

  /// Test-only bounded fixture prompt. Production never reserializes history.
  static List<String> buildPasses({
    required List<IndexedConversationMessage> sourceMessages,
    CompactionInternalSummary? previousSummary,
    int maxPromptTokens = defaultMaxPromptTokens,
    int maxPasses = 4,
    String? additionalInstructions,
  }) {
    if (sourceMessages.isEmpty) {
      return [
        build(
          sourceMessages: sourceMessages,
          previousSummary: previousSummary,
          additionalInstructions: additionalInstructions,
        ),
      ];
    }
    final full = build(
      sourceMessages: sourceMessages,
      previousSummary: previousSummary,
      additionalInstructions: additionalInstructions,
    );
    if (CompactionTokenEstimator.estimateText(full) <= maxPromptTokens) {
      return [full];
    }
    final chunkSize = (sourceMessages.length / maxPasses).ceil().clamp(
      1,
      sourceMessages.length,
    );
    final result = <String>[];
    for (
      var i = 0;
      i < sourceMessages.length && result.length < maxPasses;
      i += chunkSize
    ) {
      result.add(
        build(
          sourceMessages: sourceMessages.sublist(
            i,
            (i + chunkSize).clamp(0, sourceMessages.length),
          ),
          previousSummary: i == 0 ? previousSummary : null,
          additionalInstructions: additionalInstructions,
        ),
      );
    }
    return result;
  }

  static String build({
    required List<IndexedConversationMessage> sourceMessages,
    CompactionInternalSummary? previousSummary,
    String? additionalInstructions,
  }) {
    final buffer = StringBuffer()
      ..writeln(
        buildJsonInstruction(additionalInstructions: additionalInstructions),
      )
      ..writeln();
    if (previousSummary != null) {
      buffer
        ..writeln('Previous summary anchor:')
        ..writeln(_redactor.redact(formatSummary(previousSummary)))
        ..writeln();
    }
    buffer.writeln('Conversation span to summarize:');
    for (final entry in sourceMessages) {
      final message = entry.message;
      buffer.writeln(
        '[${entry.rowId}] ${message.role.name}: ${_redactor.redact(message.content ?? '')}',
      );
      for (final call in message.toolCalls ?? const []) {
        buffer.writeln(
          '  tool_call ${call.name}(${_redactor.redact(call.arguments.toString())})',
        );
      }
    }
    return buffer.toString();
  }

  static String formatSummary(CompactionInternalSummary summary) => [
    'Goal: ${summary.currentGoal}',
    'Latest user request: ${summary.latestUserRequest}',
    if ((summary.successCriteria ?? '').isNotEmpty)
      'Success: ${summary.successCriteria}',
    if ((summary.constraints ?? '').isNotEmpty)
      'Constraints: ${summary.constraints}',
    if ((summary.completedWork ?? '').isNotEmpty)
      'Completed: ${summary.completedWork}',
    'Active: ${summary.activeState}',
    'Critical context: ${summary.criticalContext}',
    if ((summary.decisions ?? '').isNotEmpty) 'Decisions: ${summary.decisions}',
    if ((summary.blockers ?? '').isNotEmpty) 'Blockers: ${summary.blockers}',
    if ((summary.filesAndPaths ?? '').isNotEmpty)
      'Files: ${summary.filesAndPaths}',
    if ((summary.pendingAsks ?? '').isNotEmpty)
      'Pending asks: ${summary.pendingAsks}',
    'Remaining: ${summary.remainingWork}',
  ].join('\n');

  static Map<String, dynamic> toJsonMap(CompactionInternalSummary summary) => {
    'schemaVersion': CompactionInternalSummary.schemaVersion,
    'currentGoal': summary.currentGoal,
    'latestUserRequest': summary.latestUserRequest,
    'successCriteria': summary.successCriteria ?? '',
    'constraints': summary.constraints ?? '',
    'completedWork': summary.completedWork ?? '',
    'activeState': summary.activeState ?? '',
    'criticalContext': summary.criticalContext,
    'decisions': summary.decisions ?? '',
    'blockers': summary.blockers ?? '',
    'filesAndPaths': summary.filesAndPaths ?? '',
    'pendingAsks': summary.pendingAsks ?? '',
    'remainingWork': summary.remainingWork ?? '',
  };
}

/// Strict JSON parser for provider-backed summary output.
abstract final class CompactionSummaryParser {
  CompactionSummaryParser._();

  static final RegExp _reasoningTag = RegExp(
    r'<think>[\s\S]*?</think>|<reasoning>[\s\S]*?</reasoning>',
    caseSensitive: false,
  );

  static String stripProviderOnlyMarkup(String response) =>
      response.replaceAll(_reasoningTag, '').trim();

  static CompactionInternalSummary parse(String response) {
    final cleaned = stripProviderOnlyMarkup(response);
    final document = _firstObjectOrSelf(cleaned);
    _rejectDuplicateKeys(document);
    final decoded = jsonDecode(document);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('compaction summary must be a JSON object');
    }
    final unknown = decoded.keys.toSet().difference(
      CompactionSummaryPrompt.allowedKeys,
    );
    if (unknown.isNotEmpty) {
      throw FormatException(
        'unknown compaction summary keys: ${unknown.join(', ')}',
      );
    }
    if (decoded['schemaVersion'] != CompactionInternalSummary.schemaVersion) {
      throw const FormatException('unsupported compaction summary schema');
    }
    final mismatches = <CompactionSummaryFieldMismatch>[
      for (final key in CompactionSummaryPrompt.allowedKeys)
        if (key != 'schemaVersion' && decoded[key] is! String)
          CompactionSummaryFieldMismatch(key, _jsonTypeName(decoded[key])),
    ];
    if (mismatches.isNotEmpty) {
      throw CompactionSummarySchemaMismatch(mismatches);
    }
    String value(String key) => (decoded[key] as String).trim();

    return CompactionInternalSummary(
      currentGoal: value('currentGoal'),
      latestUserRequest: value('latestUserRequest'),
      successCriteria: value('successCriteria'),
      constraints: value('constraints'),
      completedWork: value('completedWork'),
      activeState: value('activeState'),
      criticalContext: value('criticalContext'),
      decisions: value('decisions'),
      blockers: value('blockers'),
      filesAndPaths: value('filesAndPaths'),
      pendingAsks: value('pendingAsks'),
      remainingWork: value('remainingWork'),
    );
  }

  static String _jsonTypeName(Object? value) => switch (value) {
    null => 'null',
    Map() => 'object',
    List() => 'array',
    num() => 'number',
    bool() => 'boolean',
    _ => 'value',
  };

  /// Returns the leading balanced JSON object of [text] when the payload
  /// continues after it, and [text] unchanged otherwise.
  ///
  /// A provider occasionally emits the same summary object twice back to back
  /// on a very large prompt; `jsonDecode` then reports "Extra data" and a
  /// perfectly valid summary is lost. Only a payload whose leading object
  /// starts the document is recovered: leading prose, a truncated object, and
  /// every schema rule (unknown, duplicated, wrongly typed keys) stay strict.
  static String _firstObjectOrSelf(String text) {
    final start = text.indexOf('{');
    if (start < 0 || text.substring(0, start).trim().isNotEmpty) return text;
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var index = start; index < text.length; index++) {
      final char = text[index];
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
      switch (char) {
        case '"':
          inString = true;
        case '{':
          depth++;
        case '}':
          depth--;
          if (depth == 0) {
            final end = index + 1;
            return text.substring(end).trim().isEmpty
                ? text
                : text.substring(0, end);
          }
      }
    }
    return text;
  }

  /// Compatibility parser used only by the deterministic test summarizer.
  static CompactionInternalSummary parseLegacy(String response) {
    final cleaned = stripProviderOnlyMarkup(response);
    String section(String label) =>
        RegExp(
          '$label:\\s*(.+?)(?=\\n[A-Z]|\\n\\n|\$)',
          dotAll: true,
        ).firstMatch(cleaned)?.group(1)?.trim() ??
        '';
    final goal = section('Current Goal and Success Criteria').isNotEmpty
        ? section('Current Goal and Success Criteria')
        : section('Goal');
    final active = section('Current State and In-Progress Work');
    final remaining =
        section('Remaining Work and Safest Next Action').isNotEmpty
        ? section('Remaining Work and Safest Next Action')
        : section('Remaining Work');
    return CompactionInternalSummary(
      currentGoal: goal,
      latestUserRequest: goal,
      successCriteria: section('Success Criteria'),
      constraints: section('Active Constraints and User Preferences'),
      completedWork: section('Completed Work and Verified Results'),
      activeState: active.isEmpty ? 'Awaiting next safe action.' : active,
      criticalContext: goal,
      decisions: section('Key Decisions and Rationale'),
      blockers: section('Blockers, Errors, and Unresolved Questions'),
      pendingAsks: section('Pending User Asks'),
      filesAndPaths: section(
        'Relevant Files, Symbols, IDs, and External State',
      ),
      remainingWork: remaining,
    );
  }

  static void _rejectDuplicateKeys(String json) {
    final seen = <String>{};
    var objectDepth = 0;
    var arrayDepth = 0;
    var stringStart = -1;
    var escaped = false;
    var expectTopLevelKey = false;
    for (var index = 0; index < json.length; index++) {
      final char = json[index];
      if (stringStart >= 0) {
        if (escaped) {
          escaped = false;
        } else if (char == r'\') {
          escaped = true;
        } else if (char == '"') {
          if (objectDepth == 1 && arrayDepth == 0 && expectTopLevelKey) {
            var cursor = index + 1;
            while (cursor < json.length && json[cursor].trim().isEmpty) {
              cursor++;
            }
            if (cursor < json.length && json[cursor] == ':') {
              final key = jsonDecode(json.substring(stringStart, index + 1));
              if (key is String && !seen.add(key)) {
                throw FormatException('duplicate compaction summary key: $key');
              }
              expectTopLevelKey = false;
            }
          }
          stringStart = -1;
        }
        continue;
      }
      switch (char) {
        case '"':
          stringStart = index;
        case '{':
          objectDepth++;
          if (objectDepth == 1) expectTopLevelKey = true;
        case '}':
          objectDepth--;
        case '[':
          arrayDepth++;
        case ']':
          arrayDepth--;
        case ',':
          if (objectDepth == 1 && arrayDepth == 0) {
            expectTopLevelKey = true;
          }
      }
    }
  }
}

/// One summary field whose JSON type is not the required string.
class CompactionSummaryFieldMismatch {
  /// An allowlisted summary key; never provider text.
  final String field;

  /// The JSON type found: `object`, `array`, `number`, `boolean` or `null`.
  final String actualType;

  const CompactionSummaryFieldMismatch(this.field, this.actualType);
}

/// Valid JSON whose fields do not match the summary schema's types
/// (Task 118b D3): a distinct shape from unparseable JSON.
class CompactionSummarySchemaMismatch extends FormatException {
  final List<CompactionSummaryFieldMismatch> fields;

  CompactionSummarySchemaMismatch(this.fields)
    : super('compaction summary fields have the wrong JSON type');
}
