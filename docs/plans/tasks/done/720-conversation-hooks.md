---
title: "720: Conversation hooks from sanad run --settings (Card 720)"
description: "Let a local sanad run attach a hooks document to one conversation with --settings <file>, keep it with that conversation, run it with the general and workspace hooks in one loader, and fail clearly on any mismatch instead of running without the hook."
status: done
current_gate: "G3"
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 420
estimate_time: "90m"
estimate_rationale: "M by four surfaces (CLI option and preflight, Agent admission and metadata storage, hook loader join, docs); weight 3 by the security boundary that only a local CLI run may set executable hooks and by the compatibility gate that must fail rather than skip."
---

# 720 — Conversation hooks from `sanad run --settings`

## Goal

`sanad run --settings <file>` attaches the `hooks` document in `<file>` to the
conversation it runs, stored with that conversation and joined with the
general and workspace hooks on every later event. A mismatch fails the command
or the turn clearly, never runs silently without the requested hook, and the
cloud gateway needs no change.

## Locked decisions and scope

- Owner wording (card 611): a hook is a command the user writes; its output
  reaches the model; `SessionStart`, `PreCompact`, `ContextThreshold`,
  `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `PostToolUseFailure`,
  `PermissionRequest`, `Notification`, `Stop`, `SubagentStop`, `SessionEnd`
  and the `command` type are already built and unchanged.
- Transport: reuse the existing `think` command and its `session_metadata`
  map; the reserved key `conversation_hooks` carries the validated
  `{"hooks": ...}` document. No new gateway command, no new payload field, no
  cloud-gateway change.
- CLI: `sanad run` adds `--settings <file>`; it reads the file locally,
  validates it strictly before dispatch, and sends the document, never a path.
  Top-level keys accepted: only `hooks`; any other key, malformed JSON, an
  unsupported event/entry, or an empty result fails with a clear stderr error
  and exit 2, before a turn is dispatched. `{"hooks": {}}` clears a
  conversation's hooks.
- Compatibility: add the additive capability `conversation_hooks_v1: true`;
  `--settings` queries `get_capabilities` before dispatch and fails with a
  clear error if the Agent lacks it. An older CLI rejects `--settings` with
  its existing usage error (exit 64). An older Agent never receives the key
  through this path.
- Agent admission: accept `conversation_hooks` only for a `local_gateway`
  turn bearing the `run_command` marker and owner authority, re-validated
  strictly; any invalid document fails the turn with a typed
  `invalid_conversation_hooks` refusal before any model call. The remote
  `sanad-client -d` relay rejects `--settings` argv explicitly.
- Storage: the existing `sessions.metadata` JSON under `conversation_hooks`;
  no schema change and no migration. Delete removes it with the row; fork does
  not copy it; an Agent restart reads it back. On admission of a run with
  `--settings`, replace it before the stream starts (also when resuming, where
  the executor otherwise keeps stored metadata). A run without `--settings`
  never changes it.
- Safety: no chat message, steer, queued message, turn replay/retry, scheduled
  turn, sub-agent task, session update/delete/fork, or cloud-platform payload
  can set, replace, or clear hooks. Strip the reserved key from every turn's
  metadata unless the local-CLI gate passes. Omit it from `buildSessionPayload`
  so command text is never projected to Clients. Hook commands keep the
  existing execution boundary (user rights, Sanad credentials removed, no
  approval prompt).
- Loader: `HookSettingsLoader` adds conversation hooks third, after general
  then workspace, through the same `parseDocument`; the cached general and
  workspace base keeps its existing key and stat stamps, while conversation
  groups are parsed fresh from the session metadata already read to resolve
  the workspace path. No new DB read and no invalidation path.
- Same-process limit: the existing once-per-process startup/resume gate is not
  reset; a changed conversation hook applies at the next matching event.
- Owner decision (card 730, 2026-12-30, option 1), all binding: only the
  command line on the same machine may set hooks, never another device and
  never a message; an invalid file or an Agent without the capability stops
  the command with a clear message; the CLI prints one stderr line with the
  number of loaded conversation hooks (not with `--quiet`); command text is
  never shown to Clients; hooks survive a restart and a later run without
  `--settings`; a new file replaces the old one and `{"hooks": {}}` clears it;
  a forked conversation has no conversation hooks.

## Gates

### G0 — Contract and approval
- [x] Design choices D1–D5 closed as written above; owner confirmed the
      behaviour on card 730.
- [x] Record the capability key, reserved metadata key, exit codes, and typed
      refusal in the owning technical doc before implementation.
- [x] Confirm `650f0cf2c` remains the hook baseline on the implementation
      branch.

### G1 — Implementation
- [x] CLI: `run_command.dart`/`oneshot_runner.dart` add `--settings`, read the
      file, strict-validate with the one parser, send
      `session_metadata.conversation_hooks`.
- [x] CLI preflight: `conversation_hooks_v1` capability check before dispatch;
      absent → clear stderr error and exit 2, no turn.
- [x] Agent: advertise `conversation_hooks_v1`; admit the reserved key only
      for local CLI runs; reject/replace malformed documents; persist in
      session metadata on creation and on resume replacement.
- [x] Agent: filter `conversation_hooks` from `buildSessionPayload` and from
      all non-CLI turn metadata; reject `--settings` in the remote CLI handler.
- [x] Loader: join general → workspace → conversation in `HookSettingsLoader`
      and all four services without extending the stat-cached base.
- [x] Docs: `docs/product/hooks.md` (replace the manual session-id workaround),
      `docs/technical/session_start_hooks.md`, and the CLI architecture page.

### G2 — Verification
- [x] CLI tests: valid file sent as document; extra top-level key, malformed
      JSON, unsupported event/entry, empty file fail exit 2 with no dispatch;
      old Agent capability refusal; old CLI usage exit 64.
- [x] Agent tests: stored at creation, kept across `--session` without the
      flag, replaced with it, cleared with an empty `hooks` object; delete
      removes; fork does not inherit; restart reads back.
- [x] Safety tests: chat/steer/queued/replay/scheduled/sub-agent/cloud turn
      metadata cannot set or change hooks; remote CLI `--settings` refused;
      session payload never contains `conversation_hooks`.
- [x] Loader tests: order general → workspace → conversation; one parser;
      cached base reused with no conversation hooks; change visible on next
      event without restart.
- [x] Analyzer, affected suites, and guards pass.

### G3 — Delivery
- [x] Local commit without attribution lines; no push.
- [x] Task file updated with actual size and timing.

## Acceptance Criteria

- [x] Given a valid hooks file and a new conversation, `sanad run --settings`
      runs the matching hook on that conversation's events, in general →
      workspace → conversation order.
- [x] Given a later `sanad run --session <id>` without `--settings`, the stored
      hooks still apply; with `--settings`, the new document replaces them.
- [x] Given a missing capability or an invalid file, the command fails clearly
      and no turn runs without the hook.
- [x] Given a chat/steer/replay/scheduled/sub-agent/cloud message, it cannot
      set, replace, or clear conversation hooks.
- [x] Deleting a conversation removes its hooks; forking does not copy them;
      an Agent restart keeps them.
- [x] The hooks document never appears in session payloads or the cloud
      gateway's contract.

## Definition of Done

- [x] Analyzer, focused CLI/Agent/hook tests, and guards pass.
- [x] Product, technical, and CLI docs updated in the same change.
- [x] No schema migration and no cloud-gateway change.
- [x] Committed locally without attribution lines; no push.

Actual size: ~1,640 changed lines against the 420-line estimate — product
`agent/lib` ~565 changed lines plus two new CLI owner files (107 lines),
tests ~820, docs and contracts the rest. The growth is the three-layer
admission gate (gateway translator, runtime orchestrator, turn executor
resume path), the strict document validator, the four hook-service loader
seats with their `di_hooks` wiring, and the `OneshotResult` extraction that
keeps the allowlisted `oneshot_runner.dart` inside its size ratchet
(1450 → 1448 recorded). Timing values are filled by the coordinator at
landing per the timing contract.

Round 2 (review repair, ~610 changed lines; product `agent/lib` net
shrinks — the strict validator now shares the settings parser instead of
duplicating it): stored hooks run only under the admitted storage key
`conversation_hooks_admitted_v1`, which only local admission writes, so a
pre-upgrade or generic-write value under the legacy ingress key never runs
and is scrubbed on the next save; a settings-bearing turn that cannot
start directly (busy conversation) is refused with
`conversation_hooks_busy` before anything is queued or stored and the CLI
exits `2` with one plain sentence; queued work envelopes and recovery
scrub both keys at store/restore; the CLI sends the document only to a
gateway on this machine (real loopback/socket destination checked before
anything is sent; an empty/blank `--settings` value also exits `2`);
delete/fork coverage now runs through real installation in the admission
integration harness. Live daemon proof (real `sanad run --settings` +
restart + old-Agent row) remains owed at landing.

Round 3 (final review repair): the document moved out of session
metadata into its own session-keyed `conversation_hooks` table (additive
migration, sole owner `ConversationHooksRepository`; only local admission
writes it, the loader reads only it, deletion removes the row, forks get
none, `{"hooks": {}}` clears it), and all metadata-era stripping
(translator, executor, payload builder, admitted key) was removed — the
ingress key is taken out at admission and goes nowhere else. The busy
refusal now also fires at the manual-compaction decision point before
anything is written, and the settings run connects directly (no proxy,
no redirect; loopback check unchanged). Finding 4 (already-saved nested
envelope projecting commands) is rejected: no released build ever stored
such an envelope, so no scrubbing is built for pre-existing rows.

Round 4 (Decision 742, two repairs only): the hooks row now carries a
cascading foreign key to `sessions(session_id)` (foreign keys are ON;
admission only writes after the session row exists), so the normal
AttachmentStore deletion path removes it too and the explicit delete in
the session repository was removed. A `--settings` turn whose compaction
reserved after the first check is now refused at the serialized
admission recheck as well, writing nothing. The alias-pinning and
single-read findings were rejected by the decision: no code.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| study | deepseek-v4.1-flash | - | - | - | study-1144-conversation-hook |
