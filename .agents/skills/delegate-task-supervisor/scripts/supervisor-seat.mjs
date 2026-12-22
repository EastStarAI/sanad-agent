//
// One live supervisor per user (Plan 142 D19). `start` keeps one small seat
// record under the user config directory it already uses for the workspace
// registry: a live pid refuses a second start with the pid and run directory,
// and a dead pid is stale state that the next start replaces. Run-scoped
// commands never consult the seat.
//

import { existsSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

import { fail, parseIsoMillis, processIsAlive, processStartedAtMs, writeJsonAtomic } from './supervisor-core.mjs';
import { configRoot } from './supervisor-registry.mjs';

export function supervisorSeatPath() {
  return join(configRoot(), 'delegate-task-supervisor', 'supervisor-seat.json');
}

export function readSupervisorSeat() {
  const path = supervisorSeatPath();
  if (!existsSync(path)) return null;
  try {
    const seat = JSON.parse(readFileSync(path, 'utf8'));
    return seat && Number.isInteger(seat.pid) && seat.pid > 0 ? seat : null;
  } catch {
    // A corrupt record cannot name a live owner; treat it as stale.
    return null;
  }
}

export function assertSupervisorSeatFree() {
  const seat = readSupervisorSeat();
  if (seat && processIsAlive(seat.pid)) {
    fail(`another supervisor is running (pid ${seat.pid}, run directory ${seat.runDir ?? 'unknown'})`);
  }
}

export function recordSupervisorSeat(pid, runDir) {
  writeJsonAtomic(supervisorSeatPath(), {
    version: 'delegate-supervisor-seat.v1',
    pid,
    runDir,
    startedAt: new Date().toISOString(),
  });
}

// One take-over of one run at a time: two starts raced on the same handed-over run
// must not both spawn a worker. O_EXCL picks the winner; a dead owner is stale.
export function claimTakeOver(runDir) {
  const claimPath = join(runDir, 'take-over.claim');
  const claim = JSON.stringify({ pid: process.pid, runDir, startedAt: new Date(Date.now() - process.uptime() * 1000).toISOString() });
  try { writeFileSync(claimPath, claim, { flag: 'wx' }); } catch (error) {
    if (error.code !== 'EEXIST') throw error;
    const holder = (() => { try { return JSON.parse(readFileSync(claimPath, 'utf8')); } catch { return null; } })();
    if (holder && claimHeld(claimPath, holder)) fail(`another supervisor is taking over the run (pid ${holder.pid}, run directory ${holder.runDir ?? 'unknown'})`);
    writeFileSync(claimPath, claim);
  }
}

// A live pid holds the claim only when it is the process that wrote it: a pid
// the kernel reused after the owner died is stale, never a blocker.
function claimHeld(claimPath, holder) {
  if (!processIsAlive(holder.pid)) return false;
  const started = processStartedAtMs(holder.pid);
  const recorded = parseIsoMillis(holder.startedAt);
  if (started == null) return true;
  if (recorded != null) return Math.abs(started - recorded) <= 2000;
  try { return started <= statSync(claimPath).mtimeMs + 1000; } catch { return false; }
}
