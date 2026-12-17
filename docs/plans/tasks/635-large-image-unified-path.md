---
id: 635
title: Large image unified preparation path and bounded payload classification
status: in_progress
gate: G2
remaining: ~90%
created: 2026-12-17
issue: 635
branch: fix/635-large-image-unified-path
delivery: own PR
---

# Task 635 — Large Image Unified Path

## Goal

A large user image attachment (reported 4,890,839 bytes, ~4.9 MB (~4.66 MiB), 1320×2868 16-bit RGB PNG) reaches the model through the same bounded image preparation owner as tool/screenshot images, and every payload-scanning regime on the image path classifies encoded media with bounded prefix parsing and iterative body scans rather than unbounded payload regexes, eliminating the `StackOverflowError` without weakening wire validation or diagnostic redaction.

## Locked decisions and scope

- **Two paths, one owner (owner decision, locked 12-17):** an image reaches the model by two paths — (1) the user's direct send in the conversation (user attachment → verified attachment reader → adapter data URI) and (2) the agent calling the image tool (`load_image` in the owner's wording; on base `d6ffe1ac` this is `view_image` plus `system_screenshot`, tool/screenshot images through `ImageWorker`, with the 4 MiB cap on **base64 characters** in `agent/lib/capabilities/image/image_policy.dart`). The fix MUST cover both paths and UNIFY them into one shared path as far as possible — one owner for image preparation (size/format policy, downscale/re-encode, base64 + data-URI building, token/media estimation), not a separate method per path.
- User attachments keep their existing admission limits (`UserAttachmentPolicy`: 5 MiB/file, 4 files/message, 20 MiB aggregate), store ownership, verification and unsupported-route rejection. Downstream preparation applies the shared `ImagePolicy`/`ImageWorker` rules; normalization (resize and JPEG85/alpha-PNG6 re-encode) is conditional on exceeding the selected detail edge or the 4 MiB base64-character cap, not mandatory for every input.
- **GIF is wire-format compatibility only:** the shared owner keeps a bounded GIF passthrough for provider-safe `image/gif` user attachments with a verified GIF signature and the exact 4 MiB base64-character cap. Do not imply GIF worker decoding, fabricated dimensions, a new `ToolImageBlock` MIME, or tool GIF support (`ToolImageBlock` remains PNG/JPEG/WebP and tool animation rejection is unchanged). Preparation parity applies to inputs valid on both paths.
- **Prepared vs raw boundary:** verified source bytes from either producer enter the same prepare operation. Replaying an already-prepared `ToolImageBlock` uses the same owner's bounded, strict wire projection — never a second lossy normalize, history rewrite, or encode/decode round-trip just to obtain wire strings. Prepared results are immutable and request-only; normalized MIME travels with its bytes, not the attachment's declared `att.mimeType`. Chat/Ollama detached tool-image ordering, Responses/Anthropic native nesting, tool IDs, and existing detail/omission rules remain unchanged. Preparation failure in measurement or dispatch is a local non-retryable turn error with existing safe policy text and zero HTTP calls, fallback, omission, raw bytes, or private paths; tool failure and screenshot text-only fallback remain distinct from a user-send failure.
- **Runner-owned preparation context:** the runner owns one explicit ephemeral preparation context across measurement candidates and final dispatch of a single model step, passed through options/copies (never a map keyed globally on request ID or adapter), bound to one verified store/run generation. Memo and projection lookups use ID + SHA-256 + detail, caching in-flight futures and successful results only for verified inputs; a hit cannot authorize conflicting reference/status/size/MIME claims or another store. Project only the actual selected history in its order. Dispose after the step or cancellation; no reuse across later steps, unrelated retries/routes, sessions. Standalone adapters get a call-local context. Keep the existing shared FIFO across both producers and attachments with no unrestricted fan-out of reads or isolates.
- **Cancellation:** queued work cancels before acquiring a permit, active work is killed (including stop during spawn), ports/timers close, release happens exactly once, and cancellation is rechecked after awaits and before transport. Cancellation is not a policy failure and must not produce a late result or HTTP request.
- **Shared media classification:** estimator heuristics, strict wire validation, and diagnostic redaction stay separate concerns. `CompactionTokenEstimator` keeps its existing public API, pricing semantics (encoded media transport 0 in text estimate; dimension-based image pricing; `media_bytes` byte accounting; homogeneous filler stays text), and shares image pricing ownership/delegation without adding a `PreparedImage` token estimate or a cross-step memory cache.
- **Coordinator decisions (locked 12-17):**
  - The owner's `load_image` is the existing `view_image` tool; together with `system_screenshot` it is the tool path. No tool rename.
  - User attachments use the SAME default detail as `view_image` (`auto`, 2048 edge) — the unification itself; no separate user-image policy.
  - An image that still exceeds the 4 MiB base64-character cap after normalization fails closed BEFORE the HTTP request with the existing actionable `ImagePolicyFailure` text surfaced as the turn error (never a Stack Overflow, never an oversized request).
  - GIF: a GIF the worker cannot decode keeps today's handling only when already within the 4 MiB base64-character cap; otherwise the same closed failure. This is a per-format rule inside the shared owner, never a per-path branch.
  - Prepare each attachment once per request build: `measureInput` and dispatch share the prepared results through the runner-owned ephemeral preparation context; canonical history is never mutated.
  - Pricing: keep the existing per-image ceiling for user attachments with no recorded dimensions (no message schema change in #635).
  - A `data:` string with no `;base64,` inside the bounded prefix window is text; state it in a test.
  - Tests run ONE FILE PER PROCESS (never a whole directory in one process); the G5 commands list the exact files.
- **Out of scope:** message admission, aggregate limits, store ownership, provider wire shapes, decoder-library rewrite, retention/client decoder changes, whole-directory test lanes, daemons, live models, or unrelated cleanup. Aggregate request image bytes remain a one-line follow-up.

## Gates

### G1 — Commit task plan and open draft PR
- [x] Commit this task file as `docs/plans/tasks/635-large-image-unified-path.md` on `fix/635-large-image-unified-path`.
- [x] Push the branch and open a Draft PR with `Closes #635`, mandatory `type/*` and `comp/*` labels, and no attribution lines.

### G2 — Failing-first behavioral regressions
- [x] Estimator: exact-result tests via `estimateWirePayload`, `estimateMessage`, and `estimateMediaTokens` for a ~6.5M-char data URI, ~6.5M-char homogeneous filler, and marker-bearing blob, plus case, whitespace, padding, the 500-character boundary, and malformed/overlong `data:` prefix. Preserve existing legacy substring/case behavior or explicitly pin the accepted difference (old URI matching was unanchored and accepted a valid prefix before trailing non-base64 text; `compaction_token_estimator.dart:45–49,237–245`). Red on base with `StackOverflowError`.
- [x] Preparation parity: deterministic synthetic 16-bit PNG through the actual verified attachment reader and each real tool producer (inject screenshot capture), comparing decoded bytes, normalized MIME, dimensions, base64 and data URI at the same detail, including a PNG→JPEG normalization case; use raw byte counts rather than a fuzzy MiB fixture target. Assert the base failure through the existing wire boundary (oversize or throw), not a missing new class.
- [x] Wire/adapters: keep a large reported-byte (~4,890,839-byte) PNG user-attachment OpenAI Chat and Codex measure-and-dispatch smoke assertion with zero-overflow; use small changed-MIME/order/shape fixtures for Anthropic and Ollama. Assert strict canonical base64 edge cases (standard alphabet, length, terminal padding, zero pad bits), unchanged canonical history/disk bytes, and no double normalization on replay.
- [x] Other payload scanners: near-cap Codex tool result through live `_preflight`, and a large diagnostic image/string through `LLMPayloadSanitizer` proving redaction with the original request unchanged; pruner/`_mediaDescription` large `data:` input without regex recursion.
- [x] Failure/cancellation/memo: over-cap and verification failure with zero HTTP calls and a terminal actionable error; count one preparation for measurement plus dispatch, cold preparation for a new step, no reuse on conflicting claims; deterministic stop while queued and while active, then the next job can run.

### G3 — Bounded payload classification across all four sites
- [x] `agent/lib/engine/context/compaction_token_estimator.dart:45–49,229–245,294–310` (wire text at `:220`, canonical message text at `:154`, legacy byte accounting at `:289`; do not rewrite the map/list tree walker at `:205,212`): remove both payload regexes and use bounded prefix parsing plus iterative body scans.
- [x] `agent/lib/engine/adapters/codex_responses_codec.dart:555–604,813–824` request preflight: replace the whole-URL regex match with bounded prefix parsing plus iterative base64 body validation; enforce the 4 MiB base64-character cap before payload work.
- [x] `agent/lib/engine/llm_payload_sanitizer.dart:261–287` (via `agent/lib/engine/llm_request_dumper.dart:458,513,545`): bounded iterative redaction for malformed/oversized image fields and long base64 without emitting payload; a parser miss must not be treated as safe text; keep MIME sniffing bounded (`:197`).
- [x] `agent/lib/engine/context/compaction_tool_pruner.dart:198–209`: replace the unbounded legacy MIME-prefix match with bounded prefix parsing while preserving legacy behavior.
- [x] Keep estimator heuristics, strict wire validation, and diagnostic redaction separate; enforce the wire cap before payload work. If replacing `_validatedBase64` (`tool_result_wire_codec.dart:293–307`) or `ToolImageBlock` validation (`agent/lib/core/models/tool_execution_result.dart:82–142`), use an equivalent canonical check and keep model/schema validation independent of capabilities.

### G4 — Unified image preparation owner, runner context, and adapters
- [x] Add the single preparation owner (`agent/lib/capabilities/image/image_preparation.dart`): verified source bytes → immutable `PreparedImage` (bytes, normalized MIME, dimensions, base64, data URI) built once; wraps existing `ImagePolicy`/`ImageWorker` with conditional normalization and the exact 4 MiB base64-character cap, plus bounded GIF passthrough (verified signature, exact cap, no dimensions fabrication or `ToolImageBlock` GIF MIME).
- [x] Route `view_image_handler` and `screenshot_tool` through the shared owner for base64/data-URI building; route replay of already-prepared `ToolImageBlock` through the same owner's bounded strict wire projection without re-normalizing or history rewrite.
- [x] Replace `ToolResultWireCodec.readVerifiedUserAttachmentBase64` / `loadVerifiedUserAttachments` raw-base64 output with verified-attachment → shared preparation for all adapter call sites (`base_openai_adapter.dart`, `base_anthropic_adapter.dart`, `codex_responses_adapter.dart`, `ollama_adapter.dart`); render normalized MIME with its bytes and keep wire shapes/order/nesting/detail rules unchanged.
- [x] Add runner-owned ephemeral preparation context across measurement candidates and final dispatch of one model step, passed through options/copies, bound to one verified store/run generation; memoize ID + SHA-256 + detail for in-flight and successful verified results only; reject conflicting reference/status/size/MIME claims or another store; project only selected history in order; dispose after the step/cancellation; no reuse across later steps, unrelated retries/routes, or sessions; standalone adapters get a call-local context.
- [x] Add cancellation through the shared `ImageWorker` FIFO/isolate path: queued cancellation before permit acquisition, kill active work including stop during spawn, close ports/timers, release exactly once, recheck after awaits and before transport; cancellation is not a policy failure and never yields a late result or HTTP request. Keep one shared FIFO across both producers and attachments.
- [x] Preparation failure in measurement or dispatch is a local non-retryable turn error with existing safe policy text, zero HTTP calls, no fallback/omission, and no raw bytes/private paths; preserve unsupported-route rejection; keep tool failure and screenshot text-only fallback distinct from user-send failure.
- [x] Keep `base_openai_adapter.dart` (1511/1515 allowlisted) and `base_anthropic_adapter.dart` (1220/1260 allowlisted) net-neutral or smaller by moving preparation/memo plumbing to its cohesive owner; never edit the guard or compress code. Check the ratchet during G4.
- [x] Move shared image pricing constants/formula (`compaction_token_estimator.dart:108–148`) to the shared image accounting owner and delegate; keep public estimator API and existing pricing semantics.
- [x] Update the owning docs/contracts: `docs/technical/multimodal_tool_results_and_view_image.md`, `docs/technical/context_compaction.md`, `docs/agent_engine/context_compaction_design.md`, relevant `docs/qa_maintenance/` guide, `agent/lib/capabilities/AGENTS.md` (Image Processing Boundary, including GIF wire compatibility vs tool format), and `agent/lib/engine/adapters/AGENTS.md` / `agent/lib/engine/AGENTS.md` only where a durable ownership or preparation-context statement changes. Avoid repeating the same design across all docs; run `graphify update .`.

### G5 — Focused verification and done check
- [x] Run `cd agent && set -o pipefail; fvm dart analyze 2>&1 | tail -5` clean.
- [x] Run the literal per-file focused test list one file per process with status-preserving bounded output (no whole-directory lane, daemon, live model, or second large fixture suite):
  - `cd agent && set -o pipefail; fvm dart test test/engine/compaction_token_estimator_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/engine/compaction_tool_pruner_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/engine/llm_request_dumper_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/capabilities/image_worker_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/capabilities/image_policy_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/capabilities/view_image_handler_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/capabilities/screenshot_tool_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/engine/adapters/codex_responses_adapter_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/engine/adapters/compaction_adapter_wire_closure_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/engine/adapters/remote_attachment_disclosure_wire_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/engine/adapters/ollama_image_adapter_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/engine/adapters/chat_tool_image_projection_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/engine/runtime/media_tool_event_ordering_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/engine/runtime/compaction_request_factory_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/engine/runtime/compaction_request_options_preservation_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/engine/run_cancellation_scope_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/guards/file_size_ratchet_guard_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/capabilities/image_preparation_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/capabilities/image_worker_cancellation_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/engine/adapters/image_preparation_context_test.dart 2>&1 | tail -5`
- [x] Add new focused test file(s) for preparation parity, payload sanitizer/pruner, and runner preparation context/cancellation to the literal list when created; run them one file per process.

### G6 — Final delivery
- [x] Merge latest `origin/main` into `fix/635-large-image-unified-path` (never rebase), resolve conflicts, rerun the changed test files one at a time plus the ratchet guard and `fvm dart analyze`, and push.
- [x] Mark the PR ready with updated verification results; `Closes #635` remains, no attribution lines.

## Acceptance Criteria

- [x] Given a reported-size (~4,890,839-byte) user PNG attachment, when OpenAI Chat or Codex builds and measures the request, then no `StackOverflowError` occurs and the serialized image uses the shared prepared image within the 4 MiB base64-character cap.
- [x] Given the same synthetic 16-bit PNG through the verified attachment reader and a real tool producer (same detail), when prepared, then decoded bytes, normalized MIME, dimensions, base64 and data URI match (including PNG→JPEG); canonical history and on-disk attachment bytes are unchanged; replay is not double-normalized.
- [x] Given a near-cap Codex tool result, a large diagnostic image/string through the dumper sanitizer, a large pruner `data:` input, or a ~6.5M-char URI/plain/marker blob through `estimateWirePayload`/`estimateMessage`/`estimateMediaTokens`, then no stack overflow occurs, strict validation/redaction remains intact, malformed/overlong fields are redacted rather than emitted, and estimator pricing/boundary behavior matches pinned tests.
- [x] Given a user image that exceeds the shared cap or fails store verification, then the turn fails locally with safe actionable text, zero HTTP calls, no fallback/omission, and no raw bytes or private path.
- [x] Given measurement plus dispatch of one model step, then preparation executes once (in-flight futures memoized on ID + SHA-256 + detail for verified inputs), a new step prepares cold, conflicting claims never hit, and cancellation while queued or active releases exactly once, kills active work, and prevents any late result or HTTP request.
- [x] Given both image paths, one owner owns size/format policy, conditional downscale/re-encode, base64/data-URI building, and image token/media estimation; GIF is bounded wire compatibility only; no divergent per-path policy remains.
- [x] Given the repository guards, `fvm dart analyze`, the per-file focused tests, and `file_size_ratchet_guard_test.dart` pass, allowlisted adapters are net-neutral or smaller, docs/contracts are updated, and the final `origin/main` merge preserves all results.

## Definition of Done

- [x] Task file committed first (G1) and draft PR opened; gates committed/pushed in order with red-first tests.
- [x] Analyzer clean; literal per-file tests and ratchet guard pass with bounded output.
- [x] Docs/contracts updated and `graphify update .` run.
- [x] Latest `origin/main` merged, changed test files rerun one at a time plus ratchet/analyzer, branch pushed, PR marked ready.
- [x] No unrelated refactor, no new provider behavior, no allowlist increase, no attribution lines in commits or PR body.

## Current status

Complete: G1–G6 verified. Merged `origin/main` (`9cbc351d`), reran analyzer and all literal per-file tests plus the size ratchet guard, pushed, and marked PR #640 ready for review.

## Out-of-scope follow-up

- Evaluate aggregate request image bytes separately; do not change message admission, aggregate limits, store ownership, or provider shapes here.
