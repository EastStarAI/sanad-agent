/// Growable buffer holding the visible text of one running streamed row.
///
/// Appending a delta costs O(delta) and never rebuilds the text accumulated so
/// far. The string is materialized only when a reader asks for it, and the
/// result is cached until the next mutation, so repeated reads at the same
/// length return the same materialized string. Equality and prefix checks scan
/// the stored segments against the candidate without materializing anything.
class StreamTextAccumulator {
  StreamTextAccumulator([String seed = ''])
    : _segments = seed.isEmpty ? <String>[] : <String>[seed],
      _length = seed.length;

  final List<String> _segments;
  int _length;
  String? _materialized;
  int _materializedLength = -1;
  int _materializationCount = 0;

  int get length => _length;

  bool get isEmpty => _length == 0;

  /// How many times [materialize] built a string from the buffer.
  int get materializationCount => _materializationCount;

  /// Appends [delta] to the accumulated text without rebuilding it.
  void append(String delta) {
    if (delta.isEmpty) return;
    _segments.add(delta);
    _length += delta.length;
    _invalidate();
  }

  /// Replaces the accumulated text with [value].
  void replace(String value) {
    if (value.isEmpty && _length == 0) return;
    _segments.clear();
    if (value.isNotEmpty) _segments.add(value);
    _length = value.length;
    _invalidate();
  }

  /// Whether the accumulated text equals [candidate], without materializing.
  bool equalsText(String candidate) {
    if (candidate.length != _length) return false;
    var offset = 0;
    for (final segment in _segments) {
      if (!candidate.startsWith(segment, offset)) return false;
      offset += segment.length;
    }
    return true;
  }

  /// Whether [candidate] starts with the accumulated text, without materializing.
  bool isPrefixOf(String candidate) {
    if (candidate.length < _length) return false;
    var offset = 0;
    for (final segment in _segments) {
      if (!candidate.startsWith(segment, offset)) return false;
      offset += segment.length;
    }
    return true;
  }

  /// Returns the accumulated text, building and caching it when needed.
  String materialize() {
    final cached = _materialized;
    if (cached != null && _materializedLength == _length) return cached;
    final value = _segments.join();
    _materialized = value;
    _materializedLength = _length;
    _materializationCount += 1;
    return value;
  }

  void _invalidate() {
    _materialized = null;
    _materializedLength = -1;
  }
}
