import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_recovery_ack_result.dart';

void main() {
  test('parses the correlated grants of an acknowledged stop', () {
    final result = StopRecoveryAckResult.fromJson(const {
      'session_id': 'session-1',
      'stop_request_id': 'stop-1',
      'acknowledged': true,
      'grants': [
        {
          'grant_id': 'grant-1',
          'attachment_ids': ['att-1', 'att-2'],
        },
      ],
    });

    expect(result.sessionId, 'session-1');
    expect(result.stopRequestId, 'stop-1');
    expect(result.acknowledged, isTrue);
    expect(result.grants, hasLength(1));
    expect(result.grants.single.grantId, 'grant-1');
    expect(result.grants.single.attachmentIds, ['att-1', 'att-2']);
  });

  test('a refused acknowledgement carries no grants', () {
    final result = StopRecoveryAckResult.fromJson(const {
      'session_id': 'session-1',
      'stop_request_id': 'stop-1',
      'acknowledged': false,
    });

    expect(result.acknowledged, isFalse);
    expect(result.grants, isEmpty);
  });

  test('drops malformed grant rows individually', () {
    final result = StopRecoveryAckResult.fromJson(const {
      'session_id': 'session-1',
      'stop_request_id': 'stop-1',
      'acknowledged': true,
      'grants': [
        {'grant_id': '', 'attachment_ids': ['att-1']},
        {'grant_id': 'grant-2', 'attachment_ids': <String>[]},
        {'grant_id': 'grant-3', 'attachment_ids': ['att-3']},
        'not-a-grant',
      ],
    });

    expect(result.grants.map((grant) => grant.grantId), ['grant-3']);
  });

  test('requires session and stop identity', () {
    expect(
      () => StopRecoveryAckResult.fromJson(const {'acknowledged': true}),
      throwsFormatException,
    );
  });
}
