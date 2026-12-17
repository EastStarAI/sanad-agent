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

  /// Whether the cursor is currently held by an unproven structural candidate.
  bool get isWaitingOnSyntax =>
      hasBacklog && _revealedUtf16 >= _structuralLimit(_source);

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
    final end = _scan.confirmedSpanEnd;
    if (end == null || _revealedUtf16 < _scan.plainFrontier) return false;
    final barrier = _scan.plainFrontier;
    if (_revealedUtf16 < barrier) return false;
    final start = math.max(_revealedUtf16, barrier);
    final spanEnd = math.min(end, _source.length);
    if (spanEnd > start) {
      _revealedGraphemes += _countGraphemes(_source, start, spanEnd);
    }
    _revealedUtf16 = spanEnd;
    _scan.completeSpan(spanEnd);
    _structuralReleases += 1;
    _scan.scan(_source);
    return true;
  }

  int _structuralLimit(String source) {
    final spanEnd = _scan.confirmedSpanEnd;
    final frontier = _scan.plainFrontier;
    if (spanEnd != null) {
      if (_revealedUtf16 < frontier) return math.min(frontier, source.length);
      return math.min(spanEnd, source.length);
    }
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
  int? confirmedSpanEnd;
  int? incompletePlainRevealLimit;
  _ScanMode _mode = _ScanMode.normal;
  int _nextScanOffset = 0;
  MarkdownFenceOpen? _fence;
  int _headerEnd = 0;
  int _headerColumns = 0;

  void reset(int offset) {
    plainFrontier = offset;
    confirmedSpanEnd = null;
    incompletePlainRevealLimit = null;
    _mode = _ScanMode.normal;
    _nextScanOffset = offset;
    _fence = null;
    _headerEnd = 0;
    _headerColumns = 0;
  }

  void completeSpan(int spanEnd) {
    plainFrontier = spanEnd;
    confirmedSpanEnd = null;
    incompletePlainRevealLimit = null;
    _mode = _ScanMode.normal;
    _nextScanOffset = spanEnd;
    _fence = null;
  }

  void scan(String source) {
    var guard = 0;
    while (guard < 100000) {
      guard += 1;
      if (confirmedSpanEnd != null) return;
      switch (_mode) {
        case _ScanMode.normal:
          final line = _readLine(source, plainFrontier);
          if (line == null) {
            incompletePlainRevealLimit = source.length > plainFrontier ? source.length : null;
            return;
          }
          if (!line.terminated) {
            final content = line.content;
            if (MarkdownLineSafety.startsLikeFencePrefix(content) ||
                MarkdownLineSafety.containsTablePipe(content)) {
              incompletePlainRevealLimit = null;
              return;
            }
            incompletePlainRevealLimit = source.length > plainFrontier ? source.length : null;
            return;
          }
          incompletePlainRevealLimit = null;
          final fence = MarkdownLineSafety.fenceOpen(line.content);
          if (fence != null) {
            _fence = fence;
            _nextScanOffset = line.end;
            _mode = _ScanMode.fenceAwaitClose;
            continue;
          }
          if (MarkdownLineSafety.containsTablePipe(line.content)) {
            _headerEnd = line.end;
            _headerColumns = MarkdownLineSafety.tableRowColumnCount(line.content);
            _mode = _ScanMode.tableAwaitDelimiter;
            continue;
          }
          plainFrontier = line.end;
          continue;
        case _ScanMode.fenceAwaitClose:
          final line = _readLine(source, _nextScanOffset);
          if (line == null || !line.terminated) return;
          if (MarkdownLineSafety.isFenceClose(line.content, _fence!)) {
            confirmedSpanEnd = line.end;
            _mode = _ScanMode.normal;
            return;
          }
          _nextScanOffset = line.end;
          continue;
        case _ScanMode.tableAwaitDelimiter:
          final line = _readLine(source, _headerEnd);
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
          continue;
        case _ScanMode.tableAwaitEnd:
          final line = _readLine(source, _nextScanOffset);
          if (line == null) return;
          if (MarkdownLineSafety.isBlank(line.content)) {
            if (!line.terminated) return;
            confirmedSpanEnd = line.start;
            _mode = _ScanMode.normal;
            return;
          }
          if (!line.terminated) return;
          if (MarkdownLineSafety.fenceOpen(line.content) != null ||
              MarkdownLineSafety.isAtxHeading(line.content) ||
              MarkdownLineSafety.isThematicBreakLine(line.content)) {
            confirmedSpanEnd = line.start;
            _mode = _ScanMode.normal;
            return;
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

class _ScanLine {
  const _ScanLine(this.content, this.start, this.end, {required this.terminated});

  final String content;
  final int start;
  final int end;
  final bool terminated;
}
