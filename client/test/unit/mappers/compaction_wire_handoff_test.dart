import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_state.dart';

/// Joint wire handoff (Plan 619, D57): the real Agent broadcaster and history
/// row builder print their live and history documents once, and this test
/// decodes every one through the real Client mapper. No fixture is checked in
/// and no artifact is persisted; the samples live in this process only.
void main() {
  late List<Map<String, dynamic>> samples;

  Map<String, dynamic> byTerminal(String terminal) =>
      samples.singleWhere((sample) => sample['terminal'] == terminal);

  ({CanonicalEvent live, CanonicalEvent history}) decode(
    Map<String, dynamic> sample,
  ) {
    final mapper = UnifiedDeviceMapper();
    final live = mapper.mapLiveEvent({
      'event': sample['live']['event_type'],
      'payload': sample['live'],
    });
    final history = mapper.mapHistory([sample['history']]).single;
    expect(live, isNotNull, reason: '${sample['terminal']} live');
    return (live: live!, history: history);
  }

  /// The strict parser an old Client used: it knows only the legacy lifecycle
  /// names and never reads the additive `operation_status`.
  EventStatus legacyStatus(Map<String, dynamic> payload) =>
      switch (payload['status']?.toString()) {
        'started' => EventStatus.running,
        'completed' => EventStatus.done,
        'failed' => EventStatus.error,
        final other => throw FormatException('Unknown compaction status: $other'),
      };

  setUpAll(() async {
    final process = await Process.run(
      _dartExecutable(),
      ['run', 'tool/compaction_wire_samples.dart'],
      workingDirectory: Directory('../agent').absolute.path,
    );
    expect(
      process.exitCode,
      0,
      reason: '${process.stdout}\n${process.stderr}',
    );
    samples = const LineSplitter()
        .convert(process.stdout as String)
        .where((line) => line.trim().isNotEmpty)
        .map((line) => jsonDecode(line) as Map<String, dynamic>)
        .toList();
  });

  test('the real Agent emits one document per terminal', () {
    expect(
      samples.map((sample) => sample['terminal']),
      ['completed', 'failed', 'cancelled'],
    );
  });

  test('every sample decodes through the real Client mapper', () {
    final mapped = {
      for (final sample in samples) sample['terminal']: decode(sample),
    };

    expect(mapped['completed']!.live.status, EventStatus.done);
    expect(mapped['completed']!.history.status, EventStatus.done);
    expect(mapped['completed']!.live.contextUsage, isNotNull);

    expect(mapped['failed']!.live.status, EventStatus.error);
    expect(mapped['failed']!.history.status, EventStatus.error);
    expect(mapped['failed']!.live.text, 'Context compaction failed');

    expect(mapped['cancelled']!.live.status, EventStatus.cancelled);
    expect(mapped['cancelled']!.history.status, EventStatus.cancelled);

    for (final entry in mapped.entries) {
      expect(entry.value.live.id, entry.value.history.id, reason: entry.key);
      expect(
        entry.value.live.status,
        entry.value.history.status,
        reason: '${entry.key}: live and history agree',
      );
    }
  });

  test('the cancelled sample is a distinct terminal, not the failed tile', () {
    final cancelled = decode(byTerminal('cancelled'));
    final failed = decode(byTerminal('failed'));

    expect(cancelled.live.status, isNot(failed.live.status));
    expect(cancelled.live.text, 'Context compaction cancelled');
    expect(cancelled.live.text, isNot(failed.live.text));
    // A cancellation writes no summary and no failure diagnosis.
    expect(cancelled.live.metadata?['failure_reason'], isNull);
    expect(cancelled.live.contextUsage, isNull);
  });

  test('the legacy status field keeps an old Client on the failed tile', () {
    final cancelled = byTerminal('cancelled');

    expect(cancelled['live']['status'], 'failed');
    expect(cancelled['history']['status'], 'failed');
    expect(legacyStatus(cancelled['live']), EventStatus.error);
    expect(legacyStatus(cancelled['history']), EventStatus.error);
    // The old Client builds the same failed tile as the plain failure: the
    // additive field is invisible to it.
    expect(
      legacyStatus(cancelled['live']),
      legacyStatus(byTerminal('failed')['live']),
    );
    // The event type stays the legacy failure type, so an old Client's switch
    // still routes the row to its failed tile.
    expect(cancelled['live']['event_type'], 'context_compaction.failed');
    expect(cancelled['history']['type'], 'context_compaction.failed');
  });

  test('a duplicate sample merges to one terminal', () {
    final cancelled = decode(byTerminal('cancelled'));
    final state = ConversationState()
      ..apply(cancelled.live)
      ..apply(cancelled.live);

    expect(state.events, hasLength(1));
    expect(state.events.single.status, EventStatus.cancelled);
  });
}

/// The Dart executable of the running Flutter SDK, found from the test engine.
String _dartExecutable() {
  var dir = File(Platform.resolvedExecutable).parent;
  for (var depth = 0; depth < 8; depth += 1) {
    final candidate = File('${dir.path}/bin/dart');
    if (candidate.existsSync()) return candidate.path;
    dir = dir.parent;
  }
  return 'dart';
}
