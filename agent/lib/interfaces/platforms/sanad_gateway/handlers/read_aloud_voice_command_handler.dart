/// The voice list and package commands of read aloud: `read_aloud.options`,
/// `read_aloud.voices`, `read_aloud.select`, `read_aloud.sample` and
/// `read_aloud.package`. Speaking stays in `ReadAloudCommandHandler`; both
/// share the one `ReadAloudSessionOwner`, so a sample is queued and answered
/// like a reading without changing the stored choice.
library;

import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/stt/stt_install_control.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_bindings.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_engine.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_sample_cache.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_source.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_state.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:sanad_agent/infrastructure/tts/tts_voice_catalog.dart';
import 'package:sanad_agent/infrastructure/tts/tts_voice_store.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/read_aloud_session_owner.dart';

import 'support/agent_event_envelope.dart';

/// Reads the voice list, choice, sample and package commands and answers their
/// sender on the response path of the transport the command came from.
class ReadAloudVoiceCommandHandler {
  ReadAloudVoiceCommandHandler({
    required ReadAloudSourceStore source,
    required ReadAloudSessionOwner sessions,
    required bool Function() localInstalled,
    required TtsVoiceStore voiceStore,
    TtsEngine Function()? localEngine,
    List<ProviderInstance> Function()? instances,
    CloudProviderDirectory? providers,
    TtsVoicePackage? Function()? package,
    CloudTtsTransport? cloudTransport,
    ReadAloudSampleCache? sampleCache,
  }) : _source = source,
       _sessions = sessions,
       _localInstalled = localInstalled,
       _localEngine = localEngine,
       _instances = instances,
       _providers = providers,
       _voiceStore = voiceStore,
       _package = package ?? currentTtsVoicePackage,
       _cloudTransport = cloudTransport,
       _sampleCache = sampleCache {
    _installs = SttInstallControl(runner: _runInstall);
  }

  static const Set<String> commands = <String>{
    CanonicalEventTypes.readAloudOptions,
    CanonicalEventTypes.readAloudVoices,
    CanonicalEventTypes.readAloudSelect,
    CanonicalEventTypes.readAloudSample,
    CanonicalEventTypes.readAloudPackage,
  };

  final ReadAloudSourceStore _source;
  final ReadAloudSessionOwner _sessions;
  final bool Function() _localInstalled;
  final TtsEngine Function()? _localEngine;
  final List<ProviderInstance> Function()? _instances;
  final CloudProviderDirectory? _providers;
  final TtsVoiceStore _voiceStore;
  final TtsVoicePackage? Function() _package;
  final CloudTtsTransport? _cloudTransport;
  final ReadAloudSampleCache? _sampleCache;
  late final SttInstallControl _installs;
  TtsVoiceInstallPhase _installPhase = TtsVoiceInstallPhase.downloading;
  final _logger = Logger('ReadAloudVoiceCommandHandler');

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
    switch (command) {
      case CanonicalEventTypes.readAloudOptions:
        unawaited(
          emitEnvelope(
            _event(CanonicalEventTypes.readAloudOptionsResult, {
              'request_id': requestId,
              ..._optionsPayload(),
            }),
          ),
        );
      case CanonicalEventTypes.readAloudVoices:
        unawaited(_voices(requestId, payload, emitEnvelope));
      case CanonicalEventTypes.readAloudSelect:
        unawaited(_select(requestId, payload, emitEnvelope));
      case CanonicalEventTypes.readAloudSample:
        _sample(requestId, payload, client, emitEnvelope);
      case CanonicalEventTypes.readAloudPackage:
        unawaited(_packageAction(requestId, payload, emitEnvelope));
    }
  }

  Map<String, dynamic> _optionsPayload() {
    final package = _package();
    final local = <Map<String, dynamic>>[
      {
        'id': kLocalReadAloudModelId,
        'name': kLocalReadAloudModelName,
        if (package != null) 'version': package.version,
        if (package != null) 'target': package.target,
        'installed': _localInstalled(),
        'hosted': package?.hosted ?? false,
        'download_bytes': package?.packedBytes ?? 0,
        'installed_bytes': package?.unpackedBytes ?? 0,
        'voices': [
          for (final voice in kLocalReadAloudVoices) readAloudVoiceWire(voice),
        ],
      },
    ];
    final providers = <Map<String, dynamic>>[];
    for (final instance in _instances?.call() ?? const <ProviderInstance>[]) {
      final binding = boundCloudTtsBinding(instance.templateId);
      if (binding == null) continue;
      final ready = _providers?.apiKey(instance.id) != null;
      providers.add({
        'provider_id': instance.id,
        'name': instance.displayName,
        'template_id': instance.templateId,
        'ready': ready,
        if (!ready) 'reason': 'missing_key',
        'models': [
          for (final model in binding.models)
            {'id': model.id, 'name': model.name},
        ],
        'voice_count': binding.voices.length,
      });
    }
    return {'local_models': local, 'providers': providers};
  }

  Future<void> _voices(
    String requestId,
    Map<String, dynamic> payload,
    Future<void> Function(Map<String, dynamic>) emit,
  ) async {
    final providerId = _text(payload['provider_id']);
    final model = _text(payload['model']);
    if (providerId == null || model == null) {
      return _error(
        emit,
        requestId,
        'invalid_request',
        'provider_id and model are required.',
      );
    }
    if (providerId == kLocalReadAloudProviderId) {
      if (model != kLocalReadAloudModelId) {
        return _error(
          emit,
          requestId,
          'unknown_model',
          'the local voice has one model.',
        );
      }
      return emit(
        _event(CanonicalEventTypes.readAloudVoicesResult, {
          'request_id': requestId,
          'voices': [
            for (final voice in kLocalReadAloudVoices)
              readAloudVoiceWire(voice),
          ],
        }),
      );
    }
    final binding = _bindingOf(providerId);
    if (binding == null) {
      return _providerRefusal(emit, requestId, providerId);
    }
    if (!binding.offers(model: model)) {
      return _error(
        emit,
        requestId,
        'unknown_model',
        'the provider offers no such model.',
      );
    }
    return emit(
      _event(CanonicalEventTypes.readAloudVoicesResult, {
        'request_id': requestId,
        'voices': [
          for (final voice in binding.voices) readAloudVoiceWire(voice),
        ],
      }),
    );
  }

  Future<void> _select(
    String requestId,
    Map<String, dynamic> payload,
    Future<void> Function(Map<String, dynamic>) emit,
  ) async {
    final providerId = _text(payload['provider_id']);
    final model = _text(payload['model']);
    final voice = _text(payload['voice']);
    if (providerId == null || model == null || voice == null) {
      return _error(
        emit,
        requestId,
        'invalid_request',
        'provider_id, model and voice are required.',
      );
    }
    final ReadAloudChoice choice;
    if (providerId == kLocalReadAloudProviderId) {
      if (model != kLocalReadAloudModelId) {
        return _error(
          emit,
          requestId,
          'unknown_model',
          'the local voice has one model.',
        );
      }
      if (localReadAloudVoiceName(voice) == null) {
        return _error(
          emit,
          requestId,
          'unknown_voice',
          'the local voice has no such voice.',
        );
      }
      choice = ReadAloudChoice.local(voice: voice);
    } else {
      final binding = _bindingOf(providerId);
      if (binding == null) {
        return _providerRefusal(emit, requestId, providerId);
      }
      if (!binding.offers(model: model)) {
        return _error(
          emit,
          requestId,
          'unknown_model',
          'the provider offers no such model.',
        );
      }
      if (!binding.offers(model: model, voice: voice)) {
        return _error(
          emit,
          requestId,
          'unknown_voice',
          'the provider offers no such voice.',
        );
      }
      choice = ReadAloudChoice.cloud(
        providerId: providerId,
        model: model,
        voice: voice,
      );
    }
    try {
      await _source.write(choice);
    } on Object {
      return _error(
        emit,
        requestId,
        'failed',
        'could not save the voice choice.',
      );
    }
    final state = readAloudStatePayload(
      state: _source.readState(),
      localInstalled: _localInstalled(),
      providers: _providers,
    );
    await emit(
      _event(CanonicalEventTypes.readAloudState, {
        'request_id': requestId,
        ...state,
      }),
    );
  }

  void _sample(
    String requestId,
    Map<String, dynamic> payload,
    Object client,
    Future<void> Function(Map<String, dynamic>) emit,
  ) {
    final providerId = _text(payload['provider_id']);
    final model = _text(payload['model']);
    final voice = _text(payload['voice']);
    final language = _text(payload['language']);
    if (providerId == null ||
        model == null ||
        voice == null ||
        language == null) {
      unawaited(
        _error(
          emit,
          requestId,
          'invalid_request',
          'provider_id, model, voice and language are required.',
        ),
      );
      return;
    }
    final sentence = readAloudSampleSentence(language);
    if (sentence == null) {
      unawaited(
        _error(
          emit,
          requestId,
          'unsupported_language',
          'the sample speaks ar or en only.',
        ),
      );
      return;
    }
    final TtsEngine engine;
    final TtsVoice ttsVoice;
    if (providerId == kLocalReadAloudProviderId) {
      if (model != kLocalReadAloudModelId) {
        unawaited(
          _error(
            emit,
            requestId,
            'unknown_model',
            'the local voice has one model.',
          ),
        );
        return;
      }
      if (localReadAloudVoiceName(voice) == null) {
        unawaited(
          _error(
            emit,
            requestId,
            'unknown_voice',
            'the local voice has no such voice.',
          ),
        );
        return;
      }
      ttsVoice = TtsVoice.values.byName(voice);
      engine =
          _localEngine?.call() ?? const UnavailableTtsEngine('not_installed');
    } else {
      final binding = _bindingOf(providerId);
      if (binding == null) {
        unawaited(_providerRefusal(emit, requestId, providerId));
        return;
      }
      if (!binding.offers(model: model)) {
        unawaited(
          _error(
            emit,
            requestId,
            'unknown_model',
            'the provider offers no such model.',
          ),
        );
        return;
      }
      if (!binding.offers(model: model, voice: voice)) {
        unawaited(
          _error(
            emit,
            requestId,
            'unknown_voice',
            'the provider offers no such voice.',
          ),
        );
        return;
      }
      ttsVoice = TtsVoice.male;
      final TtsEngine cloud = CloudTtsEngine(
        binding: binding,
        providers: _providers!,
        providerId: providerId,
        model: model,
        voice: voice,
        transport: _cloudTransport,
      );
      final cache = _sampleCache;
      engine = cache == null
          ? cloud
          : CachedReadAloudSampleEngine(
              inner: cloud,
              cache: cache,
              key: ReadAloudSampleCache.keyFor(
                templateId: binding.templateId,
                model: model,
                voiceId: voice,
                language: language,
              ),
            );
    }
    _sessions.speak(
      client: client,
      requestId: requestId,
      text: sentence,
      voice: ttsVoice,
      engine: engine,
      emit: (event, fields) => emit(_event(event, fields)),
    );
  }

  Future<void> _packageAction(
    String requestId,
    Map<String, dynamic> payload,
    Future<void> Function(Map<String, dynamic>) emit,
  ) async {
    final action = _text(payload['action']);
    if (action != 'install' && action != 'cancel' && action != 'delete') {
      return _error(
        emit,
        requestId,
        'invalid_request',
        'action must be install, cancel or delete.',
      );
    }
    final package = _package();
    if (package == null) {
      return _error(
        emit,
        requestId,
        'unsupported_platform',
        'no voice package is built for this device.',
      );
    }
    switch (action) {
      case 'cancel':
        _installs.cancel();
        await emit(
          _event(CanonicalEventTypes.readAloudPackageStatus, {
            'request_id': requestId,
            ..._packageStatus(package, installing: _installs.isRunning),
          }),
        );
      case 'delete':
        if (_installs.isRunning) {
          return _error(
            emit,
            requestId,
            'busy',
            'a voice package change is running.',
          );
        }
        try {
          await _voiceStore.delete(package);
        } on SttException catch (error) {
          await _error(emit, requestId, error.code, error.message);
        }
        await emit(
          _event(CanonicalEventTypes.readAloudPackageStatus, {
            'request_id': requestId,
            ..._packageStatus(package, installing: false),
          }),
        );
      case 'install':
        await _install(requestId, package, emit);
    }
  }

  Future<void> _install(
    String requestId,
    TtsVoicePackage package,
    Future<void> Function(Map<String, dynamic>) emit,
  ) async {
    if (!package.hosted) {
      await _error(
        emit,
        requestId,
        'not_hosted',
        'the voice package for ${package.target} is not hosted yet.',
      );
      await emit(
        _event(CanonicalEventTypes.readAloudPackageStatus, {
          'request_id': requestId,
          ..._packageStatus(package, installing: false),
        }),
      );
      return;
    }
    if (!_installs.isRunning) _installPhase = TtsVoiceInstallPhase.downloading;
    final settled = Completer<SttInstallOutcome>();
    final lease = _installs.start(
      package.target,
      observer: _PackageObserver(
        onProgress: (state) => unawaited(
          emit(
            _event(CanonicalEventTypes.readAloudPackageProgress, {
              'request_id': requestId,
              ..._progressPayload(state, package),
            }),
          ),
        ),
        onSettled: settled.complete,
      ),
      seedReceived: _seed(package),
      seedTotal: package.packedBytes,
    );
    if (lease == null) {
      return _error(
        emit,
        requestId,
        'busy',
        'a voice package change is running.',
      );
    }
    await emit(
      _event(CanonicalEventTypes.readAloudPackageStatus, {
        'request_id': requestId,
        ..._packageStatus(package, installing: true),
      }),
    );
    final outcome = await settled.future;
    final error = outcome.error;
    if (error != null && !outcome.cancelled) {
      await _error(emit, requestId, error.code, error.message);
    }
    await emit(
      _event(CanonicalEventTypes.readAloudPackageStatus, {
        'request_id': requestId,
        ..._packageStatus(package, installing: false),
      }),
    );
  }

  Future<void> _runInstall(
    String target, {
    required void Function(int received, int total) onProgress,
    required void Function(SttInstallPhase phase) onPhase,
    required bool Function() isCancelled,
  }) async {
    final package = _package();
    if (package == null) {
      throw const SttException(
        'unsupported_platform',
        'no voice package is built for this device.',
      );
    }
    await _voiceStore.install(
      package,
      onProgress: (_, received, total) => onProgress(received, total),
      onPhase: (phase) {
        _installPhase = phase;
        onPhase(switch (phase) {
          TtsVoiceInstallPhase.downloading => SttInstallPhase.downloading,
          TtsVoiceInstallPhase.verifying ||
          TtsVoiceInstallPhase.extracting => SttInstallPhase.verifying,
          TtsVoiceInstallPhase.activating => SttInstallPhase.activating,
        });
      },
      isCancelled: isCancelled,
    );
  }

  int _seed(TtsVoicePackage package) {
    final file = File(_voiceStore.partialPath(package));
    if (!file.existsSync()) return 0;
    final length = file.lengthSync();
    return length > package.packedBytes ? package.packedBytes : length;
  }

  Map<String, dynamic> _packageStatus(
    TtsVoicePackage package, {
    required bool installing,
  }) => {
    'package_id': TtsVoicePackage.id,
    'target': package.target,
    'version': package.version,
    'hosted': package.hosted,
    'installed': _voiceStore.isInstalled(package),
    'installing': installing,
    'download_bytes': package.packedBytes,
    'installed_bytes': package.unpackedBytes,
  };

  Map<String, dynamic> _progressPayload(
    SttInstallState state,
    TtsVoicePackage package,
  ) => {
    'package_id': TtsVoicePackage.id,
    'target': package.target,
    'received_bytes': state.receivedBytes,
    'total_bytes': state.totalBytes,
    'phase': _installPhase.name,
    'bytes_per_second': state.bytesPerSecond,
  };

  CloudTtsBinding? _bindingOf(String providerId) {
    final instance = _providers?.find(providerId);
    return instance == null ? null : boundCloudTtsBinding(instance.templateId);
  }

  Future<void> _providerRefusal(
    Future<void> Function(Map<String, dynamic>) emit,
    String requestId,
    String providerId,
  ) {
    final instance = _providers?.find(providerId);
    return instance == null
        ? _error(
            emit,
            requestId,
            'provider_not_found',
            'the provider connection no longer exists.',
          )
        : _error(
            emit,
            requestId,
            'unsupported_provider',
            'the provider offers no read-aloud voice.',
          );
  }

  Future<void> _error(
    Future<void> Function(Map<String, dynamic>) emit,
    String requestId,
    String code,
    String message,
  ) => emit(
    _event('error', {
      'request_id': requestId,
      'code': code,
      'message': message,
    }),
  );

  Map<String, dynamic> _event(String type, Map<String, dynamic> payload) =>
      buildAgentEventEnvelope(CanonicalEvent(type: type, payload: payload));

  static String? _text(Object? raw) {
    if (raw is! String) return null;
    final value = raw.trim();
    return value.isEmpty ? null : value;
  }
}

class _PackageObserver implements SttInstallObserver {
  _PackageObserver({required this.onProgress, required this.onSettled});

  final void Function(SttInstallState state) onProgress;
  final void Function(SttInstallOutcome outcome) onSettled;

  @override
  void onInstallProgress(SttInstallState state) => onProgress(state);

  @override
  void onInstallSettled(SttInstallOutcome outcome) => onSettled(outcome);
}
