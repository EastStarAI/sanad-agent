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
    TtsVoiceStore? voiceStore,
    TtsVoicePackage? Function()? package,
    TtsEngine Function()? localEngine,
    CloudTtsTransport? cloudTransport,
    ReadAloudSampleCache? sampleCache,
  }) : _sessions = sessions,
       _available = available,
       _source = source,
       _localInstalled = localInstalled,
       _instances = instances,
       _providers = providers,
       _getVoices = getVoices,
       _voiceStore = voiceStore,
       _package = package ?? currentTtsVoicePackage,
       _localEngine = localEngine,
       _cloudTransport = cloudTransport,
       _sampleCache = sampleCache;

  static const Set<String> commands = <String>{
    CanonicalEventTypes.readAloudSpeak,
    CanonicalEventTypes.readAloudCancel,
    CanonicalEventTypes.readAloudState,
    CanonicalEventTypes.readAloudOptions,
    CanonicalEventTypes.readAloudVoices,
    CanonicalEventTypes.readAloudSelect,
    CanonicalEventTypes.readAloudSample,
    CanonicalEventTypes.readAloudPackage,
  };

  final ReadAloudSessionOwner _sessions;

  /// Whether this Agent can read aloud with its chosen voice right now.
  final bool Function() _available;
  final ReadAloudSourceStore? _source;
  final bool Function()? _localInstalled;
  final List<ProviderInstance> Function()? _instances;
  final CloudProviderDirectory? _providers;
  final CloudTtsGet? _getVoices;
  final TtsVoiceStore? _voiceStore;
  final TtsVoicePackage? Function() _package;
  final TtsEngine Function()? _localEngine;
  final CloudTtsTransport? _cloudTransport;
  final ReadAloudSampleCache? _sampleCache;
  final _logger = Logger('ReadAloudCommandHandler');

  /// The one daemon-scoped package install (dictation's shared control).
  late final SttInstallControl _installs = SttInstallControl(
    runner: _runPackageInstall,
    onSettled: _publishPackageSettled,
  );

  /// Package channels and install leases, at most one per client.
  final Map<Object, _PackageChannel> _channels = {};
  final Map<Object, SttInstallLease> _observers = {};

  /// Latest phase for the wire; the control's phases cannot name extracting.
  TtsVoiceInstallPhase _installPhase = TtsVoiceInstallPhase.downloading;
  bool _deleting = false;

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
        unawaited(_options(client, requestId, emitEnvelope));
      case CanonicalEventTypes.readAloudPackage:
        unawaited(_packageAction(client, requestId, payload, emitEnvelope));
      case CanonicalEventTypes.readAloudVoices:
        unawaited(_voices(requestId, payload, emitEnvelope));
      case CanonicalEventTypes.readAloudSelect:
        unawaited(_select(requestId, payload, emitEnvelope));
      case CanonicalEventTypes.readAloudSample:
        _sample(client, requestId, payload, readingId, seq, emitEnvelope);
    }
  }

  Future<void> _options(Object client, String requestId, _Emit emit) async {
    // Registered before the answer is built so a returning client follows the
    // install from this command on; attached after the answer, so its first
    // sight is the snapshot below, not a progress tick ahead of it.
    final channel = _registerChannel(client, emit, requestId);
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
            if (_installs.state case final state?)
              'install': _installWire(state),
            'voices': [
              for (final voice in kLocalReadAloudVoices)
                readAloudVoiceWire(voice),
            ],
          },
        ],
        'providers': providers,
      }),
    );
    _observeInstall(channel);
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

  /// Speaks the fixed sample sentence in the given voice through the one
  /// session owner, without changing the stored choice. The voice and the
  /// provider are proven first ([_check], the same refusal codes as select),
  /// so no paid request is made for an unknown voice or an unready provider.
  /// A cloud answer is cached complete-only; the second hearing is free.
  void _sample(
    Object client,
    String requestId,
    Map<String, dynamic> payload,
    String? readingId,
    int? seq,
    _Emit emit,
  ) {
    final providerId = _text(payload['provider_id']);
    final model = _text(payload['model']);
    final voice = _text(payload['voice']);
    final language = _text(payload['language']);
    if (providerId == null ||
        model == null ||
        voice == null ||
        language == null) {
      unawaited(_sampleError(emit, requestId, 'invalid_request'));
      return;
    }
    final sentence = readAloudSampleSentence(language);
    if (sentence == null) {
      unawaited(_sampleError(emit, requestId, 'unsupported_language'));
      return;
    }
    final local = providerId == kLocalReadAloudProviderId;
    final expected = _connection(providerId);
    final cache = _sampleCache;
    final template = expected.template;
    final sampleKey = local || cache == null || template == null
        ? null
        : ReadAloudSampleCache.keyFor(
            templateId: template,
            model: model,
            voiceId: voice,
            language: language,
          );
    Future<TtsEngine> prepare(bool cacheOnly) async {
      await _check(providerId, model, expected, voice: voice);
      _verifyConnection(providerId, expected);
      if (local) {
        return _localEngine?.call() ??
            const UnavailableTtsEngine('not_installed');
      }
      final inner = readAloudEngineFor(
        state: ReadAloudSourceState(
          ReadAloudChoice.cloud(
            providerId: providerId,
            model: model,
            voice: voice,
          ),
        ),
        local: _localEngine?.call() ?? const UnavailableTtsEngine('failed'),
        providers: _providers,
        transport: _cloudTransport,
      );
      return sampleKey == null || inner is UnavailableTtsEngine
          ? inner
          : CachedReadAloudSampleEngine(
              inner: inner,
              cache: cache!,
              key: sampleKey,
              cacheOnly: cacheOnly,
              beforeRequest: () => _verifyConnection(providerId, expected),
            );
    }

    _sessions.speak(
      client: client,
      requestId: requestId,
      readingId: readingId,
      seq: seq,
      text: sentence,
      voice: local
          ? TtsVoice.values.asNameMap()[voice] ?? TtsVoice.male
          : TtsVoice.male,
      prepare: prepare,
      sample: true,
      sampleKey: sampleKey,
      emit: (event, fields) => emit(_event(event, fields)),
    );
  }

  Future<void> _sampleError(_Emit emit, String requestId, String code) => emit(
    _event(CanonicalEventTypes.readAloudError, {
      'request_id': requestId,
      'code': code,
    }),
  );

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

  /// Closed codes a package answer may carry, with fixed safe texts. A store
  /// or transfer message never reaches the wire: it can hold a local path.
  static const Set<String> _packageCodes = {
    'invalid_request',
    'unsupported_platform',
    'not_hosted',
    'busy',
    'storage_full',
    'checksum_mismatch',
    'download_failed',
    'extract_failed',
    'failed',
  };

  static String _safePackageCode(String? code) =>
      _packageCodes.contains(code) && code != 'cancelled' ? code! : 'failed';

  static String _packageMessage(String code) => switch (code) {
    'invalid_request' => 'action must be install, cancel or delete.',
    'unsupported_platform' => 'no voice package is built for this device.',
    'not_hosted' => 'the voice package is not hosted yet.',
    'busy' => 'another voice package change is running.',
    'storage_full' => 'not enough free space for the voice package.',
    'checksum_mismatch' => 'the voice package did not match its pinned digest.',
    'download_failed' => 'the voice package could not be downloaded.',
    'extract_failed' => 'the voice package could not be installed.',
    _ => 'the voice package change failed.',
  };

  /// One terminal answer for a refusal: the error only, never a status too.
  Future<void> _packageFail(_PackageChannel channel, String code) => _send(
    channel,
    _event('error', {
      'request_id': channel.requestId,
      'code': code,
      'message': _packageMessage(code),
    }),
  );

  Future<void> _packageAction(
    Object client,
    String requestId,
    Map<String, dynamic> payload,
    _Emit emit,
  ) async {
    final channel = _registerChannel(client, emit, requestId);
    final action = _text(payload['action']);
    if (action != 'install' && action != 'cancel' && action != 'delete') {
      return _packageFail(channel, 'invalid_request');
    }
    final package = _package();
    final store = _voiceStore;
    if (package == null || store == null) {
      return _packageFail(channel, 'unsupported_platform');
    }
    switch (action) {
      case 'cancel':
        _installs.cancel();
        await _sendStatus(channel, package, _installs.isRunning);
      case 'delete':
        if (_installs.isRunning || _deleting) {
          return _packageFail(channel, 'busy');
        }
        _deleting = true;
        try {
          await store.delete(package);
        } on SttException catch (error) {
          return _packageFail(channel, _safePackageCode(error.code));
        } on Object {
          return _packageFail(channel, 'failed');
        } finally {
          _deleting = false;
        }
        await _sendStatus(channel, package, false);
      case 'install':
        await _installPackage(channel, package, store);
    }
  }

  Future<void> _installPackage(
    _PackageChannel channel,
    TtsVoicePackage package,
    TtsVoiceStore store,
  ) async {
    if (!package.hosted) {
      return _packageFail(channel, 'not_hosted');
    }
    if (_deleting) return _packageFail(channel, 'busy');
    if (!_installs.isRunning) _installPhase = TtsVoiceInstallPhase.downloading;
    final lease = _installs.start(
      package.target,
      observer: _PackageObserver(this, channel),
      seedReceived: _seed(store, package),
      seedTotal: package.packedBytes,
    );
    if (lease == null) return _packageFail(channel, 'busy');
    _observers.remove(channel.client)?.detach();
    _observers[channel.client] = lease;
    // Joining and starting end the same way: the one terminal answer arrives
    // from _publishPackageSettled when the install settles.
    await lease.done;
  }

  /// The runner the shared control drives, keeping the honest phase name.
  Future<void> _runPackageInstall(
    String target, {
    required void Function(int received, int total) onProgress,
    required void Function(SttInstallPhase phase) onPhase,
    required bool Function() isCancelled,
  }) async {
    final package = _package();
    final store = _voiceStore;
    if (package == null || store == null) {
      throw const SttException(
        'unsupported_platform',
        'no voice package is built for this device.',
      );
    }
    await store.install(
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

  /// One terminal answer per observing channel, after the control released
  /// the install: a status, or one safe error — never both.
  void _publishPackageSettled(SttInstallOutcome outcome) {
    final package = _package();
    final channels = [for (final client in _observers.keys) ?_channels[client]];
    _observers.clear();
    final error = outcome.error;
    for (final channel in channels) {
      if (package == null) continue;
      if (error == null || outcome.cancelled) {
        unawaited(_sendStatus(channel, package, false));
      } else {
        unawaited(_packageFail(channel, _safePackageCode(error.code)));
      }
    }
  }

  void _onPackageProgress(_PackageChannel channel, SttInstallState state) {
    unawaited(
      _send(
        channel,
        _event(CanonicalEventTypes.readAloudPackageProgress, {
          'package_id': TtsVoicePackage.id,
          ..._installWire(state),
        }),
      ),
    );
  }

  Future<void> _sendStatus(
    _PackageChannel channel,
    TtsVoicePackage package,
    bool installing,
  ) => _send(
    channel,
    _event(
      CanonicalEventTypes.readAloudPackageStatus,
      _packageStatus(package, installing: installing),
    ),
  );

  Map<String, dynamic> _packageStatus(
    TtsVoicePackage package, {
    required bool installing,
  }) {
    final state = _installs.state;
    return {
      'package_id': TtsVoicePackage.id,
      'hosted': package.hosted,
      'installed': _voiceStore?.isInstalled(package) ?? false,
      'installing': installing,
      'download_bytes': package.packedBytes,
      'installed_bytes': package.unpackedBytes,
      'install': ?(installing && state != null ? _installWire(state) : null),
    };
  }

  Map<String, dynamic> _installWire(SttInstallState state) => {
    'received_bytes': state.receivedBytes,
    'total_bytes': state.totalBytes,
    'phase': _installPhase.name,
    'bytes_per_second': state.bytesPerSecond,
  };

  int _seed(TtsVoiceStore store, TtsVoicePackage package) {
    try {
      final file = File(store.partialPath(package));
      if (!file.existsSync()) return 0;
      final length = file.lengthSync();
      return length > package.packedBytes ? package.packedBytes : length;
    } on Object {
      return 0;
    }
  }

  /// The channel for [client], refreshed with this command's emit (a hosted
  /// emit is bound to one operation, so the destination is replaced in place).
  _PackageChannel _registerChannel(
    Object client,
    _Emit emit,
    String requestId,
  ) {
    final existing = _channels[client];
    if (existing != null) {
      existing.emit = emit;
      existing.requestId = requestId;
      return existing;
    }
    final channel = _PackageChannel(client, emit, requestId);
    _channels[client] = channel;
    return channel;
  }

  void _observeInstall(_PackageChannel channel) {
    if (_observers.containsKey(channel.client)) return;
    final lease = _installs.attach(observer: _PackageObserver(this, channel));
    if (lease != null) _observers[channel.client] = lease;
  }

  void _detachWhere(bool Function(Object client) test) {
    for (final client in _channels.keys.toList(growable: false)) {
      if (test(client)) _detachChannel(client);
    }
  }

  /// Detaches [client]'s messages; the download is the daemon's, not theirs.
  void _detachChannel(Object client) {
    _channels.remove(client);
    _observers.remove(client)?.detach();
  }

  /// Sends, containing a failed send: a dead channel detaches, install runs.
  Future<void> _send(
    _PackageChannel channel,
    Map<String, dynamic> envelope,
  ) async {
    try {
      await channel.emit(envelope);
    } on Object {
      _detachChannel(channel.client);
    }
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
        'unsupported_language' => 'the sample speaks ar or en only.',
        'provider_not_found' => 'the provider is not connected.',
        'unsupported_provider' => 'the provider offers no voice.',
        'sign_in_invalid' => 'the provider sign-in is no longer valid.',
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

  void localClientLeft(Object client) {
    _detachChannel(client);
    _sessions.cancelClients((other) => other == client, answer: false);
  }

  void relayLost() {
    _detachWhere((client) => client is HostedReadAloudClient);
    _sessions.cancelClients(
      (client) => client is HostedReadAloudClient,
      answer: false,
    );
  }

  void hostedClientsLeft(Set<String> instanceIds) {
    _detachWhere(
      (client) =>
          client is HostedReadAloudClient &&
          instanceIds.contains(client.instanceId),
    );
    _sessions.cancelClients(
      (client) =>
          client is HostedReadAloudClient &&
          instanceIds.contains(client.instanceId),
      answer: true,
    );
  }
}

/// One client's package destination, held by its observer so a later command
/// can replace the emit in place; a channel that leaves hears nothing more.
class _PackageChannel {
  _PackageChannel(this.client, this.emit, this.requestId);

  final Object client;
  _Emit emit;
  String requestId;
}

/// Maps ticks onto `read_aloud.package_progress`; the one ending belongs to
/// the handler's settle publication after the control releases the install.
class _PackageObserver implements SttInstallObserver {
  _PackageObserver(this._handler, this._channel);

  final ReadAloudCommandHandler _handler;
  final _PackageChannel _channel;

  @override
  void onInstallProgress(SttInstallState state) =>
      _handler._onPackageProgress(_channel, state);

  @override
  void onInstallSettled(SttInstallOutcome outcome) {}
}
