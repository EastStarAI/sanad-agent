// Machine-local configuration for the one watch command.
//
// `watch` and `guard` used to be driven by a coordinator's private wrapper
// scripts: a caller loop around `watch --once --timeout-sec 60`, a reader that
// reprinted an event file, and separate commands for waiting tasks and finished
// landing jobs. This module is the single place that reads the replacement
// configuration, so both commands resolve the same run, cursor, external
// sources, running-card file, and command hooks. It only resolves and validates
// values; the watching itself stays in `supervisor-watch.mjs`.
//
// Explicit command-line options always win over the file: the file fills what
// the caller omitted, never the other way around.

import { existsSync, readFileSync } from 'node:fs';
import { isAbsolute, join, resolve } from 'node:path';

import { fail, processIsAlive } from './supervisor-core.mjs';
import { configRoot } from './supervisor-registry.mjs';

export const WATCH_CONFIG_VERSION = 'delegate-watch-config.v1';
export const DEFAULT_IDLE_MIN = 30;
const CONFIG_NAME = 'watch.json';
const OWNER_DIR = 'delegate-task-supervisor';
const HOOK_KEYS = ['health', 'after', 'work'];
const KNOWN_KEYS = new Set(['version', 'run', 'cursor', 'external', 'runningCards', 'idleMin', 'gatherSec', ...HOOK_KEYS]);
const MAX_GATHER_SEC = 3600;

export function watchConfigPath({ configDir = configRoot() } = {}) {
  return join(configDir, OWNER_DIR, CONFIG_NAME);
}

function ownerPath(name, configDir) {
  return join(configDir, OWNER_DIR, name);
}

// The per-user seat names the one live run. A seat whose process is gone is
// not a live run, so it is treated as absent instead of followed forever.
export function seatRunDir({ configDir = configRoot() } = {}) {
  const path = ownerPath('supervisor-seat.json', configDir);
  if (!existsSync(path)) return null;
  let seat;
  try {
    seat = JSON.parse(readFileSync(path, 'utf8'));
  } catch {
    return null;
  }
  if (typeof seat?.runDir !== 'string' || !seat.runDir.trim()) return null;
  if (Number.isInteger(seat.pid) && seat.pid > 0 && !processIsAlive(seat.pid)) return null;
  return resolve(seat.runDir);
}

function absolute(value, label) {
  if (typeof value !== 'string' || !value.trim()) throw new Error(`${label} must be a non-empty path`);
  if (!isAbsolute(value)) throw new Error(`${label} must be absolute: ${value}`);
  return resolve(value);
}

function pathList(value, label) {
  const entries = Array.isArray(value) ? value : [value];
  return entries.map((entry) => absolute(entry, label));
}

function commandList(value, label) {
  if (value == null) return [];
  const entries = Array.isArray(value) ? value : [value];
  return entries.map((entry) => {
    if (typeof entry !== 'string' || !entry.trim()) throw new Error(`${label} entries must be non-empty commands`);
    return entry.trim();
  });
}

function readConfigFile(path) {
  let value;
  try {
    value = JSON.parse(readFileSync(path, 'utf8'));
  } catch (error) {
    throw new Error(`cannot read watch config ${path}: ${error.message}`);
  }
  if (value?.version !== WATCH_CONFIG_VERSION) {
    throw new Error(`unsupported watch config at ${path}: expected version ${WATCH_CONFIG_VERSION}`);
  }
  for (const key of Object.keys(value)) {
    if (!KNOWN_KEYS.has(key)) throw new Error(`unknown watch config key "${key}" in ${path}`);
  }
  const config = { runs: [], external: [], runningCards: null, cursor: null, idleMin: null, gatherSec: null, hooks: {} };
  if (value.run != null) config.runs = pathList(value.run, 'watch config run');
  if (value.cursor != null) config.cursor = absolute(value.cursor, 'watch config cursor');
  if (value.external != null) config.external = commandList(value.external, 'watch config external');
  if (value.runningCards != null) config.runningCards = absolute(value.runningCards, 'watch config runningCards');
  if (value.idleMin != null) {
    const idle = Number(value.idleMin);
    if (!Number.isFinite(idle) || idle <= 0) throw new Error('watch config idleMin must be a positive number');
    config.idleMin = idle;
  }
  if (value.gatherSec != null) {
    // A JSON number from 0 to 3600 only: a string, boolean, or array is not a
    // duration, and the converted milliseconds stay a safe integer.
    const gather = value.gatherSec;
    if (typeof gather !== 'number' || !Number.isFinite(gather) || gather < 0 || gather > MAX_GATHER_SEC) {
      throw new Error(`watch config gatherSec must be a number from 0 to ${MAX_GATHER_SEC}`);
    }
    config.gatherSec = gather;
  }
  for (const key of HOOK_KEYS) {
    if (value[key] == null) continue;
    if (typeof value[key] !== 'string' || !value[key].trim()) throw new Error(`watch config ${key} must be a non-empty command`);
    config.hooks[key] = value[key].trim();
  }
  return config;
}

export function readWatchConfig({ configDir = configRoot() } = {}) {
  const path = watchConfigPath({ configDir });
  if (!existsSync(path)) return { loaded: false, path, runs: [], external: [], runningCards: null, cursor: null, idleMin: null, gatherSec: null, hooks: {} };
  return { loaded: true, path, ...readConfigFile(path) };
}

function idleMsFrom(value) {
  if (value == null) return DEFAULT_IDLE_MIN * 60_000;
  const idle = Number(value);
  if (!Number.isFinite(idle) || idle < 0) fail('--idle-min must be a non-negative number');
  return Math.round(idle * 60_000);
}

/**
 * Everything `watch` needs, from explicit options first, then the config file,
 * then the live seat. A missing run is an error only when no external source
 * could keep the watcher useful.
 */
export function loadWatchSettings({ configDir = configRoot(), options = {} } = {}) {
  let config;
  try {
    config = readWatchConfig({ configDir });
  } catch (error) {
    fail(error.message);
  }
  const explicitRuns = (options.runs ?? []).map((entry) => resolve(entry));
  const explicitExternal = options.externals ?? (options.external != null ? [options.external] : []);
  const external = explicitExternal.length ? [...explicitExternal] : [...config.external];
  let runDirs = explicitRuns.length ? explicitRuns : config.runs;
  if (!runDirs.length && config.loaded) {
    const seat = seatRunDir({ configDir });
    if (seat) runDirs = [seat];
  }
  if (!runDirs.length && !external.length) {
    fail('watch needs a run: pass --run, configure "run" in the watch config, or start the per-user supervisor seat');
  }
  const cursor = options.cursor
    ? resolve(options.cursor)
    : (config.cursor ?? (runDirs.length ? join(runDirs[0], 'coordinator.cursor') : null));
  return {
    loaded: config.loaded,
    configPath: config.path,
    runDirs,
    cursor,
    external,
    runningCards: options['running-cards']
      ? resolve(options['running-cards'])
      : (config.runningCards ?? (runDirs.length ? join(runDirs[0], 'running-cards.txt') : null)),
    idleMs: idleMsFrom(options['idle-min'] ?? config.idleMin),
    gatherMs: Math.round((config.gatherSec ?? 0) * 1000),
    hooks: { ...config.hooks },
  };
}

/** The guard's coordinator identity: the explicit cursor, or the configured one. */
export function guardCursor({ configDir = configRoot(), options = {} } = {}) {
  if (options.cursor) return resolve(options.cursor);
  let config;
  try {
    config = readWatchConfig({ configDir });
  } catch (error) {
    fail(error.message);
  }
  if (config.cursor) return config.cursor;
  const run = config.runs[0] ?? (config.loaded ? seatRunDir({ configDir }) : null);
  return run ? join(run, 'coordinator.cursor') : null;
}
