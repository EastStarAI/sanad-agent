---
name: sanad-setup
description: Set up, configure, and personalize Sanad Agent on a device. Use when the user asks to install or update Sanad, complete first-run setup, configure Sanad settings, write or repair user and memory records, prepare the agent's own browser profile and dedicated Google account, choose connectors or add an MCP server, configure hooks, install skills, or verify that newly configured tools are available.
---

<!-- TODO(sanad-setup): review this skill after issue 546 (connectors) merges; remove this line after reviewing the Connectors and MCP sections and the referenced docs. -->

# Sanad Setup

Owns installation and configuration for a person using Sanad on a device: first-run
setup, personalization, the agent's own browser identity, connectors and MCP
servers, skills, and verification that the new capability actually runs.

This skill ships with the Sanad product and assumes the Connectors surface and
its catalog are present in the installed release.

## Boundaries

- Ask before installing, updating, connecting, disabling, or removing anything.
- Use official Sanad sources only:
  - repository: `https://github.com/EastStarAI/sanad-agent`
  - releases: `https://github.com/EastStarAI/sanad-agent/releases/latest`
  - installers: `https://sanad.eaststarai.com/install.sh` and
    `https://sanad.eaststarai.com/install.ps1`
- Never request, repeat, log, reconstruct, or store any password, token, API
  key, or recovery code. The user types credentials, OTPs, and consent only in
  the real browser or the Client form. Secrets live only in the Agent vault.
- For an explicitly authorized agent-operated remote install only, accept the
  user's complete **Add device** command containing its short-lived, single-use
  creation token. Validate the official bootstrap, transmit the command without
  echoing, tracing, or persisting it in project artifacts, and never extract or
  reconstruct its token. Keep SSH transport arguments credential-free. Explain
  that this consent covers exposure of the creation command and the generated
  installer command's token arguments in chat/tool history; do not claim zero
  exposure. If the user does not accept that exposure, have them execute it
  directly or use interactive Portal sign-in. This exception never covers
  durable credentials.
- Never search an entire home directory or disk for a checkout. Inspect only the
  current directory, a path supplied by the user, and standard installed-command
  locations, and ask for the project path when it cannot be identified safely.
- Never overwrite, reset, clean, stash, commit, or discard a dirty repository
  unless the user explicitly authorizes that exact action.
- Credentials that must reach the Agent are collected with
  `system_secrets`: use `action: "request"` (or the Client's secret form) when
  the user has the value or typed it in the conversation; never through chat.
  If the value is already in a temporary file, use `action: "save"` with
  `value_file` only; the tool deletes that file when it is inside the system
  temporary folder. Never print a value.
- Never disable operating-system security controls and never overwrite Sanad
  Home, user workspaces, repositories, or unrelated local files.
- Read the release notes before describing current signing or platform support.
- Source development of a Sanad checkout is out of scope for this skill.

## Inspect the target first

Collect read-only evidence before proposing a change:

1. Identify the operating system and architecture.
2. Check whether `sanad` resolves on `PATH`; otherwise look at
   `${SANAD_HOME:-$HOME/.sanad}/bin/sanad`.
3. Query versions and health only through a resolved Sanad executable:
   `sanad --version` and `sanad doctor`. Do not fail because `sanad` is absent
   from `PATH`.
4. Note `SANAD_HOME` when set; otherwise the Agent Home is the service-owner
   Home for the resolved install.
5. `sanad-dev` belongs to source checkouts; a normal user install does not
   need it.

Summarize what exists, then propose the smallest next step.

## Install or update

- macOS / Linux:
  `curl -fsSL https://sanad.eaststarai.com/install.sh | bash -s -- --login`.
  For a system-wide Linux install, use the documented `sudo` form; the
  dedicated `sanad-agent` account owns the service Home, so pass its Home
  explicitly when one is needed instead of assuming `$HOME`.
- Windows (PowerShell):
  `& ([scriptblock]::Create((irm https://sanad.eaststarai.com/install.ps1))) -Login`.
- Update through the official installer, Client update, or release download;
  never `git reset` a user's install. Preserve `SANAD_HOME` and workspaces.
- After install or update, verify the resolved executable's version and the
  service state, then let the user complete Client sign-in and device pairing.

For an installation on a remote server or an enterprise/developer checkout,
stop here and point the user to the repository documentation rather than
improvising.

## Learn the user, then record durable facts

Before personalizing, ask only a few focused questions:

- What the user wants Sanad to do for them.
- Their work domain and the tools/services they use daily.
- Language, time zone, and communication preferences.
- Privacy preferences around accounts and browser use.

Use the `memory` tool for what should survive this conversation:

- `target="user"` for stable profile facts and already-known preferences.
- `target="memory"` for durable environment and project facts.

Write facts, not instructions, task progress, or logs. Keep entries compact;
never store passwords, tokens, secrets, or full message content in memory.

## Prepare the agent's browser identity

- Use a dedicated browser profile for the agent, never the user's personal
  profile. The bundled `agent-browser` skill owns profile mechanics and the
  Sanad profile path; prefer a visible browser whenever sign-in matters.
- Explain the privacy split: a separate profile keeps the user's cookies and
  browsing apart from the agent's work.
- Recommend a separate Google account owned by the user for the agent to use
  when a service signs in through Google. This keeps the user's personal email
  out of third-party accounts the agent creates, and lets the agent sign in to
  platforms the way a person would.
- The user creates, signs in to, and approves consent for that account in the
  browser. Never ask for its password or 2FA codes in chat and never persist
  them in files or memory.
- Approval of consent screens is a user action unless the user explicitly
  asks you to click a non-credential consent step.

## Connectors and MCP servers

Both are owned by the local daemon and both can be set up by the user or by
the agent. Present both paths and let the user decide.

**Connectors** are the curated directory shipped with Sanad:

- The user opens **Capabilities → Connectors** (or workspace settings for a
  workspace-scoped server), browses the directory grouped by outcome, and
  presses **Connect**; one consent returns to the running Client and lists
  the connector's real tools with per-tool switches.
- A custom-server section in the same tab reaches the typed manual form,
  import with preview, and one-server Advanced JSON.

**MCP servers** are the ordinary configuration behind every connector and
every custom server, including local stdio commands and remote HTTP/SSE
endpoints. The daemon owns persistence, OAuth, and tool discovery; the Agent
Home's `mcp_config.json` stores metadata and opaque secret references only.

- When a user asks for suggestions, understand the job first and recommend a
  small set that fits it. Read the live connector catalog when available
  (`list_connector_catalog`) instead of relying on memory; confirm the service
  exists before suggesting it. Never auto-install, auto-connect, or change
  permissions.
- For any suggestion, show both routes: the user connects it themselves from
  **Capabilities → Connectors**, or the user asks the agent to configure it.
- The agent's own executable capability is configuring MCP. When the user
  asks the agent to install a connector or a custom server, use the daemon's
  MCP path in [references/mcp-setup.md](references/mcp-setup.md). When the
  server needs OAuth, start the daemon flow and let the user approve it in
  the browser; never ask for a password.
- A stored secret is shown only as `configured`. Never print a secret value,
  a bearer token, or a secret-bearing argument back to the conversation.

## Hooks

Hooks are user-configured commands that run when a conversation starts,
resumes, or compacts (`SessionStart`), before a compaction (`PreCompact`,
whose output guides the summary model and never appears in the conversation),
when context use reaches a chosen whole percentage (`ContextThreshold`),
around tool calls (`PreToolUse` can only refuse a call before its
permission question; `PostToolUse`/`PostToolUseFailure` notes append to
that tool's own result), when a user message arrives (`UserPromptSubmit`),
when the Agent or a sub-agent finishes (`Stop`/`SubagentStop`, which can
continue the turn at most 3 times), when the Agent waits for the user
(`PermissionRequest`/`Notification`), and when a conversation ends
(`SessionEnd`). They run automatically without an approval card;
`SessionStart`, `ContextThreshold`, `UserPromptSubmit`, and
`Stop`/`SubagentStop` continuations add nonempty output as one collapsed
conversation entry.
There is no settings screen: edit `hooks.<Event>` in Agent Home's
`settings.json` or `workspaces/<workspace-id>/settings.json`.

- Before writing, show the exact command, event and matcher, level, and target
  file. Get a clear yes; an ordinary file approval does not replace this consent.

- Follow [references/hooks.md](references/hooks.md) for the file locations,
  matcher/timeout format, command contract, safe JSON merge, and verification.
- Hook files are outside the workspace, so `file_read`/`file_write`/`file_edit`
  go through the ordinary external-path approval card. Never bypass approval or
  lower permissions to edit them.
- Never read or write `<workspace>/.sanad/settings.json` for hooks; project
  hooks are ignored and dropped by migration. Never put secrets in settings.

## Install skills

- Commands: `sanad skills add <owner/repo | github-url | local-path>`,
  `sanad skills list --json`, `sanad skills update`, `sanad skills remove`.
- Scopes: user skills live under `$SANAD_HOME/skills`; workspace skills live
  under `<workspace>/.sanad/skills` and win on a same-name collision.
- Bundled product skills are reconciled into `$SANAD_HOME/skills` at Agent
  startup. A user edit makes that copy user-owned and it stops updating.
- Review a third-party skill's source before installing it: skills are
  instructions and may carry scripts. Ask first and never lower permissions
  to make a skill run.

## When a change takes effect

- **Next turn, no restart:** the skill catalog and the model-facing tool
  catalog are rebuilt per turn. A newly installed skill, a saved MCP server,
  or a tool-selection change is usable from the next turn on both the Agent
  and Client side; the daemon and session do not need a restart.
- **Same turn caveat:** a tool saved during the current turn is not in the
  catalog that turn already built, so discovery there will not list it. Finish
  the turn and verify on the next one. To stay in charge of the check, create
  a one-shot `schedule_task` a few seconds ahead with self-contained
  instructions, then end the turn; the scheduled turn is a fresh turn.
- **Startup only:** bundled product bundles reconcile when the Agent process
  starts. That is a source-development restart concern, not a normal user
  configuration step.
- **Hooks:** the next matching condition reads the settings files again; a
  saved hook needs no Agent restart, and an already-fired startup or resume hook
  does not repeat in the same conversation and process.
- Tool groups can withhold tools: if a known tool is missing, check the
  connector's own enable/tool switches and the workspace core group switches
  in **Capabilities → Tools**.

## Verify, then report

A configuration is not done until a real call succeeds:

1. Health: `sanad --version` and `sanad doctor`.
2. Skill: `sanad skills list --json` (or the Client Skills tab) shows the skill
   active and not shadowed.
3. MCP: `inspect_mcp_server` returns `success: true` and a non-empty tool list;
   the server document in `mcp_config.json` holds references only, never a raw
   key. On builds before the `sanad mcp list` fix (#553), do not trust that
   command's empty output; use the Client or daemon inspection.
4. End to end in a fresh turn: discover a deferred tool with `tool_search`,
   read its schema with `tool_describe`, and execute it with `tool_call`. A
   real typed result is the proof; a saved configuration alone is not.
5. If any secret appears in any output, log, or file that should not hold it,
   stop, have the user rotate it in the provider's dashboard, and clean the
   temporary artifact.

## Deep references

Do not copy repository documentation into this skill. Fetch the page that
matches the installed version (same release tag as `sanad --version`) from
`https://github.com/EastStarAI/sanad-agent`:

- `docs/technical/mcp_server_configuration.md` — connector catalog, tool
  selection precedence, secret ownership, form-first contract.
- `docs/agent_engine/capability_runtime.md` — deferred tool discovery,
  tool groups, user-secret tools.
- `docs/technical/tool_groups.md` — group storage and enforcement.
- `docs/technical/sanad_cli_architecture.md` — CLI and daemon boundary.
- `docs/product/settings_hub.md` — Capabilities page and Connectors tab.
- `docs/product/hooks.md` — hook format, levels, events and matchers,
  output, and limits.
- `docs/qa_maintenance/bundled_product_skills_qa.md` — bundled skill lifecycle.

Bundled procedural references:

- [references/mcp-setup.md](references/mcp-setup.md) — daemon MCP commands,
  secret handling, and known pitfalls.
- [references/hooks.md](references/hooks.md) — hook settings merge,
  approval path, command contract, testing, and removal.
- [references/playbooks/README.md](references/playbooks/README.md) — reusable
  platform walkthrough template.
- [references/playbooks/firecrawl.md](references/playbooks/firecrawl.md) —
  complete worked example: sign-up, key, MCP install, verification.
- [references/lessons.md](references/lessons.md) — growing field notes.
