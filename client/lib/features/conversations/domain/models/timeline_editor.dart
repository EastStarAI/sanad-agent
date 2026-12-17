part of 'timeline_snapshot.dart';

/// Private copy-on-write editor for exactly one [TimelineSnapshot] mutation.
///
/// Existing algorithms may use list idioms; only chunks actually touched by an
/// edit are copied (`_owned`), at most once per chunk per edit. Untouched chunk
/// objects are shared into the committed snapshot. [commit] returns the base
/// snapshot on any no-op and otherwise a new immutable snapshot with one
/// revision increment. The editor is never retained by a published snapshot.
class TimelineEditor<T> extends ListBase<T> {
  TimelineEditor(this._base)
      : _chunks = List<List<T>>.of(_base.chunksCopy),
        _length = _base.length;

  final TimelineSnapshot<T> _base;
  final List<List<T>> _chunks;
  final Set<int> _owned = <int>{};
  int _length;
  int _copiedElements = 0;
  bool _changed = false;
  bool _consumed = false;
  TimelineWorkRecorder? recorder;

  void _ensureActive() {
    if (_consumed) {
      throw StateError('TimelineEditor has already been committed');
    }
  }

  @override
  int get length {
    _ensureActive();
    return _length;
  }

  @override
  set length(int newLength) {
    if (newLength == _length) return;
    if (newLength < _length) {
      removeRange(newLength, _length);
      return;
    }
    addAll(List<T>.filled(newLength - _length, null as T));
  }

  @override
  T operator [](int index) {
    _ensureActive();
    RangeError.checkValidIndex(index, this, 'index', _length);
    recorder?.editorScannedEvents += 1;
    return _chunks[index ~/ TimelineSnapshot.chunkSize][index %
        TimelineSnapshot.chunkSize];
  }

  @override
  void operator []=(int index, T value) {
    _ensureActive();
    RangeError.checkValidIndex(index, this, 'index', _length);
    final chunkIndex = index ~/ TimelineSnapshot.chunkSize;
    final offset = index % TimelineSnapshot.chunkSize;
    final existing = _chunks[chunkIndex][offset];
    if (identical(existing, value)) return;
    final chunk = _writableChunk(chunkIndex);
    chunk[offset] = value;
    _changed = true;
  }

  List<T> _writableChunk(int chunkIndex) {
    final existing = _chunks[chunkIndex];
    if (_owned.add(chunkIndex)) {
      final copy = List<T>.of(existing);
      _chunks[chunkIndex] = copy;
      _copiedElements += copy.length;
      return copy;
    }
    return existing;
  }

  @override
  void add(T element) {
    insertAll(_length, <T>[element]);
  }

  @override
  void addAll(Iterable<T> iterable) {
    insertAll(_length, iterable);
  }

  @override
  void insert(int index, T element) {
    insertAll(index, <T>[element]);
  }

  @override
  void insertAll(int index, Iterable<T> iterable) {
    _ensureActive();
    RangeError.checkValueInInterval(index, 0, _length, 'index');
    final incoming =
        iterable is List<T> ? iterable : iterable.toList(growable: false);
    if (incoming.isEmpty) return;
    final chunkSize = TimelineSnapshot.chunkSize;
    if (index == _length) {
      if (_length == 0 || _length % chunkSize == 0) {
        _appendChunks(incoming);
        _length += incoming.length;
        _changed = true;
        return;
      }
      final last = _writableChunk(_chunks.length - 1);
      last.addAll(incoming);
      if (last.length > chunkSize) {
        final overflow = last.sublist(chunkSize);
        last.removeRange(chunkSize, last.length);
        _appendChunks(overflow);
      }
      _length += incoming.length;
      _changed = true;
      return;
    }
    final startChunk = index ~/ chunkSize;
    final offset = index % chunkSize;
    final tail = <T>[];
    final firstChunk = _chunks[startChunk];
    for (var i = offset; i < firstChunk.length; i++) {
      tail.add(firstChunk[i]);
    }
    for (var chunkIndex = startChunk + 1;
        chunkIndex < _chunks.length;
        chunkIndex++) {
      tail.addAll(_chunks[chunkIndex]);
    }
    final merged = <T>[];
    for (var i = 0; i < offset; i++) {
      merged.add(firstChunk[i]);
    }
    merged.addAll(incoming);
    merged.addAll(tail);
    _replaceSuffix(startChunk, merged);
    _length += incoming.length;
    _changed = true;
  }

  void _appendChunks(List<T> elements) {
    final chunkSize = TimelineSnapshot.chunkSize;
    for (var cursor = 0; cursor < elements.length; cursor += chunkSize) {
      final end = cursor + chunkSize < elements.length
          ? cursor + chunkSize
          : elements.length;
      _chunks.add(elements.sublist(cursor, end));
      _owned.add(_chunks.length - 1);
      _copiedElements += end - cursor;
    }
  }

  /// Rebuilds chunks from [startChunk] onward from [elements], sharing every
  /// earlier chunk object.
  void _replaceSuffix(int startChunk, List<T> elements) {
    final chunkSize = TimelineSnapshot.chunkSize;
    _chunks.removeRange(startChunk, _chunks.length);
    _owned.removeWhere((index) => index >= startChunk);
    for (var cursor = 0; cursor < elements.length; cursor += chunkSize) {
      final end =
          cursor + chunkSize < elements.length ? cursor + chunkSize : elements.length;
      _chunks.add(elements.sublist(cursor, end));
      _owned.add(_chunks.length - 1);
      _copiedElements += end - cursor;
    }
  }

  @override
  T removeAt(int index) {
    RangeError.checkValidIndex(index, this, 'index', _length);
    final value = this[index];
    removeRange(index, index + 1);
    return value;
  }

  @override
  void removeRange(int start, int end) {
    _ensureActive();
    RangeError.checkValidRange(start, end, _length);
    if (start == end) return;
    final chunkSize = TimelineSnapshot.chunkSize;
    final startChunk = start ~/ chunkSize;
    final startOffset = start % chunkSize;
    final suffix = <T>[];
    final head = _chunks[startChunk];
    for (var i = 0; i < startOffset; i++) {
      suffix.add(head[i]);
    }
    for (var index = end; index < _length; index++) {
      suffix.add(this[index]);
    }
    _replaceSuffix(startChunk, suffix);
    _length -= end - start;
    _changed = true;
  }

  @override
  void removeWhere(bool Function(T element) test) {
    _ensureActive();
    var firstChunk = -1;
    var firstOffset = 0;
    for (var chunkIndex = 0; chunkIndex < _chunks.length; chunkIndex++) {
      final chunk = _chunks[chunkIndex];
      for (var index = 0; index < chunk.length; index++) {
        recorder?.classificationVisits += 1;
        if (test(chunk[index])) {
          firstChunk = chunkIndex;
          firstOffset = index;
          break;
        }
      }
      if (firstChunk >= 0) break;
    }
    if (firstChunk < 0) return;
    final surviving = <T>[];
    final head = _chunks[firstChunk];
    for (var index = 0; index < firstOffset; index++) {
      surviving.add(head[index]);
    }
    // Continue after the first match; each remaining element is tested once.
    for (var chunkIndex = firstChunk;
        chunkIndex < _chunks.length;
        chunkIndex++) {
      final chunk = _chunks[chunkIndex];
      final start = chunkIndex == firstChunk ? firstOffset + 1 : 0;
      for (var index = start; index < chunk.length; index++) {
        final element = chunk[index];
        recorder?.classificationVisits += 1;
        if (!test(element)) surviving.add(element);
      }
    }
    _replaceSuffix(firstChunk, surviving);
    _length = firstChunk * TimelineSnapshot.chunkSize + surviving.length;
    _changed = true;
  }

  @override
  void clear() {
    _ensureActive();
    if (_length == 0) return;
    _chunks.clear();
    _owned.clear();
    _copiedElements = 0;
    _length = 0;
    _changed = true;
  }

  @override
  void sort([int Function(T a, T b)? compare]) {
    _ensureActive();
    final elements = List<T>.of(this)..sort(compare);
    _replaceSuffix(0, elements);
    _length = elements.length;
    _changed = true;
  }

  /// Moves one element from [from] to final index [to] in one edit.
  void moveElement(int from, int to) {
    _ensureActive();
    RangeError.checkValidIndex(from, this, 'from', _length);
    RangeError.checkValidIndex(to, this, 'to', _length);
    if (from == to) return;
    final elements = List<T>.of(this);
    final moved = elements.removeAt(from);
    elements.insert(to, moved);
    _replaceSuffix(0, elements);
    _changed = true;
  }

  /// Rebuilds the whole sequence from [elements] as one edit; returns `this`
  /// unchanged when every element instance is identical.
  void rebuild(List<T> elements) {
    _ensureActive();
    if (elements.length == _length) {
      var same = true;
      for (var index = 0; index < elements.length; index++) {
        if (!identical(this[index], elements[index])) {
          same = false;
          break;
        }
      }
      if (same) return;
    }
    _replaceSuffix(0, elements);
    _length = elements.length;
    _changed = true;
  }

  /// Commits once. No-op returns the base snapshot; otherwise returns a new
  /// immutable snapshot sharing every untouched chunk object.
  TimelineSnapshot<T> commit() {
    _ensureActive();
    _consumed = true;
    if (!_changed) {
      recorder?.noOpCalls += 1;
      return _base;
    }
    recorder?.directoryCopyEntries += _chunks.length;
    recorder?.directoryStagingEntries += _chunks.length;
    recorder?.elementCopyEntries += _copiedElements;
    recorder?.committedRevisionDelta += 1;
    recorder?.applyCalls += 1;
    return TimelineSnapshot<T>._(
      chunks: _chunks,
      length: _length,
      lineage: _base.lineage,
      revision: _base.revision + 1,
      directoryCopyEntries: _chunks.length,
      elementCopyEntries: _copiedElements,
      directoryStagingEntries: _chunks.length,
    );
  }
}
