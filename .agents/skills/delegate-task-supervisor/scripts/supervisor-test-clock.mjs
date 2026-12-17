// Clock seam for deterministic supervisor tests.
//
// Production reads Date.now(). A fixture that sets
// SANAD_SUPERVISOR_TEST_CLOCK_FILE to a file holding an epoch-millisecond value
// freezes the worker and read-only queue verdicts on that instant until the
// fixture advances it. A missing file or env keeps the production clock.
import { readFileSync } from 'node:fs';

export const TEST_CLOCK_ENV = 'SANAD_SUPERVISOR_TEST_CLOCK_FILE';

let lastGood = null;

export function testClockEnabled() {
  const value = process.env[TEST_CLOCK_ENV];
  return typeof value === 'string' && value.trim().length > 0;
}

export function clockNowMs() {
  if (!testClockEnabled()) return Date.now();
  try {
    const value = Number(readFileSync(process.env[TEST_CLOCK_ENV], 'utf8').trim());
    if (Number.isFinite(value)) {
      lastGood = value;
      return value;
    }
  } catch {
    // An atomic fixture update can race the read; fall back to the last value.
  }
  if (lastGood != null) return lastGood;
  throw new Error(`supervisor test clock is unreadable: ${process.env[TEST_CLOCK_ENV]}`);
}

export function clockNowIso() {
  return new Date(clockNowMs()).toISOString();
}
