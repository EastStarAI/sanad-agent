/// One who-started / may-notify value carried with a unit of work.
///
/// It rides in turn and event metadata, in a run's cancellation scope, and in
/// a durable background task record so settlement, continuation, and restart
/// all decide notifications from the work's own origin instead of guessing
/// from the current surface.
library;

/// Turn metadata key marking a delegated turn sent by `sanad run`.
const String runCommandTurnMetadataKey = 'run_command';

/// Event/turn/record metadata key carrying the attribution JSON value.
const String workNotificationAttributionMetadataKey =
    'work_notification_attribution';

/// Request-id prefix of a background wake turn (`background-wake:<taskId>`).
const String backgroundWakeRequestIdPrefix = 'background-wake:';

/// Whether [requestId] names a background wake turn.
bool isBackgroundWakeRequestId(String? requestId) =>
    requestId != null && requestId.startsWith(backgroundWakeRequestIdPrefix);

/// Who started the work.
enum WorkNotificationOrigin { user, cli, scheduled }

/// The originating work and whether it may produce a live work notification.
class WorkNotificationAttribution {
  const WorkNotificationAttribution({
    this.origin = WorkNotificationOrigin.user,
    this.scheduleId,
    this.scheduleRunId,
    this.notifyEnabled = true,
  });

  static const user = WorkNotificationAttribution();

  static const cli = WorkNotificationAttribution(
    origin: WorkNotificationOrigin.cli,
  );

  static WorkNotificationAttribution scheduled({
    String? scheduleId,
    String? scheduleRunId,
  }) => WorkNotificationAttribution(
    origin: WorkNotificationOrigin.scheduled,
    scheduleId: scheduleId,
    scheduleRunId: scheduleRunId,
  );

  final WorkNotificationOrigin origin;
  final String? scheduleId;
  final String? scheduleRunId;

  /// False when this unit of work must never raise a live notification.
  final bool notifyEnabled;

  bool get isUser => origin == WorkNotificationOrigin.user;
  bool get isCli => origin == WorkNotificationOrigin.cli;
  bool get isScheduled => origin == WorkNotificationOrigin.scheduled;

  /// CLI and scheduled work never raise ordinary work notifications. A
  /// silenced value also suppresses a user-origin replay or background wake.
  bool get suppressesNotifications => !notifyEnabled || !isUser;

  bool get isDefaultUser =>
      isUser && notifyEnabled && scheduleId == null && scheduleRunId == null;

  WorkNotificationAttribution silenced() =>
      notifyEnabled ? copyWith(notifyEnabled: false) : this;

  WorkNotificationAttribution copyWith({
    WorkNotificationOrigin? origin,
    String? scheduleId,
    String? scheduleRunId,
    bool? notifyEnabled,
  }) => WorkNotificationAttribution(
    origin: origin ?? this.origin,
    scheduleId: scheduleId ?? this.scheduleId,
    scheduleRunId: scheduleRunId ?? this.scheduleRunId,
    notifyEnabled: notifyEnabled ?? this.notifyEnabled,
  );

  Map<String, dynamic> toJson() => {
    'origin': origin.name,
    if (scheduleId != null) 'schedule_id': scheduleId,
    if (scheduleRunId != null) 'schedule_run_id': scheduleRunId,
    if (!notifyEnabled) 'notify': false,
  };

  Map<String, dynamic> metadata() => {
    workNotificationAttributionMetadataKey: toJson(),
  };

  static WorkNotificationAttribution? fromMetadata(
    Map<dynamic, dynamic>? metadata,
  ) {
    if (metadata == null) return null;
    final direct = _fromJson(metadata[workNotificationAttributionMetadataKey]);
    if (direct != null) return direct;
    final payload = metadata['payload'];
    if (payload is Map) {
      final nested = _fromJson(payload[workNotificationAttributionMetadataKey]);
      if (nested != null) return nested;
      final sessionMetadata = payload['session_metadata'];
      if (sessionMetadata is Map) {
        return _fromJson(
          sessionMetadata[workNotificationAttributionMetadataKey],
        );
      }
    }
    return null;
  }

  static WorkNotificationAttribution? _fromJson(Object? raw) {
    if (raw is! Map) return null;
    final originName = raw['origin']?.toString();
    final origin = WorkNotificationOrigin.values
        .where((value) => value.name == originName)
        .firstOrNull;
    if (origin == null) return null;
    return WorkNotificationAttribution(
      origin: origin,
      scheduleId: raw['schedule_id']?.toString(),
      scheduleRunId: raw['schedule_run_id']?.toString(),
      notifyEnabled: raw['notify'] != false,
    );
  }

  /// Resolves the work's attribution from its event/request metadata, legacy
  /// CLI marker, and cron platform fallback (carrying [runId] as the exact
  /// schedule run id).
  static WorkNotificationAttribution resolve({
    Map<dynamic, dynamic>? eventMetadata,
    Map<String, dynamic>? requestMetadata,
    bool cronPlatform = false,
    String? runId,
  }) {
    final explicit =
        fromMetadata(eventMetadata) ?? fromMetadata(requestMetadata);
    if (explicit != null) return explicit;
    if (isRunCommandTurnMetadata(requestMetadata) ||
        runCommandMarkerInEventMetadata(eventMetadata)) {
      return cli;
    }
    // A cron dispatch's run identity is its event run id, even where an
    // admission hop rebuilt the event without its metadata payload.
    if (cronPlatform) return scheduled(scheduleRunId: runId);
    return user;
  }

  @override
  String toString() =>
      'WorkNotificationAttribution(${origin.name}, scheduleId: $scheduleId, '
      'scheduleRunId: $scheduleRunId, notify: $notifyEnabled)';
}

/// Whether [metadata] marks a delegated `sanad run` turn.
bool isRunCommandTurnMetadata(Map<String, dynamic>? metadata) =>
    metadata?[runCommandTurnMetadataKey] == true;

/// Why a scheduled run is being closed, for the one close table in
/// `decideScheduledRunClose`: a carrying turn answered, failed, or was
/// stopped by the user, or the result was delivered inside another turn.
enum ScheduledRunCloseReason { turnAnswered, turnFailed, turnStopped, covered }

/// Whether durable event metadata records a delegated `sanad run` turn.
///
/// The marker rides at the top level for an in-process event and inside the
/// canonical `payload.session_metadata` after a restart.
bool runCommandMarkerInEventMetadata(Map<dynamic, dynamic>? eventMetadata) {
  if (eventMetadata == null) return false;
  if (eventMetadata[runCommandTurnMetadataKey] == true) return true;
  final payload = eventMetadata['payload'];
  if (payload is! Map) return false;
  final sessionMetadata = payload['session_metadata'];
  return sessionMetadata is Map &&
      sessionMetadata[runCommandTurnMetadataKey] == true;
}
