/// Shared projection of session resource fields (`context_usage` and the
/// daemon-allowlisted `provider_usage`) for the CLI `session show` and
/// `providers usage` surfaces.
///
/// Both commands copy the daemon's projection verbatim and derive only the
/// documented `context_percent`. Human rendering lives here as well so the two
/// commands cannot drift in wording or in which fields they disclose.
library;

/// Source marker the daemon attaches beside an explicitly requested persisted
/// context reading. Any other envelope (an older daemon, or a history-row
/// derived value without the marker) is never reported as the persisted
/// reading.
const String persistedContextUsageSource = 'persisted_metadata';

/// Derives the context share percentage from a persisted `context_usage` map.
///
/// Returns null unless both `input_tokens` and `context_window_tokens` are
/// finite positive numbers. The result is clamped to `0..100` and rounded to
/// one decimal.
double? deriveContextPercent(Object? contextUsage) {
  if (contextUsage is! Map) return null;
  final input = _finitePositive(contextUsage['input_tokens']);
  final window = _finitePositive(contextUsage['context_window_tokens']);
  if (input == null || window == null) return null;
  var percent = input / window * 100;
  if (percent.isNaN || percent.isInfinite) return null;
  if (percent < 0) percent = 0;
  if (percent > 100) percent = 100;
  return (percent * 10).roundToDouble() / 10;
}

double? _finitePositive(Object? raw) {
  if (raw is! num) return null;
  final value = raw.toDouble();
  if (value.isNaN || value.isInfinite || value <= 0) return null;
  return value;
}

/// Adds `context_usage` and derived `context_percent` to [out] when [payload]
/// carries an explicitly persisted reading.
///
/// Returns the copied usage map when added, so callers can render the human
/// context line without re-reading the payload.
Map<String, dynamic>? appendPersistedContext(
  Map<String, dynamic> payload,
  Map<String, dynamic> out,
) {
  if (payload['context_usage_source'] != persistedContextUsageSource) {
    return null;
  }
  final raw = payload['context_usage'];
  if (raw is! Map) return null;
  final usage = Map<String, dynamic>.from(raw);
  out['context_usage'] = usage;
  final percent = deriveContextPercent(usage);
  if (percent != null) out['context_percent'] = percent;
  return usage;
}

/// Copies the daemon's allowlisted `provider_usage` projection verbatim.
Map<String, dynamic>? appendProviderUsage(
  Map<String, dynamic> payload,
  Map<String, dynamic> out,
) {
  final raw = payload['provider_usage'];
  if (raw is! Map) return null;
  final usage = Map<String, dynamic>.from(raw);
  out['provider_usage'] = usage;
  return usage;
}

/// One human line for the persisted context reading, or null when the payload
/// has no derived share.
String? contextShareLine(Map<String, dynamic>? contextUsage) {
  if (contextUsage == null) return null;
  final percent = deriveContextPercent(contextUsage);
  if (percent == null) return null;
  final input = (contextUsage['input_tokens'] as num).toInt();
  final window = (contextUsage['context_window_tokens'] as num).toInt();
  return 'Context: ${_percentText(percent)}% '
      '(${_grouped(input)} / ${_grouped(window)} tokens)';
}

/// Human lines for the daemon's `provider_usage` projection.
///
/// `available` lists windows and reset **counts** only; opaque credit ids and
/// any other provider identifier never reach the terminal.
List<String> providerUsageLines(Map<String, dynamic>? usage) {
  if (usage == null) return const [];
  final status = usage['status']?.toString();
  final template = usage['provider_template_id']?.toString();

  if (status == 'available') {
    final cached = usage['cached'] == true;
    final age = (usage['age_seconds'] as num?)?.toInt();
    final stale = usage['stale'] == true;
    final failure = usage['attempt_failure']?.toString();
    final details = <String>[];
    if (cached) {
      details.add(age == null ? 'cached' : 'age ${age}s');
      if (stale) details.add('stale');
      if (failure != null && failure.isNotEmpty) {
        details.add('live read $failure');
      }
    }
    final suffix = details.isEmpty ? '' : ' (${details.join(', ')})';
    final lines = <String>[
      cached ? 'Provider usage: cached$suffix' : 'Provider usage: live',
    ];
    final windows = usage['windows'];
    if (windows is List) {
      for (final window in windows.whereType<Map>()) {
        final label = window['label']?.toString() ?? window['type']?.toString();
        final parts = <String>[];
        final used = window['used_percent'];
        final remaining = window['remaining_percent'];
        if (used is num) parts.add('${_percentText(used.toDouble())}% used');
        if (remaining is num) {
          parts.add('${_percentText(remaining.toDouble())}% remaining');
        }
        if (parts.isEmpty || label == null) continue;
        lines.add('  $label: ${parts.join(', ')}');
      }
    }
    final resets = usage['available_resets'];
    if (resets is num && resets.toInt() > 0) {
      lines.add('  Reset credits: ${resets.toInt()}');
    }
    return lines;
  }

  if (status == 'unsupported') {
    final reason = usage['reason']?.toString();
    if (template == null || template.isEmpty) {
      return [
        reason == null || reason.isEmpty
            ? 'Provider usage: unsupported'
            : 'Provider usage: unsupported ($reason)',
      ];
    }
    return ['Provider usage: unsupported ($template)'];
  }

  if (status == 'not_fetched') {
    final failure = usage['attempt_failure']?.toString();
    final detail = failure == null || failure.isEmpty
        ? 'no reading available'
        : 'live read $failure';
    return ['Provider usage: not fetched ($detail)'];
  }

  return [
    template == null || template.isEmpty
        ? 'Provider usage: ${status ?? 'unknown'}'
        : 'Provider usage: ${status ?? 'unknown'} ($template)',
  ];
}

/// Formats a one-decimal share without a trailing `.0`.
String _percentText(double value) {
  final rounded = (value * 10).roundToDouble() / 10;
  if (rounded == rounded.roundToDouble()) return rounded.toInt().toString();
  return rounded.toStringAsFixed(1);
}

/// Groups an integer with thousands separators.
String _grouped(int value) {
  final digits = value.abs().toString();
  final buffer = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
    buffer.write(digits[i]);
  }
  return '${value < 0 ? '-' : ''}$buffer';
}
