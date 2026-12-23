import 'dart:async';

import 'package:get_it/get_it.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/interfaces/gateway_manager.dart';
import 'package:sanad_agent/interfaces/runtime/session_turn_executor.dart';
import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/base_platform.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';

void main() {
  tearDown(() async {
    await GetIt.I.reset();
  });

  _familyEventTests();

  test(
    'one command failure is contained and later commands are still handled',
    () async {
      final orchestrator = _ThrowingOrchestrator();
      GetIt.I.registerSingleton<SessionRunOrchestrator>(orchestrator);
      final platform = _RecordingPlatform();
      final gateway = GatewayManager()..registerPlatform(platform);
      addTearDown(gateway.stop);
      await gateway.start();

      platform.add(_event('session-failure-1', requestId: 'req-1'));
      platform.add(_event('session-failure-2'));
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(
        orchestrator.handledSessions,
        equals(['session-failure-1', 'session-failure-2']),
      );
      expect(platform.responses, hasLength(2));
      for (final response in platform.responses) {
        expect(
          response.message.content,
          'Error: The command could not be processed.',
        );
        expect(response.isComplete, isTrue);
        expect(
          response.message.metadata?['error_code'],
          SessionTurnExecutor.turnNotAdmittedErrorCode,
          reason: 'a turn that owns nothing was never admitted',
        );
        expect(
          MessageHistoryIdentity.isDisplayOnlyFailedTurn(response.message),
          isFalse,
          reason: 'a plain final answer still ends the turn for old Clients',
        );
      }
      expect(
        platform.responses.first.requestId,
        'req-1',
        reason: 'the refusal answers the request that waited for it',
      );
    },
  );

  test(
    'a command failure while the session still owns work keeps turn_failed',
    () async {
      final orchestrator = _ThrowingOrchestrator(ownsWork: true);
      GetIt.I.registerSingleton<SessionRunOrchestrator>(orchestrator);
      final platform = _RecordingPlatform();
      final gateway = GatewayManager()..registerPlatform(platform);
      addTearDown(gateway.stop);
      await gateway.start();

      platform.add(_event('session-owned-failure'));
      await Future<void>.delayed(const Duration(milliseconds: 40));

      final response = platform.responses.single;
      expect(
        response.message.metadata?['error_code'],
        SessionTurnExecutor.turnFailedErrorCode,
        reason: 'an admitted turn may have run and must never be retried'
            ' automatically',
      );
    },
  );
}

// Plan 83 live D2: a family event must reach every Sanad client platform.
void _familyEventTests() {
  test('publishFamilyEvent reaches every Sanad client platform', () async {
    final local = _RecordingPlatform();
    final cloud = _RecordingPlatform(
      id: 'cloud-platform',
      transport: PlatformTransport.cloud,
    );
    final gateway = GatewayManager()
      ..registerPlatform(local)
      ..registerPlatform(cloud);
    gateway.publishFamilyEvent(
      CanonicalEvent(
        type: CanonicalEventTypes.workspacePolicyChanged,
        payload: const {'workspace_id': 'ws-1', 'policy': {}},
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    for (final platform in [local, cloud]) {
      final response = platform.responses.single;
      expect(response.delivery.scope, DeliveryScope.platformFamily);
      expect(
        response.message.metadata?['canonical_event_type'],
        CanonicalEventTypes.workspacePolicyChanged,
      );
    }
  });
}

GatewayEvent _event(String sessionId, {String? requestId}) {
  return GatewayEvent(
    sessionId: sessionId,
    platformId: 'recording-platform',
    message: Message(role: MessageRole.user, content: 'run'),
    metadata: {
      if (requestId != null) 'payload': {'request_id': requestId},
    },
  );
}

class _ThrowingOrchestrator extends SessionRunOrchestrator {
  _ThrowingOrchestrator({this.ownsWork = false});

  final bool ownsWork;
  final List<String> handledSessions = [];

  @override
  bool isSessionBusy(String sessionId) => ownsWork;

  @override
  Future<void> handleEvent(GatewayEvent event) async {
    handledSessions.add(event.sessionId);
    throw StateError('command failure');
  }
}

class _RecordingPlatform extends BasePlatform {
  _RecordingPlatform({
    this.id = 'recording-platform',
    this.transport = PlatformTransport.local,
  });

  final String id;
  final PlatformTransport transport;
  final StreamController<GatewayEvent> _events =
      StreamController<GatewayEvent>();
  final List<GatewayResponse> responses = [];

  void add(GatewayEvent event) => _events.add(event);

  @override
  PlatformDescriptor get descriptor => PlatformDescriptor.sanadClient(
    transport: transport,
    platformInstanceId: id,
  );

  @override
  Stream<GatewayEvent> get eventStream => _events.stream;

  @override
  String get platformId => id;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> sendResponse(GatewayResponse response) async {
    responses.add(response);
  }

  @override
  Future<void> dispose() => _events.close();
}
