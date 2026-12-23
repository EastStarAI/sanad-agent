import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import '../tool_execution_outcome.dart';

typedef ProcessIdentityReader = String? Function(int pid);

/// Tri-state result of probing whether a process or process group still exists.
enum ProcessProbeState { alive, absent, unknown }

typedef ProcessIdentityProbe =
    ({ProcessProbeState state, String? identity}) Function(int pid);
typedef ProcessContainmentProbe =
    Future<ProcessProbeState> Function(ProcessFingerprint fingerprint);
typedef ProcessSignalSender =
    Future<bool> Function(ProcessFingerprint fingerprint, {required bool force});

/// Identity captured at spawn for safe late cleanup.
class ProcessFingerprint {
  final int pid;
  final DateTime capturedAt;
  final String startIdentity;
  final String containmentIdentity;
  final int? processGroupId;
  final bool usesProcessGroup;

  const ProcessFingerprint({
    required this.pid,
    required this.capturedAt,
    required this.startIdentity,
    required this.containmentIdentity,
    required this.processGroupId,
    required this.usesProcessGroup,
  });

  Map<String, dynamic> toJson() => {
    'pid': pid,
    'captured_at': capturedAt.toIso8601String(),
    'start_identity': startIdentity,
    'containment_identity': containmentIdentity,
    'process_group_id': processGroupId,
    'uses_process_group': usesProcessGroup,
  };

  static ProcessFingerprint? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final pid = map['pid'] is int
        ? map['pid'] as int
        : int.tryParse(map['pid']?.toString() ?? '');
    final capturedAt = DateTime.tryParse(map['captured_at']?.toString() ?? '');
    final startIdentity = map['start_identity']?.toString();
    if (pid == null || capturedAt == null || startIdentity == null) return null;
    final processGroupId = map['process_group_id'] is int
        ? map['process_group_id'] as int
        : int.tryParse(map['process_group_id']?.toString() ?? '');
    return ProcessFingerprint(
      pid: pid,
      capturedAt: capturedAt,
      startIdentity: startIdentity,
      containmentIdentity: map['containment_identity']?.toString() ?? '',
      processGroupId: processGroupId,
      usesProcessGroup: map['uses_process_group'] == true,
    );
  }
}

/// Owns one spawned process tree and performs bounded TERM -> grace -> KILL
/// cleanup. The handle never uses a PPID snapshot as its ownership boundary.
class ProcessTreeHandle {
  final Process _process;
  final ProcessIdentityReader _identityReader;
  final _WindowsJobObject? _windowsJob;
  final ProcessFingerprint fingerprint;
  bool _released = false;
  bool _processExited = false;
  Future<ToolProcessCleanupReport>? _terminationFuture;

  ProcessTreeHandle._(
    this._process,
    this.fingerprint,
    this._identityReader,
    this._windowsJob,
  ) {
    unawaited(
      _process.exitCode.then((_) {
        _processExited = true;
      }),
    );
  }

  int get pid => _process.pid;

  /// Marks natural completion and releases native containment ownership.
  void release() {
    if (_released) return;
    _released = true;
    _windowsJob?.close();
  }

  /// Completes a naturally exited command without allowing descendants to
  /// escape foreground ownership.
  Future<ToolProcessCleanupReport> completeNaturally({
    Duration gracePeriod = const Duration(milliseconds: 500),
  }) async {
    _processExited = true;
    final state = await _probeContainment();
    if (state != ProcessProbeState.absent) {
      return terminate(gracePeriod: gracePeriod);
    }
    release();
    return ToolProcessCleanupReport(
      outcome: ToolProcessCleanupOutcome.exited,
      pid: fingerprint.pid,
      diagnostics: 'natural_exit',
    );
  }

  Future<ToolProcessCleanupReport> terminate({
    Duration gracePeriod = const Duration(milliseconds: 500),
  }) {
    if (_released) {
      return Future.value(
        ToolProcessCleanupReport(
          outcome: ToolProcessCleanupOutcome.exited,
          pid: fingerprint.pid,
          diagnostics: 'already_released',
        ),
      );
    }
    return _terminationFuture ??= _terminate(gracePeriod);
  }

  Future<ToolProcessCleanupReport> _terminate(Duration gracePeriod) async {
    final initialState = await _probeContainment();
    if (initialState == ProcessProbeState.absent) {
      release();
      return ToolProcessCleanupReport(
        outcome: ToolProcessCleanupOutcome.exited,
        pid: fingerprint.pid,
        diagnostics: 'already_exited',
      );
    }
    if (initialState == ProcessProbeState.unknown) {
      return ToolProcessCleanupReport(
        outcome: ToolProcessCleanupOutcome.failed,
        pid: fingerprint.pid,
        diagnostics: 'probe_unknown',
      );
    }
    if (!_processExited) {
      final preTerm = _verifyOwner('');
      if (preTerm != null) return preTerm;
    }

    try {
      final termSent = await _signal(force: false);
      final afterTerm = await _waitForTreeExit(gracePeriod);
      if (afterTerm == ProcessProbeState.absent) {
        if (!termSent) {
          return ToolProcessCleanupReport(
            outcome: ToolProcessCleanupOutcome.failed,
            pid: fingerprint.pid,
            diagnostics: 'term_signal_failed',
          );
        }
        release();
        return ToolProcessCleanupReport(
          outcome: ToolProcessCleanupOutcome.exited,
          pid: fingerprint.pid,
        );
      }
      if (afterTerm == ProcessProbeState.unknown) {
        return ToolProcessCleanupReport(
          outcome: ToolProcessCleanupOutcome.failed,
          pid: fingerprint.pid,
          diagnostics: 'probe_unknown_after_term',
        );
      }

      // Re-verify identity right before KILL so a PID reused during the grace
      // window is never signalled.
      if (!_processExited) {
        final preKill = _verifyOwner('_before_kill');
        if (preKill != null) return preKill;
      }

      final killSent = await _signal(force: true);
      final afterKill = await _waitForTreeExit(const Duration(seconds: 2));
      if (afterKill == ProcessProbeState.absent && killSent) {
        release();
        return ToolProcessCleanupReport(
          outcome: ToolProcessCleanupOutcome.escalated,
          pid: fingerprint.pid,
        );
      }
      final diagnostics = afterKill == ProcessProbeState.unknown
          ? 'probe_unknown_after_kill'
          : !killSent
          ? 'kill_signal_failed'
          : 'kill_unverified';
      return ToolProcessCleanupReport(
        outcome: ToolProcessCleanupOutcome.failed,
        pid: fingerprint.pid,
        diagnostics: diagnostics,
      );
    } catch (error) {
      return ToolProcessCleanupReport(
        outcome: ToolProcessCleanupOutcome.failed,
        pid: fingerprint.pid,
        diagnostics: error.toString(),
      );
    }
  }

  ToolProcessCleanupReport? _verifyOwner(String suffix) {
    if (_process.pid != fingerprint.pid) {
      return ToolProcessCleanupReport(
        outcome: ToolProcessCleanupOutcome.ownershipLost,
        pid: fingerprint.pid,
        diagnostics: 'fingerprint_mismatch$suffix',
      );
    }
    final identity = _identityReader(fingerprint.pid);
    if (identity == null) {
      return ToolProcessCleanupReport(
        outcome: ToolProcessCleanupOutcome.failed,
        pid: fingerprint.pid,
        diagnostics: 'probe_unknown$suffix',
      );
    }
    if (identity != fingerprint.startIdentity) {
      return ToolProcessCleanupReport(
        outcome: ToolProcessCleanupOutcome.ownershipLost,
        pid: fingerprint.pid,
        diagnostics: 'fingerprint_mismatch$suffix',
      );
    }
    return null;
  }

  Future<ProcessProbeState> _probeContainment() async {
    if (Platform.isWindows) {
      final job = _windowsJob;
      if (job != null) {
        return job.hasActiveProcesses()
            ? ProcessProbeState.alive
            : ProcessProbeState.absent;
      }
      return _processExited
          ? ProcessProbeState.absent
          : ProcessProbeState.alive;
    }
    final pgid = fingerprint.processGroupId;
    if (fingerprint.usesProcessGroup && pgid != null) {
      return ProcessTreeController._probeProcessGroup(pgid);
    }
    return _processExited ? ProcessProbeState.absent : ProcessProbeState.alive;
  }

  Future<bool> _signal({required bool force}) async {
    if (Platform.isWindows) {
      if (force) {
        final job = _windowsJob;
        if (job != null && job.isOpen) {
          job.close();
          return true;
        }
      }
      return ProcessTreeController._sendSignal(fingerprint, force: force);
    }
    if (fingerprint.usesProcessGroup && fingerprint.processGroupId != null) {
      return ProcessTreeController._sendSignal(fingerprint, force: force);
    }
    return _process.kill(force ? ProcessSignal.sigkill : ProcessSignal.sigterm);
  }

  Future<ProcessProbeState> _waitForTreeExit(Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    ProcessProbeState state;
    do {
      state = await _probeContainment();
      if (state != ProcessProbeState.alive) return state;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    } while (DateTime.now().isBefore(deadline));
    return _probeContainment();
  }
}

/// Factory for run-owned process trees started by shell tools.
class ProcessTreeController {
  const ProcessTreeController._();

  static ProcessTreeHandle attach(
    Process process, {
    required bool usesProcessGroup,
    ProcessIdentityReader? identityReader,
  }) {
    final reader = identityReader ?? _readProcessIdentity;
    // Very short commands can exit before attach observes their OS identity.
    // The sentinel fails closed if cleanup later sees a live reused PID, while
    // natural completion can still release an already-empty containment.
    final identity = reader(process.pid) ?? 'unavailable-at-attach';
    final windowsJob = Platform.isWindows
        ? _WindowsJobObject.attach(process.pid)
        : null;
    return ProcessTreeHandle._(
      process,
      ProcessFingerprint(
        pid: process.pid,
        capturedAt: DateTime.now().toUtc(),
        startIdentity: identity,
        containmentIdentity: Platform.isWindows
            ? 'job:${windowsJob == null ? 'taskkill-fallback' : 'owned'}:${process.pid}'
            : usesProcessGroup
            ? 'pgid:${process.pid}'
            : 'pid:${process.pid}',
        processGroupId: usesProcessGroup ? process.pid : null,
        usesProcessGroup: usesProcessGroup,
      ),
      reader,
      windowsJob,
    );
  }

  /// Reclaims a persisted shell containment after the daemon that spawned it
  /// disappeared. The start identity is verified before TERM and again right
  /// before KILL to prevent signalling a reused PID or PGID.
  static Future<ToolProcessCleanupReport> terminatePersisted(
    ProcessFingerprint fingerprint, {
    Duration gracePeriod = const Duration(milliseconds: 500),
    ProcessIdentityProbe? identityProbe,
    ProcessContainmentProbe? containmentProbe,
    ProcessSignalSender? signalSender,
  }) async {
    final probeIdentity = identityProbe ?? _probeProcessIdentity;
    final probeContainment =
        containmentProbe ??
        (ProcessFingerprint fp) => _probePersistedContainment(fp, probeIdentity);
    final sendSignal = signalSender ?? _sendSignal;

    final initial = await probeContainment(fingerprint);
    if (initial == ProcessProbeState.absent) {
      return ToolProcessCleanupReport(
        outcome: ToolProcessCleanupOutcome.exited,
        pid: fingerprint.pid,
        diagnostics: 'already_exited_after_restart',
      );
    }
    if (initial == ProcessProbeState.unknown) {
      return ToolProcessCleanupReport(
        outcome: ToolProcessCleanupOutcome.failed,
        pid: fingerprint.pid,
        diagnostics: 'probe_unknown_after_restart',
      );
    }
    final preTerm = _verifyPersistedOwner(
      fingerprint,
      probeIdentity,
      suffix: '_after_restart',
    );
    if (preTerm != null) return preTerm;

    try {
      final termSent = await sendSignal(fingerprint, force: false);
      final afterTerm = await _waitForPersistedExit(
        fingerprint,
        gracePeriod,
        probeContainment,
      );
      if (afterTerm == ProcessProbeState.absent) {
        if (!termSent) {
          return ToolProcessCleanupReport(
            outcome: ToolProcessCleanupOutcome.failed,
            pid: fingerprint.pid,
            diagnostics: 'term_signal_failed',
          );
        }
        return ToolProcessCleanupReport(
          outcome: ToolProcessCleanupOutcome.exited,
          pid: fingerprint.pid,
        );
      }
      if (afterTerm == ProcessProbeState.unknown) {
        return ToolProcessCleanupReport(
          outcome: ToolProcessCleanupOutcome.failed,
          pid: fingerprint.pid,
          diagnostics: 'probe_unknown_after_term',
        );
      }

      // Re-verify recorded identity right before KILL so a PID reused during
      // the grace window is never signalled.
      final preKill = _verifyPersistedOwner(
        fingerprint,
        probeIdentity,
        suffix: '_before_kill',
      );
      if (preKill != null) return preKill;

      final killSent = await sendSignal(fingerprint, force: true);
      final afterKill = await _waitForPersistedExit(
        fingerprint,
        const Duration(seconds: 2),
        probeContainment,
      );
      if (afterKill == ProcessProbeState.absent && killSent) {
        return ToolProcessCleanupReport(
          outcome: ToolProcessCleanupOutcome.escalated,
          pid: fingerprint.pid,
        );
      }
      final diagnostics = afterKill == ProcessProbeState.unknown
          ? 'probe_unknown_after_kill'
          : !killSent
          ? 'kill_signal_failed'
          : 'restart_cleanup_unverified';
      return ToolProcessCleanupReport(
        outcome: ToolProcessCleanupOutcome.failed,
        pid: fingerprint.pid,
        diagnostics: diagnostics,
      );
    } catch (error) {
      return ToolProcessCleanupReport(
        outcome: ToolProcessCleanupOutcome.failed,
        pid: fingerprint.pid,
        diagnostics: error.toString(),
      );
    }
  }

  static ToolProcessCleanupReport? _verifyPersistedOwner(
    ProcessFingerprint fingerprint,
    ProcessIdentityProbe probeIdentity, {
    required String suffix,
  }) {
    final probe = probeIdentity(fingerprint.pid);
    if (probe.state == ProcessProbeState.unknown) {
      return ToolProcessCleanupReport(
        outcome: ToolProcessCleanupOutcome.failed,
        pid: fingerprint.pid,
        diagnostics: 'probe_unknown$suffix',
      );
    }
    if (probe.state == ProcessProbeState.absent) {
      return ToolProcessCleanupReport(
        outcome: ToolProcessCleanupOutcome.ownershipLost,
        pid: fingerprint.pid,
        diagnostics: 'fingerprint_unverifiable$suffix',
      );
    }
    if (probe.identity != fingerprint.startIdentity) {
      return ToolProcessCleanupReport(
        outcome: ToolProcessCleanupOutcome.ownershipLost,
        pid: fingerprint.pid,
        diagnostics: 'fingerprint_mismatch$suffix',
      );
    }
    return null;
  }

  static Future<bool> _sendSignal(
    ProcessFingerprint fingerprint, {
    required bool force,
  }) async {
    if (Platform.isWindows) {
      final result = await Process.run('taskkill', [
        '/PID',
        '${fingerprint.pid}',
        '/T',
        if (force) '/F',
      ]);
      return result.exitCode == 0;
    }
    final signal = force ? ProcessSignal.sigkill : ProcessSignal.sigterm;
    final target = fingerprint.usesProcessGroup
        ? -(fingerprint.processGroupId ?? fingerprint.pid)
        : fingerprint.pid;
    return Process.killPid(target, signal);
  }

  static Future<ProcessProbeState> _waitForPersistedExit(
    ProcessFingerprint fingerprint,
    Duration timeout,
    ProcessContainmentProbe probeContainment,
  ) async {
    final deadline = DateTime.now().add(timeout);
    ProcessProbeState state;
    do {
      state = await probeContainment(fingerprint);
      if (state != ProcessProbeState.alive) return state;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    } while (DateTime.now().isBefore(deadline));
    return probeContainment(fingerprint);
  }

  static Future<ProcessProbeState> _probePersistedContainment(
    ProcessFingerprint fingerprint,
    ProcessIdentityProbe probeIdentity,
  ) async {
    if (Platform.isWindows || !fingerprint.usesProcessGroup) {
      return probeIdentity(fingerprint.pid).state;
    }
    final pgid = fingerprint.processGroupId;
    if (pgid == null) return ProcessProbeState.unknown;
    return _probeProcessGroup(pgid);
  }

  static Future<ProcessProbeState> _probeProcessGroup(int pgid) async {
    try {
      final result = await Process.run('ps', ['-eo', 'pgid=,stat=']);
      if (result.exitCode != 0) return ProcessProbeState.unknown;
      for (final line in result.stdout.toString().split('\n')) {
        final match = RegExp(r'^\s*(\d+)\s+(\S+)').firstMatch(line);
        if (match == null || int.tryParse(match.group(1)!) != pgid) continue;
        if (!match.group(2)!.startsWith('Z')) return ProcessProbeState.alive;
      }
      return ProcessProbeState.absent;
    } catch (_) {
      return ProcessProbeState.unknown;
    }
  }

  static String? _readProcessIdentity(int pid) =>
      _probeProcessIdentity(pid).identity;

  static ({ProcessProbeState state, String? identity}) _probeProcessIdentity(
    int pid,
  ) {
    if (Platform.isLinux) {
      try {
        final stat = File('/proc/$pid/stat').readAsStringSync();
        final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
        // The suffix starts at proc field 3; starttime is field 22.
        if (fields.length <= 19 || fields[19].isEmpty) {
          return (state: ProcessProbeState.unknown, identity: null);
        }
        return (state: ProcessProbeState.alive, identity: fields[19]);
      } on PathNotFoundException {
        return (state: ProcessProbeState.absent, identity: null);
      } on FileSystemException catch (error) {
        return error.osError?.errorCode == 2
            ? (state: ProcessProbeState.absent, identity: null)
            : (state: ProcessProbeState.unknown, identity: null);
      } catch (_) {
        return (state: ProcessProbeState.unknown, identity: null);
      }
    }
    if (Platform.isMacOS) {
      try {
        final result = Process.runSync('ps', ['-o', 'lstart=', '-p', '$pid']);
        if (result.exitCode != 0) {
          final stderr = result.stderr.toString().trim();
          // `ps -p` exits 1 with no stderr when the pid does not exist.
          return result.exitCode == 1 && stderr.isEmpty
              ? (state: ProcessProbeState.absent, identity: null)
              : (state: ProcessProbeState.unknown, identity: null);
        }
        final value = result.stdout.toString().trim();
        return value.isEmpty
            ? (state: ProcessProbeState.absent, identity: null)
            : (state: ProcessProbeState.alive, identity: value);
      } catch (_) {
        return (state: ProcessProbeState.unknown, identity: null);
      }
    }
    if (Platform.isWindows) {
      try {
        final result = Process.runSync('powershell.exe', [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          '(Get-Process -Id $pid).StartTime.ToUniversalTime().Ticks',
        ]);
        if (result.exitCode != 0) {
          final stderr = result.stderr.toString();
          return stderr.contains(
                'Cannot find a process with the process identifier',
              )
              ? (state: ProcessProbeState.absent, identity: null)
              : (state: ProcessProbeState.unknown, identity: null);
        }
        final value = result.stdout.toString().trim();
        return value.isEmpty
            ? (state: ProcessProbeState.unknown, identity: null)
            : (state: ProcessProbeState.alive, identity: value);
      } catch (_) {
        return (state: ProcessProbeState.unknown, identity: null);
      }
    }
    return (state: ProcessProbeState.unknown, identity: null);
  }
}

typedef _CreateJobObjectNative =
    Pointer<Void> Function(Pointer<Void>, Pointer<Utf16>);
typedef _CreateJobObjectDart =
    Pointer<Void> Function(Pointer<Void>, Pointer<Utf16>);
typedef _SetInformationJobObjectNative =
    Int32 Function(Pointer<Void>, Int32, Pointer<Void>, Uint32);
typedef _SetInformationJobObjectDart =
    int Function(Pointer<Void>, int, Pointer<Void>, int);
typedef _OpenProcessNative = Pointer<Void> Function(Uint32, Int32, Uint32);
typedef _OpenProcessDart = Pointer<Void> Function(int, int, int);
typedef _AssignProcessToJobObjectNative =
    Int32 Function(Pointer<Void>, Pointer<Void>);
typedef _AssignProcessToJobObjectDart =
    int Function(Pointer<Void>, Pointer<Void>);
typedef _CloseHandleNative = Int32 Function(Pointer<Void>);
typedef _CloseHandleDart = int Function(Pointer<Void>);
typedef _QueryInformationJobObjectNative =
    Int32 Function(
      Pointer<Void>,
      Int32,
      Pointer<Void>,
      Uint32,
      Pointer<Uint32>,
    );
typedef _QueryInformationJobObjectDart =
    int Function(Pointer<Void>, int, Pointer<Void>, int, Pointer<Uint32>);

/// Minimal Windows Job Object wrapper. Kill-on-close makes the kernel-owned job
/// the primary containment boundary; taskkill is used only when setup fails.
class _WindowsJobObject {
  static const _jobObjectExtendedLimitInformation = 9;
  static const _jobObjectLimitKillOnJobClose = 0x00002000;
  static const _processTerminate = 0x0001;
  static const _processSetQuota = 0x0100;

  final Pointer<Void> _handle;
  final _CloseHandleDart _closeHandle;
  final _QueryInformationJobObjectDart _queryInformation;
  bool _closed = false;

  _WindowsJobObject._(this._handle, this._closeHandle, this._queryInformation);

  bool get isOpen => !_closed;

  static _WindowsJobObject? attach(int pid) {
    try {
      final kernel32 = DynamicLibrary.open('kernel32.dll');
      final createJob = kernel32
          .lookupFunction<_CreateJobObjectNative, _CreateJobObjectDart>(
            'CreateJobObjectW',
          );
      final setInformation = kernel32
          .lookupFunction<
            _SetInformationJobObjectNative,
            _SetInformationJobObjectDart
          >('SetInformationJobObject');
      final openProcess = kernel32
          .lookupFunction<_OpenProcessNative, _OpenProcessDart>('OpenProcess');
      final assignProcess = kernel32
          .lookupFunction<
            _AssignProcessToJobObjectNative,
            _AssignProcessToJobObjectDart
          >('AssignProcessToJobObject');
      final closeHandle = kernel32
          .lookupFunction<_CloseHandleNative, _CloseHandleDart>('CloseHandle');
      final queryInformation = kernel32
          .lookupFunction<
            _QueryInformationJobObjectNative,
            _QueryInformationJobObjectDart
          >('QueryInformationJobObject');

      final job = createJob(nullptr, nullptr.cast<Utf16>());
      if (job == nullptr) return null;
      final infoSize = sizeOf<IntPtr>() == 8 ? 144 : 112;
      final info = calloc<Uint8>(infoSize);
      try {
        (info + 16).cast<Uint32>().value = _jobObjectLimitKillOnJobClose;
        if (setInformation(
              job,
              _jobObjectExtendedLimitInformation,
              info.cast<Void>(),
              infoSize,
            ) ==
            0) {
          closeHandle(job);
          return null;
        }
      } finally {
        calloc.free(info);
      }

      final process = openProcess(_processTerminate | _processSetQuota, 0, pid);
      if (process == nullptr) {
        closeHandle(job);
        return null;
      }
      try {
        if (assignProcess(job, process) == 0) {
          closeHandle(job);
          return null;
        }
      } finally {
        closeHandle(process);
      }
      return _WindowsJobObject._(job, closeHandle, queryInformation);
    } catch (_) {
      return null;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _closeHandle(_handle);
  }

  bool hasActiveProcesses() {
    if (_closed) return false;
    final info = calloc<Uint8>(64);
    try {
      // JOBOBJECT_BASIC_ACCOUNTING_INFORMATION.ActiveProcesses follows four
      // LARGE_INTEGER counters and two DWORD counters.
      if (_queryInformation(_handle, 1, info.cast<Void>(), 64, nullptr) == 0) {
        return true;
      }
      return (info + 40).cast<Uint32>().value > 0;
    } finally {
      calloc.free(info);
    }
  }
}
