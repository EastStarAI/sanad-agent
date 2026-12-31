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
(Serper as one connection, its present key carried over once and safely), a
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
- **Key carried over once and safely:** read the existing `serper_api_key`
  where it lives today, store it through the secret owner, verify the stored
  credential before marking the carry complete; idempotent, no duplicate
  connection, no second copy, secret never in logs or snapshots. A failed carry
  leaves today's key path working so search never breaks; the original value
  stays readable so an old Agent and a downgrade keep working. A nonempty
  process environment override stays externally managed and is not copied
  silently.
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
- The carried key is stored once, verified, never logged, and never lost on
  failure.
- A free search never becomes a paid call inside the service.
- `web_fetch` behavior and outputs are byte-identical to today.

## Gates

### G0 — Discovery

- [ ] Read `web_tools.dart`, `web_search_service.dart`, the MCP wrapper's
      `ensureAuthorized` call, `permission_manager.dart` (`_requiresApproval`,
      `_computeCallIdentity`, `_useAnsweredAsk`), the `web_search_provider`
      and `serper_api_key` config path, the secret owner and the
      headless/scheduled turn paths.

### G1 — Search provider and key carry-over

- [ ] Serper is a curated connection with the search ability and wire binding,
      added and edited through the existing paths; the page's search row offers
      DuckDuckGo free and that connection.
- [ ] The existing key carries over once and safely: verify before marking
      complete, idempotent, no duplicate; failure keeps today's path working;
      old Agent and downgrade still read the original; no key in logs or
      snapshots.

### G2 — Dispatch-time authorization

- [ ] One call-local route resolves before the request; the approval key and
      replay arguments carry the nonsecret provider identity; the display names
      provider and place; a selection change during the ask refuses or replans.
- [ ] DuckDuckGo is free only and never falls through to Serper; Serper with
      no key leaves DuckDuckGo effective; a configured Serper asks before
      spending; `web_fetch` unchanged.

### G3 — Unanswered asks and hooks

- [ ] Headless one-shot records `needs_permission`; a scheduled turn gains no
      owner bypass and can wait or cancel.
- [ ] PreToolUse can veto but not grant; PermissionRequest and Notification
      hooks stay fire-and-forget; an orphan ask may stay pending until cancel.
- [ ] No subagent parity is claimed: `DelegateTaskTool` is not in the default
      toolsets; a child path is tested only if offered, with no inherited grant.

### G4 — Fake-transport gates and close

- [ ] Fake transport proves: no paid request before allow; denial, cancel and a
      provider change during the ask send none; a DuckDuckGo miss never spends;
      `web_fetch` unchanged; full access never prompts; workspace deny wins;
      session and replayed decisions apply; scheduled/headless no-answer
      fixtures; hook veto fixture.
- [ ] Carry-over fixtures: success stores once; failure keeps today's path and
      no key in any log or snapshot; rerun is idempotent.
- [ ] `docs/technical/web_search_runtime.md` and `docs/technical/provider_protocol.md`
      updated; the old path marked deprecated after carry.
- [ ] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Success test scenario

1. Upgraded Home with `serper_api_key` set: the key carries once into the
   Serper connection, verified, with no duplicate and no log exposure; the old
   Agent still starts and reads the original.
2. Fresh Home: DuckDuckGo is free, a call asks nothing and matches today's
   results; DuckDuckGo chosen with Serper configured sends no Serper request.
3. Search set to Serper: the call resolves the route, the existing request
   names provider and place, the fake transport sends nothing before allow, and
   denying sends nothing.
4. Allow for the session, then change the provider during a second ask: the
   call refuses or replans and never sends to the new provider.
5. Break the stored credential write: carry fails visibly, today's search keeps
   working, and nothing is lost.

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
