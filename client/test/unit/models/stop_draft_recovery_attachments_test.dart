import 'package:test/test.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';

void main() {
  test('parses an additive recovered attachment list in order', () {
    final recovery = StopDraftRecovery.fromJson({
      'session_id': 's-1',
      'stop_request_id': 'stop-1',
      'recovery_reason': 'user_stop',
      'items': [
        {
          'request_id': 'r-1',
          'source': 'pending_steer',
          'text': 'keep this',
          'received_at': '2026-07-15T08:00:00.000Z',
          'attachments': [
            {
              'attachment_id': 'a-1',
              'safe_name': 'sketch.png',
              'mime_type': 'image/png',
              'kind': 'image',
              'byte_size': 42,
            },
            {
              'attachment_id': 'a-2',
              'safe_name': 'notes.pdf',
              'mime_type': 'application/pdf',
              'kind': 'file',
              'byte_size': 99,
            },
          ],
        },
      ],
    });

    final input = recovery.inputs.single;
    expect(input.text, 'keep this');
    expect(
      input.attachments.map((attachment) => attachment.id),
      ['a-1', 'a-2'],
    );
    expect(input.attachments.first.safeName, 'sketch.png');
    expect(input.attachments.last.byteSize, 99);
  });

  test('an older text-only payload parses with no attachments', () {
    final recovery = StopDraftRecovery.fromJson({
      'session_id': 's-1',
      'stop_request_id': 'stop-1',
      'items': [
        {
          'request_id': 'r-1',
          'source': 'pending_steer',
          'text': 'text only',
          'received_at': '2026-07-15T08:00:00.000Z',
        },
      ],
    });

    expect(recovery.inputs.single.attachments, isEmpty);
    expect(recovery.inputs.single.text, 'text only');
  });

  test('malformed attachment rows are ignored, never invented', () {
    final recovery = StopDraftRecovery.fromJson({
      'session_id': 's-1',
      'stop_request_id': 'stop-1',
      'items': [
        {
          'request_id': 'r-1',
          'source': 'pending_steer',
          'text': 'guarded',
          'received_at': '2026-07-15T08:00:00.000Z',
          'attachments': [
            {'safe_name': 'no-id.png'},
            'not-a-map',
            {'attachment_id': 'a-2', 'safe_name': 'ok.pdf'},
          ],
        },
      ],
    });

    expect(recovery.inputs.single.attachments.single.id, 'a-2');
  });
}
