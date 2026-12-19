part of '../../sanad_dev_cli.dart';

const testQueueDefaultTargetBranch = 'main';
const testQueueJobSchemaVersion = 2;
const testQueueAdvanceModes = ['advance', 'no-advance'];

/// Rejects a job record whose protocol markers are missing, inconsistent, or
/// newer than this worker understands, so an incomplete or no-advance record
/// can never be promoted.
String? testQueueUnsupportedJobReason(Map<String, dynamic> json) {
  final version = json['job_version'];
  if (version != null) {
    if (version is! num || version != version.toInt()) {
      return 'unsupported-job: job_version $version';
    }
    if (version > testQueueJobSchemaVersion) {
      return 'unsupported-job: schema $version';
    }
  }
  final rawMode = json['advance_mode'];
  final mode = rawMode?.toString();
  if (mode != null && mode.isNotEmpty && !testQueueAdvanceModes.contains(mode)) {
    return 'unsupported-job: advance_mode $mode';
  }
  if (mode == null || mode.isEmpty) {
    return 'unsupported-job: advance_mode missing';
  }
  final rawNoAdvance = json['no_advance'];
  if (rawNoAdvance != null && rawNoAdvance is! bool) {
    return 'unsupported-job: no_advance invalid';
  }
  if (rawNoAdvance is bool) {
    final expected = rawNoAdvance ? 'no-advance' : 'advance';
    if (mode != expected) {
      return 'unsupported-job: inconsistent advance_mode $mode';
    }
  }
  if (version == null) {
    return 'unsupported-job: job_version missing';
  }
  if (version < testQueueJobSchemaVersion) {
    return 'unsupported-job: schema $version';
  }
  if (rawNoAdvance == null) {
    return 'unsupported-job: no_advance missing';
  }
  final target = json['target_branch'];
  if (target is! String || target.trim().isEmpty) {
    return 'unsupported-job: target_branch missing';
  }
  return null;
}

class TestQueueJob {
  TestQueueJob({
    required this.id,
    required this.branch,
    required this.requestedLanes,
    required this.status,
    required this.enqueuedAt,
    this.targetBranch = testQueueDefaultTargetBranch,
    this.noAdvance = false,
    this.verdict,
    this.reason,
    this.lanes = const [],
    this.affectedLanes = const [],
    this.startedAt,
    this.finishedAt,
    this.durationMs,
    this.base,
    this.candidate,
    this.activePgid,
    this.flakes = const [],
    this.failingFiles = const [],
    this.unverified = const [],
    this.advanced,
    this.requeuedId,
    this.backupRemote,
    this.backupWarning,
    this.targetFastForwardWorktree,
    this.targetFastForwarded,
    this.laneDurationsMs = const {},
    this.unsupportedReason,
    this.rawRecord,
  });

  final int id;
  final String branch;

  /// Target branch advanced by a promoting job; defaults to `main`.
  final String targetBranch;

  /// Diagnostic jobs run the candidate and lanes but never advance or push.
  final bool noAdvance;

  /// `null` means `auto`.
  final List<String>? requestedLanes;

  /// `queued`, `running`, or `done`.
  String status;

  /// `green`, `failed`, `rejected`, or `requeued` once [status] is `done`.
  String? verdict;
  String? reason;
  List<String> lanes;

  /// Lanes recomputed for this candidate from the CI classifier.
  List<String> affectedLanes;
  String enqueuedAt;
  String? startedAt;
  String? finishedAt;
  int? durationMs;
  String? base;
  String? candidate;

  /// Process group id of the currently executing command, if any.
  int? activePgid;
  List<TestQueueFlake> flakes;
  List<String> failingFiles;

  /// Checks the lane could not run locally (for example missing Chrome).
  List<String> unverified;
  bool? advanced;
  int? requeuedId;

  /// Configured backup remote used after a green advance, if any.
  String? backupRemote;

  /// Best-effort backup push failure; never changes the job verdict.
  String? backupWarning;

  /// Checked-out target worktree fast-forwarded after a green advance.
  String? targetFastForwardWorktree;
  bool? targetFastForwarded;

  /// Per-lane wall time in milliseconds recorded during execution.
  Map<String, int> laneDurationsMs;

  /// Non-null when a record read from disk is not understood by this worker.
  final String? unsupportedReason;

  /// Original decoded JSON for an unsupported record so rejecting it updates
  /// only result fields and preserves its protocol markers.
  final Map<String, dynamic>? rawRecord;

  String get advanceMode => noAdvance ? 'no-advance' : 'advance';

  String get requestedLanesText =>
      requestedLanes == null ? 'auto' : requestedLanes!.join(',');

  Map<String, dynamic> toJson() {
    final protocol = unsupportedReason == null
        ? <String, dynamic>{
            'id': id,
            'branch': branch,
            'job_version': testQueueJobSchemaVersion,
            'advance_mode': advanceMode,
            'target_branch': targetBranch,
            'no_advance': noAdvance,
            'requested_lanes': requestedLanes,
            'enqueued_at': enqueuedAt,
          }
        : <String, dynamic>{
            // A rejected record keeps its original protocol markers; only
            // result fields are added so nothing is retargeted or upgraded.
            ...?rawRecord,
          };
    return {
      ...protocol,
      'status': status,
      'verdict': verdict,
      'reason': reason,
      'lanes': lanes,
      'affected_lanes': affectedLanes,
      'started_at': startedAt,
      'finished_at': finishedAt,
      'duration_ms': durationMs,
      'base': base,
      'candidate': candidate,
      'active_pgid': activePgid,
      'flakes': flakes.map((flake) => flake.toJson()).toList(),
      'failing_files': failingFiles,
      'unverified': unverified,
      'advanced': advanced,
      'requeued_id': requeuedId,
      'backup_remote': backupRemote,
      'backup_warning': backupWarning,
      'target_fast_forward_worktree': targetFastForwardWorktree,
      'target_fast_forwarded': targetFastForwarded,
      'lane_durations_ms': laneDurationsMs,
    };
  }

  static TestQueueJob fromJson(Map<String, dynamic> json) {
    final rawRequested = json['requested_lanes'];
    final rawTarget = json['target_branch']?.toString().trim();
    final unsupportedReason = testQueueUnsupportedJobReason(json);
    return TestQueueJob(
      id: (json['id'] as num?)?.toInt() ?? 0,
      branch: json['branch']?.toString() ?? '',
      unsupportedReason: unsupportedReason,
      targetBranch: rawTarget == null || rawTarget.isEmpty
          ? testQueueDefaultTargetBranch
          : rawTarget,
      noAdvance: json['no_advance'] as bool? ?? false,
      requestedLanes: rawRequested == null
          ? null
          : (rawRequested as List).map((lane) => lane.toString()).toList(),
      status: json['status']?.toString() ?? 'queued',
      verdict: json['verdict']?.toString(),
      reason: json['reason']?.toString(),
      lanes: ((json['lanes'] as List?) ?? const [])
          .map((lane) => lane.toString())
          .toList(),
      affectedLanes: ((json['affected_lanes'] as List?) ?? const [])
          .map((lane) => lane.toString())
          .toList(),
      enqueuedAt: json['enqueued_at']?.toString() ?? '',
      rawRecord: Map<String, dynamic>.from(json),
      startedAt: json['started_at']?.toString(),
      finishedAt: json['finished_at']?.toString(),
      durationMs: (json['duration_ms'] as num?)?.toInt(),
      base: json['base']?.toString(),
      candidate: json['candidate']?.toString(),
      activePgid: (json['active_pgid'] as num?)?.toInt(),
      flakes: ((json['flakes'] as List?) ?? const [])
          .whereType<Map>()
          .map(
            (flake) => TestQueueFlake.fromJson(
              Map<String, dynamic>.from(flake),
            ),
          )
          .toList(),
      failingFiles: ((json['failing_files'] as List?) ?? const [])
          .map((file) => file.toString())
          .toList(),
      unverified: ((json['unverified'] as List?) ?? const [])
          .map((item) => item.toString())
          .toList(),
      advanced: json['advanced'] as bool?,
      requeuedId: (json['requeued_id'] as num?)?.toInt(),
      backupRemote: json['backup_remote']?.toString(),
      backupWarning: json['backup_warning']?.toString(),
      targetFastForwardWorktree: json['target_fast_forward_worktree']?.toString(),
      targetFastForwarded: json['target_fast_forwarded'] as bool?,
      laneDurationsMs: ((json['lane_durations_ms'] as Map?) ?? const {})
          .map((lane, ms) => MapEntry(lane.toString(), (ms as num).toInt())),
    );
  }
}

String formatTestQueueDuration(int? durationMs) {
  if (durationMs == null) return '-';
  final seconds = durationMs / 1000;
  if (seconds < 60) return '${seconds.toStringAsFixed(0)}s';
  final minutes = seconds ~/ 60;
  final remaining = (seconds % 60).toStringAsFixed(0).padLeft(2, '0');
  return '${minutes}m${remaining}s';
}

/// One short result line per job for humans and `status`.
String formatTestQueueResultLine(TestQueueJob job, {required String logPath}) {
  final lanes = job.lanes.isNotEmpty
      ? job.lanes.join(',')
      : job.requestedLanesText;
  final verdict = job.verdict ?? job.status;
  final flakes = job.flakes.isEmpty
      ? '0'
      : job.flakes
            .map((flake) => '${flake.lane}:${flake.file}')
            .join(',');
  final reason = job.reason == null ? '' : ' reason=${job.reason}';
  final failing = job.failingFiles.isEmpty
      ? ''
      : ' failing=${job.failingFiles.join(',')}';
  final unverified = job.unverified.isEmpty
      ? ''
      : ' unverified=${job.unverified.join(',')}';
  final backup = job.backupRemote == null
      ? ''
      : job.backupWarning == null
      ? ' backup=ok:${job.backupRemote}'
      : ' backup=failed:${job.backupRemote}';
  return '${job.id} ${job.branch} lanes=$lanes verdict=$verdict$reason '
      'duration=${formatTestQueueDuration(job.durationMs)} '
      'flakes=$flakes$unverified$backup$failing log=$logPath';
}

/// One compact status line for coordinator watchers.
String formatTestQueueBriefLine(List<TestQueueJob> jobs) {
  TestQueueJob? running;
  TestQueueJob? last;
  var queued = 0;
  for (final job in jobs) {
    if (job.status == 'running' && running == null) running = job;
    if (job.status == 'queued') queued++;
    if (job.status == 'done' && job.verdict != null) last = job;
  }
  final runningText = running == null
      ? 'running=none'
      : 'running=${running.id}:${running.branch}:'
            '${running.lanes.isNotEmpty ? running.lanes.join(',') : running.requestedLanesText}';
  final lastText = last == null
      ? 'last=none'
      : 'last=${last.id}:${last.verdict}';
  return '$runningText queued=$queued $lastText';
}
