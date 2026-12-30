import 'dart:convert';

/// Represents 2D screen coordinates and size of a rendered widget.
class UiBounds {
  final int x;
  final int y;
  final int width;
  final int height;

  const UiBounds({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  factory UiBounds.fromJson(Map<String, dynamic> json) {
    return UiBounds(
      x: json['x'] as int? ?? 0,
      y: json['y'] as int? ?? 0,
      width: json['width'] as int? ?? 0,
      height: json['height'] as int? ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
    'x': x,
    'y': y,
    'width': width,
    'height': height,
  };

  @override
  String toString() => '(${x}, ${y}) ${width}x${height}';
}

/// Represents an inspected widget in the Flutter UI element tree.
class UiElement {
  final String type;
  final String? key;
  final String? text;
  final String? hint;
  final String? tooltip;
  final String? semanticsLabel;
  final bool? selected;
  final bool button;

  /// Whether the control accepts input; null when the widget has no
  /// enabled state.
  final bool? enabled;
  final UiBounds? bounds;

  const UiElement({
    required this.type,
    this.key,
    this.text,
    this.hint,
    this.tooltip,
    this.semanticsLabel,
    this.selected,
    this.button = false,
    this.enabled,
    this.bounds,
  });

  factory UiElement.fromJson(Map<String, dynamic> json) {
    return UiElement(
      type: json['type'] as String? ?? 'Widget',
      key: json['key'] as String?,
      text: json['text'] as String?,
      hint: json['hint'] as String?,
      tooltip: json['tooltip'] as String?,
      semanticsLabel: json['semantics_label'] as String?,
      selected: json['selected'] as bool?,
      button: json['button'] as bool? ?? false,
      enabled: json['enabled'] as bool?,
      bounds: json['bounds'] != null
          ? UiBounds.fromJson(Map<String, dynamic>.from(json['bounds'] as Map))
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'type': type,
    if (key != null) 'key': key,
    if (text != null) 'text': text,
    if (hint != null) 'hint': hint,
    if (tooltip != null) 'tooltip': tooltip,
    if (semanticsLabel != null) 'semantics_label': semanticsLabel,
    if (selected != null) 'selected': selected,
    if (button) 'button': true,
    if (enabled != null) 'enabled': enabled,
    if (bounds != null) 'bounds': bounds!.toJson(),
  };

  bool matches({
    String? keyFilter,
    String? textFilter,
    String? typeFilter,
    String? query,
  }) {
    if (keyFilter != null && key != keyFilter) return false;
    if (textFilter != null && text != textFilter) return false;
    if (typeFilter != null &&
        type.toLowerCase() != typeFilter.toLowerCase() &&
        !type.toLowerCase().endsWith(typeFilter.toLowerCase())) {
      return false;
    }
    if (query != null && query.isNotEmpty) {
      final q = query.toLowerCase();
      final inKey = key?.toLowerCase().contains(q) ?? false;
      final inText = text?.toLowerCase().contains(q) ?? false;
      final inHint = hint?.toLowerCase().contains(q) ?? false;
      final inTooltip = tooltip?.toLowerCase().contains(q) ?? false;
      final inSemantics = semanticsLabel?.toLowerCase().contains(q) ?? false;
      final inType = type.toLowerCase().contains(q);
      if (!inKey &&
          !inText &&
          !inHint &&
          !inTooltip &&
          !inSemantics &&
          !inType) {
        return false;
      }
    }
    return true;
  }
}

/// Evidence channel behind an action's post-condition verdict.
///
/// `verification` is always one of these wire values and `verified` is always
/// the matching boolean, so a strict consumer can type both fields. The channel
/// is a property of what was observed, not of what the caller asked for: the
/// same physical outcome reports the same value with or without `--verify`.
///
/// A channel that proves the post-condition (`key`, `present`, `absent`, `text`,
/// `tree`) reports `verified: true`. The remaining values describe why no
/// positive proof exists:
///
/// - `no_observable_change`: the action was dispatched and the bounded window
///   elapsed without an observable change.
/// - `obscured`: the target's hit test does not include it, so the pointer event
///   was deliberately not dispatched; something painted above the target would
///   have received it instead.
/// - `none`: no evidence channel exists or produced a verdict at all — the
///   action failed before observation, verification was disabled, or the step
///   makes no post-condition claim.
/// - `type_census`: the rendered type census proved that the type is still
///   rendered, so the requested absence cannot be claimed.
enum UiVerification {
  key('key'),
  present('present'),
  absent('absent'),
  text('text'),
  tree('tree'),
  noObservableChange('no_observable_change'),
  obscured('obscured'),
  none('none'),
  typeCensus('type_census');

  const UiVerification(this.wire);

  /// Stable JSON value of this channel; part of the public command contract.
  final String wire;

  /// Whether this channel proves the action's post-condition.
  bool get verified => _provingChannels.contains(this);

  /// Every wire value, in declaration order, for documentation and tests.
  static List<String> get wireValues =>
      UiVerification.values.map((channel) => channel.wire).toList();

  /// Parses a wire value back to its channel, or null when it is not part of
  /// the documented set.
  static UiVerification? fromWire(String value) {
    for (final channel in UiVerification.values) {
      if (channel.wire == value) return channel;
    }
    return null;
  }
}

const Set<UiVerification> _provingChannels = {
  UiVerification.key,
  UiVerification.present,
  UiVerification.absent,
  UiVerification.text,
  UiVerification.tree,
};

/// Prefix every extension `sanad-dev ui ext` may call.
///
/// The VM Service also exposes engine and framework controls (`ext.flutter.*`),
/// so the driver accepts only the Sanad Client's own development extensions
/// instead of becoming a general-purpose RPC proxy.
const String sanadClientExtensionPrefix = 'ext.sanad_client.';

/// Longest hold a `tap` may request, in milliseconds.
///
/// The Client enforces the same bound; rejecting it here fails before a
/// connection is opened. The two values are one wire contract: a long press is
/// a press the caller asked for, not a duration the driver invents.
const int maxTapHoldMs = 5000;

/// Dwell a hover keeps the pointer over its target when the caller asks for none.
const int hoverDefaultMs = 2000;

/// Longest hover dwell a caller may request, in milliseconds.
///
/// The Client validates the same bound and keeps its own automatic exit at that
/// bound plus a grace, so a driver process that dies mid-hover can never leave a
/// hover-expanded affordance open in a running Client.
const int maxHoverMs = 5000;

/// Per-text cap a batch `texts` step requests when it omits `max_length`.
const int defaultBatchTextExtractionLength = 200;

/// Longest per-text length a batch `texts` step may request.
const int maxBatchTextExtractionLength = 10000;

/// Longest duration a batch `drag` step may request, in milliseconds.
const int dragMaxDurationMs = 5000;

/// Default duration a `drag` action uses, in milliseconds.
const int dragDefaultDurationMs = 300;

/// Validated `ext --args` payload or the reason it was rejected.
typedef ExtensionArguments = ({Map<String, String>? arguments, String? error});

/// Validates an `ext --name` value against the allowlisted prefix.
String? validateSanadExtensionName(String? name) {
  final trimmed = name?.trim();
  if (trimmed == null || trimmed.isEmpty) {
    return 'ext requires --name ${sanadClientExtensionPrefix}<extension>.';
  }
  if (!trimmed.startsWith(sanadClientExtensionPrefix) ||
      trimmed.length == sanadClientExtensionPrefix.length) {
    return 'Only $sanadClientExtensionPrefix extensions may be called; '
        '"$trimmed" is not one of them.';
  }
  final remainder = trimmed.substring(sanadClientExtensionPrefix.length);
  if (!RegExp(r'^[A-Za-z0-9_]+$').hasMatch(remainder)) {
    return 'Extension names must be ${sanadClientExtensionPrefix}<name> '
        'using letters, digits, and underscores.';
  }
  return null;
}

/// Parses `ext --args` into the flat string map a Client extension reads.
///
/// Nested objects and arrays are rejected rather than re-encoded: the Client
/// extensions read flat parameters, and a silent JSON round trip would hide a
/// caller mistake behind an extension-specific error.
ExtensionArguments parseExtensionArguments(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return (arguments: const {}, error: null);
  }
  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return (arguments: null, error: 'ext --args must be a JSON object.');
  }
  if (decoded is! Map) {
    return (arguments: null, error: 'ext --args must be a JSON object.');
  }
  final arguments = <String, String>{};
  for (final entry in decoded.entries) {
    final key = entry.key;
    if (key is! String || key.isEmpty) {
      return (arguments: null, error: 'ext --args keys must be non-empty strings.');
    }
    final value = entry.value;
    if (value == null) continue;
    if (value is String) {
      arguments[key] = value;
    } else if (value is num || value is bool) {
      arguments[key] = value.toString();
    } else {
      return (
        arguments: null,
        error:
            'ext --args value for "$key" must be a string, number, or boolean.',
      );
    }
  }
  return (arguments: arguments, error: null);
}

/// The result of an executed UI action.
class DriverActionResult {
  final bool success;
  final String action;
  final String message;
  final Map<String, dynamic>? data;
  final Duration duration;

  /// Exact widget key of the resolved target, when the action resolved one.
  final String? targetKey;

  /// Rendered target position in global coordinates, when the action reports
  /// one (tap).
  final int? x;
  final int? y;

  /// Snapshot generation observed after the action completed.
  final int? generation;

  /// Evidence channel behind this action's post-condition verdict. Always set,
  /// so `verification` is never absent from an action result.
  final UiVerification verification;

  /// Whether an optional batch step was skipped because its target was absent.
  final bool skipped;

  /// Whether [verification] proves the post-condition. Always a boolean on the
  /// wire.
  bool get verified => verification.verified;

  const DriverActionResult({
    required this.success,
    required this.action,
    required this.message,
    this.data,
    required this.duration,
    this.targetKey,
    this.x,
    this.y,
    this.generation,
    this.skipped = false,
    required this.verification,
  });

  Map<String, dynamic> toJson() {
    final payload = <String, dynamic>{
      'success': success,
      'action': action,
      'message': message,
      'duration_ms': duration.inMilliseconds,
      if (data != null) 'data': data,
      if (targetKey != null) 'key': targetKey,
      if (x != null) 'x': x,
      if (y != null) 'y': y,
      if (skipped) 'skipped': true,
    };
    if (generation != null) payload['generation'] = generation;
    payload['verified'] = verified;
    payload['verification'] = verification.wire;
    return payload;
  }

  @override
  String toString() =>
      '${skipped ? "⏭️" : (success ? "✅" : "❌")} [$action] $message (${duration.inMilliseconds}ms)';
}

/// Represents a single step in a declarative batch test/interaction sequence.
class BatchStep {
  final String action; // tap, hover, enter_text, press_key, drag, resize_window, scroll, find, texts, wait_for, screenshot, sleep, snapshot, message_bodies
  final String? key;
  final String? text;
  final String? type;
  final String? within;
  final String? query;
  final int? index;
  final double? x;
  final double? y;
  final double? dx;
  final double? dy;

  /// Window size for a `resize_window` step; optional `x`/`y` set its position.
  final double? width;
  final double? height;
  final String? to;
  final String? untilVisibleKey;
  final bool absent;
  final bool continueOnError;

  /// Skips the step (without failing) when its target is absent.
  final bool optional;
  final String? out;
  final int? timeoutSeconds;
  final int? delayMs;

  /// Press duration in milliseconds for a `tap` step; a long press is the same
  /// pointer sequence held longer.
  final int? holdMs;

  /// Dwell in milliseconds for a `hover` step: how long the synthetic pointer
  /// stays over the target before its matching exit.
  final int? hoverMs;
  final int? sleepMs;

  /// Modifier names held during a `press_key` step (`shift`, `control`, `alt`,
  /// `meta`). The `key` field names the pressed key for that action.
  final List<String> modifiers;

  /// Post-condition keys for a `tap` step.
  final String? expect;
  final String? expectAbsent;

  /// Skips post-condition verification for a single step.
  final bool noVerify;

  /// Turns an unchanged tree from "reported" into a step failure.
  final bool strictVerify;

  /// Per-text length cap for a `texts` step.
  final int? maxTextLength;

  /// Duration of a `drag` step in milliseconds.
  final int? durationMs;

  /// Requests a quiesced re-capture for a `snapshot` step.
  final bool fresh;

  /// Judges the first probe of a `wait_for` step instead of waiting.
  final bool noWait;

  const BatchStep({
    required this.action,
    this.key,
    this.text,
    this.type,
    this.within,
    this.query,
    this.index,
    this.x,
    this.y,
    this.dx,
    this.dy,
    this.width,
    this.height,
    this.to,
    this.untilVisibleKey,
    this.absent = false,
    this.continueOnError = false,
    this.optional = false,
    this.out,
    this.timeoutSeconds,
    this.delayMs,
    this.holdMs,
    this.hoverMs,
    this.sleepMs,
    this.modifiers = const [],
    this.expect,
    this.expectAbsent,
    this.noVerify = false,
    this.strictVerify = false,
    this.maxTextLength,
    this.durationMs,
    this.fresh = false,
    this.noWait = false,
  });

  factory BatchStep.fromJson(Map<String, dynamic> json) {
    T? read<T>(String field) {
      final value = json[field];
      if (value == null) return null;
      if (value is T) return value;
      throw FormatException('Invalid "$field": expected $T.');
    }

    final maxTextLength =
        read<int>('max_length') ?? read<int>('max_text_length');
    if (maxTextLength != null &&
        (maxTextLength < 1 || maxTextLength > maxBatchTextExtractionLength)) {
      throw FormatException(
        'Invalid "max_length": expected 1..$maxBatchTextExtractionLength.',
      );
    }
    final durationMs = read<int>('duration_ms');
    if (durationMs != null &&
        (durationMs < 0 || durationMs > dragMaxDurationMs)) {
      throw FormatException(
        'Invalid "duration_ms": expected 0..$dragMaxDurationMs.',
      );
    }
    final action = read<String>('action') ?? 'snapshot';
    final width = read<num>('width')?.toDouble();
    final height = read<num>('height')?.toDouble();
    final normalizedAction = action.toLowerCase();
    if (normalizedAction == 'resize_window' ||
        normalizedAction == 'resizewindow') {
      if (width == null ||
          height == null ||
          !width.isFinite ||
          !height.isFinite ||
          width <= 0 ||
          height <= 0) {
        throw const FormatException(
          'Invalid "width"/"height": resize_window requires positive numbers.',
        );
      }
    }
    return BatchStep(
      action: action,
      key: read<String>('key'),
      text: read<String>('text'),
      type: read<String>('type'),
      within: read<String>('within'),
      query: read<String>('query'),
      index: read<num>('index')?.toInt(),
      x: read<num>('x')?.toDouble(),
      y: read<num>('y')?.toDouble(),
      dx: read<num>('dx')?.toDouble(),
      dy: read<num>('dy')?.toDouble(),
      width: width,
      height: height,
      to: read<String>('to'),
      untilVisibleKey:
          read<String>('until_visible_key') ?? read<String>('until_visible'),
      absent: read<bool>('absent') ?? false,
      continueOnError: read<bool>('continue_on_error') ?? false,
      optional: read<bool>('optional') ?? false,
      out: read<String>('out') ?? read<String>('output'),
      timeoutSeconds: read<int>('timeout_seconds') ?? read<int>('timeout'),
      delayMs: read<int>('delay_ms') ?? read<int>('delay'),
      holdMs: read<int>('hold_ms'),
      hoverMs: read<int>('hover_ms'),
      sleepMs: read<int>('sleep_ms') ?? read<int>('sleep') ?? read<int>('ms'),
      modifiers: _readModifiers(json),
      expect: read<String>('expect'),
      expectAbsent: read<String>('expect_absent') ?? read<String>('expect_gone'),
      noVerify: read<bool>('no_verify') ?? false,
      strictVerify: read<bool>('verify') ?? false,
      fresh: read<bool>('fresh') ?? false,
      noWait: read<bool>('no_wait') ?? false,
      maxTextLength: maxTextLength,
      durationMs: durationMs,
    );
  }

  Map<String, dynamic> toJson() => {
    'action': action,
    if (key != null) 'key': key,
    if (text != null) 'text': text,
    if (type != null) 'type': type,
    if (within != null) 'within': within,
    if (query != null) 'query': query,
    if (index != null) 'index': index,
    if (x != null) 'x': x,
    if (y != null) 'y': y,
    if (dx != null) 'dx': dx,
    if (dy != null) 'dy': dy,
    if (width != null) 'width': width,
    if (height != null) 'height': height,
    if (to != null) 'to': to,
    if (untilVisibleKey != null) 'until_visible_key': untilVisibleKey,
    if (absent) 'absent': absent,
    if (continueOnError) 'continue_on_error': continueOnError,
    if (optional) 'optional': optional,
    if (out != null) 'out': out,
    if (timeoutSeconds != null) 'timeout_seconds': timeoutSeconds,
    if (delayMs != null) 'delay_ms': delayMs,
    if (holdMs != null) 'hold_ms': holdMs,
    if (hoverMs != null) 'hover_ms': hoverMs,
    if (sleepMs != null) 'sleep_ms': sleepMs,
        if (modifiers.isNotEmpty) 'modifiers': modifiers,
    if (expect != null) 'expect': expect,
    if (expectAbsent != null) 'expect_absent': expectAbsent,
    if (noVerify) 'no_verify': noVerify,
    if (strictVerify) 'verify': strictVerify,
    if (fresh) 'fresh': fresh,
    if (noWait) 'no_wait': noWait,
    if (maxTextLength != null) 'max_length': maxTextLength,
    if (durationMs != null) 'duration_ms': durationMs,
  };
}

/// Reads the `modifiers` field of a batch step.
///
/// Accepts a list of strings, or a comma-separated string so a one-line recipe
/// stays readable. An unknown shape fails before anything is dispatched.
List<String> _readModifiers(Map<String, dynamic> json) {
  final value = json['modifiers'];
  if (value == null) return const [];
  if (value is List && value.every((entry) => entry is String)) {
    return List<String>.unmodifiable(value.cast<String>());
  }
  if (value is String) {
    return List<String>.unmodifiable(value.split(',').map((entry) => entry.trim()).where((entry) => entry.isNotEmpty));
  }
  throw const FormatException('Invalid "modifiers": expected a list of strings.');
}
