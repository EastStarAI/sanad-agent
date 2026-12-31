---
title: "746d: Web search on the new base"
parent_plan: docs/plans/746-models-and-providers.md
depends_on: "746a, 746b, 746c (the new base; phase 4)"
base_branch: plan/746-models-and-providers
merge_into: plan/746-models-and-providers
size: M
weight: 5
estimate_time: 5h
estimate_lines: 520
estimate_rationale: "M by one search provider on the new model, a one-time safe key carry-over and dispatch-time authorization with fake-transport gates; weight 5 by the spend and secret-move boundaries, under 8 because the permission manager, policy, UI and settings stay untouched."
---

# 746d — Web search on the new base

## Goal

Until this task ships, search behaves exactly as today. Here search moves onto
the new model: search is an ability, search providers are real providers
(Serper as one connection; its present key stays where it is), a
paid search is authorized at dispatch bound to the resolved provider, and
DuckDuckGo stays free only. `web_fetch` is unchanged.

## Locked decisions and scope

- The owner's finding: today's search stands on a wrong basis — a loose
  preference and key (`web_search_provider`, `serper_api_key` in the Agent Home
  `.env`) rather than provider facts. 746b leaves that untouched; this task
  moves it.
- **Serper as one connection:** a curated declaration with the search ability
  and its wire binding, added or edited through the existing add-provider and
  editor paths; the credential lives in the secret owner as an instance
  credential. One connection, one credential, no per-ability key.
- **No automatic carry (decision, card 816):** the one-time copy of the old key
  into a connection was dropped. It needed durable phases, a retired state and a
  lock around the generic provider edits, and every one of three review rounds
  was rejected on those states. The old `.env` key stays where it is, is never
  copied, moved or deleted by the connection, and is used while no Serper
  connection supplies a key. A nonempty process override stays externally
  managed and wins.
- **DuckDuckGo free only:** keyless, no connection to add, no permission ask;
  chosen DuckDuckGo never falls through to Serper.
- **Authorization at dispatch:** one call-local route resolves first; the tool
  calls `ensureAuthorized` explicitly as the MCP wrapper in
  `agent/lib/capabilities/runtime/local_runtime_catalog.dart` (around line 309)
  does, with the nonsecret provider identity bound into both the approval key
  (`approvalKeyOverride`) and the replay arguments — an override alone does not
  bind `_useAnsweredAsk` — and shows provider and place through
  `permissionDisplayArguments`, never the key. Dispatch only that route; a
  selection change during the ask refuses or replans.
- Workspace deny wins, then a full-access policy or allow entry, then an
  owner-stamped turn with `allow_all_tools`; session and replayed decisions
  apply; the existing `web` class is kept; no policy, permission UI or new
  setting.
- `web_fetch` only GETs supplied URLs through `WebFetchService`: no key, no
  spend, outputs unchanged.
- Unanswered asks keep today's gated-tool behavior: headless one-shot records
  `needs_permission`; a scheduled turn gains no owner bypass and can wait or
  cancel; no new timeout or unattended policy; PreToolUse vetoes only;
  PermissionRequest and Notification hooks stay fire-and-forget; no subagent
  parity is claimed.
- No search provider beyond Serper and no custom search endpoint here.

## Invariants

- No paid request leaves before an allow; denial or cancel sends none.
- A key is never logged, and adding, failing to edit or deleting the connection
  never changes the old key.
- A free search never becomes a paid call inside the service.
- `web_fetch` behavior and outputs are byte-identical to today.

## Gates

### G0 — Discovery

- [x] Read `web_tools.dart`, `web_search_service.dart`, the MCP wrapper's
      `ensureAuthorized` call, `permission_manager.dart` (`_requiresApproval`,
      `_computeCallIdentity`, `_useAnsweredAsk`), the `web_search_provider`
      and `serper_api_key` config path, the secret owner and the
      headless/scheduled turn paths.

### G1 — Search provider and key order

- [x] Serper is a curated connection with the search ability and wire binding,
      added and edited through the existing paths; the page's search row offers
      DuckDuckGo free and that connection.
- [x] One resolver decides the key per search: process override, then the key
      of the Serper connection, then the old `.env` key; an old key alone works
      as before, counts again after the connection is removed, and never appears
      in logs or snapshots.

### G2 — Dispatch-time authorization

- [x] One call-local route resolves before the request; the approval key and
      replay arguments carry the nonsecret provider identity; the display names
      provider and place; a selection change during the ask refuses or replans.
- [x] DuckDuckGo is free only and never falls through to Serper; Serper with
      no key leaves DuckDuckGo effective; a configured Serper asks before
      spending; `web_fetch` unchanged.

### G3 — Unanswered asks and hooks

- [x] Headless one-shot records `needs_permission`; a scheduled turn gains no
      owner bypass and can wait or cancel. Proven by existing gated-tool tests:
      `agent/test/cli/run_command_test.dart` (`Non-Interactive Tool Permissions`
      — `leaves tool permission request pending under default restricted policy
      without auto-denying`), `agent/test/cli/run_delegation_test.dart`
      (`surfaces non-terminal needs_input and needs_permission events without
      terminating run`), and `agent/test/capabilities/permission_manager_test.dart`
      (`turn metadata cannot claim a bypass without owner authority`); a
      schedule dispatch emits no owner stamp.
- [x] PreToolUse can veto but not grant; PermissionRequest and Notification
      hooks stay fire-and-forget; an orphan ask may stay pending until cancel.
      Proven by `agent/test/capabilities/hooks/tool_hooks_test.dart` (`exit-2
      deny stops a tool that would ask, with no Post failure`, `"allow" does
      not skip the permission question`) and
      `agent/test/capabilities/hooks/turn_hooks_test.dart` (`PermissionRequest`
      output ignored, `Notification` by kind).
- [x] No subagent parity is claimed: `DelegateTaskTool` is not in the default
      toolsets; a child path is tested only if offered, with no inherited grant.
      `agent/lib/capabilities/registry/toolsets.dart` keeps it disabled.

### G4 — Fake-transport gates and close

- [x] Fake transport proves: no paid request before allow; denial, cancel and a
      provider change during the ask send none; a DuckDuckGo miss never spends;
      `web_fetch` unchanged; full access never prompts; workspace deny wins;
      session and replayed decisions apply; scheduled/headless no-answer
      fixtures; hook veto fixture. Covered by
      `agent/test/capabilities/web_search_dynamic_config_test.dart` (the fake
      transport counts requests per host; hooks and headless are the existing
      gated-tool tests named in G3); `web_fetch` is unchanged and covered by
      `agent/test/capabilities/web_fetch_service_test.dart`.
- [x] Key-order fixtures: connection set, cleared and deleted; old key alone;
      process override; a failed edit restores the connection key.
- [x] `docs/technical/web_search_runtime.md` and `docs/technical/provider_protocol.md`
      updated.
- [x] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Success test scenario

1. Upgraded Home with `serper_api_key` set: search works as before with no new
   connection; adding a Serper connection makes its key win, and deleting it
   makes the old key count again.
2. Fresh Home: DuckDuckGo is free, a call asks nothing and matches today's
   results; DuckDuckGo chosen with Serper configured sends no Serper request.
3. Search set to Serper: the call resolves the route, the existing request
   names provider and place, the fake transport sends nothing before allow, and
   denying sends nothing.
4. Allow for the session, then change the provider during a second ask: the
   call refuses or replans and never sends to the new provider.
5. Break an edit of the Serper connection: the edit fails visibly, the previous
   key is restored, and the old key is untouched.

## Definition of Done

- `fvm dart analyze` clean in `agent/`; focused tests green through
  `sanad-dev test`; guards green.
- No Client permission file, policy file, settings control or new UI surface.
- Graphify refreshed when the pinned tool is current.
- Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
