import 'dart:math' as math;

// ignore: depend_on_referenced_packages
import 'package:characters/characters.dart';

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
/// publishes anything itself. Every content type, including fenced code blocks
/// and pipe tables, reveals uniformly grapheme by grapheme.
class StreamRevealBuffer {
  StreamRevealBuffer({this.pacing = StreamRevealPacing.standard});

  final StreamRevealPacing pacing;

  String _source = '';
  int _revealedUtf16 = 0;
  int _revealedGraphemes = 0;
  double _credit = 0;
  final List<int> _clusterEnds = <int>[];

  int get revealedUtf16 => _revealedUtf16;
  int get targetUtf16 => _source.length;
  int get targetGraphemes => _clusterEnds.length;
  int get revealedGraphemes => _revealedGraphemes;
  bool get hasBacklog => _revealedUtf16 < _source.length;
  int get creditMicros => (_credit * 1000000).round();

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
      _appendClusterSuffix();
    } else if (source.length > previousSource.length) {
      _source = source;
      _appendClusterSuffix();
      _reconcileRevealedBoundary();
    } else if (source != previousSource) {
      _source = source;
    }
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

    final whole = _credit.floor();
    if (whole <= 0) return false;
    _credit -= whole;
    final take = math.min(whole, backlog);
    if (take <= 0) {
      _credit = 0;
      return false;
    }
    _revealedGraphemes += take;
    _revealedUtf16 = _clusterEnds[_revealedGraphemes - 1];
    if (_revealedGraphemes >= _clusterEnds.length) {
      _credit = 0;
    }
    return true;
  }

  /// Flushes the whole target immediately (terminal, Stop, error, bypass).
  void flush() {
    if (_revealedUtf16 != _source.length) {
      _revealedUtf16 = _source.length;
      _revealedGraphemes = _clusterEnds.length;
    }
    _credit = 0;
  }

  void reset() {
    _source = '';
    _revealedUtf16 = 0;
    _revealedGraphemes = 0;
    _credit = 0;
    _clusterEnds.clear();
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
}
