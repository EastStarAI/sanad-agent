---
title: "Plan 746: Models and Providers"
description: "One page for what Sanad uses for each task and which providers it can use: abilities, places, model input kinds, dispatch-time authorization, proven PDF routes, and the phased order after the owner's answers."
status: active
current_gate: "Plan revised after owner answers; phase 1 BASE starts at 746a, with 746g and 746g2 allowed beside it"
priority: high
depends_on: "Plan 29 template/instance runtime; Plan 30 readiness and failover; Plan 83 permission authority; local dictation runtime"
related_to: "docs/technical/provider_protocol.md; docs/technical/local_dictation.md; docs/technical/web_search_runtime.md; docs/technical/agent_database_schema.md; docs/technical/multimodal_tool_results_and_view_image.md"
---

# Plan 746 — Models and Providers

## Goal

The user opens one page, **Models and Providers**, sees what Sanad uses for each task and where each provider runs, adds a provider with one connection, and never meets a second editor. Every executable ability of a newly added provider starts on; the user turns off what they do not want, chat included; existing defaults never move and an empty task takes the new provider.

Order after the owner's answers: **1 Base** (746a, 746b, 746c); **2 Dictation**, local then cloud, first priority directly after the base (746g, 746g2, 746h, 746i; 746g and 746g2 may run beside the base); **3 Read aloud**; **4 Web search on the new base** (746d); **5 Images**; **6 PDF with input-kind display**, low priority (746e, 746f); **7 Video**; **8 Realtime multimodal**, lowest, with the voice-assistant feature. A paid ability the model itself calls is authorized at dispatch through the existing permission request; the user's own press on dictation or read-aloud never asks.

## Terms

- **Place** — where a model runs: *inside Sanad* (built in, no key), *local server* (on this device: Ollama, LM Studio, llama.cpp, custom) or *cloud*.
- **Ability** — what a model does for Sanad: chat, decisions, transcription, read-aloud, web search, image generation, video generation, realtime. One row of the first section or one chip on a provider; a switch exists only where Sanad can execute the ability.
- **Input kinds of a model** — what it accepts: images, PDF, audio, video. A property of the model itself, never implied by the provider and never implying an output ability (image input is not image generation).
- A **provider** is one connection (instance UUID, one credential); a **template** is a curated kind; **custom** is a user-defined OpenAI-compatible endpoint.

## The page and adding a provider

Settings → Providers (`client/lib/features/settings/presentation/widgets/settings_pages/providers_page.dart`) becomes **Models and Providers**, in en and ar, with two sections and the selected-device caption:

1. **What Sanad uses for each task** — rows for chat, transcription, read-aloud, web search, image generation (video and realtime when they ship); a decisions row appears only when Sanad actually uses such a model; realtime is listed apart from chat and marked not ready. Change/Choose works for the shipped tasks: chat provider and model, the installed transcription model. A row Sanad cannot execute says not ready.
2. **Providers** — filter chips and rows with name, place badge, connection state, ability chips and a manage action opening the existing editor. Add provider sits above the list.

The search row shows today's provider and opens today's Web Search controls, which stay where they are until 746d; nothing moves in 746b. Sanad is the first provider row: place *inside Sanad*, always present, not removable, no credential; its transcription row opens a **Models** action into the existing install/select UI; its read-aloud row appears when read aloud ships.

The approved pictures show OpenCode Zen, an assignable decisions ability, and switches for cloud dictation, speech and images: phase 1 marks them not ready instead of showing switches. OpenCode Zen is a small task after the base (note only).

Add provider reuses the current picker and form (`client/lib/features/provider_setup/presentation/widgets/provider_setup_flow.dart`) as one screen: pick from one searchable list filtered by ability, enter one connection, see account/connection status and model counts, then see each executable ability found with a switch and its preview (current default / will become default / will not be used). Validation happens before saving; a failure across the existing draft and credential boundaries leaves no partial instance and no new default. Saving keeps every existing default and assigns every empty task the new provider serves; an ability with no shipped execution path has no switch.

**Input pending:** the curated provider list is under a separate review (existing templates with old or wrong addresses, and additions); 746a and 746c apply its result after the owner chooses what stays. It is an input, not a wait: both tasks proceed and mark the list pending.

## Decisions

| # | Decision | Reason |
|---|---|---|
| D1 | One page, two sections, Sanad as a provider; reuse the existing editor and settings surfaces | One place answers both "what does Sanad use" and "what is connected". |
| D2 | One connection; found executable abilities start on; the user turns off; existing defaults untouched; an empty task takes the new provider | The connection is the setup, not the ability. |
| D3 | Abilities on means allowed, not spent: a model-initiated paid call goes through the existing tool permission request, authorized at dispatch against the resolved provider; full access never asks, default asks with the existing choices. Dictation and read-aloud start from the user's press and never ask | A key or an on switch is not consent to spend. |
| D4 | No new permission system and no new settings | `PermissionManager` and workspace policy already own approval and its choices. |
| D5 | Abilities and input kinds come from a curated declaration plus the account list; never from a model name; no generation or entitlement probe at setup | Names lie, and a probe costs money and proves one request only. |
| D6 | A new model on a wire Sanad already speaks may appear by itself; a new wire needs a Sanad release and a template | Connections are code; models are data. |
| D7 | Chat has the same off switch as every ability: the opt-out lives in the additive record (missing = on); `provider_instances.is_default` stays the only chat default. Turning off the current default asks for a replacement first or leaves chat unassigned; pickers, pinned session routes, default selection and failover honor the off switch | An ability that cannot be switched off is not the same ability as the others, and silent rerouting is worse than an unassigned task. |
| D8 | Decision models: the base knows and separates them from chat; no execution path. A decisions page row appears only when Sanad uses one; OpenCode Zen is a small task after the base (note only) | Decision models cannot serve chat; the base must hold the distinction before a use exists. |
| D9 | A configured model is not proof the account may use it; a failed call is an ordinary sanitized error that changes no ability, no default and no setting | A list proves visibility, not quota. |
| D10 | Custom OpenAI-compatible offers chat and optional batch transcription only, and the batch option is not selectable before its wire ships | Those two share one base URL and one credential. |
| D11 | Search behaves exactly as today until 746d; then search providers are real providers of the new model (Serper as one connection, its present key carried over once and safely), DuckDuckGo stays free only and never falls through to Serper | Today's search stands on a wrong basis; it moves to the new base, not to a projection. |
| D12 | A PDF is sent only on routes proven with the agreed accounts (OpenCode Go and OpenAI API) where model, wire and destination prove support; everywhere else today's file-link disclosure stays and nothing is uploaded | Only proven routes pass the scanned-code gate; an unproven part fails or drops the file. |
| D13 | Additive data model; an absent ability means chat, enabled; old rows, old Clients and old Agents keep working | Nothing old may be invalidated by a new ability. |
| D14 | Failover stays chat only, honors the chat off switch, and stays in the same cost class; no side-effecting ability is retried or failed over; an unknown outcome stays unknown | A retried paid make-once request is a duplicate charge. |
| D15 | Cloud audio and speech never start without a press, never silently switch to another provider or to local, and show provider and place before the press | The user must know where their voice or text goes. |
| D16 | Image generation on the ChatGPT sign-in provider is its own binding on the Codex base beside the chat adapter — never the hosted image tool inside a chat request — and is the first phase-5 case with the same ability, task default and permission request; its exact request and response are unproven until one small live image | It needs no new key, and a chat model must neither gate generating an image nor turn the result into text. |
| D17 | 746a owns a two-way rehearsal: upgrade keeps the existing Go UUID/key/cache, chat default, pinned sessions and dictation/search settings; downgrade lets an old Agent open the same DB (append-only schema) and a new Client hide unsupported writes. Rollback notes name the later-phase effects as they ship | A one-way migration promise is not evidence that a user can go back. |
| D18 | Realtime (live speech or multimodal conversation) is an ability name only: listed apart from chat and marked not ready, no execution, no task file until the voice-assistant feature | The vocabulary must name what Sanad will use without promising it now. |

## Data model (additive)

- `provider_instances` (`agent/lib/evolution/db/schema/provider_schema.dart`) is unchanged: same UUID, template id, credential namespace, protocol, base URL, model cache key, `is_default` (the sole chat default, still the single row of the partial unique index) and `allow_auto_failover`.
- New table `provider_capability_settings(instance_id, ability, enabled, default_model, is_default)`: one default per non-chat ability (partial unique index), cascade on instance delete. A missing row means enabled, so a chat opt-out is one row with `enabled = 0` and no chat default flag.
- Shipped definitions derive absent state; only the user's choices are persisted — no eager reconciliation writes, no CLI write surface, no schema `user_version` bump. Credential is per instance, never per ability. Search and read-aloud may have no model list; "no models" is valid.
- Older Clients: a provider command without an ability is served as chat and cannot erase newer state; an unknown ability is a typed refusal with no partial write. An older Agent answers with no ability data: the Client shows a chat-only surface and disables writes it cannot make.
- A saved chat-off connection stays usable for its other abilities, and an old Agent's delete/edit followed by a re-upgrade leaves no orphan row and no stale default.

## Where ability facts come from

A **curated declaration** in Sanad per template names the abilities, the wire binding, and — where the catalog declares it — the per-model wire (`agent/lib/core/provider_runtime/provider_model_wire.dart`). 746a carries every ability name (realtime included), chat and dictation places, and input kinds as data; it owns no resolver, PDF or badge work. The **account list** after the connection adds what that account exposes: the template's catalog JSON (`type` and `modalities.input`, as the OpenCode Go catalog already carries), the provider's `/models`, and the existing models.dev cache for input kinds.

**Nothing else.** Never a model name, never a setup generation or probe. A model missing from every source keeps the conservative default: chat, and no declared input kind, so the existing image and PDF disclosure rules apply. Input kinds keep today's precedence (`agent/lib/core/provider_runtime/route_capability_resolver.dart`), preserved by 746e, which owns the resolver. An ability is offered only where Sanad ships an execution path and the declaration names it.

## What "OpenAI-compatible" covers and what it does not

- **Covers:** chat on the `chat_completions`/`responses` shapes (or the Anthropic-compatible shape chosen in the custom form), streaming and tool calls, image input, and — only once its wire ships in phase 2 — batch transcription over multipart `/v1/audio/transcriptions`.
- **Does not cover:** search, image or video generation, speech, realtime, decisions, or streaming transcription. A custom `/models` returns ids only, so input kinds and PDF stay unknown and the current disclosure path stays.

## Permission and data-leaving rules

- **How a tool gets its class today.** Every tool declares its own `LocalToolSpec.approval` map (`agent/lib/capabilities/models/local_tool_spec.dart`): `mode`, `sensitive`, and optional `permission_class` (defaults to the tool's `category`) and `scope`. `PermissionManager.ensureAuthorized` asks only when `_requiresApproval` is true — `sensitive: true` or `mode` `ask`/`always` (`agent/lib/capabilities/permissions/permission_manager.dart:470`). Workspace deny wins, then a `fullAccess` policy or an allow entry returns without asking; an owner-stamped turn or an explicit `--allow-all-tools` run skips; otherwise the existing request carries the approval key, the visible input and the existing allow/deny and once/session/workspace choices, checkpointed and resumable.
- **How a paid ability plugs in.** A sensitive spec alone does nothing: `web_tools.dart` calls its service directly. The tool resolves one call-local route (the provider that will serve this call), calls `ensureAuthorized` explicitly as the MCP wrapper in `local_runtime_catalog.dart` does, with a nonsecret provider identity bound into both the grant key and the replay arguments, and dispatches only that route. If the selection changes during the ask, the call is refused or replanned, never sent to the new route under the old answer. The request shows provider and place, never a key; the existing `web` class is kept and no policy or permission UI is added. `web_fetch` only GETs supplied URLs, with no key and no spend. Until 746d ships, search behaves exactly as it does today.
- **Unanswered asks** keep the existing gated-tool behavior: a headless one-shot records `needs_permission`; a scheduled turn gains no owner bypass from being scheduled and can wait for an answer or cancellation; `PlatformRuntimeBridge` has no ordinary ask timeout; an orphan ask may stay pending until cancellation. PreToolUse can veto but not grant; PermissionRequest and Notification hooks are fire-and-forget. No subagent parity is claimed: the legacy `DelegateTaskTool` is not in the default toolsets, and a supported child path is tested only if it is offered.
- **Dictation and read-aloud** are not model tools: they begin at the user's press, show provider and place, and never ask.
- **Leaving the device.** The request or the press names provider and place before a file, prompt or audio leaves; PDF and image parts travel only on proven routes (D12); audio, transcript and file content never enter logs; no retry, failover or fallback after a paid or partially dispatched request.

## Phases

| Phase | Order and tasks | Representative cases | Owner keys | Closing criteria |
|---|---|---|---|---|
| 1. Base | **746a** contract (ability names with realtime, chat and dictation places, input kinds as data, chat off switch, decisions separated, additive record, two-way rehearsal, shared Client↔Agent gate) → **746b** page → **746c** add provider. 746g and 746g2 may run beside this phase; serialize shared picker, strings and protocol edits | OpenCode Go account (chat, decision listing, pinned session); built-in Sanad dictation with no key; contract and rehearsal cases for old rows, old Client and old Agent | OpenCode Go (existing); no new key | The page shows tasks, providers, place and the selected device; Change/Choose works for chat and installed transcription; search row shows today's provider and opens today's controls with nothing moved; realtime and decisions listed apart from chat and not ready; adding a provider saves one connection and applies D2, D3 and D7; chat off asks for a replacement first and is enforced in pickers, pinned routes, default selection and failover; old conversations, settings and keys survive; upgrade and downgrade rehearsals pass; Zen and the provider-list review are marked inputs/notes |
| 2. Dictation (local and cloud, first priority) | **746g** microphone at press → **746g2** silence trimming and live segments (Silero VAD of pinned whisper.cpp, pause flush, 24 s groups, cost guard, capability-gated fallback — Issue 420); both may run beside the base. After base, 746g and 746g2: **746h** cloud batch source (one Groq slice) → **746i** Deepgram streaming only | internal Whisper cold; Groq batch; Deepgram Nova-3 streaming `ar-EG` | Groq and Deepgram | c76 acceptance holds for local and cloud: first word after the press is in the text with a cold model; a two-minute take on a non-streaming model yields text while speaking with silence trimmed to about one second at a boundary; no lost or repeated word in Arabic and English; before/after measurements on Mac Metal and the N1 CPU reference; no audio leaves to cloud without a press; a failure shows its cause and never rewrites the chosen source or falls back; refused microphone, missing/busy model, load failure and overflow at every queue show a cause and drop nothing silently; no audio or text in logs |
| 3. Read aloud (note) | Local `sherpa_onnx` speech after its license decision, and cloud speech binding | a licensed packaged offline Arabic and English voice; a cloud voice with a declared language | ElevenLabs (only if cloud speech ships) | provider, voice and language named; a press reads a full Arabic and English text; local works with no network; stop stops at once; a refused key shows the cause with no alternative provider |
| 4. Web search on the new base | **746d**: search providers are real providers of the model (Serper as one connection, its present key carried over once and safely); paid request authorized at dispatch; DuckDuckGo free only | keyless DuckDuckGo; Serper connection from existing key; paid call with permission | Serper key already held (none new) | today's behavior until this ships; then adding a search provider uses the same model and page row; the existing key moves once and safely with no loss; a paid request asks first and overriding or selection change sends nothing; DuckDuckGo chosen sends no paid call |
| 5. Images (note) | Image ability: ChatGPT sign-in binding first (no new key), then OpenAI API images; durable original, make-once; Client display and original download | ChatGPT sign-in on the existing connection, its endpoint proven by one small live image before any badge; OpenAI API second | no new key for the first case; OpenAI API key for the second | permission at dispatch before the paid call; one image opens after restart; no resend on an unknown timeout |
| 6. PDF with input-kind display, low priority | **746e** model input kinds resolver and supported-here badge → **746f** PDF on proven routes | artificial scanned PDF carrying a code on OpenCode Go and OpenAI API; an unproven route keeps the link | OpenAI API key (phase 4 image case and PDF) | 746e's resolver and predicate agree with the send path; a PDF is answered on each announced route with the request-part proof; unproven routes keep the link with no raw upload |
| 7. Video (note) | Video ability with job store, progress and playback | the shipped video provider only, proven by one keyed job | that provider (paid, minutes) | permission with a minute and cost cap; progress resumes after restart with an id; a playable file before the link expires; no duplicate on interruption |
| 8. Realtime multimodal (note, lowest) | Comes with the voice-assistant feature; name only today | none now | none now | none now |

Phases 3, 5, 7 and 8 are notes, not delivery tasks; 746g reverses Issue 420's "no Client-side capture change" non-goal per the owner and 746g2 is Issue 420's Agent path. OpenCode Zen is a small task after the base (note only).

## Old tasks

| Old task | New place or dropped | Reason |
|---|---|---|
| 167 plan | this plan | Rewritten to the owner's page, terms and paid-ability rule. |
| 167a capability model and migration | 746a | Narrowed: chat off switch, no eager writes, two-way rehearsal. |
| 167b per-capability default, readiness and guard | merged into 746a, 746b and 746c | Defaults are rows and the existing single-default index; chat gets a switch too. |
| 167c protocol, catalog and CLI carry capability | 746a | Wire only, no CLI write surface. |
| 167d client provider surfaces | 746b and 746c | Split into the page and the one-screen add flow. |
| 167e cloud transcription batch | 746h | Phase 2, after the press-to-capture and live-segment tasks, one Groq slice. |
| 167f cloud transcription streaming | 746i | Narrowed to Deepgram only. |
| 167g dictation settings sources | merged into 746b and 746h | Task rows replace a separate source setting; local install UI is kept. |
| 167h search capability | 746d (phase 4) | Search moves onto the new model, Serper as a connection with its key carried once; nothing stays projected in 746b. |
| 167i docs, compatibility and acceptance | each task's Definition of Done plus 746a's rehearsal | A final acceptance task hid documentation work every task owes. |
| 167j image generation providers | phase-5 note | Codex sign-in binding first with no guessed payload until its trial. |
| 167k generated image artifacts | phase-5 note | The durable original is part of the one-image contract. |
| 167l generate_image tool and media | phase-5 note | Split by owner: Agent result, Client surface. |
| 167m client generated-image surfaces | phase-5 note | Client slice. |

## Out of scope

- Decision execution, realtime execution and an OpenCode Zen template until the owner schedules them; read-aloud of model output without a user press; realtime speech or voice calls.
- New connection types without a release, custom search/image/video providers, a generic response-mapping language, or editing a curated template's abilities.
- A new permission system or choices, new settings, new unattended policy, per-account entitlement checks or setup generation probes.
- Eager reconciliation writes, a CLI write surface, future declarations, or guessed provider payloads.
- Image editing surfaces (masks, variations, an edit UI) and multi-image requests; provider usage adapters for new vendors.
- Changing the local dictation catalog, engines or download pipeline. The small Egyptian voice is not shippable here (no ONNX export, GPL text front end), and Piper Arabic weights are not shipped while their license is unproven.

## Open points and inputs

| Point | Cheapest check |
|---|---|
| Curated provider list review (old/wrong addresses, what stays) | separate study (input); 746a and 746c apply its result after the owner chooses — do not wait |
| ChatGPT sign-in images endpoint is unproven on the owner's account | one small live image on the existing sign-in (subscription limits) |
| OpenAI PDF size and page cap are unproven | one keyed request with a long PDF (paid, cents) |
| Supertonic-3 use-restricted license; Piper Arabic license | read both license and weights cards (free) |
| Speech works in the shipped distribution, not only the Dart package | one short Arabic sentence offline from the packaged app on the weakest platform |
| Re-sending a PDF across history and compaction and its cost | two turns with a synthetic long history; count file inclusions |
| Cold model load time against the 5-minute idle release (`agent/lib/infrastructure/stt/stt_settings.dart:259`) | one timed cold press on the slowest target |
| Final values of the pause threshold `S` and speech minimum `M` | measured during 746g2 and recorded in the task evidence |
