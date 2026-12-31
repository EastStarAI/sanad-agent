/// Dictation service: readiness, model catalog control, and channel sessions.
library;

import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:sanad_release_contract/release_contract.dart';
import 'package:sanad_stt_sherpa/sanad_stt_sherpa.dart'
    show sherpaNativeSourceDirectory;

import 'cloud_batch_transport.dart';
import 'cloud_provider_directory.dart';
import 'cloud_transcription_bindings.dart';
import 'dictation_cloud.dart';
import 'dictation_connection.dart';
import 'dictation_control.dart';
import 'dictation_source.dart';
import 'dictation_session.dart';
import 'dictation_status.dart';
import 'groq_transcription.dart';
import 'stt_engine.dart';
import 'stt_catalog.dart';
import 'stt_model_store.dart';
import 'stt_native_platform.dart';
import 'stt_preparation_log.dart';
import 'stt_settings.dart';
import 'stt_types.dart';
import 'whispercpp_bindings.dart';

/// Readiness/installation/model-selection surface for local dictation.
///
/// `supports_dictation` is true when the device can run the runtime at all
/// (enabled in config, supported platform). Whether a model is installed is a
/// separate status flag, because the first mic press is what installs it.
class DictationService implements DictationControlHost {
  DictationService({
    required this.sanadHome,
    SttEngine Function()? engineFactory,
    SttEngine Function(SttModelFiles files)? engineFor,
    HttpClient Function()? httpClient,
    bool? platformSupported,
    Future<void> Function()? runtimeInstaller,
    String? nativeRuntimeRoot,
    String? checkoutRoot,
    SttEngineAvailability availability = const SttEngineAvailability.build(),
    bool Function()? whisperRuntimeAvailable,
    SttModelStore? store,
    CloudProviderDirectory? cloudProviders,
    CloudBatchTransport Function()? cloudTransport,
  }) : _engineFactory = engineFactory ?? SherpaSttEngine.new,
       _cloudProviders = cloudProviders,
       _cloudTransport = cloudTransport ?? HttpCloudBatchTransport.new,
       _engineFor = engineFor,
       _whisperRuntimeAvailable =
           whisperRuntimeAvailable ?? (() => WhisperCppLibrary.isAvailable),
       _platformSupported = platformSupported ?? _nativeTargetSupported(),
       _runtimeInstaller = runtimeInstaller,
       _availability = availability,
       _checkoutRoot = checkoutRoot ?? Directory.current.path,
       _nativeRoot = Directory(
         nativeRuntimeRoot ??
             '${File(Platform.resolvedExecutable).parent.path}/native',
       ) {
    _store =
        store ?? SttModelStore(httpClient: httpClient, sanadHome: sanadHome);
    _sourceStore = DictationSourceStore(sanadHome: sanadHome);
    _control = DictationControl(this);
    try {
      _settings = SttSettings.load(sanadHome: sanadHome);
      _configError = null;
    } on SttException catch (error) {
      _settings = const SttSettings();
      _configError = error;
    }
    _scheduleWhisperVadBackfill();
  }

  final Logger _logger = Logger('DictationService');
  final String sanadHome;
  final SttEngine Function() _engineFactory;

  /// Overrides runtime selection for a resolved model. It exists so a channel
  /// test can exercise the real lease/start path without loading native code.
  final SttEngine Function(SttModelFiles files)? _engineFor;
  final bool _platformSupported;

  /// Which engines this build can run. Injected so both builds are testable.
  final SttEngineAvailability _availability;

  /// Provider connections a chosen cloud transcription source names.
  final CloudProviderDirectory? _cloudProviders;

  /// Batch transport a cloud recognizer uses; faked in tests.
  final CloudBatchTransport Function() _cloudTransport;

  /// Whether the whisper.cpp shim is on disk for this CPU.
  ///
  /// Injected for the same reason as [_engineFor]: a channel test exercises the
  /// real start/lease path with a fake engine, and the file probe would
  /// otherwise refuse a session that the test deliberately supplies.
  final bool Function() _whisperRuntimeAvailable;

  /// The engines this build can run.
  SttEngineAvailability get availability => _availability;

  /// Re-installs the packaged native runtime for a released Agent.
  ///
  /// The update layer owns the manifest and the executable path, so the retry is
  /// injected instead of duplicated here: a failed runtime install disables
  /// dictation only, and this is the path back. Null means the checkout has no
  /// packaged installer (a source run, which uses the developer tool instead).
  final Future<void> Function()? _runtimeInstaller;

  /// Directory the packaged installers write beside (`<exe dir>/native`).
  final Directory _nativeRoot;

  /// True while an injected runtime re-install is in flight, so readiness says
  /// "preparing" instead of repeating the failure it is retrying.
  bool _runtimeRetryInFlight = false;

  /// The checkout that owns the developer acquisition tool and its durable log.
  ///
  /// Defaults to the working directory, which is where a source run starts the
  /// daemon; it is injected so a test never depends on a process-wide value
  /// another suite may be holding.
  final String _checkoutRoot;

  /// Last runtime problem written to the log, so readiness reports a fact once.
  String? _loggedRuntimeProblem;

  late final SttModelStore _store;
  late final DictationSourceStore _sourceStore;
  late final DictationControl _control;
  late SttSettings _settings;
  SttException? _configError;
  bool _whisperVadBackfillStarted = false;

  /// Upgrades an older Home whose whisper checkpoint predates the optional
  /// Silero VAD. The fetch is one-shot and detached from takes: a missing or
  /// failed VAD keeps batch dictation usable until a later daemon start.
  void _scheduleWhisperVadBackfill() {
    if (_whisperVadBackfillStarted) return;
    _whisperVadBackfillStarted = true;
    final entry = _whisperVadBackfillEntry();
    if (entry == null) return;
    unawaited(_runWhisperVadBackfill(entry));
  }

  SttCatalogEntry? _whisperVadBackfillEntry() {
    if (!_availability.whisperCpp) return null;
    if (_configError != null) return null;
    final selected = sttEntryById(selectedModelId);
    final candidates = <SttCatalogEntry>[
      ?selected,
      ...usableSttEntries(_availability),
    ];
    for (final entry in candidates) {
      if (entry.engine != SttEngineKind.whisperCpp || !entry.hosted) continue;
      if (entry.files.any((file) => file.url.isEmpty)) continue;
      if (!_store.statusOf(entry).installed) continue;
      if (File(_store.whisperVadPath).existsSync()) return null;
      return entry;
    }
    return null;
  }

  Future<void> _runWhisperVadBackfill(SttCatalogEntry entry) async {
    try {
      await _store.install(entry);
      if (File(_store.whisperVadPath).existsSync()) {
        _logger.info('dictation whisper VAD ready: ${entry.id}');
      }
    } on SttException catch (error) {
      _logger.warning('dictation whisper VAD unavailable: ${error.code}');
    } on Object {
      _logger.warning('dictation whisper VAD unavailable: download_failed');
    }
  }

  SttModelStore get store => _store;
  SttSettings get settings => _settings;

  /// Shared catalog/install/selection/preparation surface for every channel.
  DictationControl get control => _control;

  /// Platform verdict from the single native target table.
  ///
  /// A second `Platform`/`Abi` catalog here is exactly the drift that made a
  /// buildable Intel runtime report `unsupported_platform`: the table owns which
  /// OS/architecture pairs can dictate, and this only consumes that answer. An
  /// unresolvable host is unsupported, never optimistically enabled.
  static bool _nativeTargetSupported() =>
      SttNativeTarget.tryCurrent()?.dictationSupported ?? false;

  SttReadiness readiness() {
    if (_configError != null) {
      // The parser message can carry YAML line context and English prose; the
      // event carries the stable code only.
      _logger.warning('dictation config invalid: ${_configError!.code}');
      return const SttReadiness.unavailable('config_invalid');
    }
    if (!_settings.enabled) {
      return const SttReadiness.unavailable('dictation_disabled');
    }
    if (!_platformSupported) {
      return const SttReadiness.unavailable('unsupported_platform');
    }
    // A stored source that cannot be read or understood is its own refusal:
    // no engine (local or cloud) runs until the user chooses a source again.
    final sourceState = transcriptionSourceState;
    if (sourceState.isInvalid) {
      return SttReadiness.unavailable(
        sourceState.error!.code,
        isSupported: true,
      );
    }
    // A cloud source sends to its provider and loads no local model, so an
    // absent local install never blocks it. Its failures (missing key, refusal)
    // surface on the press from the recognizer, never here.
    if (sourceState.choice != null) {
      return const SttReadiness.ready();
    }
    // A build with no usable engine cannot dictate at all. It reports the same
    // stable code a device without dictation reports, because from the Client's
    // point of view there is nothing to start.
    if (defaultUsableSttEntry(_availability) == null) {
      return const SttReadiness.unavailable('dictation_unavailable');
    }
    // One resolution answers both remaining facts: which engine the session
    // would load, and whether there is a model to load at all. Deriving them
    // from the same call is what keeps readiness and the session start from
    // disagreeing about a `stt.model_path` override or a half-installed entry.
    SttModelFiles? files;
    try {
      files = _store.resolve(_settings, selectedModelId: selectedModelId);
    } on Object {
      files = null;
    }
    final engine = files?.engine ?? selectedEntry?.engine;
    // A recorded packaged-runtime failure (or an in-flight retry) blocks a
    // complete but stale runtime from reporting ready: the files a previous
    // release installed still load beside the new executable.
    if (_runtimeRetryInFlight || NativeRuntimeInstall.read(_nativeRoot) != null) {
      return SttReadiness.unavailable(_nativeRuntimeReason(), isSupported: true);
    }
    // The runtime comes before the model: a missing engine makes every model
    // useless, and it is the reason with a build/download action behind it.
    if (engine == SttEngineKind.sherpa && sherpaNativeDirectory == null) {
      return const SttReadiness.unavailable(
        'sherpa_runtime_missing',
        isSupported: true,
      );
    }
    // Whisper needs its native shim on disk. Report that as its own reason so a
    // fresh clone shows "run ensure_native_stt" instead of a generic failure.
    if (engine == SttEngineKind.whisperCpp && !_whisperRuntimeAvailable()) {
      return SttReadiness.unavailable(
        _nativeRuntimeReason(),
        isSupported: true,
      );
    }
    // Readiness is about starting a session, and a session needs a model as
    // much as it needs an engine. Leaving this out reported a Home with zero
    // installed models as ready, so the mic started a session that the daemon
    // immediately refused with `model_not_installed` — and the install sheet,
    // which only opens for a device that is not ready, never appeared.
    if (files == null) {
      return const SttReadiness.unavailable(
        'model_not_installed',
        isSupported: true,
      );
    }
    return const SttReadiness.ready();
  }

  /// Why the native runtime cannot be used right now, as a stable machine code.
  ///
  /// Four facts, most specific first, and each one answers a different remedy:
  ///
  ///   * an attempt is running — wait;
  ///   * the packaged runtime was downloaded and refused — re-fetch it;
  ///   * the last attempt the user started has a verdict — read that verdict,
  ///     because the retry must not look like it did nothing;
  ///   * nothing is installed — acquire one.
  ///
  /// A recorded install failure outranks a preparation verdict because it is the
  /// more specific cause: it names what the packaged installer refused, and
  /// `prepareRuntime` retries exactly that.
  String _nativeRuntimeReason() {
    if (_runtimeRetryInFlight || WhisperCppLibrary.isBeingPrepared) {
      return 'native_runtime_preparing';
    }
    final cause = NativeRuntimeInstall.read(_nativeRoot);
    if (cause != null) {
      _logRuntimeProblemOnce('dictation runtime install failed: $cause');
      return NativeRuntimeInstall.readinessReason;
    }
    // The durable log is the only surviving record of an attempt that ran in a
    // detached child, so readiness projects its newest verdict instead of
    // forgetting what the user's press just produced. Reading it adds no second
    // source of truth: the tool already writes these keys for `sanad-dev`.
    final outcome = _preparationOutcome();
    if (outcome != null && outcome.failed) {
      _logRuntimeProblemOnce(
        'dictation runtime preparation failed: stage=${outcome.stage} '
        'cause=${outcome.failure} log=native/$sttPreparationLogFileName',
      );
      return sttPreparationFailedReason;
    }
    final missing = WhisperCppLibrary.missingRuntimeLibraries;
    if (missing.isNotEmpty) {
      _logRuntimeProblemOnce(
        'dictation runtime is incomplete: missing ${missing.join(', ')}',
      );
    }
    return 'native_runtime_missing';
  }

  /// Logs one runtime problem per distinct message.
  ///
  /// Readiness is asked on every status request, so an unconditional line would
  /// repeat the same fact on every press and every reconnect. A changed message
  /// is a changed fact and is worth one line.
  void _logRuntimeProblemOnce(String message) {
    if (_loggedRuntimeProblem == message) return;
    _loggedRuntimeProblem = message;
    _logger.warning(message);
  }

  /// The newest preparation verdict this device can see.
  ///
  /// Several roots can hold a log — the packaged runtime directory and the
  /// checkout the developer tool writes into — so the newest write wins instead
  /// of a fixed precedence that would report a stale attempt from one root while
  /// the other holds the verdict the user just produced.
  SttPreparationOutcome? _preparationOutcome() {
    // A released Agent keeps its attempt log in its own runtime root. A source
    // run executes a Dart VM from the SDK, so its log lands in the checkout
    // instead — and that checkout is exactly the one that ships the tool.
    final roots = <Directory>[
      _nativeRoot,
      if (_developerTool != null)
        ...sttPreparationLogRoots(
          executableDirectory: File(Platform.resolvedExecutable).parent.path,
          workingDirectory: _checkoutRoot,
        ),
    ];
    File? newest;
    DateTime? newestAt;
    for (final root in roots) {
      final file = File('${root.path}/$sttPreparationLogFileName');
      if (!file.existsSync()) continue;
      final at = file.lastModifiedSync();
      if (newestAt == null || at.isAfter(newestAt)) {
        newest = file;
        newestAt = at;
      }
    }
    if (newest == null) return null;
    return sttPreparationOutcome(newest.parent);
  }

  /// The developer acquisition tool, when this process runs from a checkout that
  /// has one.
  ///
  /// It is also the ownership proof for the durable log: only a checkout that can
  /// start that tool writes `native/.stt-prepare.log`, so a released Agent never
  /// has its readiness decided by a stray file in whatever directory it happens
  /// to be started from.
  File? get _developerTool {
    final tool = File('$_checkoutRoot/tool/ensure_native_stt.dart');
    return tool.existsSync() ? tool : null;
  }

  /// Starts `tool/ensure_native_stt.dart` in the background.
  ///
  /// A source checkout builds the shim with the developer tool; a released Agent
  /// has no such tool and re-installs the verified release runtime instead. Both
  /// are non-blocking retries: the caller answers with status, and readiness
  /// reports `native_runtime_preparing` until the attempt settles.
  ///
  /// Returns false when this checkout can neither build nor re-install the
  /// runtime, so the caller reports the manual instruction instead of pretending
  /// a retry started.
  @override
  bool prepareNativeRuntime() {
    final workingDirectory = _checkoutRoot;
    final tool = _developerTool;
    if (tool != null) {
      // Bound the log before the redirect opens it: the shell owns the handle
      // after that, and this process cannot truncate a file the shell is
      // appending to. Without the reset a repeated retry grew it without limit.
      resetBoundedSttPreparationLog(Directory('$workingDirectory/native'));
      final logFile = 'native/$sttPreparationLogFileName';
      final command = 'fvm dart run tool/ensure_native_stt.dart >> $logFile 2>&1';
      try {
        unawaited(
          Process.start(
            Platform.isWindows ? 'cmd' : '/bin/sh',
            Platform.isWindows ? ['/c', command] : ['-c', command],
            workingDirectory: workingDirectory,
            mode: ProcessStartMode.detached,
          ),
        );
        _logger.info('native dictation prepare requested');
        return true;
      } on Object catch (error) {
        _logger.warning('native dictation prepare unavailable: $error');
        return false;
      }
    }
    final installer = _runtimeInstaller;
    if (installer == null) {
      _logger.warning('native dictation prepare unavailable: no installer');
      return false;
    }
    if (_runtimeRetryInFlight) {
      _logger.info('native dictation runtime re-install already running');
      return true;
    }
    _runtimeRetryInFlight = true;
    unawaited(_retryPackagedRuntime(installer));
    _logger.info('native dictation runtime re-install requested');
    return true;
  }

  Future<void> _retryPackagedRuntime(Future<void> Function() installer) async {
    try {
      await installer();
      final cause = NativeRuntimeInstall.read(_nativeRoot);
      if (cause == null) {
        _logger.info('native dictation runtime re-install succeeded');
      } else {
        _logger.warning('native dictation runtime re-install failed: $cause');
      }
    } on Object catch (error) {
      _logger.warning(
        'native dictation runtime re-install failed: ${error.runtimeType}',
      );
    } finally {
      _runtimeRetryInFlight = false;
    }
  }

  /// Reloads `config.yaml` so an edited file takes effect without a restart.
  void reloadSettings() {
    try {
      _settings = SttSettings.load(sanadHome: sanadHome);
      _configError = null;
    } on SttException catch (error) {
      _configError = error;
    }
    // A config that no longer keeps models warm must not leave one resident.
    if (!_settings.keepsModelWarm) unawaited(unloadWarmEngine());
  }

  Future<void> _writeSelection(String modelId) async {
    final entry = sttEntryById(modelId);
    if (entry == null) {
      throw SttException('model_unknown', 'model "$modelId" is not in the catalog');
    }
    if (!_availability.supports(entry.engine)) {
      // The model sheet never offers such a row, so this only answers a stale
      // client or a hand-written command: say why instead of writing a selection
      // that the next session cannot load.
      throw SttException(
        'model_unavailable',
        'model "$modelId" needs the ${entry.engine.name} engine, which this '
            'build does not include',
      );
    }
    await _store.writeSelectionId(modelId);
  }

  /// Deletes one installed catalog model that this device is not using.
  ///
  /// The model in use is refused (`model_in_use`) because deleting it would
  /// leave the next take without a recognizer; the user chooses another model
  /// first. The shared VAD asset stays on disk.
  @override
  Future<void> deleteModel(String modelId) async {
    final entry = sttEntryById(modelId);
    if (entry == null) {
      throw SttException('model_unknown', 'model "$modelId" is not in the catalog');
    }
    if (modelId == selectedModelId) {
      throw SttException(
        'model_in_use',
        'choose another model before deleting "$modelId"',
      );
    }
    await _store.removeModel(modelId);
  }

  /// Persists the selected model — the same owner the `select` command uses, so
  /// the model sheet and the Device settings page can never disagree.
  ///
  /// An acknowledged local selection also ends any stored cloud source, so an
  /// existing Client that only knows `select` never leaves the next take on a
  /// cloud provider. It also repairs an invalid stored source file.
  @override
  Future<void> selectModel(String modelId) async {
    await _writeSelection(modelId);
    await _sourceStore.clear();
    await unloadWarmEngine();
  }

  /// What reading the stored source found: internal, a cloud choice, or a
  /// typed error for an invalid/unreadable file.
  DictationSourceState get transcriptionSourceState =>
      _sourceStore.readState();

  /// The stored transcription source choice, or null when no valid cloud choice
  /// is stored (absent or invalid).
  DictationSourceChoice? get transcriptionSourceChoice =>
      transcriptionSourceState.choice;

  /// Where dictation sends audio, readable before the press: provider, place,
  /// mode and language. Never carries a credential.
  Map<String, dynamic> transcriptionSourcePayload() {
    final state = transcriptionSourceState;
    final choice = state.choice;
    return transcriptionSourceProjection(
      choice: choice,
      error: state.error,
      provider: choice == null
          ? null
          : _cloudProviders?.find(choice.providerId),
      language: _settings.language,
      selectedEntry: selectedEntry,
    );
  }

  /// Chooses one cloud transcription provider for this Home (746h).
  ///
  /// Validation happens before the write: only a bound wire is offered, and a
  /// refusal leaves the stored choice and every local model untouched.
  Future<void> selectCloudTranscriptionSource({
    required String providerId,
    CloudDictationMode mode = CloudDictationMode.batch,
    String? language,
  }) async {
    final provider = _cloudProviders?.find(providerId);
    if (provider == null) {
      throw SttException(
        'source_not_found',
        'no provider connection with id "$providerId"',
      );
    }
    if (boundCloudTranscriptionFor(
          templateId: provider.templateId,
          mode: mode,
        ) ==
        null) {
      throw CloudDictationFailure.unsupportedSource(mode);
    }
    final lang = (language ?? _settings.language).trim();
    if (lang.isEmpty || lang.length > 8) {
      throw const SttException(
        'source_invalid',
        'the transcription language is invalid',
      );
    }
    await _sourceStore.write(
      DictationSourceChoice(providerId: providerId, mode: mode, language: lang),
    );
    await unloadWarmEngine();
  }

  /// Returns this Home to the internal dictation model.
  Future<void> selectInternalTranscriptionSource() async {
    await _sourceStore.clear();
  }

  /// Resolves what the next dictation session will run.
  ///
  /// A stored cloud choice always yields a cloud target and never falls back to
  /// the internal model; only a Home that never chose a source resolves local
  /// model files. An invalid stored source resolves to nothing — readiness
  /// already refuses it before this is reached, so neither engine runs.
  DictationTarget? resolveDictationTarget() {
    final state = transcriptionSourceState;
    if (state.isInvalid) return null;
    final choice = state.choice;
    if (choice != null) return DictationTarget.cloud(_cloudSource(choice));
    final files = _store.resolve(
      _settings,
      selectedModelId: selectedModelId,
    );
    return files == null ? null : DictationTarget.local(files);
  }

  CloudTranscriptionSource _cloudSource(DictationSourceChoice choice) {
    final provider = _cloudProviders?.find(choice.providerId);
    return CloudTranscriptionSource(
      providerId: choice.providerId,
      templateId: provider?.templateId ?? '',
      providerName: provider?.displayName ?? '',
      mode: choice.mode,
      language: choice.language,
    );
  }

  /// Starts the engine for one resolved target: the cloud recognizer for a
  /// cloud target, the local model otherwise.
  Future<SttEngine> acquireDictationTarget(DictationTarget target) async {
    final cloud = target.cloud;
    if (cloud != null) return _acquireCloudEngine(cloud);
    return acquireEngine(target.files!);
  }

  Future<SttEngine> _acquireCloudEngine(CloudTranscriptionSource source) async {
    final directory = _cloudProviders;
    final instance = directory?.find(source.providerId);
    final binding = instance == null
        ? null
        : boundCloudTranscriptionFor(
            templateId: instance.templateId,
            mode: source.mode,
          );
    final CloudTranscriptionEngine engine;
    if (directory == null || instance == null) {
      engine = UnavailableCloudEngine(
        failure: CloudDictationFailure.sourceNotFound(),
        modelId: cloudModelId(source),
        language: source.language,
      );
    } else if (binding == null) {
      engine = UnavailableCloudEngine(
        failure: CloudDictationFailure.unsupportedSource(source.mode),
        modelId: cloudModelId(source),
        language: source.language,
      );
    } else if (binding == kGroqBatchTranscription) {
      engine = GroqBatchRecognizer(
        source: source.copyWith(
          templateId: instance.templateId,
          providerName: instance.displayName,
        ),
        directory: directory,
        transport: _cloudTransport(),
        binding: binding,
      );
    } else {
      engine = UnavailableCloudEngine(
        failure: CloudDictationFailure.unsupportedSource(source.mode),
        modelId: cloudModelId(source),
        language: source.language,
      );
    }
    await engine.start(
      cloudModelFiles(modelId: engine.modelId, language: source.language),
      modelId: engine.modelId,
    );
    return engine;
  }

  /// Persists the Device settings dictation toggle.
  ///
  /// `config.yaml` owns the key when it names it explicitly; refusing is the
  /// truthful outcome, because the next reload would silently discard the
  /// write.
  Future<void> applyEnabled(bool enabled) async {
    if (_settings.enabledManagedByConfig) {
      throw SttException(
        'managed_externally',
        'stt.enabled is set in config.yaml',
      );
    }
    await SttRuntimePreferences.writeEnabled(
      sanadHome: sanadHome,
      enabled: enabled,
    );
    reloadSettings();
    if (!enabled) await unloadWarmEngine();
  }

  /// Explicit config beats a per-device selection, which beats the default.
  ///
  /// Every answer is filtered through this build's engine availability: a
  /// selection that names a model whose engine was not compiled in falls back to
  /// the default usable entry instead of failing at load time.
  @override
  String get selectedModelId {
    if (_settings.modelPath?.trim().isNotEmpty ?? false) return 'path-override';
    if (_settings.modelId.isNotEmpty) return _usableIdOrFallback(_settings.modelId);
    final selection = _store.readSelectionId();
    if (selection != null) {
      // A retired entry stays in the catalog so an old install still resolves
      // its files, but it must never remain the active choice: the 20M streaming
      // build is hidden precisely because it cannot transcribe a first word.
      final entry = sttEntryById(selection);
      if (entry != null && !entry.hidden && _availability.supports(entry.engine)) {
        return selection;
      }
    }
    return defaultUsableSttEntry(_availability)?.id ?? defaultSttEntry.id;
  }

  /// [id] when this build can run it, else the default usable entry.
  String _usableIdOrFallback(String id) {
    final entry = sttEntryById(id);
    if (entry != null && _availability.supports(entry.engine)) return id;
    return defaultUsableSttEntry(_availability)?.id ?? id;
  }

  SttCatalogEntry? get selectedEntry => sttEntryById(selectedModelId);

  /// True while a dictation session holds the engine. A second session is
  /// refused instead of loading a second copy of the model.
  bool get isBusy => _sessionOwner != null;

  /// The connection that currently owns the lease.
  ///
  /// Ownership is a token, not a counter: a status-only, refused, or busy
  /// channel closing must never free another channel's live session.
  Object? _sessionOwner;

  /// Takes the daemon-wide dictation lease for [owner].
  bool acquireSession(Object owner) {
    if (_sessionOwner != null) return false;
    _sessionOwner = owner;
    return true;
  }

  /// Releases the lease only when [owner] still holds it.
  void releaseSession(Object owner) {
    if (identical(_sessionOwner, owner)) _sessionOwner = null;
  }

  bool ownsSession(Object owner) => identical(_sessionOwner, owner);

  // --- Warm recogniser -------------------------------------------------------
  //
  // Reloading the model for every session dominated the latency the owner
  // measured (3.5 s decode, plus a load that hidden the first word). A warm
  // engine keeps the same model for `settings.modelIdleMinutes` after a session
  // ends, so a burst of dictation pays the load once; an idle timer frees it so
  // the daemon does not hold a model the user stopped using.

  SttEngine? _warmEngine;
  String? _warmModelId;
  String? _warmVad;
  final Expando<String> _engineVads = Expando<String>('sttEngineVad');
  Timer? _warmTimer;

  /// True while a recogniser is kept loaded but idle.
  bool get hasWarmEngine => _warmEngine != null;

  /// Directory the packaged sherpa libraries were installed into, or null.
  ///
  /// A released Agent ships them in `native/<tag>/sherpa/` beside the executable
  /// (see [SttNativeTarget.sherpaLibraries]); a source checkout has no such
  /// directory, so the engine resolves the library from the pub cache itself.
  /// The answer is computed, never cached: the runtime can be installed while
  /// the daemon is running.
  /// Directory that holds the sherpa libraries this process loads, or null.
  ///
  /// The packaged payload comes first: a released Agent carries the verified
  /// `native/<tag>/sherpa/` copy inside its runtime archive. A source checkout
  /// has no such directory, and there the engine's own package resolution holds
  /// the same libraries — the release tool stages from exactly that directory.
  ///
  /// The path is resolved here, on the main isolate, and handed to the worker
  /// explicitly. Passing null would leave the engine to resolve the library
  /// itself: on macOS that is `DynamicLibrary.process()`, which only works
  /// inside a Flutter host and silently fails in a pure-Dart daemon.
  String? get sherpaNativeDirectory {
    if (!_availability.sherpa) return null;
    final target = SttNativeTarget.tryCurrent();
    if (target == null) return null;
    final probe = target.sherpaLibraries.first;
    final packaged = '${_nativeRoot.path}/${target.nativeDirectory}'
        '/${target.sherpaNativeSubdirectory}';
    if (File('$packaged/$probe').existsSync()) return packaged;
    final source = sherpaNativeSourceDirectory();
    if (source != null && File('$source/$probe').existsSync()) return source;
    return null;
  }

  /// Starts (or reuses) the engine for [files].
  Future<SttEngine> acquireEngine(SttModelFiles files) async {
    final warm = _warmEngine;
    if (warm != null) {
      _warmTimer?.cancel();
      _warmTimer = null;
      _warmEngine = null;
      final sameModel = _warmModelId == files.modelId;
      final sameVad = _warmVad == files.vad;
      _warmModelId = null;
      _warmVad = null;
      if (sameModel && sameVad && warm.warmReusable) {
        await warm.reset();
        _logger.info('dictation reusing warm model=${files.modelId}');
        return warm;
      }
      await warm.dispose();
    }
    // At most one retired worker may still be freeing while a replacement
    // loads. The first replacement press does not wait; a further press
    // waits for the serialized retiree disposals before loading a third
    // model, so native models never stack without bound.
    while (_pendingRetiredDisposals > 1) {
      await _retiredDisposals;
    }
    final engine = createEngineFor(files);
    try {
      await engine.start(
        files,
        modelId: files.modelId,
        threads: _settings.threads,
        useGpu: _settings.useGpu,
        sherpaNativeDir: sherpaNativeDirectory,
      );
    } on Object {
      await engine.dispose();
      rethrow;
    }
    _engineVads[engine] = files.vad;
    return engine;
  }

  /// Serialized disposals of retired engines, and how many are still
  /// freeing their native model. At most one disposal runs at a time and a
  /// press that would load a third model waits for these (see
  /// [acquireEngine]); the lease itself never waits.
  Future<void> _retiredDisposals = Future<void>.value();
  int _pendingRetiredDisposals = 0;

  void _queueRetiredDispose(SttEngine engine, String modelId) {
    _logger.warning(
      'dictation disposing released engine model=$modelId',
    );
    _pendingRetiredDisposals++;
    _retiredDisposals = _retiredDisposals.then((_) async {
      try {
        await engine.dispose();
      } on Object catch (error) {
        _logger.warning('dictation retired engine dispose failed: $error');
      } finally {
        _pendingRetiredDisposals--;
      }
    });
  }

  /// Takes an engine back from a finished session.
  Future<void> releaseEngine(SttEngine engine, String modelId) async {
    // A cloud recognizer holds nothing between takes and is never warm-reused:
    // its dispose closes its event stream at once and is not a retiree.
    if (engine is CloudTranscriptionEngine) {
      await engine.dispose();
      return;
    }
    if (!engine.warmReusable) {
      // The finish ended by error, crash or timeout, a cancel landed behind
      // its decode, or the session invalidated it: never park this worker
      // warm. Its dispose waits for the worker's own native free (bounded
      // by the finish timeout, never a kill) and is detached from the
      // lease in the serialized retiree chain, so the next press builds a
      // fresh engine at once while at most one retiree frees at a time.
      await _dropWarmEngine();
      _queueRetiredDispose(engine, modelId);
      return;
    }
    if (!_settings.keepsModelWarm) {
      // Free the lease without bypassing the replacement admission limit.
      _queueRetiredDispose(engine, modelId);
      return;
    }
    await _dropWarmEngine();
    _warmEngine = engine;
    _warmModelId = modelId;
    _warmVad = _engineVads[engine] ?? '';
    final minutes = _settings.modelIdleMinutes;
    if (minutes > 0) {
      _warmTimer = Timer(
        Duration(minutes: minutes),
        () => unawaited(_dropWarmEngine()),
      );
      _logger.info(
        'dictation keeping model warm for ${minutes}m model=$modelId',
      );
    }
  }

  /// Frees the warm recogniser now (config change, model switch, shutdown).
  Future<void> unloadWarmEngine() => _dropWarmEngine();

  Future<void> _dropWarmEngine() async {
    _warmTimer?.cancel();
    _warmTimer = null;
    final engine = _warmEngine;
    _warmEngine = null;
    final modelId = _warmModelId;
    _warmModelId = null;
    _warmVad = null;
    if (engine == null) return;
    _logger.info('dictation unloaded warm model=$modelId');
    await engine.dispose();
  }

  /// True when `stt.model_path` points at files the engine can actually load.
  bool _resolveOverrideExists() {
    try {
      return _store.resolve(_settings) != null;
    } on Object {
      return false;
    }
  }

  /// The configured override path, or null when the setting is empty.
  String? get _installedOverridePath {
    final overridePath = _settings.modelPath?.trim();
    return overridePath == null || overridePath.isEmpty ? null : overridePath;
  }

  /// `stt_status` payload: readiness, selection, and the catalog rows.
  ///
  /// [readiness] overrides the computed verdict for exactly one event: a session
  /// whose engine failed to load reports that code as the reason, instead of the
  /// optimistic `ready` the on-disk probe would keep repeating.
  @override
  Map<String, dynamic> statusPayload({SttReadiness? readiness}) {
    final verdict = readiness ?? this.readiness();
    return dictationStatusPayload(
      readiness: verdict,
      settings: _settings,
      store: _store,
      availability: _availability,
      selectedModelId: selectedModelId,
      busy: isBusy,
      hasOverridePath: _installedOverridePath != null,
      overrideReady: _resolveOverrideExists(),
      source: transcriptionSourcePayload(),
      // The in-flight install is daemon-owned truth, so every client — a sheet
      // that just reopened, a device that just became active, a reconnect —
      // rebuilds the same bar instead of relying on a continuous event stream.
      install: _control.installPayload,
    );
  }

  /// Device settings projection of the dictation runtime.
  ///
  /// It reuses the same catalog rows and readiness as `stt_status` so the
  /// settings page can never describe a different state than the mic.
  Map<String, dynamic> settingsSnapshot() {
    final readiness = this.readiness();
    return dictationSettingsPayload(
      readiness: readiness,
      settings: _settings,
      store: _store,
      availability: _availability,
      selectedModelId: selectedModelId,
      busy: isBusy,
      hasOverridePath: _installedOverridePath != null,
      overrideReady: _resolveOverrideExists(),
      source: transcriptionSourcePayload(),
    );
  }


  @override
  @override
  ({int received, int total})? installSeed(String modelId) {
    final entry = sttEntryById(modelId);
    if (entry == null) return null;
    return _store.installSeed(entry);
  }

  @override
  Future<void> install(
    String modelId, {
    SttProgressCallback? onProgress,
    void Function(SttInstallPhase phase)? onPhase,
    bool Function()? isCancelled,
  }) async {
    final entry = sttEntryById(modelId);
    if (entry == null) {
      throw SttException('model_unknown', 'model "$modelId" is not in the catalog');
    }
    await _store.install(
      entry,
      onProgress: onProgress,
      onPhase: onPhase,
      isCancelled: isCancelled,
    );
    _logger.info('dictation model installed: $modelId');
  }

  /// Handles one local dictation WebSocket for its whole lifetime.
  Future<void> handleSocket(WebSocket socket) =>
      handleChannel(WebSocketDictationChannel(socket));

  /// Handles one transport-neutral dictation channel.
  ///
  /// The local socket and the hosted relay differ only in framing; the session,
  /// lease, engine, and event vocabulary are this one implementation.
  Future<void> handleChannel(DictationChannel channel) {
    final connection = DictationConnection(service: this, transport: channel);
    return connection.run();
  }

  SttEngine createEngine() => _engineFactory();

  /// Picks the runtime the resolved model asks for. A path override that points
  /// at a ggml file is treated as whisper.cpp, so a local trial needs no config.
  SttEngine createEngineFor(SttModelFiles files) {
    final override = _engineFor;
    if (override != null) return override(files);
    if (files.engine == SttEngineKind.whisperCpp) return WhisperCppSttEngine();
    return _engineFactory();
  }
}
