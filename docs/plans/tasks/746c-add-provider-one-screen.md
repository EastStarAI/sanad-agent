---
title: "746c: Add provider in one screen"
parent_plan: docs/plans/746-models-and-providers.md
depends_on: "746a (contract and shared gate), 746b (page entry point)"
base_branch: plan/746-models-and-providers
merge_into: plan/746-models-and-providers
size: M
weight: 5
estimate_time: 4h
estimate_lines: 540
estimate_rationale: "M by extending the existing picker, connection form and instance commands with ability switches and previews; weight 5 by the assignment and validation rules a save must not break, under 8 because the flow, editor and secret path already exist."
---

# 746c — Add provider in one screen

## Goal

From the page, **Add provider** picks a template from one searchable list and
lands on one screen: one connection, status and model counts, then each
executable ability found with a switch that starts on and its preview (current
default / will become default / will not be used). Saving keeps every existing
default and assigns every empty task the new provider serves.

## Locked decisions and scope

- Reuse the picker, connection form and instance editor
  (`client/lib/features/provider_setup/presentation/widgets/provider_setup_flow.dart`);
  no second add flow.
- A switch appears only for an ability Sanad can execute; decisions, cloud
  dictation, speech and images have no switch in phase 1 and a custom endpoint
  has no batch-transcription switch before its wire ships.
- Validation happens before saving; a failure across the existing draft and
  credential boundaries leaves no partial instance, no new default and no new
  secret — no cross-store atomicity is claimed.
- Saving never replaces an existing default; an empty task offered by the new
  provider takes it; a switch left off is stored off. Turning chat off on the
  present default asks for a replacement first or leaves chat unassigned.
- The curated provider list review (separate study) is an input: the picker
  shows what the base declares; templates update after the owner chooses what
  stays, without waiting here.
- The ability wire contract and the shared real Client↔Agent gate belong to 746a.

## Invariants

- A command cannot enable an ability the template does not declare or Sanad
  cannot execute.
- Existing connections are edited in the same editor with the same switches and
  previews.
- No permission request and no paid call happens at add time.
- An older Client's create payload still creates the same chat instance.

## Gates

### G0 — Discovery

- [ ] Read the provider setup cubit/state, the instance create/update commands,
      `provider_catalog_service.dart` and the discovery result shape.

### G1 — Wire additions

- [ ] Template listing carries declared abilities and place; instance
      create/update accepts per-ability enabled state and returns it; an unknown
      or unexecutable ability is refused with no partial write.

### G2 — The one screen

- [ ] Picker: one searchable list with ability chips as filters; a template or
      custom opens the single connection screen.
- [ ] After a successful connection: account/connection status, model counts,
      and one switch per executable ability found, all on for a first add, each
      with its default preview.
- [ ] Save posts connection and choices once; errors keep the form and cause.

### G3 — What saving does

- [ ] Existing defaults and tasks keep their providers; each empty task the new
      provider serves takes it (test with an executable ability — e.g. a fresh
      Home with chat empty and the new provider set as chat — never cloud
      transcription).
- [ ] A switched-off ability stays off after restart; turning chat off on the
      present default requires a replacement first.
- [ ] A failed save across draft/credential boundaries leaves no partial
      instance, default or secret.

### G4 — Evidence and close

- [ ] The shared real Client↔Agent contract gate from 746a runs green here,
      plus the older-Client payload case.
- [ ] Widget tests: picker filtering, switches only for executable abilities,
      previews, save defaults, off persistence, validation failure, custom
      subset.
- [ ] en and ar screenshots of the finished add screen attached before owner
      review.
- [ ] `docs/technical/provider_protocol.md` and the client interface doc updated.
- [ ] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Success test scenario

1. On a Home where chat is empty (no chat provider yet), add a provider that
   exposes chat and transcription: both switches appear on with previews; save.
2. Chat takes the new provider; an existing chat default would have stayed
   untouched; no hidden switch appears for decisions, realtime or other
   unexecuted abilities.
3. Turn one ability off, save, restart: it stays off.
4. Break the credential step (empty key): the save refuses with a cause and no
   instance, default or secret is written.

## Definition of Done

- `fvm flutter analyze` clean in `client/`, `fvm dart analyze` clean in
  `agent/`; focused tests green through `sanad-dev test`; size-ratchet guards
  green.
- Screenshots attached; no existing default, secret or model changed.
- Graphify refreshed when the pinned tool is current.
- Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
