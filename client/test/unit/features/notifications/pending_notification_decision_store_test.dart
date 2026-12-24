import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sanad_client/features/notifications/data/pending_notification_decision_store.dart';

PendingNotificationDecision _decision({
  String requestId = 'r1',
  String actionId = 'allow_once',
  String? accountId = 'user-a',
}) {
  return PendingNotificationDecision(
    sessionId: 's1',
    requestId: requestId,
    deviceId: 'cloud-1',
    actionId: actionId,
    accountId: accountId,
    payload: <String, dynamic>{
      'v': 1,
      'kind': 'permission_request',
      'session_id': 's1',
      'request_id': requestId,
      'event_id': 'evt-1',
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences preferences;
  late PreferencesPendingNotificationDecisionStore store;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    preferences = await SharedPreferences.getInstance();
    store = PreferencesPendingNotificationDecisionStore(preferences);
  });

  test('a decision survives a new store instance', () async {
    await store.write(_decision());

    final reopened = PreferencesPendingNotificationDecisionStore(
      await SharedPreferences.getInstance(),
    );
    final records = await reopened.read();

    expect(records.single.sessionId, 's1');
    expect(records.single.requestId, 'r1');
    expect(records.single.deviceId, 'cloud-1');
    expect(records.single.actionId, 'allow_once');
    expect(records.single.accountId, 'user-a');
    expect(records.single.payload['request_id'], 'r1');
  });

  test('writing the same ask replaces its decision and bounds the store', () async {
    await store.write(_decision(actionId: 'allow_once'));
    await store.write(_decision(actionId: 'deny'));
    expect((await store.read()).single.actionId, 'deny');

    for (var index = 0; index < PreferencesPendingNotificationDecisionStore.maxRecords + 2; index++) {
      await store.write(_decision(requestId: 'r-$index'));
    }
    expect(await store.read(), hasLength(PreferencesPendingNotificationDecisionStore.maxRecords));
  });

  test('removing one ask keeps the others and clear removes all', () async {
    await store.write(_decision(requestId: 'r1'));
    await store.write(_decision(requestId: 'r2'));

    await store.remove(sessionId: 's1', requestId: 'r1');
    expect((await store.read()).map((record) => record.requestId), <String>['r2']);

    await store.clear();
    expect(await store.read(), isEmpty);
    expect(preferences.getString(PreferencesPendingNotificationDecisionStore.storageKey), isNull);
  });

  test('a corrupt entry is discarded', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      PreferencesPendingNotificationDecisionStore.storageKey: '{not json',
    });
    final corrupt = PreferencesPendingNotificationDecisionStore(
      await SharedPreferences.getInstance(),
    );

    expect(await corrupt.read(), isEmpty);
  });
}
