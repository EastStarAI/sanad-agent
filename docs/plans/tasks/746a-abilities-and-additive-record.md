---
title: "746a: Abilities and the additive provider record (wire owner)"
parent_plan: docs/plans/746-models-and-providers.md
depends_on: "none (phase 1 BASE; may run beside 746g and 746g2)"
base_branch: plan/746-models-and-providers
merge_into: plan/746-models-and-providers
size: M
weight: 5
estimate_time: 4h
estimate_lines: 460
estimate_rationale: "M by one additive table and the provider wire extension holding ability names, places and input kinds as data; weight 5 by the two-way compatibility boundary and one Client-Agent contract gate, under 8 because input kinds stay data here and the resolver belongs to 746e."
---

# 746a — Abilities and the additive provider record

## Goal

An instance carries its per-ability state additively, chat included: a chat
opt-out lives in the new record (missing = on) while
`provider_instances.is_default` stays the only chat default. The task carries
every ability name, chat and dictation places, and input kinds as data — no
resolver, PDF or badge work. It owns the provider ability wire and one **real
Client↔Agent contract gate** shared with 746b and 746c, and rehearses the
upgrade and the downgrade.

## Locked decisions and scope

- Closed vocabulary in one file: abilities `chat`, `decisions`, `transcription`,
  `read_aloud`, `search`, `image_generation`, `video_generation`, `realtime`;
  places `inside_sanad`, `local`, `cloud`. No raw literals outside it. Input
  kinds are carried as data only; 746e owns the resolver and nothing here
  resolves kinds, sends PDF or renders a badge.
- Curated templates declare abilities and per-ability wire binding; decision
  models are known and classified out of the chat list with no execution path.
  Realtime is a name only: listed apart from chat as not ready, no execution.
- The curated provider list review (separate study) is an input: templates are
  updated after the owner chooses what stays; record the list as pending and do
  not wait for it.
- Additive table `provider_capability_settings(instance_id, ability, enabled,
  default_model, is_default)`; absent row means enabled. Chat opt-out is
  `enabled = 0` with no chat default flag; one default per non-chat ability.
- Turning off the present chat default requires an explicit replacement or
  leaves chat unassigned; pickers, pinned session routes, default selection and
  failover all skip a chat-off instance. A chat-off connection stays usable for
  its other abilities.
- Shipped definitions derive absent state; only user choices are persisted. No
  eager reconciliation writes, no CLI write surface, no `user_version` bump;
  the schema stays append-only.
- No page, no client editor, no default change, no resolver.

## Invariants

- Vocabulary is closed; an unknown ability is a typed refusal with no partial
  write.
- A credential is per instance, never per ability; UUID, template id and secret
  namespace never change.
- An absent ability means chat, enabled; chat default only comes from
  `provider_instances.is_default`.
- A command without an ability is served as chat and cannot clear newer state.
- An older Agent answers with no ability data and a newer Client disables
  writes it cannot make.

## Gates

### G0 — Discovery

- [x] Read `agent/lib/evolution/db/schema/provider_schema.dart`,
      `agent/lib/engine/adapters/provider_registry.dart`,
      `agent/lib/core/provider_runtime/provider_readiness_service.dart`,
      `agent/lib/core/provider_runtime/runtime_recovery_service.dart`, the
      session route pinning path and the provider gateway commands.

### G1 — Vocabulary and declarations

- [x] Ability and place vocabulary with validation helpers exists once,
      including `realtime` and places for chat and dictation; input kinds are
      carried as data.
- [x] Curated templates declare abilities and wire binding; chat templates keep
      today's behavior; the provider list is marked pending the separate review.
- [x] Decision-typed models are classified as decisions and excluded from the
      chat list; realtime is listed apart from chat as not ready; neither has an
      execution path.

### G2 — Storage and the chat switch

- [x] Additive table and its indexes live in the ordered schema module list;
      old rows need no backfill.
- [x] Chat-off is enforced in pickers, pinned session routes, default
      selection and failover; turning off the current default asks for a
      replacement or leaves chat unassigned, never a silent reroute.
- [x] A chat-off connection still serves its other abilities.
- [x] A newer Client hides or disables writes against an older Agent's answer.

### G3 — Wire contract

- [x] Provider commands and projections carry abilities and per-ability state
      additively; an absent ability is served as chat; an unknown ability is
      refused with no partial write.
- [x] An older Client's chat-only payload leaves newer state intact.
- [x] No CLI write command and no eager reconciliation write is added.

### G4 — Two-way rehearsal and shared gate

- [x] Upgrade on a real old database: an existing OpenCode Go UUID, key, model
      cache, chat default, pinned session and dictation/search settings
      survive.
- [x] Downgrade: an old Agent opens the same database, ignores the new table,
      keeps legacy chat and settings; its delete/edit followed by a re-upgrade
      leaves no orphan row and no stale default.
- [x] Rollback notes: an old Agent ignores the chat-off switch; later-phase
      rollback notes add their own effects as they ship; keep a pre-upgrade
      backup.
- [x] One real Client↔Agent contract test file is exported for 746b and 746c;
      it runs the real producer and consumer, not fixtures alone.

### G5 — Evidence and close

- [x] Focused tests cover every invariant and the rehearsal steps above.
- [x] `docs/technical/provider_protocol.md` and
      `docs/technical/agent_database_schema.md` updated.
- [ ] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

- Deferred to a later task: CLI setup readiness and `model_provider_resolver`
  still report a chat-off default as ready / "No default provider instance is
  set." instead of routing through `chatDefault()`; the CLI chat list itself
  now excludes non-chat (decision/embedding) entries.

## Success test scenario

1. Start from an old database holding an OpenCode Go instance with UUID, key,
   cache, chat default and one pinned session; run upgrade; all survive.
2. Switch chat off on that instance and enable transcription: chat pickers,
   the pinned route, default selection and failover skip it; transcription
   still uses it.
3. Turning off the current default without a replacement leaves chat unassigned
   and changes no other instance.
4. An old Client sends its chat-only provider payload: the response is
   unchanged and newer state is untouched.
5. An old Agent opens the same database, deletes or edits rows, and re-upgrade
   leaves no orphan row and no stale default.
6. An unknown ability is refused with no partial write; realtime and decisions
   are never offered for chat or execution.

## Definition of Done

- `fvm dart analyze` clean in `agent/`; focused tests green through
  `sanad-dev test`; schema guards and the database upgrade rehearsal pass.
- Graphify refreshed when the pinned tool is current.
- Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
