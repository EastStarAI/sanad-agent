// Writes the settings one sandboxed Claude task starts with.
//
// Usage: claude-sandbox.mjs <policy.json> <effective settings> <claude arguments...>
//
// Run by the `claude` shim (see supervisor-claude.mjs) before the real CLI. It
// reads the relay's settings once, refuses them without the strict baseline
// below, and writes them with the task's additions to the supervisor's own file,
// the only one the CLI is started with. Any failure ends the launch.

import { readFileSync, writeFileSync } from 'node:fs';

const [policyPath, effectivePath, ...args] = process.argv.slice(2);
// A version or sign-in probe runs no session, so it needs no settings.
const PROBES = new Set(['--version', '-v', '--help', '-h', 'auth']);
const DENIED = ['git commit', 'git push', 'claude'];

try {
  const index = args.findIndex((arg) => arg === '--settings' || arg.startsWith('--settings='));
  if (index !== -1 || !PROBES.has(args[0])) {
    if (index === -1) throw new Error('no --settings argument');
    const source = args[index] === '--settings' ? args[index + 1] : args[index].slice('--settings='.length);
    const settings = JSON.parse(readFileSync(source, 'utf8'));
    const { sandbox, permissions } = settings;
    const denies = (command) => [':*', ' *', '*'].some((rest) => permissions?.deny?.includes(`Bash(${command}${rest})`));
    if (sandbox?.enabled !== true || sandbox.failIfUnavailable !== true
      || sandbox.allowUnsandboxedCommands !== false || !DENIED.every(denies)) {
      throw new Error(`${source} lacks the strict sandbox baseline`);
    }
    const { write, loopback } = JSON.parse(readFileSync(policyPath, 'utf8'));
    if (write.length) {
      const allowed = sandbox.filesystem?.allowWrite ?? [];
      sandbox.filesystem = { ...sandbox.filesystem, allowWrite: [...new Set([...allowed, ...write])] };
    }
    if (loopback) sandbox.network = { ...sandbox.network, allowLocalBinding: true };
    writeFileSync(effectivePath, JSON.stringify(settings, null, 2));
  }
} catch (error) {
  process.stderr.write(`supervisor: cannot apply the task sandbox to the claude settings: ${error.message}\n`);
  process.exitCode = 2;
}
