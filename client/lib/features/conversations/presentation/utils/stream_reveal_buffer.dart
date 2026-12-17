import 'dart:math' as math;

// ignore: depend_on_referenced_packages
import 'package:characters/characters.dart';

import 'markdown_line_safety.dart';

/// Tuning for the frame-driven streamed reveal.
///
/// All reveal units are grapheme clusters; storage offsets are UTF-16 code
/// units. The pacing defaults are the locked owner decision D1.
class StreamRevealPacing {
  const StreamRevealPacing({
    this.baseGraphemesPerSecond = 40,
    this.catchUpTimeConstant = const Duration(milliseconds: 250),
    this.maxGraphemesPerSecond = 1200,
    this.maxFrameDt = const Duration(milliseconds: 100),
    this.maxExpectedLagGraphemes = 120,
  });

  static const StreamRevealPacing standard = StreamRevealPacing();

  final double baseGraphemesPerSecond;
  final Duration catchUpTimeConstant;
  final double maxGraphemesPerSecond;
  final Duration maxFrameDt;

  /// Declared lag bound for fixed-fixture sub-cap arrivals.
  final int maxExpectedLagGraphemes;
}

/// Pure, frame-driven reveal cursor for one streamed text lineage.
///
/// The latest canonical text is only a target. [advance] converts elapsed frame
/// time into whole-grapheme progress with carried fractional credit and never
/// publishes anything itself. Structural blocks (fenced code, pipe tables) are
/// held until their classification is proven and then released whole.
class StreamRevealBuffer {
  StreamRevealBuffer({this.pacing = StreamRevealPacing.standard});

  final StreamRevealPacing pacing;

  String _source = '';
  int _revealedUtf16 = 0;
  int _revealedGraphemes = 0;
  double _credit = 0;
  int _structuralReleases = 0;
  final List<int> _clusterEnds = <int>[];
  final _StructuralScan _scan = _StructuralScan();

  int get revealedUtf16 => _revealedUtf16;
  int get targetUtf16 => _source.length;
  int get targetGraphemes => _clusterEnds.length;
  int get revealedGraphemes => _revealedGraphemes;
  bool get hasBacklog => _revealedUtf16 < _source.length;
  int get structuralReleases => _structuralReleases;
  int get creditMicros => (_credit * 1000000).round();

  /// Work units measured while preparing confirmed structural spans. Measured
  /// in `updateTarget`, never during a release tick.
  int get structuralMeasurementUnits => _scan.measuredUnits;

  /// Whether the cursor is currently held by an unproven structural candidate.
  bool get isWaitingOnSyntax {
    if (!hasBacklog) return false;
    // A confirmed span is pending release, which the next advance performs
    // atomically; it is not waiting on more syntax.
    if (_scan.firstSpan != null) return false;
    return _revealedUtf16 >= _structuralLimit(_source);
  }

  /// Updates the canonical target. [append] asserts the caller proved [source]
  /// extends the previous target; otherwise extension is detected by content.
  void updateTarget(String source, {bool append = false}) {
    final previousSource = _source;
    final extendsTarget = append
        ? source.length >= previousSource.length
        : source.length >= previousSource.length && source.startsWith(previousSource);
    if (!extendsTarget) {
      _source = source;
      _revealedUtf16 = 0;
      _revealedGraphemes = 0;
      _credit = 0;
      _clusterEnds.clear();
      _scan.reset(0);
      _appendClusterSuffix();
    } else if (source.length > previousSource.length) {
      _source = source;
      _appendClusterSuffix();
      _reconcileRevealedBoundary();
    } else if (source != previousSource) {
      _source = source;
    }
    _scan.scan(_source);
  }

  /// Adds [dt] of reveal progress. Returns true when the cursor moved.
  bool advance(Duration dt) {
    if (_revealedUtf16 >= _source.length) {
      _credit = 0;
      return false;
    }
    var clamped = dt;
    if (clamped.isNegative) clamped = Duration.zero;
    if (clamped > pacing.maxFrameDt) clamped = pacing.maxFrameDt;
    final dtMicros = clamped.inMicroseconds;
    if (dtMicros <= 0) return false;
    final dtSeconds = dtMicros / Duration.microsecondsPerSecond;

    final backlog = _clusterEnds.length - _revealedGraphemes;
    if (backlog <= 0) {
      _credit = 0;
      return false;
    }
    final tauSeconds = pacing.catchUpTimeConstant.inMicroseconds / Duration.microsecondsPerSecond;
    final baseStep = pacing.baseGraphemesPerSecond * dtSeconds;
    final backfill = tauSeconds <= 0 ? backlog.toDouble() : backlog * (1 - math.exp(-dtSeconds / tauSeconds));
    final capStep = pacing.maxGraphemesPerSecond * dtSeconds;
    var step = math.min(capStep, baseStep + backfill);
    step = math.min(step, backlog.toDouble());
    _credit += step;

    var whole = _credit.floor();
    if (whole <= 0) return false;
    _credit -= whole;
    var advanced = false;
    while (whole > 0) {
      final released = _maybeReleaseStructural();
      if (released) {
        advanced = true;
        break;
      }
      final limit = _structuralLimit(_source);
      if (_revealedUtf16 >= limit) {
        _credit = 0;
        break;
      }
      if (_revealedGraphemes >= _clusterEnds.length) {
        _credit = 0;
        break;
      }
      final next = _clusterEnds[_revealedGraphemes];
      if (next > limit) {
        _credit = 0;
        break;
      }
      _revealedUtf16 = next;
      _revealedGraphemes += 1;
      whole -= 1;
      advanced = true;
    }
    return advanced;
  }

  /// Flushes the whole target immediately (terminal, Stop, error, bypass).
  void flush() {
    if (_revealedUtf16 != _source.length) {
      _revealedUtf16 = _source.length;
      _revealedGraphemes = _clusterEnds.length;
    }
    _credit = 0;
    _scan.reset(_revealedUtf16);
  }

  void reset() {
    _source = '';
    _revealedUtf16 = 0;
    _revealedGraphemes = 0;
    _credit = 0;
    _clusterEnds.clear();
    _scan.reset(0);
  }

  bool _maybeReleaseStructural() {
    final span = _scan.firstSpan;
    if (span == null || _revealedUtf16 < span.start) return false;
    final spanEnd = math.min(span.end, _source.length);
    if (spanEnd > _revealedUtf16) {
      _revealedGraphemes += span.graphemes;
    }
    _revealedUtf16 = spanEnd;
    _scan.releaseFirstSpan();
    _structuralReleases += 1;
    return true;
  }

  int _structuralLimit(String source) {
    final span = _scan.firstSpan;
    if (span != null) return math.min(span.start, source.length);
    final frontier = _scan.plainFrontier;
    final incomplete = _scan.incompletePlainRevealLimit;
    if (incomplete != null && incomplete > frontier) return math.min(incomplete, source.length);
    return math.min(frontier, source.length);
  }

  void _appendClusterSuffix() {
    if (_clusterEnds.isEmpty) {
      _appendClustersFrom(0);
      return;
    }
    // Recompute from the start of the trailing cluster only. An append that
    // adds a combining mark, emoji modifier, ZWJ sequence, or regional pair can
    // extend that cluster; earlier clusters are unchanged.
    final lastIndex = _clusterEnds.length - 1;
    final suffixStart = lastIndex == 0 ? 0 : _clusterEnds[lastIndex - 1];
    _clusterEnds.removeRange(lastIndex, _clusterEnds.length);
    _appendClustersFrom(suffixStart);
  }

  void _appendClustersFrom(int start) {
    var offset = start;
    for (final cluster in _source.substring(start).characters) {
      offset += cluster.length;
      _clusterEnds.add(offset);
    }
  }

  void _reconcileRevealedBoundary() {
    var count = 0;
    while (count < _clusterEnds.length && _clusterEnds[count] <= _revealedUtf16) {
      count += 1;
    }
    _revealedGraphemes = count;
  }

  static int _countGraphemes(String source, int start, int end) {
    if (end <= start) return 0;
    return source.substring(start, end).characters.length;
  }
}

/// Incremental structural lookahead over complete lines of the growing source.
///
/// It shares the fence and table syntax rules with the #530 splitter safety
/// owner and only ever scans newly finalized lines, so no tick rescans the full
/// source.
class _StructuralScan {
  int plainFrontier = 0;
  int? incompletePlainRevealLimit;
  _ScanMode _mode = _ScanMode.normal;
  int _nextScanOffset = 0;
  MarkdownFenceOpen? _fence;
  int _spanStart = 0;
  int _headerEnd = 0;
  int _headerColumns = 0;
  final List<_ConfirmedSpan> _confirmedSpans = <_ConfirmedSpan>[];
  int measuredUnits = 0;

  _ConfirmedSpan? get firstSpan =>
      _confirmedSpans.isEmpty ? null : _confirmedSpans.first;

  void reset(int offset) {
    plainFrontier = offset;
    incompletePlainRevealLimit = null;
    _mode = _ScanMode.normal;
    _nextScanOffset = offset;
    _fence = null;
    _spanStart = 0;
    _headerEnd = 0;
    _headerColumns = 0;
    _confirmedSpans.clear();
    measuredUnits = 0;
  }

  void releaseFirstSpan() {
    if (_confirmedSpans.isNotEmpty) _confirmedSpans.removeAt(0);
  }

  void _confirmSpan(String source, int start, int end) {
    final graphemes = StreamRevealBuffer._countGraphemes(source, start, end);
    measuredUnits += end - start;
    _confirmedSpans.add(
      _ConfirmedSpan(start: start, end: end, graphemes: graphemes),
    );
  }

  void scan(String source) {
    var guard = 0;
    while (guard < 100000) {
      guard += 1;
      switch (_mode) {
        case _ScanMode.normal:
          final line = _readLine(source, _nextScanOffset);
          if (line == null) {
            incompletePlainRevealLimit = source.length > plainFrontier
                ? source.length
                : null;
            return;
          }
          if (!line.terminated) {
            plainFrontier = line.start;
            _nextScanOffset = line.start;
            final content = line.content;
            if (MarkdownLineSafety.startsLikeFencePrefix(content) ||
                MarkdownLineSafety.containsTablePipe(content) ||
                content.characters.length > 1) {
              // Any multi-grapheme unterminated line could still become a
              // pipe-table header when the next chunk starts with a pipe.
              incompletePlainRevealLimit = null;
              return;
            }
            incompletePlainRevealLimit = source.length > plainFrontier
                ? source.length
                : null;
            return;
          }
          incompletePlainRevealLimit = null;
          final fence = MarkdownLineSafety.fenceOpen(line.content);
          if (fence != null) {
            plainFrontier = line.start;
            _spanStart = line.start;
            _fence = fence;
            _nextScanOffset = line.end;
            _mode = _ScanMode.fenceAwaitClose;
            continue;
          }
          if (MarkdownLineSafety.containsTablePipe(line.content)) {
            plainFrontier = line.start;
            _spanStart = line.start;
            _headerEnd = line.end;
            _headerColumns = MarkdownLineSafety.tableRowColumnCount(line.content);
            _nextScanOffset = line.end;
            _mode = _ScanMode.tableAwaitDelimiter;
            continue;
          }
          plainFrontier = line.end;
          _nextScanOffset = line.end;
          continue;
        case _ScanMode.fenceAwaitClose:
          final line = _readLine(source, _nextScanOffset);
          if (line == null || !line.terminated) return;
          if (MarkdownLineSafety.isFenceClose(line.content, _fence!)) {
            _confirmSpan(source, _spanStart, line.end);
            _mode = _ScanMode.normal;
            _fence = null;
            _nextScanOffset = line.end;
            continue;
          }
          _nextScanOffset = line.end;
          continue;
        case _ScanMode.tableAwaitDelimiter:
          final line = _readLine(source, _nextScanOffset);
          if (line == null || !line.terminated) return;
          if (MarkdownLineSafety.isTableDelimiterRow(line.content) &&
              MarkdownLineSafety.tableDelimiterColumnCount(line.content) == _headerColumns) {
            _nextScanOffset = line.end;
            _mode = _ScanMode.tableAwaitEnd;
            continue;
          }
          // Not a table: the header line is ordinary prose.
          _mode = _ScanMode.normal;
          plainFrontier = _headerEnd;
          _nextScanOffset = _headerEnd;
          continue;
        case _ScanMode.tableAwaitEnd:
          final line = _readLine(source, _nextScanOffset);
          if (line == null) return;
          if (MarkdownLineSafety.isBlank(line.content)) {
            if (!line.terminated) return;
            _confirmSpan(source, _spanStart, line.start);
            _mode = _ScanMode.normal;
            _nextScanOffset = line.start;
            continue;
          }
          if (!line.terminated) return;
          if (MarkdownLineSafety.fenceOpen(line.content) != null ||
              MarkdownLineSafety.isAtxHeading(line.content) ||
              MarkdownLineSafety.isThematicBreakLine(line.content)) {
            _confirmSpan(source, _spanStart, line.start);
            _mode = _ScanMode.normal;
            _nextScanOffset = line.start;
            continue;
          }
          _nextScanOffset = line.end;
          continue;
      }
    }
  }

  static _ScanLine? _readLine(String source, int start) {
    if (start >= source.length) return null;
    var index = start;
    while (index < source.length) {
      final code = source.codeUnitAt(index);
      if (code == 0x0A) {
        return _ScanLine(source.substring(start, index), start, index + 1, terminated: true);
      }
      if (code == 0x0D) {
        if (index + 1 >= source.length) return null;
        final next = source.codeUnitAt(index + 1);
        final end = next == 0x0A ? index + 2 : index + 1;
        return _ScanLine(source.substring(start, index), start, end, terminated: true);
      }
      index += 1;
    }
    return _ScanLine(source.substring(start), start, source.length, terminated: false);
  }
}

enum _ScanMode { normal, fenceAwaitClose, tableAwaitDelimiter, tableAwaitEnd }

class _ConfirmedSpan {
  const _ConfirmedSpan({
    required this.start,
    required this.end,
    required this.graphemes,
  });

  final int start;
  final int end;
  final int graphemes;
}

class _ScanLine {
  const _ScanLine(this.content, this.start, this.end, {required this.terminated});

  final String content;
  final int start;
  final int end;
  final bool terminated;
}
