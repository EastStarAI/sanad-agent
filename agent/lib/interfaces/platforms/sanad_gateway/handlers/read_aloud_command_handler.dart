import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_bindings.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_source.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_state.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:sanad_agent/infrastructure/tts/tts_voice_catalog.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/read_aloud_session_owner.dart';

import 'support/agent_event_envelope.dart';

/// Identity of a Client behind the hosted relay. The Agent sees no socket of
/// its own for it, so the Gateway-authored instance id names it. A local
/// Client is identified by its socket.
typedef HostedReadAloudClient = ({String? instanceId});

typedef _Emit = Future<void> Function(Map<String, dynamic> envelope);

const Map<String, String> _messages = {
  'invalid_request': 'required fields are missing.',
  'unknown_model': 'the provider offers no such model.',
  'unknown_voice': 'the provider offers no such voice.',
  'missing_key': 'the provider has no key.',
};

/// Reads `read_aloud.*`, answers only the sender, and reads no network.
class ReadAloudCommandHandler {
  ReadAloudCommandHandler({
    required ReadAloudSessionOwner sessions,
    ReadAloudSourceStore? source,
    bool Function()? localInstalled,
    List<ProviderInstance> Function()? instances,
    CloudProviderDirectory? providers,
  }) : _sessions = sessions,
       _source = source,
       _localInstalled = localInstalled,
       _instances = instances,
       _providers = providers;

  static const Set<String> commands = <String>{
    CanonicalEventTypes.readAloudSpeak,
    CanonicalEventTypes.readAloudCancel,
    CanonicalEventTypes.readAloudOptions,
    CanonicalEventTypes.readAloudVoices,
    CanonicalEventTypes.readAloudSelect,
  };

  final ReadAloudSessionOwner _sessions;
  final ReadAloudSourceStore? _source;
  final bool Function()? _localInstalled;
  final List<ProviderInstance> Function()? _instances;
  final CloudProviderDirectory? _providers;
  final _logger = Logger('ReadAloudCommandHandler');

  /// The stored Egyptian speaker wins; with no stored voice the caller's stays.
  TtsVoice? _voiceFor(Object? raw) => _storedVoice() ?? TtsVoice.values.asNameMap()[raw];

  TtsVoice? _storedVoice() {
    final stored = _source?.readState();
    if (stored == null || stored.invalid) return null;
    final choice = stored.choice;
    if (choice == null || choice.isCloud || choice.voice == null) return null;
    return TtsVoice.values.asNameMap()[choice.voice];
  }

  void handle({
    required String command,
    required Map<String, dynamic> payload,
    required Object client,
    required Future<void> Function(Map<String, dynamic>) emitEnvelope,
  }) {
    final requestId = payload['request_id']?.toString() ?? '';
    if (requestId.isEmpty) {
      _logger.warning('Ignoring $command without a request id.');
      return;
    }
    switch (command) {
      case CanonicalEventTypes.readAloudCancel:
        _sessions.cancel(client: client, requestId: requestId);
      case CanonicalEventTypes.readAloudSpeak:
        final text = payload['text'];
        _sessions.speak(
          client: client,
          requestId: requestId,
          text: text is String ? text : '',
          voice: _voiceFor(payload['voice']),
          emit: (event, fields) => emitEnvelope(
            buildAgentEventEnvelope(CanonicalEvent(type: event, payload: fields)),
          ),
        );
      case CanonicalEventTypes.readAloudOptions:
        unawaited(
          emitEnvelope(
            _event(CanonicalEventTypes.readAloudOptionsResult, {
              'request_id': requestId,
              ..._options(),
            }),
          ),
        );
      case CanonicalEventTypes.readAloudVoices:
        unawaited(_voices(requestId, payload, emitEnvelope));
      case CanonicalEventTypes.readAloudSelect:
        unawaited(_select(requestId, payload, emitEnvelope));
    }
  }

  Map<String, dynamic> _options() {
    final providers = <Map<String, dynamic>>[];
    final directory = _providers;
    if (directory != null) {
      for (final instance in _instances?.call() ?? const <ProviderInstance>[]) {
        final binding = boundCloudTtsBinding(instance.templateId);
        if (binding == null ||
            readAloudCloudProblem(
                  providerId: instance.id,
                  providers: directory,
                ) !=
                null) {
          continue;
        }
        providers.add({
          'provider_id': instance.id,
          'name': instance.displayName,
          'models': [
            for (final model in binding.models)
              {'id': model.id, 'name': model.name},
          ],
          'voice_count': binding.voices.length,
        });
      }
    }
    return {
      'local_models': [
        {
          'id': kLocalReadAloudModelId,
          'name': kLocalReadAloudModelName,
          'installed': _localInstalled?.call() ?? false,
          'download_bytes': currentTtsVoicePackage()?.packedBytes ?? 0,
          'voices': [
            for (final voice in kLocalReadAloudVoices)
              readAloudVoiceWire(voice),
          ],
        },
      ],
      'providers': providers,
    };
  }

  Future<void> _voices(
    String requestId,
    Map<String, dynamic> payload,
    _Emit emit,
  ) async {
    final providerId = _text(payload['provider_id']);
    final model = _text(payload['model']);
    if (providerId == null || model == null) {
      return _fail(emit, requestId, 'invalid_request');
    }
    final checked = _check(providerId, model);
    if (checked.code != null) {
      return _fail(emit, requestId, checked.code!);
    }
    final voices = providerId == kLocalReadAloudProviderId
        ? kLocalReadAloudVoices
        : checked.binding!.voices;
    await emit(
      _event(CanonicalEventTypes.readAloudVoicesResult, {
        'request_id': requestId,
        'voices': [for (final voice in voices) readAloudVoiceWire(voice)],
      }),
    );
  }

  Future<void> _select(
    String requestId,
    Map<String, dynamic> payload,
    _Emit emit,
  ) async {
    final providerId = _text(payload['provider_id']);
    final model = _text(payload['model']);
    final voice = _text(payload['voice']);
    if (providerId == null || model == null || voice == null) {
      return _fail(emit, requestId, 'invalid_request');
    }
    final checked = _check(providerId, model, voice: voice, usable: true);
    if (checked.code != null) {
      return _fail(emit, requestId, checked.code!);
    }
    final choice = providerId == kLocalReadAloudProviderId
        ? ReadAloudChoice.local(voice: voice)
        : ReadAloudChoice.cloud(
            providerId: providerId,
            model: model,
            voice: voice,
          );
    final ReadAloudSourceState stored;
    try {
      stored = await _source!.write(choice);
    } on Object {
      return _fail(emit, requestId, 'failed');
    }
    await emit(
      _event(CanonicalEventTypes.readAloudState, {
        'request_id': requestId,
        ...readAloudStatePayload(
          state: stored,
          localInstalled: _localInstalled?.call() ?? false,
          providers: _providers,
        ),
      }),
    );
  }

  /// One local-only validation rule for voices and selection.
  ({CloudTtsBinding? binding, String? code}) _check(
    String providerId,
    String model, {
    String? voice,
    bool usable = false,
  }) {
    if (providerId == kLocalReadAloudProviderId) {
      if (model != kLocalReadAloudModelId) {
        return (binding: null, code: 'unknown_model');
      }
      if (voice != null && localReadAloudVoiceName(voice) == null) {
        return (binding: null, code: 'unknown_voice');
      }
      return (binding: null, code: null);
    }
    final instance = _providers?.find(providerId);
    if (instance == null) return (binding: null, code: 'provider_not_found');
    final binding = boundCloudTtsBinding(instance.templateId);
    if (binding == null) return (binding: null, code: 'unsupported_provider');
    if (usable) {
      final problem = readAloudCloudProblem(
        providerId: providerId,
        providers: _providers!,
      );
      if (problem != null) return (binding: null, code: problem);
    }
    if (!binding.offers(model: model)) {
      return (binding: null, code: 'unknown_model');
    }
    if (voice != null && !binding.offers(model: model, voice: voice)) {
      return (binding: null, code: 'unknown_voice');
    }
    return (binding: binding, code: null);
  }

  Future<void> _fail(_Emit emit, String requestId, String code) => emit(
    _event('error', {
      'request_id': requestId,
      'code': code,
      'message': _messages[code] ?? code,
    }),
  );

  Map<String, dynamic> _event(String type, Map<String, dynamic> payload) =>
      buildAgentEventEnvelope(CanonicalEvent(type: type, payload: payload));

  static String? _text(Object? raw) {
    if (raw is! String) return null;
    final value = raw.trim();
    return value.isEmpty ? null : value;
  }

  void localClientLeft(Object client) =>
      _sessions.cancelClients((other) => other == client, answer: false);

  void relayLost() => _sessions.cancelClients(
    (client) => client is HostedReadAloudClient,
    answer: false,
  );

  void hostedClientsLeft(Set<String> instanceIds) => _sessions.cancelClients(
    (client) =>
        client is HostedReadAloudClient &&
        instanceIds.contains(client.instanceId),
    answer: true,
  );
}
