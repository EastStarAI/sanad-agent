import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/utils/stream_reveal_buffer.dart';

const _frame = Duration(microseconds: 16667);

List<int> _advanceUntilIdle(StreamRevealBuffer buffer, {int maxFrames = 400}) {
  final offsets = <int>[];
  for (var i = 0; i < maxFrames; i += 1) {
    buffer.advance(_frame);
    if (offsets.isEmpty || offsets.last != buffer.revealedUtf16) {
      offsets.add(buffer.revealedUtf16);
    }
    if (!buffer.hasBacklog) break;
  }
  return offsets;
}

void main() {
  group('StreamRevealBuffer pacing', () {
    test('carries fractional grapheme credit at 60 Hz', () {
      const slowCatchUp = StreamRevealPacing(catchUpTimeConstant: Duration(seconds: 100));
      final buffer = StreamRevealBuffer(pacing: slowCatchUp)..updateTarget('abcdefghij\n');
      final offsets = <int>[];
      for (var i = 0; i < 8; i += 1) {
        buffer.advance(const Duration(milliseconds: 16));
        offsets.add(buffer.revealedUtf16);
      }

      // ~0.64 graphemes per frame: no whole grapheme on frame one, progression afterwards.
      expect(offsets.first, 0);
      expect(offsets.last, greaterThanOrEqualTo(2));
      expect(offsets, isNot(isEmpty));
      expect(buffer.revealedUtf16, lessThanOrEqualTo(11));
    });

    test('clamps a long dt to the configured maximum frame budget', () {
      final buffer = StreamRevealBuffer()..updateTarget('${'a' * 400}\n');

      buffer.advance(const Duration(seconds: 10));

      final cap = (StreamRevealPacing.standard.maxGraphemesPerSecond *
              StreamRevealPacing.standard.maxFrameDt.inMicroseconds /
              Duration.microsecondsPerSecond)
          .ceil();
      expect(buffer.revealedUtf16, greaterThan(0));
      expect(buffer.revealedUtf16, lessThanOrEqualTo(cap));
    });

    test('catches up deterministically after a pause without passing the target', () {
      final buffer = StreamRevealBuffer()..updateTarget('${'b' * 400}\n');

      final first = _advanceUntilIdle(buffer, maxFrames: 400);
      expect(buffer.revealedUtf16, 401);
      expect(buffer.hasBacklog, isFalse);
      expect(first.last, 401);
      expect(first, orderedEquals(List<int>.from(first)..sort()));

      // Paused frames never pass the target and do not bank credit.
      for (var i = 0; i < 30; i += 1) {
        buffer.advance(const Duration(milliseconds: 100));
      }
      expect(buffer.revealedUtf16, 401);

      buffer.updateTarget('${'b' * 400}\nc', append: true);
      buffer.advance(const Duration(milliseconds: 16));
      expect(buffer.revealedUtf16, 401, reason: 'idle frames must not bank credit');
    });

    test('does not bank credit while idle', () {
      final buffer = StreamRevealBuffer();
      for (var i = 0; i < 60; i += 1) {
        buffer.advance(_frame);
      }
      buffer.updateTarget('xyz');

      buffer.advance(const Duration(milliseconds: 16));
      expect(buffer.revealedUtf16, 0);
    });

    test('a replacement target resets the lineage cursor', () {
      final buffer = StreamRevealBuffer(pacing: const StreamRevealPacing(baseGraphemesPerSecond: 4000))
        ..updateTarget('first line of text\n');
      _advanceUntilIdle(buffer);
      expect(buffer.revealedUtf16, 'first line of text\n'.length);

      buffer.updateTarget('new\n');
      expect(buffer.revealedUtf16, 0);
      _advanceUntilIdle(buffer);
      expect(buffer.revealedUtf16, 'new\n'.length);
    });

    test('fixed-fixture sub-cap arrivals stay inside the declared lag bound', () {
      final buffer = StreamRevealBuffer();
      const chunk = 'xxxx\n';
      const totalChunks = 40;
      const total = totalChunks * chunk.length;
      var deliveredChunks = 0;
      var source = '';
      var maxLag = 0;
      for (var frame = 0; frame < 240; frame += 1) {
        if (frame % 3 == 0 && deliveredChunks < totalChunks) {
          deliveredChunks += 1;
          source += chunk;
          buffer.updateTarget(source, append: source.length > chunk.length);
        }
        buffer.advance(_frame);
        final lag = source.length - buffer.revealedUtf16;
        if (lag > maxLag) maxLag = lag;
      }
      expect(source.length, total);
      expect(buffer.revealedUtf16, total);
      expect(maxLag, lessThanOrEqualTo(StreamRevealPacing.standard.maxExpectedLagGraphemes));
    });
  });

  group('StreamRevealBuffer graphemes', () {
    test('never splits surrogate pairs, combining marks, or ZWJ emoji', () {
      const source = 'a\u0301b👨‍👩‍👧‍👦c\n';
      final buffer = StreamRevealBuffer(pacing: const StreamRevealPacing(baseGraphemesPerSecond: 100000))
        ..updateTarget(source);
      final offsets = <int>[];
      for (var i = 0; i < 20 && buffer.hasBacklog; i += 1) {
        buffer.advance(const Duration(milliseconds: 16));
        offsets.add(buffer.revealedUtf16);
      }

      expect(offsets.last, source.length);
      const boundaries = <int>{0, 2, 3, 14, 15, 16};
      for (final offset in offsets) {
        expect(boundaries.contains(offset), isTrue, reason: 'offset $offset split a cluster');
      }
    });

    test('late combining mark reconciles an already revealed boundary during a pause', () {
      final buffer = StreamRevealBuffer(
        pacing: const StreamRevealPacing(baseGraphemesPerSecond: 100000),
      )..updateTarget('e');
      buffer.flush();
      expect(buffer.revealedUtf16, 1);
      buffer.updateTarget('e\u0301\n', append: true);
      expect(buffer.targetGraphemes, 2);
      expect(buffer.revealedUtf16, 1);
      for (var i = 0; i < 10 && buffer.hasBacklog; i += 1) {
        buffer.advance(const Duration(milliseconds: 25));
      }
      expect(buffer.revealedUtf16, 3);
      expect(buffer.revealedGraphemes, 2);
    });

    test('Arabic combining mark never exposes the base without its mark', () {
      const source = 'بَ\n';
      final buffer = StreamRevealBuffer(
        pacing: const StreamRevealPacing(baseGraphemesPerSecond: 40),
      )..updateTarget(source);
      final seen = <int>{};
      for (var i = 0; i < 20 && buffer.hasBacklog; i += 1) {
        buffer.advance(const Duration(milliseconds: 25));
        seen.add(buffer.revealedUtf16);
      }
      expect(seen.contains(1), isFalse, reason: 'base must not split before the Arabic mark');
      expect(buffer.revealedUtf16, source.length);
      expect(buffer.revealedGraphemes, 2);
    });
  });

  group('StreamRevealBuffer progressive structural content', () {
    test('reveals fenced code and pipe table grapheme by grapheme without holding', () {
      const source =
          'intro\n\n'
          '```dart\n'
          'line one\n'
          'line two\n'
          '```\n\n'
          '| A | B |\n'
          '| --- | --- |\n'
          '| one | two |\n\n';
      final buffer = StreamRevealBuffer(
        pacing: const StreamRevealPacing(baseGraphemesPerSecond: 100000),
      )..updateTarget(source);
      final offsets = _advanceUntilIdle(buffer);
      expect(offsets.last, source.length);

      final fenceStart = source.indexOf('```dart');
      final fenceBodyEnd = source.indexOf('```\n', fenceStart + 1);
      final tableStart = source.indexOf('| A | B |');
      expect(
        offsets.any((offset) => offset > fenceStart && offset < fenceBodyEnd),
        isTrue,
        reason: 'fenced code must reveal progressively inside its span',
      );
      expect(
        offsets.any((offset) => offset > tableStart && offset < source.length),
        isTrue,
        reason: 'pipe table must reveal progressively inside its span',
      );
    });

    test('does not hold an unclosed fence or candidate table header', () {
      const source = 'para\n```dart\ncode\n| A | B |';
      final buffer = StreamRevealBuffer(
        pacing: const StreamRevealPacing(baseGraphemesPerSecond: 100000),
      )..updateTarget(source);
      final offsets = _advanceUntilIdle(buffer);
      expect(offsets.last, source.length);
      expect(offsets.any((offset) => offset > 'para\n'.length), isTrue);
    });
  });
}
