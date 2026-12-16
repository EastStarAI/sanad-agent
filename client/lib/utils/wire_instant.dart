/// Parses and encodes wire instants as absolute UTC instants.
///
/// The Agent wire contract encodes instants as UTC ISO-8601 with a `Z` suffix.
/// Legacy Agents may send a zone-less string for a UTC instant; Dart's
/// `DateTime.parse` would interpret those digits as local time, shifting the
/// instant on non-UTC hosts. This parser appends `Z` to a zone-less date-time
/// before parsing, preserves explicit `Z`/offset suffixes, and treats epoch
/// milliseconds as the same absolute instant.
class WireInstant {
  const WireInstant._();

  static final RegExp _dateTimeStart = RegExp(
    r'^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}',
  );
  static final RegExp _dateOnly = RegExp(r'^\d{4}-\d{2}-\d{2}$');
  static final RegExp _explicitZoneSuffix = RegExp(
    r'(?:[zZ]|[+-]\d{2}(?::?\d{2})?)$',
  );

  /// Parses [value] into its UTC [DateTime], or null when absent/unparseable.
  static DateTime? tryParse(Object? value) {
    if (value == null) return null;
    if (value is DateTime) return value.toUtc();
    if (value is num) {
      return DateTime.fromMillisecondsSinceEpoch(value.toInt(), isUtc: true);
    }
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return null;
      final candidate = _hasExplicitZone(trimmed)
          ? trimmed
          : _dateOnly.hasMatch(trimmed)
          ? '${trimmed}T00:00:00Z'
          : '${trimmed}Z';
      return DateTime.tryParse(candidate)?.toUtc();
    }
    return null;
  }

  /// Encodes [value] as a UTC ISO-8601 wire string with `Z`, or null when it
  /// does not parse.
  static String? encode(Object? value) => tryParse(value)?.toIso8601String();

  static bool _hasExplicitZone(String value) => _dateTimeStart.hasMatch(value) && _explicitZoneSuffix.hasMatch(value);
}
