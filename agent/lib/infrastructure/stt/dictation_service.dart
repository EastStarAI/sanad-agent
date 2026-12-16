/// Dictation service: readiness, model catalog control, and channel sessions.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:sanad_release_contract/release_contract.dart';
import 'package:sanad_stt_sherpa/sanad_stt_sherpa.dart'
    show sherpaNativeSourceDirectory;

import 'dictation_audio_buffer.dart';
import 'dictation_control.dart';
import 'dictation_session.dart';
import 'dictation_status.dart';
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
  }) : _engineFactory = engineFactory ?? SherpaSttEngine.new,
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
    _store = SttModelStore(httpClient: httpClient, sanadHome: sanadHome);
    _control = DictationControl(this);
    try {
      _settings = SttSettings.load(sanadHome: sanadHome);
      _configError = null;
    } on SttException catch (error) {
      _settings = const SttSettings();
      _configError = error;
    }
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
  late final DictationControl _control;
  late SttSettings _settings;
  SttException? _configError;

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

  /// Persists the selected model — the same owner the `select` command uses, so
  /// the model sheet and the Device settings page can never disagree.
  @override
  Future<void> selectModel(String modelId) async {
    await _writeSelection(modelId);
    await unloadWarmEngine();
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
      _warmModelId = null;
      if (sameModel) {
        await warm.reset();
        _logger.info('dictation reusing warm model=${files.modelId}');
        return warm;
      }
      await warm.dispose();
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
    return engine;
  }

  /// Takes an engine back from a finished session.
  Future<void> releaseEngine(SttEngine engine, String modelId) async {
    if (!_settings.keepsModelWarm) {
      await engine.dispose();
      return;
    }
    await _dropWarmEngine();
    _warmEngine = engine;
    _warmModelId = modelId;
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
    final connection = _DictationConnection(service: this, transport: channel);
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

  void _applySettingsFromDisk() => reloadSettings();
}

class _DictationConnection {
  _DictationConnection({required this.service, required this.transport});

  final DictationService service;
  final DictationChannel transport;
  final Logger _logger = Logger('DictationConnection');

  /// Microphone frames can arrive before the engine finished loading its
  /// model. Dropping them loses the first words, so they are buffered here
  /// (bounded) and flushed once the session is running.
  final DictationAudioBuffer _preSession = DictationAudioBuffer();

  DictationSession? _session;
  StreamSubscription<DictationMessage>? _commands;
  StreamSubscription<Uint8List>? _audio;
  StreamController<Uint8List>? _audioIn;
  Future<void>? _startAttempt;
  bool _sessionReady = false;
  bool _starting = false;
  bool _closed = false;

  /// Bumped whenever this connection abandons the start it is waiting on, so a
  /// model load that finishes afterwards frees its recognizer instead of
  /// publishing a session nobody owns.
  int _startGeneration = 0;

  /// Metadata counters only — never audio content — so a session that decodes
  /// nothing can be traced to the side that dropped the frames.
  int _inChunks = 0;

  Future<void> run() async {
    transport.send('stt_status', service.statusPayload());
    _commands = transport.commands.listen((message) {
      unawaited(_handleCommand(message));
    });
    _audio = transport.audio.listen(
      _onAudio,
      onError: (Object _) {},
      onDone: () {},
      cancelOnError: false,
    );
    // The socket stays open until the peer closes it; the audio stream done
    // event triggers teardown through the session.
    await transport.audio.drain<void>().catchError((Object _) {});
    await _teardown();
  }

  void _onAudio(Uint8List chunk) {
    if (chunk.isEmpty) return;
    _inChunks++;
    if (_inChunks == 1) {
      _logger.info(
        'dictation audio in: first chunk bytes=${chunk.length} '
        'ready=$_sessionReady closed=$_closed',
      );
    }
    if (_closed) return;
    final controller = _audioIn;
    if (_sessionReady && controller != null && !controller.isClosed) {
      controller.add(chunk);
      return;
    }
    _preSession.add(chunk);
  }

  Future<void> _teardown() async {
    if (_closed) return;
    _closed = true;
    _sessionReady = false;
    // A publish or a model load in flight must observe the abandonment before
    // the lease is released; teardown waits for it so the engine is disposed
    // first and a new session never overlaps the old one.
    _startGeneration++;
    // The install is daemon-scoped: this connection only stops listening to it.
    // Cancelling here is what used to delete a half-downloaded model merely
    // because a client closed its socket.
    service.control.detachInstallChannel(this);
    await _commands?.cancel();
    _commands = null;
    await _audio?.cancel();
    _audio = null;
    final controller = _audioIn;
    _audioIn = null;
    final starting = _startAttempt;
    if (starting != null) {
      try {
        await starting;
      } on Object {
        // A failed start reports itself to its own channel.
      }
    }
    final session = _session;
    _session = null;
    if (session != null) await session.close();
    if (controller != null && !controller.isClosed) await controller.close();
    // Only the token this connection acquired is released: a status-only,
    // refused, or busy channel closing must never free a live session.
    service.releaseSession(this);
    await transport.close();
  }

  Future<void> _handleCommand(DictationMessage message) async {
    switch (message.command) {
      case DictationCommand.start:
        await _startSession();
      case DictationCommand.stop:
      case DictationCommand.cancel:
        // Owned by the active session; a cancel during a model load abandons
        // that load instead of letting it publish a session afterwards.
        if (message.command == DictationCommand.cancel) _startGeneration++;
        if (_session == null) {
          transport.send('stt_status', service.statusPayload());
        }
      case DictationCommand.status:
      case DictationCommand.install:
      case DictationCommand.cancelInstall:
      case DictationCommand.select:
      case DictationCommand.prepareRuntime:
        await service.control.handle(
          message,
          owner: this,
          emit: transport.send,
        );
    }
  }

  Future<void> _startSession() async {
    // A client may repeat `start` (a double press, or a reconnect) while the
    // recognizer is still loading. The second command must be ignored, not
    // answered with `dictation_busy`, which would look like a stuck session.
    if (_session != null || _starting || _closed) return;
    _starting = true;
    final attempt = _startSessionOnce();
    _startAttempt = attempt;
    try {
      await attempt;
    } finally {
      _starting = false;
      if (identical(_startAttempt, attempt)) _startAttempt = null;
    }
  }

  Future<void> _startSessionOnce() async {
    if (_session != null || _closed) return;
    final generation = _startGeneration;
    service._applySettingsFromDisk();
    final readiness = service.readiness();
    if (!readiness.isReady) {
      transport.send('dictation_error', {
        'code': 'unavailable',
        'reason': readiness.reason ?? 'dictation unavailable',
        'message': readiness.reason ?? 'dictation unavailable',
      });
      return;
    }
    final files = service.store.resolve(
      service.settings,
      selectedModelId: service.selectedModelId,
    );
    if (files == null) {
      transport.send('dictation_error', {
        'code': 'model_not_installed',
        'message': 'install a dictation model first',
      });
      return;
    }
    if (!service.acquireSession(this)) {
      _logger.info('dictation refused: another session holds the engine');
      transport.send('dictation_error', {
        'code': 'dictation_busy',
        'message': 'another dictation session is running',
      });
      return;
    }
    final SttEngine engine;
    try {
      engine = await service.acquireEngine(files);
    } on SttException catch (error) {
      // An engine that exists but cannot load is the same class of fact as a
      // missing one, and it is never a daemon failure: rethrowing here reached
      // the process top level, exited 255, and killed every client socket
      // (v1.0.22 on arm64: `libggml.so.0: cannot open shared object file`).
      service.releaseSession(this);
      _publishEngineFailure(error.code, error);
      return;
    } on Object catch (error) {
      // A non-typed failure still must not take the daemon down; it reports the
      // code the readiness path already uses for "cannot dictate here".
      service.releaseSession(this);
      _publishEngineFailure('unavailable', error);
      return;
    }
    if (_closed || generation != _startGeneration) {
      // The channel closed (or cancelled) while the model was loading. Free the
      // recognizer instead of publishing an orphan session, and keep the lease
      // until it is gone.
      _logger.info('dictation start abandoned during load: model=${files.modelId}');
      await engine.dispose();
      service.releaseSession(this);
      return;
    }
    final audioIn = StreamController<Uint8List>();
    _audioIn = audioIn;
    final session = DictationSession(
      transport: _SessionChannel(transport, audioIn.stream),
      engine: engine,
      modelId: files.modelId,
      // The service owns the recogniser's lifetime now: it parks it warm or
      // frees it according to `stt.model_idle_minutes`.
      onRelease: (finished) => service.releaseEngine(finished, files.modelId),
    );
    _session = session;
    await session.start();
    _sessionReady = true;
    final pending = _preSession.drain();
    for (final chunk in pending) {
      audioIn.add(chunk);
    }
    if (pending.isNotEmpty) {
      _logger.info(
        'dictation pre-session audio flushed: chunks=${pending.length} '
        'dropped_bytes=${_preSession.droppedBytes}',
      );
    }
    _logger.info('dictation session started: model=${files.modelId}');
  }

  /// Reports a failed engine acquisition as a typed status, never as a crash.
  ///
  /// The two events mirror the missing-runtime path in the same connection: the
  /// status says why this device cannot dictate right now, and `dictation_error`
  /// carries the stable code a client renders. The detail (which library the
  /// loader refused) stays in the local log: a `dictation_error` also travels
  /// over the hosted relay, and a host filesystem path is never part of a wire
  /// payload.
  void _publishEngineFailure(String code, Object error) {
    _logger.warning('dictation engine load failed: $error');
    transport.send(
      'stt_status',
      service.statusPayload(
        readiness: SttReadiness.unavailable(code, isSupported: true),
      ),
    );
    transport.send('dictation_error', {
      'code': code,
      'reason': code,
      'message': code == 'engine_load_failed'
          ? 'the local dictation runtime could not be loaded'
          : 'the local dictation engine is unavailable',
    });
  }
}

/// Wraps the socket channel so a session consumes the connection's audio
/// controller instead of the raw socket stream.
class _SessionChannel implements DictationChannel {
  _SessionChannel(this._inner, this._audio);

  final DictationChannel _inner;
  final Stream<Uint8List> _audio;

  @override
  Stream<Uint8List> get audio => _audio;

  @override
  Stream<DictationMessage> get commands => _inner.commands;

  @override
  int get droppedFrames => _inner.droppedFrames;

  @override
  void send(String event, [Map<String, dynamic> payload = const {}]) =>
      _inner.send(event, payload);

  @override
  Future<void> close() => _inner.close();
}
