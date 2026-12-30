import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';

void main() {
  test('a reloaded stopped reply carries its typed stopped mark', () {
    final events = UnifiedDeviceMapper().mapHistory([
      {
        'id': 'evt-1',
        'sender': 'ai',
        'type': 'final_answer',
        'content': 'the part already shown',
        'created_at': '2026-12-30T10:00:00Z',
        'run_id': 'run-1',
        'model_step_id': 'step-1',
        'metadata': {'stopped': true},
      },
      {
        'id': 'evt-2',
        'sender': 'ai',
        'type': 'final_answer',
        'content': 'a finished answer',
        'created_at': '2026-12-30T10:05:00Z',
        'run_id': 'run-2',
        'model_step_id': 'step-2',
      },
    ]);

    expect(events, hasLength(2));
    expect(events.first.kind, EventKind.finalAnswer);
    expect(events.first.text, 'the part already shown');
    expect(events.first.isStoppedReply, isTrue);
    expect(events.last.isStoppedReply, isFalse);
  });
}
