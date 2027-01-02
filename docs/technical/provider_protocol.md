---
title: "بروتوكول مزودي نماذج اللغة"
description: "بروتوكول إعداد مزودي LLM والمصادقة والتخزين واختيار النموذج في Sanad Agent."
---

# Provider Protocol & Storage

> **Scope:** LLM provider setup, authentication, readiness, and model selection over the Sanad socket/canonical protocol.
> **Parent contract:** `sanad-agent/agent/AGENTS.md`, `sanad-agent/agent/lib/interfaces/AGENTS.md`

## Overview

The agent owns the LLM Provider Runtime. It is the single source of truth for:
- The list of supported providers (`ProviderRegistry`).
- Per-provider auth state (configured / authenticated / expired / relogin_required).
- The active provider and default model.
- Runtime readiness (can the daemon actually issue an LLM request right now).

Both the CLI setup wizard and the Flutter onboarding/settings UI consume these services through the same socket/canonical protocol commands. The client must not hardcode a provider list or fall back to legacy provider-wide aliases.

## Storage

| Store | File | Contents |
|---|---|---|
| Env file | `.env` (local or `~/.sanad/.env`) | Simple API keys, base URLs, model names, `ACTIVE_PROVIDER`, `LLM_MODEL` |
| Provider credential store | `~/.sanad/provider_auth.json` | OAuth access/refresh tokens, expiry, scope, status |
| Secret store (Plan 29, Plan 83) | Agent vault, `providers:` namespace | Instance-keyed `SecretRecord` (API key OR OAuth bundle) + masked `SecretSummary`, stored through `VaultSecretStore`. Verified writes under a cross-process lock; the legacy `provider_secrets.json` is migrated and deleted at startup. Never logged raw. |
| Provider instances tables | `~/.sanad/state.db` (or `$SANAD_STATE_HOME/state.db`) — shared with sessions | `provider_instances` metadata + revisions, `provider_model_cache`, `recent_model_selections` — **no secrets** (Plan 29). Owned by the single `AgentStateDatabase` connection. |
| Sanad auth | `~/.sanad/auth.json` | Device identity (`hardware_id`, device token) — **never** LLM provider secrets |

Rules:
- OAuth providers (`openai-codex`, `nous`) must not store long-lived tokens in `.env`.
- `.env` may keep only the active selection and non-secret values (`ACTIVE_PROVIDER`, `LLM_MODEL`, base URL).
- Removing a provider clears only its own keys; other providers are untouched.
- When provider metadata and secrets share the same Sanad Home boundary, credential mutations reconcile stored secret ids against authoritative provider-instance UUIDs and remove orphaned records left by deleted or interrupted setup attempts. Replacement still overwrites exactly the targeted instance record and preserves every other live instance. An explicit isolated `SANAD_STATE_HOME` disables this pruning because the shared secret store may contain credentials owned by another state database.
- Changing the active provider never deletes other providers.

## Template / Instance Model (Plan 29)

The Provider Runtime separates a static **template** from dynamic, user-created **instances**:

- **`ProviderTemplate`** — an immutable [`ProviderProfile`](../../agent/lib/engine/adapters/provider_profile.dart) in `ProviderRegistry`. Describes the wire `protocol` (`openai_compatible` \| `anthropic_compatible`), advertised `auth_methods[]`, `api_key_requirement` (`required` \| `optional`), default base URL, fallback models, and model-fetch capability. It never holds a secret, a selected model, or any user state. The reserved `custom` template lets the user build an OpenAI-compatible or Anthropic-compatible instance without a hardcoded gateway name.
- **`ProviderInstance`** — a user-created connection with a stable **UUID** identity, an editable `displayName`, an independent credential and default model, and lifecycle revisions (`config_revision`, `credential_revision`). Multiple instances may share one template (e.g. `OpenAI Work` and `OpenAI Personal`). The UUID is the permanent routing identity; renaming never changes it, so routing, cache, and sessions are never broken by a rename.

**Setup presentation order.** The declaration order of `ProviderRegistry.profiles` is the provider-setup order for every surface: the CLI wizard (`sanad setup` → "Add a new provider instance"), the Client onboarding picker, and the Client Settings "Add Provider" picker all render `ProviderCatalogService.visibleProfiles` / `catalogMaps()` as-is. The reserved `custom` template is declared first on purpose (owner request, card 1209; it was first declared for `opencode-go` in 2026-11-05) and the remaining templates keep their historical relative order. `groupedByFlow()` only buckets that ordered list (its first bucket is the `custom_endpoint` group), so grouping cannot place another flow above it; no CLI or Client surface may re-sort or regroup the catalog, and nothing may depend on list position (there is no "first template" default).

Instances persist in `state.db` (three Plan 29 tables shared with sessions) via `ProviderInstanceRepository` (see [agent_database_schema.md §4](agent_database_schema.md)). The single `AgentStateDatabase` connection is shared with `SessionDB` so `state.db` is never opened twice. Display names are unique case-insensitively within the runtime. At most one instance is `is_default` at a time — enforced at the DB level by a partial unique index (`idx_provider_single_default`) and by the `setDefault()` transaction. Deleting an instance cascades to its model cache and recent selections.

The constant vocabulary (`ProviderProtocol`, `ApiKeyRequirement`, `ProviderAuthMethod`, `InstanceStatus`, `CredentialAction`, `kCustomProviderTemplateId`) lives in [`provider_protocol_constants.dart`](../../agent/lib/core/provider_runtime/provider_protocol_constants.dart) and MUST be used instead of raw literals. Instance creation validates `auth_method` against the selected template's `effectiveAuthMethods`; being globally recognized is not sufficient. Current production templates advertise exactly one method, so clients derive it rather than asking the user to choose it.

Provider-specific request metadata belongs to the owning template's `defaultHeaders` and is merged into every compatible chat-completion request path. The OpenRouter template sends its documented app-attribution pair, `HTTP-Referer: https://sanad.eaststarai.com` and `X-OpenRouter-Title: Sanad Agent`, for both synchronous and streaming requests. Other provider templates do not inherit these headers, and the legacy `X-Title` spelling is not emitted.

### Provider abilities (Plan 746)

The closed ability, place and model input-kind vocabulary lives once in [`provider_abilities.dart`](../../agent/lib/core/provider_runtime/provider_abilities.dart): abilities `chat`, `decisions`, `transcription`, `read_aloud`, `search`, `image_generation`, `video_generation`, `realtime`; places `inside_sanad`, `local`, `cloud`; input kinds `image`, `pdf`, `audio`, `video`. Input kinds resolve only through `RouteCapabilityResolver` (Plan 746e, `agent/lib/core/provider_runtime/route_capability_resolver.dart`): `ModelInputKinds` answers each kind known-true, known-false or unknown per kind in tiers — explicit `model_capabilities` override, curated exact-model declaration, endpoint metadata, then the models.dev / account catalog `modalities.input` — otherwise unknown. Only known-true authorizes sending a kind, unknown is never support, and a model name, template or instance never decides a kind; image keeps its pre-746e answers. A PDF is never sent as a file part, whatever its kind answer; it always travels as a `file://` link. `test/guards/provider_ability_vocabulary_guard_test.dart` fails on a second spelling of a distinctive ability or place token in `lib/`.

Each `ProviderProfile` declares a `List<ProviderAbility> abilities` (default `[chat]`): chat is bound to the template's present `apiMode`, transcription to `transcriptionWire`, read-aloud to `readAloudWire` (`streaming` for Gemini, `cloud` for OpenRouter and Groq beside their chat ability, for Deepgram beside its transcription ability and for the voice-only ElevenLabs and Cartesia rows) and web search to `searchWire`; every other ability is declared without a wire until its own task ships one. `provider.templates.list` carries the declaration additively as `abilities: [{ability, wire?, executable}]`; `search` is executable and only `serper` declares it (Plan 746d, see [web_search_runtime.md](web_search_runtime.md)), while `executable` is `false` for realtime, decisions and every ability with no shipped provider wire. Only `opencode-go` declares `decisions` beside `chat`, and `custom` declares `chat` only; `opencode-zen` declares `chat` only (see [OpenCode Zen](#opencode-zen-card-765)). Decision-typed catalog entries are classified out of the chat list (`ProviderAbility.classifyModelEntry`) and realtime and decisions are listed apart from chat with no execution path. Card 1209 then corrected the template addresses and default/fallback models against each provider's official page (opencode-go, kimi and xai addresses moved; `lm-studio` and `llama-cpp` carry no fixed model — the server's own list is the catalog — and `llama-cpp` stays as a template). Template ids and names never change, and neither do stored connections: a stored instance keeps the address, model, key and id it was created with. Env inference (`Config.resolveProviderName`, `ProviderStateService.resolveActiveProviderId`) is unchanged from the plan branch — the only difference is the removed dead `xai-oauth` branch — so an existing `.env` route keeps its provider, protocol, address, model and key. Current-provider matching keeps the original prefix rule against the current default; only `opencode-go`, `kimi` and `xai` additionally accept their previous address, and only as a full address (host and path equal, via `legacyBaseUrls`), never by prefix.

### Credential edit contract (Plan 29 §7.5)
Editing an instance never re-requests a credential unless explicitly asked. This applies to all auth methods: editing an existing OAuth/device-code/loopback instance saves metadata (Display Name, auto-failover) and returns to the configured list without starting a new auth session. OAuth re-authentication is triggered only during initial setup or through the explicit reconnect action. The action is one of `keep` (default) \\| `replace` \\| `remove`. An empty field never implies `remove`. `replace` without a value is rejected. The actual secret is never returned to the client or CLI; only a masked `summary` is exposed. Its canonical wire fields are `configured`, `auth_method`, `status`, optional `masked_key_hint`, optional `account_label`, optional `account_name`, optional `expires_at`, and `relogin_required`. Flutter must derive stored-credential presentation from `configured`, display the API-key hint from `masked_key_hint`, and render OAuth identity only from the optional daemon summary fields; it may accept the former client aliases `has_secret` and `masked_secret` only as read-time migration fallbacks.

For OAuth/device-code approval, the daemon derives display identity locally from the ID token when present, otherwise from a JWT-shaped access token. The account-label priority is `email`, `preferred_username`, `upn`, then `name`; `account_name` uses `name`. Blank or non-string claims and opaque/malformed tokens produce no identity metadata. Claim decoding is deliberately non-verifying because these fields are presentation hints only: OAuth approval remains the authentication authority, the values never affect readiness or routing, and raw tokens never enter the credential-summary protocol. Existing stored records are enriched lazily when read, so already-connected accounts can gain labels without reconnecting.

**Account-detail projection.** Only the provider list (`provider.instances.result` and the `provider_instances_changed` broadcast) may carry a credential summary's account-detail fields: `masked_key_hint`, `account_label`, and `account_name`. A test (`provider.instance.test`) result carries no `instance` projection at all — the Client refreshes the list after a test, which is how the Manage page's account line survives it. Credential and other mutation replies carry only `configured`, `auth_method`, `status`, `expires_at` when applicable, and `relogin_required`, and readiness reasons name no account.

**Credential redirect rule.** Every request that carries a provider credential — model discovery (adapter discovery, live model options, and model-cache refresh), connection test, runtime chat (sync and streaming), account-usage reads, OAuth device-code start/poll/exchange and token refresh, CLI setup checks, and the search provider's API-key calls, under both the `Authorization` header and custom API-key headers (`x-api-key`, `X-API-KEY`) — passes through the one shared guard in `credential_redirect_client.dart`. The guard forces the underlying client not to follow redirects and decides each 3xx from its headers, before waiting on its body: a redirect to another origin (scheme, host, or port) is refused and its stream cancelled, so the credential never reaches a second origin; userinfo the redirect itself supplies is refused the same way, while userinfo merely inherited from the saved address through a relative Location follows the ordinary same-origin rule. Inside the same origin the guard follows exactly what Dart's native client followed: GET and HEAD on any redirect status, and POST only on 303 (as a bodyless GET keeping the copied headers, Content-Type included, at length zero). An allowed hop drains the old response like the native client, so the connection stays reusable, and a close interrupts that drain; cancellation is reserved for refusals. Every other same-origin 3xx — POST on 301/302/307/308 included — comes back untouched, body stream intact. Streamed first sends keep their body; only a same-origin GET/HEAD hop with a streamed body cannot be replayed and likewise returns its 3xx untouched. OpenCode Zen and Serper web search use `followRedirects: false`: their same-origin 3xx always comes back untouched.

**Paid web search approval.** Live or after restart, approval never transfers to another paid provider, connection or address, and a free search never authorizes a paid one: refuse or ask again before sending a paid request. Replacing a key in the same slot for the same provider and address does not invalidate approval; a restored paid call may use keyless DuckDuckGo instead.

**Embedded userinfo is refused at write time only.** A provider address carrying userinfo (`user:password@host`) is rejected by `ProviderEndpointResolver.assertWritableBaseUrl` at every write boundary that persists a supplied address: instance create and metadata update, `model.set_default`, and the legacy `.env` config saves. Read paths never call it: an address stored by an older build keeps parsing, resolving endpoints, and authenticating exactly as before, with no migration and no silent change — it is refused only when a write tries to persist it again.

Replacing or adding an API key on an existing instance increments `credential_revision`, invalidating model verification tied to the previous credential. Flutter therefore follows a successful `provider.credential.update(action=replace)` with `provider.instance.test` and reports the edit as complete only after the canonical `success: true` result. A failed test leaves the daemon-owned instance non-ready and keeps the edit surface open with safe feedback that distinguishes “key saved” from “connection verified.” `keep` remains non-mutating, and `remove` intentionally leaves required-key instances in `needs_auth`.

`provider.instance.update` also accepts additive `api_key` and `credential_action` (`replace` \| `remove`) so the address editor can save a new base URL with its credential answer in one command. When the base URL changes scheme, host, or port and the instance has a stored credential, the command is refused before any write — including a same-command rename — with event `provider.instance.updated` carrying `error_code: credential_required` and `error`; it succeeds only when the same command supplies a replacement `api_key` or `credential_action=remove`. Every `provider.templates.list` row from an Agent that can apply this combined write carries `supports_combined_address_credential_update: true`; an older Agent never sends the flag, so the client treats its absence (or a failed template load) as incapable and does not offer the address edit. The command validates the whole payload first — URL parse, duplicate rename, protocol vocabulary, and the chat-default model rule — before any write. The credential edit then applies with the metadata as one step: a storage failure restores the previous secret and instance row, leaving address, key, and both revisions as they were. Credential changes apply before metadata updates, and a path-only same-origin base URL change keeps the stored key.

## Services (`sanad-agent/agent/lib/core/provider_runtime/`)

| Service | Responsibility |
|---|---|
| `ProviderCatalogService` | Builds the provider list from `ProviderRegistry`. |
| `ProviderInstanceRepository` | SQLite CRUD for `ProviderInstance` rows, default constraint, name uniqueness, model cache, and recent selections (Plan 29). |
| `ProviderInstanceService` | Instance CRUD + validation + name suggestion + draft/ready/default lifecycle + rename that preserves UUID/credential/cache (Plan 29 §8.1). |
| `ProviderCredentialService` | `keep` \| `replace` \| `remove` credential edits + masked summaries + `credentialRevision` bumps + OAuth bundle writes/disconnect; keyed by instance UUID (Plan 29 §7.5, §8.1). |
| `SecretStore` / `SecureFileSecretStore` | Instance-keyed credential storage (`read`/`write`/`summary`/`remove`/`listIds`). Atomic, locked, owner-only. Returns masked `SecretSummary` to clients; raw `SecretRecord` only to the resolver (Plan 29). |
| `ProviderStateService` | Reads `.env` + credential store → `configured`, `authenticated`, `is_current`, `auth_status`. |
| `ProviderCredentialStore` | File-backed OAuth session storage (`provider_auth.json`). |
| `ProviderCredentialResolver` | Resolves a usable credential at runtime; refreshes OAuth tokens or surfaces `relogin_required`. |
| `ProviderAuthSessionService` | Drives device-code / loopback / external OAuth flows (start/poll/cancel). |
| `ProviderReadinessService` | `setup_status` (storage check) and `runtime_check` (credential resolution check). |
| `ProviderConfigService` | Saves/removes API keys and custom endpoints in `.env`. |
| `ModelOptionsService` | Fetches live model lists or falls back to registry presets. |
| `ModelSelectionService` | Persists active provider + default model. |
| `EnvFileService` | Reads/writes `.env` preserving comments. |

Model fetch contract details:
- Provider Base URLs are trimmed, trailing slashes are removed, and copied field labels (`url `, `base_url `, `base-url `, or `endpoint `) are stripped case-insensitively before persistence or use. Only absolute `http` and `https` URLs are accepted for new metadata. This read-time normalization also repairs legacy rows such as `url https://api.cursor.com/v1` without requiring a database rewrite.
- OpenAI-compatible discovery must prefer the configured base URL as-is and fetch `.../models`, but custom/local gateways may expose the catalog under `.../v1/models`; the runtime must retry that path before falling back to presets. A base URL already ending in `/v1` or `/models` produces one canonical candidate and must never become `/v1/v1/models` or `/models/models`.
- Model-cache refresh coalescing owns cleanup inside the same awaited Future; it must not create a detached error-propagating `whenComplete` Future. A failed refresh keeps a non-empty prior successful list as `cache_stale`. Without usable prior models it persists `source=failed` plus `last_error` and rethrows so `model.refresh` emits terminal `failed`, never `updated` with an empty failed row. The detached gateway workflow contains both refresh and terminal-event delivery failures so neither can terminate the daemon event loop.
- Anthropic-compatible discovery must resolve `.../v1/models` from a root base URL (or `.../models` when the configured base already ends with `/v1`). Native Anthropic Messages requests authenticate with `x-api-key` plus the required `anthropic-version` header. Some Anthropic-compatible local/proxy gateways expose the same catalog only through `Authorization: Bearer ...`; in that case model discovery must retry with bearer auth before falling back. The main Sanad Anthropic adapter should keep native request execution on `x-api-key` by default and use bearer auth only as a compatibility fallback unless the runtime later adds an explicit auth-mode contract.
- When live discovery fails, the fallback list must preserve the instance's selected/default model and merge it with the template's curated fallback models so the picker never collapses to an unrelated single model.
- The OpenAI-compatible adapter delegates its pure discovery rules to two owners: `agent/lib/engine/adapters/openai_compatible/model_discovery.dart` (identity normalization, fallback catalog, endpoint candidates, labels, agentic/reasoning/context heuristics) and `agent/lib/engine/adapters/openai_compatible/thinking_control_discovery.dart` (Kimi, native LM Studio, and OpenRouter declared controls). The adapter keeps the discovery transport, its outcome state, and the `models.dev` service, and passes transport, headers, and logging into the control rules as typed callbacks so no rule reaches for adapter state.
- Model metadata returned by discovery is runtime input, not presentation-only data. `context_window` is persisted with each `ModelOption`; `AgentRuntimeService` supplies adapters with an instance-scoped lookup that accepts only cache rows matching the route's config and credential revisions and the exact normalized model id. Context-window resolution is owned by one policy (`agent/lib/core/config/context_window_policy.dart`; `docs/technical/context_window_resolution.md`), never by an adapter: an exact user `context.modelLimits` value (applied as written and never capped), then a shipped per-model default (also matched by a vendor-prefixed spelling), then provider evidence (matching instance catalog, live probe, `models.dev` including Codex Responses, known static metadata) — both of those capped by `context.maxLimit` (built-in `358000`; `0` disables it). A cloud model unknown from every source uses the cap; a local/self-hosted route whose live probe reports nothing usable uses `ContextWindowPolicy.localFallbackLimit` (`16000`), still subject to the cap, because an oversized request against a small engine is a provider error instead of a compaction. Codex forward-compatible GPT-6 aliases may inherit a positive window only from the live GPT-6 template that caused the alias to be offered; absent or invalid template metadata remains unresolved so the later sources decide it. A model discovered after the Sanad release therefore does not require a hardcoded model-name condition to receive its advertised context window, and model names live only in the shipped default table.
- `provider.instance.create` must never crash the daemon on validation failures such as duplicate display names. The response must come back on `provider.instance.created` with an `error` payload so the client can render an inline validation message.
- **Connection Verification** (issue 339): `provider.instance.test` has two independent stages, and only the first decides whether the configuration is wrong. **Discovery** (always): a manual live listing; a row with a `last_error`, or a `source` of `fallback`, `cache_stale`, or `failed`, is a discovery failure. **Generation probe** (opt-in via `probe: true`, default true): one minimal request against the instance's **selected** model only — a short prompt, a bounded timeout, no tools or retries, and an opaque, per-attempt affinity ID independent of any conversation. The shared Chat and Responses adapters omit non-portable optional output bounds for Test; transports that require a bound keep a small budget. Probe conversations are not created or streamed to the Client. An HTTP error reports the sanitized request target actually used, or omits the endpoint when unavailable. `ProviderInstanceVerifier` (`agent/lib/core/provider_runtime/provider_instance_verifier.dart`) is the single owner; the Test action, the Client setup gate, and the CLI share it. **Transcription-only templates (task 1277, Deepgram):** a template that declares no chat ability has neither stage — no model list to discover and no generation probe. Verification is one cheap authenticated `GET /v1/projects` (`Authorization: Token <key>`) behind the shared credential redirect guard, mapped onto the same typed failures (`401`/`403` refuse the key definitively; network and `5xx` stay non-definitive), and an accepted key alone marks the connection `ready`. **Voice-only templates (task 1383, ElevenLabs and Cartesia):** the same one-GET rule uses the bound voice binding's own key check without a paid request — ElevenLabs `GET /v2/voices?page_size=1` with `xi-api-key` (no user-info permission), Cartesia `GET /voices?limit=1` with `X-API-Key` and `Cartesia-Version: 2026-08-14` — with redirects disabled entirely (one dispatch, a `3xx` fails the check) and mapped onto the same typed failures. **Templates that also declare another ability keep their own check (task 1394):** Groq stays a chat template with model discovery, and Deepgram (transcription plus read-aloud) keeps the transcription `GET /v1/projects` on the instance's own base; the voice binding's key check runs only when `read_aloud` is the template's sole non-chat ability. **Search-only templates (Plan 746d, Serper)** send no request at all: a stored key marks the connection `ready` and a missing key is `needs_auth`, so setup and Test never spend search credits.
- **The probe never blocks setup** (issue 339 review): setup gates send `probe: false`, so an unselected model, a non-chat entry in a `/models` catalog (embeddings, audio, moderation, TTS), a model that rejects the output bound, or a cold-loading local engine can never reject a valid credential. Only a *definitive* discovery failure blocks: `invalid_credential`, `forbidden`, `endpoint_not_found`, and other 4xx answers except `408`/`429` (the projection exposes this as `definitive`).
- **Probe outcomes**: no selected model → `probe_state: skipped` (partial success: the key listed models, and the user is asked to choose a model). Only a probe `401` is definitive (`probe_state: failed`, the single probe result that may move the instance to `needs_auth`) and it persists its cause. A probe `403` is a **warning**, never a rejection: discovery already accepted the key, so the account may list models while a plan, a policy, or a parameter restriction refuses this one. Any other probe failure — model or parameter rejection (`400`/`404`/`422`), timeout, network, rate limit, `5xx`, or unclassified — is also `probe_state: warning` with a `warning` object (`kind`, `model`, nested sanitized `cause`, and `definitive: false`) and leaves the instance status exactly as discovery decided. Probe budgets are `12 s` for hosted providers and `90 s` for local templates (optional API key: Ollama, LM Studio, llama.cpp, custom endpoints), and the Client's request timeout is `120 s` to outlive the local budget.
- **Sanitized failure projection** (issue 339): every provider failure leaves the daemon as one typed, user-safe value — `ProviderDiscoveryError` (`agent/lib/core/provider_runtime/provider_discovery_error.dart`). It carries a category, the HTTP status, a short canonical reason, and the endpoint reduced to `scheme://host[:port]/path`. It never carries a credential, a header, the request payload, or the provider's raw response body; query strings, fragments, and user info are stripped because they can carry a secret. Categories: `invalid_credential` (`401`), `forbidden` (`403`), `endpoint_not_found` (`404`), `rate_limited` (`429`), `timeout` (`408` or a client-side timeout), `network` (socket/TLS/DNS), `server_error` (`5xx`), `no_models` (empty or unusable list), `http` (any other non-2xx), and `unknown`. Clients localize the category; `message`/`error` stay English for the CLI, logs, and older clients.

A test result carries no `instance` projection: the Client refreshes the provider list after a test (older daemons that still send one keep the snapshot fallback), so the list's account line — the only place account details may appear — survives the test. Identical transient and persisted failures are rendered once, including any fallback details. A non-definitive model probe warning on a live catalog is cleared when the default model changes; actual discovery and credential failures remain actionable.

### Provider Instance Projection (issue 339)

Every envelope that carries a provider instance (`provider.instances_result`, the
`provider_instances_changed` broadcast, and the created/updated/renamed replies)
adds two additive, nullable keys beside `status` and `credential`:

| Key | Shape | Meaning |
|---|---|---|
| `discovery_error` | `{kind, status_code?, message, endpoint?, definitive}` or `null` | Sanitized cause of the last failed check for the instance's **current** config/credential revisions. `definitive` is the daemon's weight for that cause: only a definitive one may change the status or block setup. A row written for older revisions projects `null`: that failure is not the reason the instance is currently not ready. A legacy row (raw `last_error`, no `last_error_detail`) is re-derived from its text shape and rewritten in sanitized form on read; any current-revision definitive cause found beside a `ready` status demotes it once on that read (see "Rows written by older daemons"). |
| `model_cache` | `{source, verified}` or `null` | `source` is `live`, `fallback`, `cache_stale`, or `failed`; `verified` is true only for a live answer to the current revisions. A `fallback` list is an unverified preset list and every surface must label it as such. |

`model.snapshot_result` keeps its flat `cache_status`, `fetched_at`, and
`warning` fields for older clients and adds the same two keys. `warning` is now
the sanitized one-line summary (`<reason> from <endpoint>`), never the provider's
response body.

### Instance lifecycle and discovery failures (issue 339)

`markReadyIfComplete` still requires a matching-revision cache row with
`last_error == null` and a non-empty model list, so a stored failure keeps the
instance out of `ready`. On top of that, only a **definitive** failure changes the
status; a non-definitive one attaches its cause and never moves it:

| Failure category | Resulting status |
|---|---|
| `invalid_credential` (`401`) | `needs_auth` |
| `forbidden` (`403`) when discovery itself was refused | `needs_auth` |
| `endpoint_not_found`, other 4xx except `408`/`429` | `error` |
| `rate_limited`, `server_error`, `network`, `timeout`, `no_models`, `unknown`, any warning-grade copy | unchanged |

`ProviderInstanceService.applyConnectionOutcome` applies this mapping after every
verification, and the cache service applies it after every discovery when the
composition root wires the instance service. A generation-probe warning never
reaches it: only a definitive discovery failure or a probe `401` changes the
status. `reconcileStatus` re-derives the same classification from the
current-revision cache row, so a metadata-only edit cannot silently reset a
rejected credential back to `draft`. A successful re-discovery nulls both
`last_error` and `last_error_detail` in the same upsert, which returns the
instance to `ready` through `markReadyIfComplete`.

Every status change and every warning is persisted on the cache row through
`ProviderModelCacheService.recordVerificationCause`, which writes only
`last_error` and `last_error_detail` and never invalidates a proven model list.
A demotion therefore keeps its reason across a restart, and a `READY` card can
explain a failed check instead of contradicting it (see
`provider_error_ready_warning_contract` below).

Rows written by older daemons carry a raw `last_error` and a `NULL`
`last_error_detail`. They are re-derived from the text shapes that actually
exist in a live Home — `LlmHttpException(<status> ...)`, a bare
`HTTP <status>`, and `ClientException … SocketException: Connection refused …`
(→ `network`), plus a timeout shape — and the same read rewrites the row to the
sanitized summary plus its structured detail, so no local port, host, URL, or
response body survives in storage.

The same read also finishes the migration for a **definitive** cause: when the
current revisions still carry one while the row still claims `ready`, the reading
path applies the category → status mapping above (`statusForDiscoveryFailure`,
the mapping `reconcileStatus` uses) and persists the demotion durably. That
covers both shapes a live Home produces — a cause re-derived from raw legacy text
and a row an earlier build already rewrote into the structured form. A legacy
`HTTP 401` therefore leaves the read as `needs_auth` with its cause, and every
surface receives that effective status in the same payload, so the badge, the CLI
row, and the stored row never disagree about the same instance.

The reconciliation is one-shot by construction and is not a second lifecycle
authority:

- only a **current-revision** cause counts; a stale one describes a configuration
  the owner already changed, so it is sanitized but never demoted;
- only a **definitive** cause names a status, so a non-definitive cause keeps the
  row `ready`;
- only a row that still claims `ready` is touched — the demoted status is itself
  the one-shot marker, so a second read reconciles nothing and the pass cannot
  loop;
- a successful re-verification clears the cause, and a re-verified instance is
  never demoted again;
- the structured rewrite of the stored row stays legacy-only: a row that already
  has a usable `last_error_detail` is not rewritten.

`discovery_error` and the effective `status` travel together in the instance
projection (`ProviderDiscoveryProjection.toMap`) and in `model.snapshot`; the
readiness gate (`provider.setup_status`, `provider.runtime_check`) and both CLI
forms (`sanad providers`, `sanad setup status`) read the status from that same
projection instead of the pre-repair instance row.

### Warning beside READY (`provider_error_ready_warning_contract`)

An instance whose last check failed with a **non-definitive** cause and that
still serves a usable cached list stays `READY`. The owner decision
(2026-11-05, issue 339 review 2) is explicit: the card must not show an error
style beside a ready badge, and it must not hide the cause either.

| Card state | Notice style | Copy |
|---|---|---|
| definitive cause | error | the localized category sentence, plus the sanitized endpoint |
| non-definitive cause (warning) | warning (`colorScheme.tertiary`), never the error color | `providerLastCheckFailed(<cause>)` — "Last check failed (<cause>); using the saved model list." |
| no cause, unverified fallback list | secondary | the "unverified fallback list" label |

The Client never echoes the daemon's English `message`/`summary` through a
`default:` branch: every category owns a localized sentence and `unknown` is the
catch-all, so an Arabic card carries no English remainder. A payload from a
daemon that predates `definitive` derives its weight from the category
(`invalid_credential`, `forbidden`, `endpoint_not_found`, and other 4xx except
`408`/`429` are definitive; everything else warns), so an older row cannot
reintroduce the contradiction.

### Usage status never mutates the instance lifecycle

The owner decision for issue 339 review 2 keeps the two authorities separate:

- The instance `status` is derived only from model discovery and the generation
  probe (see above). Nothing else may change it.
- `provider.usage.result` returns its own `auth_required` when the account has no
  usable token for the provider's usage endpoint, or when that endpoint answers
  `401`/`403`. That verdict is scoped to the `Usage & limits` section; it never
  demotes an instance, never writes `discovery_error`, and never blocks setup.
  An expired account token therefore surfaces where it is observed, with a
  working reconnect action, instead of silently rewriting the lifecycle from a
  provider-specific usage endpoint.
- The usage section's `Reconnect` affordance for `auth_required` runs the **same**
  account re-authentication as the instance form's `Reconnect account`
  (`ProviderSetupCubit.reconnectInstance` → `provider.auth.reconnect`). No second
  reconnect implementation exists; for any other usage failure the affordance
  stays a usage refresh labelled `Retry`.

## Socket Commands

All commands are transport-agnostic (work over local daemon WebSocket and cloud Sanad Gateway). Every response carries `request_id`.

### Readiness

| Command | Response event | Description |
|---|---|---|
| `provider.setup_status` | `provider_readiness_result` | Storage-only check: is there a configured provider + model? A default instance that is not ready names its sanitized discovery cause as `reason` and carries it as `discovery_error` instead of reporting only `Instance status: draft`. |
| `provider.runtime_check` | `provider_readiness_result` | Deeper check: can the runtime resolve credentials + model? |

### OAuth Sessions

| Command | Response event | Description |
|---|---|---|
| `provider.auth.start` | `provider_auth_started` | Starts a device-code/loopback flow; returns `session_id`, `user_code`, `verification_uri`. |
| `provider.auth.poll` | `provider_auth_polled` | Polls an in-flight session: `pending`, `approved`, `expired`, `error`. |
| `provider.auth.submit` | `provider_auth_polled` | Submits a manual code. |
| `provider.auth.cancel` | `provider_auth_cancelled` | Cancels and cleans up a session. |
| `provider.auth.status` | `provider_auth_status_result` | Returns `authenticated`, `expired`, `relogin_required`, or `missing`. |

### Model Selection

| Command | Response event | Description |
|---|---|---|
| `model.options` | `model_options_result` | Returns per-provider model lists with auth state and warnings. |

### Plan 29 — Instance & Model Cache Commands

These commands supersede the legacy provider commands for multi-instance support.
All responses carry `request_id`. Instance mutations broadcast
`provider_instances_changed` to the sanad_client family after the response.

| Command | Response event | Description |
|---|---|---|
| `provider.templates.list` | `provider.templates.result` | Returns all templates with `protocol`, `api_key_requirement`, `auth_methods[]`, `abilities[]`, `place` (`cloud`, `local`, or absent for the user-defined `custom` template and older Agents), and `supports_combined_address_credential_update: true` on Agents that apply the combined address-and-credential update (absent on older Agents). |
| `provider.instances.list` | `provider.instances.result` | Returns all instances with credential summaries (no secrets). Plan 746b: the result also carries the additive read-only `page` projection described below; an older Agent omits `page`. |
| `provider.instance.create` | `provider.instance.created` | Creates a draft instance (UUID, displayName, templateId, authMethod, protocol, baseUrl). Plan 746c: accepts an optional `abilities: [{ability, enabled}]` list, validates every entry before writing anything, applies it in the same transaction as the create, and returns the full instance projection including `abilities`. A payload without the key keeps the older-Client create behaviour. |
| `provider.instance.update` | `provider.instance.updated` | Updates metadata (displayName, baseUrl, defaultModel, protocol) and, since Plan 746c, an optional `abilities: [{ability, enabled}]` list validated before any write and applied with the metadata edit; an empty or absent list leaves ability state untouched. Additive `api_key` / `credential_action` (`replace` \| `remove`) apply a credential edit in the same command; an origin-changing `base_url` with a stored credential and no answer is refused with `error_code: credential_required` and no write. The whole command is validated before any write, and a storage failure rolls the credential and instance row back to their previous values. |
| `provider.instance.rename` | `provider.instance.renamed` | Renames an instance (UUID stable). |
| `provider.instance.remove` | `provider.instance.removed` | Deletes an instance + cascades cache/recent/secret. |
| `provider.instance.set_default` | `provider.instance.default_changed` | Promotes one instance to default. Accepts optional `default_model` and, when present, writes the provider default and its chat model in one SQLite transaction; a refused model leaves the previous default untouched (`error_code: invalid_model` for a malformed/empty value, `error_code: model_not_chat` for a non-chat model). Refuses a chat-off instance (`error_code: chat_disabled`) with no write. The readiness reads (`provider.setup_status` / `provider.runtime_check`) advertise `supports_atomic_chat_default: true` on Agents that apply this write atomically; an older Agent omits the key and its handler ignores `default_model`, so a Client changing provider and model together must probe readiness first and, when the advertisement is absent, write nothing and show its localized unsupported reason instead of committing the provider alone. |
| `provider.ability.set` | `provider.ability.result` | Plan 746a: sets one ability's `enabled` state for `provider_instance_id`, with optional `replacement_instance_id` when turning off the chat default. A payload without an `ability` is served as chat; `enabled` is required and must be a boolean (`error_code: invalid_enabled` otherwise); an unknown ability is a typed refusal (`error_code: unknown_ability`), and an undeclared or unexecutable ability (`ability_not_declared` / `ability_not_executable`); a replacement that cannot run under the shared per-instance runtime readiness decision (effective discovery status, usable model, credential state — not the stored status alone) is refused with `error_code: replacement_not_ready` and the old default and ability are kept, and every instance projection carries that same decision as `runtime_ready` so the picker offers only runnable providers; every refusal happens before any write and is followed by no `provider_instances_changed` broadcast. Payload: `request_id`, `provider_instance_id`, `ability`, `enabled`, `chat_unassigned`, and the refreshed `instance` projection. |
| `provider.instance.test` | `provider.instance.test_result` | Connection verification without making the instance default. Request accepts `probe` (default `true`); setup gates send `false`. Payload: canonical Boolean `success`, `models_count`, `probe_state` (`passed` \| `skipped` \| `warning` \| `failed` \| `not_run`), the selected `model`, `latency_ms` when the probe answered, `warning` (`kind`, `model`, nested sanitized `cause`) for a non-blocking probe result, and — on a definitive failure — `failure` (typed sanitized cause: `kind`, `status_code`, `message`, `endpoint`, `definitive`) beside the legacy `error`/`message` summary. Clients must not infer success from an absent `status` string. Only discovery failures and a probe `401`/`403` update the lifecycle: `invalid_credential`/`forbidden` → `needs_auth`, other definitive HTTP failures → `error`, unproven transport/parse failures keep `draft`; warnings never move an instance out of `ready`. |
| `provider.credential.update` | `provider.credential.updated` | `keep` \| `replace` \| `remove` for API-key instances. |
| `provider.auth.reconnect` | `provider_auth_started` | Re-runs OAuth for an existing instance. |
| `provider.auth.disconnect` | `provider.credential.updated` | Deletes OAuth tokens; instance metadata stays. |
| `model.snapshot` | `model.snapshot_result` | Returns cached models per instance (stale-while-revalidate), including `status` so clients can render true runtime readiness from the instance lifecycle instead of inferring it from cache presence. Model ids are instance-local: redundant `<template>/` prefixes and Gemini's `models/` transport prefix must already be stripped. Each model entry may include `supports_reasoning_output`, a per-model `thinking_control` descriptor (Task 43), and an additive per-model `input_kinds` map (Task 1430; absent when unknown — see the snapshot entry list below). |
| `model.refresh` | `model.cache_updated` | Refreshes models for an instance; **all events (started/updated/failed) carry the original `request_id`** and clients must complete the request only on `updated`/`failed`, never on `started`. |
| `model.recent.list` | `model.recent.recent_result` | Returns last 5 selections with current display names, using the same normalized instance-local model ids as `model.snapshot`. |
| `model.recent.record` | `model.recent.recent_recorded` | Records a model selection (upsert, moves to top). |

### Provider ability state on the wire (Plan 746a)

The wire extension is additive everywhere. `provider.templates.list` rows carry `abilities: [{ability, wire?, executable}]`. Every instance projection (`provider.instances.*`, `provider_instances_changed`) carries `abilities: [{ability, enabled, default_model, is_default, executable, wire?}]` derived per instance: an absent row means enabled, chat default comes only from `is_default` on the instance row. `model.snapshot` rows carry the same `abilities` list, and its `default_instance_id` is null when the default's chat is off.

Commands: a provider command without an `ability` is served as chat and never clears newer ability state, so an older Client's chat-only `provider.instance.update` payload (which has no ability key) leaves ability rows untouched. An unknown ability is refused with `error_code: unknown_ability` and no partial write. Enforcement: `AgentRuntimeService.resolveSignature` refuses a chat-off instance (pinned session route or default) with `chat_disabled` and never reroutes it, and its user-facing message is a plain sentence without the exception class, error code or instance UUID; `RuntimeRecoveryService.selectFailoverCandidate` skips chat-off instances; `ProviderReadinessService` reports a chat-off default as not ready and starts no new route; `ProviderRuntimeCubit` (Client) skips a chat-off instance in the chat picker while the connection stays listed. A chat-off connection remains usable for its other abilities: catalog refresh and connection verification resolve it through `AgentRuntimeService.resolveCatalogSignature` (never through `resolveSignature`), so its model cache still loads and the credential stays verified, while the chat generation probe is skipped (`probe_state: skipped`) and chat routes stay fail-closed. A template that declares **no chat at all** (task 1277: `deepgram`, transcription on the streaming wire and read-aloud (cloud voice) since task 1394; task 1383: `elevenlabs` and `cartesia`, voice only, read-aloud wire) is never chat-enabled wherever `chatEnabled` is read — it is excluded from the chat default (create and `set_default` refuse it, and a chat model cannot be stored on it), readiness and first start (a Home with only Deepgram connected still has no chat provider), new-conversation routing, automatic failover candidates, model discovery (refresh is a no-op returning no models), the model snapshot's default, and both page projections (`chat_enabled: false`); the CLI setup wizard does not offer it. An older Client that does not know the template reads the instance row generically (display name, no model) and shows no broken row.

Model classification: one shared "may be offered for chat" rule (`ProviderAbility.mayOfferForChat`) governs every surface that lists, offers or recommends a chat model — `model.snapshot` rows, the Client picker, default and fallback choice, CLI setup recommendation and cached-model list, the REPL `/model list`, and the CLI `sanad models` list. It excludes a cached entry whose declared catalog type is not chat — `decision`/`decisions` and `embedding` — reading `model_metadata.type` first and the entry's own `type` next; an entry without a type stays chat. OpenCode Zen is stricter: `ProviderZenPolicy` decides its models. Ids are compared after instance-local normalization on both sides. There is no in-use exemption and no new projection field: a saved route (instance default, pinned conversation, schedule, helper or fallback) that names a decision or embedding model is never erased or refused and its turn runs as before — it is only never offered as a new choice; choosing one as a new chat default is refused with `error_code: model_not_chat`. `sanad models --model <id>` for such a cached entry names what it is (`a decision model`, `an embedding model`, not a chat model) instead of reporting it uncached. `model.recent.list` leaves out selections whose connection has chat off (the storage row stays; it returns when chat is on again) and selections the cached catalog marks as not a chat choice (an id absent from the cache stays). No CLI write command, no eager reconciliation write.

Older Agents: an Agent that sends no ability data renders as the chat-only surface on a newer Client (`supportsAbilities == false`, `chatEnabled == true`), so the Client disables ability writes it cannot make.

### Add provider in three steps (Plan 746c)

`provider.instance.create` and `provider.instance.update` accept an optional `abilities: [{ability, enabled}]` list. Each entry must name a known ability, one the template declares, and one Sanad can execute today (`chat`); `enabled` must be a boolean. Refusals are typed on the command response with `error_code` `unknown_ability`, `ability_not_declared`, `ability_not_executable`, or `invalid_enabled`; validation runs before the transaction, so a refusal writes no instance, metadata, default, ability row, or credential. Accepted states are applied in the same transaction as the create/update and the returned instance projection carries them. An absent key (an older Client's payload) creates or updates exactly as before and leaves existing ability state intact. The same transaction rule covers a create/update failure after validation: no partial instance, default, or secret remains.

The Client keeps this on the existing provider-setup cubit and connection forms (`ProviderSetupCubit`, `addFlow: true`); no second add path or wire command exists. Step 1 (`AddProviderPickView`) groups templates into account/key (cloud), local server, and not-in-list; it filters by declared ability and searches the template name, display name, and aliases, and marks each row with its account count (`Already added`, `You have N accounts`). Step 2 (`AddProviderConnectView`) shows only what the provider needs: API key with show/hide and the docs link only for a provider with a documented key page; device-code sign-in with copy, open page, and waiting state; local server address with optional key and running note; or custom address, connection method (`openai_compatible`/`anthropic_compatible`), and optional key. Creation passes only executable abilities; a custom endpoint never declares transcription. Step 3 (`AddProviderDoneView`) shows the chat model and one Use row per executable ability it serves, plus — when the answering Agent advertises `supports_dictation_source_selection` — a transcription row naming the source in use with a Use button that sends `selectTranscriptionSource` (the bound wire from the template's transcription declaration: `batch` for Groq, `streaming` for Deepgram); without that capability there is no transcription row. A transcription-only template (Deepgram, task 1277) has no chat model step at all: its last step is only the transcription row, Done changes nothing, and no chat default is ever assigned. Pressing Done or Use saves the provisional model with `confirmModel`. The default is never set at create, including on an empty chat slot: only a pressed Use (which calls `provider.instance.set_default`, changing only chat and surviving restart) or Done on a slot that is empty on the target device at that moment assigns it — Done re-reads the destination's instances and assigns only when none is default, never replacing a current default. A successful Use commits the provider: closing afterwards keeps the instance, its key and the assignment, and closing waits for a running Use/Done commit to settle first. One attempt owner (`ProviderAttemptOwner`) owns each attempt end to end: Back, X, and the next template choice end the attempt before any cleanup, and every answer arriving after an await (create, credential write/test, sign-in start/poll, model list/confirm) is checked against the attempt token and discarded when stale; a late create answer deletes only that new instance, and a late sign-in session is cancelled without publishing. A failed provisional delete is not swallowed: it publishes `provisionalDeleteFailed`, the sheet shows the localized removal-failed line, and the entry stays for a retry. The Models and Providers page likewise publishes a load answer only for the device and request generation it was asked for, so an out-of-order answer for a previous device never pairs with the current one. The typed sign-in name is carried scoped to the attempt (remembered on every edit) and applied onto the provisional instance on Open, Copy, or keyboard submit, and again at poll approval before advancing to model selection, so it reaches Done however the browser arrived at the sign-in page. Closing X, Back from step 2, disposing before Done, a refused key, or an expired sign-in code removes the provisional instance and cancels any pending auth session, leaving no partial default or secret. When X or Back ends the attempt while that draft's credential write is still in flight, navigation leaves at once but the draft's deletion is sent only after that exact write returns, success or failure, so no key can outlive the removed instance. Failures keep the typed input: a refused key stays in the key field, an expired code shows the struck code and a New code action that restarts sign-in with the same typed name, and a missing model list keeps the typed model name, offers reload that preserves loading state, and offers Use this model which saves the manual model before returning to Done. Loading and failure states keep what is already shown and offer Retry; initial template load failure shows Retry. On an older Agent without `place` or abilities, grouping falls back to `authFlow` (`custom_endpoint` classifies local unless custom), the create payload omits `abilities`, Done falls back to a chat row, and the older-Agent page fallback remains unchanged.

Rollback notes (kept current as later phases ship): an older Agent ignores `provider_capability_settings`, keeps legacy chat and settings, and ignores the chat-off switch; it can still mark a chat-off instance default, which the upgraded Agent reads as chat unassigned. Later-phase rollback notes are added by their own tasks. Keep a pre-upgrade database backup.

### Models and Providers page read projection (Plan 746b)

The page is opt-in: only a `provider.instances.list` request with `include_page: true` returns one read-only `page` object beside `instances`. `ProviderPageClient` always sends that field. A request without it (or with `include_page: false`) keeps the legacy exact result shape `{request_id, instances}` and performs none of the page, capability, or dictation work, so older Clients receive the same bytes as before the page. The opt-in path reuses the instances and per-ability states already read for the list projection and takes one dictation snapshot. The projection introduces no command or capability and writes no setting, default, credential, model or ability.

- `chat_off`: true when there is no chat default and at least one stored instance has chat disabled.
- `tasks`: ordered rows `chat`, `transcription`, `read_aloud`, `search`, `image_generation`, `realtime`, and `decisions` only while a stored decisions ability is default with a model. This order is the single owner of visible task rows. Each row carries `ability`, `state` (`chosen` | `not_chosen` | `not_ready`) and `executable`. Chosen chat/decisions carry `provider_instance_id`, `provider_name`, `place`, and `model`; chosen transcription carries `provider_kind: sanad`, `place: inside_sanad`, `model_id`, `model_name` and optional `model_label_code` from the dictation snapshot only when that model is installed and selected. A transcription row that is disabled, unsupported, or otherwise unavailable is `not_ready`, `executable: false` with the Agent's `reason` (snapshot reason or `dictation_disabled`/`unsupported_platform`/`dictation_unavailable`). A supported, enabled installation with `model_not_installed` is `not_chosen` so the task still offers Choose. Chosen search carries `search_provider`, `provider_name` (the Serper connection's name only while that connection supplies the key), `has_key` (any usable Serper key) and `place: cloud`. With the image trial off, the `image_generation` row is `not_ready`, `executable: false`. With the trial on, the row follows the stored image provider choice: `IMAGE_GENERATION_PROVIDER` (written through the device setting `image_generation_provider`, an OpenAI, Gemini, xAI, OpenRouter, OpenCode Zen, or ChatGPT connection id; empty clears the choice) is authoritative, and when absent the signed-in `openai-codex` connection comes first, then the `openai` API-key connection with its fixed address; Gemini, xAI, OpenRouter, and OpenCode Zen are never picked without a stored choice. Readiness matches the binding preflight: a ChatGPT token expired (within 60 seconds) or missing is not ready. An already-selected ChatGPT connection entering that expiry window stays selected without an automatic switch to paid OpenAI, including when no choice was saved. The row carries `executable: true` and `candidates`: every connected `openai-codex`/`openai`/`gemini`/`xai`/`openrouter`/`opencode-zen` instance as `{provider_instance_id, provider_name, template_id, place, model, ready, reason?, selected}` where `reason` is one of `sign_in_required`, `sign_in_expired`, `key_missing`, `address_changed` when the connection cannot make pictures now and `selected` marks the connection the selection resolves. A chosen image row carries `provider_instance_id`, `provider_name`, `place: cloud`, `model` and `state: chosen`; an expired ChatGPT default or a stored choice whose connection has no usable credential or address is `not_ready` with its `provider_instance_id`/`provider_name`, `place: cloud` and `reason`, and a stored choice that no longer exists is `not_ready` without naming a provider; with no stored choice and no usable connection it is `not_chosen`. The Client writes the choice through the existing device-settings update call and lists only the reported candidates. The `read_aloud` row follows the stored read-aloud choice's snapshot (`di_read_aloud.dart` / `read_aloud_state.dart`, task 1384): `state: chosen`, `executable: true`, `ready: true` when the chosen voice can work, or `state: not_ready`, `executable: true`, `ready: false` with `reason` (`invalid_choice`, `not_installed`, `provider_missing`, `unsupported_provider`, `unknown_model`, `unknown_voice`, `missing_key`, `sign_in_invalid`); the row carries `provider_instance_id`/`provider_name` for a cloud connection, `model`, `model_name`, `voice` and `voice_name` (the row never asks the network: an account provider's unknown `voice_name` is omitted). A stored choice that becomes unusable later stays stored with its true reason. Without the snapshot read-aloud is not registered and the row stays `not_ready`, `executable: false`. `realtime` stays `not_ready`, `executable: false`.
- `providers`: the built-in Sanad row first (`kind: built_in`, `place: inside_sanad`, `state: ready`, `installed_models`, transcription ability), then stored instances in repository order with `kind: instance`, `template_id`, `place`, `state`, `chat_enabled` and the per-instance `abilities` list. The built-in row's `abilities` state Sanad's own capabilities beside transcription: `read_aloud` appears whenever the voice catalog carries a package for this platform (installed or not) and is absent on an unsupported platform, whatever voice is currently chosen — a capability, not the chosen task — so the Client shows its chip and the ability filter finds Sanad with no Client-side derivation, and an older Agent stating only transcription shows no read-aloud chip. A later capability is added in that same Agent list. Each instance row also carries `is_default` (always present), `default_model` when the instance has one, and `account_label` / `account_name` when its credential summary for this same list pass carries an account sign-in (no key or secret rides the row, and no second credential read is made for the page). On an older Agent these keys are absent and the row shows no account, model or Default-mark line.
- `place` evidence: route evidence from `LocalProviderRoutes` (`local` for local engine templates and loopback endpoints, including a custom template on a loopback URL); otherwise a valid effective base URL with scheme and host is `cloud`; unknown routes return `null`. The Client renders place badges only for `local` and `inside_sanad`; `cloud` and `null` show no badge or replacement label.
- `search`: `{provider, provider_name, has_key}` for today's configured Web Search provider (`ddg`/`serper` or another stored id with `provider_name: null`). It carries a boolean only; the Serper key never appears in the payload or snapshot. Search changes open the Client's search Change sheet, which edits the provider and the Serper key; the Device Overview Web Search card stays an independent surface.

An older Agent sends the same result without `page`; a newer Client renders a chat-only surface from the old `instances` list (chat row from the default instance, old instances with chat ability, no place badge, no Sanad row, filters limited to All and Chat). A newer Agent's additive `page` is ignored by an older Client. Transactions stay read-only; opening the page, filtering chips and opening search send no mutation.

### Transcription source choice (Plan 746h)

The transcription task's current provider is a stored choice separate from chat
defaults and from the ability switches: `provider_capability_settings` is
unchanged and `ProviderAbility.transcription` stays `executable: false`. The
Agent owner is `DictationSourceStore` (`<Sanad Home>/models/stt/dictation-source.json`,
`{"source": "cloud", "provider_id": "<instance UUID>", "mode": "batch",
"language": "ar"}`); the file is written atomically (temporary file then
rename), and an absent file means the internal model. An invalid
(`source_invalid`) or unreadable (`source_unreadable`) file is reported as a
source error in status and at start with no engine running until the user
chooses a source again; the existing `select` command for a local model clears
any stored cloud choice. The read projection rides on `stt_status.source` and
the settings snapshot `dictation.source` with `source`
(`internal`|`cloud`|`invalid`), `provider_id`, `provider_name`, `place`
(`inside_sanad`|`cloud`), `mode` (`batch`|`streaming`), `language`, and
`error` (`{code, message}`, only when `invalid`), never a credential. A failure
never rewrites the choice and never falls back to another provider or the local
model.

Only a bound wire is selectable (`cloud_transcription_bindings.dart`): the Groq
template id `groq` in `batch` mode (`whisper-large-v3-turbo`, multipart
`POST https://api.groq.com/openai/v1/audio/transcriptions`,
`Authorization: Bearer <instance key>`), and — since task 1277 — the Deepgram
template id `deepgram` in `streaming` mode (`nova-3`, binary PCM16 frames on
Listen v1; the template declares transcription only, API key required, key
page `https://console.deepgram.com/api-keys`, and its connection check is the
cheap authenticated `GET /v1/projects` described under Connection
Verification). The `groq` template is declared in
`ProviderRegistry` (`https://api.groq.com/openai/v1`, API key required, abilities
`chat` and `transcription`), so a connection can be created with an API key and
bound as the source. A cloud engine is never warm-reused, and a cancel while an
upload is in flight aborts that request at once; the abandoned take's late text
never reaches the next take. `custom`, `openai` and any other
template stay refused with `unsupported_source`; an unknown connection id
throws `source_not_found`. The Agent-side write surface is
`DictationService.selectCloudTranscriptionSource` /
`selectInternalTranscriptionSource`, exposed on the dictation wire as
`selectTranscriptionSource` (`source` + `provider_id`, optional `mode`/
`language`): the answer is `stt_status` with the new `source` projection,
broadcast to every attached channel of the device. Support is announced
positively as capability `supports_dictation_source_selection: true`. A cloud
`start` must name the source it saw (`source` + `provider_id`); missing or
different is refused `source_changed` with the current projection in the
error's `source`, sending nothing. The Models and Providers row that shows
those fields before the press is the Client card that follows (801); the full
wire contract lives in `local_dictation.md` ("Choosing and naming the source
on the wire") and `dictation_transport_protocol.md` §3.

### Client Provider Catalog Freshness & Composer Synchronization

Composer components (`ComposerModelChip`) display the active model along with its provider's friendly name (e.g., `Custom Provider | llama-3`). Provider display names are a projection of the single accepted owner entry, not a second catalog state machine:
- **Single Canonical Owner Entry**: `ProviderModelSnapshotOwner` stores one bounded LRU slot per canonical logical device (`DeviceConfig.canonicalDeviceKey`) carrying the accepted `model.snapshot`, its derived display names, freshness/loading/failure/admission markers, and persistent invalidation/capability provenance. `ProviderUsageCubit` exposes `displayNamesFor(canonicalKey)` from that entry and keeps no separate catalog maps, retry cooldown, or catalog revision counters. Composer surfaces resolve names by `activeAgent?.canonicalDeviceKey ?? localDeviceId`; usage/support entries remain row-keyed by target device.
- **One Acceptance for Names and Thinking**: Future `model.snapshot` results and stream publications share one ordered acceptance decision in `ProviderModelSnapshotCache`. Every accepted snapshot emits its snapshot and display names together, so names and thinking options cannot diverge; name-only updates (authoritative sync or list fallback) keep `snapshotRevision` unchanged so thinking selection is not re-applied. Ordered acceptance rejects retired invalidation/binding/capability generations, pre-cutoff deliveries, and older rollbacks; persistent provenance survives slot eviction and clears that find no slot.
- **No Time-Based Snapshot Cache**: `ProviderSetupClientImpl.modelSnapshot` coalesces concurrent requests into one wire flight only when scope, protocol target device id, and coordinator transport generation all match; different wire targets never join each other. Each joined caller's binding is revalidated on completion: a retired-binding caller throws `StateError` and receives no publication, while current-binding targets receive a publication tagged with canonical logical identity (`DeviceConfig.canonicalDeviceKey`). A call after completion issues a fresh request, and explicit `model.refresh`/mutation reads remain authoritative. The snapshot/display-name reuse window lives only in `ProviderModelSnapshotOwner`; catalog ensures reuse an accepted snapshot without freshness revalidation and share the binding-keyed raw flights with thinking ensures. `ProviderRuntimeCubit` reads snapshot and recents independently, preserves a successful snapshot when the recents list fails, applies an authoritative empty snapshot, reloads recents after a manual refresh without a second snapshot read, and falls back to its refresh loop when the initial snapshot read fails. Accepted snapshot authority is qualified by the transport binding key carried by the actual response/publication: a fresh thinking hit or catalog token reuse is served only while a side-effect-free current binding identity (existing endpoint resolution, without connecting or touching delivery presence) equals that accepted key. A mismatch retires authority through the ordered path so the current binding fetches once, a failed lookup installs no key and adds no request, and legacy clients without binding support keep the existing no-key path. Incomplete thinking pairs are rejected before slot mutation or dispatch; a catalog read without a route still loads. Cold New Conversation behavior: the seeded provider UUID resolves to its human name only from the owner display-name map (an unmapped UUID is never shown), the thinking level is projected from the resolved descriptor and admitted in memory only (no preference or draft write), a send during pending resolution omits `thinking_mode` while the header keeps its truthful pending state, a resolved route with no valid native default omits the key, and a user explicit choice is carried.
- **Empty-Snapshot List Fallback**: An accepted snapshot with no display names triggers `ProviderDisplayNameFallback`, the single owner of `provider.instances.list` for this purpose. It deduplicates in-flight lists, validates the exact slot/authority acceptance token after awaiting so cold fallback success and newer-publication/capability-update discard both hold, and suppresses failures (including an empty or blank list) once per accepted snapshot authority until force, invalidation, slot eviction, or an Offline->Online edge. When both thinking recovery and list fallback are eligible, an Online edge records or runs the thinking recovery intent first without arming a pending list flight's immediate post-flight retry and re-evaluates list fallback against the authority it leaves; otherwise it retries just the suppressed or pending list (while a thinking-only consumer starts no list work). Eviction retires fallback suppression bookkeeping while late results remain rejected by the token check. The composer device owner forwards the Offline->Online edge once for every capability shape, including catalog-only composers. Thinking-only ensures never trigger this list request.
- **Name Authority After Setup**: Setup mutations do not publish display names directly. Names resolve from the single accepted owner entry (accepted `model.snapshot` projection, or the empty-snapshot `provider.instances.list` fallback); mutations reach the owner through the same `modelUpdates`/`modelSnapshots` publications and invalidations as every other authority, so stale flights and thinking options retire together while names re-resolve from the next accepted snapshot. Non-forced catalog ensure reuses the accepted projection (including an authoritative empty map after last-instance removal) across catalog remounts until invalidation, eviction, or a separately admitted snapshot; thinking ensure still re-fetches once after snapshot authority is retired.
- **Publication Boundary Safety**: UI navigation, error clearing, auth cancellations, and load errors never publish or wipe existing owner names. Cached names are preserved across failures and transitions; authoritative successful removal of an instance clears its name through the owner entry.
- **Unified Invalidation**: Authoritative `clearDevice`, `onInstanceRemoved`, `invalidateProviderDisplayNames`, persistent publication, and targetless `model.cache_updated` invalidate snapshot and display names together through the owner without cancelling unrelated in-flight usage/support fetches. Retired generations are rejected by ordered acceptance/provenance checks.

### Client Route Thinking Control Refresh Lifecycle

Mounted composer controls (`RouteThinkingModeSelector`) display model-scoped thinking mode options, labels, and defaults. The client synchronizes these controls with daemon model updates without requiring route transitions or application restart:
- **Authoritative Stream Projection**: `ProviderSetupClient.modelUpdates` projects incoming `model.cache_updated` socket events into typed `ModelCacheUpdateEvent` models carrying `providerInstanceId`, `status`, `deviceId`, and optional error details.
- **Terminal Event Admission**: `RouteThinkingModeSelector` subscribes to `modelUpdates` and triggers snapshot revalidation strictly on terminal `updated` events for the active route's provider instance and matching device.
- **Freshness Arbitration**: `RouteThinkingControl.resolveDescriptor` arbitrates between session-stored descriptors and authoritative model snapshots. When an authoritative snapshot provides a differing `capabilityRevision`, reflects control removal (`null`), or reports `unsupported`, the snapshot descriptor takes precedence over same-route session cache.
- **Selection Safety & Invalidation**: When refreshed options invalidate the current selection, selection is repaired visibly to the provider default (`null`); when the selection remains supported, it is retained.
- **Failure & Cross-Scope Isolation**: Terminal `failed` refresh events retain prior validated authority rather than resetting or clearing mounted controls. Events targeting other provider instances or foreign devices are safely ignored.
- **Device Identity Stability**: The selector tracks its loaded snapshot by canonical device key (`DeviceConfig.canonicalDeviceKey`: the non-empty `cloudDeviceId` when known, otherwise the row id), so a merged local row and its cloud alias share one logical identity. Asynchronous snapshot publications match that canonical identity, and model updates are admitted only when the row owns the event's device id (`ownsProviderDeviceId`), so distinct account devices reporting the same hardware id remain isolated.

### Task 55 — Provider account usage limits (Gates A–C)

Provider account limits are instance-scoped account data, separate from both
per-turn token usage and runtime rate-limit recovery. The daemon resolves the
credential owned by the requested `provider_instance_id`; neither Flutter nor
the protocol payload receives an access token, account id, or raw provider
response.

| Command | Response event | Description |
|---|---|---|
| `provider.usage.support` | `provider.usage.support_result` | Returns a Boolean support map for requested instance ids so the client does not hardcode provider capabilities. |
| `provider.usage.get` | `provider.usage.result` | Returns `available`, `unsupported`, `unavailable`, `auth_required`, or `failed` plus a snapshot when available. |

A snapshot carries `provider_instance_id`, `provider_template_id`, `source`,
`fetched_at`, optional plan and safe details, non-negative `available_resets`,
an optional non-negative `applicable_resets`, an optional `reset_credits` list,
and only the windows returned by the adapter. Each reset-credit entry carries
display-safe UTC `expires_at` and optional `granted_at`, plus an optional opaque
`credit_id`; the provider's title, description, reset type, profile id, and
account id never cross the protocol. The `credit_id` exists only so a row's own
action can target that credit: it is never rendered, never placed in a tooltip,
and never written to a log. `available_resets` remains authoritative for the
reset count, while `reset_credits` supplies the per-credit display detail.

The two reset-credit facts come from different ChatGPT documents. The count is
read from `rate_limit_reset_credits.available_count` (plus
`applicable_available_count`) inside `GET /backend-api/wham/usage`; the
per-credit list is a **separate** document, `GET
/backend-api/wham/rate-limit-reset-credits`, requested with the same headers and
only when the count is above zero. That second request is non-fatal: a non-2xx
response, a non-JSON body, or a transport error yields the count-only snapshot
with no rows. `applicable_resets` is omitted when the provider does not report
it, and `0` means credits exist but cannot be applied right now. A credit whose
`expires_at` has already passed is dropped by the adapter even when its `status`
still reads `available`, because it can no longer be spent; the authoritative
count is unaffected, so the Client falls back to the count line. A `reset_credits`
entry without `credit_id` still crosses (an older daemon), and the Client then
keeps the single action instead of offering per-row targets it cannot honour.

Both documents are pinned by reference-derived fixtures,
`agent/test/fixtures/chatgpt_usage_reference_shape.json` and
`agent/test/fixtures/chatgpt_rate_limit_reset_credits_reference_shape.json`, each
carrying a `_fixture_note` provenance header. They are reverse-engineered, not
captured from the user's account, so a live capture still confirms the field
names; a rename drops the rows and degrades to the count-only fallback.

A consumed credit resets one window, not the whole account: the reference
transcript of `POST /wham/rate-limit-reset-credits/consume` reports
`windows_reset=1` while the exhausted 7-day window drops from 100% to 0% and the
5-hour window keeps its used percentage, so a credit must never be described as
resetting both windows.
Version 1 window types are `session`, `weekly`, and `monthly`. Percentages are
normalized to `[0, 100]`, and one side is derived when only used or remaining is
supplied. Missing windows never create placeholders.

Registered adapters are ChatGPT account usage for `openai-codex` and OpenCode Go
usage for `opencode-go`. ChatGPT reads the account backend with the selected
instance's bearer credential and optional account id. OpenCode Go reads its
literal account-usage endpoint with the instance's API key and maps `rolling`,
`weekly`, and `monthly` to Session, Weekly, and Monthly; it exposes no plan name
or reset credits, and the endpoint is not derived from the instance's model base
URL. Adapter, service, and protocol failures do not mutate provider readiness or
prevent model execution.

Flutter owns a projection keyed by `device id + provider_instance_id`. Provider
cards render before capability or usage requests finish. Successful snapshots
are fresh for one minute; after that the existing snapshot remains visible
while a single background refresh runs. There is no polling. Manual Refresh
targets one instance, and device changes, deletion, disposal, superseding
requests, or mismatched instance responses cannot restore stale data. A failed
background refresh preserves the prior snapshot and adds an inline `Retry` or
sign-in message. `auth_required` renders a `Reconnect` action that runs the same
account re-authentication as the instance form (see "Usage status never mutates
the instance lifecycle"). An API-key instance renders `Update API key` instead,
which opens the instance edit form; an OAuth reconnect cannot repair a static
key. Every other failure renders `Retry` as a usage
refresh. Both labels and every usage sentence are localized in `en` and `ar`.

The `Usage & limits` disclosure is absent for unsupported instances. It renders
only returned windows, with the used percentage (derived from the remaining
percentage when only that is sent),
a local relative reset time with a full local timestamp tooltip, and an Updated
footer. Positive reset-credit counts expose the daemon-owned reset flow; zero or
unknown counts do not render a reset action.

### CLI usage read (Task 662)

`provider.usage.read` → `provider.usage.read_result` is an additive daemon
command for the Agent CLI: `sanad session show <id>` with the explicit
enrichment flag and `sanad providers usage <instance-id> [--json]` both consume
it. The existing `provider.usage.get` wire contract and the Client's usage
cubit are unchanged.

- **One bounded live attempt per explicit request.** A monotonic ~3 s deadline
  covers credential resolution, adapter execution, any sequential detail
  request, and body reads. Expiry aborts the attempt-owned transport, no later
  request starts, and a late completion cannot publish. The CLI gateway
  request budget stays above that deadline with response headroom.
- **In-memory last-good cache only.** No SQLite table or persisted snapshot is
  added. The daemon cache stores successful readings only, is bounded
  (64 instances, 4 concurrent attempts), is tagged with the instance's
  `configRevision` and `credentialRevision`, and is validated before serving a
  fallback and before publishing a success. Sequence guards keep an older
  completion from replacing a newer reading; an effective reset, rotation,
  deletion, or cancellation invalidates the pre-reset entry and never revives
  it. A failed read never refreshes age.
- **One allowlisted projection.** `status` (`available`, `unsupported`,
  `not_fetched`), `provider_instance_id`, `provider_template_id`, `source`,
  `fetched_at`, `windows`, `available_resets`, optional `applicable_resets`,
  plus `cached`, `stale`, `age_seconds`, optional `attempt_failure` for a live
  result, and `reason` for `unsupported`. Opaque credit ids, raw bodies,
  headers, account ids, and arbitrary exception text never cross it.
- **Explicit no-data answers.** A template without an adapter answers
  `unsupported` (`no_usage_adapter_for_template`) with zero credential lookup
  and zero network I/O; a deleted or absent instance answers `unsupported`
  (`provider_instance_not_found`) with no fetch and no old data. With no valid
  reading, a failed attempt is `not_fetched` with a typed failure (`timeout`,
  `auth_required`, `unavailable`, `failed`) and no invented age or windows.
- **No new adapters.** Support remains exactly `opencode-go` and
  `openai-codex` in `ProviderUsageRegistry`; usage success or failure never
  changes instance readiness. Plain session status/history, session list, and
  other polling consumers perform zero provider I/O, and an unknown session
  never fetches.

Legacy provider-wide commands (`provider.list`, `provider.list_configured`,
`provider.save_api_key`, `provider.save_custom_endpoint`, `provider.remove`,
`provider.configured_options`, `model.recommended_default`, and
`model.set_default`) are removed from the transport contract in the Plan 29
runtime. New work must use the instance-first commands above.

Additional contract rules:
- The visible client flow is `template -> provider.instance.create -> provider.auth.start/provider.credential.update -> model.refresh/model.snapshot -> provider.runtime_check`. OAuth must not start before the instance UUID exists.
- `provider.auth.start` must reject requests that omit `provider_instance_id`; there is no compatibility fallback to template-keyed OAuth storage.
- `provider.instance.set_default` must reject any instance whose `status` is not `ready`. Its additive optional `default_model` field is applied atomically with the default flag: the provider and the model commit together or neither changes, and the response echoes the stored `default_model`. Agents advertising `supports_atomic_chat_default` on the readiness reads are the only ones a Client may send the pair write to: support is detected before any mutating request, an older Agent (no advertisement, handler ignores `default_model`) receives no write at all, and a missing model echo after a supported write is surfaced as unconfirmed rather than treated as success or followed by fallback writes.
- If a base URL, protocol, or credential revision changes, the instance must demote out of `ready` until a successful cache refresh verifies the current revisions again. For optional-key templates, removing the key demotes to `draft`, not `needs_auth`.
- Templates whose account-auth flow is not implemented yet must be omitted by `ProviderCatalogService` itself so CLI and client stay consistent.
- `get_capabilities` must not double as provider-model discovery. A fresh install with no provider instances must still answer `capabilities` successfully; model catalogs come only from `model.snapshot`, `model.refresh`, `model.options`, and readiness/setup commands.

### Task 43 — Provider-aware thinking controls (Gates A–C)

Device capabilities advertise whether the client understands model-scoped thinking
controls, not the selectable values themselves:

- `supports_thinking_mode_change`: device understands the thinking selector contract.
- `thinking_mode_source`: `model` when options come from the active model snapshot; legacy agents omit this field and clients treat `thinking_modes_list` as authoritative.
- `thinking_modes_list`: retained for backward compatibility only. Current agents emit an empty list when `thinking_mode_source` is `model`.

Each model entry in `model.snapshot_result.instances[].models[]` is a bounded client projection of the cached model. The cache keeps the provider's raw `/models` record (`model_metadata`) for Agent-side capability derivation, but the snapshot never relays it: on an aggregator catalog it made up most of the payload and stalled later replies on the relayed cloud path. Entries may include:

- `supports_reasoning_output`: whether the model may emit reasoning output.
- `input_kinds` (Task 1430, additive): one map keyed by input-kind wire name (`image`, `pdf`, `audio`, `video`) holding a `bool` per kind with evidence — `true` when the model takes that kind, `false` when it does not. The Agent answers from the same `RouteCapabilityResolver` resolution the engine uses at turn admission (user `model_capabilities` override, curated declaration, the cached entry's endpoint metadata, then the models.dev catalog `modalities.input`), computed synchronously from the metadata already held; it never guesses from the model name and makes no network request per model. A kind with no evidence is absent from the map, and when no kind has evidence the whole `input_kinds` field is absent — an older Agent likewise omits it, and the Client reads absence as unknown. A future kind sits beside `image` in the same map with no shape change.
- `thinking_control`: descriptor with `status` (`supported` | `unsupported` | `unknown`), optional `kind`, ordered `options[]` (`id`, English `label`, `is_off`, `is_provider_default`, optional `budget_tokens`), `default_option_id`, `capability_revision`, and `source`.
  - `budget_tokens` is an optional positive integer carried only by an option that is genuinely a token budget; it states the effective token count the exact route resolves for that option and is absent for Off, for effort/level/toggle options, and whenever the count is unknown. It is additive and independent of selection identity, so clients may disclose an effective budget without inventing one. Anthropic and Gemini budget options take it from the owning catalog's own budget resolution, and a declared `anthropic_budget` or `google_thinking` endpoint option takes it from its validated declared value. A disclosed count is a whole positive integer: a fractional, non-finite or otherwise malformed value is treated as unavailable rather than truncated, rounded or allowed to fail the metadata round-trip, so a malformed peer value never becomes a fabricated budget.
  - `default_option_id` and `is_provider_default` are native-default metadata only. An omitted, cleared or whitespace-only selection stays provider default by omission and emits no request field; a documented default is dispatched only when it is actually selected, and an unknown native default stays unknown. A Client may admit such a known native default as an ordinary explicit selection through its own composer selection path, which is then an ordinary explicit selection on this wire; the daemon still forces no default on its own.

Session payloads may also include `thinking_control` for the active route when the daemon can resolve it from the current model cache revision. Clients must ignore a route descriptor when its `capability_revision` or `route_revision` does not match the active route (Gate D).

Aggregator templates such as OpenRouter carry the `aggregator_upstream` wire label: the chat-completions adapter emits OpenRouter's nested `reasoning` object instead of top-level `reasoning_effort`. Capability follows the layered authority (§2.3): a finite effort set declared by the gateway's own model metadata is authoritative for that exact route; an unusable declaration publishes explicit `unknown` route-control evidence; otherwise the `openrouter` models.dev entry or `unknown` applies. No budget choice or default is invented. See [OpenRouter Reasoning Discovery QA](../qa_maintenance/openrouter_reasoning_discovery_qa.md).

Gemini templates carry the `google_thinking` wire label: level selections map to `extra_body.google.thinking_config.thinking_level`, declared budgets to `thinking_budget`, and the adapter never mixes those shapes with top-level `reasoning_effort`. A declared `0` budget remains Off and carries no `budget_tokens`.

DeepSeek and ZAI templates carry the `deepseek_thinking` / `zai_thinking` wire labels. The declared `native_toggle_effort` wire carries the same envelope on every native/partner Chat route (OpenCode Go included): effort selections also enable thinking (`thinking: {type: enabled}` plus `reasoning_effort`), and Off sends `thinking: {type: disabled}` ([DeepSeek thinking](https://api-docs.deepseek.com/guides/thinking_mode)). Which options exist comes only from the five-layer authority (§2.3). For DeepSeek and GLM models that is normally the shipped defaults.

The Kimi Moonshot template carries the `kimi_thinking` wire label (generic Chat codec: `reasoning_effort` for efforts, `thinking: {type: enabled/disabled}` for a toggle). Its controls come from the five-layer authority: provider-reported `/models` metadata first (for example `kimi-for-coding` reporting `think_efforts` `low/high/max` default `max` with thinking type `only`), then shipped defaults (`kimi-k3` `low/high/max` default `max`, `kimi-k2.6` toggle default `on`), then models.dev.

OpenCode Go routes take controls from the five-layer authority. Shipped defaults restore the pre-regression families: DeepSeek `off/low/high/max` default `high`, GLM, Kimi and Grok. The `opencode-go` models.dev vendor entry answers for models without a shipped record, for example `gpt-6-luna` effort `none…max` and `claude-haiku-5-5` toggle plus effort. `supports_reasoning_output` alone never proves request-time control support. An unselected or cleared choice resolves to `UseProviderDefault()`. Models the catalog serves on Responses or Messages resolve their controls on that wire (see [Per-model catalog wire](#per-model-catalog-wire-task-120)): `gpt-6-luna` effort becomes `reasoning.effort`, and `claude-haiku-5-5` effort becomes Anthropic adaptive effort. A bare models.dev toggle has no Messages representation, so for example `minimax-m3` stays `unknown` and dispatches with the provider default.

A turn `thinking_mode` that equals the session preference persisted before the turn (for example the value a Client sent with `create_session` and repeats on the first `think`) is a carried-over preference, not a fresh explicit choice. When the target route reports a set that does not offer it, the daemon admits the turn with provider default and records the route-scoped correction instead of rejecting it. A fresh explicit value is clamped to the nearest lower offered level, or rejected before any provider request when none exists. On an `unknown` route any value passes through and no thinking field is sent.

`update_session_preferences` may update provider/model and `thinking_mode` together or update thinking alone. New clients send the canonical `provider_instance_id`; the daemon also accepts legacy `provider_id` input for compatibility but does not require both. Presence of `thinking_mode` is significant: a non-empty value persists the normalized selection, while an empty or null value clears it and the resulting session event includes `thinking_mode: null`. Omitting the key leaves the stored thinking selection unchanged.

### Provider Thinking Controls Coverage Matrix

The static 16-template coverage table from Task 43 and the Plan 77 exact-model catalogs are superseded by the layered capability authority (settings → provider-reported → models.dev → unknown). Wire serialization is governed by the route template and API mode.

For the shipped-kind wire matrix and the layered capability authority, see [§2.3 Layered Thinking Capability Authority & Route Wire](#23-layered-thinking-capability-authority--route-wire).

### Provisional setup ownership (Task 57)

The client wizard records the UUID returned by the first `provider.instance.create` as `provisionalInstanceId`. Back keeps that identity and local details, including the in-memory credential input, and a later Continue updates the same row rather than creating another instance. The credential input remains controller-owned memory and must not enter logs or Equatable string output.

Cancel after creation requires explicit `Discard provider setup?` confirmation. Confirmation cancels any active auth session and sends `provider.instance.remove` only for `provisionalInstanceId`; an instance selected for Edit can never become the discard target. If removal fails, the client reloads authoritative instances and presents the draft in the configured list with a safe error rather than hiding the orphan. Successful readiness clears provisional ownership and local draft input.

### Client mutation and model-discovery projection (Task 57)

Provider metadata, credential, default-model, Test, Make Default, Delete, and reconnect requests retain their owning screen or provider card while pending. The client tracks the operation against the selected step or `provider_instance_id`; it does not use a global saving state that temporarily hides configured instances. Editing an existing instance sends mutable metadata only: Display Name and auto-failover plus an explicit credential action. Base URL and Protocol remain visible connection identity but are omitted from Edit mutations. Flutter formats canonical protocol ids for display in both Add and Edit (`openai_compatible` → `OpenAI API Compatible`, `anthropic_compatible` → `Anthropic API Compatible`) without changing the wire value.

Model discovery is projected as `loading`, `loaded`, `failed`, or `manual`. A successful `model.refresh` followed by an instance snapshot with discovered models enters `loaded`. Refresh failure or an empty instance result enters `failed` with user-safe text. Template fallback names may be presented as `Cached suggestions` but do not change the failed status, select a model, or satisfy readiness. `Retry` refreshes the same instance UUID. `Add Model` enters manual mode, and only `Confirm Model` sends `provider.instance.update(default_model)` followed by `model.recent.record`; a failed save preserves the manual identifier for correction or retry.

OAuth browser-launch truth is client-owned presentation state. Device Code attempts one automatic external launch after the auth session arrives and records the launcher's boolean result. The canonical `user_code` is always accompanied by a copy action that copies the exact value and reports success or failure through the client's global Toast system; provider setup must not introduce a SnackBar. Only a successful launch result enables copy stating that the page opened and changes the action to `Re-open verification page`; absent, invalid, failed, or throwing launchers retain `Open verification page` with recovery text. OAuth Back cancels polling/session but retains the provisional instance, while confirmed Cancel also applies provisional discard. Reconnect of an existing instance never assigns provisional ownership.

### Fail-closed routing

Implicit routing (no `provider_instance_id` in the turn/session) resolves the
**default instance only**. There is **no fallback to the first instance** when no
default is set — the runtime throws a clear error instead. A missing or deleted
default never silently routes a request through an unrelated account (Plan 29
§3.10, criterion 13/24).

The CLI's implicit route (`sanad run`/REPL without `--provider`/`--model`) reads
that same authority through `ProviderReadinessService.newConversationRoute`: the
default instance and its selected model. `.env` (`ACTIVE_PROVIDER`/`LLM_MODEL`)
never overrides it, and a missing instance or model is a plain error naming it,
never the first provider row or the first cached model. A lone `--provider`
keeps that provider and takes its selected model; a lone `--model` keeps the
default instance and validates the model on it. `--thinking-mode` is the only
thinking override: its absence keeps the route's provider default, the same
value an untouched app conversation sends.

### Route input-kind capability evidence

`RouteCapabilityResolver` resolves one route model's input kinds — image, PDF,
audio and video — through one owner (`ModelInputKinds`), each kind known-true,
known-false or unknown. Precedence is per kind: `override`
(`model_capabilities.<exact-model-id>.supports_image_input`,
`supports_pdf_input`, `supports_audio_input`, `supports_video_input` in
`$SANAD_HOME/config.yaml`), then `curated` (an exact-model declaration
supplied to the resolver; none ship yet), then
`endpoint_metadata` (the instance's cached `/models` entry for that exact
normalized id, accepted only while its `config_revision`/`credential_revision`
still match the instance), then `catalog` (the exact model's models.dev /
account catalog `modalities.input`, resolved by model identity across catalog
namespaces), then `unknown`. `evidenceSource` on the image profile names the
tier that answered image. Declared lists share one grammar
(`agent/lib/core/models/modality_declaration.dart`): `image` or any
`image/<subtype>` token declares image input, `pdf`/`application/pdf` PDF,
`audio` or `audio/<subtype>` audio, and `video` or `video/<subtype>` video
(case-insensitively). A valid complete list that omits a kind is known-false
for that kind, even when it names other non-text kinds. Missing or malformed
lists, or a wildcard without an explicit match, leave the kind unestablished
and defer to the next evidence. For PDF, audio and video the endpoint must
name input modalities; generic capability flags and undirected descriptors
are not input declarations. `architecture.modality` with an arrow is read
on the input side only, so `text->image` never grants image input. No resolved kind is persisted — the
answers are recomputed from cached raw declarations at every resolve — so a
corrected parser takes effect on the next resolve without invalidating the
model cache.

A PDF is never sent as a file part: by owner decision only pictures leave with
their content, and every other file travels as a `file://` link (746f is not
planned). A known-true PDF answer therefore informs display only. The Client
model-list projection carries no input-kind field yet; that belongs to the badge
part (746e G2).

### Live default adapter resolution

On a fresh install with no provider configured, default adapter resolution
returns a `MissingProviderAdapter`. This safe fallback fails lazily on an LLM
operation instead of preventing daemon startup. Dependency composition registers
this compatibility binding as a factory backed by
`AgentRuntimeService.defaultAdapter()`, so resolving it before onboarding cannot
freeze the missing adapter for the rest of the process.

`AgentRuntimeService` remains the adapter cache owner. Real provider adapters are
still reused by route signature, while each dependency lookup re-evaluates the
current default instance. Provider mutations clear that runtime-owned cache
through the explicitly injected service; protocol handlers do not inspect or
reset the dependency container.

Shared context services remain provider-neutral. `AgentRunner._streamNextResponse`
and `_generateResponse` resolve the current turn route for each model call.
Title generation likewise resolves its fallback route from `AgentRuntimeService`
at call time. Together these boundaries allow the first post-onboarding turn and
background title work to use the newly configured provider without a daemon
restart.

## configured vs runtime_ready

- `configured`: Setup data exists (a key, a token, or a local endpoint).
- `runtime_ready`: The resolver can produce a usable credential + model right now.

This separation catches: expired OAuth tokens, missing model selection, active provider pointing to a removed provider, and legacy `.env`-only tokens that never completed OAuth.

## openai-codex Migration

The legacy `CHATGPT_SESSION_TOKEN` in `.env` is no longer treated as a complete OAuth session. The `ProviderAuthSessionService` runs the device-code flow and stores access + refresh token + expiry in `provider_auth.json`. The `ProviderCredentialResolver` refreshes expired tokens or surfaces `relogin_required`. `CodexResponsesAdapter` remains reusable, but its credential source is the resolver, not raw `.env`.

### Responses continuity

Responses-compatible adapters use `store: false` and preserve only the opaque
provider state required to continue a turn, separately from user-visible
reasoning. Requests explicitly include encrypted reasoning output. Encrypted
reasoning and safe assistant message items are replayed from durable message
history only by the adapter that owns their namespace, and endpoint-sealed
state must not be sent to a different issuer. Reasoning item IDs are retained
only for local deduplication and are omitted from wire input under `store:false`.
The runtime does not use
`previous_response_id` as its continuity contract; adding server-side response
threading requires a separate endpoint-compatibility decision and tests.

Sync responses and terminal SSE responses pass through the same normalizer.
The stream accumulator handles typed text, reasoning, output-item, function
argument, usage, completed, incomplete, failed, and cancelled events without
assuming that network chunks align with SSE lines.

Visible reasoning summary deltas are projected to canonical `thought_stream`
events independently from final-answer text. A tool-loop response may contain
reasoning plus structured tool calls and no ordinary commentary text; clients
must still receive the reasoning progress, while the terminal `final_answer`
contains only accumulated output text.

The same reasoning remains on persisted assistant messages. Session-history
reconstruction projects it back to canonical `thought` events before the
matching tool calls or final answer, so reopening a session preserves the
reasoning timeline without duplicating identical assistant content.

An `incomplete` terminal classification triggers at most three semantic
continuations inside the same turn. This budget is separate from HTTP/network
retries and remains shared across tool-loop calls in that turn. If the limit is
exhausted, the last durable assistant message remains explicitly incomplete.

Leaked textual tool-call markup in a no-tool assistant response is classified
as incomplete by one shared adapter owner used by both Responses and Chat
routes. The conservative patterns are the Codex/Harmony
`to=functions.<name>` boundary form, a Codex-CLI shell-JSON call only after an
action lead-in line, and the recorded DeepSeek DSML complete `invoke` opening
tag with a `name` attribute (a lone or prose-only opener is not a leak);
fenced, inline, smart-quoted, straight-quoted, and Markdown blockquoted
mentions remain ordinary content. Streamed
content is staged from the first ambiguous candidate derived from the same
pattern grammar until the final wire call list is known, so leaked bytes never reach the user, non-leak text is released
unchanged, and a leaked response clears its visible text and drops provider
message items so the leaked text is never replayed. A leaked response gets at
most one leak re-request per top-level turn from clean history with an
outbound-only structured-call instruction (independent of the three ordinary
incomplete continuations); a further leak raises the typed `turn_failed` path
with a markup-free manual retry cause and no transport recovery. Only
structured wire tool calls execute.

If an endpoint rejects replayed reasoning with `invalid_encrypted_content`, the
adapter marks it as provider-state rejection only when encrypted replay was
present on the failed wire request. The runtime may then remove only the
rejected reasoning key for the matching namespace and issuer, persist the
sanitized history, and retry once. Safe assistant items and state belonging to
another endpoint remain untouched. Endpoint-specific schema transformations,
including xAI slash-enum sanitization, stay inside the Responses provider
policy rather than the shared OpenAI adapter.

HTTP 500/502/503 responses are not rate limits merely because their body names
an upstream or gateway. Connection-reset signals such as `upstream connect
error`, `disconnect/reset`, or `remote connection failure` classify as
`networkError`, and so does a connection that ends during the TLS handshake
(`Connection terminated during handshake`). A certificate failure is also a
handshake exception but stays permanent: `CERTIFICATE_VERIFY_FAILED` and the
certificate descriptions classify as `tlsCertificate`, never as a retryable
network error. `upstreamRateLimit` requires an explicit throttling signal such
as `rate limit`, `too many requests`, `request limit`, or a trusted reset hint.

Before the first provider stream event, a transient `networkError` permits two
automatic retries after the initial request. Recovery applies short exponential
backoff plus jitter, and each Codex transport attempt owns a fresh HTTP client.
Any reasoning, metadata, content, or tool event closes this transparent-retry
window. If the three total attempts fail, the runtime emits the normal blocked
network notice; it does not reinterpret the failure as a rate limit. A
Responses stream `error` event is raised as the same `LlmHttpException` an HTTP
failure uses (status 200, the structured event as body), so stream errors reach
the same classifier and notice copy instead of a second error parser.

A tool call whose `arguments` are not a JSON object is not a provider failure.
Every adapter decodes through one owner and keeps the call with empty
arguments and a parse error that names the tool only, never the raw text
(which can hold secrets): Chat and Responses text arguments, Anthropic
`input` and streamed `partial_json`, Ollama `arguments`, and Gemini Live voice
`args`. A tool_use start block that already carries `input` seeds the call's
arguments, while a start-block input that is not a JSON object or a
`partial_json` delta that is not a string keeps the call as malformed instead
of letting it execute as an empty, valid one; a tool_use with neither is a
genuine no-arguments call. The tool layer answers it with an `invalid_input`
error result before
any permission request or execution, publishes one terminal error event for it,
runs the other calls of the batch normally, and the same turn continues; replay
to the provider encodes the arguments as `{}`. Empty argument text means "no
arguments" only where the protocol says so: OpenAI Chat Completions
`arguments: ""` and the Anthropic streamed `partial_json` empty buffer. A
missing/null structured value (`input`, `args`) is also no arguments, while
Responses requires `{}` and treats empty text as malformed. A local
`FormatException` from our own code is never classified as a provider reason
nor shown as the provider's words. A provider answer that cannot be decoded
(HTTP 200 HTML, truncated body, broken SSE line, or bytes that are not valid
UTF-8) is raised as `ProviderPayloadDecodeException` and keeps the
classification and retry it had
before: only an exception raised by our own code is a local failure, and a real
transport failure (socket, timeout, connection closed) keeps its text
classification too.

### Chat Completions reasoning continuity

OpenAI-compatible Chat Completions endpoints may return structured
`reasoning_details` or `reasoning_content` needed across a tool loop. Sanad
persists those fields as opaque provider state, separately from user-visible
reasoning, and replays them only when the issuer composed from provider
instance, protocol, and normalized endpoint matches the active connection
**and** the recorded producing model equals the destination model. A provider,
endpoint or model switch drops this wire state from the next payload while
retaining the ordinary assistant text and tool-call/result pairs.

### Per-request provider-compatible projection (Task 116)

Canonical history is never rewritten for a destination. Every request (sync,
stream, wire measurement and the compaction summarizer share the request
builder) projects the same history for its own route, so X→Y→X switches,
restarts and compacted tails need no reset.

- **Recorded provenance (D1).** Every Chat tool-call response carries typed
  state in namespace `openai_chat_completions`, even without reasoning. The
  additive `data` keys are `issuer_model` (resolved model) and
  `reasoning_field` (`string`, `null` or `absent`, as received; stream deltas
  fold so any string wins, then an explicit null). The issuer string and the
  existing `reasoning_content`/`reasoning_details` keys are unchanged; no
  database column changes.
- **Same-model replay (D2).** Reasoning and opaque state replay only to the
  same instance, protocol, endpoint and model. Legacy state without
  `issuer_model` uses `metadata.context_usage.model_id`, then
  `metadata.model`; with neither it is foreign. This closes cross-model leaks
  on one aggregator instance (for example Kimi or GLM reasoning reaching
  DeepSeek on OpenCode Go).
- **Route echo policy (D3).** The destination's exact models.dev entry
  `interleaved.field` selects the policy. Same route sends exactly what was
  recorded when reasoning text was produced (including `""`). On an
  echo-required route declaring `reasoning_content` in thinking mode, same-route
  assistant tool turns whose producer delivered no reasoning string or an
  explicit null replay the provider's zero-reasoning shape `""`
  (`ReplayDecision.emptyString` for `sameRouteAbsent` and `sameRouteNull`, Task
  131), satisfying the provider's thinking-mode protocol without fabricating
  reasoning text. Plain assistant text turns, requests with thinking explicitly
  disabled, strict routes without an echo declaration, and foreign or unrecorded
  tool turns are never padded or relabelled (`asRecorded`). Probe outcome cells
  default in `ChatReasoningReplayPolicy.defaultDecisions` or exact
  `<models.dev vendor>/<model>` entries in `routeOverrides`. Thinking explicitly
  off never rejects and sends only recorded content.
- **Safe rejection (D4).** A history with no truthful representation raises
  `ProviderHistoryProjectionException` before any HTTP call, carrying only the
  route, a closed reason code (`foreign_tool_turn_requires_reasoning`,
  `same_route_reasoning_unrecoverable`, `unpaired_tool_call`) and an affected
  count. The runner reports one blocked `invalid_request` notice ("Conversation
  history not supported by this model") with no failover, retry, thinking
  change or history change. The message never suggests compaction because the
  summarizer replays the same history. Wire measurement projects as recorded
  and never raises, so preflight pressure stays a real estimate; dispatch and
  the summarizer enforce. Notice text is Agent-authored English like the
  sibling image and thinking-option notices; Client localization of these
  titles is not yet keyed.
- **Anthropic (D5).** Signed `thinking` blocks (with `signature`, including
  streamed `signature_delta`) and `redacted_thinking` blocks are captured in
  namespace `anthropic_messages` with the same issuer shape plus
  `issuer_model`, and replay first in the assistant content only to that exact
  issuer and model. Unsigned thinking is visible reasoning only. A `tool_use`
  without a matching `tool_result` is no longer stripped: the request fails
  closed with `unpaired_tool_call`.
- **Other families (D6).** Native Ollama emits only portable fields; Codex
  Responses replays only its own issuer's `reasoning_items`; strict Chat routes
  receive no reasoning keys from foreign history. Codex reasoning items are not
  yet model-stamped: cross-model rejection on one Codex instance is unevidenced
  and remains a recorded gap. Since Task 120 the gap also covers OpenCode Go
  Responses models (for example `gpt-6-luna` and `grok-4.7`), which share one
  Responses issuer; a rejected replay takes the bounded
  `invalid_encrypted_content` recovery.

Task 120 keeps the Chat issuer string byte-identical for unchanged routes, so
no issuer-equivalence set exists. A model that moves to another wire mints a
new issuer, and its older Chat history is foreign under this projection.

### OpenCode Zen (cards 765, 828)

`opencode-zen` is OpenCode's pay-per-use service beside Go's monthly plan. It
exists only as an instance the user adds with a key in the provider secret
store. Its template sets `genericEnvFallback: false`, so no `.env` value,
`ACTIVE_PROVIDER`, `LLM_*` field, legacy `model.options` read or legacy save
gives it a key, address or model.

- **Instance address:** exactly `https://opencode.ai/inference/openai/v1` on the
  OpenAI-compatible protocol. Any other address or protocol is refused
  (`invalid_base_url`) on create, edit, key save, catalog read and turn.
- **Redirects:** a request that carries Zen's key follows none, same origin
  included. Serper web search also disables redirects; other provider routes keep the shared credential redirect rule.
- **Wires:** Chat (`POST {base}/chat/completions`) and Responses
  (`POST {base}/responses`, bearer key) on the instance address, and Messages
  (`POST https://opencode.ai/inference/anthropic/v1/messages`, bearer key).
  The key goes to these two bases only. The adapters are the ones in the table
  below, and thinking controls follow the same wire.
- **Models:** `ProviderZenPolicy.decide` is the one
  decision; the picker, CLI lists, default create and update, `set_default`,
  the snapshot's default and recents, `model.recent.list`, failover and turn
  admission ask it. Its input is the instance's cached model rows, with ids
  normalized, plus the exact models.dev entry; it returns the wire that the
  route uses, and Zen does not opt in to the per-model catalog wire below.
- **Evidence:** a row that declares type `chat` and one of `chat-completions`,
  `responses` or `messages`; a models.dev entry on `@ai-sdk/openai-compatible`
  (or with no package), `@ai-sdk/openai` or `@ai-sdk/anthropic`; or a built-in
  Chat preset (`deepseek-v4.1-flash`, `kimi-k3`, `minimax-m3`) admits a model
  on that wire. All evidence must name the same wire and its exact base.
  Evidence that disagrees, or another wire, type or address, refuses it, and so does
  a `-free` id or no evidence at all. A refused choice or turn fails before
  transport with `model_not_chat`. Reading the catalog needs no model.
- Models on any other wire (for example Google) are not offered.

Sources (read 2026-12-31):
[Console models](https://opencode.ai/docs/console/models/),
[harness base URLs](https://opencode.ai/docs/console/harnesses),
[models.dev](https://models.dev/api.json) (`opencode` entry).

### Per-model catalog wire (Task 120)

A template opts in with `catalogModelWire` (only `opencode-go` today). For an
opted-in, non-custom instance, `ProviderModelWire` reads the serving vendor's
exact hydrated models.dev entry, with no I/O, and maps its `provider.npm`:

| `provider.npm` | Wire | Adapter | Issuer |
| --- | --- | --- | --- |
| `@ai-sdk/openai` | Responses (`codex_responses`) | `CodexResponsesAdapter` (bearer key, `POST {api}/responses`) | `<instance>\|codex_responses\|<api>` |
| `@ai-sdk/anthropic` | Messages (`anthropic_messages`) | `BaseAnthropicAdapter` (`x-api-key`, `POST {api}/messages`) | `<instance>\|anthropic_compatible\|<api>` |
| anything else, or absent | the instance's configured wire | unchanged | unchanged |

- The base URL is the entry's own `provider.api` (https only). If either the
  package or `provider.api` is missing, the model keeps the configured wire
  and base URL. There is no guessed endpoint, no model-name table, no provider
  substitution and no credential copying; the instance key and headers are
  reused.
- Chat-served models keep the configured base (for OpenCode Go the template's
  `https://opencode.ai/inference/go/openai/v1`). Their issuer and wire stay
  byte-identical.
- `AgentRuntimeService.resolveSignature` freezes the result into
  `RouteSignature`: `protocol`, `normalizedBaseUrl` and the additive `apiMode`
  (`null` for the configured wire). The adapter cache key, `_buildAdapter`
  (via `ProviderProfile.withRouteWire`), compaction measurement and summarizer
  (`adapterFor(routeSignature)`), and request dumps (the adapter's real URL)
  all follow from the signature. The compaction route is persisted with an
  additive nullable `api_mode` column. The wire proof adds `api_mode` only when
  it is set, so existing proofs stay valid.
- Thinking authority sees the same wire. `ThinkingCapabilityAssembler.routeInstance`
  views the instance through the model's catalog wire before
  `ThinkingRoutePolicy.apiModeFor`, `policyIdFor`, `isWireCompatible` and
  `ModelsDevThinkingWire.forRoute` run, and `ThinkingSelectionResolver`
  validates on that view. The view is transient and is never persisted.
- Image capability stays model-identity based (the route capability resolver
  is unchanged); the Responses and Messages adapters declare native image tool
  results.
- A catalog that is not yet hydrated resolves no override, so the model
  dispatches on the configured wire until the catalog loads.
Chat Completions sync and stream share the same request fields and terminal
classification; stream-only flags are the only payload difference.

Terminal classification is persisted on assistant history together with
opaque provider state. A state-only assistant response remains durable even
without visible content or reasoning, and recovery code removes replay state
through an explicit clear operation rather than a null/unchanged ambiguity.

## Client Integration (Plan 19 Phases C–E)

The Flutter client consumes these commands through `ProviderSetupClient` (`sanad-client/lib/features/provider_setup/`), a transport-agnostic data-layer client that resolves the socket via `DeviceConnectionCoordinator` (local daemon when `agent` is null, cloud device otherwise).

- **Onboarding gate:** `OnboardingSetupScreen` calls `provider.runtime_check` after the local daemon connects. If not ready, it embeds the three-step Add provider steps inline instead of navigating home. The user reaches Home only when the runtime reports ready **and** a ready chat-enabled instance exists (a transcription-only provider never ends first start; an older Agent that declares no abilities is trusted on the runtime verdict alone). Closing the steps without a ready chat provider restarts them at the pick step — there is no entry into the app without a provider and no dead end. The ready result carries the authoritative active provider-instance id and model into Home.
- **Selected-device gate:** after `/home` is already open, switching the active device must re-run `provider.runtime_check` against that selected device. If the device is connected but not ready, the client must block normal chat usage with a reusable provider setup gate for that device.
- **Composer initialization:** a successful readiness result initializes the composer from `active_provider` plus `active_model` only when both client selections are empty. Existing or partial user intent is not replaced during ordinary startup. Completing the forced first-provider setup gate replaces any stale client route with the authoritative ready provider/model pair. The client persists the pair under stable device-scoped route keys and in the New Conversation draft before relying on the current Home widget lifecycle, so route replacement cannot discard a late readiness response. An empty draft snapshot is absence of saved context and must not clear an initialized route.
- **Dismiss affordance:** forced provider-setup gates may expose a close/dismiss control so users can continue to Home without getting trapped. Dismissing is a UI affordance only; normal composer submission remains blocked until both provider and model are selected.
- **Reusable flow:** the three-step Add provider flow (`AddProviderFlow`) is the public entry point, driven by the same `ProviderSetupCubit` / `ProviderSetupState`. Hosts embed it inline (desktop onboarding card, phone provider-setup gate overlay) or host its steps in dialogs (Settings manage page: the device-code/loopback sign-in view for account relink, the last Done step for a model change) without rewriting the controller/state. Every account relink — first start or Settings — opens these steps or the sign-in view inside them.
- **Responsive embedding:** when a host gives the Add provider steps a bounded height, they supply their own vertical scrolling and fill the available viewport. In an unbounded Settings page, the outer page scroll remains the scroll owner so the provider content does not impose a fixed height or create a competing nested scroll area.
- **Dismiss ownership:** host overlays/dialogs own the close button placement. The reusable provider setup content should not place modal-close chrome inside the flow body itself.
- **No hardcoded providers:** the picker renders whatever `provider.templates.list` and `provider.instances.list` return from the agent.

## Missing Provider Runtime Fallback

The daemon must not crash during startup, DI resolution, or route bootstrap when no default/ready provider instance exists. `AgentRuntimeService` now degrades to a lazy error adapter in that state:

- startup succeeds even with zero providers
- capability/readiness queries continue to work
- the first real LLM call fails with a normal request error carrying the missing-provider message

This keeps non-composer callers safe at the runtime boundary. In the Flutter composer, a skipped setup is rejected before session creation with an actionable provider/model selection message.

## CLI Integration (Plan 19 Phase D)

`sanad setup` is now an interface over the same provider runtime services (`CliProviderSetup` in `sanad-agent/agent/lib/core/setup/cli_provider_setup.dart`), so the CLI and the Flutter UI share one source of truth. CLI model discovery must write through `ProviderModelCacheService`, and CLI model picks must record through `RecentModelSelectionService`, so cached models and recent picks are shared with the Flutter client.

| Subcommand | Behavior |
|---|---|
| `sanad setup` | Interactive wizard: catalog → authenticate (API key / custom endpoint / device-code OAuth) → model selection → readiness check. |
| `sanad setup list` | Lists every supported provider with its auth flow and state; marks the active provider. |
| `sanad setup status` | Prints `setup_status` and `runtime_check` results, including the sanitized discovery cause as `reason` and `discovery_error` when the default instance is not ready. `--json` emits the readiness map with `active_provider_name`, `active_provider_status`, and `discovery_error`. The subcommand reaches `SetupStatusCommand` and `CliProviderSetup` directly: only the bare `sanad setup` wizard is delegated to the injected interactive entry point, so `--json` can never fall back to the wizard banner. |
| `sanad providers` | Prints one line per instance (`name`, `template`, `STATUS`) plus an indented `Discovery error: <reason> from <endpoint>` line and `Models: unverified fallback list` when the stored list is a preset fallback. `--json` emits `{providers: [{id, template_id, display_name, protocol, auth_method, base_url, default_model, status, is_default, discovery_error, model_cache}], default_provider_id}`. Every additive nullable field is always present — `base_url: null`, `default_model: null`, `discovery_error: null`, `model_cache: null` — so a JSON consumer never guards a missing key, and the readiness map follows the same rule for `active_provider`, `active_model`, `reason`, and `discovery_error`. |
| `sanad setup remove <id>` | Removes a single provider's settings and credentials. |

The legacy `runCodexDeviceCodeFlow` and `fetchModelsFromApi` helpers remain for backward compatibility, but the wizard now uses `ProviderAuthSessionService` and `ModelOptionsService`.

## Runtime Recovery & Provider Rate Limits (Plan 30)

The agent owns a general recovery layer that surfaces runtime problems (rate
limits, network errors, billing, provider overload) to every open client on a
session instead of failing silently or scattering raw error text into the
conversation. The agent is the single source of truth: the UI sends commands
and waits for a fresh event before changing its visual state.

### Provider request interruption (Plan 50b)

Each provider turn receives the active `RunCancellationScope` through
`LLMRequestOptions`. Production adapters (`BaseOpenAIAdapter`,
`BaseAnthropicAdapter`, `CodexResponsesAdapter`, `OllamaAdapter`) issue HTTP
through `ProviderRequestTransport`:

- When a cancellation scope is attached, the transport owns a request-scoped
  HTTP client and registers cleanup on that scope. Closing the client aborts
  connect/send and ends SSE reads without closing an adapter-shared client used
  by another run.
- `ProviderRequestCancelledException` is typed separately from network/HTTP
  failures. `AgentRunner` maps it to `RuntimeRecoveryCancelled` and must not
  start retry/failover.
- Watchdog defaults live in `ProviderWatchdogConfig` (connect, first-byte, and
  stream-idle bounds, plus an optional total bound). First-byte and idle
  expiry fail the stream with `TimeoutException` and cancel its upstream
  subscription; they never masquerade as a successful end-of-stream. The
  optional total deadline spans connect and streaming rather than restarting
  for each phase. A timeout is not treated as proof of cleanup by itself.
- Rate-limit waits observe `RunCancellationScope.whenCancelled` in addition to
  the recovery cancel token, so Stop aborts a wait without inventing a network
  notice.

See also `docs/technical/run_cancellation_and_process_ownership.md`.

### Per-instance rate limit

Every `ProviderInstance` carries two Plan 30 fields:

| Field | Type | Default | Meaning |
|---|---|---|---|
| `requests_per_minute` | int | `0` | Compatibility field retained in storage and protocol; `0` = unlimited. |
| `allow_auto_failover` | bool | `true` | Whether this instance may be selected automatically when another fails. |

Task 57 makes local provider rate limiting dormant without deleting its schema,
DTOs, notices, or limiter implementation. Every template advertises
`defaultRequestsPerMinute = 0`; instance creation and metadata updates normalize
legacy `requests_per_minute` input to `0`, and database initialization upgrades
existing non-zero rows to `0`. Flutter does not expose or send this field. This
preserves wire/storage compatibility while ensuring no hidden throttling is
applied.

`allow_auto_failover` remains editable through the existing
`provider.instance.create` and `provider.instance.update` commands. Flutter
shows this control continuously in Add and Edit rather than hiding it behind an
Advanced disclosure, warns that enabling it allows automatic selection after
another provider fails, and colors the enabled switch with the warning/error
color. It does not bump `config_revision` because it does not invalidate adapter
or model caches.

### Runtime notice events (agent → clients)

| Event | Payload highlights | When |
|---|---|---|
| `session.runtime_notice` | `status` (`waiting` \| `blocked` \| `resuming` \| `cleared` \| `fatal`), `reason` (snake_case), `title`, `message`, `provider_instance_id?`, `resume_at?`, `retry_after_ms?`, `retry_attempt?`, `retry_budget?`, `limit?`, `actions[]` | Recovery state active or transitioning. |
| `session.runtime_notice_cleared` | `session_id`, `status: cleared` | Recovery resolved (stop / cleared). |

`status` meanings:
- `waiting`: automatic resume at a known time (`resume_at` / `retry_after_ms`). A retryable failure the runtime is about to retry is published this way, with `retry_attempt`/`retry_budget` naming the scheduled attempt, so `blocked` never describes work that is already recovering.
- `blocked`: nothing continues the turn without user action (`retry` / `change_provider` / `open_provider_settings`) — a non-retryable failure, an exhausted automatic-retry budget, or a cancelled resume.
- `resuming`: recovery cleared, execution restarting (transient).
- `cleared`: fully resolved.
- `fatal`: not recoverable within the current session.

`retry_attempt` (1-based) and `retry_budget` describe the automatic retry the runtime scheduled for a `waiting` notice, and the budget a `blocked` notice already spent. `retry_attempt < retry_budget` means another attempt is still coming, which is how a headless observer distinguishes a retrying turn from a stopped one.

`actions[]` is always wire snake_case (`change_provider`, never `changeProvider`). The durable row stores enum names; the notice payload owner normalizes them once when the payload is built, so the live broadcast, `session show`, and every projection agree without each reader translating.

Client processing contract:
- `blocked`, `waiting`, `fatal`, and `cleared` end the active in-flight turn from the conversation UI perspective; the composer must not remain in a perpetual "processing" state after these notices.
- `resuming` is transient and may re-enter the processing state while the daemon retries or resumes the suspended turn.
- If a `get_session_history` response returns after the user already switched to another session, the client must ignore that stale snapshot instead of overwriting the newer session's history, queue, or runtime notice.
- **Durable State and Restart Restoration**: The daemon persists all active notices, queued messages, and work items to `state.db`. Upon restart, the daemon restores these active states: waiting notices recalculate timers from `resume_at`, while blocked notices are fully re-hydrated. If a crash occurred during tool execution, idempotent tool calls are safely re-queued, while non-idempotent tool calls transition the work item to `blocked` to protect user system integrity.

### Runtime commands (clients → agent)

| Command | Payload | Behavior |
|---|---|---|
| `session.runtime_retry` | `session_id`, `request_id?`, `provider_instance_id?`, `model_id?` | Claims the suspended work item first, then broadcasts `resuming`/`cleared` and replays that exact work item. If a real `waiting` notice owns an active retry loop, the command reroutes that runner and aborts its old wait. A stale Retry during a normal busy turn is a no-op. If no work exists, the session remains in a controllable `blocked` state. If only `provider_instance_id` is supplied, the runtime may use only that instance's own `defaultModel`; if none exists it must stay blocked and ask the user to choose a model. |
| `session.runtime_stop` | `session_id`, `request_id?` | Aborts any active wait/retry, cancels the in-flight run, drops suspended work and queued turns for that session, emits exactly one `session.runtime_notice_cleared` transition and one `stopped` transition per client, and returns the session to idle immediately. |
| `session.runtime_continue_with_provider` | `session_id`, `request_id?`, `provider_instance_id`, `model_id?` | Claims suspended work and atomically applies the selected route to runner, session, and queued work before emitting `resuming`/`cleared`. A real active `waiting` loop is rerouted and its old wait is aborted, including when that loop still owns an in-flight resume claim; the same owner reloads the confirmed route and continues. A genuinely progressing concurrent recovery command remains an idempotent no-op and cannot overwrite the winning route. If no work exists, the selected route becomes the session default while recovery stays blocked. If `model_id` is omitted, only the selected provider's own `defaultModel` may be used. |

Every user, recovery, or automatic provider/model route change passes through
one authoritative mutation owner. It updates the session route and every
non-terminal work item (`queued`, `running`, `waiting`, `blocked`, `resuming`)
inside one `AgentStateDatabase` transaction. A real tuple change increments the
session-local `route_revision` once; an identical provider/model request is an
idempotent no-op and emits no confirmation.

After commit, the agent broadcasts `session_preferences_updated` to the
`sanad_client` platform family. Its authoritative payload is:

```text
session_id
source: user | recovery | auto_failover
previous_provider_instance_id: nullable
provider_instance_id
model
reason: nullable
request_id: nullable
route_revision
updated_at
```

The Client renders a timeline notice only for `source: auto_failover`;
`session_history` projects the same set. An automatic failover records
`anchor_message_id`, the newest durable message when it committed, and history
inserts the notice right after that row, so a reload shows it where it
appeared live (see `docs/technical/agent_database_schema.md`).

The event uses one canonical `event_id` across local/cloud fan-out. Clients may
keep a temporary pending selection, but persist and synchronize the model chip
only from this confirmation and only when its independent `route_revision` is
newer. Execution-state revisions must never be compared with route revisions.

Concurrent recovery commands use first-claimant-wins semantics. The claimant's
route is the only route written to the active runner, session, durable queue,
and `session_preferences_updated`; later `alreadyResuming` commands emit no
competing route. Active-run handoff requires an authoritative `waiting` notice,
not merely a generic busy session flag.

### Restart recovery contract (Gate F)

Restart recovery is now a production contract:

- Daemon startup restores durable runtime state before `GatewayManager.start()`
  accepts new gateway events.
- The gateway/orchestrator delivery bridge must be attached before restore so
  restored notices and queue-drain responses travel through the same canonical
  protocol path seen by real clients.
- A recreated client after restart hydrates the restored `runtime_notice` and
  `queued_messages` through the normal `get_session_history` snapshot path.
- `session.runtime_retry` after restart resumes the suspended work item and
  starts a real turn; it must not synthesize a magic success response.
- A failed retry/change-provider/auto-resume attempt must keep the same
  durable work item and a controllable blocked notice so a second retry does
  not need a brand new user message.
- `session.runtime_continue_with_provider` after restart rewrites the resumed
  route atomically (`provider_instance_id + model_id/defaultModel`) and then
  rebroadcasts `session_preferences_updated` as the confirmed route.
- `session.runtime_stop` after restart clears in-memory recovery state, durable
  notice rows, active work, and queued work atomically, then emits exactly one
  `session.runtime_notice_cleared` and `stopped`.
- Queue-only sessions restored from SQL must immediately claim and drain the
  oldest queued work item so restart cannot strand FIFO work until a newer
  message arrives.
- If startup restore throws, the daemon must not continue with a silent unknown
  state; it converts affected sessions into a controllable `blocked` notice so
  clients can `Retry`, `Change Provider`, or `Stop`.

### Error classification

`RuntimeFailureReason` (in `runtime_failure_reason.dart`) is the central
classifier. It maps HTTP status + body patterns to a structured reason and a
`FailureDecision` (notice status, retryable, allow auto failover, UI actions).
Key distinctions (Plan 30 §7.2):

The body is parsed first into a pure `ProviderErrorEnvelope`
(`provider_error_envelope.dart`): `{error:{type,code,message}}`, a string
`error`, or a top-level `message`. Only a nonblank string message becomes copy;
it is redacted through the shared secrets redactor and bounded to 2000
characters, and map/list values are never serialized. The envelope exposes only
a string error type; numeric codes are not a separate field. An HTML error page
is markup, not copy: a non-JSON body that starts with `<` yields no message, so
the notice falls back to the generic sentence (no HTML stripping). A transient
envelope (`server_error`, `internal_error`, `upstream_error`,
`overloaded_error`, or unavailable-style message text) classifies as
`provider_unavailable` in the generic 400, 5xx, and no-status arms, except
that a `model_unavailable` error type or a provider message stating
`"model is unavailable"` / `"model unavailable"` (not merely echoing the phrase)
classifies as `model_unavailable` (distinct from
`model_not_found`, which remains unchanged). Auth, billing, content policy,
context overflow, rate limits, and true model-not-found keep precedence
(`401 + server_error` stays `auth`, and `400` auth/billing/policy/overflow
bodies keep their own classes), and any 5xx that matches no sharper body class
falls back to `provider_unavailable` rather than `unknown`.

The recovery notice body is the provider's own sanitized message; the generic
app sentence is used only when the provider sent none, and no
`Provider response:` suffix duplicates the provider text. The Client derives
its one-line hint from the reason instead of receiving a hint field.

- `rate_limit` (429 account/key): waiting + retryable + allows failover.
- `upstream_rate_limit` (aggregator hit limit): does not exhaust the current credential; prefers failover.
- `overloaded` (503/overload): waiting + retryable, does **not** mark the account consumed; failover allowed, offering `stop`, `retry`, and `change_provider`.
- `provider_unavailable` (transient provider body or bare 5xx): waiting + retryable + allows failover, offering `stop`, `retry`, and `change_provider`.
- `model_unavailable`: waiting + retryable + allows failover; gets one automatic
  retry after failover candidates are exhausted. Restarting during that wait
  does not grant another retry. A repeated failure parks `blocked`, with Change
  model or provider first on the Client and Retry still available.
- `billing` (402/insufficient credits): blocked, **not** retried on the same instance; failover allowed.
- `auth` (401/403): blocked with `open_provider_settings`.
- `network_error`: up to two bounded automatic retries before the first stream
  event, then blocked with manual retry. `timeout` keeps its smaller bounded
  retry budget before becoming blocked. Both allow failover.
- `invalid_request` (400 rejected format): blocked with no automatic retry; failover allowed.
- `context_overflow` / `content_policy_blocked`: fatal.
- `storage_full`: blocked, not retried automatically, no auto failover, manual
  retry only. A full local disk is classified before provider failure text, so
  the text of the failure SQLite or the OS reports (`SQLITE_FULL`,
  `database or disk is full`, `ENOSPC`, `no space left on device`) can never be
  presented under a provider title, and its notice carries no provider response
  body.

### Auto failover

Controlled by the `PROVIDER_AUTO_FAILOVER` env flag (default `true`). When
enabled and the active instance fails with a failover-eligible reason, the
agent searches for a qualified candidate:

1. Same `templateId`, same model, `status=ready`, `allow_auto_failover=true`, not excluded.
2. Any template, exact same model id, ready, allowed, not excluded.

Failover-eligible reasons are `overloaded`, `timeout`, `network_error`,
`provider_unavailable`, `invalid_request`, `billing`, `rate_limit`,
`upstream_rate_limit`, `model_not_found`, and `model_unavailable`. Auth, TLS, context
overflow/payload too large, content policy, tool/local runtime, storage full,
and unknown are denied. Failover runs at most once per failed instance per
turn, before the stream starts, and keeps the exact requested model id. The
failed-instance set is turn-scoped state owned by the turn route: every model
step and stream resume shares it, and only a new user turn clears it, so a
waiting-retry resume keeps the exclusions.

No fuzzy/semantic model matching is allowed. A selected candidate keeps the
exact requested model id. The authoritative route transaction updates the
session and all non-terminal same-session work before retrying. If no qualified
candidate exists, no route revision or route event is created and normal
controllable recovery remains active.

Every successful automatic switch also persists a route transition keyed by
`(session_id, route_revision)` with the same canonical `event_id` used live.
Session history returns automatic transitions as English informational items,
not recovery blocks, so reconnecting clients can show the switch and dedupe it
against the live event by route identity.

When a provider returns a real 429, the agent records a provider-instance
cooldown inside the local rate limiter. This blocks every session using that
instance before another upstream request is sent. The HTTP layer resolves the
resume time before the runtime sees the failure, in this precedence order:

1. `retry-after-ms`
2. standard `Retry-After` (seconds or HTTP-date)
3. provider reset headers tied to `remaining=0`
   - OpenAI-compatible: `x-ratelimit-remaining-*` + `x-ratelimit-reset-*`
   - Anthropic-compatible: `anthropic-ratelimit-*-remaining` + `anthropic-ratelimit-*-reset`
4. explicit reset timestamps in the response body such as
   `Usage limit reached ... Your limit will reset at 2026-07-11 04:21:28`
5. one-minute fallback cooldown for plain `429` without a valid hint

Reset headers are used only when the matching `remaining` dimension is exactly
`0`; if multiple dimensions are exhausted, the agent waits for the farthest
required reset so all exhausted dimensions recover. Supported reset value forms
are explicit durations (`ms`, `s`, `m`, `h`), absolute epoch timestamps,
HTTP-date, ISO-8601, and provider body timestamps without timezone, which are
treated as UTC.

Classification depends on whether that resolved reset is trustworthy:
- temporary usage/reset limits with a future reset become `waiting` and emit
  `resume_at` / `retry_after_ms`
- quota / insufficient-credit style `429` responses without a trusted future
  reset stay `blocked` and are not auto-retried on the same instance
- plain `429` without any valid hint still uses the one-minute cooldown

### Auto-failover durable resume claim

After a failover-eligible failure creates a waiting notice, continuing on a candidate provider is one owned transaction. It validates the active `session_id`, `work_item_id`, owner `run_id`, generation, request, waiting notice, and expected current provider. The transaction then performs `waiting -> resuming`, updates the session route and every non-terminal work route, records the route transition, and updates the execution snapshot. Only after commit is the route event published and the replacement request allowed.

A failed or stale claim performs no replacement request and emits no final answer. Recovery remains visible for Retry or Stop. Success retains the same run owner and completes only through the existing terminal `resuming -> completed` commit; first real progress clears the resuming notice. Startup never infers completion from partial assistant text, and legacy waiting work without a provable notice/owner/request tuple becomes blocked recovery.

### Same-route automatic retry claim

A bounded retry on the current provider follows the same durable ownership boundary without mutating the route. Once the retry delay completes, the runtime validates `session_id`, `work_item_id`, owner `run_id`, generation, and request, then commits `waiting|blocked -> resuming` and publishes the execution snapshot before issuing the next provider request. If the claim fails, the provider is not called and recovery stays authoritative. The `resuming` notice is cleared by the first provider event or terminal completion, never immediately after it is emitted.

### Provider usage reset

`provider.usage.reset` requires `request_id`, `provider_instance_id`, and a daemon-owned `idempotency_key`, and accepts an optional `credit_id` that targets one credit from the snapshot. The response event is `provider.usage.reset_result` with one of `reset`, `confirmation_required`, `nothing_to_reset`, `no_credit`, `already_redeemed`, `auth_required`, `unsupported`, or `failed`. Without `credit_id` the daemon keeps the original consume request and the provider spends its default credit, so an older client stays compatible; the daemon's idempotency cache is keyed by the instance, the key, and the targeted credit so a retry for one row can never replay another row's outcome.

The daemon always performs a fresh usage preflight. If no window is exhausted, it returns a short-lived `confirmation_token` bound to the exact account and preflight snapshot. A subsequent confirmation uses a new transport `request_id`, reuses the logical operation's `idempotency_key` and the same `credit_id`, and includes that token. Changed or expired snapshots require confirmation again. Concurrent or replayed requests for the same instance-scoped key share the same daemon operation, and the client retains that key across ambiguous failures so a retry cannot create a second mutation. Successful, already-processed, and nothing-to-reset outcomes trigger a provider refresh; `refresh_failed: true` distinguishes a completed mutation from reconciliation failure. Credentials and raw provider responses never cross the protocol, and the credit identifier never enters a log.

## Exact-Route Model Capabilities & Thinking Controls (Plan 77 / Task 77i5)

Intrinsic capability declarations and catalog lookup are keyed by exact model identity, not provider UUID, template, or endpoint. The daemon freezes their resolved result into an exact-route execution snapshot; route identity and revisions isolate endpoint metadata and Client selections, while the actual protocol/API mode owns serialization.

### 1. Precedence Order
Capability resolution for each field proceeds in strict priority. Input kinds
(Plan 746e) resolve per kind as `override` → `curated` (Sanad exact-model
declaration; none shipped yet) → `endpoint_metadata` → `catalog` → `unknown`.
For thinking controls the first layer that has a record for the exact model id
wins as a whole (§2.3):
1. **Explicit Home Configuration Override** (`config.yaml` under `model_capabilities`, keyed directly by exact model identity).
2. **Authoritative Endpoint Metadata** (e.g. from `/models` when supported by the provider, bound to config/credential revisions).
3. **Shipped Defaults** (thinking only: `agent/model_capability_defaults.yaml`, generated into `generated_model_capability_defaults.dart`; same schema as item 1 plus a documentation `source`).
4. **Curated Catalog Data** (`models.dev`: for thinking, the serving vendor's exact entry, then its `canonical_model_id` entry when the vendor entry reports no `reasoning_options`; for input kinds, universal model knowledge across catalog namespaces).
5. **Unknown** (fails closed for input kinds. For thinking, the turn is admitted with the provider default and no thinking field. The Client renders its own honest `unknown` thinking state, key `route_thinking_mode_unknown`, and never a `Default` level).

### 2. Configuration Schema (`SANAD_HOME/config.yaml`)
Custom capability overrides are declared in `config.yaml` using exact model identity keys directly under `model_capabilities` (case-sensitive, preserving colons in URN-style IDs). Provider instance IDs are excluded from capability keys so a single declaration applies across multiple providers, custom/native routes, renames, and deletions/re-creations. Unlanded nested provider schemas (`model_capabilities.<provider-id>.<model-id>`) are rejected at parse time with an actionable `FormatException`.

```yaml
model_capabilities:
  "<exact-model-id>":
    supports_image_input: true
    thinking_control:
      status: supported # supported | unsupported | unknown
      wire: openai_chat_effort # openai_chat_effort | codex_responses_effort | anthropic_adaptive | anthropic_budget
      options:
        low: low
        medium: medium
        high: high
```

Rules:
- `supports_image_input`, `supports_pdf_input`, `supports_audio_input`, `supports_video_input`: Booleans, one per input kind (Plan 746e). Absence/null means unconfigured.
- `thinking_control.status`: `supported`, `unsupported`, or `unknown`.
- `wire`: Typed wire protocol, checked for wire compatibility against provider protocol and `apiMode`:
  - `openai_chat_effort`: Compatible with `openai_compatible` protocol and `chat_completions`/`chat` API mode.
  - `codex_responses_effort`: Compatible with `openai_compatible` protocol and `codex_responses` API mode.
  - `anthropic_adaptive` / `anthropic_budget`: Strictly requires `anthropic_compatible` protocol and `anthropic_messages` API mode.
  - Wire incompatibility fails closed: the descriptor is downgraded to unsupported/unknown.
- Option validation and wire mappings:
  - The typed Chat/Responses effort vocabulary is `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max`, centralized in `ThinkingWireVocabulary`; model/endpoint declarations still authorize only their own finite subset, never every value for every model.
  - Canonical effort/level IDs retain their exact semantic value; no remap/elevation or effort label hiding a Boolean enable/disable. Opaque option IDs may map to explicit valid finite values, and legitimate numeric budget tiers remain budgets. Fake-Off/fake-On is rejected at parse time.
  - `anthropic_adaptive`: Allowed efforts are `none`, `off`, `low`, `medium`, `high`, `max`. Declared disable maps to typed false toggle, producing `thinking: {type: disabled}` rather than `adaptive + effort: off`; active tiers use `AnthropicAdaptiveDirective` and `output_config.effort` on Messages.
  - `toggle_effort`: Validated Boolean or `true`/`false`/`on`/`off` strings resolve through the typed toggle; false uses the owning route's genuine disable, not an effort parameter guessed from the option label.
  - `google_thinking`: Accepts validated non-negative integer budgets or canonical levels `minimal`, `low`, `medium`, `high`. A declared disable (`0` or its validated `none`/`off` alias) resolves to `GoogleBudgetDirective(0)`, producing `extra_body.google.thinking_config.thinking_budget: 0`, **never** an invented `thinking_level: off`. Positive budgets and active levels retain their exact typed values. Native model facts decide whether a real model permits disable.
  - `nim_kimi_thinking` / `nim_qwen_thinking`: Finite typed `chat_template_kwargs.thinking` / `chat_template_kwargs.enable_thinking` Boolean declarations; self-hosted Qwen additionally admits exact `low`, `medium`, `xhigh` efforts. These declarations are selectable only on generic/custom compatible Chat or NIM Chat serializers; aggregator/Responses/Messages/native Ollama reject incompatible controls before dispatch. Hosted model facts and self-hosted declarations remain distinct; see [NVIDIA Thinking Wire QA](../qa_maintenance/nvidia_thinking_wire_qa.md).
  - `anthropic_budget`: Disabling options are prohibited; budgets must be integers >= 1024. A non-positive Anthropic budget is not a disable. Each budget option publishes its `budget_tokens`. On the Messages wire an explicitly selected budget is emitted verbatim when it fits below the request's `max_tokens`; a request that cannot honour it fails actionably while the body is built, before dispatch, instead of silently sending a smaller budget than the one selected. Since no positive budget can fit below a ceiling that leaves it no room, a declared `max_tokens` of `1`, `0` or a negative value is likewise unhonourable and rejected; only an absent `max_tokens` — no declared ceiling to compare against — leaves the selected budget unchanged.
  - Provider Default: null, empty or whitespace-only selection resolves to `UseProviderDefault()` for configuration and endpoint declarations even with `default_option`. A known default remains `defaultOptionId` descriptor metadata; it dispatches only when explicitly selected — a Client that auto-admits its own route's known native default sends it as that ordinary explicit selection.
  - `isOff` identifies an actual admitted disable, never Default omission. Explicit declaration options remain separate from provider-managed omission.

### 2.1 Declared Endpoint Thinking Controls & Cache Isolation
Endpoints that discover model capabilities dynamically may provide raw `thinking_control` metadata within `model_metadata`:
- **Canonical Parse Validation:** Declared endpoint controls must parse through canonical `ThinkingControlOverride.tryParse` / `parse`. Invented budgets (e.g., `int.tryParse ?? 1024`), guessed effort tiers, or guessed toggles are strictly rejected.
- **Shared Finite Vocabulary & Discovery Outcomes:** A declared endpoint control validates its option values against the shared finite vocabulary of its wire — the typed Chat/Responses effort vocabulary `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max` — so declaration validation and serialization cannot drift. A documented finite list is declared exactly as documented and in documented order, and an explicit all-values declaration is declared as those seven values. An unusable `reasoning`-style member (a present member whose effort selector is omitted, an empty list, malformed values, or a default outside the documented set) publishes explicit `unknown` route-control evidence for that exact route instead of silently adopting an unrelated intrinsic ladder of options, and no budget choice or default is invented. A names-only model list remains absence of new evidence: nothing is published, so existing authority and intrinsic model knowledge stay in force. See [OpenRouter Reasoning Discovery QA](../qa_maintenance/openrouter_reasoning_discovery_qa.md).
- **Option Value Fidelity:** Declared option mappings are honored without modification: opaque option IDs map directly to declared wire values, and budget options map to exact declared integer values.
- **Wire Codec Serialization:** HTTP request serializers map opaque option IDs to declared wire values, selected budgets to exact integer `budget_tokens`, and `off` or provider default selections to explicit wire disable directives or complete wire absence.
- **DTO Cache & Metadata Isolation:** Top-level enriched DTO descriptors (`ModelOption.thinkingControl`) are strictly isolated from raw endpoint metadata (`ModelOption.modelMetadata`). Cache round-trips (`toJson`/`fromJson`) maintain structural stability without recursive nesting. When a configuration override is removed, the route immediately falls back to the raw declared original or `unknown` without requiring a cache refetch.

### 2.2 Exact Route & Endpoint Capability Binding
- **Universal Model Catalog Resolution (`ModelsDevService`):** Curated model knowledge in `ModelsDevService` acts as intrinsic model intelligence. Known canonical models and explicit grounded aliases (e.g. `claude-haiku-4.5`) resolve image support across custom endpoints, proxies, and official routes without requiring provider UUID matching, template membership, or official base URL equality. Genuinely unknown models on names-only custom endpoints or conflicting vendor entries fail closed to `unknown` unless explicitly declared via `model_capabilities` in `config.yaml`.
- **Grounded Exact Aliases & Consensus:** `ModelsDevService.groundedModelAliases` maintains strictly same-generation aliases only (e.g., `claude-haiku-4.5`, `claude-haiku-4-5`, `claude-haiku-4-5-20251001`); cross-generation fallbacks and speculative names are prohibited. When exact selected model ID is present in a vendor entry, it is authoritative; when missing, contradictory candidate aliases within any reporting vendor fail closed (`null`) and propagate across all vendor aggregation so another publisher cannot erase ambiguity, while missing metadata in another vendor does not veto unambiguous known facts.
- **Startup Catalog Hydration:** Catalog hydration (`ModelsDevService.ensureLoaded()`) is wired into the daemon and standalone CLI startup lifecycles prior to turn admission. Turn admission resolves capabilities synchronously with zero HTTP calls.
- **Forced Catalog Reload on Manual Refresh:** Explicit provider model refresh (`ProviderModelCacheService.refresh(manual: true)`) threads `forceRefresh: true` into `ModelsDevService.ensureLoaded()`, forcing a fresh catalog reload, while normal background/startup refreshes respect the cache TTL.
- **Mode-Owned Wire Serialization & Wire Model Preservation:** The active API mode and provider protocol govern wire translation; model identity never implies wire format. A Claude model routed via an OpenAI-compatible endpoint serializes as OpenAI Chat completions, never Anthropic Messages. Wire requests sent to endpoints preserve the exact relay selected model ID (e.g., `claude-haiku-4.5`), never rewriting the wire body model to catalog aliases.
- **Zero Hot-Path Network:** Request payload serialization and measurement execute synchronously against the admitted `RouteCapabilityProfile` or in-memory cached capabilities. Asynchronous catalog lookups during body assembly are strictly prohibited.
- **Exact Model Identity:** Daemon route lookup (`ProviderModelId.normalize`) and client descriptor resolution/session matching (`RouteThinkingControl.normalizeModelId`) preserve case, catalog namespaces, and variant symbols (e.g., `~`, `:`) without lowercasing custom model IDs or stripping catalog identifiers, stripping only transport-owned provider instance prefixes with exact boundaries. Every vendor catalog — including Gemini — matches exact grounded ids plus the single documented catalog namespace; no catalog may use substring, prefix, wildcard or case-folding promotion.
- **Tri-State Honesty & No Silent Remap:** An id that is not grounded stays `unknown`, never a fabricated `unsupported`. Only a positive report — a declaration `status: unsupported`, models.dev `reasoning: false`, or an always-on models.dev `only` entry with no selectable value — is `unsupported`. Both values advertise no options and emit no wire parameter, but `unknown` keeps the route declinable through `model_capabilities` instead of claiming a proven absence of controls. A selection id the route actually advertises is a current option id and is never rewritten by legacy-alias migration: the documented Gemini `minimal` level must reach the wire as `minimal`, never silently as `low`.

### 2.3 Layered Thinking Capability Authority & Route Wire
- **Authority Order (five layers):** (1) settings (`model_capabilities` override); (2) provider-reported metadata for the exact route (endpoint `thinking_control` declarations from provider-owned discovery parsers — OpenRouter `reasoning`, LM Studio native reasoning, Kimi `supports_reasoning`/`supports_thinking_type`/`think_efforts`/`reasoning` — and native item schemas: Codex `supported_reasoning_levels`, the Ollama live probe); (3) shipped defaults; (4) the serving vendor's exact models.dev entry; (5) the models.dev entry its `canonical_model_id` (`<vendor>/<model-id>`) names, only when (4) reports no `reasoning_options`. Otherwise `unknown`. The first layer with a record wins as a whole; fields are never mixed across layers, with the one exception of the default fill below.
- **Default Fill (2026-10-21):** when the winning layer declares options but no default, the default comes from the next layer, in precedence order and skipping the winner, that declares one for the same exact model id: the shipped record regardless of its route class, then the models.dev serving-vendor entry, then its canonical entry. It is taken only when it is one of the winning options. Options always come from the winning layer alone. The descriptor records the provenance in `default_source` (`config_override`, `endpoint_declared`, `provider_reported`, `shipped_default`, `models_dev`, `models_dev_canonical`), marks the filled option `is_provider_default`, and appends `+default_<source>_<id>` to the capability revision. A shipped record that itself wins (for example its `compatible_chat: positive_efforts` degrade) never donates to itself, so that degrade keeps no default. A filled default is descriptor metadata only: an unset selection still resolves to `UseProviderDefault()` and writes nothing. Example: `glm-5.2` on OpenCode Go takes options `high`/`max` from the Go models.dev entry and the default `max` from its shipped record (`default_source: shipped_default`).
- **Shipped Defaults (layer 3):** `agent/model_capability_defaults.yaml` carries the facts formerly hard-coded in Dart model tables (OpenAI o-series/GPT-5.x/GPT-6, gpt-oss, xAI Grok, Kimi, DeepSeek, Z.AI GLM, Claude, Gemini, hosted NIM ids), each with a documentation `source`, optional `aliases`, a `routes` class and an optional `compatible_chat: positive_efforts`.
  - `tool/generate_model_capability_defaults.dart` validates every record with `ThinkingControlOverride.parse` and writes `generated_model_capability_defaults.dart`. CI runs it with `--check`.
  - Route classes: `any` applies wherever the wire is compatible, and effort records follow the route between Chat and Responses. `native` applies on first-party/partner native Chat dialects and the aggregator; on generic compatible Chat it applies only with `compatible_chat: positive_efforts`, which keeps positive efforts and drops Off and the default. `first_party` is `native` without the partner Chat route (OpenCode Go): it is used when the partner's serving evidence contradicts the first-party record, so the partner falls through to its own models.dev entry. `glm-5.2` carries it because OpenCode Go serves it thinking-only (HTTP 400 on `thinking: {type: disabled}`; Go models.dev reports efforts `high`/`max` with no toggle and no default, so the shipped `max` fills the default), while Z.AI keeps `off`/`high`/`max`, default `max`. `google` applies on the Gemini template and the aggregator. `nim` applies on the hosted NIM catalog only.
  - A record that does not apply passes to the next layer.
  - Shipped records mark their documented default as `is_provider_default`.
- **Native Toggle/Effort Wire:** `native_toggle_effort` declares the native Chat envelope.
  - Boolean options are the `thinking: {type: enabled|disabled}` toggle.
  - An effort option sends `thinking: {type: enabled}` plus `reasoning_effort` (`NativeThinkingEffortDirective`).
  - It is admitted on first-party/partner native Chat dialects (DeepSeek, Kimi, Z.AI, OpenCode Go) and the aggregator. This restores the official DeepSeek contract — `off`/`low`/`high`/`max`, default `high` — on OpenCode Go without a model-name table.
  - `anthropic_budget` also admits an exact Boolean `false` Off, sent as `thinking: {type: disabled}`.
- **Clamp:** an explicit selection the reported set does not offer clamps to the nearest lower level of `minimal < low < medium < high < xhigh < max`. It never escalates and never falls to Off/none. With no lower level it is rejected (`thinking_option_unavailable_for_route`). An `unknown` set passes the selection through unchanged and sends no thinking field.
- **Reactive 400 Recovery:** when a provider answers HTTP 400 that clearly rejects the thinking/reasoning field the request carried, the runner:
  - retries that request exactly once without the field;
  - records only the rejected selection value for that route+model as rejected for the rest of the session, in memory only; a later, different selection on the same route is still sent;
  - logs a warning that the requested selection was not applied and the provider default answered (the 400 attempt also stays in the request dump), so the retry never passes as the user's choice.
  
  Other 400s are unchanged, and there is no second retry.
- **models.dev Mapping:** `ModelsDevService.modelEntrySync(template, model)` reads the serving vendor (`providerToModelsDev[template]`) exact key only — no case folding, alias or cross-vendor inference, because controls are a property of the serving provider (`kimi-k3` reports `[max]` on `opencode-go` and `[low, high, max]` on `moonshotai`). `reasoning_options` `{type: effort, values}` become exact option ids in declared order (`none` is an Off option), an optional per-option `default` member becomes `default_option_id`, `{type: toggle}` adds a leading `off` (or `on`/`off` alone, Chat only), and `{type: only}` declares always-on thinking with no Off. `reasoning: false` and an `only` entry with no values are positive `unsupported` reports; `reasoning: true` without `reasoning_options` is `unknown`; any value outside the shared effort vocabulary, a duplicate, an unknown option type or a contradictory combination fails closed to `unknown`. The descriptor revision carries the evidence fingerprint (`models_dev_<sha>_<wire>`). Custom routes never consume a vendor entry.
- **Kimi Provider-Reported Discovery:** on the registered `kimi` template, an item reporting `supports_reasoning: true`, thinking type `only` (`supports_thinking_type` and/or `reasoning.type`) and a finite positive effort set with an optional default (`think_efforts` and/or `reasoning.effort`; both forms must agree) is written as an owned `openai_chat_effort` declaration with no Off. Other thinking types or inconsistent evidence leave discovery untouched.
- **Family Ids Are Wire Encoders Only:** template policy ids (`deepseek_thinking`, `zai_thinking`, `google_thinking`, `aggregator_upstream`, `kimi_thinking`, `nim_thinking`, `anthropic_thinking`) select the request codec from the route template; `ThinkingRoutePolicy.policyIdFor` never reads the model id. The models.dev layer chooses typed directives from the route API mode: Chat `OpenAiEffortDirective`/`ThinkingToggleDirective`, Responses `ResponsesReasoningDirective`, Messages `AnthropicAdaptiveDirective`/disable, Gemini `GoogleLevelDirective`/zero budget.
- **Budgets:** token-budget options come only from settings or provider-reported declarations (`anthropic_budget`, `google_thinking` integer values). models.dev reports no budgets, so no budget tier is invented.
- **Tri-State Honesty:** absence of evidence is `unknown` (turn admitted with the provider default), never `unsupported`; `unsupported` comes only from a positive report.
- **HTTP Body Wire Authority:** Admitted typed directives serialize through the actual route codec: Chat effort uses `reasoning_effort`; Responses uses `reasoning.effort`; OpenRouter retains its `reasoning` envelope; Anthropic uses manual budget or adaptive effort, never both; native Ollama uses its typed `think` field. `UseProviderDefault` omits the thinking field rather than substituting a selected tier. Invalid selections are rejected before HTTP dispatch with `ThinkingSelectionErrorCode.optionUnavailable`. The OpenRouter aggregator keeps its own `reasoning` envelope: positive effort tiers and positive budgets serialize as `reasoning.enabled = true` with `reasoning.effort` or `reasoning.max_tokens`, while admitted disable — zero Google budget, typed false toggle or canonical effort `none` — serializes as `reasoning.effort = "none"` without `enabled: true`. Google level `off` — an invalid `GoogleLevelDirective('off')`, since Google's documented level enum has no `off` — malformed effort/level, negative Google budget, non-positive Anthropic budget and unsupported typed directives reject before dispatch rather than silently becoming omission; an explicitly enabled zero budget is never emitted.
- **Native Finite Evidence:** Codex discovery retains each exact model entry's `supported_reasoning_levels` (`effort` strings) and optional `default_reasoning_level`. One strict parser validates membership, types and model identity. Unknown raw metadata synonyms are not evidence, and a missing native default never licenses choosing the first tier or guessing `medium`. Shipped-default facts remain finite and source-backed: `gpt-5.6-sol` permits `none, low, medium, high, xhigh, max`; `gpt-6-astra` permits `low, medium, high, xhigh, max` but not `none`. A documented `none` is Off, not provider Default.
- **Native Ollama Evidence:** A strict live capability list and native `thinking.values`/`thinking.default` declaration determine controls. Boolean choices are exactly the declared booleans, with a member Boolean default; no unavailable Off is invented. Level choices/defaults retain string type and membership, including a native string token named `off` rather than substituting Boolean `false`. Malformed/mixed declarations remain unknown; absent `thinking` in a valid probed capability list is unsupported. Model names alone never produce levels or defaults.
- **Live Evidence Freshness & Authority:** `source: live` evidence is time-bounded; older than `ThinkingControlStaleEvidence.liveEvidenceTtl` (5 minutes) resolution normally fails closed to unknown. The one exception retains a descriptor only when it was produced from a validated native declaration for the exact model route and its fresh rebuild under the same config/credential/policy revision still resolves `supported`, so model-owned On/Off/default facts survive elapsed wall-clock time instead of silently resetting the composer to unknown. Failure and invalidation evidence always stays authoritative: `live_probe_failed`, `cache_stale`, and `stale_live_evidence` resolve unknown until a live probe succeeds again, and malformed, unknown, unsupported, or revision-changed evidence is never retained. A config or credential revision change alone neither clears failure provenance nor rebuilds success from persisted metadata; a successful live probe under the new revision is what drops that provenance and restores the model-owned facts.
- **Rejected Selection Lifecycle:** A selection the active route cannot honor is rejected during turn admission before any provider request and emitted as a terminal error response carrying the typed `ThinkingSelectionErrorCode`. The rejected turn's own durable work item is terminalized as `cancelled` through the owner-scoped durable transition, and that response is delivered only after the transition applies — durable ownership, never the in-memory projection, decides delivery. A rejection whose work item was already released, replaced, or cancelled stays silent: it delivers no stale terminal answer, clears no in-flight state, signals no turn completion (so it releases neither busy ownership nor the queued-work drain), and leaves the newer durable owner and its queued work untouched. A turn admitted without a durable work item (no persisted state) keeps its in-memory rejection and still completes normally.
- **Failed Refresh Reconstructs From Current Authority:** A failed model-list refresh never hands a cached descriptor straight back to the route. Each cached model is re-derived from the current authority — active Home configuration, the instance's config/credential revision, the route protocol, the actual API mode and the model's own persisted discovery metadata. A descriptor survives only when the persisted one was `supported` and not already invalidated, the reconstruction is `supported` from inherent model-owned evidence (`profile` catalog facts or a model-only `config_override`), and the reconstruction carries the same capability revision. Endpoint declarations are deliberately excluded: they are route-owned evidence that only a successful discovery can revalidate, so a model-list failure must not silently reclassify them as intrinsic support. A removed or changed override, an incompatible route/API mode, or a config/credential revision change therefore fails closed instead of resurrecting stale controls; live probe/discovery evidence keeps its `live_probe_failed` invalidation, and every other model stays unknown until a successful refresh rebuilds it.

#### Shipped-kind wire matrix

`agent/test/core/provider_thinking/layered_thinking_authority_test.dart` covers the five layers and the clamp, and checks the regression table (the OpenCode Go list) through the real resolver and production adapters, asserting request bodies. `opencode_go_deepseek_v41_thinking_regression_test.dart` pins the official DeepSeek wire contract on OpenCode Go, and `thinking_selection_agent_runner_test.dart` (group `reactive 400 recovery`) pins the one-retry recovery and its per-selection scope.

A thinking selection rejected before dispatch (`ThinkingSelectionException`) answers with an assistant message carrying `error_code`; the canonical `final_answer` payload keeps that `error_code`, so the CLI reports the run as failed (exit `1`, status `failed`, `error` = `<code>: <message>`) rather than completed. The daemon logs that expected rejection at INFO with its code and no stack trace.

| Route wire | Representative evidence | Body for a selected option |
|---|---|---|
| Generic Chat (`openai`, `opencode-go`, `kimi`, `xai`, `nvidia`, `lm-studio`, `llama-cpp`) | shipped defaults, models.dev effort/toggle, Codex levels, declarations | `reasoning_effort: <id>`; toggle Off `thinking: {type: disabled}` |
| `native_toggle_effort` (DeepSeek, Z.AI, Kimi toggles; native/partner Chat incl. OpenCode Go) | shipped defaults, declarations | `thinking: {type: enabled}` + `reasoning_effort`; Off `thinking: {type: disabled}` |
| `openai-codex` Responses | Codex `supported_reasoning_levels`, models.dev effort | `reasoning: {effort, summary: auto}` |
| `anthropic` Messages | shipped Claude budget/adaptive records, models.dev effort + toggle, declarations | `thinking: {type: adaptive}` + `output_config.effort`; Off `thinking: {type: disabled}` |
| `gemini` | shipped Gemini level/budget records, models.dev levels, declarations | `extra_body.google.thinking_config.thinking_level` / `thinking_budget` |
| `openrouter` | gateway `reasoning` declaration, shipped records (any typed wire), models.dev | `reasoning: {enabled: true, effort}` |
| `ollama` | live probe | native `think` |

Grounding for the codecs: [OpenAI reasoning guide](https://developers.openai.com/api/docs/guides/reasoning), [Claude thinking](https://platform.claude.com/docs/en/build-with-claude/thinking), [Gemini thinking](https://ai.google.dev/gemini-api/docs/thinking), [DeepSeek thinking](https://api-docs.deepseek.com/guides/thinking_mode/), [Kimi thinking](https://platform.kimi.ai/docs/guide/use-thinking-models), [OpenCode Go](https://opencode.ai/docs/go/). Capability itself comes only from the five layers above; the shipped records cite their own sources in `agent/model_capability_defaults.yaml`.

### 3. Image Capabilities: Actual Pixels or Honest Failure
For supported routes, user attachments and tool image results reach the LLM wire request as actual base64 image data:
- OpenAI Chat: Attached user images as `image_url` parts (`data:<mime>;base64,<data>`); tool image results projected as detached user context following contiguous result batches.
- Codex Responses: User image attachments and tool results mapped to `input_image` items with data URLs.
- Anthropic Messages: User image attachments and tool results mapped to `image` content blocks with base64 source.

**Recoverable Tool Capability Check:**
`ToolExecutionCallbacks.currentImageSupport()` reads the active turn's frozen admission, and the coordinator copies only its `supported | unsupported | unknown` value into each request-owned `ToolContext`. No provider identity or mutable configuration lookup is needed by the image handler. Missing context/capability remains `unknown`.

`ViewImageHandler.executeResult` checks this capability before resolving/reading/processing the file. Supported execution retains verified image blocks. Unsupported and unknown return distinct actionable text-only error results with no image blocks. The normal paired tool result reaches the next model continuation, allowing an honest explanation without poisoning history or creating a provider/contact failure. Non-visual user-attachment projection retains source attachments but no longer instructs unsupported/unknown models to inspect pixels with `view_image`.

**Fail-Closed Adapter Preflight:**
If adapter-facing history still contains image payloads (including previously persisted tool images) on an unsupported or unresolved route, Chat, Responses, and Anthropic adapters throw the typed local `LocalImageCapabilityException` before HTTP:
- **Unsupported:** `The selected model "<model>" does not support image input.`
- **Unknown:** `Image input capability is unknown for model "<model>". Specify supports_image_input in config.yaml under model_capabilities.`

The Runner handles this specific local exception as an actionable blocked invalid request without automatic failover, provider UUID exposure, a misleading contact-failure description, or a `Provider response` prefix. Unrelated `UnsupportedError` and actual HTTP/network/provider errors retain their existing classification. Canonical pixel history is not rewritten or silently stripped; genuinely pixel-bearing unsupported dispatch remains blocked. This adapter rule is distinct from intentional non-visual user-attachment projection and recoverable text-only tool errors.

**Verified Attachment Storage & Integrity:**
User attachments are strictly validated by `AttachmentStore.readVerifiedAttachment` prior to payload serialization:
- Binds private store references within the jail root (`${SANAD_STATE_HOME}/attachments`).
- Validates attachment lifecycle status (`available`).
- Confirms actual file size and SHA-256 digest match stored database metadata.
- Validates magic bytes for image payloads:
  - PNG: `0x89 0x50 0x4E 0x47`
  - JPEG: `0xFF 0xD8 0xFF`
  - GIF: `0x47 0x49 0x46 0x38`
  - WEBP: `RIFF....WEBP`
- Missing, corrupted, unavailable, or tampered images halt actionably before HTTP with `StateError` or `FormatException`. Synchronous file reads, CWD fallbacks, and global `getSanadHome()` paths are strictly prohibited.

**Turn Admission & Capability Snapshot Freezing:**
- The capability profile (`RouteCapabilityProfile`) is authoritatively resolved and frozen at turn admission (`AgentRunner.sendMessage`, `streamMessage`, `resumeStream`).
- The admitted profile remains immutable across all turn iterations, tool calls, measurements, and mid-turn `config.yaml` reloads.
- Mid-flight route overrides (`AgentRunner.updateTurnRoute`) explicitly re-resolve and update the profile for the target route before the next retry iteration.

### 4. Client Thinking Control Lifecycle
- **Transient Loading State:** When route metadata is being fetched, the selector renders a distinct `Loading...` chip (`route_thinking_mode_loading`), never premature `Unavailable`.
- **Authoritative Unknown:** An authoritative `unknown` status renders the Client's own honest unreported state: the visible disabled chip `Not reported` (`route_thinking_mode_unknown`, `thinkingModeUnknownLabel` / `thinkingModeUnknownTooltip`) with its explanation. It never renders a level, a synthetic `Default`/provider-managed chip or a reserved omission value, and it stays distinct from a resolved no-control route (`route_thinking_mode_no_control`) and from a route that carries no thinking transport (`Unavailable`). Unknown evidence never rewrites a stored explicit choice.
- **Omission on the Wire vs. Client Admission:** A null, empty or whitespace-only `thinking_mode` is the Agent's wire-level omission boundary: it emits no request field and resolves to `UseProviderDefault()` for callers that hold no effective explicit selection. That boundary is not a claim that a cleared Client selection must stay omitted — the Client resolves an effective selection first: with no valid saved explicit value it admits the route's known valid native default as a real selection through its own composer selection path and sends that exact option (Plan 77 / Task 77K), so a native default is applied, never merely annotated. The declared default is disclosed by the menu-only `thinkingModeProviderDefaultHint` line below that option's own row inside the expanded menu, and a route whose declared default is unknown or absent marks no row. There is no synthetic `Default` row.
- **Always a Selected Value (user rule 2026-10-21):** a selectable control never shows an empty or "Not selected" state. When there is no valid explicit choice and no layer declares a valid default, the chip shows the localized selected state `Provider default` (`thinkingModeProviderDefaultSelectedLabel`); the next send carries no thinking field. The menu still lists only the declared options, and showing either the filled default or `Provider default` never writes a session or device preference: only an explicit menu choice writes.
- **Restart Persistence:** an explicit pick is stored on the session row and in the route-scoped preference store, and survives an agent restart (startup recovery and turn revalidation restore it even while models.dev is not yet hydrated, because an `unknown` route passes it through) and a capability-revision change. After a Client restart the selected conversation may first be restored as an identity-only placeholder; when its authoritative summary arrives, the conversation's own stored pick replaces the device-level last pick as the next-send value, in memory only, so the chip and the next turn agree.
- **Cache Reuse Without Flicker:** When returning to a previously loaded route on the same provider instance and agent, the cached descriptor is displayed immediately without flicker.
- **Route & Device Isolation:** Identical model IDs across different provider instances or different agents are strictly isolated; snapshots are invalidated on device/agent change. Asynchronous snapshot publication is accepted only by a route selector matching the publication's canonical logical identity (`DeviceConfig.canonicalDeviceKey`), and model cache updates are admitted only when the row owns the event's device id (`ownsProviderDeviceId`), so distinct account devices reporting the same hardware id remain isolated. A failed `model.snapshot` on an active device retries once when that device comes back Online.
- **Superseded Requests & Race Protection:** In-flight snapshot responses for superseded route selections are dropped, and a delayed cache result or capability completion cannot roll back a newer pushed appearance/model snapshot; a later failure cannot clear a newer successful publication. Revalidation captures session ID and ensures no silent selection reset occurs on superseded sessions.

### 5. Attachment Replay Admission & Early Turn Blocked Notification
- **Replay Admission Query:** During replay edit or retry turns, `commitSoftRewindAdmission` commits the replacement root user message inside a transaction and associates retained attachments with `status = 'attached'`. `AttachmentStore.resolveAdmissionPaths` and `loadAdmission` permit attachments with `status = 'staged' OR (status = 'attached' AND EXISTS (SELECT 1 FROM messages WHERE session_id = user_attachments.session_id AND message_id = user_attachments.message_id AND request_id = user_attachments.admission_id AND history_status = 'active'))`. The queued turn executor (`LocalRuntimeCatalog.buildTools`) reliably resolves disk paths for retained attachments while cross-request, cross-session, superseded, or corrupted attachments remain fail-closed.
- **Early Failure Terminal Outcome (Task 125):** When a fresh turn fails outside the engine's typed recovery (e.g. attachment admission, tool resolution, catalog build, workspace or execution-root resolution), `SessionTurnExecutor.runTurn` terminalizes exactly its owned work item as `SessionWorkState.cancelled`, clears only a notice owned by its run, and answers once with a `final_answer` carrying `error_code: turn_failed`. Clients and the CLI see the outcome at once (no 90-second timeout or UI hang) and the session queue drains. A failed **resume** keeps its checkpoint: it stays `blocked` with a forced blocked notice and a recorded suspended run, so Retry and Change Provider can claim it.
- **Replay Execution Pipeline & Transport Isolation:** Replay turn execution exercises the full queued `SessionTurnExecutor` -> `AgentRunner` -> provider serialization adapter pipeline (`BaseOpenAIAdapter` / `BaseAnthropicAdapter`). `ProviderRequestTransport` enforces clear ownership boundaries: scoped requests create per-request owned HTTP clients closed upon request completion or cancellation (`_ownsClient = true`). For isolated test environments, `requestClientFactory` injects fresh request-owned clients per call. Unscoped operations (such as model catalog discovery) reuse `adapterSharedClient` unowned (`_ownsClient = false`), preserving shared client instances without accidental closure.
- **Client Replay Error Guidance & Lost-ACK Reconciliation:** On the client side, inline replay turn dispatches wrap execution in bounded exception handling (`try / catch / finally`). The client distinguishes confirmed rejections from unconfirmed transport drops (`disconnected`, `invalid_response`, `timeout`, `unconfirmed`). When delivery outcome cannot be confirmed, the UI surfaces honest unconfirmed-outcome guidance (`"Replay outcome could not be confirmed. Check conversation history before retrying."` or `"Disconnected from agent. Reconnect and check conversation history before retrying."`) rather than generic failure messages encouraging blind resend. Editor text and attachments are preserved with zero automatic resend, allowing manual user retry after checking history. In the event of a dropped transport acknowledgement where the backend accepted the turn, reconciliation occurs authoritatively through backend history updates and revision advancement, dismissing the superseded inline editor without duplicate client commits. Test coverage validates this presentation and state reconciliation seam at the cubit/repository boundary; daemon transaction rollback and socket reconnection remain governed at the gateway integration boundary.
