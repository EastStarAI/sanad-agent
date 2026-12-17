import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/timeline_snapshot.dart';

void main() {
  test('nested tool payload collections are frozen at canonical ingress', () {
    final nested = <String, dynamic>{
      'path': '/original',
      'args': <int>[1, 2],
    };
    final event = CanonicalEvent(
      id: 'tool-1',
      kind: EventKind.toolCall,
      timestamp: DateTime.utc(2026, 12, 17),
      tool: <String, dynamic>{'name': 'read_file', 'input': nested},
    );
    nested['path'] = '/tampered';
    (nested['args'] as List<int>).add(3);

    final input = event.tool!['input'] as Map<String, dynamic>;
    expect(input['path'], '/original');
    expect(input['args'], [1, 2]);
    expect(() => input['path'] = 'mutated', throwsUnsupportedError);
    expect(
      () => (input['args'] as List<dynamic>).add(9),
      throwsUnsupportedError,
    );
  });

  test('fromChunks isolates caller chunks and exposes read-only chunks', () {
    final chunks = <List<int>>[
      List<int>.generate(64, (index) => index),
      <int>[64],
    ];
    final snapshot = TimelineSnapshot<int>.fromChunks(
      chunks,
      lineage: Object(),
      revision: 0,
      directoryCopyEntries: 2,
      elementCopyEntries: 65,
    );
    chunks[0].add(99);
    chunks[0][0] = 42;
    expect(snapshot.length, 65);
    expect(snapshot[0], 0);
    expect(snapshot[64], 64);
    expect(() => snapshot.chunksCopy[0].add(7), throwsUnsupportedError);
  });

  test('editor is consumed after commit and cannot mutate committed chunks', () {
    final base = TimelineSnapshot<int>.origin(lineage: Object());
    final editor = TimelineEditor<int>(base);
    editor.add(1);
    final committed = editor.commit();
    expect(committed[0], 1);
    expect(() => editor.add(2), throwsStateError);
    expect(() => committed.chunksCopy[0].add(3), throwsUnsupportedError);
    expect(committed[0], 1);
  });
}
