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
    required bool Function() available,
    ReadAloudSourceStore? source,
    bool Function()? localInstalled,
    List<ProviderInstance> Function()? instances,
    CloudProviderDirectory? providers,
    CloudTtsGet? getVoices,
  }) : _sessions = sessions,
       _available = available,
       _source = source,
       _localInstalled = localInstalled,
       _instances = instances,
       _providers = providers,
       _getVoices = getVoices;

  static const Set<String> commands = <String>{
    CanonicalEventTypes.readAloudSpeak,
    CanonicalEventTypes.readAloudCancel,
    CanonicalEventTypes.readAloudState,
    CanonicalEventTypes.readAloudOptions,
    CanonicalEventTypes.readAloudVoices,
    CanonicalEventTypes.readAloudSelect,
  };

  final ReadAloudSessionOwner _sessions;

  /// Whether this Agent can read aloud with its chosen voice right now.
  final bool Function() _available;
  final ReadAloudSourceStore? _source;
  final bool Function()? _localInstalled;
  final List<ProviderInstance> Function()? _instances;
  final CloudProviderDirectory? _providers;
  final CloudTtsGet? _getVoices;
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
    switch (command) {
      case CanonicalEventTypes.readAloudCancel:
        _sessions.cancel(
          client: client,
          requestId: requestId,
          readingId: readingId,
          seq: seq,
        );
      case CanonicalEventTypes.readAloudSpeak:
        final text = payload['text'];
        _sessions.speak(
          client: client,
          requestId: requestId,
          readingId: readingId,
          seq: seq,
          text: text is String ? text : '',
          voice: _voiceFor(payload['voice']),
          emit: (event, fields) => emitEnvelope(
            buildAgentEventEnvelope(
              CanonicalEvent(type: event, payload: fields),
            ),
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
        final problem = readAloudCloudProblem(
          providerId: instance.id,
          providers: directory,
        );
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
    final List<CloudTtsVoice> voices;
    try {
      voices = await _check(providerId, model, _connection(providerId));
    } on TtsException catch (error) {
      return _fail(emit, requestId, error.code);
    }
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
    final choice = providerId == kLocalReadAloudProviderId
        ? ReadAloudChoice.local(voice: voice)
        : ReadAloudChoice.cloud(
            providerId: providerId,
            model: model,
            voice: voice,
          );
    final ReadAloudSourceState stored;
    try {
      final expected = _connection(providerId);
      await _check(providerId, model, expected, voice: voice);
      stored = await _source!.write(
        choice,
        beforeCommit: () => _verifyConnection(providerId, expected),
      );
    } on TtsException catch (error) {
      return _fail(emit, requestId, error.code);
    } on Object {
      return _fail(emit, requestId, 'failed');
    }
    await emit(
      _event(CanonicalEventTypes.readAloudSelectResult, {
        'request_id': requestId,
        ...readAloudStatePayload(
          state: stored,
          localInstalled: _localInstalled?.call() ?? false,
          providers: _providers,
        ),
      }),
    );
  }

  ({String? template, String? key}) _connection(String providerId) => (
    template: _providers?.find(providerId)?.templateId,
    key: _providers?.apiKey(providerId),
  );

  void _verifyConnection(
    String providerId,
    ({String? template, String? key}) expected,
  ) {
    if (providerId == kLocalReadAloudProviderId) return;
    final current = _connection(providerId);
    if (current.template == null) _refuse('provider_not_found');
    final problem = readAloudCloudProblem(
      providerId: providerId,
      providers: _providers!,
    );
    if (problem != null) _refuse(problem);
    if (current != expected) _refuse('provider_changed');
  }

  Future<List<CloudTtsVoice>> _check(
    String providerId,
    String model,
    ({String? template, String? key}) expected, {
    String? voice,
  }) async {
    if (providerId == kLocalReadAloudProviderId) {
      if (model != kLocalReadAloudModelId) _refuse('unknown_model');
      if (voice != null && localReadAloudVoiceName(voice) == null) {
        _refuse('unknown_voice');
      }
      return kLocalReadAloudVoices;
    }
    final template = expected.template;
    if (template == null) _refuse('provider_not_found');
    final binding = boundCloudTtsBinding(template);
    if (binding == null) _refuse('unsupported_provider');
    if (voice != null || binding.listsAccountVoices) {
      _verifyConnection(providerId, expected);
    }
    if (!binding.offers(model: model)) _refuse('unknown_model');
    if (voice != null && !binding.offers(model: model, voice: voice)) {
      _refuse('unknown_voice');
    }
    if (voice != null && !binding.listsAccountVoices) return const [];
    final List<CloudTtsVoice> voices;
    try {
      voices = await binding.voices(
        apiKey: expected.key,
        providerId: providerId,
        get: _getVoices,
      );
    } on TtsException {
      if (binding.listsAccountVoices) _verifyConnection(providerId, expected);
      _refuse('failed');
    }
    if (binding.listsAccountVoices) _verifyConnection(providerId, expected);
    if (voice != null && !voices.any((row) => row.id == voice)) {
      _refuse('unknown_voice');
    }
    return voices;
  }

  Never _refuse(String code) =>
      throw TtsException(code, 'voice choice refused');

  Future<void> _fail(_Emit emit, String requestId, String code) => emit(
    _event('error', {
      'request_id': requestId,
      'code': code,
      'message': switch (code) {
        'invalid_request' => 'required fields are missing.',
        'unknown_model' => 'the provider offers no such model.',
        'unknown_voice' => 'the provider offers no such voice.',
        'missing_key' => 'the provider has no key.',
        'provider_changed' =>
          'the provider connection changed. Ask for its voices again.',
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
