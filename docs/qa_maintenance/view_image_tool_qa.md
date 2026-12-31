---
title: "View Image Tool QA"
description: "Regression matrix for typed results, user attachments, View Image conversation media, local/remote security, recovery, and pruning."
---

# View Image Tool QA

## Result and compatibility matrix

| Scenario | Required result |
|---|---|
| Text-only result | Exact legacy text survives constructor, guard, message JSON, checkpoint, event, and provider request. |
| Mixed text/image result | Order, MIME, dimensions, detail, error state, and tool-call identity survive JSON v1 round trip. |
| Legacy message/checkpoint | Content-only history remains readable; no table migration or invented image block. |
| Divergent `content`/typed projection | Rejected before persistence. |
| Invalid base64/MIME/dimensions/version | Controlled local error or persisted-data marker; never sent unchecked. |

## Catalog, path, and input matrix

| Scenario | Required result |
|---|---|
| No workspace and no admitted attachment | `view_image` absent. |
| No workspace with admitted image attachment | Tool present and restricted to the session attachment grant. |
| Valid workspace | Tool present with `path` and the four-value `detail` enum. |
| Internal relative path | Resolves from workspace without approval. |
| External path/default mode | Suspends before stat/read and requires canonical `view_image` approval. |
| External path/full access | Executes without prompt while preserving canonical classification. |
| Traversal or symlink escape | Classified by final canonical target and cannot bypass approval. |
| Local `file://` link (encoded, `localhost`, Windows drive) | Same result, question, or refusal as its plain path, `..` segments included. |
| `file://` link with another host, `http(s)`, `data:` | Refused as invalid input before any file access. |
| PNG/JPEG/WebP with misleading extension | Magic MIME controls behavior. |
| Empty/corrupt/text/animated/multi-frame | Typed terminal failure with no image block. |

Automated coverage ownership: `agent/test/capabilities/view_image_handler_test.dart` proves canonical internal/external/symlink/attachment paths, approval-before-byte-read, safe ordered results, and text-only failures. `agent/test/capabilities/runtime_catalog_test.dart` proves source-scope registration, exact schema, replay safety, default approval, denial, and full-access behavior. `agent/test/capabilities/permission_manager_test.dart` remains the shared approval-owner regression suite.

## Locked boundary matrix

Test boundary-1, boundary, and boundary+1 for each numeric limit.

| Policy | Value |
|---|---:|
| file input | 20 MiB |
| decoded pixels | 40,000,000 |
| hard longest edge | 7,900 px |
| base64 per image | 4 MiB |
| images per batch | 4 |
| base64 per batch | 12 MiB |
| worker concurrency | 2 |
| worker timeout | 15 s |

Detail assertions: `low=768`, `auto=2048`, `high=4096`, and `original` preserves verified source bytes/MIME/dimensions or fails. No mode enlarges. Opaque resized images use JPEG quality 85; alpha images use PNG compression 6. No temp file remains after success, error, or timeout.

Unified image preparation (Task 635) assertions: a deterministic reported-size 16-bit RGB PNG (reported `4,890,839` bytes, ~4.9 MB (~4.66 MiB), 1320×2868) passes the real verified attachment reader and the real `view_image` plus `system_screenshot` producers at the same `auto` detail and yields identical decoded bytes, normalized MIME, dimensions, base64, and data URI, including PNG→JPEG normalization; canonical history and on-disk attachment bytes stay unchanged; replaying a prepared `ToolImageBlock` is not double-normalized. User GIF attachments stay bounded wire-compatibility passthrough only when the verified signature fits the 4 MiB base64 cap; oversized GIF and missing/corrupt attachments fail locally with safe text and zero HTTP requests. OpenAI Chat and Codex measure and build the reported-size PNG without `StackOverflowError` and within the cap. The runner-owned `ImagePreparationContext` memoizes in-flight and successful verified preparations once per model step by id + SHA-256 + detail, starts a cold context for a new step, rejects conflicting claims or store mismatch, and a canceled context or queued/active image worker cancellation yields no late result or HTTP request while releasing worker permits once. Focused owners: `agent/test/capabilities/image_preparation_test.dart`, `agent/test/capabilities/image_worker_cancellation_test.dart`, `agent/test/engine/adapters/image_preparation_context_test.dart`, and `agent/test/engine/adapters/chat_tool_image_projection_test.dart`.

## Provider matrix

| Adapter | Required request behavior |
|---|---|
| Codex Responses | Ordered `input_text`/`input_image` inside `function_call_output.output`, original `call_id`; `original` maps to wire `high`. |
| Anthropic | Ordered text/image blocks inside the matching `tool_result`, original `tool_use_id`, valid alternation/merge. |
| OpenAI-compatible Chat | Model-only override, validated exact discovery or exact trusted catalog evidence enables verified user image_url input and detached tool-image context after all paired results, including custom endpoints. Unknown/unsupported image routes halt before HTTP. Sync/stream, frozen admission, replay/pruning and immutable history agree. |
| Native Ollama | Verified ordered user `images` arrays and detached tool-image arrays after a complete paired batch. Native `/api/show` vision evidence needs no override. Sync/stream PNG/JPEG, malformed capability lists, incomplete/orphaned/duplicate/mismatched batches and request-client lifecycle are covered. |
| Custom route | Uses its actual protocol codec and the same exact model-owned evidence; no template or official-URL vision veto. |
| MIME-typed modality declaration | `modalities.input`/`input_modalities` listing `image` or any `image/<subtype>` (`image/jpeg`, `image/png`, `image/gif`, `image/webp`, `image/bmp`, `image/*`) resolves `supported` with `evidenceSource: endpoint_metadata`, including when every entry is MIME-typed and case-insensitive. A declared text-only list stays `unsupported` even when the catalog entry says `image`; malformed or wildcard-only (`*`, `*/*`) declarations resolve `unknown`; an output-side `text->image` never grants image input. |
| Missing/unsupported evidence or rich-to-text destination | Pixel-bearing dispatch halts actionably; source history stays rich, with no lossy retry/failover. Legacy explicit compatibility projection is tested separately. |

Both sync and stream paths use the same builder and pass identical assertions.

## Recovery, projection, and pruning

| Scenario | Required result |
|---|---|
| Crash after tool completion before history append | Resume promotes the persisted result exactly once. |
| Crash after atomic promotion | Tool message exists and rich checkpoint copy does not. |
| Source file changes/deletes | Resume uses stored bytes and never reopens/re-executes the completed call. |
| Corrupt persisted image | Deterministic unavailable marker; no provider bytes and no replay. |
| Current/incomplete loop | Image cannot be pruned. |
| Latest three completed assistant turns | Images remain unless 24-MiB retained cap requires oldest-first pruning. |
| Older/over-budget history | Image becomes the exact processed marker once; text/order/identity remain. |
| Sequential/parallel image start | Private input path is redacted through the same helper in both modes. |
| Legacy live descriptor fallback | Closed metadata validates before publication; unknown/private payload fields are rejected. |
| Events/logs/plugins/history query | Bounded text/status only. |
| Request dump | Deep-copy marker contains safe MIME/size only; live payload still contains the valid image. |

Automated coverage ownership: `agent/test/engine/llm_request_dumper_test.dart` proves canonical/Anthropic/Responses typed-image, data-URI, raw-base64, malformed-size, secret-redaction, and non-mutation behavior. `agent/test/engine/history_image_pruner_test.dart` proves exact three-turn and 24-MiB policy, tool-loop turn counting, current-loop protection, oldest-first replacement, idempotency, and preservation of text/order/tool identity/error state. `agent/test/engine/agent_runner_test.dart` and `agent/test/interfaces/` retain runner persistence and binary-free event/history-query compatibility. `agent/e2e_test/view_image_tool_e2e_test.dart` additionally proves authenticated admission-before-turn, immediate exact-file `view_image` scope for an unscoped session, `PIXELS_MAGENTA` derived from admitted pixels, public-frame redaction, receiver-side count/size/hash rejection, partial-admission cleanup, external deny/allow-once/full-access, text-only fallback, controlled restart after durable completion, source deletion, and one stable tool identity.

Automated model/policy ownership: `agent/test/core/models/user_attachment_test.dart` covers closed schema v1, durable/public projection separation, role and MIME/kind invariants, immutable ordering, legacy parsing, malformed metadata, and boundary-1/boundary/boundary+1 admission limits. `agent/test/evolution/attachment_store_test.dart` covers bounded chunking, verified MIME/hash/size, safe names and platform-neutral separators, 0600 payloads, exact-session grants, ownership mismatch, interruption/hash/overflow cleanup, message orphans, and idempotent session deletion.

## User attachment admission matrix

| Scenario | Required result |
|---|---|
| Hosted composer map without MIME hint | Valid upload-start carries a generic hint; Agent derives actual MIME/kind from bytes and admission succeeds. Fixture must use the real composer map shape. |
| New Conversation → first send → New Conversation | Successful submission clears the original attachment draft despite session creation; unrelated/newer drafts survive and a failed admission retains the original owner. |
| `+` beside Permission Mode | Opens File Picker once and preserves composer focus/text. |
| Paste image / drag file / picker file | Enters the same ordered draft attachment pipeline. |
| File at 5 MiB | Accepted after client and agent validation. |
| File at 5 MiB + 1 byte | Rejected before user-turn acceptance regardless of type. |
| Fifth file / aggregate above 20 MiB | Rejected with draft and prior ready attachments preserved. |
| Clipboard image without path | Materialized in the agent-owned store before turn acceptance. |
| Remote client-local path | Never enters daemon history or model projection; bytes stage first. |
| Incompatible hosted capability | Fails closed with draft retained and no command-embedded bytes. |
| Interrupted/hash-mismatch transfer | Retryable failure; no canonical message or durable partial file. |
| Folder on remote client only | Not recursively uploaded in v1. |

## Conversation and edit matrix

| Scenario | Required result |
|---|---|
| Relative durable attachment reference | Local retrieval resolves within the selected Agent attachment store, not process working directory; hash/size/scope failures return no bytes. |
| Sent user message | Ordered image thumbnails/file cards appear above text in live and history views. |
| Image activation | Opens the full-window accessible viewer at that picture without exposing path or reusable credential. |
| Image viewer | Lists every picture the loaded conversation holds in conversation order; opens at the pressed one; loads only the shown picture and its neighbours; arrows and counter show the full count for two or more pictures; swipe changes the picture in the reading direction; zoom pans instead of switching and resets on change; arrows are never mirrored and keyboard arrows follow the physical side; Escape, close, system back, and a tap beside the picture all close it. |
| Enter Edit | Existing attachments appear ready immediately and are not uploaded again. |
| Add/remove then Cancel | Original canonical bubble and attachment ownership remain unchanged. |
| Save with pending/failed new file | Save disabled or controlled failure; original bubble remains. |
| Save & Retry success | New attachment set becomes canonical exactly once. |
| Device/session switch | Transient attachment/edit state cannot bleed into another owner. |

## View Image timeline media matrix

| Scenario | Required result |
|---|---|
| Live completion timing | Durable final guarded result exists before the byte-free descriptor is published; no first-fetch 404 race. |
| Default expansion | Standalone image opens by default; manual collapse survives rebuilds, ordinary tools remain unchanged, and a containing tool group with viewed pictures never opens by itself and stays as the user left it. |
| Group thumbnails | Under every media-bearing group row, closed or open, each viewed picture shows one 72 pt cover thumbnail in order, wrapping to fill the line; a tap opens the viewer at that picture; a running view shows an empty 72 tile with the loading ring replaced by the picture; a failed or unavailable view has no tile and keeps its error inside the group; a single viewed picture without a group is unchanged. |
| Concurrent hosted frames | In-order wire frames stay ordered through asynchronous processing; delayed start cannot be overtaken by chunk/complete. |
| Live/history tool result | Title is `View Image`; thumbnail appears directly below it. |
| Near/far viewport | Hydration starts only near viewport and cancels on disposal/switch. |
| Local route | Authenticated Local Gateway returns only the bound media. |
| Remote route | Compatible hosted capability returns media only to the authorized requester. |
| Wrong user/device/session or expired identity | No bytes returned. |
| Pruned/expired media | Stable row shows `Image no longer available`. |
| Typed tool failure (`execution_failed`, unsupported/unknown route) | Explanation visible directly in the card body with error styling; header extracts file basename (e.g. `View Image: sample.png`); zero image blocks and unrelated final answer do not hide error. |
| Ordinary file/decode/permission errors | Failure reason honestly visible without inventing network/contact-error banners. |
| History hydration parity | Reopened session displays identical error presentation and title suffix as live stream. |
| Event/cache JSON | Contains metadata and opaque `media_id`; no base64, private path, or public URL. |

## Client hosted media admission and failure states (Task 481)

Client-owned rows. The public wire envelope is unchanged; only the client's
admission, retry, and presentation behavior is specified here.

| Scenario | Required result |
|---|---|
| More than two hosted media requests at once (tool images and attachment media) | At most two `conversation_media_fetch` envelopes are outstanding; the remainder are queued FIFO and admitted as permits release. |
| Queue wait longer than the route deadline | The waiter is still emitted and served; the 30-second deadline is measured from admission only. |
| Waiter cancelled before admission | No `conversation_media_fetch` and no `conversation_media_cancel` for that request; its permit is never consumed. |
| Active route cancelled or abandoned for an integrity failure | Exactly one `conversation_media_cancel` for a still-open route; the permit is released and the next waiter is admitted. No server cancel acknowledgement is assumed. |
| Relay refusal `rate_limited` | Exactly one retry, re-admitted through the same FIFO; the second refusal surfaces the temporary state. |
| Active route with no answer until its own deadline | Ends as the typed `deadlineExceeded` outcome and sends exactly one `conversation_media_cancel` for the still-open route; it is never retried automatically. |
| Waiter's own deadline after a long queue wait | The waiter ends `deadlineExceeded` 30 seconds after its admission, not 30 seconds after it was requested. |
| Relay refusal `unavailable`, `size_limit`, `invalid_request`, unknown code | One attempt, no retry, no relabeling; the ambiguous `unavailable` answer never claims deletion. |
| Transport loss during a load | Queued and in-flight routes end immediately; nothing is re-emitted and no permit leaks. Frames from the previous connection never complete a newer route. |
| Owner disposal with queued and in-flight requests | Every waiter and every in-flight route settles with `disconnected`, nothing is emitted or cancelled, the permit is released, and a second disposal is a no-op. |
| Ready-state gate | An unready or local transport emits no route at all. |
| Hosted bytes completing after an account switch | The caller still receives its bytes, and the hosted cache is not repopulated for the previous account. |
| Local transport, hosted uploads, byte-cache hits | Unchanged; none of them pass through the hosted media queue. |
| Row states | Known permanent absence → `Image no longer available` (no action); temporary (`rate_limited` after its retry, transport loss, deadline expiry) → localized temporary sentence plus `Retry`; every other failure → `Image unavailable` (no action). |

Automated coverage: `client/test/unit/services/hosted_media_relay_client_test.dart`
owns admission order, the bound, cancellation in both phases, refusal outcomes,
the retry budget and its re-queue, disconnect/old-generation cleanup, and the
deadline start. `client/test/unit/conversations/conversation_media_cache_test.dart`
owns the account-generation guard on hosted cache writes.
`client/test/widget/view_image_media_retry_test.dart` owns the three row states,
the retry controls (`view_image_retry`, `user_attachment_retry_<id>`), the
permanent surfaces (`view_image_no_longer_available`,
`user_attachment_no_longer_available_<id>`), and the Arabic copy.

The shared live hosted-relay scenario (refused-request count and
time-to-first-paint on a many-image conversation) is a later live run; it is not
claimed by these deterministic transport-double suites.

## Client Typed Tool Failure Presentation and Hydration Parity

### Implementation Symbols and Boundaries
- `UnifiedDeviceMapper`:
  - `mapLiveEvent` and `mapHistory` map `tool_result` events into `CanonicalEvent`.
  - Extracts typed text blocks (`toolResult['blocks']` where `type == 'text'`) or compatibility `output`/`content`.
  - Extracts `isError` from `event['isError']`, `toolResult?['isError']`, `errorCode`, or explicit error status.
  - Populates `CanonicalEvent.text` and `tool['output']` with the extracted explanation string.
- `ConversationState._merge`:
  - Preserves `text: incoming.text.isNotEmpty ? incoming.text : existing.text` on `EventKind.toolCall` merge so failure explanations are not dropped when reconciling tool calls and results.
- `ToolPresentationHelper`:
  - `getToolDetailSuffix`: recognizes `view_image` and extracts the target filename from `mapInput['path']` or `mapOutput['path']`, avoiding blank suffix headers.
  - `buildTitleWidget`: renders `View Image: <filename>` with error icon when status is `error`.
- `EventTile`:
  - `_buildToolContent`: when `toolName == 'view_image'`:
    - When `status == EventStatus.running`, preserves executing indicator without any failure banner.
    - When `widget.event.isError` is true (explicit error status, error kind, or typed `isError`/`errorCode`), renders dedicated `_buildViewImageError` card with safe displayText/text blocks (never stringified raw maps or base64).
    - When non-error and media is present, renders `_ViewImageToolTile` thumbnail and lightbox.
    - When non-error and media is missing/unhydrated, renders honest neutral `_UnavailableViewImage` (`Image unavailable`) without error banner or false unsupported claims.

## Security checklist

Reconciled against the completed `77b1–77b2`, `77d1–77d3`, `77e1–77e2`, `77g1–77g2/G2` and `77I5` receipts, not inferred from source existence. The current Ollama delta additionally passed 171 independent adapter/resolver/dumper tests and clean Agent analysis; short native-image dump redaction and invalid/incomplete tool batches are covered. Final reconciled suites and thinking/delivery gates remain separately open in `77I5`.

- [x] Authorization precedes every file-byte read.
- [x] Canonical target owns approval scope.
- [x] No remote or data-URI input path exists.
- [x] No binary enters logs, events, approvals, exceptions, plugin payloads, or history queries.
- [x] Declared extension cannot override magic MIME.
- [x] Batch and per-image budgets are deterministic in tool-call order.
- [x] Worker timeout terminates isolated processing and leaves no artifact.
- [x] Stale run cannot append a result to a newer owner.
- [x] Text fallback cannot start a provider retry loop.
- [x] Supported routes receive only explicitly admitted, store-verified user image pixels or validated typed tool images through the actual mode's codec; unsupported/unknown image routes halt before lossy dispatch. The path-only deterministic fixture still requires an explicit `view_image` call before receiving pixels.
- [x] Client-local remote paths never become agent/model paths.
- [x] Attachment and media access is isolated by user, device, and session.
- [x] Partial transfers, expired media, and session deletion leave no unauthorized durable artifact.
- [x] Typed tool failures display truthful actionable explanations without leaking private paths, credentials, or provider internal UUIDs.


Use isolated `SANAD_HOME` and `SANAD_STATE_HOME` directories with the deterministic `E2eFixtureAdapter`; never use a live provider or the primary user database. The test harness provisions `supports_image_input: true` under `model_capabilities` in `config.yaml` to satisfy authoritative route capability resolution, while `E2eFixtureAdapter` resolves admitted session attachments through `AttachmentStore` to invoke `view_image`. Admit through the authenticated private command, require its ACK before `think`, and prove the provider receives only text plus the Agent-owned path projection. The fixture must choose `view_image` before any bytes reach it and answer `PIXELS_MAGENTA` only after decoding the tool-result pixels. Public frame captures must contain neither base64 nor source/private paths. `agent/e2e_test/view_image_tool_e2e_test.dart` is the local daemon-backed owner and runs with `--concurrency=1`; the policy/store suites own 5 MiB and 4/20 MiB boundaries, restart orphan cleanup, exact ownership, unavailable references, and session deletion. Conversation widget/replay suites own thumbnail/Lightbox/history/Edit without re-upload. Unit, widget, and codec suites otherwise remain parallel.

The hosted-process owner is `client/e2e_test/hosted_attachment_relay_e2e_test.dart`, backed by the isolated Agent fixture in `agent/test/fixtures/hosted_attachment_relay_fixture.dart`. It must run alone with `--concurrency=1` and prove Client upload/chunking, terminal Agent ACK before `think`, Agent-local model path, successful `view_image`, reverse media reconstruction, and binary/private-filename absence from canonical commands. Private hosted-relay tests remain the authority for authenticated wrong-user/device/session/hardware, exact-requester delivery, TTL/rate/concurrency, idempotency, and disconnect route cleanup; public Agent/Client tests own sequence/hash/limit/cancel and consumer behavior.
