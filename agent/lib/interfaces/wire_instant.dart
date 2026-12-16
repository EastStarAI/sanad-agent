/// Canonical wire encoding for absolute instants.
///
/// Every Agent protocol timestamp (`timestamp`, `created_at`, `updated_at`,
/// `last_user_message_at`, `route_updated_at`, `started_at`, `terminal_at`,
/// `received_at`) is a UTC ISO-8601 instant with a `Z` suffix. A local
/// `DateTime.toIso8601String()` carries neither a zone nor an offset, so a
/// client would read its digits as its own local time. All protocol
/// translation, projection, payload, and wire JSON owners encode through this
/// helper instead.
class WireInstant {
  const WireInstant._();

  static const Set<String> _instantMetadataKeys = <String>{
    'received_at',
    'started_at',
    'terminal_at',
  };

  /// Encodes [instant] as a UTC ISO-8601 string with a `Z` suffix.
  static String encode(DateTime instant) => instant.toUtc().toIso8601String();

  /// Encodes [instant] when present; otherwise returns null.
  static String? encodeOrNull(DateTime? instant) =>
      instant == null ? null : encode(instant);

  /// Normalizes one parsed metadata instant to the wire invariant.
  ///
  /// A string that already ends in UTC `Z` keeps its exact text, so a
  /// pre-existing wire representation is not reformatted (for example
  /// `2026-08-29T00:00:00Z` stays byte-identical rather than gaining `.000`).
  /// A zone-less string is parsed in the daemon's local zone (the producer's
  /// local value) and re-encoded as UTC with `Z`; an explicit numeric offset is
  /// converted to the same instant as UTC `Z`. A [DateTime] is encoded
  /// directly. Other values and unparseable strings are returned unchanged so
  /// opaque metadata stays intact.
  static Object? normalize(Object? raw) {
    if (raw == null) return null;
    if (raw is DateTime) return encode(raw);
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return raw;
      if (trimmed.endsWith('Z')) return trimmed;
      final parsed = DateTime.tryParse(trimmed);
      if (parsed == null) return raw;
      return encode(parsed);
    }
    return raw;
  }

  /// Normalizes [raw] when present; null stays null.
  static Object? normalizeOrNull(Object? raw) =>
      raw == null ? null : normalize(raw);

  /// Normalizes the wire-instant keys of a copied metadata map.
  ///
  /// Returns [metadata] unchanged (including null) when it carries none of the
  /// instant keys; otherwise returns a copy with those values normalized so a
  /// metadata copy never keeps a zone-less instant on the wire.
  static Map<String, dynamic>? normalizeMetadata(
    Map<String, dynamic>? metadata,
  ) {
    if (metadata == null) return null;
    if (!metadata.keys.any(_instantMetadataKeys.contains)) return metadata;
    final normalized = Map<String, dynamic>.from(metadata);
    for (final key in _instantMetadataKeys) {
      if (normalized.containsKey(key)) {
        normalized[key] = normalizeOrNull(normalized[key]);
      }
    }
    return normalized;
  }
}
