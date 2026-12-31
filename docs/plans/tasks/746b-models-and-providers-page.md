---
title: "746b: The Models and Providers page"
parent_plan: docs/plans/746-models-and-providers.md
depends_on: "746a"
base_branch: plan/746-models-and-providers
merge_into: plan/746-models-and-providers
size: M
weight: 5
estimate_time: 4h
estimate_lines: 560
estimate_rationale: "M by one settings page finished to the wireframes plus an Agent read projection and en/ar strings; weight 5 by the mixed-version rendering contract and the screenshot gate, under 8 because no editor, store or transport is introduced."
---

# 746b — The Models and Providers page

## Goal

Settings → Providers becomes **Models and Providers** with the selected-device
caption, **what Sanad uses for each task**, and **the providers** (Sanad first,
place badges, filter chips); Change/Choose works for chat and the installed
transcription model, and the search row shows today's provider and opens
today's Web Search controls with nothing moved.

## Locked decisions and scope

- Reuse the existing settings page and widgets
  (`client/lib/features/settings/presentation/widgets/settings_pages/providers_page.dart`);
  no second surface, no new editor, no write from the page.
- Task rows: chat, transcription, read-aloud, web search, image generation
  (video and realtime when they ship); a decisions row appears only when Sanad
  actually uses such a model; realtime is listed apart from chat and marked not
  ready. A row Sanad cannot execute says not ready, not merely not chosen.
- Sanad is not an instance: no credential, not removable; its transcription row
  opens a **Models** action into the existing install/select UI.
- Search is not re-based here: the row shows today's provider and opens
  today's Web Search controls where they sit, with nothing moved, cloned or
  projected. Search on the new model is 746d (phase 4).
- The owner's pictures show OpenCode Zen, an assignable decisions ability and a
  realtime ability, plus switches for cloud dictation, speech and images: phase
  1 marks them not ready and raises no new fact. The curated provider list is an
  input from its separate review; the page shows what the base declares.
- The ability wire contract and the shared real Client↔Agent gate belong to 746a.

## Invariants

- Opening the page changes no setting, default, credential or model.
- A task row lists only providers that declare and can execute that ability.
- An older Agent's answer renders a chat-only surface, never an empty catalog.
- Internal dictation is the default transcription until the user chooses
  otherwise.
- Unknown input kinds and an unknown place are never rendered as a claim.

## Behaviour table

The Agent read projection rides additively inside the existing
`provider.instances.list` result as `page`; an older Agent's answer is the same
result without `page` and renders the chat-only surface below. Opening the page
issues reads only. Rows are rendered in this order: chat, transcription,
read-aloud, web search, image generation, realtime, decisions (only when used).

| Task row | Chosen | Not chosen | Not executable | Older Agent (no `page`) | Agent offline | Still loading |
|---|---|---|---|---|---|---|
| Chat | Shows `<model> from <provider>` (or the provider name when no model is selected), place chip, **Change** button opens today's provider surface (`ProviderSetupFlow` instances list, or picker when none exist). | Shows *Not chosen yet* (no chat default, or the default's chat is off), no place chip, **Choose** button opens today's provider surface. | Never: chat is executable; an absent ability means chat enabled. | Row shown from the old instance list: default instance's provider and model (no place chip because place is unknown), **Change**/**Choose** opens today's provider flow. | Page shows offline notice with **Retry**; no rows or buttons are rendered. | Page shows loading indicator; no rows or buttons are rendered. |
| Transcription | Shows `<dictation model title> from Sanad`, *Inside Sanad* chip, **Change** button opens today's dictation model sheet. | Shows *Not chosen yet* (no installed selected model), **Choose** button opens today's dictation model sheet. | If the projection marks the row not ready, shows *Not ready* and no button. | Row is not rendered (chat-only surface). | Offline notice with **Retry**; no rows. | Loading indicator; no rows. |
| Read-aloud | Not rendered as chosen today: the row is always *Not ready* with no button because Sanad has no execution path. | Same: *Not ready*, no button (never *Not chosen yet*). | Shows *Not ready* (not *Not chosen yet*), no place chip, no button or switch. | Row is not rendered (chat-only surface). | Offline notice with **Retry**; no rows. | Loading indicator; no rows. |
| Web search | Shows `<DuckDuckGo> ready without a key` (or `<Serper> ready with a key` / `<Serper> needs a key`), *Cloud* chip, **Change** button navigates to today's Web Search controls on the Device Overview page where they sit (nothing moved, cloned or re-projected). | Not reachable today: today's provider is always ddg or serper; an unknown provider id renders *Not ready* with no button instead of a claim. | Unknown provider renders *Not ready* with no button. | Row is not rendered (chat-only surface). | Offline notice with **Retry**; no rows. | Loading indicator; no rows. |
| Image generation | Never chosen today: *Not ready*, no button. | Same: *Not ready*, no button (never *Not chosen yet*). | Shows *Not ready*, no place chip, no button or switch. | Row is not rendered (chat-only surface). | Offline notice with **Retry**; no rows. | Loading indicator; no rows. |
| Realtime | Never chosen today: *Not ready*, no button; listed apart from chat as its own row. | Same: *Not ready*, no button (never *Not chosen yet*). | Shows *Not ready*, listed apart from chat, no place chip, no button or switch. | Row is not rendered (chat-only surface). | Offline notice with **Retry**; no rows. | Loading indicator; no rows. |
| Decisions (only when used) | Rendered only when the Agent reports a decisions model in use: shows `<model> from <provider>` and place chip, no button or switch. | Row is not rendered when Sanad uses no decisions model. | Shown as *Not ready* with no button when the Agent reports the row as unexecutable; otherwise hidden. | Row is not rendered. | Offline notice with **Retry**; no rows. | Loading indicator; no rows. |

| Area | Older Agent / loading / offline | Shown / button |
|---|---|---|
| Selected-device caption | Rendered from the selected `DeviceConfig.name` in every state, including loading and offline: the localized `On device: {name}` caption. | No button. |
| Providers list | New Agent: built-in Sanad row first (`Inside Sanad` badge, installed-model count, *Transcription* chip, **Models** button opens today's dictation sheet), then stored instances in repository order with name, place badge (unknown place renders no badge), connection state (`Connected` for ready cloud, `On this device` for ready local, `Sign in required`, `Not connected`, else *Not ready*), ability chips, **Manage** button opening today's provider editor for that instance. Older Agent: old instances only, each with *Chat* chip, no place badge, **Manage**; no Sanad row, filter chips limited to *All* and *Chat*. Loading/offline: no rows. | **Add provider** button opens today's provider picker (even when instances exist); filter chips *All*, *Chat*, *Transcription*, *Speech*, *Search*, *Images* label and narrow the list by enabled declared ability; no chip writes anything. |

## Gates

### G0 — Discovery

- [x] Read `client/AGENTS.md`, the settings page and navigation, the l10n
      files, the existing Device Overview Web Search controls and their
      provider-name read path, the provider readiness service and the dictation
      install UI.

### G1 — Agent read projection

- [x] One projection answers tasks (current provider, place, model or not
      chosen), providers (place, state, abilities), the built-in Sanad row, the
      chat-off state, and the search row's today provider name (never a key);
      search itself stays on today's controls.

### G2 — Client page

- [x] Selected-device caption and both sections in the owner's order.
- [x] Change/Choose works for chat and the installed transcription model;
      the search row shows today's provider and opens today's Web Search
      controls unchanged; unexecutable rows say not ready.
- [x] Sanad's row opens the existing dictation model install/select UI through
      its Models action.
- [x] Provider rows show name, place badge, connection state, ability chips and
      a manage action opening the existing editor; filter chips label and
      narrow the list.
- [x] en and ar strings complete; RTL checked.

### G3 — Search row and not-ready abilities

- [x] The search row displays today's provider and opens today's Web Search
      controls (nothing moved, cloned or re-projected); a snapshot exposes no
      key.
- [x] Realtime is listed apart from chat and marked not ready; decisions appear
      only when used; neither offers an action or a switch.

### G4 — Evidence and close

- [x] The shared real Client↔Agent contract gate from 746a runs green here.
- [x] Widget tests: two sections, caption, empty task, not-ready rows, realtime
      apart from chat, decisions row only when used, place badges, older-Agent
      degradation, filter chips, search row with no key in snapshots.
- [x] en and ar screenshots of the finished page, with the staged deviations
      listed, attached before owner review.
- [x] `docs/technical/provider_protocol.md` and the client interface doc
      updated for the page.
- [ ] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Success test scenario

1. On an upgraded Home with one chat instance (default) and the internal
   dictation model installed, open Models and Providers: the caption names the
   selected device; chat shows its provider, transcription shows inside Sanad,
   search shows today's provider, realtime and unexecuted rows say not ready,
   and the provider list starts with Sanad.
2. Open Sanad's Models action: the existing dictation install/select UI opens.
3. Open the search row: today's Web Search controls open where they sit; no
   setting, key or default moves, and no snapshot carries the key.
4. Open the page against an older Agent's answer: chat-only surface, no empty
   catalog.

## Definition of Done

- `fvm flutter analyze` clean in `client/`, `fvm dart analyze` clean in
  `agent/`; focused tests green through `sanad-dev test`; size-ratchet guards
  green.
- Screenshots attached; no default, secret or model changed by the page.
- Graphify refreshed when the pinned tool is current.
- Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
