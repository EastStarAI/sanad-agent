// Adds one task's declared sandbox paths to the settings the relay wrote.
//
// Usage: claude-sandbox.mjs <policy.json> <claude arguments...>
//
// Run by the `claude` shim (see supervisor-claude.mjs) before the real CLI. It
// only adds: the permission denials, `allowUnsandboxedCommands`, and every other
// key stay as the relay wrote them, and settings without an enabled sandbox are
// left alone. Settings it cannot read or write end the launch.

import { readFileSync, writeFileSync } from 'node:fs';

const [policyPath, ...args] = process.argv.slice(2);
const index = args.indexOf('--settings');
const settingsPath = index === -1
  ? args.find((arg) => arg.startsWith('--settings='))?.slice('--settings='.length)
  : args[index + 1];

if (settingsPath) {
  try {
    const { write, loopback } = JSON.parse(readFileSync(policyPath, 'utf8'));
    const settings = JSON.parse(readFileSync(settingsPath, 'utf8'));
    const { sandbox } = settings;
    if (sandbox?.enabled === true) {
      if (write.length) {
        const allowed = sandbox.filesystem?.allowWrite ?? [];
        sandbox.filesystem = { ...sandbox.filesystem, allowWrite: [...new Set([...allowed, ...write])] };
      }
      if (loopback) sandbox.network = { ...sandbox.network, allowLocalBinding: true };
      writeFileSync(settingsPath, JSON.stringify(settings, null, 2));
    }
  } catch (error) {
    process.stderr.write(`supervisor: cannot apply the task sandbox to the claude settings: ${error.message}\n`);
    process.exitCode = 2;
  }
}
