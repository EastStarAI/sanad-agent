import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:sanad_client/features/conversations/domain/stores/composer_outbox.dart';

/// Durable store for the composer outbox, tolerant of partial or corrupt data.
class SharedPreferencesComposerOutboxPersistence implements ComposerOutboxPersistence {
  SharedPreferencesComposerOutboxPersistence(this._preferences);

  static const String storageKey = 'sanad_conversation_outbox';
  static const int formatVersion = 1;

  final SharedPreferences _preferences;

  @override
  Future<List<ComposerOutboxEntry>> load() async {
    final raw = _preferences.getString(storageKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      final list = decoded is Map ? decoded['entries'] : decoded;
      if (list is! List) return const [];
      final entries = <ComposerOutboxEntry>[];
      for (final item in list) {
        final entry = ComposerOutboxEntry.fromJson(item);
        if (entry != null) entries.add(entry);
      }
      return entries;
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<void> save(List<ComposerOutboxEntry> entries) async {
    await _preferences.setString(
      storageKey,
      jsonEncode({
        'version': formatVersion,
        'entries': entries.map((entry) => entry.toJson()).toList(growable: false),
      }),
    );
  }
}
