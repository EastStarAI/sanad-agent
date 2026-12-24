import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
import 'package:sanad_client/features/notifications/application/pending_ask_authority.dart';

DeviceSuspendedRequest _request(String requestId) => DeviceSuspendedRequest(
  requestId: requestId,
  sessionId: 's1',
  toolName: 'shell',
  permissionClass: 'execute',
  scope: 'once',
  workspaceId: 'w1',
  workspaceName: 'repo',
  workspacePath: '/repo',
  toolInput: const <String, dynamic>{'command': 'ls'},
  tool: const <String, dynamic>{'name': 'shell'},
);

SessionAttentionState _attention({List<String> pending = const [], bool known = true}) {
  return SessionAttentionState(
    sessionId: 's1',
    executionSnapshot: SessionExecutionSnapshot.virtualIdle('s1'),
    runtimeNotice: null,
    pendingSuspendedRequests: [for (final id in pending) _request(id)],
    pendingStateKnown: known,
  );
}

void main() {
  final device = DeviceConfig(
    id: 'agent-1',
    name: 'Remote',
    metadata: const <String, dynamic>{'cloud_device_id': 'cloud-1'},
  );

  late StreamController<Map<String, SessionAttentionState>> attention;
  late Map<String, SessionAttentionState> current;
  late String? accountKey;
  late bool connected;
  late bool deviceKnown;

  PendingAskAuthority authority({Duration bound = const Duration(milliseconds: 20)}) {
    return PendingAskAuthority(
      readDevice: (deviceId) => deviceKnown && deviceId == 'cloud-1' ? device : null,
      isDeviceConnected: (_) => connected,
      readAttention: (_) => current,
      watchAttention: (_) => attention.stream,
      readAccountKey: () => accountKey,
      bound: bound,
    );
  }

  setUp(() {
    attention = StreamController<Map<String, SessionAttentionState>>.broadcast();
    current = const <String, SessionAttentionState>{};
    accountKey = 'user-1:1';
    connected = true;
    deviceKnown = true;
  });

  tearDown(() => attention.close());

  test('an offline origin device is never waited on', () async {
    connected = false;

    final resolution = await authority().awaitAsk('s1', deviceId: 'cloud-1', requestId: 'r1');

    expect(resolution, PendingAskResolution.unknown);
  });

  test('an unknown origin device is never waited on', () async {
    deviceKnown = false;

    final resolution = await authority().awaitAsk('s1', deviceId: 'cloud-1', requestId: 'r1');

    expect(resolution, PendingAskResolution.unknown);
  });

  test('a complete snapshot holding the ask resolves it as matching', () async {
    final wait = authority().awaitAsk('s1', deviceId: 'cloud-1', requestId: 'r1');

    attention.add(<String, SessionAttentionState>{'s1': _attention(pending: ['r1'])});

    expect(await wait, PendingAskResolution.matching);
  });

  test('a complete snapshot without the ask proves it resolved', () async {
    final wait = authority().awaitAsk('s1', deviceId: 'cloud-1', requestId: 'r1');

    attention.add(<String, SessionAttentionState>{'s1': _attention(pending: ['r2'])});

    expect(await wait, PendingAskResolution.provenResolved);
  });

  test('an incomplete snapshot is not proof and the bound stays unknown', () async {
    final wait = authority(bound: const Duration(milliseconds: 10))
        .awaitAsk('s1', deviceId: 'cloud-1', requestId: 'r1');

    attention.add(<String, SessionAttentionState>{'s1': _attention(known: false)});

    expect(await wait, PendingAskResolution.unknown);
  });

  test('no snapshot at all is unknown at the bound', () async {
    final resolution = await authority(bound: const Duration(milliseconds: 10))
        .awaitAsk('s1', deviceId: 'cloud-1', requestId: 'r1');

    expect(resolution, PendingAskResolution.unknown);
  });

  test('the current snapshot is read before waiting for a new one', () async {
    current = <String, SessionAttentionState>{'s1': _attention(pending: ['r1'])};

    final resolution = await authority().awaitAsk('s1', deviceId: 'cloud-1', requestId: 'r1');

    expect(resolution, PendingAskResolution.matching);
  });

  test('an account change during the wait drops the decision', () async {
    final wait = authority().awaitAsk('s1', deviceId: 'cloud-1', requestId: 'r1');

    accountKey = 'user-2:1';
    attention.add(<String, SessionAttentionState>{'s1': _attention(pending: ['r1'])});

    expect(await wait, PendingAskResolution.dropped);
  });

  test('an origin device that disappears during the wait drops the decision', () async {
    final wait = authority().awaitAsk('s1', deviceId: 'cloud-1', requestId: 'r1');

    deviceKnown = false;
    attention.add(<String, SessionAttentionState>{'s1': _attention(pending: ['r1'])});

    expect(await wait, PendingAskResolution.dropped);
  });
}
