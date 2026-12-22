/// Append-only segment storage shared by immutable [StreamTextView]s of one
/// running streamed row.
///
/// Appending at the buffer's current end adds one segment in O(delta) without
/// rebuilding the accumulated string. Each view fixes its own end offset, so
/// extending the shared buffer never changes text an earlier view returns.
/// Reading the latest end folds the prefix into one flat segment, so a later
/// read or append joins at most the folded prefix plus the new delta.
class StreamTextBuffer {
  StreamTextBuffer(String seed) : _length = seed.length {
    if (seed.isNotEmpty) _segments.add(seed);
  }

  final List<String> _segments = <String>[];
  int _length;
  String? _cachedText;
  int _cachedEnd = -1;
  int _joinCount = 0;

  int get length => _length;

  /// How many times a reader built text by joining buffer segments.
  int get joinCount => _joinCount;

  void _appendAtEnd(String delta) {
    if (delta.isEmpty) return;
    _segments.add(delta);
    _length += delta.length;
  }

  String _materializePrefix(int end) {
    final cached = _cachedText;
    if (cached != null) {
      if (end == _cachedEnd) return cached;
      if (end < _cachedEnd) return cached.substring(0, end);
    }
    if (end == _length) {
      final value = _segments.join();
      _joinCount += 1;
      _cachedText = value;
      _cachedEnd = end;
      if (_segments.length > 1) {
        _segments
          ..clear()
          ..add(value);
      }
      return value;
    }
    // An older view is read while newer content exists; build just its prefix
    // without disturbing the shared buffer or its newer segments.
    _joinCount += 1;
    return _readSlice(0, end);
  }

  /// Reads only [start, end) across segments without folding the buffer or
  /// counting a full-prefix materialization.
  String _readSlice(int start, int end) {
    if (start < 0 || end > _length || start > end) {
      throw RangeError.range(start, 0, _length, 'start');
    }
    if (start == end) return '';
    final cached = _cachedText;
    if (cached != null && end <= cached.length) {
      return cached.substring(start, end);
    }
    final out = StringBuffer();
    var cursor = 0;
    for (final segment in _segments) {
      final segmentEnd = cursor + segment.length;
      if (segmentEnd > start && cursor < end) {
        final from = start > cursor ? start - cursor : 0;
        final to = end < segmentEnd ? end - cursor : segment.length;
        out.write(segment.substring(from, to));
      }
      cursor = segmentEnd;
      if (cursor >= end) break;
    }
    return out.toString();
  }

  int _codeUnitAt(int index) {
    if (index < 0 || index >= _length) {
      throw RangeError.index(index, this, 'index');
    }
    final cached = _cachedText;
    if (cached != null && index < cached.length) {
      return cached.codeUnitAt(index);
    }
    var cursor = 0;
    for (final segment in _segments) {
      final segmentEnd = cursor + segment.length;
      if (index < segmentEnd) {
        return segment.codeUnitAt(index - cursor);
      }
      cursor = segmentEnd;
    }
    throw RangeError.index(index, this, 'index');
  }

  bool _equalsText(String candidate, int end) {
    if (candidate.length != end) return false;
    var offset = 0;
    var remaining = end;
    for (final segment in _segments) {
      if (remaining == 0) break;
      final take = segment.length <= remaining ? segment : segment.substring(0, remaining);
      if (!candidate.startsWith(take, offset)) return false;
      offset += take.length;
      remaining -= take.length;
    }
    return remaining == 0;
  }

  bool _isPrefixOf(String candidate, int end) {
    if (candidate.length < end) return false;
    var offset = 0;
    var remaining = end;
    for (final segment in _segments) {
      if (remaining == 0) break;
      final take = segment.length <= remaining ? segment : segment.substring(0, remaining);
      if (!candidate.startsWith(take, offset)) return false;
      offset += take.length;
      remaining -= take.length;
    }
    return remaining == 0;
  }
}

/// Immutable fixed-length view of a [StreamTextBuffer] or a plain string.
///
/// A published event holds one of these, never the mutable builder. Appending
/// from the newest view extends the shared buffer and returns a new view;
/// appending from an older view starts a fresh buffer, so no earlier view's
/// visible text can change.
class StreamTextView {
  StreamTextView._plain(String text)
    : _plainText = text,
      _buffer = null,
      _length = text.length,
      _end = text.length;

  StreamTextView._shared(StreamTextBuffer buffer, int end)
    : _plainText = null,
      _buffer = buffer,
      _length = end,
      _end = end;

  final String? _plainText;
  final StreamTextBuffer? _buffer;
  final int _length;
  final int _end;

  /// Builds a plain view for [text].
  factory StreamTextView.plain(String text) => StreamTextView._plain(text);

  int get length => _length;

  bool get isEmpty => _length == 0;

  /// Whether this view reads from an append-only shared buffer.
  bool get isBuffered => _buffer != null;

  /// The shared append-only storage backing this view, or `null` for plain text.
  StreamTextBuffer? get buffer => _buffer;

  /// The fixed end offset of this view inside its backing buffer.
  int get end => _end;

  /// How many times text was built from the backing buffer for readers.
  int get materializationCount => _buffer?.joinCount ?? 0;

  /// Returns this view's visible text, materializing it on first read.
  String materialize() {
    final plain = _plainText;
    if (plain != null) return plain;
    return _buffer!._materializePrefix(_end);
  }

  /// Reads one UTF-16 code unit inside this view without materializing a
  /// prefix string.
  int codeUnitAt(int index) {
    if (index < 0 || index >= _length) {
      throw RangeError.index(index, this, 'index');
    }
    return _plainText?.codeUnitAt(index) ?? _buffer!._codeUnitAt(index);
  }

  /// Reads a UTF-16 substring inside this view without eagerly flattening the
  /// whole prefix.
  String substring(int start, [int? end]) {
    final stop = end ?? _length;
    if (start < 0 || stop > _length || start > stop) {
      throw RangeError.range(start, 0, _length, 'start');
    }
    if (start == stop) return '';
    final plain = _plainText;
    if (plain != null) return plain.substring(start, stop);
    return _buffer!._readSlice(start, stop);
  }

  /// Returns a view of this view's first [length] UTF-16 code units.
  ///
  /// A buffered view keeps the same append-only storage with a shorter fixed
  /// end, so the prefix still participates in the same buffer identity without
  /// extending or mutating it. A plain view returns a plain view of the
  /// substring. [length] equal to this view's length returns this exact view,
  /// so unchanged readers keep identical state.
  StreamTextView prefix(int length) {
    if (length < 0 || length > _length) {
      throw RangeError.range(length, 0, _length, 'length');
    }
    if (length == _length) return this;
    final buffer = _buffer;
    if (buffer != null) return StreamTextView._shared(buffer, length);
    return StreamTextView._plain(_plainText!.substring(0, length));
  }

  /// Returns a new view with [delta] appended.
  StreamTextView append(String delta) {
    if (delta.isEmpty) return this;
    final buffer = _buffer;
    if (buffer != null && _end == buffer.length) {
      buffer._appendAtEnd(delta);
      return StreamTextView._shared(buffer, buffer.length);
    }
    final next = StreamTextBuffer(materialize()).._appendAtEnd(delta);
    return StreamTextView._shared(next, next.length);
  }

  /// Whether this view's text equals [candidate], without materializing.
  bool equalsText(String candidate) {
    if (candidate.length != _length) return false;
    final plain = _plainText;
    if (plain != null) return candidate == plain;
    return _buffer!._equalsText(candidate, _end);
  }

  /// Whether [candidate] starts with this view's text, without materializing.
  bool isPrefixOf(String candidate) {
    if (candidate.length < _length) return false;
    final plain = _plainText;
    if (plain != null) return candidate.startsWith(plain);
    return _buffer!._isPrefixOf(candidate, _end);
  }
}

/// Builds immutable streamed-text views for one merge step.
///
/// The builder is local to the merge; published events keep only the resulting
/// immutable [view]. Appending at the newest view's end extends its shared
/// append-only buffer in O(delta). Appending from an older view, replacing
/// text, or adopting a snapshot starts a fresh buffer.
class StreamTextAccumulator {
  StreamTextAccumulator([String seed = '']) : _view = StreamTextView.plain(seed);

  StreamTextAccumulator.fromView(StreamTextView view) : _view = view;

  StreamTextView _view;

  StreamTextView get view => _view;

  int get length => _view.length;

  bool get isEmpty => _view.isEmpty;

  /// How many times reader text was built from the backing buffer.
  int get materializationCount => _view.materializationCount;

  String materialize() => _view.materialize();

  void append(String delta) {
    if (delta.isEmpty) return;
    _view = _view.append(delta);
  }

  void replace(String value) {
    if (value.isEmpty && _view.isEmpty) return;
    _view = StreamTextView.plain(value);
  }

  bool equalsText(String candidate) => _view.equalsText(candidate);

  bool isPrefixOf(String candidate) => _view.isPrefixOf(candidate);
}
