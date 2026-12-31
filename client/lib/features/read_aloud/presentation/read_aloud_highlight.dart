import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/read_aloud/domain/spoken_text.dart';
import 'package:sanad_client/features/read_aloud/presentation/read_aloud_cubit.dart';

/// Paints the sentence being read behind the already laid out answer.
///
/// A new sentence repaints this one box; [child] is neither rebuilt nor laid
/// out again, and the Markdown renderer knows nothing about reading.
class ReadAloudHighlight extends StatelessWidget {
  const ReadAloudHighlight({super.key, required this.answerId, required this.child});

  final String answerId;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final sentence = context.select<ReadAloudCubit?, SpokenSentence?>(
      (cubit) => cubit?.state.answerId == answerId ? cubit?.state.sentence : null,
    );
    return _HighlightPaint(
      sentence: sentence,
      blockTexts: sentence == null ? const [] : context.read<ReadAloudCubit>().state.blockTexts,
      color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.2),
      child: child,
    );
  }
}

class _HighlightPaint extends SingleChildRenderObjectWidget {
  const _HighlightPaint({
    required this.sentence,
    required this.blockTexts,
    required this.color,
    required super.child,
  });

  final SpokenSentence? sentence;
  final List<String> blockTexts;
  final Color color;

  @override
  RenderReadAloudHighlight createRenderObject(BuildContext context) =>
      RenderReadAloudHighlight()..update(sentence, blockTexts, color);

  @override
  void updateRenderObject(BuildContext context, RenderReadAloudHighlight renderObject) =>
      renderObject.update(sentence, blockTexts, color);
}

typedef _PaintedChar = ({RenderParagraph paragraph, int offset, int unit});

class RenderReadAloudHighlight extends RenderProxyBox {
  static final _letterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);
  static final _bullet = RegExp(r'^\d+\.$');

  /// Characters that must agree before the two texts count as aligned again.
  static const _probeLength = 8;

  /// How far ahead a painted-only run (a code label, a tag) is looked past.
  static const _probeWindow = 1000;

  SpokenSentence? _sentence;
  List<String> _blockTexts = const [];
  Color _color = const Color(0x00000000);

  /// The painted place of each spoken-text character, per block, and the
  /// ranges of the current sentence. Both are kept while the paragraphs and
  /// the width stay the same, so a paint does not walk the text again.
  List<List<_PaintedChar?>>? _places;
  Map<RenderParagraph, TextRange>? _ranges;
  List<Object> _alignedFor = const [];
  bool _laidOut = true;

  void update(SpokenSentence? sentence, List<String> blockTexts, Color color) {
    if (identical(sentence, _sentence) && identical(blockTexts, _blockTexts) && color == _color) return;
    if (!identical(blockTexts, _blockTexts)) _places = null;
    _ranges = null;
    _sentence = sentence;
    _blockTexts = blockTexts;
    _color = color;
    markNeedsPaint();
  }

  @override
  void performLayout() {
    super.performLayout();
    _laidOut = true;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final rects = highlightRects();
    if (rects.isNotEmpty) {
      // One path, so overlapping boxes do not darken each other.
      final path = Path();
      for (final rect in rects) {
        // Empty where a wide table header is scrolled out of view.
        if (rect.isEmpty) continue;
        final padded = Rect.fromLTRB(rect.left - 3, rect.top, rect.right + 3, rect.bottom);
        path.addRRect(RRect.fromRectAndRadius(padded.shift(offset), const Radius.circular(6)));
      }
      context.canvas.drawPath(path, Paint()..color = _color);
    }
    super.paint(context, offset);
  }

  /// Boxes of the current sentence in this box's coordinates.
  @visibleForTesting
  List<Rect> highlightRects() => [
    for (final MapEntry(key: paragraph, value: range) in highlightRanges().entries)
      for (final box in paragraph.getBoxesForSelection(
        TextSelection(baseOffset: range.start, extentOffset: range.end),
      ))
        MatrixUtils.transformRect(paragraph.getTransformTo(this), box.toRect()).intersect(Offset.zero & size),
  ];

  /// The current sentence as one character range per painted paragraph.
  @visibleForTesting
  Map<RenderParagraph, TextRange> highlightRanges() {
    final sentence = _sentence;
    if (sentence == null) return const {};
    if (_laidOut) {
      _laidOut = false;
      final layout = <Object>[size.width];
      _paragraphs(child!, layout);
      if (!listEquals(layout, _alignedFor)) {
        _alignedFor = layout;
        _places = null;
        _ranges = null;
      }
    }
    return _ranges ??= _rangesOf(sentence);
  }

  Map<RenderParagraph, TextRange> _rangesOf(SpokenSentence sentence) {
    final places = (_places ??= _align())[sentence.blockIndex];
    final ranges = <RenderParagraph, TextRange>{};
    for (var i = sentence.start; i < sentence.end; i++) {
      final place = places[i];
      if (place == null) continue;
      final range = ranges[place.paragraph];
      ranges[place.paragraph] = TextRange(
        start: math.min(range?.start ?? place.offset, place.offset),
        end: math.max(range?.end ?? 0, place.offset + 1),
      );
    }
    return ranges.map((paragraph, range) => MapEntry(paragraph, _withPunctuation(paragraph, range)));
  }

  static void _paragraphs(RenderObject node, List<Object> out) {
    if (node is RenderParagraph) {
      out.addAll([node, node.text]);
    }
    node.visitChildren((child) => _paragraphs(child, out));
  }

  /// Takes in the marks attached to the sentence, such as its final stop.
  static TextRange _withPunctuation(RenderParagraph paragraph, TextRange range) {
    final text = _plainText(paragraph);
    bool isMark(int i) => text[i].trim().isNotEmpty && !_letterOrDigit.hasMatch(text[i]);
    var (start, end) = (range.start, range.end);
    while (start > 0 && isMark(start - 1)) {
      start--;
    }
    while (end < text.length && isMark(end)) {
      end++;
    }
    return TextRange(start: start, end: end);
  }

  static String _plainText(RenderParagraph paragraph) => paragraph.text.toPlainText(includeSemanticsLabels: false);

  static bool _counts(int unit) => unit < 0x80
      ? (unit >= 0x30 && unit <= 0x39) || (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)
      : _letterOrDigit.hasMatch(String.fromCharCode(unit));

  /// Walks the spoken texts and the painted characters together.
  ///
  /// Only letters and digits are compared, because the renderer changes
  /// spaces and marks. Where one side has a run the other lacks, a short probe
  /// finds the place where both continue.
  List<List<_PaintedChar?>> _align() {
    final painted = <_PaintedChar>[];
    _collect(child!, painted);
    final paintedUnits = String.fromCharCodes(painted.map((char) => char.unit));

    final places = [for (final text in _blockTexts) List<_PaintedChar?>.filled(text.length, null)];
    final spoken = <({int block, int offset})>[];
    final spokenUnits = StringBuffer();
    for (var block = 0; block < _blockTexts.length; block++) {
      final text = _blockTexts[block];
      for (var i = 0; i < text.length; i++) {
        if (!_counts(text.codeUnitAt(i))) continue;
        spoken.add((block: block, offset: i));
        spokenUnits.writeCharCode(text.codeUnitAt(i));
      }
    }
    final units = spokenUnits.toString();
    var next = 0;
    var aligned = true;
    for (var i = 0; i < spoken.length && next < painted.length; i++) {
      if (!aligned || units.codeUnitAt(i) != paintedUnits.codeUnitAt(next)) {
        final window = paintedUnits.substring(next, math.min(next + _probeWindow, paintedUnits.length));
        final found = window.indexOf(units.substring(i, math.min(i + _probeLength, units.length)));
        aligned = found >= 0;
        if (!aligned) continue;
        next += found;
      }
      places[spoken[i].block][spoken[i].offset] = painted[next++];
    }
    return places;
  }

  static void _collect(RenderObject node, List<_PaintedChar> out) {
    if (node is! RenderParagraph) {
      node.visitChildren((child) => _collect(child, out));
      return;
    }
    final text = _plainText(node);
    if (_bullet.hasMatch(text)) return;
    final inline = <RenderObject>[];
    node.visitChildren(inline.add);
    var nextInline = 0;
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit == PlaceholderSpan.placeholderCodeUnit && nextInline < inline.length) {
        _collect(inline[nextInline++], out);
      } else if (_counts(unit)) {
        out.add((paragraph: node, offset: i, unit: unit));
      }
    }
  }
}
