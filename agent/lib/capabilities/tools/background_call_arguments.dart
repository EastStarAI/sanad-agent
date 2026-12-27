import '../../core/models/tool_call.dart';
import '../models/local_tool_spec.dart';

/// The three reserved arguments of a tool call that may run in the background.
///
/// They are advertised on the model-facing spec, read here, and stripped
/// before the tool runs: a tool never receives them as arguments. Both
/// durations are in milliseconds and nothing is ever refused: an out-of-range
/// value is clamped and [notes] carries the sentence the model reads.
class BackgroundCallArguments {
  const BackgroundCallArguments({
    this.startsInBackground = false,
    this.moveAfter = defaultMoveAfter,
    this.hasExplicitMoveAfter = false,
    this.timeout,
    this.notes = const [],
  });

  static const String background = 'background';
  static const String backgroundAfterMs = 'background_after_ms';
  static const String timeoutMs = 'timeout_ms';
  static const String companionToolName = 'background_task';

  /// The argument names a tool never sees.
  static const Set<String> reservedNames = {
    background,
    backgroundAfterMs,
    timeoutMs,
  };

  /// The one default time a call may stay in the foreground before it moves.
  static const Duration defaultMoveAfter = Duration(seconds: 60);
  static const int minMoveAfterMs = 1000;
  static const int maxMoveAfterMs = 600000;

  /// The default and range every `background_after_ms` description states,
  /// built from the constants above.
  static final String defaultRangeSentence =
      'When omitted, the default is ${defaultMoveAfter.inMilliseconds} '
      '(one minute); allowed range $minMoveAfterMs..$maxMoveAfterMs.';

  /// The wording a capable tool supplies for the shared arguments. The wrapper
  /// owns the three keys and their handling; the tool owns the words about its
  /// own work (a command, a question, a secret form).
  static const BackgroundWording commandWording = BackgroundWording(
    background:
        'Start in the background now and return at once: for a server, a '
        'watcher, or work whose result you do not need now. Its result arrives '
        'here by itself when it ends.',
    backgroundAfterMs:
        'How long this reply waits for the command, in milliseconds. If it is '
        'still running after that, it continues in the background and its '
        'result arrives here when it ends. Use a higher value only when you can '
        'do nothing useful without the result.',
    timeoutMs:
        'Optional. Stop the command after this many milliseconds in total, in '
        'the background too. Leave it out unless the command must be stopped; a '
        'command without it runs until it ends or is stopped.',
    descriptionSuffix:
        'A long command moves to the background by itself. Never add &, nohup '
        'or sleep, and never check repeatedly whether it has finished.',
  );
  static const BackgroundWording questionWording = BackgroundWording(
    background:
        'Show the question card and go on working now; the answer arrives here '
        'by itself.',
    backgroundAfterMs:
        'How long this reply waits for the user\'s answer before it continues '
        'in the background, in milliseconds. If the user has not answered '
        'after that, the question waits in the background and the answer '
        'arrives here by itself. Use a higher value only when you can do '
        'nothing useful without the answer.',
    timeoutMs:
        'Optional. Withdraw the question after this many milliseconds in '
        'total, in the background too. Leave it out unless the question must '
        'be withdrawn; a question without it waits until it is answered or '
        'cancelled.',
  );
  static const BackgroundWording secretFormWording = BackgroundWording(
    background:
        'Show the secret form and go on working now; the result arrives here '
        'by itself.',
    backgroundAfterMs:
        'How long this reply waits for the user\'s answer before it continues '
        'in the background, in milliseconds. If the user has not submitted '
        'the form after that, it waits in the background and the result '
        'arrives here by itself. Use a higher value only when you can do '
        'nothing useful without it.',
    timeoutMs:
        'Optional. Withdraw the secret form after this many milliseconds in '
        'total, in the background too. Leave it out unless the form must be '
        'withdrawn; a form without it waits until it is answered or cancelled.',
  );

  /// The parameter schemas the shared wrapper adds to a capable tool's spec.
  static Map<String, Map<String, dynamic>> parameterSchemasFor(
    BackgroundWording wording,
  ) => {
    background: {'type': 'boolean', 'description': wording.background},
    backgroundAfterMs: {
      'type': 'integer',
      'description': '${wording.backgroundAfterMs} $defaultRangeSentence',
    },
    timeoutMs: {'type': 'integer', 'description': wording.timeoutMs},
  };

  /// Whether the model asked for the call to start in the background.
  final bool startsInBackground;

  /// How long the reply waits before the call continues in the background.
  final Duration moveAfter;

  /// Whether [moveAfter] came from the call or its spec.
  ///
  /// When nothing named a value, the daemon registry's configured default
  /// applies, so an injected runtime default is never overridden by the
  /// global constant.
  final bool hasExplicitMoveAfter;

  /// The total time after which the call is stopped, or null for no limit.
  final Duration? timeout;

  /// What the model must be told about clamped values, in order.
  final List<String> notes;

  /// Reads the three reserved arguments, applying the spec defaults.
  ///
  /// [execution] is the owning spec's execution map, the same map that
  /// carries `restart_replay_safe`; a tool may advertise a different
  /// `background_after_ms` there. `timeout_ms` has no default limit.
  /// `background: true` wins over `background_after_ms`, which is then
  /// ignored and never clamped.
  factory BackgroundCallArguments.read(
    Map<String, dynamic> arguments, {
    Map<String, dynamic> execution = const {},
    bool backgroundAllowed = true,
  }) {
    final notes = <String>[];
    var startsInBackground = false;
    var moveAfter = defaultMoveAfter;
    var hasExplicitMoveAfter = false;
    if (!backgroundAllowed) {
      if (arguments.containsKey(background)) {
        notes.add('$background is not available in this turn; ignored.');
      }
      if (arguments.containsKey(backgroundAfterMs)) {
        notes.add('$backgroundAfterMs is not available in this turn; ignored.');
      }
    } else {
      final rawBackground = arguments[background];
      startsInBackground =
          _asBool(rawBackground) ?? _asBool(execution[background]) ?? false;
      if (rawBackground != null && _asBool(rawBackground) == null) {
        notes.add('$background must be true or false; ignored.');
      }

      if (!startsInBackground) {
        final rawValue =
            arguments[backgroundAfterMs] ?? execution[backgroundAfterMs];
        final raw = _asInt(rawValue);
        if (rawValue != null && raw == null) {
          notes.add(
            '$backgroundAfterMs must be an integer in milliseconds; ignored.',
          );
        }
        if (raw != null) {
          hasExplicitMoveAfter = true;
          final clamped = raw.clamp(minMoveAfterMs, maxMoveAfterMs);
          if (clamped != raw) {
            notes.add(
              '$backgroundAfterMs was clamped to $clamped ms '
              '(allowed $minMoveAfterMs..$maxMoveAfterMs).',
            );
          }
          moveAfter = Duration(milliseconds: clamped);
        }
      }
    }

    final rawTimeoutValue = arguments[timeoutMs];
    var rawTimeout = _asInt(rawTimeoutValue);
    if (rawTimeoutValue != null && rawTimeout == null) {
      notes.add('$timeoutMs must be an integer in milliseconds; ignored.');
    }
    if (rawTimeout != null && rawTimeout < 1) {
      notes.add('$timeoutMs was clamped to 1 ms.');
      rawTimeout = 1;
    }

    return BackgroundCallArguments(
      startsInBackground: startsInBackground,
      moveAfter: moveAfter,
      hasExplicitMoveAfter: hasExplicitMoveAfter,
      timeout: rawTimeout == null ? null : Duration(milliseconds: rawTimeout),
      notes: List.unmodifiable(notes),
    );
  }

  /// The arguments without the three reserved names.
  ///
  /// Returns the same map when nothing is reserved, so an ordinary call pays
  /// no copy.
  static Map<String, dynamic> stripped(Map<String, dynamic> arguments) {
    if (!arguments.keys.any(reservedNames.contains)) return arguments;
    return {
      for (final entry in arguments.entries)
        if (!reservedNames.contains(entry.key)) entry.key: entry.value,
    };
  }

  /// The same call with the reserved arguments removed.
  static ToolCall withoutReserved(ToolCall toolCall) {
    final strippedArguments = stripped(toolCall.arguments);
    if (identical(strippedArguments, toolCall.arguments)) return toolCall;
    return ToolCall(
      id: toolCall.id,
      name: toolCall.name,
      arguments: strippedArguments,
      providerState: toolCall.providerState,
    );
  }

  /// The call a tool may see and the options its reserved arguments carried.
  ///
  /// One read keeps the two views of the same arguments from disagreeing.
  static ({ToolCall call, BackgroundCallArguments options}) split(
    ToolCall toolCall, {
    Map<String, dynamic> execution = const {},
    bool backgroundAllowed = true,
  }) => (
    call: withoutReserved(toolCall),
    options: BackgroundCallArguments.read(
      toolCall.arguments,
      execution: execution,
      backgroundAllowed: backgroundAllowed,
    ),
  );

  /// The model-facing spec of a background-capable tool.
  ///
  /// The three parameters and the optional description sentence are the shared
  /// wrapper's, filled with the tool's own [wording], so every capable tool
  /// advertises the same keys while describing its own work. When
  /// [backgroundAllowed] is false (a delegated turn), only `timeout_ms` stays.
  static LocalToolSpec advertised(
    LocalToolSpec spec, {
    bool backgroundAllowed = true,
    BackgroundWording wording = commandWording,
  }) {
    final schemas = parameterSchemasFor(wording);
    final properties = Map<String, dynamic>.from(
      spec.inputSchema['properties'] as Map? ?? const {},
    );
    if (backgroundAllowed) {
      for (final entry in schemas.entries) {
        properties[entry.key] = entry.value;
      }
    } else {
      properties[timeoutMs] = schemas[timeoutMs]!;
    }
    final suffix = wording.descriptionSuffix;
    return LocalToolSpec(
      name: spec.name,
      displayName: spec.displayName,
      description: backgroundAllowed && suffix.isNotEmpty
          ? '${spec.description} $suffix'
          : spec.description,
      inputSchema: {...spec.inputSchema, 'properties': properties},
      source: spec.source,
      category: spec.category,
      workspaceRequired: spec.workspaceRequired,
      approval: spec.approval,
      // A spec may declare its own `background`/`background_after_ms` here,
      // the same map that carries `restart_replay_safe`; the wrapper reads
      // them. Nothing is injected, so a value the model sees is a value the
      // tool really declared.
      execution: spec.execution,
      availability: spec.availability,
      serverName: spec.serverName,
    );
  }

  static bool? _asBool(Object? raw) {
    if (raw is bool) return raw;
    if (raw is String) {
      if (raw == 'true') return true;
      if (raw == 'false') return false;
    }
    return null;
  }

  static int? _asInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim());
    return null;
  }
}

/// The model-facing wording of the three shared background arguments one
/// capable tool supplies, and the optional sentence appended to its own
/// description.
class BackgroundWording {
  const BackgroundWording({
    required this.background,
    required this.backgroundAfterMs,
    required this.timeoutMs,
    this.descriptionSuffix = '',
  });

  final String background;
  final String backgroundAfterMs;
  final String timeoutMs;
  final String descriptionSuffix;
}
