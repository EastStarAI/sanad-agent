import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/read_aloud_session_owner.dart';

import 'support/agent_event_envelope.dart';

/// Identity of a Client behind the hosted relay. The Agent sees no socket of
/// its own for it, so the Gateway-authored instance id names it. A local
/// Client is identified by its socket.
typedef HostedReadAloudClient = ({String? instanceId});

/// Reads the `read_aloud.*` commands and answers their sender only, on the
/// response path of the transport the command came from.
class ReadAloudCommandHandler {
  ReadAloudCommandHandler({
    required ReadAloudSessionOwner sessions,
    required bool Function() available,
  }) : _sessions = sessions,
       _available = available;

  static const Set<String> commands = <String>{
    CanonicalEventTypes.readAloudSpeak,
    CanonicalEventTypes.readAloudCancel,
    CanonicalEventTypes.readAloudState,
  };

  final ReadAloudSessionOwner _sessions;

  /// Whether this Agent can read aloud with its chosen voice right now.
  final bool Function() _available;
  final _logger = Logger('ReadAloudCommandHandler');

  /// Returns without waiting for the sound; the answer arrives as events.
  void handle({
    required String command,
    required Map<String, dynamic> payload,
    required Object client,
    required Future<void> Function(Map<String, dynamic> envelope) emitEnvelope,
  }) {
    final requestId = payload['request_id']?.toString() ?? '';
    if (requestId.isEmpty) {
      _logger.warning('Ignoring $command without a request id.');
      return;
    }
    if (command == CanonicalEventTypes.readAloudState) {
      unawaited(
        emitEnvelope(
          buildAgentEventEnvelope(
            CanonicalEvent(
              type: CanonicalEventTypes.readAloudStateResult,
              payload: {'request_id': requestId, 'available': _available()},
            ),
          ),
        ),
      );
      return;
    }
    final readingId = payload['reading_id'] is String
        ? payload['reading_id'] as String
        : null;
    final seq = payload['seq'] is int ? payload['seq'] as int : null;
    if (command == CanonicalEventTypes.readAloudCancel) {
      _sessions.cancel(
        client: client,
        requestId: requestId,
        readingId: readingId,
        seq: seq,
      );
      return;
    }
    final text = payload['text'];
    _sessions.speak(
      client: client,
      requestId: requestId,
      readingId: readingId,
      seq: seq,
      text: text is String ? text : '',
      voice: TtsVoice.values.asNameMap()[payload['voice']],
      emit: (event, fields) => emitEnvelope(
        buildAgentEventEnvelope(CanonicalEvent(type: event, payload: fields)),
      ),
    );
  }

  /// The local socket [client] closed.
  void localClientLeft(Object client) =>
      _sessions.cancelClients((other) => other == client, answer: false);

  /// The Agent lost the relay itself, and with it every hosted Client.
  void relayLost() => _sessions.cancelClients(
    (client) => client is HostedReadAloudClient,
    answer: false,
  );

  /// The Gateway no longer lists these Client instances for this device. Such
  /// a Client may still be connected, so its requests are answered.
  void hostedClientsLeft(Set<String> instanceIds) => _sessions.cancelClients(
    (client) =>
        client is HostedReadAloudClient &&
        instanceIds.contains(client.instanceId),
    answer: true,
  );
}
