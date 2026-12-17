import 'dart:collection';

part 'timeline_editor.dart';

/// Content-consistent equality for read-only element sequences.
///
/// Used by state equality props; exact element-sequence equality with
/// identical-sequence and shared-chunk shortcuts is defined in
/// [timelineSequenceEquals]. Fingerprints only reject unequal content.
/// Counters recorded by the owning timeline editor and snapshot primitives.
///
/// Production callers leave the recorder `null`; tests pass a recorder to
/// assert real copies, scans, and classification work instead of trusting a
/// projected flag. Every field describes work that actually happened.
class TimelineWorkRecorder {
  int committedRevisionDelta = 0;
  int directoryCopyEntries = 0;
  int directoryStagingEntries = 0;
  int elementCopyEntries = 0;
  int editorScannedEvents = 0;
  int classificationVisits = 0;
  int applyCalls = 0;
  int noOpCalls = 0;
  int markerMatches = 0;
  int sequenceChunkComparisons = 0;
  int sequenceElementComparisons = 0;
  int projectedEventCount = 0;
  int previousItemLookupEntries = 0;
  int toolGroupBuilds = 0;
  int memberCopyEntries = 0;
  int toolSummaryMemberVisits = 0;

  void reset() {
    committedRevisionDelta = 0;
    directoryCopyEntries = 0;
    directoryStagingEntries = 0;
    elementCopyEntries = 0;
    editorScannedEvents = 0;
    classificationVisits = 0;
    applyCalls = 0;
    noOpCalls = 0;
    markerMatches = 0;
    sequenceChunkComparisons = 0;
    sequenceElementComparisons = 0;
    projectedEventCount = 0;
    previousItemLookupEntries = 0;
    toolGroupBuilds = 0;
    memberCopyEntries = 0;
    toolSummaryMemberVisits = 0;
  }
}

/// One changed region between two timeline snapshots.
class TimelineSpan {
  const TimelineSpan({
    required this.oldStart,
    required this.oldEnd,
    required this.newStart,
    required this.newEnd,
  });

  final int oldStart;
  final int oldEnd;
  final int newStart;
  final int newEnd;

  int get oldLength => oldEnd - oldStart;
  int get newLength => newEnd - newStart;

  @override
  String toString() =>
      'TimelineSpan(old:$oldStart-$oldEnd, new:$newStart-$newEnd)';
}

/// Lineage-aware diff result between a previous snapshot and this snapshot.
///
/// Revisions are never compared directly across independent owners or
/// lineages; spans come from chunk-object and element-instance identity in
/// both snapshots.
class TimelineDiff {
  const TimelineDiff({
    required this.compatibleLineage,
    required this.identicalSnapshot,
    required this.previousLength,
    required this.nextLength,
    required this.changedSpans,
    required this.comparedDirectoryEntries,
    required this.comparedElementEntries,
  });

  final bool compatibleLineage;
  final bool identicalSnapshot;
  final int previousLength;
  final int nextLength;
  final List<TimelineSpan> changedSpans;
  final int comparedDirectoryEntries;
  final int comparedElementEntries;

  bool get isUnchanged => changedSpans.isEmpty && previousLength == nextLength;
}

/// Immutable, structurally shared, chunked sequence.
///
/// Chunks are fixed-capacity [chunkSize] slices. A structural operation shares
/// every untouched chunk object and copies only affected chunk contents plus
/// the chunk directory. Mutators inherited from [ListBase] throw
/// [UnsupportedError]: this is a read-only snapshot, not an editor or
/// copy-on-write alias.
///
/// Revision law: [revision] increments by exactly one per committed change
/// that alters the element-instance sequence (insert, remove, reorder, or
/// replacing an element with a non-identical instance) within one [lineage].
/// No-op operations return `identical(this)` and keep the revision. Revision
/// values are only comparable inside the same lineage; equality across
/// lineages uses [sameContentAs].
class TimelineSnapshot<T> extends ListBase<T> {
  static const int chunkSize = 64;

  TimelineSnapshot._({
    required List<List<T>> chunks,
    required this.length,
    required this.lineage,
    required this.revision,
    required this.directoryCopyEntries,
    required this.elementCopyEntries,
    int? directoryStagingEntries,
  }) : directoryStagingEntries = directoryStagingEntries ?? chunks.length,
       _chunks = List<List<T>>.unmodifiable([
         for (final chunk in chunks)
           chunk is UnmodifiableListView<T>
               ? chunk
               : UnmodifiableListView<T>(chunk),
       ]);

  /// Empty origin snapshot for [lineage] at revision zero.
  factory TimelineSnapshot.origin({required Object lineage}) =>
      TimelineSnapshot<T>._(
        chunks: <List<T>>[],
        length: 0,
        lineage: lineage,
        revision: 0,
        directoryCopyEntries: 0,
        elementCopyEntries: 0,
      );

  /// Builds a snapshot from [elements] in one pass, copying each element
  /// reference once and creating `ceil(length / chunkSize)` directory entries.
  factory TimelineSnapshot.fromList(
    Iterable<T> elements, {
    required Object lineage,
    int revision = 0,
  }) {
    final chunks = _pack(elements);
    var length = 0;
    for (final chunk in chunks) {
      length += chunk.length;
    }
    return TimelineSnapshot<T>._(
      chunks: chunks,
      length: length,
      lineage: lineage,
      revision: revision,
      directoryCopyEntries: chunks.length,
      elementCopyEntries: length,
    );
  }

  /// Builds a snapshot from already-packed chunk lists owned by the caller.
  /// The chunk objects are shared into the new immutable snapshot as-is.
  factory TimelineSnapshot.fromChunks(
    List<List<T>> chunks, {
    required Object lineage,
    required int revision,
    required int directoryCopyEntries,
    required int elementCopyEntries,
  }) {
    var length = 0;
    final ownedChunks = <List<T>>[];
    for (final chunk in chunks) {
      final owned = List<T>.of(chunk);
      length += owned.length;
      ownedChunks.add(owned);
    }
    return TimelineSnapshot<T>._(
      chunks: ownedChunks,
      length: length,
      lineage: lineage,
      revision: revision,
      directoryCopyEntries: directoryCopyEntries,
      elementCopyEntries: elementCopyEntries,
    );
  }

  final Object lineage;
  final int revision;

  /// Directory references copied by the operation that produced this snapshot.
  final int directoryCopyEntries;

  /// Directory references actually staged while producing this snapshot.
  final int directoryStagingEntries;

  /// Element references copied by the operation that produced this snapshot.
  final int elementCopyEntries;

  final List<List<T>> _chunks;

  /// Exposes the internal chunk directory to the single owning editor.
  List<List<T>> get chunksCopy => _chunks;

  @override
  final int length;
  int? _cachedContentHash;

  @override
  T operator [](int index) {
    RangeError.checkValidIndex(index, this, 'index', length);
    return _chunks[index ~/ chunkSize][index % chunkSize];
  }

  @override
  void operator []=(int index, T value) {
    throw UnsupportedError('TimelineSnapshot is immutable');
  }

  @override
  set length(int newLength) {
    throw UnsupportedError('TimelineSnapshot is immutable');
  }

  @override
  Iterator<T> get iterator => _ChunkIterator<T>(_chunks);

  @override
  void forEach(void Function(T element) action) {
    for (final chunk in _chunks) {
      for (var index = 0; index < chunk.length; index++) {
        action(chunk[index]);
      }
    }
  }

  /// Whether [other] was minted by the same owner lineage.
  bool sameLineage(TimelineSnapshot<T> other) => identical(lineage, other.lineage);

  /// Exact element-sequence equality with identical-snapshot and shared-chunk
  /// shortcuts. Fingerprints never prove equality; disjoint chunks compare
  /// element instances directly.
  bool sameContentAs(TimelineSnapshot<T> other) {
    if (identical(this, other)) return true;
    if (length != other.length) return false;
    for (var chunkIndex = 0; chunkIndex < _chunks.length; chunkIndex++) {
      final left = _chunks[chunkIndex];
      final right = other._chunks[chunkIndex];
      if (identical(left, right)) continue;
      if (left.length != right.length) return false;
      for (var index = 0; index < left.length; index++) {
        if (!identical(left[index], right[index])) return false;
      }
    }
    return true;
  }

  /// Content-consistent hash over this read-only sequence.
  ///
  /// Equal [sameContentAs] sequences over identical element instances hash
  /// equal; the value is cached lazily so repeated hashing is O(1).
  int get contentHashCode => _cachedContentHash ??= _computeContentHash();

  int _computeContentHash() {
    var hash = 0x1fffffff & length;
    for (final chunk in _chunks) {
      for (var index = 0; index < chunk.length; index++) {
        hash = 0x1fffffff & (hash * 31 + identityHashCode(chunk[index]));
      }
    }
    return hash;
  }

  /// Appends [value], copying the last partial chunk (if any) and directory.
  TimelineSnapshot<T> append(T value) {
    if (length == 0) {
      return TimelineSnapshot<T>._(
        chunks: <List<T>>[
          <T>[value],
        ],
        length: 1,
        lineage: lineage,
        revision: revision + 1,
        directoryCopyEntries: 1,
        elementCopyEntries: 1,
      );
    }
    final last = _chunks.last;
    if (last.length < chunkSize) {
      final copiedLast = <T>[...last, value];
      final chunks = List<List<T>>.of(_chunks);
      chunks[chunks.length - 1] = copiedLast;
      return TimelineSnapshot<T>._(
        chunks: chunks,
        length: length + 1,
        lineage: lineage,
        revision: revision + 1,
        directoryCopyEntries: chunks.length,
        elementCopyEntries: copiedLast.length,
      );
    }
    final chunks = List<List<T>>.of(_chunks)..add(<T>[value]);
    return TimelineSnapshot<T>._(
      chunks: chunks,
      length: length + 1,
      lineage: lineage,
      revision: revision + 1,
      directoryCopyEntries: chunks.length,
      elementCopyEntries: 1,
    );
  }

  /// Appends every value of [values] in order.
  TimelineSnapshot<T> appendAll(Iterable<T> values) {
    final incoming = values is List<T> ? values : values.toList(growable: false);
    if (incoming.isEmpty) return this;
    final chunks = List<List<T>>.of(_chunks);
    final suffix = <T>[];
    if (chunks.isNotEmpty && chunks.last.length < chunkSize) {
      final previousLast = chunks.removeLast();
      suffix.addAll(previousLast);
    }
    suffix.addAll(incoming);
    chunks.addAll(_pack(suffix));
    return TimelineSnapshot<T>._(
      chunks: chunks,
      length: length + incoming.length,
      lineage: lineage,
      revision: revision + 1,
      directoryCopyEntries: chunks.length,
      elementCopyEntries: suffix.length,
    );
  }

  /// Replaces the element at [index], copying only its chunk and directory.
  TimelineSnapshot<T> replaceAt(int index, T value) {
    RangeError.checkValidIndex(index, this, 'index', length);
    if (identical(this[index], value)) return this;
    final chunkIndex = index ~/ chunkSize;
    final chunk = List<T>.of(_chunks[chunkIndex]);
    chunk[index % chunkSize] = value;
    final chunks = List<List<T>>.of(_chunks);
    chunks[chunkIndex] = chunk;
    return TimelineSnapshot<T>._(
      chunks: chunks,
      length: length,
      lineage: lineage,
      revision: revision + 1,
      directoryCopyEntries: chunks.length,
      elementCopyEntries: chunk.length,
    );
  }

  /// Inserts [values] at [index], sharing chunks before the affected chunk and
  /// copying only the affected chunk and rewritten suffix chunks.
  TimelineSnapshot<T> insertValues(int index, Iterable<T> values) {
    if (index < 0 || index > length) {
      throw RangeError.range(index, 0, length, 'index');
    }
    final incoming = values is List<T> ? values : values.toList(growable: false);
    if (incoming.isEmpty) return this;
    if (index == length) return appendAll(incoming);
    if (length == 0) return TimelineSnapshot<T>.fromList(incoming, lineage: lineage, revision: revision + 1);
    final startChunk = index ~/ chunkSize;
    final chunks = List<List<T>>.of(_chunks.sublist(0, startChunk));
    final suffix = <T>[];
    for (var chunkIndex = startChunk; chunkIndex < _chunks.length; chunkIndex++) {
      final chunk = _chunks[chunkIndex];
      final from = chunkIndex == startChunk ? index % chunkSize : 0;
      for (var i = from; i < chunk.length; i++) {
        suffix.add(chunk[i]);
      }
    }
    final merged = <T>[];
    if (startChunk < _chunks.length) {
      final headChunk = _chunks[startChunk];
      final keep = index % chunkSize;
      for (var i = 0; i < keep; i++) {
        merged.add(headChunk[i]);
      }
    }
    merged.addAll(incoming);
    merged.addAll(suffix);
    chunks.addAll(_pack(merged));
    return TimelineSnapshot<T>._(
      chunks: chunks,
      length: length + incoming.length,
      lineage: lineage,
      revision: revision + 1,
      directoryCopyEntries: chunks.length,
      elementCopyEntries: merged.length,
    );
  }

  /// Removes the one element at [index].
  TimelineSnapshot<T> removeIndex(int index) {
    RangeError.checkValidIndex(index, this, 'index', length);
    return removeRangeOf(index, index + 1);
  }

  /// Removes elements in `[start, end)`, sharing chunks before the first
  /// affected chunk and copying the rewritten suffix.
  TimelineSnapshot<T> removeRangeOf(int start, int end) {
    RangeError.checkValidRange(start, end, length);
    if (start == end) return this;
    final startChunk = start ~/ chunkSize;
    final chunks = List<List<T>>.of(_chunks.sublist(0, startChunk));
    final suffix = <T>[];
    final firstChunkStart = startChunk * chunkSize;
    for (var index = firstChunkStart; index < start; index++) {
      suffix.add(this[index]);
    }
    for (var index = end; index < length; index++) {
      suffix.add(this[index]);
    }
    chunks.addAll(_pack(suffix));
    return TimelineSnapshot<T>._(
      chunks: chunks,
      length: length - (end - start),
      lineage: lineage,
      revision: revision + 1,
      directoryCopyEntries: chunks.length,
      elementCopyEntries: suffix.length,
    );
  }

  /// Removes every element matching [test]; returns `this` when none match.
  /// Chunks before the first affected chunk stay shared; surviving elements
  /// from that chunk onward are copied once into repacked chunks.
  TimelineSnapshot<T> removeWhereMatching(bool Function(T element) test) {
    var firstChunk = -1;
    var firstOffset = 0;
    var prefixElementCount = 0;
    for (var chunkIndex = 0; chunkIndex < _chunks.length; chunkIndex++) {
      final chunk = _chunks[chunkIndex];
      var matched = false;
      for (var index = 0; index < chunk.length; index++) {
        if (test(chunk[index])) {
          firstChunk = chunkIndex;
          firstOffset = index;
          matched = true;
          break;
        }
      }
      if (matched) break;
      prefixElementCount += chunk.length;
    }
    if (firstChunk < 0) return this;
    final surviving = <T>[];
    final head = _chunks[firstChunk];
    for (var index = 0; index < firstOffset; index++) {
      surviving.add(head[index]);
    }
    for (var index = firstOffset; index < head.length; index++) {
      final element = head[index];
      if (index != firstOffset && !test(element)) surviving.add(element);
    }
    for (var chunkIndex = firstChunk + 1; chunkIndex < _chunks.length; chunkIndex++) {
      final chunk = _chunks[chunkIndex];
      for (var index = 0; index < chunk.length; index++) {
        final element = chunk[index];
        if (!test(element)) surviving.add(element);
      }
    }
    final chunks = List<List<T>>.of(_chunks.sublist(0, firstChunk));
    chunks.addAll(_pack(surviving));
    return TimelineSnapshot<T>._(
      chunks: chunks,
      length: prefixElementCount + surviving.length,
      lineage: lineage,
      revision: revision + 1,
      directoryCopyEntries: chunks.length,
      elementCopyEntries: surviving.length,
    );
  }

  /// Moves one element from [from] to final index [to].
  TimelineSnapshot<T> reorder(int from, int to) {
    RangeError.checkValidIndex(from, this, 'from', length);
    RangeError.checkValidIndex(to, this, 'to', length);
    if (from == to) return this;
    final elements = List<T>.of(this);
    final moved = elements.removeAt(from);
    elements.insert(to, moved);
    return rebuildLike(elements);
  }

  /// Rebuilds this sequence from [elements] under the same lineage with one
  /// revision increment; returns `this` when every instance is unchanged.
  TimelineSnapshot<T> rebuildLike(Iterable<T> elements) {
    final incoming =
        elements is List<T> ? elements : elements.toList(growable: false);
    if (incoming.length == length) {
      var same = true;
      for (var index = 0; index < incoming.length; index++) {
        if (!identical(this[index], incoming[index])) {
          same = false;
          break;
        }
      }
      if (same) return this;
    }
    final chunks = _pack(incoming);
    return TimelineSnapshot<T>._(
      chunks: chunks,
      length: incoming.length,
      lineage: lineage,
      revision: revision + 1,
      directoryCopyEntries: chunks.length,
      elementCopyEntries: incoming.length,
    );
  }

  /// Replaces the tail after [prefixLength] with [suffix], sharing every full
  /// prefix chunk object and staging only the boundary chunk and new suffix.
  TimelineSnapshot<T> replaceSuffix(int prefixLength, Iterable<T> suffix) {
    if (prefixLength < 0 || prefixLength > length) {
      throw RangeError.range(prefixLength, 0, length, 'prefixLength');
    }
    final incoming =
        suffix is List<T> ? suffix : suffix.toList(growable: false);
    if (prefixLength == length) return appendAll(incoming);
    if (incoming.length == length - prefixLength) {
      var same = true;
      for (var index = 0; index < incoming.length; index++) {
        if (!identical(this[prefixLength + index], incoming[index])) {
          same = false;
          break;
        }
      }
      if (same) return this;
    }
    final chunkSize = TimelineSnapshot.chunkSize;
    final fullPrefixChunks = prefixLength ~/ chunkSize;
    final boundaryOffset = prefixLength % chunkSize;
    final chunks = <List<T>>[];
    for (var index = 0; index < fullPrefixChunks; index++) {
      chunks.add(_chunks[index]);
    }
    final staged = <T>[];
    if (boundaryOffset > 0) {
      final boundary = _chunks[fullPrefixChunks];
      for (var index = 0; index < boundaryOffset; index++) {
        staged.add(boundary[index]);
      }
    }
    for (final element in incoming) {
      staged.add(element);
    }
    chunks.addAll(_pack(staged));
    return TimelineSnapshot<T>._(
      chunks: chunks,
      length: prefixLength + incoming.length,
      lineage: lineage,
      revision: revision + 1,
      directoryCopyEntries: chunks.length,
      elementCopyEntries: staged.length,
      directoryStagingEntries: chunks.length,
    );
  }

  /// Returns an empty snapshot under the same lineage; unchanged when empty.
  TimelineSnapshot<T> cleared() {
    if (length == 0) return this;
    return TimelineSnapshot<T>._(
      chunks: <List<T>>[],
      length: 0,
      lineage: lineage,
      revision: revision + 1,
      directoryCopyEntries: 0,
      elementCopyEntries: 0,
    );
  }

  /// Lineage-aware diff against [previous].
  ///
  /// Shared chunk objects skip whole regions from both ends. Spans come from
  /// element-instance comparisons in the differing middle; revision integers
  /// are never compared, so independent owners and skipped revisions are safe.
  TimelineDiff diffFrom(TimelineSnapshot<T> previous) {
    if (identical(this, previous)) {
      return TimelineDiff(
        compatibleLineage: sameLineage(previous),
        identicalSnapshot: true,
        previousLength: previous.length,
        nextLength: length,
        changedSpans: const <TimelineSpan>[],
        comparedDirectoryEntries: 0,
        comparedElementEntries: 0,
      );
    }
    final sameLine = sameLineage(previous);
    var comparedChunks = 0;
    var comparedElements = 0;
    final minLength = previous.length < length ? previous.length : length;
    var prefixChunks = 0;
    final maxPrefixChunks = previous._chunks.length < _chunks.length
        ? previous._chunks.length
        : _chunks.length;
    while (prefixChunks < maxPrefixChunks) {
      comparedChunks++;
      final previousChunk = previous._chunks[prefixChunks];
      final nextChunk = _chunks[prefixChunks];
      if (previousChunk.length != nextChunk.length ||
          !identical(previousChunk, nextChunk)) {
        break;
      }
      prefixChunks++;
    }
    var equalPrefix = 0;
    for (var chunkIndex = 0; chunkIndex < prefixChunks; chunkIndex++) {
      equalPrefix += _chunks[chunkIndex].length;
    }
    if (equalPrefix > minLength) equalPrefix = minLength;
    if (prefixChunks < maxPrefixChunks && equalPrefix < minLength) {
      final previousChunk = previous._chunks[prefixChunks];
      final nextChunk = _chunks[prefixChunks];
      final limit = previousChunk.length < nextChunk.length
          ? previousChunk.length
          : nextChunk.length;
      for (var index = 0; index < limit; index++) {
        comparedElements++;
        if (!identical(previousChunk[index], nextChunk[index])) break;
        equalPrefix++;
      }
    }
    var suffixChunks = 0;
    var equalSuffix = 0;
    final maxSuffixChunks = maxPrefixChunks - prefixChunks;
    while (suffixChunks < maxSuffixChunks) {
      comparedChunks++;
      final previousChunk =
          previous._chunks[previous._chunks.length - 1 - suffixChunks];
      final nextChunk = _chunks[_chunks.length - 1 - suffixChunks];
      if (previousChunk.length != nextChunk.length ||
          !identical(previousChunk, nextChunk)) {
        break;
      }
      equalSuffix += nextChunk.length;
      suffixChunks++;
    }
    if (equalPrefix + equalSuffix > minLength) {
      equalSuffix = minLength - equalPrefix;
    }
    final oldMiddleLength = previous.length - equalPrefix - equalSuffix;
    final newMiddleLength = length - equalPrefix - equalSuffix;
    final spans = <TimelineSpan>[];
    if (oldMiddleLength < 0 || newMiddleLength < 0) {
      spans.add(
        TimelineSpan(
          oldStart: 0,
          oldEnd: previous.length,
          newStart: 0,
          newEnd: length,
        ),
      );
    } else if (oldMiddleLength == newMiddleLength) {
      var runStart = -1;
      for (var offset = 0; offset < oldMiddleLength; offset++) {
        comparedElements++;
        final equal = identical(
          previous[equalPrefix + offset],
          this[equalPrefix + offset],
        );
        if (!equal && runStart < 0) runStart = offset;
        if (equal && runStart >= 0) {
          spans.add(
            TimelineSpan(
              oldStart: equalPrefix + runStart,
              oldEnd: equalPrefix + offset,
              newStart: equalPrefix + runStart,
              newEnd: equalPrefix + offset,
            ),
          );
          runStart = -1;
        }
      }
      if (runStart >= 0) {
        spans.add(
          TimelineSpan(
            oldStart: equalPrefix + runStart,
            oldEnd: equalPrefix + oldMiddleLength,
            newStart: equalPrefix + runStart,
            newEnd: equalPrefix + newMiddleLength,
          ),
        );
      }
    } else if (oldMiddleLength > 0 || newMiddleLength > 0) {
      spans.add(
        TimelineSpan(
          oldStart: equalPrefix,
          oldEnd: previous.length - equalSuffix,
          newStart: equalPrefix,
          newEnd: length - equalSuffix,
        ),
      );
    }
    return TimelineDiff(
      compatibleLineage: sameLine,
      identicalSnapshot: false,
      previousLength: previous.length,
      nextLength: length,
      changedSpans: List<TimelineSpan>.unmodifiable(spans),
      comparedDirectoryEntries: comparedChunks,
      comparedElementEntries: comparedElements,
    );
  }

  static List<List<T>> _pack<T>(Iterable<T> elements) {
    final chunks = <List<T>>[];
    List<T>? current;
    for (final element in elements) {
      if (current == null) {
        current = <T>[];
        chunks.add(current);
      }
      current.add(element);
      if (current.length == chunkSize) current = null;
    }
    return chunks;
  }

  @override
  String toString() => 'TimelineSnapshot(length: $length, revision: $revision)';
}

class _ChunkIterator<T> implements Iterator<T> {
  _ChunkIterator(this._chunks);

  final List<List<T>> _chunks;
  int _chunkIndex = 0;
  int _elementIndex = 0;
  T? _current;

  @override
  T get current => _current as T;

  @override
  bool moveNext() {
    while (_chunkIndex < _chunks.length) {
      final chunk = _chunks[_chunkIndex];
      if (_elementIndex < chunk.length) {
        _current = chunk[_elementIndex++];
        return true;
      }
      _chunkIndex++;
      _elementIndex = 0;
    }
    return false;
  }
}

/// Exact element-sequence equality with identical-sequence and shared-chunk
/// shortcuts; fingerprints never prove equality.
bool timelineSequenceEquals<T>(
  List<T> left,
  List<T> right, {
  TimelineWorkRecorder? recorder,
}) {
  if (identical(left, right)) return true;
  if (left.length != right.length) return false;
  if (left is TimelineSnapshot<T> && right is TimelineSnapshot<T>) {
    for (var chunkIndex = 0; chunkIndex < left._chunks.length; chunkIndex++) {
      recorder?.sequenceChunkComparisons += 1;
      final leftChunk = left._chunks[chunkIndex];
      final rightChunk = right._chunks[chunkIndex];
      if (identical(leftChunk, rightChunk)) continue;
      for (var index = 0; index < leftChunk.length; index++) {
        recorder?.sequenceElementComparisons += 1;
        if (!identical(leftChunk[index], rightChunk[index])) return false;
      }
    }
    return true;
  }
  for (var index = 0; index < left.length; index++) {
    recorder?.sequenceElementComparisons += 1;
    if (!identical(left[index], right[index])) return false;
  }
  return true;
}

/// Content-consistent hash for exact element-sequence equality.
int timelineSequenceHash<T>(List<T> values) {
  if (values is TimelineSnapshot<T>) return values.contentHashCode;
  var hash = 0x1fffffff & values.length;
  for (var index = 0; index < values.length; index++) {
    hash = 0x1fffffff & (hash * 31 + identityHashCode(values[index]));
  }
  return hash;
}

/// Typed Equatable prop delivering exact message-sequence equality without
/// letting Equatable treat [values] as a deep Iterable traversal.
class TimelineSequenceEqualityProp<T> {
  const TimelineSequenceEqualityProp(this.values);

  final List<T> values;

  @override
  bool operator ==(Object other) =>
      other is TimelineSequenceEqualityProp<T> &&
      timelineSequenceEquals(values, other.values);

  @override
  int get hashCode => timelineSequenceHash(values);
}
