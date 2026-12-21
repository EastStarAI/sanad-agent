---
title: "Multimodal Tool Results and View Image"
description: "Provider-neutral tool results, secure user attachments, tool-chosen image inspection, conversation media, durability, and binary-safety contract."
---

# Multimodal Tool Results and View Image

## Ownership

- `core/models` owns the transport-neutral serialized result types because they cross capability, engine, persistence, and adapter boundaries.
- `capabilities` owns result construction, image validation, path authorization, image policy, the unified `ImagePreparation` owner, and `view_image` execution.
- `engine` owns execution ordering, text/image batch budgets, canonical history insertion, the runner-owned ephemeral image preparation context for one model step, and provider-facing projection selection.
- provider adapters own wire translation only.
- evolution/runtime persistence owns atomic message/checkpoint mutation, user-attachment ownership, the durable tool-media store, and history pruning.
- interfaces expose binary-free events/history plus authenticated attachment/media admission and retrieval contracts.
- the agent owns attachment bytes and executable paths. The client owns draft selection and transient rendering only; it never becomes durable media or filesystem authority.

## Canonical result model

`ToolExecutionResult` schema version 1 contains an immutable ordered block list, `isError`, and an optional closed `ToolResultErrorCode`. Blocks serialize with explicit `text` or `image` discriminators and are represented by `ToolTextBlock(text)` or `ToolImageBlock(dataBase64, mimeType, width, height, detail)`. Detail wire values are `low`, `auto`, `high`, and `original`; error codes use bounded snake-case wire values and are rejected when unknown or attached to a non-error result.

Every result contains at least one non-empty text block. `displayText` is a deterministic getter derived from text blocks after `ToolOutputGuard`; it is not serialized as a second source of truth. An image block is valid only when base64 decodes, MIME is PNG/JPEG/WebP, dimensions are positive and match validated metadata, and the common image policy has accepted it.

`Message.toolResult` is permitted only for `MessageRole.tool`. New tool messages persist both the typed result and the compatibility `content=displayText`; typed content is authoritative and serialization rejects a divergent projection. Old messages with only `content` remain valid and require no database migration.

User messages may carry immutable ordered typed attachment references independently from text, and only user-role messages may own them. Schema v1 closes attachment/media identity, safe basename, normalized MIME, byte size, lowercase SHA-256, image/file kind, Agent-local reference, and available/unavailable status. Durable Agent history retains the local reference for later tools; `UserAttachmentPolicy.publicProjection` removes it for event/history/cache consumers while preserving order and safe metadata. The same policy owner enforces 5 MiB/file, 4 files/message, and 20 MiB aggregate with closed non-echoing error codes. Attachment bytes, base64, open metadata, client-local paths, and absolute Agent paths are forbidden in public projections.

## Text-tool compatibility

`BaseTool.executeResult` returns `Future<ToolExecutionResult>`; `execute` is the legacy text-only compatibility projection. A text constructor wraps existing outputs without changing their characters. MCP and platform bridges may remain string-returning internally, but their `CallbackTool` boundary normalizes the string before it reaches the coordinator. Exceptions become one text-only error result with an established closed error code; no code infers image/error semantics by stringifying a rich result.

## `view_image` contract

The schema is `view_image(path: string, detail?: low|auto|high|original)`, with `auto` as default. It is local-only, read-only, and restart-replay-safe. It is cataloged when a workspace exists or the session has an admitted attachment scope; it is absent only when neither source scope exists. URL, data URI, multiple paths, OCR, generated images, animated content, and temporary output files are excluded.

Authorization order is canonicalize, classify, authorize, then stat/read. An internal target proceeds directly. An external canonical target requires a decision scoped to `view_image` or `full_access`. Caller spelling, extension, or a symlink cannot weaken the classification.

The runtime catalog resolves admitted attachment paths through a daemon-owned session callback rather than generic turn metadata. With a workspace, the tool source is workspace-scoped; without one, exact canonical files from that callback form the only readable scope. An attachment grant neither authorizes siblings nor widens workspace policy. External workspace approval is keyed as `external_workspace_path::view_image::<canonical-target>` and uses the established permission checkpoint owner before file bytes are opened. Success orders a safe dimensions/MIME/detail summary before the image block; failures contain text only and a closed error code.

The loader accepts static PNG/JPEG/WebP based on magic bytes. It rejects directories, empty/corrupt/deceptive/multi-frame content and applies the following central policy:

| Policy | Locked value |
|---|---:|
| dependency | `image: ^4.9.1` |
| worker concurrency | 2 |
| processing timeout | 15 seconds |
| input file ceiling | 20 MiB |
| decoded-pixel ceiling | 40,000,000 |
| hard longest edge | 7,900 px |
| per-image base64 ceiling | 4 MiB ASCII |
| per-batch image count | 4 |
| per-batch base64 ceiling | 12 MiB ASCII |

`low`, `auto`, and `high` cap the longest edge at 768, 2,048, and 4,096 pixels. They never enlarge. Bytes already inside dimension and payload ceilings may pass unchanged. Otherwise the worker resizes and encodes opaque content as JPEG quality 85 and alpha content as PNG compression 6. A result still above the payload ceiling fails.

`original` preserves the verified source bytes, MIME, and dimensions. It fails when any hard dimension/pixel/payload ceiling is exceeded; it never silently resizes. Decode/resize/encode runs outside the daemon event loop and leaves no filesystem artifact.

`ImagePolicy` is the single implementation owner for these limits and boundary predicates. `ImageWorker` accepts bytes only, validates format/frame/dimensions before constructing a success, and moves byte ownership across isolates with transferable typed data. One process-wide FIFO semaphore admits at most two workers. Each admitted operation owns a killable isolate; the 15-second timeout kills it immediately and releases the permit without writing source or normalized bytes to disk. Cancellation tokens reject queued work before permit acquisition and kill active isolates during spawn or processing, closing ports and timers while releasing the permit exactly once; cancellation is distinct from a policy failure and never emits a late result. Closed failures distinguish unsupported/corrupt input, oversized input/output, processing failure, and timeout without echoing bytes or private paths.

`ImagePreparation` (`agent/lib/capabilities/image/image_preparation.dart`) is the single preparation owner shared by verified user attachments and the `view_image`/`system_screenshot` tool path. It accepts verified source bytes at `auto` detail (2,048 edge), delegates conditional normalization to `ImageWorker`, and returns one immutable `PreparedImage` carrying bytes, normalized MIME, dimensions, base64, and data URI within the exact 4 MiB base64-character ceiling; normalized MIME always travels with its bytes. Prepared results are memoized per model step by attachment id + SHA-256 + detail and never mutate canonical history or on-disk attachment bytes. GIF attachments keep bounded wire-compatibility passthrough only (verified GIF signature, exact cap, no fabricated dimensions or tool `ToolImageBlock` GIF MIME; oversize fails closed), while tool image input stays PNG/JPEG/WebP. Replaying an already-prepared `ToolImageBlock` uses `PreparedImage.fromCanonicalBlock` with the same cap and canonical-base64 check, without decoding, re-encoding, or a second lossy normalization.

The coordinator applies the image-count and aggregate payload ceilings in tool-call order. A result crossing the remaining batch budget becomes `batch_image_budget_exceeded` with text only.

## User attachment admission

Paste, drag/drop, and File Picker create one ordered draft attachment model. The visible `+` action sits on the left side of the composer beside Permission Mode and opens the platform file picker. Draft items expose validating, uploading, ready, and failed states; Send or Edit Save cannot proceed while any item is not ready.

The central limits are 5 MiB per file regardless of type, four files per message, and 20 MiB aggregate. The client enforces these for immediate feedback, but the agent is authoritative and rechecks decoded byte count, count, aggregate size, safe filename, content/MIME, and SHA-256 before ACK. A clipboard image without a path is materialized as a file. Partial writes use a private temporary artifact followed by atomic promotion and are removed after cancellation, timeout, mismatch, or failure.

For a direct local route, an existing file on the agent device may resolve to its canonical path and receive an attachment-scoped session grant. For a remote route, a client-local path is never meaningful runtime input: bytes must be transferred and admitted into the agent-owned attachment store first. Hosted admission is enabled only by `supports_attachments=true`; optional versioned attachment metadata refines limits but is not an independent admission flag. Every upload/media wire envelope requires `version: "v1"`. Missing/incompatible support or envelope versions fail closed and leave the draft intact. Internal hosted-service implementation belongs to its private repository contract, not this public design.

Folders are not transferred recursively in v1. A folder reference is valid only when that path already exists on the agent device and ordinary workspace/external-path authorization permits browsing it.

### Agent attachment store

`AttachmentStore` uses `<SANAD_STATE_HOME>/attachments` as its fixed isolation root. In-progress uploads live under the private `.partial` child and accept bounded chunks only. Commit recomputes byte count and SHA-256, inspects PNG/JPEG/GIF/WebP/PDF/text magic/content rather than trusting declared MIME, creates an opaque UUID-owned directory, atomically renames `payload` on the same filesystem, and inserts metadata only when both the owning session and message already exist. Unix-like roots/directories/files are enforced as `0700`/`0600`; Windows relies on the protected user state-home boundary.

The `user_attachments` table stores opaque attachment/media IDs, exact session/message ownership, safe name, verified MIME/size/hash/kind, and a generated relative path. Its insert trigger rejects a message from another session. Runtime resolution requires the exact `(session_id, attachment_id)` pair and returns no sibling or workspace authority. Session deletion atomically cascades metadata and then removes owned directories; initialization removes interrupted partials, metadata whose message no longer exists, and promoted directories absent from metadata. All cleanup paths are idempotent, and closed failures contain neither caller filenames nor local paths.

### Hosted binary relay

The composer emits name/size/hash/base64 admission maps without a MIME hint. Hosted upload-start supplies `application/octet-stream` when no hint exists; the Agent still derives the durable MIME/kind from verified content, not the hint. The Client divides uploads into 256 KiB chunks, runs at most four uploads concurrently, and waits for the Agent's terminal accepted ACK before emitting `think` with ordered opaque `attachment_ids`. The Agent independently validates version, declared and actual size/hash, exact chunk count/order, file index/count, and turn-total bounds before committing to `AttachmentStore`. Cancel, disconnect, malformed sequence, mismatch, or rejection removes partial Agent state; no binary fallback through `device_command` or `device_event` exists.

Remote conversation media uses the same closed v1 envelope family in the reverse direction. `ConversationMediaLoaderResolver` selects the local authenticated repository or hosted repository below presentation; widgets receive only the typed cancellable loader. The Agent resolves media against durable exact-session history, revalidates attachment bytes, and streams bounded chunks. The hosted service owns user/device/session/hardware/requester binding, 120-second route expiry, two concurrent media streams, and 4 MiB/s with 8 MiB burst; only the requesting Client receives media frames. Redis/database/public events/logs contain relay metadata only.

Relay delivery depends on the Agent keeping the relay bound to its live cloud socket. The Socket.IO client library caches one `Socket` per host and clears every listener on `dispose()`, and the platform binds the relay only when the current socket differs from the socket it last bound. Disposing the cloud socket for lost Agent authorization therefore also forgets that binding, so the following `initialize()` re-attaches the relay even when the library hands the same cached instance back. Detection is behavioral: a media route created by the hosted service with no Agent `conversation_media_start`/`conversation_media_error` (route alive until Client cancel or expiry) means the relay is detached on the Agent side, while co-located Clients that use the local authenticated repository keep rendering the same media.

The Client's `HostedMediaRelayClient` is the admission boundary for that relay: at most two admitted routes, further requests waiting in arrival order, and a 30-second route deadline that starts only when a waiter is admitted, so queue time is never charged against a route. Every outcome crosses that boundary as a typed `HostedMediaFailure`, and only the wire refusal `rate_limited` is retried automatically — once, re-entering the same FIFO instead of amplifying demand. An admitted route that reaches its deadline ends as `deadlineExceeded`: temporary for the reader, who keeps a manual Retry, but never retried by the transport, because a silent route is not a documented refusal; `disconnected` is likewise temporary and manual, while wire `unavailable` stays ambiguous and generic. Teardown settles every request the boundary still holds — a queued waiter stops waiting and an in-flight route completes with `disconnected` — without emitting a frame or claiming a server cancel the gone socket cannot carry, and repeated disposal is a no-op; permit release runs before the per-route subscription is detached, because a broadcast subscription's cancel future completes only with its controller and must never hold a permit.

## Model projection for attachments

User attachment admission creates canonical typed references, not provider-specific parts. For a supported image model, the runner-owned ephemeral `ImagePreparationContext` revalidates store ownership, jail, availability, size, hash, and magic MIME, then prepares verified image pixels through the shared `ImagePreparation` owner; the actual-mode codec serializes the immutable `PreparedImage` material directly. A standalone adapter uses a call-local context and disposes it after body assembly; preparation failures fail closed before HTTP with safe policy text and no raw bytes or private paths. Wire image-part projection is gated to an exact provider-safe MIME set: `image/png`, `image/jpeg`, `image/webp`, and `image/gif`. Any other image MIME or alias (such as `image/jpg`, `image/heic`, `image/tiff`, or `image/svg+xml`) is treated as a file reference and is never sent as an image part. OpenAI Chat uses user `image_url`, Responses uses `input_image`, Anthropic uses image blocks and native Ollama uses ordered `images` arrays. Typed `view_image` results remain a separate, supported image source with preserved tool pairing. Unsupported or unknown pixel-bearing history halts before lossy HTTP dispatch; no auxiliary model or resend is used. History whose only image inputs use non-provider-safe MIME types contains no pixel projection at all, so it is disclosed as file references instead of halting.

Non-image attachments and non-provider-safe image files are disclosed on the model wire across all adapter families (OpenAI-compatible Chat, Anthropic Messages, OpenAI Codex Responses, and native Ollama) by the shared `UserAttachmentWireDiscloser`. Provider-history preparation (`RunnerContextProjector`) keeps these attachments on the user message and text-projects only images for a route without image input, no longer emitting the former non-image text projection, so exactly one disclosure path exists per message. Each disclosed file becomes one reference line appended to the model-facing text content: a Markdown link whose label is the safe name and whose destination is `file:///<percent-encoded agent-side path>`. The lines are followed once by the fixed English guidance sentence `Use your tools to read this file; it is available on disk.` (or, for several disclosed files, `Use your tools to read these files; they are available on disk.`). The safe name is stripped of control runes and Unicode line separators (`U+2028`/`U+2029`) and bounded to 120 runes. Backslashes, square brackets, and backticks are Markdown-escaped rather than replaced, so the model reads back the real name (`My (1) \[v2\].pdf`) while a hostile or exotic filename still cannot break, extend, or inject into the reference line. The destination is a percent-encoded `file://` URI, so spaces and non-ASCII path segments stay inside one unbroken link destination.

The path always points inside the receiving Agent's `AttachmentStore` (`<SANAD_STATE_HOME>/attachments/<id>/payload`). The store honors the admitted store-relative reference only while it stays inside the store jail, and otherwise substitutes the canonical payload path derived from the opaque attachment id; a reference that cannot be jailed at all produces no line and no orphan guidance sentence. Client-side and other foreign absolute references are therefore never echoed onto the wire. Disclosure is metadata-only: it never reads payload bytes, extracts content, or mutates canonical history. Guidance must not recommend image inspection to an unsupported/unknown image route or infer pixels from filenames. The path-only deterministic fixture deliberately chooses `view_image` before receiving pixels; that fixture scenario is not a prohibition on supported direct image input. Request dumps, logs, public events and client history never expose attachment bytes; the model-facing text above is the only place an agent-side store path appears.

## Conversation rendering and edit

Sending captures the originating draft scope and exact submitted attachment IDs before asynchronous session creation. On accepted admission/dispatch, remove only those IDs from that scope, even after the selected session changes; preserve newer or unrelated drafts and retain the originating draft after failure. A sent user message renders attachment images/file cards above its text in original order. Images open an accessible lightbox; generic files use a bounded text preview up to 256 KiB when supported or an authenticated save flow. Loading is cancellable and bounded; unavailable or integrity-failed payloads preserve a stable card. The public model never exposes agent paths or reusable media credentials.

Live and history projection both use `UserAttachmentPolicy.publicProjection`; the Client mapper accepts only the closed safe metadata schema. Local retrieval is authenticated and bound to hardware device, session, and opaque media identity. Relative durable attachment references are resolved and verified through the owning `AttachmentStore`, never against process working directory. Before responding, the Agent locates the exact durable session reference and revalidates size and SHA-256; responses use a generic filename, `private, no-store`, and `nosniff`.

Edit restores existing attachments as ready opaque references without download or re-upload and allows add/remove/retry through a separate transient edit owner. New files are checked against the same 4-file, 5 MiB/file, and 20 MiB aggregate policy and remain transient until replay. The private authenticated replay command sends existing `reference_id` values plus validated new bytes; no bytes enter public events/history/cache/logs.

The Agent clones every retained existing payload internally into distinct replacement-admission ownership before dispatch. Partial, stale, or rejected staging deletes only unclaimed replacement payloads. The original canonical message and its payloads remain unchanged until daemon acceptance. Cancel or session/device navigation discards only transient edits; replay failure keeps the editor and draft available for retry, while acceptance clears them and dispatches one replacement turn.

## View Image timeline media

The canonical tool event is titled `View Image` and carries only opaque `media_id`, safe name, verified MIME, dimensions, and availability. `view_image` and a containing tool group default to expanded unless the user explicitly closes them. The thumbnail appears below the title, hydrates near the viewport, and opens the full image in the shared lightbox. When execution fails (e.g. unsupported model route, unknown capability, missing file, or permission denial), no media is emitted; the client preserves the target file basename in the header (e.g. `View Image: sample.png`), displays an error indicator, and renders the actionable failure explanation in the card body with error styling without relying on the model completion. Local clients fetch through the authenticated Local Gateway; remote clients use the compatible hosted media capability. Access is bound to user, target device, session, media identity, purpose, and expiry. Base64, absolute paths, and public URLs never enter the event.

After pruning or expiry, the row remains stable and renders `Image unavailable`. Hydration is cancellable on disposal or session/device switch and uses bounded transient cache storage.

### `system_screenshot` media parity

`system_screenshot` yields a `ToolImageBlock` alongside its existing human-readable summary: the raw capture is written to `Downloads/AgentScreenshots` and summarized with that path whenever the save succeeds, independent of model attachment, while the attachment is produced only through the shared bounded image policy worker (`package:image` decoding inside a killable isolate, allowed formats `image/jpeg`, `image/png`, `image/webp`, `detail: auto` normalization, 20 MiB input / 4 MiB base64 / pixel and edge limits). The capture is attached only when the frozen turn route capability is `supported`; on `unsupported` or `unknown` routes the result stays text-only with an explicit note, so a pixel-bearing history entry can never make later requests fail closed. Unsupported, corrupt, oversized, animated, or timed-out captures degrade to the same text-only result instead of failing the tool or starving the capture save. `ViewImageMediaMetadata.project` projects `system_screenshot` identically to `view_image`, deriving `media_id = SHA-256(session_id NUL tool_call_id NUL image_block_index)` and preserving availability, dimensions, MIME, and safe name; a text-only capture publishes no media descriptor. Wire projection remains generic through `ToolResultWireCodec`, delivering detached image context to supported vision models. The Flutter client renders `system_screenshot` using the same media tile, thumbnail preview, and zoomable lightbox as `view_image`, expanding by default and preserving running and error indicators; a completed capture without media metadata keeps the regular tool presentation with its summary and saved path instead of an unavailable-image surface.

For the local path, the Agent derives `media_id = SHA-256(session_id NUL tool_call_id NUL image_block_index)` and resolves it back against the session's durable typed tool result; it does not write a second media copy. `GET /media/view-image/<media_id>` is authenticated by the Local Gateway header and admits only the exact hardware device/session/media scope. It supports one valid byte range and responds with verified content type/length, `Accept-Ranges: bytes`, `Cache-Control: private, no-store`, `X-Content-Type-Options: nosniff`, and a safe inline filename. Invalid scope, methods, query, body, or ranges return no image bytes.

`ViewImageMediaMetadata` in `core/models` derives the shared byte-free descriptor. Legacy live descriptor maps are revalidated against the closed safe schema before publication; retrieval projections inherit the same byte-free serialization rather than duplicating it. Engine completion publishes it only after final guarded tool-result persistence, preventing a live fetch from racing durable media availability; normal/resumed interface callbacks retain it without forwarding rich blocks. The Client mapper preserves the identical metadata map for live and hydrated rows, and maps typed failure text (`displayText` from `toolResult.blocks` or `output`) and error status into `CanonicalEvent`. A typed repository validator rejects malformed identity, unsafe names, unsupported MIME, non-positive dimensions, and unknown availability before retrieval. Local hydration uses the active hardware identity and owner-only credential header, enforces a 12 MiB response ceiling, coalesces in-flight loads, cancels transport when the last listener leaves, and stores completed bytes in the shared conversation media byte cache described below. The timeline renders loading, unavailable, thumbnail, decode-failure, typed execution failure, and accessible zoomable lightbox states without owning HTTP or credential access.

### Responsive View Image Gallery

Consecutive media-bearing results (`view_image` and media-bearing `system_screenshot`) inside an expanded tool group render as a single responsive gallery (`ResponsiveMediaGallery` with `LayoutBuilder` + `Wrap`) instead of one image per row.
The column count dynamically adapts to available width using the pinned formula:
`columns = ((availableWidth + spacing) / (minItem + spacing)).floor().clamp(1, 4)`
`itemWidth = (availableWidth - spacing * (columns - 1)) / columns`
where `minItem = 160` and `spacing = 8`.
Each tile independently hydrates its media card via `ViewImageToolCard`, retaining 120-280px height constraints, aspect-ratio containment, unavailable/error/loading states, and tap-to-lightbox behavior. Isolated single media events and non-media tools preserve their individual `EventTile` presentation.
Gallery membership and the single-row media branch share one rule (`rendersAsMediaCard` on the client `ViewImageMediaEvent` extension): a media-bearing tool row that is running, failed, `view_image`, or carries media metadata. A completed text-only `system_screenshot` therefore keeps its regular summary row and splits a run. A card reloads only when its media identity, availability, session, status, or error state changes, never because a rebuilt parent passes a new loader instance.

### Conversation media byte cache

Every conversation image is rendered with `Image.memory` from a byte loader; there is no `Image.network` path. `ConversationMediaByteCache.shared` is the single process-wide, in-memory LRU for those bytes, bounded by `AppConfig.conversationMediaCacheMegabytes` (dart-define `SANAD_CONVERSATION_MEDIA_CACHE_MB`, default 64). Both the local authenticated repository and the hosted relay repository read and fill it; an entry larger than the whole bound is never stored. Keys are built only by `ConversationMediaByteCache.keyFor` from transport (`local`/`hosted`), device id (local hardware id or hosted account device id), session, media kind (`view-image`/`attachment`), opaque media id, and attachment SHA-256, so two devices or transports never share an entry. A hosted attachment is stored only after its MIME, size, and SHA-256 validate. Nothing is persisted, and one Client process is bound to one Sanad Home. Hosted entries are account data: `AppAuthListener` calls `bindAccount` on authentication and sign-out, so a sign-out, revoked or lost authentication, or a different account drops every hosted entry, while local device media is kept.

A cache hit returns a `ViewImageMediaLoad` with synchronous `cachedBytes` (the same `Uint8List` instance, so the decoded `MemoryImage` also stays hot); cards pass it as `FutureBuilder.initialData` and render with `gaplessPlayback`, so returning to a conversation, a remounted gallery tile, or the lightbox paints immediately without a loading frame or a second request.

Before this cache, a revisited image reloaded because hosted media had no cache at all and `ConversationMediaLoaderResolver` rebuilt the hosted repository on every resolve, while the local per-instance LRU was small (12 entries) and even a hit went through a fresh future, so a remounted tile painted one loading frame.

### Image lightbox

`showImageLightbox` (`client/lib/features/conversations/presentation/widgets/media/image_lightbox.dart`) is the one lightbox for `view_image`/`system_screenshot` cards and user image attachments. A `ResponsiveMediaGallery` and a user message's attachment grid each own a `LightboxGroup`; cards register the load they already own, so the lightbox navigates the group in display order without issuing a new request (non-image attachments are not members). Navigation stops at the ends instead of wrapping. Previous sits at the reading-direction start and next at the end, so in RTL next is on the left; ArrowLeft/ArrowRight map to the arrow on the same physical side. Arrows and the `n / total` counter are hidden for a single image.

Download saves the bytes the lightbox already holds through `ImageDownloadSaver` (`client/lib/features/conversations/data/media/image_download_saver.dart`):

- desktop writes only into `path_provider`'s Downloads directory with exclusive creation, adding ` (n)` before the extension on a clash and never overwriting;
- Web hands the bytes to a browser download (`cross_file` anchor download);
- mobile writes into the device photo library through `gal` (`GalImageLibrarySaver`). It relies on the plugin's own permission request and maps its `GalExceptionType` values to typed `ImageDownloadException` codes (`permission_denied`, `storage_full`, `unsupported_format`; `unexpected` stays generic). iOS declares `NSPhotoLibraryAddUsageDescription`; Android declares `WRITE_EXTERNAL_STORAGE` for API 28 and below (`android:maxSdkVersion="29"`). `putImageBytes` receives the sanitized stem without extension and detects the format from the bytes; the returned confirmation names the full sanitized file, though the OS library may render duplicates differently.

The file name is the attachment's safe name, or `image-<yyyyMMdd-HHmmss>` for tool media, with path separators, controls, Windows-reserved punctuation and names, and bidirectional overrides removed. The extension follows the PNG/JPEG/GIF/WebP/BMP magic bytes. The macOS Runner entitlements declare `com.apple.security.files.downloads.read-write`; it takes effect only if the app sandbox is enabled.

## Provider capability and translation

`LLMAdapter` exposes one closed media capability: `textOnly` or `imageToolResults`. Wrappers delegate the exact inner value. Capability is protocol-owned in v1, not inferred from model names or learned from a failed request.

| Adapter/protocol | v1 capability | Projection |
|---|---|---|
| Codex Responses | `imageToolResults` | `function_call_output.output` with ordered `input_text`/`input_image` |
| Anthropic | `imageToolResults` | nested text/image blocks inside `tool_result` |
| deterministic E2E fixture | explicit test value | captures the same canonical blocks |
| OpenAI-compatible Chat | Native tool capability `textOnly`; separate model-owned image-input evidence | Scalar tool results; verified images in synthetic user context after a complete paired batch; unknown/unsupported pixel-bearing dispatch fails closed |
| Ollama | Native `/api/chat` with `images` array | Verified base64 images on user messages; detached synthetic user message with `images` array after a complete paired tool batch; preflight fails closed on unsupported or unknown model vision capability |
| Custom route | Actual configured protocol plus exact model evidence | Same verified projection as that protocol; custom endpoint identity is not a vision veto |
| Missing/unknown/unsupported image evidence | No pixel-bearing dispatch | Actionable local rejection; preserve source/history without lossy fallback |

Responses preserves `call_id`; `original` maps to wire `detail=high` while retaining original bytes. Its shared sync/stream builder emits a string for legacy text-only results and a non-empty ordered content array for rich results; structured output is validated locally before HTTP. Anthropic preserves `tool_use_id`, nests ordered canonical blocks under `tool_result.content`, does not serialize detail, and emits `is_error: true` only for typed failures. Its existing consecutive-result merge and alternation healing operate on the enclosing tool-result blocks without flattening nested content or changing pairing. Standard Chat tool messages never receive `image_url`, because the standard tool-message contract is text-only. `ToolResultWireCodec.chatMessages` instead emits verified images in an outbound-only user message after a fully paired contiguous tool-result batch. Native Ollama requests similarly avoid unsupported Chat parts; `ToolResultWireCodec.ollamaMessages` attaches verified base64 images directly to user messages and projects typed tool images into a detached synthetic user message following the completed tool batch.

For both OpenAI-compatible Chat and Ollama adapters, native transport capability does not bypass model image-input capability checks: `RouteCapabilityResolver` resolves model-only vision evidence (including `ollama_capabilities` from `/api/show` discovery) before dispatch. When pixel-bearing history is presented to an unknown or unsupported model, preflight halts closed with `LocalImageCapabilityException` before issuing any HTTP request, preventing lossy pixel drops. The existing omission marker describes legacy fallback when explicit omission degradation is permitted, not silent pixel omission.

Declared image-input evidence follows one grammar for both the serving endpoint and the models.dev catalog (`agent/lib/core/models/modality_declaration.dart`): a modality list declares image input when it contains `image` or any `image/<subtype>` entry, case-insensitively, so `image/jpeg`, `image/png`, `image/*` and `image/svg+xml` all count. A non-empty list with no image entry is a positive text-only declaration; a malformed list (empty, non-string, or blank entry) and a modality wildcard (`*`, `*/*`) establish neither state and fall through to the next evidence tier. Resolution order is the exact-model settings override, then the route's endpoint metadata, then the model's exact catalog entry, then unknown. A positive text-only endpoint declaration stays authoritative over catalog image evidence because the serving route is what would reject the pixels, and `architecture.modality` is read on its input side only, so `text->image` never grants image input. Only the raw declaration is persisted; the resolved capability is recomputed per turn, so a corrected grammar applies on the next turn without cache invalidation.

Legacy explicit text-only compatibility projection retains the suffix `[Image omitted: active provider does not accept image tool results.]` once when an image block is omitted. This compatibility behavior does not authorize lossy live dispatch, canonical history mutation, transparent retry or failover.

The tool catalog is source-scope stable for a turn: `view_image` is present whenever a workspace exists or that session has admitted attachments, and absent only when neither scope exists. A new invocation on an unsupported or unresolved image route receives a distinct typed text-only failure before image processing. Supported routes receive validated pixels. Model-specific vision comes from the immutable admitted model capability; native discovered capability lists must be structurally valid before they become evidence.

## Persistence and recovery

Rich tool-image content is inline JSON in `Message.toolResult`; v1 adds no blob table for tool results. The conversation copy of that image lives in the Agent-owned tool-media store referenced from binary-free message metadata (see Durable conversation media). User attachment files are different: they live in an owner-protected agent attachment store and user messages retain typed references. An owner-bound completed tool result first enters `completed_tool_results_v2` in continuation metadata under a schema-v2 envelope carrying session, work-item, run, generation, and tool-call identity. The legacy `completed_tool_results` parser remains for text and non-owned checkpoints during migration.

`SessionExecutionStateCoordinator` owns the transaction that validates exact typed-result equality, appends the canonical tool message, bumps the history revision, removes its suspended checkpoint, and removes its rich checkpoint copy. A retry is idempotent only when that same typed result is already durable. `completed_tool_outputs` contains only bounded redacted text/status metadata and never rich bytes/base64. Each typed completion is saved immediately and the aggregate batch guard is saved again before promotion, so the checkpoint and canonical message cannot diverge. After a completed result is durable, restart/retry uses that inline snapshot and never reopens a changed or deleted path. A structurally malformed persisted result becomes `[Tool result unavailable: stored rich result is corrupt.]` and is not re-executed; an owner mismatch fails closed.

Daemon-backed QA interrupts the provider request only after it has received the completed rich result, then uses the controlled forced-restart contract and explicit runtime retry. The resumed provider request consumes the preserved `after_tool_result` snapshot after source deletion. Public `view_image` lifecycle logs omit arguments, while tool events and history-query tool inputs replace the local path with `[local image path redacted]`; approval remains the sole explicit path-review surface.

## Retention and pruning

Pruning runs after a successful assistant-message persistence:

1. protect every image in the current/incomplete tool loop;
2. preserve images belonging to the latest three completed assistant turns;
3. select older image blocks and, while retained base64 exceeds 24 MiB, the oldest completed-turn images until under the cap;
4. verify any already-recorded reference for a selected block, then persist a verified durable copy and record its binary-free reference;
5. replace only the blocks that now own a verified durable copy with `[image data removed after model processing]`;
6. persist only when the idempotent transform changed history.

Surrounding text, order, tool-call identity, error state, and compatibility content remain valid. Pruning never produces an orphan tool result, and it never destroys a displayed image the Agent cannot re-supply: a selected block whose durable write fails, whose store is not wired at all, or whose recorded reference no longer reads back verified bytes keeps its inline payload even when retained inline bytes stay above the cap. A stale reference is not trusted: the surviving inline payload is persisted under the same published identity, and if that also fails the inline bytes and the original metadata stay. Metadata that cannot be read as a complete reference list is never rebuilt from a partial read, so a valid sibling entry is not silently dropped. The model request is bounded separately, never by deleting the only copy.

### Bounded model-facing projection

`RunnerContextProjector.providerConversationMessages` applies the same policy window to a **copy** of the provider conversation: selected image blocks become the marker in the request while canonical history keeps its payload. Projection never mutates history, never writes a reference, and never removes one, so a row that still holds its only copy is byte-free for the model and intact for the user. Compaction and other projection-only paths compose with it; the canonical rows they read are untouched.

### Durable conversation media

Pruning removes pixels from the **model-facing** history only. A conversation image stays available for the lifetime of its owning message, so the Agent keeps one protected durable copy of the verified bytes and records a binary-free reference in that message:

- `ToolResultMediaStore` stores at `<SANAD_STATE_HOME>/tool-media/<session_id>/<media_id>` with `0700`/`0600` permissions on Unix-like hosts. It never enlarges, re-encodes, or re-reads a source file; it accepts only bytes whose magic signature matches the declared `image/png`, `image/jpeg`, or `image/webp` MIME, and it recomputes SHA-256 and length on write and on every read.
- `PersistedToolImageMedia` (`Message.metadata['tool_media']`) carries `media_id`, MIME, dimensions, block position, size, and digest. `media_id` is the identity the Client already received from the live event (`SHA-256(session_id NUL tool_call_id NUL block_index)`); retrieval uses that recorded identity and never falls back to a recomputed block index.
- Bytes are written at the moment the pruner decides to remove the inline payload: `pruneHistoryWithDurableMedia` persists the verified block through `ToolResultMediaStore`, then the transform replaces the block and records the reference, then the transformed history is saved. The write is idempotent per identity, uses a private `.partial` staging file followed by an atomic rename, and applies only to a verified media-tool image; any other image block keeps its payload because the Agent cannot re-supply it.
- A recorded reference is proven before it authorizes deletion: the transform reads the stored bytes back through the store's digest, length, and signature checks. A stale or unreadable reference never removes surviving inline bytes; the inline payload is persisted instead under the same published identity, and a failure keeps both the bytes and the original metadata untouched.
- A failed store write never fails the turn and never destroys the only copy: no reference is invented, the inline bytes stay in canonical history, and the provider copy is still bounded by the projection. A configured store that later succeeds persists those same bytes under the identity the conversation already published.
- Session deletion releases only that conversation's media. A bounded, best-effort sweep removes session directories with no owning session row and interrupted partials; media a durable message still references is never deleted, and no public surface can list the store or learn a path.

Conversation retrieval resolves through the same identity on both transports: the authenticated local media route and the hosted relay call one resolver that prefers the inline block while it exists and otherwise reads the durable reference through the exact owning session. Authorization, response headers, range handling, and the binary-free event/history projections are unchanged.

Context compaction is a projection concern: compaction never deletes or rewrites canonical `messages` rows, so a summarized-away image keeps both its inline-or-durable copy and its reference while the provider input omits it.

Media bytes already pruned before this guarantee existed cannot be recovered, and no downgrade contract is offered: a runtime that predates the durable store renders those rows exactly as it did before.

A fork materializes a child that must survive independently of its parent. Fork copies each referenced durable tool image into the child's media scope and adopts each copied user attachment as a child-owned row and payload, so deleting the source conversation cannot destroy bytes the child still shows. Fork creation is atomic on bytes, not only on rows: when an available persisted image or attachment cannot be given its own verified copy (refused copy, unwired store, or unreadable source bytes), the fork fails and publishes no child, releasing only the files that attempt promoted; the public result stays the existing generic `failed` outcome. A reference that was already honestly unavailable is copied as-is and promises no restoration. Deleting either conversation then releases only its own bytes.

### Reviewed boundaries

- Disk use grows by at most one durable copy per image that is still in canonical history, bounded by the same per-image ceilings as the inline payload; the conversation copy is released with the owning session.
- The provider payload does not grow: nothing in the durable reference is projected onto the wire.
- No base message schema, public envelope, attachment store, cache policy, or control policy changes. The store adds files only, plus one optional metadata key on tool messages.

## Binary-safe projections

- Tool events, logs, approval payloads, plugin notifications, and history queries use safe text/status/media metadata only.
- User attachment and View Image events never carry bytes, data URI, absolute paths, or reusable media credentials.
- `LLMPayloadSanitizer` (used by `LLMRequestDumper`) recursively replaces canonical, Anthropic and Responses typed-image payloads, plus native Ollama `images` entries regardless of string length, with `image_redacted` MIME/decoded-byte metadata in a deep copy. Data URIs become `[image payload redacted: mime=<mime>, bytes=<count>]`, raw base64 becomes the equivalent binary/unknown-MIME marker, no payload sample survives, and the live request is unchanged.
- Generic character truncation never scans base64. Image and attachment budgets run before history insertion.
- Errors contain no bytes, data URI, file contents, absolute external paths, or stack traces.

## Verification obligations

- Type validation, JSON v1 round trip, legacy text parsing, and divergent projection rejection.
- Exact compatibility for every existing text tool and callback bridge.
- Workspace/external authorization, symlink/traversal, MIME deception, animated rejection, all numeric boundaries, timeout, and cleanup.
- Exact Responses/Anthropic payloads and text-only adapter fallback for sync/stream paths.
- Sequential/parallel/batch budgets, atomic checkpoint promotion, crash recovery, stale-run isolation, and changed/deleted source file.
- Three-turn and 24-MiB pruning, corrupt payload degradation, request-dump redaction, and binary-free interface projections.
- Durable conversation media: both prune triggers, stable recorded identity across block layouts, reopen/restart from persisted JSON, store rejection retaining the only copy with a bounded byte-free projection, stale-reference re-verification from surviving inline bytes, a later successful prune of those same bytes, session release, atomic fork refusal with rollback of promoted files, the unchanged public `failed` wire outcome, and local/hosted retrieval parity over the same identity.
- Composer `+`/picker, paste/drop parity, 5 MiB and 4/20 MiB boundaries, upload interruption, edit restoration, and local/remote capability failure.
- User-message and `View Image` live/history rendering, authenticated hydration, expiry, and cross-user/device/session denial.
- Daemon-backed path-only local/remote fixtures prove no pixels before the explicit tool choice and answers derived from pixels unavailable in filename/prompt. Supported direct-image production paths separately prove verified pixels on first dispatch; unsupported/unknown routes prove zero lossy dispatch.
