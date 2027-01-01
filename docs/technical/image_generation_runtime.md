---
title: "Image Generation Runtime"
description: "Agent-only Codex and API-key image bindings (OpenAI, Gemini, xAI, OpenRouter, OpenCode Zen), the stored image provider choice, and the off-by-default generate_image trial tool: transport, permission, media, safe failures, recovery, and the owner live trial."
---

# Image Generation Runtime

## Scope and trial switch

Card 823 card 1 adds one Agent-only image-generation binding and the
`generate_image` tool behind an off-by-default trial switch. Task 1369 (card
842) adds the OpenAI API-key binding, the stored image provider choice, the
Agent page task row, and provider-scoped permission wording. Task 1386 (card
843) adds a Gemini API-key binding and an xAI API-key binding as further
candidates in the same stored choice. Task 1395 (card 844) adds an OpenRouter
API-key binding and an OpenCode Zen API-key binding as further candidates in
the same choice. Task 1422 (card 877) adds one optional source picture
(`image_path`) to `generate_image`: the OpenAI API-key and Codex bindings send
it to their provider's image edit endpoint. Task 1446 (card 878) extends the
same one-picture send to the Gemini, xAI, and OpenRouter bindings where each
provider's official documentation states it for the model and route Sanad
uses; the OpenCode Zen binding stays at no because its official documentation
does not state an edit route or shape for `muse-image-2.0`. This Agent part
does not add Client UI (the models-page change sheet and its strings are the
Client remainder); masks, variations, and a hosted relay are unchanged.

`Config.imageGenerationTrial` reads `IMAGE_GENERATION_TRIAL` and defaults to
`false`. The setting is a trial switch, not a user feature flag. While it is
false, the per-turn catalog is byte-identical to a build without this feature:
no tool specification, schema, or description changes.

`LocalRuntimeCatalog` asks its optional `ImageGenerationBindingResolver` only
when the trial switch is true. The daemon wires the resolver to
`resolveImageGenerationBinding`, which asks `ImageGenerationProviderSelection`
(`agent/lib/core/provider_runtime/image_generation/image_generation_provider.dart`).
The selection is the single owner of which connection makes pictures:
`IMAGE_GENERATION_PROVIDER` is the stored choice (the chosen connection's
instance id, written through the device setting `image_generation_provider`;
only letters, digits, hyphens and underscores are accepted; empty clears it), and when stored it is authoritative. Without a stored choice
a signed-in `openai-codex` provider instance (OAuth record that is not
`relogin_required` and still carries an access token) comes first, then an
`openai` connection whose API key exists and whose effective base URL is the
fixed OpenAI address. A stored choice of any of the six image templates
(`openai-codex`, `openai`, `gemini`, `xai`, `openrouter`, `opencode-zen`)
resolves to that connection; Gemini, xAI, OpenRouter, and OpenCode Zen are
never picked without a stored choice. An expired or nearly expired ChatGPT default remains
selected but not ready; it does not switch to the paid API key. An unavailable
stored choice likewise never switches providers. A not-ready selection or a
disabled trial adds no image tool to the turn.

## Codex image binding

`agent/lib/core/provider_runtime/image_generation/` owns the provider-neutral
types and the Codex implementation. One call is one image; an optional source
picture makes it one edit request (see [Source picture (image editing)](#source-picture-image-editing)).
With no source picture there is no input image, mask, variation, or
multiple-image output.

| Field | Value |
|---|---|
| endpoint | `POST https://chatgpt.com/backend-api/codex/images/generations` (generation); `POST https://chatgpt.com/backend-api/codex/images/edits` when a source picture is sent |
| body | `{prompt, model: "gpt-image-2", n: 1, quality, size, background: "opaque"}`, plus `images: [{image_url: data URL}]` for an edit |
| quality | `low`, `medium`, `high` (tool default `low`) |
| size | `square` → `1024x1024`, `portrait` → `1024x1536`, `landscape` → `1536x1024` (tool default `square`) |
| read timeout | 300 seconds for the image POST; the tool execution timeout is 330 seconds |
| retries | none; each call uses a fresh native HTTP client rather than an ambient retry client; never refreshes or writes credentials |
| redirects | never followed; any 3xx answer is refused and discarded without reading it for success |
| response | first `data[0].b64_json` only, decoded and validated as PNG/JPEG/WebP within the shared `ImagePolicy` limits |
| correlation | fresh `x-codex-image-turn-id` per attempt |

Headers are rebuilt at request time from the current OAuth access token:
`Authorization: Bearer`, `Content-Type`, `Accept`, `originator: sanad-agent`,
`User-Agent: SanadAgent/<version>`, and `x-codex-image-turn-id`.
`ChatGPT-Account-ID` and `x-openai-internal-codex-residency` are derived from
the access-token JWT claims each time and are never stored, logged, or placed in
secret records. Sanad's originator and user agent are deliberately its own, not
the reference client's strings; acceptance of this exact wire, originator, and
user agent is unproven until the live trial below.

The binding reads the credential immediately before request construction and
the single POST, and never refreshes a token or writes credential state. A
missing, disconnected, relogin-required, or expired (within 60 seconds of
expiry) sign-in returns a safe authentication failure asking to sign in to
ChatGPT again before any HTTP request; a disconnect before that read wins and
sends nothing. Unknown body fields, empty `data`, malformed/empty base64,
non-image bytes, and responses over the bounded body or image limit are
typed safe failures. The image limit is the shared preparation input limit
(`ImagePolicy.maxInputBytes`, 20 MiB decoded), and the base64 and body caps are
derived from it; preparation then brings an accepted picture under the 4 MiB
base64 ceiling before it is stored. HTTP 401, 402, 403, and 429 map to fixed safe messages;
other non-200 statuses report only the status code. No raw provider body, token,
account id, or prompt enters errors or logs.

## OpenAI API-key image binding

`OpenAiImageBinding` (`openai_image_binding.dart`) sends the same one-image
request through the OpenAI Images API. The official developer guide and API
reference were read on 2027-01-01 (`developers.openai.com/api/docs/guides/image-generation`,
`developers.openai.com/api/reference/resources/images/methods/generate`).

| Field | Value |
|---|---|
| endpoint | `POST https://api.openai.com/v1/images/generations` (the only address called) |
| model | `gpt-image-2.6-flare` |
| body | `{prompt, model, n: 1, quality, size}` |
| quality, size | the same three qualities and three sizes as the Codex binding |
| response | `data[0].b64_json` only; base64 answers are the default for these models, `url` is not requested |
| headers | `Authorization: Bearer <API key>`, `Content-Type: application/json`, `Accept: application/json`, `User-Agent: SanadAgent/<version>` |
| redirects | never followed; any 3xx answer is refused |
| retries | none; one POST per call |

The connection address is fixed: a connection whose effective base URL is not
`https://api.openai.com/v1` (trailing slash ignored) is refused before the key
is read or anything is sent. The binding checks the current address after
approval, so a pending request cannot use a stale connection address. The API
key is read at request time from the instance
credential and only enters the `Authorization` header; it never appears in a
failure message, log, or tool result. A missing key returns an authentication
failure naming OpenAI. HTTP 401, 402, 403, and 429 map to fixed OpenAI-worded
messages; other non-200 statuses report only the status code. Every real
binding shares one transport owner
(`image_generation_http.dart`, `HttpImageGenerationBinding`): blank and
pre-cancel checks, one non-redirected POST with a fresh client, the durable
`onRequestSent` marker before sending, bounded response body read, base64
decode and image sniffing under the shared `ImagePolicy` 20 MiB limit, and the
unknown-outcome wrapper for timeout, cancel-after-send, and transport failure.
Each binding classifies its decoded reply (`readReply`), so a documented
refusal, a provider-reported failure, and an answer without a picture stay
distinct outcomes and raw provider text never enters an error.

## Gemini API-key image binding

`GeminiImageBinding` (`gemini_image_binding.dart`) sends the same one-image
request through the Gemini Interactions API. The official image-generation,
pricing, model, deprecation, and Interactions API reference pages were read on
2027-01-01 (`ai.google.dev/gemini-api/docs/image-generation`,
`/docs/pricing`, `/docs/models/gemini-3.1-flash-lite-image`,
`/docs/deprecations`, `ai.google.dev/api/interactions-api`,
`ai.google.dev/gemini-api/docs/interactions#data-storage-retention`).

| Field | Value |
|---|---|
| endpoint | `POST https://generativelanguage.googleapis.com/v1beta/interactions` (the only address called) |
| model | `gemini-3.1-flash-lite-image` (stable, released June 2026, no shutdown date; the pages name it the fastest and cheapest Gemini image model, $0.0336 per 1K image, $0.25 per 1M input tokens) |
| body | `{model, store: false, input: [{type: "text", text: prompt}], response_format: {type: "image", aspect_ratio, image_size: "1K"}}` |
| quality | not a Gemini wire field; nothing is sent for it and the reported quality stays unknown |
| size | `square` → `1:1`, `portrait` → `2:3`, `landscape` → `3:2`, all at `1K` (the model supports 1K only; 2K and 4K are unsupported) |
| response | inline base64 picture from the first `steps[]` `model_output` block of type `image` (`data`); inline delivery is the default, and a URI-only answer is no picture, never downloaded |
| headers | `x-goog-api-key: <API key>`, `Content-Type: application/json`, `Accept: application/json`, `Api-Revision: 2026-05-20`, `User-Agent: SanadAgent/<version>` |
| redirects, retries | never followed; one POST per call |

The connection address is fixed: a connection whose effective base URL is not
`https://generativelanguage.googleapis.com/v1beta/openai` (trailing slash
ignored) is refused before the key is read or anything is sent. The API key is
read at request time from the instance credential and only enters the
`x-goog-api-key` header; the URL never carries it and it never appears in a
failure message, log, or tool result. A missing key returns an authentication
failure naming Gemini. HTTP 401, 402, 403, and 429 map to fixed Gemini-worded
messages and other non-200 statuses report only the status code; raw provider
text never enters an error.

A Gemini answer is classified into three distinct outcomes:

- **Subject refusal (`contentRefused`)** only with the documented evidence: the
  interaction status is `completed`, it carries non-empty model text, and it
  contains no picture block. The Interactions pages document no block-reason
  field on the response, so nothing else is labelled a refusal.
- **Provider fault (`providerFailed`)** when the interaction status is anything
  other than `completed` (for example `failed`, `incomplete`, or `cancelled`):
  Gemini reported the request as failed or incomplete. Provider text is not
  copied into the error.
- **No picture (`emptyData`)** for every other answer without inline data: a
  completed interaction without text or image, or an image block that carries
  only a `uri` address ("returned no picture, only an address"). An address is
  never downloaded and no second request is sent.

The request sets `store: false`. The Interactions API stores every Interaction
object by default (55 days on the paid tier, 1 day on the free tier) and
allows `store=false` for any interaction; this call is single-turn, never uses
background execution or `previous_interaction_id`, so nothing needs to be
retained. No preview or shutdown-marked model id is
used (`gemini-2.5-flash-image` is deprecated with a 2027-03-15 shutdown date).

A source picture goes on the same Interactions endpoint as one extra input
block after the text block: `{type: "image", mime_type, data}` where `data`
is the base64 payload without the `data:` prefix (the documented REST edit
example on `ai.google.dev/gemini-api/docs/image-generation`, read
2027-01-01). The model page for `gemini-3.1-flash-lite-image` states Image
and Text inputs and Image + Text output (`/docs/models/gemini-3.1-flash-lite-image`,
read 2027-01-01). Google's image-specific guide limits the whole inline
request to 20 MB and lists PNG, JPEG, WebP, HEIC, and HEIF
(`/docs/image-understanding`, read 2027-01-01). Sanad accepts PNG, JPEG, and
WebP only and applies that stricter image-specific limit rather than the
100 MB generic inline limit (`/docs/file-input-methods`, read 2027-01-01).
The 20,000,000-byte ceiling includes base64, the UTF-8 prompt, and the JSON
envelope and is checked before paid approval.

## xAI API-key image binding

`XaiImageBinding` (`xai_image_binding.dart`) sends the same one-image request
through the xAI Images API. The official image-generation guide, pricing page,
`grok-imagine-image` model page, and OpenAPI specification were read on
2027-01-01 (`docs.x.ai/developers/model-capabilities/images/generation`,
`docs.x.ai/developers/pricing`, `docs.x.ai/developers/models/grok-imagine-image`,
`docs.grok.com/openapi.json`).

| Field | Value |
|---|---|
| endpoint | `POST https://api.grok.com/v1/images/generations` (the only address called) |
| model | `grok-imagine-image` ($0.02 per image; the cheapest standard model, no shutdown date) |
| body | `{prompt, model, n: 1, aspect_ratio, response_format: "b64_json"}` |
| quality | the guide documents `quality` for `grok-imagine-image-2.0` only, so nothing is sent for it and the reported quality stays unknown |
| size | `square` → `1:1`, `portrait` → `2:3`, `landscape` → `3:2` (default 1k resolution; omitted) |
| response | `data[0].b64_json` only; a URL-only answer is no picture, never downloaded |
| headers | `Authorization: Bearer <API key>`, `Content-Type: application/json`, `Accept: application/json`, `User-Agent: SanadAgent/<version>` |
| redirects, retries | never followed; one POST per call |

The connection address is fixed to the official xAI addresses: the template
default `https://api.grok.com/v1` or its legacy alias `https://api.x.ai/v1`;
any other address is refused before the key is read or anything is sent, and
the call still goes only to `api.grok.com`. The API key is read at request time
from the instance credential and only enters the `Authorization` header; the
URL never carries it and it never appears in a failure message, log, or tool
result. A missing key returns an authentication failure naming xAI. HTTP 401,
402, 403, and 429 map to fixed xAI-worded messages and other non-200 statuses
report only the status code; raw provider text never enters an error.

The synchronous xAI REST schema documents no refusal or moderation field
(moderation appears only in the SDK response object, not in the REST answer),
so xAI never produces a refusal outcome: every answer without inline data,
including an empty `data` list or an entry that carries only a `url`, fails as
`emptyData` with "returned no picture" ("returned no picture, only an
address" for a URL-only answer). No field is invented for a moderation signal,
the address is never downloaded, and no second request is sent.

The generation schema carries no image field. For a source picture the
binding posts to the documented edit endpoint
`POST https://api.grok.com/v1/images/edits` with the same model and
`image: {url: <data URL>}` (official Image Editing guide, REST Images
reference, and OpenAPI specification, read 2027-01-01:
`docs.x.ai/developers/model-capabilities/images/editing`,
`docs.x.ai/developers/rest-api-reference/inference/images`,
`docs.grok.com/openapi.json`; the OpenAPI edit schema's model example is
`grok-imagine-image` and the model page states a text, image → image
modality for it, `docs.x.ai/developers/models/grok-imagine-image`). The
`ImageUrl` schema documents JPEG, PNG, or WebP data URLs and no service
size limit, so the binding states the shared local 20 MiB ceiling, as the
Codex binding does. A single-image edit sends no `aspect_ratio`: the schema
states it auto-detects from the input image.

## OpenRouter API-key image binding

`OpenRouterImageBinding` (`openrouter_image_binding.dart`) sends the same
one-image request through the OpenRouter Image API. The official Image
Generation page, its per-model endpoint records, and the public
`GET https://openrouter.ai/api/v1/images/models` list were read on 2027-01-01
(`openrouter.ai/docs/guides/overview/multimodal/image-generation`).

| Field | Value |
|---|---|
| endpoint | `POST https://openrouter.ai/api/v1/images` (the only address called) |
| model | `openai/gpt-image-2` (supports `quality`, `aspect_ratio`, `n`, and inline base64; $0.00003 per output image token plus $0.000005 per prompt token. There is no flat per-image price; the documented high-quality 1536×864 example costs $0.13.) |
| body | `{model, prompt, n: 1, quality, aspect_ratio, response_format: "b64_json"}` |
| quality, size | the same three qualities as the Codex binding; `square` → `1:1`, `portrait` → `2:3`, `landscape` → `3:2` |
| response | `data[0].b64_json` only; inline base64 is the documented default and a URL-only row is no picture, never downloaded |
| headers | `Authorization: Bearer <API key>`, `Content-Type: application/json`, `Accept: application/json`, `User-Agent: SanadAgent/<version>` |
| redirects, retries | never followed; one POST per call |

The connection address is fixed: a connection whose effective base URL is not
`https://openrouter.ai/api/v1` (trailing slash ignored) is refused before the
key is read or anything is sent. The API key is read at request time from the
instance credential and only enters the `Authorization` header; the URL never
carries it and it never appears in a failure message, log, or tool result. A
missing key returns an authentication failure naming OpenRouter. HTTP 401, 402,
403, and 429 map to fixed OpenRouter-worded messages and other non-200 statuses
report only the status code; raw provider text never enters an error.

The page documents no refusal field on a successful answer, so OpenRouter never
produces a refusal outcome: every answer without inline data, including an
empty `data` list or a row that carries only a `url`, fails as `emptyData` with
"OpenRouter returned no picture" ("OpenRouter returned no picture, only an
address" for a URL-only row). The address is never downloaded, no second
request is sent, and the 402/403 billing-error `error.metadata.limit_source`
values are not copied into any message.

A source picture goes on the same endpoint as `input_references` with one
`{type: "image_url", image_url: {url: <data URL>}}` entry (official Image
Generation page, "Image-to-Image (Reference Images)", read 2027-01-01:
`openrouter.ai/docs/guides/overview/multimodal/image-generation`). The
public model list entry for `openai/gpt-image-2` declares
`input_references` range 0–16 and an image input modality, with no
per-reference size limits advertised (`GET /api/v1/images/models`, read
2027-01-01). The page documents base64 `data:image/...` URLs without
enumerating MIME types, so the binding states the shared local admission
formats (PNG, JPEG, WebP) and the shared local 20 MiB ceiling, as the Codex
binding does; the provider may still reject a picture outside its own
limits.

## OpenCode Zen API-key image binding

`OpenCodeZenImageBinding` (`opencode_zen_image_binding.dart`) sends the same
one-image request through the OpenCode Zen console's OpenAI-compatible Images
path. The official Console models page, the Images API page, and the public
`GET https://opencode.ai/inference/v1/models` list were read on 2027-01-01
(`opencode.ai/docs/zen/`, `opencode.ai/docs/console/api/images`).

| Field | Value |
|---|---|
| endpoint | `POST https://opencode.ai/inference/openai/v1/images/generations` (the only address called) |
| model | `muse-image-2.0` (Muse Image 2; the public catalog lists it under `api.images` on this OpenAI Images base URL at $0.01 per output image) |
| body | `{model, prompt, n: 1, quality, size}` |
| quality, size | the same three qualities as the Codex binding; the three pixel sizes `1024x1024`, `1024x1536`, `1536x1024` (the page documents `auto` or an exact `WIDTHxHEIGHT`) |
| response | `data[0].b64_json` only; the console never returns an image URL, and a URL-only row is reported as no picture, never downloaded |
| headers | `Authorization: Bearer <API key>`, `Content-Type: application/json`, `Accept: application/json`, `User-Agent: SanadAgent/<version>` |
| redirects, retries | never followed; one POST per call |

The connection address is fixed: a connection whose effective base URL is not
`https://opencode.ai/inference/openai/v1` (trailing slash ignored) is refused
before the key is read for dispatch or anything is sent. Zen's Images API
specifies the same OpenAI Images request and reply for models on this catalog
route. Its example uses `gpt-image-2.5-sunburst`, which the pricing page lists
at $1.00 per image plus token charges; Sanad uses the cheaper Muse entry from
the live catalog. The API key is read at request time from
the instance credential and only enters the `Authorization` header; the URL
never carries it and it never appears in a failure message, log, or tool
result. A missing key returns an authentication failure naming OpenCode Zen.
HTTP 401, 402, 403, and 429 map to fixed OpenCode Zen-worded messages and other
non-200 statuses report only the status code; raw provider text never enters an
error.

The Zen Images page documents no refusal field for OpenAI image models, so
OpenCode Zen never produces a refusal outcome: every answer without inline
data, including an empty `data` list or a row that carries only a `url`, fails
as `emptyData` with "OpenCode Zen returned no picture" ("OpenCode Zen returned
no picture, only an address" for a URL-only row). A failed or withheld row is
not parsed for provider text, the address is never downloaded, and no second
request is sent.

No source picture is sent on this binding. The official Images page lists
only `gpt-image-2.5-sunburst` for the OpenAI Images generations-and-edits
route, its generation field table carries no image field, and its OpenAI
edit section documents multipart `image[]` uploads for that listed model
(`opencode.ai/docs/console/api/images`, read 2027-01-01). `muse-image-2.0`
is not listed on that route; the live model list describes it as an editing
model and provides the OpenAI Images base URL, but does not identify a
concrete edit path or request shape for it
(`GET https://opencode.ai/inference/v1/models`, read 2027-01-01). The
documentation therefore does not state that the model and endpoint Sanad
uses accept a source picture, so the capability stays false and the tool
does not offer `image_path` on this route.

All six real bindings expose non-secret provider facts through
`ImageGenerationProviderInfo`: `providerIdentity` (`openai-codex:<instance id>`,
`openai:<instance id>`, `gemini:<instance id>`, `xai:<instance id>`,
`openrouter:<instance id>`, or `opencode-zen:<instance id>`),
`providerName` (the connection's display name),
`providerPlace` (`cloud`), the wire model, and `isPaid` (true only for the five API-key bindings).
The models-page task row in `ProviderPageProjection` stays non-executable
and `not_ready` while the trial is off. With the trial on, it uses the same
selection: a ready choice is `chosen`, `executable: true` with
`provider_instance_id`, `provider_name`, `place`, and `model`; a stored choice
or expired ChatGPT default that cannot run is `not_ready` with its `reason`
when the connection still exists; without a selection the row is `not_chosen`. While the trial is on the row also reports
`candidates`: every connected `openai-codex`/`openai`/`gemini`/`xai`/`openrouter`/`opencode-zen` instance with
`provider_instance_id`, `provider_name`, `template_id`, `place`, `model`,
`ready`, optional `reason` (`sign_in_required`, `sign_in_expired`,
`key_missing`, `address_changed`), and `selected` for the connection the
selection resolves. Candidates from all six templates use the same preflight as their bindings: the
ChatGPT token rule, the key-must-exist rule, and the fixed connection address;
`reason` is `sign_in_required`, `sign_in_expired`, `key_missing`, or
`address_changed`. A Gemini, xAI, OpenRouter, or OpenCode Zen connection is
offered as a candidate and can be chosen, but is never picked without a stored
choice. A ChatGPT token expiring within 60 seconds is `sign_in_expired` and not ready,
and a stale ChatGPT choice stays visible as not ready without switching to the
paid OpenAI connection, whether the choice was stored or implicit.

On the Client the `image_generation` task row offers Choose when no connection
is chosen and Change when one is chosen or needs attention (a stored
connection that is not ready shows as not ready). A removed connection stays
not ready and offers Choose so the user can replace it. The action opens the image
generation Change sheet (`models_image_generation_change_sheet.dart`), built
from the same `ModelsChange*` widgets as the search sheet: the Agent's
candidates with their readiness, the chosen one marked, and an Add a provider
action opening the existing add-provider sheet. Choosing a ready candidate
writes the device setting `image_generation_provider`; a not-ready candidate
cannot be chosen. Without `candidates` (an older Agent) the row keeps its
value with no button, and trial off stays Coming soon.

## Source picture (image editing)

The official OpenAI pages and the open Codex source were read on 2027-01-01.
Task 1446 (card 878) read the official Gemini, xAI, OpenRouter, and OpenCode
Zen pages and model lists on 2027-01-01; each provider section above carries
its own links and findings.

**OpenAI Images edits** (`developers.openai.com/api/reference/resources/images/methods/edit`,
`.md` form; guide `developers.openai.com/api/docs/guides/image-generation`,
"Edit Images" and "Continue an edit with Zero Data Retention"):

| Fact | Value |
|---|---|
| address | `POST https://api.openai.com/v1/images/edits` |
| body form | `Content type: application/json`; `images` is an array of 1–16 `{file_id, image_url}` objects (`minItems: 1`, `maxItems: 16`) |
| one source picture | `images: [{image_url: "data:image/png;base64,<base64>"}]` with `prompt`, `model`, `n: 1`, `quality`, `size` |
| formats | PNG, JPEG, or WebP (the guide lists these for one image per turn and as the required raster input for edits) |
| size | `image_url` max length 20,971,520 characters; the OpenAI binding declares this data-URL ceiling and sends the original source bytes unchanged |
| model | `gpt-image-2.6-flare` is listed for this endpoint (the reference's default for a new edit is `gpt-image-2.6-sunburst`) |
| quality, size | `low|medium|high` (the reference also accepts `auto`); `auto|1024x1024|1536x1024|1024x1536` |

**Codex image service** (`agent/lib/core/provider_runtime/image_generation/codex_image_binding.dart`
sends generation to `https://chatgpt.com/backend-api/codex/images/generations`;
the open source is `github.com/openai/codex`):

| Fact | Value |
|---|---|
| address | `codex-rs/codex-api/src/endpoint/images.rs`: `ImagesClient.edit` posts JSON to `images/edits` under the active provider base URL; `codex-rs/model-provider-info/src/lib.rs` sets `CHATGPT_CODEX_BASE_URL = "https://chatgpt.com/backend-api/codex"` → `POST https://chatgpt.com/backend-api/codex/images/edits` |
| body form | `codex-rs/codex-api/src/images.rs`: `ImageEditRequest { images: Vec<ImageReference>, prompt, model, n?, quality?, size?, background?, output? }`, sent as JSON; `codex-rs/protocol/src/models.rs` defines untagged `ImageReference` as `{image_url}` or `{file_id}` |
| one source picture | `codex-rs/ext/image-generation/src/tool.rs`: the tool reads each referenced picture locally, prepares it with `load_for_prompt_bytes(..., PromptImageMode::Original)`, and sends `ImageReference::Inline { image_url: "data:<mime>;base64,<...>" }` |
| formats | the shared Sanad admission and preparation accept PNG, JPEG, and WebP (the same content check as `view_image`/`show_image`) |
| size | the binding declares the data-URL ceiling computed from the shared 20 MiB raw input limit (`ImagePolicy.maxInputBytes`) plus the `data:image/webp;base64,` prefix; the Codex tool allows at most 5 referenced pictures (`MAX_EDIT_IMAGES = 5`) |

The binding interface carries `acceptsSourcePicture`, `sourcePictureLimits`
(nullable; null means the binding does not take a source picture), and the
request carries an optional `ImageGenerationSourcePicture` (`dataUri`). Each
binding states its own upload limits as `ImageGenerationSourcePictureLimits`
(accepted MIME types and maximum encoded data-URL characters): `OpenAiImageBinding`
takes PNG, JPEG, and WebP up to 20,971,520 data-URL characters and
`CodexImageBinding` takes the same formats up to the data-URL length of the
shared 20 MiB raw input ceiling. `GeminiImageBinding` takes PNG, JPEG, and
WebP only when the complete encoded inline request fits 20 MB (see its
section). `XaiImageBinding` and `OpenRouterImageBinding` take the same
three formats up to the shared 20 MiB ceiling, as no service limit is
documented for them. `OpenAiImageBinding` and `CodexImageBinding` return
true and send one JSON POST to the edit address above with
`images: [{image_url: <dataUri>}]` added to their existing body (task 1422).
`GeminiImageBinding` returns true and adds the documented image input block
to the same Interactions request, splitting the data URL into MIME type and
base64 data. `XaiImageBinding` returns true and posts the documented edit
body to `/v1/images/edits` with the same model. `OpenRouterImageBinding`
returns true and adds the documented `input_references` entry to the same
Images request. `OpenCodeZenImageBinding` inherits `false` and the shared
transport refuses a source picture with `invalidRequest` before preparing
or sending, because the official Zen documentation does not state an edit
route or shape for `muse-image-2.0` (task 1446). Redirects, one-POST,
header-only keys, response reading, unknown-outcome handling, and media
storage are unchanged.

## `generate_image` tool contract

`generate_image` is built by
`agent/lib/capabilities/runtime/tool_builders/generate_image_tool.dart` and
executed by
`agent/lib/capabilities/runtime/workspace_tools/generate_image_handler.dart`.
Its schema accepts only `prompt` (required, non-blank), `quality`
(`low|medium|high`, default `low`), and `size` (`square|portrait|landscape`,
default `square`), plus optional `image_path` only when the chosen binding
reports `acceptsSourcePicture` and non-null `sourcePictureLimits`; unknown keys
are rejected. The source is `builtin_local`
`sanad-agent.image_generation`, the permission class is the existing
`image_generation` ability wire value, workspace is not required, approval is
`{mode: default, sensitive: true, scope: once}`, the execution target is
`local_runtime`, and it is not restart-replay-safe.

Validation runs before permission. A blank prompt, unknown argument, invalid
quality or size, a source picture for a binding that does not accept one, or a
pre-cancelled call returns a typed invalid-input or execution failure without
asking or sending. `image_path` is a picture of this conversation (attached,
generated, or shown) or of the workspace; it passes through the one shared
source-picture owner in
`agent/lib/capabilities/runtime/workspace_tools/view_image_handler.dart`
(`loadAdmittedSourcePicture`) that also serves `view_image` and `show_image`, so
local-link decoding, admitted-attachment matching, workspace scope,
external-path approval (`authorizeExternalWorkspacePath` for `generate_image`),
one-file check, the 20 MiB input limit, and the prepared content check are
identical. Path and content checks run first; a refused source returns a typed
failure and asks nothing. Edit input also rejects UNC/network-share spellings
before any file lookup; this additional check does not change the view or file
read tools. For a source picture, the original verified bytes are
sent unchanged: the 4 MiB prompt base64 ceiling does not apply, no shrinking or
re-encoding happens, and the shared local decode safety limits (20 MiB file,
edge, pixel, and frame bounds) still apply. After content sniffing and before
decoding or the paid permission question, the shared owner checks the binding's
format and data-URL limits and refuses with a clear reason (for example
`The selected image provider does not accept <mime> pictures.` or `The source
picture is too large for the selected image provider.`). The external-path read
approval carries the read-only note `Local picture read only; it is not sent to
a provider by this approval.`, propagates the call's cancellation scope, and the
cancellation state is checked again right before the bytes are read. In
`default` mode the paid call then asks once through
`PermissionManager` with display arguments containing the prompt, quality,
size, and a note; a real provider binding adds `provider`, `model`, and `place`
and words the note for the spend: `One paid image on your API key.` for the
paid OpenAI API-key binding, `One paid image.` for the ChatGPT binding. When a
source picture is sent the note adds `Your picture is sent to <provider name>.`
(or `the image provider` without provider facts), so the user sees that their
picture leaves the device. A binding that does not carry provider facts keeps
the provider-neutral ask.
Denial returns `permissionDenied` without sending. `full_access` runs without
asking. The non-secret `providerIdentity` is bound into the approval key
(`generate_image::<providerIdentity>` for text-only generation;
`generate_image_edit::<providerIdentity>` for uploads) and the permission call
identity, so a remembered generation approval never approves an upload and an
approval for one provider never covers another. Restart recovery replays the
original tool arguments without the permission-only identity.

The handler marks the attempt through the existing execution-progress callback
(`request_sent: true`) immediately before the single POST. One paid request is
sent at most once, after the permission: a timeout, cancel after send,
transport failure, or unclear end reports the unknown outcome and never
repeats, redirects are never followed, and the key stays only in its header.
The stored picture is the provider's result; the source file is only read and
is never changed or replaced. History, retry after restart, and the Client need
no change: the tool result and media identity are unchanged, `image_path` is
ordinary tool input that survives restart with the other arguments, the
approval/resume path replays the same arguments, and the Client already reads
`generate_image` from its prompt and typed result. Diagnostic request dumps
(`LLMPayloadSanitizer`) redact `image_path` to `[path redacted]` in both
structured argument maps and serialized JSON argument strings, while the live
call and continuation checkpoint keep the real path.

On success it normalizes the verified bytes through the shared `ImagePreparation` owner,
stores them best-effort through `ToolResultMediaStore` under the existing
view-image identity (`session_id`, `tool_call_id`, block index 1), and returns a
typed text-then-image result. The text states dimensions, MIME, requested
quality/size, and any differing quality/size from the known wire values; other
metadata is not copied into the tool text. A failed
store write never discards the inline image block.

A stored generated picture is named `<media_id>.<png|jpg|webp>`; only generated
pictures carry an extension, so older bare files stay readable and no migration
is needed. The success text then ends with `Saved file: file:///...` for that
file; when nothing was stored there is no link. The file is the prepared picture,
which may be re-encoded from the provider's bytes. `view_image`, `file_read` and
the search tools accept the link exactly as they accept an attachment link: the
conversation's own files only, through the one admitted-file matcher, with no
write authority. A missing or replaced entry is refused as unavailable. The grant
is read from the conversation's media folder at each turn, so it survives restart
and compaction; within the generating turn the stored path is added to the turn's
scope. Without a workspace and without any earlier file, the read tools are
registered at that moment and offered from the next model step. The earlier
runtime context asks for a workspace only for project files, terminal commands,
or file tools that are not offered.

The link is ordinary tool-result text: it stays verbatim in the retained tail and
reaches the compaction summary input, and it is visible wherever the tool result
is shown. `generate_image` is included
in `ViewImageMediaMetadata.mediaToolNames`, so existing local media projection,
durable pruning, and retrieval treat its image like the other media tools; card
2 owns any generated-specific naming or Client presentation.

Unlike `view_image` and `system_screenshot`, `generate_image` does not fail
closed on an unknown or unsupported current-route image-input capability. It
always returns the typed image block: routes that accept images receive pixels,
and text-only routes retain the stored image and its Agent media descriptor.
The Client tool row is titled
"Generate image" (localized) and shows the request prompt as its detail. The wire codec still
enforces route image-input capability before any pixels are sent to a model.

One INFO line is emitted on completion with status, byte count, dimensions,
quality, size, and elapsed milliseconds; failure logs contain only status,
failure kind, quality, size, and elapsed milliseconds. The approval and tool
call carry the prompt as normal tool input, not an HTTP dump. The transport
keeps tokens, account identity, and raw HTTP payloads out of Agent diagnostic
and tool-result projections.

## Outcome safety and recovery

The image call is non-idempotent and has no server idempotency key. After the
request is marked sent, a timeout, cancellation, transport failure before a
response, crash, or restart ends with the shared wording "The image request
outcome is unknown, may have been generated. It will not be retried
automatically." followed by the sent notice "The request was already sent and
may be charged. Do not call this tool again unless the user asks." The handler
also uses the notice when the response is unusable, oversized, or fails
preparation. For definitive refusals (401, 402, 403, 429), the result instead
asks the model to have the user resolve the issue, without suggesting a charge.
The unknown-outcome wording is shared by interrupted-tool resolution, history
healing, ambiguous checkpoint resume, and terminalization when persisted progress says
`request_sent: true`, and the execution coordinator. Cancellation before send
and permission denial send nothing and report plain cancellation or denial.
Provider failover and resumed history never re-dispatch `generate_image`; a
completed result resolves from its durable media reference and history, never by
generating again.

## Client presentation of generated pictures

`GeneratedPicturesTile` (`client/lib/features/conversations/presentation/widgets/tools/picture_result_tile.dart`) draws a `generate_image` picture at its own timeline place outside every tool group: no 72 pt group thumbnail, no group-title count, one picture at reply width, several two in a row in call order. The ordinary tools of a turn group exactly as if the generated calls were absent (title, count, thumbnails, no automatic opening), and the generated calls of the same turn collect in call order in one outside item, even when other tools interleave them. One generated call is drawn by `GeneratedPictureSlot`/`GeneratedPictureFailureTile` (`widgets/tools/picture_result_slot.dart`) and its waiting frame by `GeneratedPictureLoadingFrame` (`widgets/tools/picture_result_loading_frame.dart`).

Positive execution evidence reserves the frame: the Agent emits the additive `tool_execution_started` event (and the same `execution_started` marker on the running history row from its checkpoint progress) at the moment the call really begins after its own permission gate, and a call with no ask emits it too. A running call without that evidence stays in the tool group as today, so a call that will be denied never flashes a frame and an older Agent keeps today's row in the group until the picture arrives. A cancelled call stays outside with no spinner and uses the failure card style with a short localized status; its raw result stays in details.

The finished picture and its unavailable/failed states hydrate through the shared `MediaHydration` (`widgets/media/media_hydration.dart`) that `ViewImageToolCard` (`widgets/tools/view_image_tool_card.dart`) also uses, so a gone descriptor shows the unavailable answer with no fetch, a cold fetch failure shows the temporary failure surface and the single user-initiated `Retry` (key `generated_picture_retry_<id>`), and the slot never collapses to zero height. `MediaHydration` reuses the `UnavailableViewImage` and `TemporaryMediaSurface` owners (`widgets/media/media_failure_surface.dart`).

Failure copy is split on the Agent side: a provider refusal result keeps the model-directed `'Ask the user to resolve this before trying again.'` sentence in its result text and carries the user-facing message apart in `ToolExecutionResult.displayError`, persisted as metadata `display_error`; the live translator and the history projector forward it additively as `displayError`. The Client shows `displayError` under the localized failure title and never edits the result text, so an older result without `displayError` shows its text unchanged. Every generated call (picture, failure, cancelled) keeps its whole tool output reachable through a details chevron (`generated_picture_details_<id>`) that reveals the present `GenericToolTile`.

The projection marks these items `isGeneratedPictures` and reuses the existing media loader and conversation image catalog.

Inside one user turn, a call id repeated with the same arguments reaches the
binding at most once, also when a later provider request or a fallback provider
emits it: the result already in the turn's history answers the repeat (errors and
unknown outcomes included). A new user turn is a fresh call. Within a single
reply, only repeats with the same id and arguments are dropped before the
assistant message is stored. Distinct calls still require distinct provider ids
for reliable result pairing.

## Out of scope for this card

- Client generated-image card, gallery naming, or download naming (card 2/3).
- Generated-picture timeline placement (another branch).
- The provider ability execution declaration for `image_generation` and any
  further image provider.
- Image editing beyond one source picture: masks, variations, multiple images,
  or image editing for OpenCode Zen, whose official documentation does not
  state an edit route or shape for `muse-image-2.0` (task 1446).
- Hosted relay changes or a new media route.

## Owner live trial

The wire, originator, user agent, and plan acceptance are unproven until one
owner-run trial on the designated Test Home; no writer task runs this. From the
Test Home worktree with a signed-in Codex instance or an OpenAI API-key
connection in that Home, put
`IMAGE_GENERATION_TRIAL=true` in the Test Home `.env`, then start the matched
runtime:

```bash
sanad-dev run --home <test-home> --background
```

Ask the Agent in a fresh conversation to generate one image with the default
low quality and square size, then verify the permission card appears and
approve it once. Record only these facts: HTTP status (safe log line),
generated dimensions and file size, requested versus reported quality/size,
elapsed time, and whether the image appears and can be retrieved. Never record
the token, account id, residency value, raw request body, or raw response body.
After the trial, set the switch back to false unless the owner keeps the trial
enabled.
