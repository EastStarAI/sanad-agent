import 'package:equatable/equatable.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:sanad_client/features/dictation/domain/dictation_transcription_source.dart';

/// How live transcript text is surfaced in the composer.
enum DictationPreviewPolicy { live, onStop }

/// Session lifecycle of one dictation run.
enum DictationStatus { idle, preparing, listening, finalizing }

/// One catalog entry as reported by the daemon.
///
/// The daemon ships identity and facts, never sentences: [name] is the model's
/// own proper noun, [description] is the model's locale map (the one exception to
/// "no user-facing copy from the daemon"), and [badge] is a code this Client
/// localizes.
class DictationModelOption extends Equatable {
  const DictationModelOption({
    required this.id,
    this.name,
    this.labelCode,
    this.description = const {},
    this.badge,
    this.speedTier,
    this.sizeBytes,
    this.streaming = false,
    this.location = 'local',
    this.hosted = false,
    this.installed = false,
  });

  final String id;

  /// The model's real name — a proper noun, never translated.
  final String? name;

  /// Translatable identity for a daemon-owned row that is not a catalog model
  /// (for example the `stt.model_path` override). The Client localizes it.
  final String? labelCode;

  /// One-line description per locale, English being the fallback.
  final Map<String, String> description;

  /// `recommended`, `faster`, `more_accurate`, `custom`, or null for none.
  final String? badge;

  /// Relative speed, 1 (slowest) to 4 (fastest), or null when unknown.
  final int? speedTier;

  final int? sizeBytes;

  /// True when the daemon publishes text while the user speaks.
  final bool streaming;

  /// Where the model runs: `local` today, `cloud` when the catalog adds one.
  final String location;

  final bool hosted;
  final bool installed;

  bool get isStreaming => streaming;

  /// A model the daemon did not ship, so the row has no catalog name.
  bool get isCustom => badge == 'custom';

  /// The description in [locale], falling back to English.
  String descriptionFor(Locale locale) =>
      description[locale.languageCode] ?? description['en'] ?? '';

  @override
  List<Object?> get props => [
        id,
        name,
        labelCode,
        description,
        badge,
        speedTier,
        sizeBytes,
        streaming,
        location,
        hosted,
        installed,
      ];
}

/// Daemon-reported speech model state (`stt_status` + `stt_download_progress`).
class DictationModelStatus extends Equatable {
  const DictationModelStatus({
    this.selectedModelId,
    this.isReady = false,
    this.downloadProgress,
    this.installedBytes,
    this.unavailableReason,
    this.readinessReason,
    this.isPlatformSupported = true,
    this.busy = false,
    this.models = const [],
    this.installingModelId,
    this.installReceivedBytes,
    this.installTotalBytes,
    this.installBytesPerSecond,
    this.installPhase,
    this.fetchedAt,
    this.source,
  });

  final String? selectedModelId;
  final bool isReady;

  /// 0..1 while a download is in flight, null otherwise.
  final double? downloadProgress;
  final int? installedBytes;

  /// Daemon-side reason the engine cannot run at all (platform, disabled).
  final String? unavailableReason;

  /// Daemon readiness reason reported independently of platform support.
  ///
  /// A device can be `supported: true` and still `ready: false` while the native
  /// runtime is missing or being prepared; discarding the reason in that case is
  /// what made the runtime states unreachable in the sheet.
  final String? readinessReason;

  /// Whether the Agent reported `supported` for dictation on this device.
  final bool isPlatformSupported;

  /// When the daemon last answered with this projection.
  ///
  /// The daemon owns the selected model and another Client can change it, so the
  /// projection carries the moment it was read: a press can then tell a fresh
  /// answer from one that may already be wrong.
  final DateTime? fetchedAt;

  /// True when the daemon has never answered, or answered longer ago than [age].
  bool projectionOlderThan(Duration age, {required DateTime now}) {
    final at = fetchedAt;
    if (at == null) return true;
    return now.difference(at) >= age;
  }

  /// Another session holds the daemon's single dictation lease.
  final bool busy;

  /// True for any reason the user cannot clear by pressing the mic again.
  bool get hasPermanentBlocker => !isPlatformSupported;

  /// The reason the session cannot start right now, platform support included.
  String? get blockedReason => unavailableReason ?? readinessReason;

  /// Full catalog as reported by the daemon (for the model sheet).
  final List<DictationModelOption> models;

  /// Model whose install is currently running; owned by the **daemon**, and
  /// rebuilt from `stt_status.install`.
  ///
  /// It used to be event-continuous: every `stt_status` rebuilt this object and
  /// `copyWith` merged against the fresh one, so the refresh the sheet issues on
  /// open erased the very install it was meant to display. The daemon now states
  /// the install in its status, which is why this field survives a reopen, a
  /// device switch, and a reconnect.
  final String? installingModelId;

  /// Bytes the daemon reports on disk for the running install.
  final int? installReceivedBytes;

  /// Total bytes that install will write.
  final int? installTotalBytes;

  /// The daemon's observed transfer rate, used for the remaining-time estimate.
  final int? installBytesPerSecond;

  /// `downloading`, `verifying`, or `activating`; null when nothing is in flight.
  final String? installPhase;

  /// Where dictation sends audio as the Agent last projected it
  /// (`stt_status.source`); null from an older Agent that sends none.
  final DictationTranscriptionSource? source;

  bool get isDownloading => installingModelId != null;

  /// Remaining time from the daemon's own rate, or null when it cannot be known.
  ///
  /// It is computed here rather than in the widget so the sheet, the device
  /// settings card, and any future surface estimate the same download the same
  /// way.
  Duration? get installEta {
    final total = installTotalBytes;
    final received = installReceivedBytes;
    final rate = installBytesPerSecond;
    if (total == null || total <= 0 || received == null) return null;
    final remaining = total - received;
    // Nothing left to transfer: the remaining time is zero whatever the rate
    // says, because the bytes are already on disk and only the rename is left.
    if (remaining <= 0) return Duration.zero;
    if (rate == null || rate <= 0) return null;
    return Duration(seconds: (remaining / rate).ceil());
  }

  /// The phase a running install is in, as a closed-set code.
  String? get installingPhase => isDownloading ? installPhase : null;

  DictationModelStatus copyWith({
    String? selectedModelId,
    bool? isReady,
    double? downloadProgress,
    bool clearDownloadProgress = false,
    int? installedBytes,
    String? unavailableReason,
    String? readinessReason,
    bool clearReadinessReason = false,
    bool? isPlatformSupported,
    bool? busy,
    List<DictationModelOption>? models,
    String? installingModelId,
    bool clearInstallingModel = false,
    int? installReceivedBytes,
    int? installTotalBytes,
    int? installBytesPerSecond,
    String? installPhase,
    DateTime? fetchedAt,
    DictationTranscriptionSource? source,
    bool clearSource = false,
  }) {
    return DictationModelStatus(
      selectedModelId: selectedModelId ?? this.selectedModelId,
      isReady: isReady ?? this.isReady,
      downloadProgress:
          clearDownloadProgress ? null : (downloadProgress ?? this.downloadProgress),
      installedBytes: installedBytes ?? this.installedBytes,
      unavailableReason: unavailableReason ?? this.unavailableReason,
      readinessReason: clearReadinessReason
          ? null
          : (readinessReason ?? this.readinessReason),
      isPlatformSupported: isPlatformSupported ?? this.isPlatformSupported,
      busy: busy ?? this.busy,
      models: models ?? this.models,
      installingModelId: clearInstallingModel
          ? null
          : (installingModelId ?? this.installingModelId),
      installReceivedBytes: clearInstallingModel
          ? null
          : (installReceivedBytes ?? this.installReceivedBytes),
      installTotalBytes: clearInstallingModel
          ? null
          : (installTotalBytes ?? this.installTotalBytes),
      installBytesPerSecond: clearInstallingModel
          ? null
          : (installBytesPerSecond ?? this.installBytesPerSecond),
      installPhase: clearInstallingModel
          ? null
          : (installPhase ?? this.installPhase),
      fetchedAt: fetchedAt ?? this.fetchedAt,
      source: clearSource ? null : (source ?? this.source),
    );
  }

  @override
  List<Object?> get props => [
        selectedModelId,
        isReady,
        downloadProgress,
        installedBytes,
        unavailableReason,
        readinessReason,
        isPlatformSupported,
        busy,
        models,
        installingModelId,
        installReceivedBytes,
        installTotalBytes,
        installBytesPerSecond,
        installPhase,
        fetchedAt,
        source,
      ];
}

class DictationState extends Equatable {
  const DictationState({
    this.status = DictationStatus.idle,
    this.model = const DictationModelStatus(),
    this.modelDeviceId,
    this.modelUpdating = false,
    this.previewPolicy = DictationPreviewPolicy.live,
    this.segments = const [],
    this.partialSeq,
    this.partialText = '',
    this.errorCode,
    this.sessionNeedsFirstUseSheet = false,
    this.discardText = false,
    this.awaitingSend = false,
  });

  final DictationStatus status;
  final DictationModelStatus model;

  /// The device whose projection [model] describes, or null before any read.
  final String? modelDeviceId;

  /// True while a status read for [modelDeviceId] is in flight: a picker
  /// window keeps the list it already has and shows its thin progress line.
  final bool modelUpdating;

  final DictationPreviewPolicy previewPolicy;

  /// Terminal text of each closed segment, indexed by the daemon's own `seq`.
  ///
  /// `seq` is the **replacement key**, not an append slot: a partial and its
  /// final carry the same value, so the final replaces the segment it was
  /// previewed as. Appending every final instead is what wrote one phrase into
  /// the composer twice.
  final List<String> segments;

  /// `seq` of the segment the visible partial belongs to; null when no partial
  /// is open.
  final int? partialSeq;

  /// Unstable tail of the current segment; empty under [onStop].
  final String partialText;

  /// Text the daemon finalized in this session, in segment order.
  ///
  /// A finalized segment is terminal: no later event mutates its text.
  String get committedText =>
      segments.where((segment) => segment.isNotEmpty).join(' ');

  /// The `seq` a final without one belongs to: the next free slot.
  int get nextSegmentSeq => segments.length;

  final String? errorCode;

  /// True when the session stopped because no model is installed yet.
  final bool sessionNeedsFirstUseSheet;

  /// True when the session ended by cancel, so its dictated text must leave
  /// the composer instead of staying as user text.
  final bool discardText;

  /// True between the moment the user asked to send mid-dictation and the
  /// moment the final transcript landed in the composer (or the wait ended).
  /// The send button renders as a stop-capable progress while it holds.
  final bool awaitingSend;

  bool get isActive =>
      status == DictationStatus.preparing ||
      status == DictationStatus.listening ||
      status == DictationStatus.finalizing;

  /// True while capture is open: from the press through the recognizer load
  /// until the user stops.
  bool get isRecording =>
      status == DictationStatus.preparing ||
      status == DictationStatus.listening;

  /// What the composer should show for this session right now.
  /// What the composer shows while dictating.
  ///
  /// A streaming model commits one segment per silence, and the next segment's
  /// partial arrives immediately. Concatenating the two glued the new sentence
  /// onto the old one until the segment was committed and a space appeared — the
  /// text visibly "jumped". The separator is therefore added here, from the
  /// first frame the partial is visible.
  ///
  /// A partial for a segment that is already finalized is never shown: `seq`
  /// replaces, so the final owns that slot from the moment it lands.
  String get visibleText {
    if (partialSlotIsCommitted) return committedText;
    if (partialText.isEmpty) return committedText;
    if (committedText.isEmpty) return partialText;
    final needsSpace =
        !committedText.endsWith(' ') && !partialText.startsWith(' ');
    return needsSpace ? '$committedText $partialText' : '$committedText$partialText';
  }

  /// True when [partialSeq] names a segment whose final already landed.
  bool get partialSlotIsCommitted {
    final seq = partialSeq;
    if (seq == null || seq < 0 || seq >= segments.length) return false;
    return segments[seq].isNotEmpty;
  }

  DictationState copyWith({
    DictationStatus? status,
    DictationModelStatus? model,
    String? modelDeviceId,
    bool? modelUpdating,
    DictationPreviewPolicy? previewPolicy,
    List<String>? segments,
    int? partialSeq,
    bool clearPartialSeq = false,
    String? partialText,
    String? errorCode,
    bool clearError = false,
    bool? sessionNeedsFirstUseSheet,
    bool? discardText,
    bool? awaitingSend,
  }) {
    return DictationState(
      status: status ?? this.status,
      model: model ?? this.model,
      modelDeviceId: modelDeviceId ?? this.modelDeviceId,
      modelUpdating: modelUpdating ?? this.modelUpdating,
      previewPolicy: previewPolicy ?? this.previewPolicy,
      segments: segments ?? this.segments,
      partialSeq: clearPartialSeq ? null : (partialSeq ?? this.partialSeq),
      partialText: partialText ?? this.partialText,
      errorCode: clearError ? null : (errorCode ?? this.errorCode),
      sessionNeedsFirstUseSheet:
          sessionNeedsFirstUseSheet ?? this.sessionNeedsFirstUseSheet,
      discardText: discardText ?? this.discardText,
      awaitingSend: awaitingSend ?? this.awaitingSend,
    );
  }

  @override
  List<Object?> get props => [
        status,
        model,
        modelDeviceId,
        modelUpdating,
        previewPolicy,
        segments,
        partialSeq,
        partialText,
        errorCode,
        sessionNeedsFirstUseSheet,
        discardText,
        awaitingSend,
      ];
}
