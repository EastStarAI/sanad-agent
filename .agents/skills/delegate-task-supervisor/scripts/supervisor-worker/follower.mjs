// Follow a daemon-owned turn after the worker that started it is gone.
//
// `sanad run` is only the transport for one daemon turn: the daemon owns the turn,
// persists it, and can finish it — or ask a question — after the transport is
// gone. `beginFollow` records the worker's exit and probes the durable session
// once immediately; a readable live turn promotes the task to `following`, and
// every later poll mirrors the durable state into exactly the journal transitions
// an attached worker would have produced, so the retry policy, the stall notices,
// and every watcher keep working unchanged. A turn that is not observable at all
// leaves the worker's own verdict in place instead of inventing one.

import { existsSync, mkdirSync, renameSync } from 'node:fs';
import { basename, join } from 'node:path';

import { parseIsoMillis, readResultDigest, routeChange, routeEnd } from '../supervisor-core.mjs';
import {
  SESSION_NOT_FOUND_CODE,
  firstText,
  followActivityFingerprint,
  followDeadlineMsFor,
  followOutcome,
  followPollMsFor,
  followReadFailure,
  interpretSessionSnapshot,
  nextFollowPollMs,
  parseSessionShowOutput,
} from '../supervisor-follow.mjs';
import { formatShortDuration } from '../supervisor-views.mjs';

/**
 * The coordinator's triage view of one task's `result.json`.
 *
 * `sanad run` writes the versioned artifact (status, exit_code, text, ...);
 * wrapper tasks may additionally publish `branch`, `head_sha`, and `pr_url`.
 * Reading them here means a completion line already carries everything needed
 * to decide the next step, without a second call.
 */
function followResultDigest(outcome, state, finishedAt) {
  if (!outcome?.status) return null;
  return {
    status: outcome.status,
    source: outcome.resultSource ?? 'daemon_session',
    sessionId: state?.sessionId ?? null,
    cause: outcome.cause ?? null,
    error: outcome.error ?? null,
    text: outcome.note ?? null,
    ...(outcome.warning ? { warning: outcome.warning } : {}),
    endedAt: finishedAt,
  };
}
export function createFollower(ctx) {

  // -------------------------------------------------------------------------
  // Following a daemon-owned turn after its worker exited
  // -------------------------------------------------------------------------
  // `sanad run` is only the transport for one daemon turn; the turn itself is
  // owned and persisted by the daemon. A worker that exits early — a transient
  // provider timeout, a daemon restart that reclaims the turn — therefore does
  // not end the work. Reporting it `failed` is exactly what left a real session
  // parked in `needs_input` with nobody watching (2026-10-23, run7).
  //
  // `following` keeps the task non-terminal and the poll below mirrors the
  // durable state into the very transitions an attached worker produces, so the
  // retry policy, the stall notices, and every watcher keep working unchanged.
  const isFollowing = (state) => state?.follow?.active === true;

  const stopFollowTimer = (id) => {
    const timer = ctx.followTimers.get(id);
    if (!timer) return;
    clearTimeout(timer);
    ctx.followTimers.delete(id);
  };

  // The worker's own `result.json` can hold an early verdict the daemon later
  // contradicted. It is archived, never deleted, so a followed turn can never be
  // reported through it and the evidence stays available for triage.
  const archivePreFollowResult = (state) => {
    if (!state.resultPath || !existsSync(state.resultPath)) return [];
    const dir = join(ctx.runDir, 'follow', state.id, `attempt-${state.attempt ?? 1}`);
    mkdirSync(dir, { recursive: true });
    const target = join(dir, basename(state.resultPath));
    try {
      renameSync(state.resultPath, target);
      return [target];
    } catch {
      return [];
    }
  };

  // An artifact is the followed turn's own verdict only when it was produced
  // inside the follow window.
  const resultWrittenDuringFollow = (state) => {
    const digest = readResultDigest(state.resultPath);
    if (!digest) return null;
    const startedMs = parseIsoMillis(digest.startedAt);
    const followMs = parseIsoMillis(state.follow?.since);
    if (startedMs == null || followMs == null || startedMs < followMs) return null;
    return digest;
  };

  const settleFollow = (task, outcome) => {
    const state = ctx.manifest.tasks[task.id];
    if (!state || ctx.settled.has(task.id)) return;
    stopFollowTimer(task.id);
    ctx.followInFlight.delete(task.id);
    ctx.settled.add(task.id);
    const finishedAt = new Date().toISOString();
    // The verdict and the result shown for it are one fact. A followed turn's
    // outcome comes from the durable session, so a worker artifact on the same
    // path is triage evidence only: it is never printed as the task's result
    // (2026-10-23: a killed worker wrote `interrupted` after the follow settled
    // `completed`, and the status line showed both).
    const digest = outcome.resultDigest
      ?? (outcome.resultSource === 'worker_artifact' ? readResultDigest(state.resultPath) : null)
      ?? (outcome.resultSource === 'worker_artifact' ? null : followResultDigest(outcome, state, finishedAt));
    const follow = {
      ...(state.follow ?? {}),
      active: false,
      endedAt: finishedAt,
      nextPollAt: null,
      reason: outcome.followReason ?? state.follow?.reason ?? null,
      resultSource: outcome.resultSource ?? 'daemon_session',
      outcome: outcome.status,
      ...(outcome.evidence ? { evidence: outcome.evidence } : {}),
      ...(outcome.warning ? { warning: outcome.warning } : {}),
    };
    ctx.transition(task, outcome.status, {
      finishedAt,
      stateSince: finishedAt,
      cause: outcome.cause ?? null,
      follow,
      resultSource: follow.resultSource,
      note: outcome.note ?? null,
      pid: null,
      // Always written, so a stale artifact-based result can never survive a
      // daemon-session verdict: the follow owns the visible result from here.
      result: digest ?? null,
      requestId: null,
      intervention: null,
      error: outcome.error ?? null,
    });
    const attemptNumber = state.attempt ?? 1;
    // The daemon projection is the route this attempt actually ran on; bind it
    // to the attempt only when it belongs to the same session, so a replacement
    // session never inherits the previous route's baseline.
    const settledRoute = state.route
      && (!state.route.sessionId || !state.sessionId || state.route.sessionId === state.sessionId)
      ? routeEnd(state.route)
      : null;
    const attemptDigest = settledRoute ? { ...(digest ?? {}), ...settledRoute } : digest;
    state.attempts = [
      ...(state.attempts ?? []).filter((entry) => entry.attempt !== attemptNumber),
      {
        attempt: attemptNumber,
        startedAt: state.startedAt ?? null,
        finishedAt,
        status: outcome.status,
        exitCode: state.exitCode ?? null,
        signal: state.signal ?? null,
        cause: outcome.cause ?? null,
        sessionId: state.sessionId ?? null,
        result: attemptDigest,
        resultSource: follow.resultSource,
        followed: true,
      },
    ];
    ctx.recordRouteChange(task, {
      attempt: attemptNumber,
      digest: attemptDigest,
      finishedAt,
    });
    ctx.persist();
    ctx.checkRunCompletion();
    ctx.launchAvailable();
  };

  // One readable snapshot, applied exactly like the attached timeline handler:
  // the durable state becomes the task state, and only real transitions are
  // journaled. Polling the same block every interval writes nothing.
  const applyFollowSnapshot = (task, snapshot) => {
    const state = ctx.manifest.tasks[task.id];
    if (!state || !isFollowing(state)) return;
    const follow = state.follow;
    const nowIso = new Date().toISOString();
    const observedAt = snapshot.updatedAt ?? nowIso;
    // Retain the runtime notice's structured reason/status across polls: the
    // ended snapshot that settles a blocked turn may carry no notice of its own,
    // and the outcome rule needs the last reason the daemon published. Only the
    // structured fields are kept — never a provider message or body.
    if (snapshot.noticeReason) follow.lastNoticeReason = snapshot.noticeReason;
    if (snapshot.noticeStatus) follow.lastNoticeStatus = snapshot.noticeStatus;

    if (snapshot.kind === 'ended') {
      settleFollow(task, followOutcome({
        lastLive: follow.lastLive ?? null,
        cause: follow.lastCause ?? state.cause ?? null,
        artifact: resultWrittenDuringFollow(state),
        // `idle` only says the session stopped publishing: the durable counts
        // decide whether the turn actually finished.
        evidence: snapshot.evidence ?? null,
        baseline: follow.turnBaseline ?? null,
        noticeReason: follow.lastNoticeReason ?? null,
        noticeStatus: follow.lastNoticeStatus ?? null,
      }));
      return;
    }
    if (snapshot.kind === 'stopping') {
      settleFollow(task, followOutcome({
        lastLive: 'stopping',
        cause: snapshot.cause ?? follow.lastCause ?? state.cause ?? null,
      }));
      return;
    }

    follow.lastLive = snapshot.kind;
    if (snapshot.kind === 'retrying') {
      // The daemon scheduled another automatic attempt. The task stays live and
      // says so, with the attempt counters, instead of parking as `blocked` and
      // waiting for a retry an operator was never needed for.
      //
      // The daemon's own reason and deadline are recorded with it: without the
      // reason a retry that never produced an artifact reported an unnamed
      // cause, and without the deadline the stall rule could not tell a wait the
      // daemon announced from a silent turn (2026-11-09).
      const daemonRetryReason = firstText(snapshot.retry?.reason);
      const cause = snapshot.cause ?? state.cause ?? daemonRetryReason ?? 'unknown';
      follow.lastCause = cause;
      const daemonRetry = {
        ...(typeof snapshot.retry?.attempt === 'number' ? { attempt: snapshot.retry.attempt } : {}),
        ...(typeof snapshot.retry?.budget === 'number' ? { budget: snapshot.retry.budget } : {}),
        ...(firstText(snapshot.retryResumeAt) ? { resumeAt: firstText(snapshot.retryResumeAt) } : {}),
      };
      const label = snapshot.retry?.label ?? 'retrying';
      if (state.status !== 'retrying' || (state.cause ?? null) !== cause
        || JSON.stringify(state.daemonRetry ?? null) !== JSON.stringify(daemonRetry)
        || (state.daemonRetryReason ?? null) !== (daemonRetryReason ?? null)) {
        ctx.transition(task, 'retrying', {
          sessionId: state.sessionId ?? null,
          cause,
          daemonRetry,
          ...(daemonRetryReason ? { daemonRetryReason } : {}),
          retryLabel: label,
          stateSince: observedAt,
          ...(snapshot.retryAfterMs ? { retryAfterMs: snapshot.retryAfterMs } : {}),
        });
        return;
      }
      state.lastProgressAt = nowIso;
      ctx.persist();
      return;
    }
    if (snapshot.kind === 'blocked' || snapshot.kind === 'waiting') {
      const cause = snapshot.cause ?? state.cause ?? 'unknown';
      follow.lastCause = cause;
      if (state.status === snapshot.status && (state.cause ?? null) === cause) {
        // The same block, still in flight: no transition to report.
        state.lastProgressAt = nowIso;
        ctx.persist();
        return;
      }
      ctx.transition(task, snapshot.status, {
        sessionId: state.sessionId ?? null,
        cause,
        stateSince: observedAt,
        ...(snapshot.retryAfterMs ? { retryAfterMs: snapshot.retryAfterMs } : {}),
      });
      return;
    }
    if (snapshot.kind === 'resuming') {
      if (state.status !== 'resuming') {
        ctx.transition(task, 'resuming', {
          sessionId: state.sessionId ?? null,
          requestId: null,
          intervention: null,
          cause: null,
          // The attempt arrived, so the retry facts that described the wait no
          // longer describe anything: keeping them would report a live turn
          // with a stale cause and measure its silence from a spent deadline.
          daemonRetry: null,
          daemonRetryReason: null,
          stateSince: observedAt,
        });
      }
      state.lastProgressAt = nowIso;
      ctx.persist();
      return;
    }
    if (snapshot.kind === 'intervention') {
      const changed = state.status !== snapshot.status
        || (state.requestId ?? null) !== (snapshot.requestId ?? null);
      if (changed) {
        // The same whitelisted intervention payload the attached path forwards:
        // kind, request id, tool name, and questions. A tool input, an answer, or
        // a credential is never journaled.
        ctx.transition(task, snapshot.status, {
          sessionId: state.sessionId ?? null,
          requestId: snapshot.requestId,
          intervention: snapshot.intervention,
          kind: snapshot.status,
          stateSince: observedAt,
        });
      } else {
        state.lastProgressAt = nowIso;
        ctx.persist();
      }
      return;
    }

    // A live turn. The durable projection is the only progress evidence a
    // followed task can offer, so a readable live poll refreshes it. The task
    // stays `following` — the honest state for a turn with no worker — instead
    // of claiming a process that does not exist.
    if (state.status !== 'following') {
      ctx.transition(task, 'following', {
        kind: 'following',
        reason: 'turn_resumed_without_worker',
        sessionId: state.sessionId ?? null,
        requestId: null,
        intervention: null,
        cause: null,
        // The turn is live again, so the retry facts of the wait it left are
        // spent (§ above).
        daemonRetry: null,
        daemonRetryReason: null,
        stateSince: observedAt,
      });
    }
    state.lastProgressAt = nowIso;
    ctx.persist();
  };

  // A readable snapshot advances or idles the backoff. Any attention state,
  // daemon retry, or changed snapshot fingerprint is activity and restores the
  // base cadence; an unchanged live projection increments the idle poll count.
  const recordFollowActivity = (task, snapshot, { reset = false } = {}) => {
    const state = ctx.manifest.tasks[task.id];
    if (!state || !state.follow || state.follow.active !== true) return;
    const follow = state.follow;
    const fingerprint = followActivityFingerprint(snapshot);
    const previous = follow.activityFingerprint ?? null;
    const activeState = snapshot.kind !== 'live'
      || snapshot.retry?.pending === true
      || (snapshot.retry?.attempt != null && snapshot.retry?.budget != null && snapshot.retry.budgetLeft !== false);
    const changed = reset || previous == null || previous !== fingerprint || activeState;
    follow.activityFingerprint = fingerprint;
    if (changed) {
      follow.idlePolls = 0;
      follow.lastActivityAt = new Date().toISOString();
    } else {
      follow.idlePolls = (Number.isInteger(follow.idlePolls) ? follow.idlePolls : 0) + 1;
    }
  };

  const settleFollowLost = (task, verdict, detail) => {
    settleFollow(task, {
      status: 'follow_lost',
      cause: verdict.cause,
      resultSource: 'daemon_session',
      note: 'the durable session could not be read any more; the turn may still be running on the daemon',
      error: detail,
    });
    const state = ctx.manifest.tasks[task.id];
    if (state) state.follow = { ...state.follow, active: false, lostReason: verdict.cause };
  };

  // One owner for "this durable read failed".
  //
  // The distinction it makes is the whole 2026-11-09 defect: a session the
  // daemon states it does not know (`session_not_found`) is gone, while an
  // unreachable gateway or a timed-out probe is a daemon restart — the session
  // is still there and the same follow must survive it. So a transient failure
  // never ends a confirmed follow on its own: it is journalled once as a
  // non-actionable `follow_unreadable`, tolerated for the run's grace window,
  // and then the same poll resumes the same session id with no re-follow.
  //
  // Before the turn was confirmed in flight, a probe that never worked cannot
  // invent a follow, so the worker's own verdict stands exactly as before.
  const recordFollowReadFailure = (task, { error, errorCode = null }) => {
    const state = ctx.manifest.tasks[task.id];
    if (!state || !isFollowing(state)) return;
    const follow = state.follow;
    const nowMs = Date.now();
    const failures = (follow.unreadablePolls ?? 0) + 1;
    const firstFailureAtMs = parseIsoMillis(follow.firstFailureAt);
    const startedMs = firstFailureAtMs ?? nowMs;
    follow.unreadablePolls = failures;
    follow.firstFailureAt = follow.firstFailureAt ?? new Date(nowMs).toISOString();
    follow.lastError = String(error ?? 'session show failed').slice(0, 400);
    follow.lastErrorCode = errorCode ?? null;
    follow.lastPollAt = new Date(nowMs).toISOString();
    // An unreadable probe may be a daemon restart: return to the base cadence
    // so recovery (and the lost-session floor) is observed promptly.
    follow.idlePolls = 0;
    follow.activityFingerprint = null;
    const verdict = followReadFailure({
      failures,
      firstFailureAtMs: startedMs,
      nowMs,
      minPolls: follow.lostAfterPolls ?? ctx.followPolicyConfig.lostAfterPolls,
      graceMs: follow.unreadableGraceMs ?? ctx.followPolicyConfig.unreadableGraceMs,
      definitive: errorCode === SESSION_NOT_FOUND_CODE,
    });
    follow.unreadableForMs = verdict.waitedMs;
    if (follow.confirmed !== true && follow.handover !== true) {
      // The worker's own verdict is the honest answer while the follow has never
      // been readable, and the poll floor still bounds it.
      if (failures >= verdict.minPolls) settleWorkerVerdict(task, 'session_unreadable');
      else ctx.persist();
      return;
    }
    if (verdict.lost) {
      settleFollowLost(
        task,
        verdict,
        `${failures} consecutive session reads failed over ${Math.round((verdict.waitedMs ?? 0) / 1000)}s`
          + ` (grace ${Math.round(verdict.graceMs / 1000)}s): ${follow.lastError}`,
      );
      return;
    }
    if (follow.degradedAt == null) {
      // One record per outage, not one per poll: the coordinator learns that the
      // follow is degraded while the task is still alive, and the task stays
      // `following` because it is.
      follow.degradedAt = follow.firstFailureAt;
      ctx.notice(task, 'follow_unreadable', {
        sessionId: state.sessionId ?? null,
        reason: errorCode ?? 'session_unreadable',
        failures,
        graceMs: verdict.graceMs,
        toleratedUntil: new Date(startedMs + verdict.graceMs).toISOString(),
      });
    }
    ctx.persist();
  };

  // The failure a non-zero `session show` reported, in the CLI's own vocabulary.
  // A failed read still prints a JSON payload, so its `error_code` and message
  // outrank a bare exit status; stderr is the fallback because it is the only
  // diagnosis available when the CLI could not answer at all (`Error: Failed to
  // show session: …`, or a truncated write during a daemon restart).
  const failingProbe = (probe) => {
    const parsed = parseSessionShowOutput(probe.stdout);
    if (parsed.reported) return parsed;
    const stderr = String(probe.stderr ?? '')
      .split(/\r?\n/)
      .map((line) => line.trim())
      .filter(Boolean)
      .slice(-2)
      .join(' ');
    const status = probe.error ?? `session show exited ${probe.exitCode ?? 'unknown'}`;
    return {
      ok: false,
      payload: null,
      error: String(stderr ? `${status}: ${stderr}` : status).slice(0, 400),
      errorCode: null,
      reported: false,
    };
  };

  const pollFollow = async (task) => {
    const initial = ctx.manifest.tasks[task.id];
    if (!task || !initial || ctx.settled.has(task.id) || !isFollowing(initial)) return;
    if (ctx.followInFlight.has(task.id)) return;
    const deadlineMs = parseIsoMillis(initial.follow.deadlineAt);
    if (deadlineMs != null && Date.now() >= deadlineMs) {
      settleFollow(task, {
        status: 'timeout',
        cause: 'follow_deadline',
        resultSource: 'daemon_session',
        note: `the follow window of ${formatShortDuration(initial.follow.deadlineMs)} after the worker exited expired`,
        error: 'the daemon turn was still in flight when the follow window expired',
      });
      return;
    }
    const invocation = ctx.sessionShowInvocation(task, initial.sessionId);
    if (!invocation.command) {
      settleWorkerVerdict(task, 'follow_unsupported');
      return;
    }
    const probeTimeoutMs = initial.follow.probeTimeoutMs ?? ctx.followPolicyConfig.probeTimeoutMs;
    ctx.followInFlight.add(task.id);
    let readFailed = false;
    try {
      const probe = await ctx.runAuxiliaryCommand(invocation, task, probeTimeoutMs);
      const current = ctx.manifest.tasks[task.id];
      // A handover means this supervisor is exiting: the answer belongs to the next one.
      if (!current || !isFollowing(current) || ctx.handingOver) return;
      // A non-zero exit still carries a machine-readable payload: `session show
      // --json` prints its own `error_code` for every failure, and
      // `session_not_found` is the only one that proves the session is gone.
      // Reading it is what separates a deleted session from a daemon that is
      // restarting, and stderr is kept because "exited 1" is not a diagnosis.
      const parsed = probe.ok ? parseSessionShowOutput(probe.stdout) : failingProbe(probe);
      current.follow.lastPollAt = new Date().toISOString();
      if (!parsed.ok) {
        readFailed = true;
        recordFollowReadFailure(task, { error: parsed.error, errorCode: parsed.errorCode ?? null });
        return;
      }
      current.follow.unreadablePolls = 0;
      current.follow.firstFailureAt = null;
      current.follow.degradedAt = null;
      current.follow.unreadableForMs = null;
      current.follow.lastError = null;
      current.follow.lastErrorCode = null;
      current.follow.polls = (current.follow.polls ?? 0) + 1;
      const snapshot = interpretSessionSnapshot(parsed.payload);
      // The projection already carries the route: keep it on the task and
      // journal a route revision increase as its own actionable event, because
      // that is Sanad failing the session over on its own (2026-12-18). The
      // route and its revision baseline belong to one session id: a new session
      // starts a new baseline, never a failover from the previous session's route.
      const previousRoute = current.route ?? null;
      const snapshotSessionId = snapshot.route?.sessionId
        ?? firstText(parsed.payload?.session_id, parsed.payload?.id)
        ?? current.sessionId
        ?? null;
      const nextRoute = snapshot.route
        ? { ...snapshot.route, sessionId: snapshot.route.sessionId ?? snapshotSessionId }
        : null;
      if (nextRoute) {
        current.route = nextRoute;
        const sameSession = previousRoute != null
          && previousRoute.sessionId != null
          && previousRoute.sessionId === nextRoute.sessionId;
        const previousRevision = previousRoute?.revision;
        if (sameSession && Number.isInteger(previousRevision)
          && Number.isInteger(nextRoute.revision)
          && nextRoute.revision > previousRevision) {
          // The settle check must not report the same attempt's failover twice.
          const projected = routeChange(previousRoute, nextRoute);
          current.routeChange = {
            attempt: current.attempt ?? 1,
            routeKept: current.routeKept === true,
            at: new Date().toISOString(),
            fromRoute: projected?.fromRoute ?? routeEnd(previousRoute),
            toRoute: projected?.toRoute ?? routeEnd(nextRoute),
            changed: projected?.changed ?? [],
          };
          ctx.notice(task, 'route_changed', {
            sessionId: nextRoute.sessionId,
            attempt: current.attempt ?? 1,
            routeKept: current.routeKept === true,
            fromRoute: previousRoute,
            toRoute: nextRoute,
            route: nextRoute,
          });
        } else {
          ctx.persist();
        }
      } else if (previousRoute && previousRoute.sessionId !== snapshotSessionId) {
        current.route = null;
        ctx.persist();
      }
      current.follow.lastSnapshot = {
        kind: snapshot.kind,
        state: snapshot.state,
        requestId: snapshot.requestId,
        cause: snapshot.cause,
        updatedAt: snapshot.updatedAt,
      };
      // Record activity before applying the snapshot so the backoff fields are
      // already consistent when the transition (or settlement) is persisted.
      const confirming = current.follow.confirmed !== true;
      recordFollowActivity(task, snapshot, { reset: confirming });
      if (confirming) {
        // The first readable answer decides whether there is anything to follow
        // at all: a session that already reports no in-flight turn leaves the
        // worker verdict untouched.
        if (snapshot.kind === 'ended') {
          if (current.follow.handover === true) applyFollowSnapshot(task, snapshot);
          else settleWorkerVerdict(task, 'turn_not_in_flight');
          return;
        }
        confirmFollow(task, snapshot);
        return;
      }
      applyFollowSnapshot(task, snapshot);
    } catch (error) {
      // A handover means this supervisor is exiting: the answer belongs to the next one.
      if (ctx.handingOver) return;
      // A thrown probe (spawn failure, a rejected run) is the same fact as an
      // unreadable answer: the read did not happen, so it goes through the same
      // classification and can never end a follow on its own.
      readFailed = true;
      recordFollowReadFailure(task, { error: String(error?.message ?? error) });
    } finally {
      ctx.followInFlight.delete(task.id);
      // One-shot chain: the next probe is scheduled only after this one ends,
      // so a slow CLI can never stack probes. Settled or unconfirmed-terminal
      // follows are skipped inside the scheduler.
      scheduleFollowTimer(task, { unreadable: readFailed });
    }
  };

  // The first readable snapshot that still shows a live turn is what promotes
  // the task to `following`: a worker that exits after a turn genuinely ended is
  // still reported with its own verdict, and only a turn nothing has finished is
  // followed.
  const confirmFollow = (task, snapshot) => {
    const state = ctx.manifest.tasks[task.id];
    if (!state || !isFollowing(state)) return;
    state.follow.confirmed = true;
    state.follow.confirmedAt = new Date().toISOString();
    // The durable counts at the moment the follow starts are the baseline a final
    // reply has to beat: a reply that appears afterwards is this turn's own.
    state.follow.turnBaseline = snapshot.evidence ?? null;
    // A group that outlived the direct child is not a departed transport, and the
    // reason says so instead of claiming the worker left a turn in flight.
    const groupAlive = state.follow.workerExit?.groupAlive === true;
    state.follow.reason = groupAlive ? 'worker_exited_group_alive' : 'worker_exited_turn_in_flight';
    // A restored follow already carries the durable status: confirming it in
    // place avoids a bounce through `following` that wakes a watcher twice.
    if (state.follow.restored === true) {
      applyFollowSnapshot(task, snapshot);
      return;
    }
    ctx.transition(task, 'following', {
      pid: null,
      kind: 'following',
      reason: state.follow.reason,
      // The durable cause the probe just read, not the transport's own terminal
      // cause. A parked turn's `sanad run` exits with `cause: blocked` while the
      // daemon states the real reason, so naming the transport's value here made
      // one park carry two causes: the entry record and the mirror applied on the
      // next line disagreed for as long as it took to write two files, and a
      // reader between them saw a cause the mirror then replaced (2026-11-10,
      // merge queue). One parked turn, one cause, whichever record is read first.
      cause: snapshot.cause ?? state.workerCause ?? state.follow.workerExit?.cause ?? null,
      workerExit: state.follow.workerExit,
      follow: state.follow,
      lastProgressAt: state.follow.confirmedAt,
      requestId: null,
      intervention: null,
    });
    applyFollowSnapshot(task, snapshot);
  };

  // The turn is not observable at all, so the worker's own terminal verdict is
  // what the task is left with; nothing is invented from a session that could not
  // be read.
  const settleWorkerVerdict = (task, reason) => {
    const state = ctx.manifest.tasks[task.id];
    if (!state || ctx.settled.has(task.id)) return;
    const workerExit = state.follow?.workerExit ?? {};
    // The worker's own exit verdict is kept as-is when it is a real failure
    // status; `interrupted` is one of them, and it is never upgraded to
    // `completed` here.
    const status = ['failed', 'timeout', 'incomplete', 'interrupted'].includes(workerExit.status)
      ? workerExit.status
      : 'failed';
    settleFollow(task, {
      status,
      cause: state.workerCause ?? workerExit.cause ?? (status === 'timeout' ? 'timeout' : null),
      resultSource: 'worker_artifact',
      resultDigest: state.preFollowResult ?? null,
      followReason: reason,
      note: reason === 'session_unreadable'
        ? 'the daemon session could not be read, so the worker verdict stands'
        : 'the daemon session reported no in-flight turn, so the worker verdict stands',
      error: reason === 'session_unreadable'
        ? 'the daemon session could not be read after the worker exited'
        : null,
    });
  };

  // Schedule exactly one next probe with a one-shot timer and persist the
  // backoff state readers use (`idlePolls`, `nextPollAt`, `nextPollMs`,
  // `maxPollMs`). Only an active follow is scheduled; settlement clears the
  // timer and `nextPollAt`.
  const scheduleFollowTimer = (task, { unreadable = false } = {}) => {
    const state = ctx.manifest.tasks[task.id];
    if (!state || !isFollowing(state) || ctx.settled.has(task.id) || ctx.handingOver) return;
    const follow = state.follow;
    const pollMs = follow.pollMs ?? ctx.followPolicyConfig.pollMs;
    const maxPollMs = follow.maxPollMs ?? ctx.followPolicyConfig.maxPollMs ?? pollMs;
    const idlePolls = Number.isInteger(follow.idlePolls) ? follow.idlePolls : 0;
    const nextPollMs = nextFollowPollMs({ idlePolls, pollMs, maxPollMs, unreadable });
    follow.pollMs = pollMs;
    follow.maxPollMs = maxPollMs;
    follow.nextPollMs = nextPollMs;
    follow.nextPollAt = new Date(Date.now() + nextPollMs).toISOString();
    ctx.persist();
    stopFollowTimer(task.id);
    const timer = setTimeout(() => {
      ctx.followTimers.delete(task.id);
      pollFollow(task).catch((error) => {
        ctx.notice(task, 'follow_poll_error', { error: String(error?.message ?? error).slice(0, 400) });
      });
    }, nextPollMs);
    ctx.followTimers.set(task.id, timer);
  };

  // A worker exit that may leave a live turn behind: record the exit, archive the
  // early artifact, and probe the durable session before anything is journaled.
  const beginFollow = (task, exit, { probe = true, persist = true, handover = false } = {}) => {
    const state = ctx.manifest.tasks[task.id];
    if (!state) return;
    const since = new Date().toISOString();
    const deadlineMs = followDeadlineMsFor(task, ctx.followPolicyConfig.deadlineMs);
    const pollMs = followPollMsFor(task, ctx.followPolicyConfig.pollMs);
    const preFollow = readResultDigest(state.resultPath);
    const archived = archivePreFollowResult(state);
    if (preFollow && archived.length > 0) preFollow.path = archived[0];
    state.preFollowResult = preFollow;
    state.follow = {
      active: true,
      confirmed: false,
      reason: 'probing_turn',
      since,
      deadlineAt: new Date(Date.now() + deadlineMs).toISOString(),
      deadlineMs,
      pollMs,
      maxPollMs: ctx.followPolicyConfig.maxPollMs,
      idlePolls: 0,
      nextPollMs: pollMs,
      nextPollAt: null,
      activityFingerprint: null,
      lastActivityAt: null,
      lostAfterPolls: ctx.followPolicyConfig.lostAfterPolls,
      // The restart window the follow was started with. Persisted with the task
      // so a reader can tell what this follow actually tolerated, and so the
      // rule never depends on a default the handshake did not report.
      unreadableGraceMs: ctx.followPolicyConfig.unreadableGraceMs,
      probeTimeoutMs: ctx.followPolicyConfig.probeTimeoutMs,
      polls: 0,
      unreadablePolls: 0,
      // The first unreadable read of the current outage. The grace window is
      // measured from here, so a flapping daemon earns one window per outage and
      // a recovery clears it.
      firstFailureAt: null,
      degradedAt: null,
      unreadableForMs: null,
      lastErrorCode: null,
      lastPollAt: null,
      lastSnapshot: null,
      ...(handover ? { handover: true, lastLive: 'live' } : {}),
      lastCause: null,
      lastNoticeReason: null,
      lastNoticeStatus: null,
      archived,
      workerExit: {
        at: since,
        exitCode: exit.exitCode ?? null,
        signal: exit.signal ?? null,
        status: exit.status ?? null,
        cause: exit.cause ?? null,
        // A group that outlived the direct child: the transport exited, but a
        // member of its tree is still alive and may still own the session.
        groupAlive: Boolean(exit.groupSurvivors),
        ...(exit.groupSurvivors ? { groupSurvivors: exit.groupSurvivors } : {}),
      },
    };
    if (persist) ctx.persist();
    // The first probe is immediate: the turn may already be over, and making the
    // operator wait a whole interval for a fact already available helps nobody.
    // A handover persists the record without probing: this supervisor is exiting.
    if (!probe) return;
    pollFollow(task).catch((error) => {
      ctx.notice(task, 'follow_poll_error', { error: String(error?.message ?? error).slice(0, 400) });
    });
  };

  // Re-arm a follow a handover persisted: same record, same confirmed baseline.
  const resumeFollow = (task) => {
    const state = ctx.manifest.tasks[task.id];
    if (!state || !isFollowing(state) || ctx.settled.has(task.id)) return;
    state.follow.restored = true;
    pollFollow(task).catch((error) => ctx.notice(task, 'follow_poll_error', { error: String(error?.message ?? error).slice(0, 400) }));
  };

  const stopFollow = (id) => { stopFollowTimer(id); ctx.followInFlight.delete(id); };

  return { isFollowing, beginFollow, settleFollow, resumeFollow, stopFollow };
}
