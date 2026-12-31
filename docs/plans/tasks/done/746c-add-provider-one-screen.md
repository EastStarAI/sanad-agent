---
title: "746c: Add provider in three steps"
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

# 746c — Add provider in three steps

## Goal

From the page, **Add provider** opens a sheet (phone) or a small centered window
(desktop) with three steps: pick, connect, done. The owner approved the pictures
on 2026-12-31 (`approved-3-add-steps`, `approved-4-add-connect`,
`approved-5-add-failures` on the task card). They replace the earlier one-screen
design with ability switches; ability switches live on the Manage page.

1. **Pick:** search, ability filters, providers by account or key, local
   servers, and another OpenAI- or Anthropic-compatible address.
2. **Connect:** name, plus only what this provider needs: API key with show/hide
   and a "where do I find it" link; sign-in code with copy; server address with
   an optional key; or address, connection type and optional key.
3. **Done:** the provider's default chat model, then one row per executable task
   it serves with what is used now and a "Use" button.

## Locked decisions and scope

- Reuse the picker, connection form and instance editor
  (`client/lib/features/provider_setup/presentation/widgets/provider_setup_flow.dart`);
  no second add flow.
- Only abilities Sanad can execute get a "Use" row in step 3; a custom endpoint
  has no transcription row before its wire ships.
- Validation happens before saving; a failure across the existing draft and
  credential boundaries leaves no partial instance, no new default and no new
  secret — no cross-store atomicity is claimed.
- Adding never replaces an existing default: a task changes only when the user
  presses "Use". An empty task offered by the new provider takes it and its row
  shows it as in use.
- What the user typed stays after a failure: refused key, expired sign-in code
  (new code), or a model list that did not arrive (type the name or reload).
- The curated provider list review (separate study) is an input: the picker
  shows what the base declares; templates update after the owner chooses what
  stays, without waiting here.
- The ability wire contract and the shared real Client↔Agent gate belong to 746a.

## Invariants

- A command cannot enable an ability the template does not declare or Sanad
  cannot execute.
- Existing connections are edited in the same editor on the Manage
  page.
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

### G2 — The three steps

- [ ] Pick, connect and done match the approved pictures on phone and desktop.
- [ ] Every connection kind works: key, sign-in code, local server, other address.
- [ ] Every failure state in the approved picture keeps the input and recovers.

### G3 — What saving does

- [ ] Existing defaults and tasks keep their providers; each empty task the new
      provider serves takes it (test with an executable ability — e.g. a fresh
      Home with chat empty and the new provider set as chat — never cloud
      transcription).
- [ ] "Use" in step 3 changes that one task only, and it survives a restart.
- [ ] A failed save across draft/credential boundaries leaves no partial
      instance, default or secret.

### G4 — Evidence and close

- [ ] The shared real Client↔Agent contract gate from 746a runs green here,
      plus the older-Client payload case.
- [ ] Widget tests: picker filtering, "Use" rows only for executable abilities,
      unchanged defaults, each failure state, custom subset.
- [ ] en and ar screenshots of every step, compared with the approved pictures,
      attached before owner review.
- [ ] `docs/technical/provider_protocol.md` and the client interface doc updated.
- [ ] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Success test scenario

1. On a Home where chat is empty, add a provider with chat and transcription:
   chat takes it; transcription keeps its present source.
2. On a Home with a chat default, add another provider and press Done: no task
   changes. Add again and press "Use" on one row: only that task changes.
3. Restart: the choices remain.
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
