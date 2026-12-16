import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_state.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';

const int _chunkSize = 4096;
const int _largeChunkCount = 512; // 2 MiB in 4 KiB deltas.

String _chunk(int index) {
  final prefix = index.toString().padLeft(8, '0');
  final body = 'abcdefghijklmnopqrstuvwxyz0123456789' * ((_chunkSize - prefix.length) ~/ 36 + 1);
  return prefix + body.substring(0, _chunkSize - prefix.length);
}

CanonicalEvent _thinking(
  String text, {
  String id = 'thinking-1',
  EventStatus status = EventStatus.running,
  bool isSnapshot = false,
}) {
  return CanonicalEvent(
    id: id,
    kind: EventKind.thinking,
    status: status,
    text: text,
    timestamp: DateTime.utc(2026, 12, 1),
    sessionId: 'session-1',
    runId: 'run-1',
    modelStepId: 'step-1',
    isSnapshot: isSnapshot,
  );
}

CanonicalEvent _answer(
  String text, {
  String id = 'answer-1',
  EventStatus status = EventStatus.running,
}) {
  return CanonicalEvent(
    id: id,
    kind: EventKind.finalAnswer,
    status: status,
    text: text,
    timestamp: DateTime.utc(2026, 12, 1),
    sessionId: 'session-1',
    runId: 'run-1',
    modelStepId: 'step-1',
  );
}

String _referenceMerge(
  String existing,
  String incoming,
  ThinkingStreamMode mode,
) {
  switch (mode) {
    case ThinkingStreamMode.delta:
      return existing + incoming;
    case ThinkingStreamMode.snapshot:
      return incoming.isNotEmpty ? incoming : existing;
    case ThinkingStreamMode.auto:
      if (incoming.isEmpty) return existing;
      if (existing.isEmpty) return incoming;
      if (incoming == existing) return existing;
      if (incoming.startsWith(existing)) return incoming;
      return existing + incoming;
  }
}

void main() {
  group('StreamTextAccumulator', () {
    test('materializes only on read and caches per accumulated length', () {
      final accumulator = StreamTextAccumulator()
        ..append('ab')
        ..append('cd');
      expect(accumulator.length, 4);
      expect(accumulator.materializationCount, 0);

      final first = accumulator.materialize();
      expect(first, 'abcd');
      expect(accumulator.materializationCount, 1);
      expect(identical(accumulator.materialize(), first), isTrue);
      expect(accumulator.materializationCount, 1);

      accumulator.append('ef');
      expect(accumulator.materializationCount, 1);
      expect(accumulator.materialize(), 'abcdef');
      expect(accumulator.materializationCount, 2);
    });

    test('replace invalidates the cache even at the same length', () {
      final accumulator = StreamTextAccumulator('wxyz');
      expect(accumulator.materialize(), 'wxyz');
      expect(accumulator.materializationCount, 1);
      accumulator.replace('abcd');
      expect(accumulator.materialize(), 'abcd');
      expect(accumulator.materializationCount, 2);
    });

    test('empty append keeps the cached string', () {
      final accumulator = StreamTextAccumulator('seed');
      final first = accumulator.materialize();
      accumulator.append('');
      expect(identical(accumulator.materialize(), first), isTrue);
      expect(accumulator.materializationCount, 1);
    });

    test('equality and prefix checks scan segments without materializing', () {
      final accumulator = StreamTextAccumulator()
        ..append('ab')
        ..append('cd');
      expect(accumulator.equalsText('abcd'), isTrue);
      expect(accumulator.equalsText('abce'), isFalse);
      expect(accumulator.isPrefixOf('abcdef'), isTrue);
      expect(accumulator.isPrefixOf('abx'), isFalse);
      expect(accumulator.isPrefixOf('abc'), isFalse);
      expect(accumulator.materializationCount, 0);
    });
  });

  test(
    '2 MiB in 4 KiB deltas accumulates linearly and byte-identically in every mode',
    () {
      final chunks = List<String>.generate(_largeChunkCount, _chunk);
      for (final mode in ThinkingStreamMode.values) {
        final state = ConversationState(thinkingStreamMode: mode);
        final stopwatch = Stopwatch()..start();
        for (final chunk in chunks) {
          state.apply(_thinking(chunk));
        }
        stopwatch.stop();
        final expected = mode == ThinkingStreamMode.snapshot ? chunks.last : chunks.join();
        final buffered = state.events.single.streamTextAccumulator;
        expect(
          buffered,
          isNotNull,
          reason: '${mode.name} keeps streamed text buffered',
        );
        expect(
          buffered!.materializationCount,
          0,
          reason: '${mode.name} never materializes while appending',
        );
        expect(buffered.length, expected.length);
        expect(
          stopwatch.elapsed,
          lessThan(const Duration(seconds: 5)),
          reason: '${mode.name} linear-work guard',
        );

        final event = state.events.single;
        final firstRead = event.text;
        expect(firstRead.length, expected.length);
        expect(firstRead, expected);
        expect(event.streamTextAccumulator!.materializationCount, 1);
        expect(identical(event.text, firstRead), isTrue);
        expect(event.streamTextAccumulator!.materializationCount, 1);
      }
    },
  );

  group('ConversationState lazy stream materialization', () {
    test('appending deltas never materializes until a consumer reads text', () {
      final chunks = List<String>.generate(128, _chunk);
      final state = ConversationState(
        thinkingStreamMode: ThinkingStreamMode.delta,
      );
      for (final chunk in chunks) {
        state.apply(_thinking(chunk));
      }
      final events = state.events;
      final event = events.single;
      expect(event.streamTextAccumulator, isNotNull);
      expect(event.streamTextAccumulator!.materializationCount, 0);

      final firstRead = events.single.text;
      expect(firstRead, chunks.join());
      expect(event.streamTextAccumulator!.materializationCount, 1);
      expect(identical(events.single.text, firstRead), isTrue);
      expect(event.streamTextAccumulator!.materializationCount, 1);

      state.apply(_thinking('tail'));
      final afterTail = state.events.single;
      expect(afterTail.streamTextAccumulator!.materializationCount, 1);
      expect(afterTail.text, '${chunks.join()}tail');
      expect(afterTail.streamTextAccumulator!.materializationCount, 2);
    });

    test('final answer deltas stay lazy until read', () {
      final state = ConversationState();
      state.apply(_answer('first '));
      state.apply(_answer('second '));
      state.apply(_answer('third'));
      final event = state.events.single;
      expect(event.streamTextAccumulator, isNotNull);
      expect(event.streamTextAccumulator!.materializationCount, 0);
      expect(event.text, 'first second third');
      expect(event.streamTextAccumulator!.materializationCount, 1);
    });

    test('auto mode equality and prefix checks do not materialize', () {
      final state = ConversationState(
        thinkingStreamMode: ThinkingStreamMode.auto,
      );
      state.apply(_thinking('A'));
      state.apply(_thinking('AB')); // cumulative snapshot (prefix)
      state.apply(_thinking('AB')); // duplicate equality
      state.apply(_thinking('ABxx')); // cumulative snapshot
      state.apply(_thinking('XY')); // equal length, different content
      final event = state.events.single;
      expect(event.streamTextAccumulator, isNotNull);
      expect(event.streamTextAccumulator!.materializationCount, 0);
      expect(event.text, 'ABxxXY');
      expect(event.streamTextAccumulator!.materializationCount, 1);
    });
  });

  group('ConversationState merge parity', () {
    test('every mode matches the historical string merge sequence', () {
      const sequence = <String>[
        '',
        'A',
        'AB',
        'AB',
        'AB!',
        '**',
        '**bold**',
        '**bold**!',
        'x',
        '',
        '**bold**!x',
        '**bold**!xy',
      ];
      for (final mode in ThinkingStreamMode.values) {
        final state = ConversationState(thinkingStreamMode: mode);
        var expected = '';
        for (final incoming in sequence) {
          state.apply(_thinking(incoming));
          expected = _referenceMerge(expected, incoming, mode);
          expect(
            state.events.single.text,
            expected,
            reason: '${mode.name} after incoming "$incoming"',
          );
        }
      }
    });

    test('snapshot adoption replaces exactly, including empty snapshots', () {
      final state = ConversationState(
        thinkingStreamMode: ThinkingStreamMode.delta,
      );
      state.apply(_thinking('part1'));
      state.apply(_thinking('part2'));
      state.apply(_thinking('SNAP', isSnapshot: true));

      final snapEvent = state.events.single;
      expect(snapEvent.streamTextAccumulator, isNull);
      expect(snapEvent.text, 'SNAP');

      state.apply(_thinking('!'));
      expect(state.events.single.text, 'SNAP!');

      state.apply(_thinking('', isSnapshot: true));
      expect(state.events.single.text, '');
      state.apply(_thinking('next'));
      expect(state.events.single.text, 'next');
    });

    test('finalize keeps accumulated text on empty and replaces on non-empty', () {
      final thinking = ConversationState(
        thinkingStreamMode: ThinkingStreamMode.delta,
      );
      thinking.apply(_thinking('acc'));
      thinking.apply(_thinking('umulated'));
      final beforeDone = thinking.events.single;
      expect(beforeDone.streamTextAccumulator, isNotNull);
      expect(beforeDone.streamTextAccumulator!.materializationCount, 0);

      thinking.apply(_thinking('', status: EventStatus.done));
      expect(thinking.events.single.status, EventStatus.done);
      expect(thinking.events.single.text, 'accumulated');
      expect(thinking.events.single.streamTextAccumulator, isNotNull);

      thinking.apply(
        _thinking('Final thought', status: EventStatus.done),
      );
      expect(thinking.events.single.text, 'Final thought');
      expect(thinking.events.single.streamTextAccumulator, isNull);
    });

    test('final answer appends while running and finalizes without double append', () {
      final answer = ConversationState();
      answer.apply(_answer('A'));
      answer.apply(_answer('B'));
      expect(answer.events.single.text, 'AB');

      answer.apply(_answer('', status: EventStatus.done));
      expect(answer.events.single.text, 'AB');
      expect(answer.events.single.status, EventStatus.done);

      answer.apply(_answer('Done', status: EventStatus.done));
      expect(answer.events.single.text, 'Done');
      expect(answer.events.single.streamTextAccumulator, isNull);
    });

    test('thinking and final answer streams keep independent accumulators', () {
      final state = ConversationState(
        thinkingStreamMode: ThinkingStreamMode.delta,
      );
      state.apply(_thinking('think '));
      state.apply(_answer('answer '));
      state.apply(_thinking('more'));
      state.apply(_answer('more'));

      final thinking = state.events.firstWhere(
        (event) => event.kind == EventKind.thinking,
      );
      final answer = state.events.firstWhere(
        (event) => event.kind == EventKind.finalAnswer,
      );
      expect(thinking.text, 'think more');
      expect(answer.text, 'answer more');
      expect(
        identical(
          thinking.streamTextAccumulator,
          answer.streamTextAccumulator,
        ),
        isFalse,
      );
      expect(thinking.streamTextAccumulator!.materializationCount, 1);
      expect(answer.streamTextAccumulator!.materializationCount, 1);
    });

    test('completing a thinking step preserves its lazy accumulator', () {
      final state = ConversationState(
        thinkingStreamMode: ThinkingStreamMode.delta,
      );
      state.apply(_thinking('step '));
      state.apply(_thinking('text'));
      state.apply(
        CanonicalEvent(
          id: 'tool-1',
          kind: EventKind.toolCall,
          status: EventStatus.running,
          timestamp: DateTime.utc(2026, 12, 1),
          sessionId: 'session-1',
          runId: 'run-1',
          modelStepId: 'step-1',
          toolCallId: 'call-1',
          tool: const {'name': 'shell_execute'},
        ),
      );

      final thinking = state.events.firstWhere(
        (event) => event.kind == EventKind.thinking,
      );
      expect(thinking.status, EventStatus.done);
      expect(thinking.streamTextAccumulator, isNotNull);
      expect(thinking.streamTextAccumulator!.materializationCount, 0);
      expect(thinking.text, 'step text');
      expect(thinking.streamTextAccumulator!.materializationCount, 1);
    });
  });
}
