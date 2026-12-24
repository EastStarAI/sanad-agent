// Shared journal vocabulary for the supervisor scripts.
//
// Two readers consume the same `events.jsonl` journal: `watch-once.mjs` (one
// event, one run, read-only) and `supervisor.mjs watch` (many runs, durable
// cursor). They must agree on which records are worth waking an orchestrator,
// so the sets live here instead of being copied into both scripts.

// Version tag of the JSON entries `supervisor.mjs watch` prints. It lives here
// because the watch loop and the external event source both build entries.
export const WATCH_EVENT_VERSION = 'delegate-watch-event.v1';

// Terminal task states. A task in any of these never runs again unless it is
// explicitly continued as a new attempt.
//
// `follow_lost` is terminal on purpose: once the supervisor can no longer read
// the durable session it followed, nothing can report that turn's outcome, so a
// coordinator has to decide instead of waiting for a wake-up that cannot come.
export const TERMINAL_STATUSES = new Set([
  'completed',
  'failed',
  'timeout',
  'aborted',
  'interrupted',
  'cancelled',
  'incomplete',
  'needs_review',
  'follow_lost',
  'agy_unavailable',
  'opencode_unavailable',
]);

// Non-state notices that still need a human or coordinator decision: a stall
// means nothing is moving, `worker_lost` means the last runner vanished, and
// `retry_exhausted` means recovery was already attempted and failed.
// `progress_resumed`, `auto_retry`, and `retry_sent` are deliberately absent:
// recovery needs no intervention and a sent retry is the caller's own action.
export const ACTIONABLE_KINDS = new Set([
  'queued_stall',
  'progress_stall',
  // A task whose process outlived its supervisor is still running, but nothing
  // owns it any more: the coordinator must decide to wait for it or to stop it.
  'worker_orphaned',
  // The run's supervisor is gone while work is still non-terminal: no further
  // progress is possible without a new decision. Distinct from a stale progress
  // notice, which only says one task went quiet.
  'supervisor_dead',
  // The automatic recovery policy gave up; a coordinator must take over.
  'retry_exhausted',
  // The direct child exited while members of its process group are still alive:
  // the transport is gone but part of the tree is not, so nothing may describe
  // the turn as unattended until a coordinator decides to signal that group.
  'worker_group_alive',
  // Sanad moved a followed session to a different route by itself (for
  // example, a provider hit its usage limit). The coordinator has to know so
  // new sessions are not sent to the exhausted provider.
  'route_changed',
  // A daemon wait that has lasted long enough to matter: a provider usage
  // window can park a task for hours, and only a coordinator can cancel it and
  // continue on the fallback route. Short automatic retries never reach it.
  'provider_wait',
  // A task waiting for an earlier task will never start on its own: that task
  // ended without a READY report, so the coordinator must cancel, change, or
  // start the waiter deliberately.
  'start_after_unmet',
  // A machine-local card reminder reached its due time and was claimed once.
  'reminder_due',
]);

// Non-terminal states in which nothing is working and the task waits for the
// coordinator (`blocked`, `needs_input`, `needs_permission`).
export const STOPPED_STATUSES = new Set([
  'blocked',
  'needs_input',
  'needs_permission',
]);

// States an orchestrator must react to: terminal outcomes plus every stop that
// asks for input or permission. `running`, `resuming`, `retrying`, `following`,
// `queued`, `held`, `waiting`, and plain progress are not actionable.
//
// A followed task mirrors its durable state into these same statuses, so a
// question, a permission request, a block, or a failure reaches a coordinator
// whether the worker is still attached or already gone.
export const ACTIONABLE_STATUSES = new Set([
  ...TERMINAL_STATUSES,
  ...STOPPED_STATUSES,
]);

// `watch-once` keeps its wider legacy wake set (it also surfaces `waiting` and
// `resuming`, which are useful for a single blocked waiter but noisy in a
// coordinator stream). `following` is deliberately absent: following a live
// turn is transport progress, not a decision. Run-level notices are matched on
// `to` because that is where the supervisor journal repeats their kind.
export const WATCH_STATUSES = new Set([
  ...ACTIONABLE_STATUSES,
  'waiting',
  'retrying',
  'resuming',
  'queued_stall',
  'supervisor_dead',
  'retry_exhausted',
  'route_changed',
  'provider_wait',
  'start_after_unmet',
  'reminder_due',
]);

/**
 * The short failure cause of a `card_hook` event, or null when the hook
 * succeeded. A hook stays actionable when its report has a failed card line,
 * and also when it could not start, timed out, or exited non-zero without any
 * failed line: an unreachable tracker must show one line, never silence.
 */
export function cardHookFailureReason(event) {
  if (!event || event.kind !== 'card_hook') return null;
  if (Array.isArray(event.failed) && event.failed.length > 0) return 'failed';
  if (event.error) return `failed ${String(event.error)}`;
  if (event.timedOut === true) return 'failed timeout';
  if (Number.isInteger(event.exitCode) && event.exitCode !== 0) return `failed exit ${event.exitCode}`;
  return null;
}

/**
 * True when a journal record deserves an orchestrator wake-up.
 *
 * The record shape is the supervisor journal: `to` is the resulting state or
 * notice kind, and `kind` repeats the notice kind. Run-level records
 * (`run_completed`) are excluded because they are derived from task outcomes
 * the caller already received.
 */
export function isActionableEvent(event) {
  if (!event || typeof event !== 'object') return false;
  if (event.kind === 'run_completed') return false;
  // A card hook keeps success and unchanged lines quiet: only a failure is
  // worth a coordinator's attention.
  if (event.kind === 'card_hook') {
    return cardHookFailureReason(event) !== null || event.retryOutcome === 'succeeded';
  }
  if (event.kind && ACTIONABLE_KINDS.has(event.kind)) return true;
  return ACTIONABLE_STATUSES.has(event.to);
}

/**
 * True when a `watch-once` caller should receive this record by default.
 */
export function isWatchableEvent(event) {
  if (!event || typeof event !== 'object') return false;
  if (event.kind === 'run_completed') return true;
  if (WATCH_STATUSES.has(event.to)) return true;
  return false;
}
