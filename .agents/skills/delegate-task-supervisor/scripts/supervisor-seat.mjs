//
// One live supervisor per user (Plan 142 D19). `start` keeps one small seat
// record under the user config directory it already uses for the workspace
// registry: a live pid refuses a second start with the pid and run directory,
// and a dead pid is stale state that the next start replaces. Run-scoped
// commands never consult the seat.
//

import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';

import { fail, processIsAlive, writeJsonAtomic } from './supervisor-core.mjs';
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
