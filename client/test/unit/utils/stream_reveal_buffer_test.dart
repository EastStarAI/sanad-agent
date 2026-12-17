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
      var delivered = 0;
      var source = '';
      var maxLag = 0;
      for (var frame = 0; frame < 240; frame += 1) {
        if (frame % 3 == 0 && deliveredChunks < totalChunks) {
          deliveredChunks += 1;
          source += chunk;
          delivered = source.length;
          buffer.updateTarget(source, append: delivered > chunk.length);
        }
        buffer.advance(_frame);
        final lag = delivered - buffer.revealedUtf16;
        if (lag > maxLag) maxLag = lag;
      }
      expect(delivered, total);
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

  group('StreamRevealBuffer structural lookahead', () {
    test('releases a confirmed fenced block whole, never character by character', () {
      const prose = 'para\n';
      const fence = '```dart\nline one\nline two\n```\n';
      final buffer = StreamRevealBuffer(pacing: const StreamRevealPacing(baseGraphemesPerSecond: 4000))
        ..updateTarget('$prose$fence\$after\n');

      final offsets = <int>[];
      for (var i = 0; i < 20 && buffer.hasBacklog; i += 1) {
        buffer.advance(const Duration(milliseconds: 16));
        offsets.add(buffer.revealedUtf16);
      }
      expect(offsets.last, ('$prose$fence\$after\n').length);
      final fenceEnd = prose.length + fence.length;
      expect(offsets.contains(fenceEnd), isTrue, reason: 'must release the whole fence');
      expect(
        offsets.any((o) => o > prose.length && o < fenceEnd),
        isFalse,
        reason: 'must not reveal inside the fence',
      );
      expect(buffer.structuralReleases, 1);
    });

    test('holds an unclosed fence until close or terminal flush', () {
      final buffer = StreamRevealBuffer(pacing: const StreamRevealPacing(baseGraphemesPerSecond: 100000))
        ..updateTarget('para\n```dart\ncode');
      for (var i = 0; i < 5; i += 1) {
        buffer.advance(const Duration(milliseconds: 16));
      }
      expect(buffer.revealedUtf16, 'para\n'.length, reason: 'incomplete open fence holds its line start');

      buffer.flush();
      expect(buffer.revealedUtf16, 'para\n```dart\ncode'.length);
      expect(buffer.revealedUtf16, greaterThan(0));
    });

    test('holds split fence markers until the line completes', () {
      final buffer = StreamRevealBuffer(pacing: const StreamRevealPacing(baseGraphemesPerSecond: 100000))
        ..updateTarget('para\n``');
      for (var i = 0; i < 4; i += 1) {
        buffer.advance(const Duration(milliseconds: 16));
      }
      expect(buffer.revealedUtf16, 'para\n'.length);

      buffer.updateTarget('para\n```dart\ncode\n``');
      for (var i = 0; i < 4; i += 1) {
        buffer.advance(const Duration(milliseconds: 16));
      }
      expect(buffer.revealedUtf16, 'para\n'.length);

      buffer.updateTarget('para\n```dart\ncode\n```\n');
      for (var i = 0; i < 10; i += 1) {
        buffer.advance(const Duration(milliseconds: 16));
      }
      expect(buffer.revealedUtf16, 'para\n```dart\ncode\n```\n'.length);
    });

    test('holds a candidate table header until its delimiter arrives, then releases the table whole', () {
      final buffer = StreamRevealBuffer(pacing: const StreamRevealPacing(baseGraphemesPerSecond: 100000))
        ..updateTarget('intro\n| a | b |');
      for (var i = 0; i < 4; i += 1) {
        buffer.advance(const Duration(milliseconds: 16));
      }
      expect(buffer.revealedUtf16, 'intro\n'.length);

      const table = '| a | b |\n| --- | --- |\n| 1 | 2 |\n';
      buffer.updateTarget('intro\n$table');
      for (var i = 0; i < 4; i += 1) {
        buffer.advance(const Duration(milliseconds: 16));
      }
      expect(buffer.revealedUtf16, 'intro\n'.length, reason: 'rows end only at a blank line');

      buffer.updateTarget('intro\n$table\nafter\n');
      final offsets = <int>[];
      for (var i = 0; i < 20 && buffer.hasBacklog; i += 1) {
        buffer.advance(const Duration(milliseconds: 16));
        offsets.add(buffer.revealedUtf16);
      }
      final tableEnd = 'intro\n$table'.length;
      expect(offsets.contains(tableEnd), isTrue);
      expect(
        offsets.any((o) => o > 'intro\n'.length && o < tableEnd),
        isFalse,
        reason: 'must not reveal inside a confirmed table',
      );
      expect(buffer.structuralReleases, 1);
    });

    test('split before the first pipe keeps the table header uncommitted', () {
      final buffer = StreamRevealBuffer(
        pacing: const StreamRevealPacing(baseGraphemesPerSecond: 100000),
      )..updateTarget('Name');
      final beforePipe = _advanceUntilIdle(buffer);
      expect(beforePipe.every((offset) => offset == 0), isTrue);
      expect(buffer.revealedUtf16, 0, reason: 'a pipe-less header prefix may become a table');

      buffer.updateTarget(
        'Name | Value\n--- | ---\nA | B\n\n',
        append: true,
      );
      final offsets = _advanceUntilIdle(buffer);
      const tableEnd = 'Name | Value\n--- | ---\nA | B\n'.length;
      expect(offsets.contains(tableEnd), isTrue);
      expect(offsets.any((offset) => offset > 0 && offset < tableEnd), isFalse);

      final flushing = StreamRevealBuffer(
        pacing: const StreamRevealPacing(baseGraphemesPerSecond: 100000),
      )..updateTarget('Name');
      flushing.updateTarget('Name | Value\n--- | ---\nA | B', append: true);
      flushing.flush();
      expect(flushing.revealedUtf16, 'Name | Value\n--- | ---\nA | B'.length);
    });

    test('holds a one-grapheme pipe-less header prefix uncommitted', () {
      final buffer = StreamRevealBuffer(
        pacing: const StreamRevealPacing(baseGraphemesPerSecond: 100000),
      )..updateTarget('A');
      final beforePipe = _advanceUntilIdle(buffer);
      expect(beforePipe.every((offset) => offset == 0), isTrue);
      expect(buffer.revealedUtf16, 0, reason: 'a one-grapheme header prefix may become a table');

      buffer.updateTarget(
        'A | B\n--- | ---\nX | Y\n\n',
        append: true,
      );
      final offsets = _advanceUntilIdle(buffer);
      const tableEnd = 'A | B\n--- | ---\nX | Y\n'.length;
      expect(offsets.contains(tableEnd), isTrue);
      expect(offsets.any((offset) => offset > 0 && offset < tableEnd), isFalse);

      final flushing = StreamRevealBuffer(
        pacing: const StreamRevealPacing(baseGraphemesPerSecond: 100000),
      )..updateTarget('A');
      flushing.updateTarget('A | B\n--- | ---\nX | Y', append: true);
      flushing.flush();
      expect(flushing.revealedUtf16, 'A | B\n--- | ---\nX | Y'.length);
    });

    test('prepares large structural span counts before the release tick', () {
      final prefix = '${List.generate(400, (index) => 'prefix line $index').join('\n')}\n';
      final fence = '```dart\n${List.generate(400, (index) => 'line $index').join('\n')}\n```\n';
      const after = 'tail line\n';
      final buffer = StreamRevealBuffer(
        pacing: const StreamRevealPacing(baseGraphemesPerSecond: 100000),
      )..updateTarget(prefix);
      _advanceUntilIdle(buffer);
      expect(buffer.revealedUtf16, prefix.length);

      buffer.updateTarget('$prefix$fence$after', append: true);
      final measuredAtTarget = buffer.structuralMeasurementUnits;
      expect(measuredAtTarget, greaterThanOrEqualTo(fence.length));

      for (var i = 0; i < 20 && buffer.hasBacklog; i += 1) {
        buffer.advance(const Duration(milliseconds: 16));
        expect(
          buffer.structuralMeasurementUnits,
          measuredAtTarget,
          reason: 'release ticks use the precomputed span count',
        );
      }
      expect(buffer.structuralReleases, 1);
      expect(buffer.revealedUtf16, '$prefix$fence$after'.length);
    });

    test('prose followed by a non-delimiter line is not a table and resumes pacing', () {
      final buffer = StreamRevealBuffer(pacing: const StreamRevealPacing(baseGraphemesPerSecond: 400))
        ..updateTarget('intro\nnot | a table');
      for (var i = 0; i < 6; i += 1) {
        buffer.advance(const Duration(milliseconds: 16));
      }
      expect(buffer.revealedUtf16, 'intro\n'.length);

      buffer.updateTarget('intro\nnot | a table\nordinary prose line\n');
      final offsets = _advanceUntilIdle(buffer);
      expect(buffer.structuralReleases, 0);
      expect(offsets.any((o) => o > 'intro\n'.length), isTrue);
      expect(buffer.revealedUtf16, 'intro\nnot | a table\nordinary prose line\n'.length);
    });
  });
}
