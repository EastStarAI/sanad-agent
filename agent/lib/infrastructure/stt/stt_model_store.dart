/// Local dictation model installation and resolution.
///
/// Everything lives under `Sanad Home/models/stt/<model-id>/`; the Silero VAD
/// asset is shared in `_shared/`. Downloads are one-writer, resumable,
/// memory-bounded, checksum-verified, and activated by an atomic rename, so a
/// partially downloaded model can never be reported as ready.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:meta/meta.dart';

import 'artifact_transfer.dart';
import 'stt_catalog.dart';
import 'stt_digest.dart';
import 'stt_download_pipeline.dart';
import 'stt_free_space.dart';
import 'stt_settings.dart';
import 'stt_types.dart';

// The write side lives in its own library now; re-exported because callers that
// used to reach for the sink seam through the store still should.
export 'stt_download_pipeline.dart';

/// Explicit artifact paths the engine needs.
class SttModelFiles {
  const SttModelFiles({
    required this.modelId,
    required this.encoder,
    required this.decoder,
    required this.tokens,
    required this.vad,
    required this.language,
    this.engine = SttEngineKind.sherpa,
    this.model = '',
    this.joiner = '',
    this.mode = SttModelMode.batchVad,
    this.streamingModelType = 'zipformer2',
  });

  final String modelId;
  final String encoder;
  final String decoder;
  final String tokens;
  final String vad;
  final String language;

  /// Which runtime decodes this model.
  final SttEngineKind engine;

  /// The single ggml file, used only by [SttEngineKind.whisperCpp].
  final String model;

  /// Transducer joiner, used only by a streaming sherpa entry.
  final String joiner;

  /// Batch VAD or native streaming; decides which sherpa recognizer is built.
  final SttModelMode mode;

  /// sherpa `modelType` for a streaming entry (exports differ per generation).
  final String streamingModelType;
}

/// Installation state of one catalog entry.
class SttModelStatus {
  const SttModelStatus({
    required this.entry,
    required this.installed,
    required this.bytesOnDisk,
  });

  final SttCatalogEntry entry;
  final bool installed;
  final int bytesOnDisk;
}

/// Progress callback: model id, bytes received, total bytes.
typedef SttProgressCallback = void Function(String id, int received, int total);

class SttModelStore {
  SttModelStore({
    required this.sanadHome,
    HttpClient Function()? httpClient,
    SttModelFile sharedVadAsset = kSileroVadFile,
    SttModelFile sharedWhisperVadAsset = kSileroWhisperVadFile,
    SttFreeSpaceProbe freeSpaceProbe = defaultSttFreeSpace,
    SttWritePipelineFactory createPipeline = IsolateWritePipeline.open,
    SttDigestFactory createDigest = createSttDigest,
  }) : _sharedVadAsset = sharedVadAsset,
       _sharedWhisperVadAsset = sharedWhisperVadAsset,
       _transfer = ArtifactTransfer(
         httpClient: httpClient ?? HttpClient.new,
         freeSpaceProbe: freeSpaceProbe,
         createPipeline: createPipeline,
         createDigest: createDigest,
         logger: Logger('SttModelStore'),
       );

  final String sanadHome;

  /// Resumable transfer, digest and free-space work shared with the voice store.
  final ArtifactTransfer _transfer;

  /// The factory above, exposed so a test can prove the shipped default is the
  /// isolate pipeline instead of inferring it from behaviour a fast disk masks.
  @visibleForTesting
  SttWritePipelineFactory get pipelineFactory => _transfer.createPipeline;

  final Logger _logger = Logger('SttModelStore');

  /// The shared VAD descriptor an install downloads.
  ///
  /// Production is always [kSileroVadFile], whose URL is a third-party release
  /// host. The descriptor is injectable because it is the one artifact a
  /// catalog entry does not carry: without this seam a unit test of [install]
  /// would fetch a live remote file. Nothing else about the asset is
  /// configurable — the path stays `<sharedDir>/<name>`.
  final SttModelFile _sharedVadAsset;

  /// The shared Silero ggml VAD descriptor whisper.cpp entries download. Same
  /// injectable seam as the sherpa asset: tests never reach the live host.
  final SttModelFile _sharedWhisperVadAsset;

  static const String _partialSuffix = '.partial';

  String get modelsRoot => '$sanadHome/models/stt';
  String get sharedDir => '$modelsRoot/_shared';
  String modelDir(String id) => '$modelsRoot/$id';
  String get vadPath => '$sharedDir/${_sharedVadAsset.name}';
  String get whisperVadPath => '$sharedDir/${_sharedWhisperVadAsset.name}';

  /// The persisted per-device model choice, beside the models it names.
  String get selectionPath => '$modelsRoot/selection.json';

  /// The stored model id, or null when the file is absent or names nothing the
  /// catalog still has.
  ///
  /// Reading is deliberately tolerant: a corrupt or retired selection must fall
  /// back to the caller's default, never fail a status request. Whether the
  /// entry is *usable on this build* is the caller's question, not this store's.
  String? readSelectionId() {
    final file = File(selectionPath);
    if (!file.existsSync()) return null;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is Map && decoded['model_id'] is String) {
        final id = decoded['model_id'] as String;
        return sttEntryById(id) == null ? null : id;
      }
    } on Object {
      // A corrupt selection falls back to the catalog default.
    }
    return null;
  }

  /// Persists [modelId] as this device's choice.
  Future<void> writeSelectionId(String modelId) async {
    await Directory(modelsRoot).create(recursive: true);
    await File(
      selectionPath,
    ).writeAsString(jsonEncode({'model_id': modelId}));
  }

  /// Whether every catalog file plus the shared VAD asset already exists with
  /// the declared byte size. Checksums are verified at install time only.
  SttModelStatus statusOf(SttCatalogEntry entry) {
    var installed = true;
    var bytes = 0;
    for (final file in entry.files) {
      final handle = File('${modelDir(entry.id)}/${file.name}');
      if (!handle.existsSync() || handle.lengthSync() != file.sizeBytes) {
        installed = false;
        continue;
      }
      bytes += file.sizeBytes;
    }
    // Only the sherpa runtime needs its shared silero VAD asset; the whisper
    // VAD is an optional capability (missing model falls back to batch).
    if (entry.engine == SttEngineKind.sherpa && !File(vadPath).existsSync()) {
      installed = false;
    }
    return SttModelStatus(entry: entry, installed: installed, bytesOnDisk: bytes);
  }

  /// Downloads the entry (and the shared VAD once) then activates it.
  ///
  /// Throws [SttException] with code `cancelled` when [isCancelled] turns true,
  /// `storage_full` when the volume cannot hold the artifacts plus
  /// [kSttInstallFreeSpaceMarginBytes], `download_failed` on transport errors
  /// that outlast the retry budget, `checksum_mismatch` when bytes do not match
  /// the pinned digest or size, and `not_hosted` when the entry has no URL.
  ///
  /// A resumable partial is never deleted by a transient failure, so a retry —
  /// or a later press — continues from the bytes already on disk.
  Future<void> install(
    SttCatalogEntry entry, {
    SttProgressCallback? onProgress,
    void Function(SttInstallPhase phase)? onPhase,
    bool Function()? isCancelled,
  }) async {
    if (!entry.hosted ||
        entry.files.any((file) => file.url.isEmpty)) {
      throw SttException(
        'not_hosted',
        'model "${entry.id}" has no pinned download URL yet; '
            'install it manually and set stt.model_path',
      );
    }
    await Directory(modelDir(entry.id)).create(recursive: true);
    await Directory(sharedDir).create(recursive: true);
    // A file already on disk at its pinned size is not downloaded again: the
    // install is then resumable at artifact granularity, and the free-space
    // check below asks only for what this run will really write.
    final plan = _installPlan(entry);
    final pending = plan.pending;
    // Progress is cumulative across every artifact of the **model**, including
    // the ones an earlier run already finished. Counting only the pending ones
    // made a resumed encoder/decoder model open at the pending file's share of
    // the pending total — 24 % on disk reported as 7 % — so the bar stepped
    // backwards on its own resume, against this method's own contract.
    final needsVad =
        entry.engine == SttEngineKind.sherpa && !File(vadPath).existsSync();
    final needsWhisperVad =
        entry.engine == SttEngineKind.whisperCpp &&
        !File(whisperVadPath).existsSync();
    if (pending.isEmpty && !needsVad && !needsWhisperVad) {
      _logger.info('dictation model already installed: ${entry.id}');
      return;
    }
    final pendingBytes = pending.fold<int>(
      0,
      (sum, file) => sum + file.sizeBytes,
    );
    final requiredBytes = needsVad
        ? pendingBytes + _sharedVadAsset.sizeBytes
        : pendingBytes;
    final total =
        plan.completeBytes +
        requiredBytes +
        (needsWhisperVad ? _sharedWhisperVadAsset.sizeBytes : 0);
    // Only what this run writes is charged against the volume: the artifacts it
    // already holds are not requested again. The optional whisper VAD is not
    // part of the required charge; it is budgeted separately below so its
    // 885098 bytes can never refuse a checkpoint the volume can hold.
    await _transfer.guardFreeSpace(modelsRoot, requiredBytes, id: entry.id);
    var offset = plan.completeBytes;
    // The recognizer comes first so an optional VAD host failure can never
    // leave a fresh install without the checkpoint the user actually needs.
    for (final file in pending) {
      await _downloadFile(
        file,
        '${modelDir(entry.id)}/${file.name}',
        id: entry.id,
        onProgress: onProgress,
        onPhase: onPhase,
        isCancelled: isCancelled,
        offsetBase: offset,
        grandTotal: total,
      );
      offset += file.sizeBytes;
    }
    if (needsVad) {
      await _downloadFile(
        _sharedVadAsset,
        vadPath,
        id: entry.id,
        onProgress: onProgress,
        onPhase: onPhase,
        isCancelled: isCancelled,
        offsetBase: offset,
        grandTotal: total,
      );
      offset += _sharedVadAsset.sizeBytes;
    }
    if (needsWhisperVad) {
      try {
        final free = await _transfer.freeSpaceProbe(modelsRoot);
        if (free != null && free < _sharedWhisperVadAsset.sizeBytes) {
          throw SttException(
            'storage_full',
            '${_sharedWhisperVadAsset.name} needs '
                '${_sharedWhisperVadAsset.sizeBytes} bytes, $free are free',
          );
        }
        await _downloadFile(
          _sharedWhisperVadAsset,
          whisperVadPath,
          id: entry.id,
          onProgress: onProgress,
          onPhase: onPhase,
          isCancelled: isCancelled,
          offsetBase: offset,
          grandTotal: total,
        );
        offset += _sharedWhisperVadAsset.sizeBytes;
      } on SttException catch (error) {
        if (error.code == 'cancelled') rethrow;
        _logger.warning(
          'dictation whisper VAD unavailable: ${error.code}',
        );
      }
    }
  }

  /// Splits [entry] into the artifacts this run still fetches and the bytes it
  /// already holds, in one pass and in catalog order.
  ({List<SttModelFile> pending, int completeBytes}) _installPlan(
    SttCatalogEntry entry,
  ) {
    final pending = <SttModelFile>[];
    var completeBytes = 0;
    for (final file in entry.files) {
      if (_isCompleteFile(file, '${modelDir(entry.id)}/${file.name}')) {
        completeBytes += file.sizeBytes;
      } else {
        pending.add(file);
      }
    }
    return (pending: pending, completeBytes: completeBytes);
  }

  /// Whether [path] already holds [file] at its pinned size.
  bool _isCompleteFile(SttModelFile file, String path) {
    final handle = File(path);
    return handle.existsSync() && handle.lengthSync() == file.sizeBytes;
  }

  /// Downloads one catalog artifact into its destination through the shared
  /// resumable transfer, then activates the verified file.
  Future<void> _downloadFile(
    SttModelFile file,
    String destination, {
    required String id,
    SttProgressCallback? onProgress,
    void Function(SttInstallPhase phase)? onPhase,
    bool Function()? isCancelled,
    int offsetBase = 0,
    int? grandTotal,
  }) async {
    final partial = File('$destination$_partialSuffix');
    await _transfer.download(
      ArtifactPin(
        name: file.name,
        url: file.url,
        sizeBytes: file.sizeBytes,
        sha256: file.sha256,
      ),
      partial,
      id: id,
      onProgress: onProgress,
      onPhase: onPhase,
      isCancelled: isCancelled,
      offsetBase: offsetBase,
      grandTotal: grandTotal,
    );
    onPhase?.call(SttInstallPhase.activating);
    // Atomic activation: a reader either sees the verified file or nothing.
    await partial.rename(destination);
    onPhase?.call(SttInstallPhase.downloading);
  }

  /// What `install` will continue from and report as its total.
  ///
  /// The projection published at install start (`stt_status.install`) is built
  /// before the first HTTP response, so without this the daemon stated
  /// `received_bytes: 0` for a partial it already held, and a resumed download
  /// visibly restarted its bar at 0 % for the first second or so. [received]
  /// counts only resumable bytes of the artifacts this run will actually fetch,
  /// and [total] is the same cumulative total `install` reports, so the two never
  /// disagree.
  ({int received, int total})? installSeed(SttCatalogEntry entry) {
    if (!entry.hosted || entry.files.any((file) => file.url.isEmpty)) return null;
    final plan = _installPlan(entry);
    final needsVad =
        entry.engine == SttEngineKind.sherpa && !File(vadPath).existsSync();
    final needsWhisperVad =
        entry.engine == SttEngineKind.whisperCpp &&
        !File(whisperVadPath).existsSync();
    if (plan.pending.isEmpty && !needsVad && !needsWhisperVad) {
      // Nothing is fetched, so there is no install to project: the run settles
      // as already-installed. A 100 % row here would be a flash, not progress.
      return (received: 0, total: 0);
    }
    final pendingBytes = plan.pending.fold<int>(
      0,
      (sum, file) => sum + file.sizeBytes,
    );
    var received = plan.completeBytes;
    var total = plan.completeBytes + pendingBytes;
    if (needsVad) {
      received += _transfer.resumableLength(
        File('$vadPath$_partialSuffix'),
        _sharedVadAsset.sizeBytes,
      );
      total += _sharedVadAsset.sizeBytes;
    }
    if (needsWhisperVad) {
      received += _transfer.resumableLength(
        File('$whisperVadPath$_partialSuffix'),
        _sharedWhisperVadAsset.sizeBytes,
      );
      total += _sharedWhisperVadAsset.sizeBytes;
    }
    for (final file in plan.pending) {
      received += _transfer.resumableLength(
        File('${modelDir(entry.id)}/${file.name}$_partialSuffix'),
        file.sizeBytes,
      );
    }
    return (received: received, total: total);
  }

  /// Removes one catalog model's installed files from disk.
  ///
  /// The deletion rule lives here with the catalog and the files: an unknown
  /// id is refused (`model_unknown`), and the model in use — whose id the
  /// caller passes as [inUseModelId] — is refused (`model_in_use`) because
  /// deleting it would leave the next take without a recognizer; the user
  /// chooses another model first. The shared VAD asset stays: other
  /// installed models still need it.
  Future<void> removeModel(
    String modelId, {
    required String? inUseModelId,
  }) async {
    if (sttEntryById(modelId) == null) {
      throw SttException('model_unknown', 'model "$modelId" is not in the catalog');
    }
    if (modelId == inUseModelId) {
      throw SttException(
        'model_in_use',
        'choose another model before deleting "$modelId"',
      );
    }
    final directory = Directory(modelDir(modelId));
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
    _logger.info('dictation model files removed: $modelId');
  }

  /// Resolves the engine inputs for [settings].
  ///
  /// A `model_path` override wins over the catalog: its required files are
  /// discovered by name and no checksum is enforced, because the user supplied
  /// the directory. Anything missing yields a typed error naming the gap.
  /// Precedence for which catalog entry a session loads: an explicit
  /// `stt.model_id` in config wins, then the user's selection from the model
  /// sheet, then the catalog default.
  String resolveModelId(SttSettings settings, {String? selectedModelId}) {
    if (settings.modelId.isNotEmpty) return settings.modelId;
    return selectedModelId ?? settings.effectiveModelId;
  }

  SttModelFiles? resolve(SttSettings settings, {String? selectedModelId}) {
    final overridePath = settings.modelPath?.trim();
    if (overridePath != null && overridePath.isNotEmpty) {
      return _resolveDirectory(
        Directory(overridePath),
        modelId: 'path-override',
        language: settings.language,
      );
    }
    // Precedence: an explicit `stt.model_id` in config wins, then the user's
    // selection from the model sheet, then the catalog default.
    final modelId = resolveModelId(settings, selectedModelId: selectedModelId);
    final entry = sttEntryById(modelId);
    if (entry == null) {
      throw SttException(
        'model_unknown',
        'model "$modelId" is not in the catalog',
      );
    }
    final dir = modelDir(entry.id);
    if (!statusOf(entry).installed) return null;
    if (entry.engine == SttEngineKind.whisperCpp) {
      final ggml = entry.files.first;
      return SttModelFiles(
        modelId: entry.id,
        encoder: '',
        decoder: '',
        tokens: '',
        vad: File(whisperVadPath).existsSync() ? whisperVadPath : '',
        // A catalog row decodes the language it declares. `stt.language`
        // describes a `stt.model_path` override, which carries no catalog
        // metadata: handing it to a catalog row mistranslated every non-Arabic
        // entry, and `auto` on an English-only checkpoint reads outside
        // whisper's logits.
        language: entry.language,
        engine: SttEngineKind.whisperCpp,
        model: '$dir/${ggml.name}',
      );
    }
    return SttModelFiles(
      modelId: entry.id,
      encoder: '$dir/${_byKind(entry.files, 'encoder').name}',
      decoder: '$dir/${_byKind(entry.files, 'decoder').name}',
      tokens: '$dir/${_byKind(entry.files, 'tokens').name}',
      vad: vadPath,
      language: entry.language,
      mode: entry.mode,
      joiner: entry.mode == SttModelMode.streaming
          ? '$dir/${_byKind(entry.files, 'joiner').name}'
          : '',
      streamingModelType: entry.streamingModelType,
    );
  }

  SttModelFiles? _resolveDirectory(
    Directory dir, {
    required String modelId,
    required String language,
  }) {
    if (!dir.existsSync()) return null;
    final files = dir
        .listSync()
        .whereType<File>()
        .map((file) => file.uri.pathSegments.last)
        .toList();
    String? find(String needle, String extension) {
      for (final name in files) {
        if (name.endsWith(extension) && name.contains(needle)) return name;
      }
      return null;
    }

    final encoder = find('encoder', '.onnx');
    final decoder = find('decoder', '.onnx');
    final tokens = find('tokens', '.txt');
    if (encoder == null || decoder == null || tokens == null) {
      // A directory holding one ggml file is a whisper.cpp trial, not an
      // incomplete sherpa model: `stt.model_path` then needs no extra config.
      for (final name in files) {
        if (name.endsWith('.bin')) {
          return SttModelFiles(
            modelId: modelId,
            encoder: '',
            decoder: '',
            tokens: '',
            vad: File(whisperVadPath).existsSync() ? whisperVadPath : '',
            language: language,
            engine: SttEngineKind.whisperCpp,
            model: '${dir.path}/$name',
          );
        }
      }
      throw const SttException(
        'model_incomplete',
        'stt.model_path must contain *encoder*.onnx, *decoder*.onnx and *tokens*.txt',
      );
    }
    if (!File(vadPath).existsSync()) {
      throw const SttException(
        'vad_missing',
        'the shared Silero VAD asset is not installed',
      );
    }
    return SttModelFiles(
      modelId: modelId,
      encoder: '${dir.path}/$encoder',
      decoder: '${dir.path}/$decoder',
      tokens: '${dir.path}/$tokens',
      vad: vadPath,
      language: language,
    );
  }

  SttModelFile _byKind(List<SttModelFile> files, String needle) {
    for (final file in files) {
      if (file.name.contains(needle)) return file;
    }
    throw SttException('model_incomplete', 'catalog entry lacks a $needle file');
  }
}

/// Reads a catalog entry's manifest as JSON, used by tests and diagnostics.
String describeCatalogEntry(SttCatalogEntry entry) => jsonEncode({
  'id': entry.id,
  'name': entry.name,
  'mode': entry.mode.name,
  'badge': entry.badge.code,
  'speed_tier': entry.speedTier,
  'location': entry.location.name,
  'language': entry.language,
  'total_bytes': entry.totalBytes,
  'hosted': entry.hosted,
  'files': [
    for (final file in entry.files)
      {'name': file.name, 'size': file.sizeBytes, 'sha256': file.sha256},
  ],
});
