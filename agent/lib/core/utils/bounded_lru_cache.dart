import 'dart:collection';

/// Insertion-ordered LRU map bounded by entry count and total entry weight.
///
/// File-derived caches validate freshness themselves (path, size, modification
/// time) before reusing a value; this only bounds what can be retained, with
/// no timer and no watcher.
class BoundedLruCache<K, V> {
  BoundedLruCache({
    required this.maxEntries,
    required this.maxWeight,
    required int Function(V value) weightOf,
  }) : _weightOf = weightOf;

  final int maxEntries;
  final int maxWeight;
  final int Function(V value) _weightOf;
  final LinkedHashMap<K, V> _entries = LinkedHashMap<K, V>();
  int _weight = 0;

  int get length => _entries.length;

  V? operator [](K key) {
    final value = _entries.remove(key);
    if (value == null) return null;
    _entries[key] = value;
    return value;
  }

  void operator []=(K key, V value) {
    final previous = _entries.remove(key);
    if (previous != null) _weight -= _weightOf(previous);
    _entries[key] = value;
    _weight += _weightOf(value);
    while (_entries.length > maxEntries || _weight > maxWeight) {
      final oldest = _entries.keys.first;
      final dropped = _entries.remove(oldest);
      if (dropped == null) break;
      _weight -= _weightOf(dropped);
    }
  }
}
