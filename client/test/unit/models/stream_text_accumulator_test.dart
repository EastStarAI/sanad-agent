import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';

void main() {
  group('StreamTextView.prefix', () {
    test('returns an exact buffered prefix view of the same buffer', () {
      final accumulator = StreamTextAccumulator()..append('Hello world');
      final latest = accumulator.view;

      final prefix = latest.prefix(5);

      expect(prefix.isBuffered, isTrue);
      expect(identical(prefix.buffer, latest.buffer), isTrue);
      expect(prefix.end, 5);
      expect(prefix.length, 5);
      expect(prefix.materialize(), 'Hello');
      expect(prefix.equalsText('Hello'), isTrue);
      expect(prefix.isPrefixOf('Hello world'), isTrue);
    });

    test('prefix reads an older end while the shared buffer keeps growing', () {
      final accumulator = StreamTextAccumulator()..append('Hello');
      final older = accumulator.view.prefix(3);
      accumulator.append(' world');

      expect(older.materialize(), 'Hel');
      expect(older.end, 3);
      expect(accumulator.view.materialize(), 'Hello world');
    });

    test('full-length prefix returns the identical view', () {
      final view = StreamTextView.plain('abc');
      expect(identical(view.prefix(3), view), isTrue);
    });

    test('plain views return a plain prefix', () {
      final view = StreamTextView.plain('Hello');
      final prefix = view.prefix(2);

      expect(prefix.isBuffered, isFalse);
      expect(prefix.end, 2);
      expect(prefix.materialize(), 'He');
    });

    test('rejects out-of-range UTF-16 lengths', () {
      final view = StreamTextView.plain('abc');
      expect(() => view.prefix(-1), throwsRangeError);
      expect(() => view.prefix(4), throwsRangeError);
    });

    test('counts a prefix materialization as a reader join', () {
      final accumulator = StreamTextAccumulator()..append('Hello world');
      final view = accumulator.view;
      final before = view.materializationCount;

      final prefix = view.prefix(5);

      expect(prefix.materializationCount, before);
      expect(prefix.materialize(), 'Hello');
      expect(prefix.materializationCount, before + 1);
    });
  });
}
