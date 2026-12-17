import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/timeline_snapshot.dart';

void main() {
  TimelineSnapshot<int> snapshot(int length, {Object? lineage, int revision = 0}) {
    return TimelineSnapshot<int>.fromList(
      List<int>.generate(length, (index) => index),
      lineage: lineage ?? Object(),
      revision: revision,
    );
  }

  test('structural operations copy only directory refs and touched chunk elements', () {
    for (final size in [64, 65, 128, 400, 640, 1000]) {
      final base = snapshot(size);
      expect(base.directoryCopyEntries, (size / 64).ceil());
      expect(base.elementCopyEntries, size);

      final appended = base.append(size + 1000);
      expect(appended.length, size + 1);
      expect(appended.directoryCopyEntries, ((size + 1) / 64).ceil());
      expect(appended.elementCopyEntries, lessThanOrEqualTo(64));
      expect(appended.revision, base.revision + 1);

      final replaced = base.replaceAt(size ~/ 2, -1);
      expect(replaced.directoryCopyEntries, (size / 64).ceil());
      expect(replaced.elementCopyEntries, lessThanOrEqualTo(64));
      expect(replaced[size ~/ 2], -1);

      final removed = base.removeRangeOf(1, 2);
      expect(removed.length, size - 1);
      expect(removed.directoryCopyEntries, ((size - 1) / 64).ceil());
      expect(removed.revision, base.revision + 1);
    }
  });

  test('no-op operations return the identical snapshot and keep the revision', () {
    final base = snapshot(130, revision: 3);
    expect(identical(base.appendAll(const <int>[]), base), isTrue);
    expect(identical(base.replaceAt(5, 5), base), isTrue);
    expect(identical(base.removeRangeOf(7, 7), base), isTrue);
    expect(identical(base.removeWhereMatching((_) => false), base), isTrue);
    expect(identical(base.reorder(4, 4), base), isTrue);
    expect(identical(base.rebuildLike(List<int>.generate(130, (i) => i)), base), isTrue);
    final cleared = base.cleared();
    expect(identical(cleared.cleared(), cleared), isTrue);
    expect(cleared.revision, base.revision + 1);
    expect(cleared.directoryCopyEntries, 0);
    expect(cleared.elementCopyEntries, 0);
  });

  test('held snapshots stay unchanged across every mutator and iterate chunks in order', () {
    final base = snapshot(70);
    final heldContents = List<int>.of(base);
    final mutated = <TimelineSnapshot<int>>[
      base.append(70),
      base.replaceAt(10, 999),
      base.insertValues(10, [1000, 1001]),
      base.removeIndex(3),
      base.removeWhereMatching((value) => value.isEven),
      base.reorder(0, 69),
      base.rebuildLike(List<int>.generate(70, (i) => 100 + i)),
      base.cleared(),
    ];
    expect(List<int>.of(base), heldContents);
    expect(base.revision, 0);
    for (final next in mutated) {
      expect(List<int>.of(base), heldContents);
      expect(next.revision, base.revision + 1);
    }
    expect(base.toList(), List<int>.generate(70, (i) => i));
    expect(base.iterator.moveNext(), isTrue);
  });

  test('diffFrom uses shared chunks and reports changed spans', () {
    final base = snapshot(130);
    expect(base.diffFrom(base).identicalSnapshot, isTrue);

    final appended = base.append(999);
    final appendDiff = appended.diffFrom(base);
    expect(appendDiff.compatibleLineage, isTrue);
    expect(appendDiff.changedSpans.single.oldStart, 130);
    expect(appendDiff.changedSpans.single.newLength, 1);

    final replaced = base.replaceAt(65, -7);
    final replaceDiff = replaced.diffFrom(base);
    expect(replaceDiff.changedSpans.single.oldStart, 65);
    expect(replaceDiff.changedSpans.single.oldLength, 1);

    final otherLineage = TimelineSnapshot<int>.fromList(
      List<int>.generate(130, (i) => i),
      lineage: Object(),
    );
    final diff = snapshot(10).diffFrom(snapshot(12));
    expect(diff.compatibleLineage, isFalse);
    expect(diff.changedSpans, isNotEmpty);
    expect(otherLineage.sameContentAs(base), isTrue);
  });

  test('exact element-sequence equality shortcuts and counters', () {
    final recorder = TimelineWorkRecorder();
    final a = snapshot(130);
    expect(timelineSequenceEquals(a, a, recorder: recorder), isTrue);
    expect(recorder.sequenceChunkComparisons, 0);
    expect(recorder.sequenceElementComparisons, 0);

    final right = a.replaceAt(10, -1).replaceAt(10, a[10]);
    expect(identical(right, a), isFalse);
    final shortcutRecorder = TimelineWorkRecorder();
    expect(timelineSequenceEquals(a, right, recorder: shortcutRecorder), isTrue);
    expect(shortcutRecorder.sequenceChunkComparisons, 3);
    expect(shortcutRecorder.sequenceElementComparisons, lessThanOrEqualTo(64));

    final independent = snapshot(130, lineage: Object(), revision: 5);
    expect(timelineSequenceEquals(a, independent), isTrue);
    expect(a.sameContentAs(independent), isTrue);

    final sameRevisionDifferentSequence = TimelineSnapshot<int>.fromList(
      List<int>.generate(130, (i) => i == 0 ? 99 : i),
      lineage: a.lineage,
      revision: a.revision,
    );
    expect(timelineSequenceEquals(a, sameRevisionDifferentSequence), isFalse);
    expect(timelineSequenceEquals(a, snapshot(129)), isFalse);

    expect(
      TimelineSequenceEqualityProp<int>(a),
      TimelineSequenceEqualityProp<int>(independent),
    );
    expect(
      TimelineSequenceEqualityProp<int>(a).hashCode,
      TimelineSequenceEqualityProp<int>(independent).hashCode,
    );
    expect(
      const TimelineSequenceEqualityProp<int>(<int>[1, 2]),
      isNot(const TimelineSequenceEqualityProp<int>(<int>[1, 3])),
    );
  });

  test('editor append at an exact chunk boundary copies only the new element', () {
    final base = TimelineSnapshot<int>.fromList(
      List<int>.generate(64, (index) => index),
      lineage: Object(),
    );
    final recorder = TimelineWorkRecorder();
    final editor = TimelineEditor<int>(base)..recorder = recorder;
    editor.add(64);
    final next = editor.commit();
    expect(next.length, 65);
    expect(next[64], 64);
    expect(recorder.elementCopyEntries, 1);
    expect(next.elementCopyEntries, 1);
  });

  test('snapshot facade mutators throw UnsupportedError', () {
    final base = snapshot(4);
    expect(() => base.add(99), throwsUnsupportedError);
    expect(() => base[0] = 99, throwsUnsupportedError);
    expect(() => base.length = 2, throwsUnsupportedError);
    expect(() => base.clear(), throwsUnsupportedError);
  });
}
