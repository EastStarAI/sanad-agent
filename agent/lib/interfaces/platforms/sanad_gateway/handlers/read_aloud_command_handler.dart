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

/// Reads `read_aloud.*` and answers only the sender.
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

  /// The stored Egyptian speaker wins; with no stored speaker the caller's.
  TtsVoice? _voiceFor(Object? raw) {
    final choice = _source?.readState().choice;
    final stored = choice == null || choice.isCloud ? null : choice.voice;
    return TtsVoice.values.asNameMap()[stored ?? raw];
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
        unawaited(_options(requestId, emitEnvelope));
      case CanonicalEventTypes.readAloudVoices:
        unawaited(_voices(requestId, payload, emitEnvelope));
      case CanonicalEventTypes.readAloudSelect:
        unawaited(_select(requestId, payload, emitEnvelope));
    }
  }

  Future<void> _options(String requestId, _Emit emit) async {
    final providers = <Map<String, dynamic>>[];
    final directory = _providers;
    if (directory != null) {
      for (final instance in _instances?.call() ?? const <ProviderInstance>[]) {
        final binding = boundCloudTtsBinding(instance.templateId);
        if (binding == null) continue;
        final problem = readAloudCloudProblem(providerId: instance.id, providers: directory);
        if (problem != null) continue;
        final voiceCount = binding.listsAccountVoices
            ? null
            : (await binding.voices()).length;
        providers.add({
          'provider_id': instance.id,
          'name': instance.displayName,
          'models': [
            for (final model in binding.models)
              {'id': model.id, 'name': model.name},
          ],
          'voice_count': voiceCount,
        });
      }
    }
    await emit(
      _event(CanonicalEventTypes.readAloudOptionsResult, {
        'request_id': requestId,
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
      }),
    );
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
    final checked = await _check(providerId, model);
    if (checked.code != null) {
      return _fail(emit, requestId, checked.code!);
    }
    await emit(
      _event(CanonicalEventTypes.readAloudVoicesResult, {
        'request_id': requestId,
        'voices': [
          for (final voice in checked.voices!) readAloudVoiceWire(voice),
        ],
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
    final checked = await _check(
      providerId,
      model,
      voice: voice,
      usable: true,
    );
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

  /// One validation rule; account voices are asked only by voices/select.
  Future<({List<CloudTtsVoice>? voices, String? code})> _check(
    String providerId,
    String model, {
    String? voice,
    bool usable = false,
  }) async {
    if (providerId == kLocalReadAloudProviderId) {
      if (model != kLocalReadAloudModelId) {
        return (voices: null, code: 'unknown_model');
      }
      if (voice != null && localReadAloudVoiceName(voice) == null) {
        return (voices: null, code: 'unknown_voice');
      }
      return (voices: voice == null ? kLocalReadAloudVoices : null, code: null);
    }
    final instance = _providers?.find(providerId);
    if (instance == null) return (voices: null, code: 'provider_not_found');
    final binding = boundCloudTtsBinding(instance.templateId);
    if (binding == null) return (voices: null, code: 'unsupported_provider');
    final problem = usable
        ? readAloudCloudProblem(providerId: providerId, providers: _providers!)
        : null;
    if (problem != null) return (voices: null, code: problem);
    if (!binding.offers(model: model)) {
      return (voices: null, code: 'unknown_model');
    }
    if (voice != null && !binding.offers(model: model, voice: voice)) {
      return (voices: null, code: 'unknown_voice');
    }
    List<CloudTtsVoice>? voices;
    if (voice == null || binding.listsAccountVoices) {
      try {
        final list = await binding.voices(
          apiKey: _providers?.apiKey(providerId),
          providerId: providerId,
        );
        if (voice != null && !list.any((row) => row.id == voice)) {
          return (voices: null, code: 'unknown_voice');
        }
        if (voice == null) voices = list;
      } on TtsException catch (error) {
        final code = error.code == 'missing_key' ? 'missing_key' : 'failed';
        return (voices: null, code: code);
      }
    }
    return (voices: voices, code: null);
  }

  Future<void> _fail(_Emit emit, String requestId, String code) => emit(
    _event('error', {
      'request_id': requestId,
      'code': code,
      'message': switch (code) {
        'invalid_request' => 'required fields are missing.',
        'unknown_model' => 'the provider offers no such model.',
        'unknown_voice' => 'the provider offers no such voice.',
        'missing_key' => 'the provider has no key.',
        _ => code,
      },
    }),
  );

  Map<String, dynamic> _event(String type, Map<String, dynamic> payload) =>
      buildAgentEventEnvelope(CanonicalEvent(type: type, payload: payload));

  static String? _text(Object? raw) {
    final value = raw is String ? raw.trim() : '';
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
