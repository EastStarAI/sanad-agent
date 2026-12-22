---
title: "653 — Driver-only composer file attach hook"
status: completed
current_gate: G6
remaining: 0.0
---

## Goal

Let a live tester attach one or more local image files to the running Client composer through `sanad-dev ui attach --path <file>` with no OS-level input, using the picker's own draft/attachment routing path, while the hook is compiled only into the driver entry and provably absent from release builds.

## Locked Decisions and Scope

- Command: `sanad-dev ui attach --path <file>` (repeatable `--path`, one or more files). Relative paths resolved by the CLI to absolute before RPC; extension accepts absolute local paths only.
- Client driver extension `ext.sanad_client.attach` lives in `client/lib/driver/attachment_driver_extension.dart`, registered only from `client/lib/driver_main.dart` (documented order, after `registerHoverExtension`, before dictation group). Production `client/lib/main.dart` gains no hook and imports no driver module.
- Reuse the picker entry point: extract `ComposerContainer._routePickedFiles` into one public composer entry (`attachFiles(BuildContext, List<XFile>)` or equivalent single owner); every existing caller (pickup recovery, mobile source picker, desktop/mobile file picker at `composer_container.dart:308`, `:326`, `:334`) routes through that same public entry, so it is one owner rather than a parallel copy. Routing stays owned by `ComposerInputRouter.routeItems(source: DraftAttachmentSource.picker)` and `ConversationInputCubit.addDraftAttachment`; no forked attachment logic.
- Handler collects every element keyed `composer_add_attachment` with a collect-all walk (the single-match `findElementByKey` at `client/lib/driver/driver_widget_filters.dart:100` returns only the first match and is not sufficient). Zero matches → `composer_not_mounted`; two or more → `composer_ambiguous` with zero mutation; one → resolve its ancestor `ComposerContainer` (same pattern as `_findKeyed` / `findAncestorWidgetOfExactType` in `client/lib/driver/dictation_driver_extensions.dart:204`, :161).
- Validation before any mutation: path absolute and non-empty; exists; regular file with `followLinks: false` (reject directories and symlinked final components); `composer.capabilities.supportsAttachments`; size ≤ `DraftAttachmentPolicy.maxFileBytes(composer.capabilities)`. Stable error codes: `invalid_path`, `path_not_found`, `not_regular_file`, `attachments_unsupported`, `too_large`, `composer_not_mounted`, `composer_ambiguous`. Count/total limits remain enforced by `addDraftAttachment`; extension reports typed rejection without echoing bytes/full path.
- Extension response observability: `addDraftAttachment` returns `void`, emits `attachmentError` only when the target is the active draft scope, and silently returns for same-content duplicates. Derive `admitted` from the scoped attachment count before/after routing (`_scopeAttachments` or an equivalent read accessor), read `attachmentError` from cubit state only for the active scope, and report duplicate content as `already_present` with no new admission rather than a fresh attach. Count/total rejection reports `admitted: 0` plus the typed error kind/limit and is never reported as a successful new attachment.
- Oversized single file is rejected with `too_large` rather than following the picker matrix's same-machine file-token fallback; the picker matrix itself is unchanged.
- Non-image same-machine files follow the existing picker routing (file-reference token); the command does not fork that behavior. Only supported images become draft attachments.
- CLI: `scripts/flutter_driver_cli/flutter_vm_controller.dart` adds `attach(paths)` modeled on `enterText` (isolate discovery by extension, `_callRpc`, tree-change verification with `--no-verify` opt-out); `cli_runner.dart` adds `attach` case and usage; `sanad-dev` adapter adds `--path` to `_uiDriverValueFlags` and `attach` to `uiDriverVerifyingCommands` only (never `uiDriverActivatingCommands` — no OS input, like `hover`). `cli_help.dart` lists the command.
- The command admits files to the draft and returns; upload progress, sending state, and send are observed by the normal `sanad-dev ui` snapshot/find/wait-for + send flows.
- Out of scope: batch recipe `attach` step, mobile camera/gallery hooks, release-build E2E.

## Gates

### G0 — Study and task commit
- [x] Write `STUDY.md` in the study out-dir and align task file at `docs/plans/tasks/653-driver-attach-hook.md`.
- [x] Commit the task file on `chore/653-driver-attach-hook` (`docs/plans/tasks/653-driver-attach-hook.md`, `docs/llms.txt`), push, open DRAFT PR (Closes #653).

### G1 — Red-first tests
- [x] BLOCKER 1 (review): release guard resolves import/export/part URIs (relative, package, conditional) against each source/package root; pin relative + package cases while keeping the presence check. Closed in c256c5ac (`client/test/guards/driver_only_absent_from_release_guard_test.dart`, 4 tests).
- [x] Add client widget/unit test covering mounted-composer attach success (real temp PNG under `$TMPDIR` → draft attachment, source picker, ready) and validation failures (`path_not_found`, `not_regular_file` for directory and symlinked final component — `$TMPDIR` fixture proves symlinked parents pass while a symlinked final component is rejected, `too_large`, `attachments_unsupported`, `composer_not_mounted`, two mounted composers → `composer_ambiguous` with no draft mutation, non-image same-machine → path token).
- [x] Add same-client test cases for count/total limit rejection (typed error, `admitted: 0`, no new attachment) and duplicate-content no-op (`already_present`, no fresh admission).
- [x] Add guard test `client/test/guards/driver_only_absent_from_release_guard_test.dart`: first assert the driver-only surface exists (`lib/driver/attachment_driver_extension.dart` registers `ext.sanad_client.attach` and `lib/driver_main.dart` calls `registerAttachExtension()`), then assert absence (no `package:sanad_client/driver/` or `driver_main.dart` import from `lib/main.dart` or any non-driver `lib/` file; `ext.sanad_client.attach`/`registerAttachExtension` appear only in `lib/driver/` and `lib/driver_main.dart`). The presence assertions are what make the guard red before G2; keep both halves.
- [x] Extend `client/test/unit/scripts/flutter_driver_cli_test.dart`: documented-order test (:2282) includes `registerAttachExtension` in code and `ext.sanad_client.attach` in the `driver_main.dart` doc-comment list; update the test title ("all seven service extensions" → new count); attach parse tests (missing `--path` fails before connecting, `--path` forwarded as JSON list, `--no-verify`, unreachable endpoint proves no connection); controller-source assertion for `_discoverIsolateId('ext.sanad_client.attach')`.
- [x] Extend `scripts/sanad_dev/test/developer/sanad_dev_ui_driver_test.dart`: `--path` value fidelity (value equal to `--home` forwarded verbatim), wall-timeout budget, non-activating assertion.
- [x] Run focused tests and confirm red for the missing feature.

### G2 — Client driver extension and composer entry
- [x] BLOCKER 2 (review): carry per-item admission/duplicate/token/rejection outcomes back through the picker route (no shared error/text-delta inference); preflight limits for attach so no-mutation holds; mixed-outcome and multi-file limit tests; ambiguity test uses two REAL mounted composers with separate draft scopes and asserts both drafts/text unchanged. Closed in c256c5ac (`ComposerRouteResult`, `DraftAttachmentAdmission`, `preflightDraftAttachments`, widget/unit tests).
- [x] Extract the picker's post-pick routing from `ComposerContainer._routePickedFiles` into one public composer entry used by all existing callers and the driver handler; keep `ComposerInputRouter.routeItems` and `DraftAttachmentSource.picker` unchanged.
- [x] Add `client/lib/driver/attachment_driver_extension.dart` with `registerAttachExtension()`, collect-all composer lookup plus testable path-validation/attach helper (zero → `composer_not_mounted`, multiple → `composer_ambiguous`), scoped count/error observability (`admitted`, `already_present`, typed limit rejection), and bounded response with basenames/counts only.
- [x] Register `registerAttachExtension()` in `client/lib/driver_main.dart` in documented order and update its doc comment list.
- [x] Run focused client tests; confirm green (full analyze rerun in G6).

### G3 — CLI plumbing
- [x] BLOCKER 3 (review): consume attach option values before flag interpretation, reject a dangling `--path` before connect, preserve filename whitespace; flag-shaped value and malformed-repeat end-to-end tests with the fake VM service. Closed in 6be9c075 (`_consumeAttachArgs` in `scripts/flutter_driver_cli/cli_runner.dart`; tests in `client/test/unit/scripts/flutter_driver_cli_test.dart`).
- [x] BLOCKER 4 (review): attach verification fails before dispatch when the baseline is unavailable, applies the remaining deadline to discovery/RPC/observation, states whether dispatch happened, keeps the structured VM extension error in `data`; tests for baseline failure, stalled observation, and VM error response. Closed in 6be9c075 and 5ad068e4 (`scripts/flutter_driver_cli/flutter_vm_controller.dart`; baseline/stalled/VM-error tests in `client/test/unit/scripts/flutter_driver_cli_test.dart`).
- [x] Add `attach` to `scripts/flutter_driver_cli/cli_runner.dart` (repeatable `--path`, validation before connect, usage text) and `attach(...)` to `scripts/flutter_driver_cli/flutter_vm_controller.dart` with tree verification and `--no-verify`.
- [x] Update `scripts/sanad_dev/lib/src/developer/developer_ui_driver.dart` (`--path` in `_uiDriverValueFlags`, `attach` in `uiDriverVerifyingCommands` only) and `scripts/sanad_dev/lib/src/cli/cli_help.dart`.
- [x] Run focused `scripts/sanad_dev` tests; confirm green (analyze in G6).

### G4 — Documentation and skill
- [x] Update `docs/technical/flutter_vm_driver_cli.md` (components, public primitives, validation codes, picker-entry reuse, driver-only absence, verification; name `attach` as the validated path and raw `ext` as a diagnostic with no path-resolution guarantees), `docs/qa_maintenance/flutter_vm_driver_cli_qa.md`, `.agents/skills/sanad-client-tester/references/interactive-ui-testing.md`.
- [x] Update `client/AGENTS.md`: line 46 documented extension order list (`auth_url`, `inspect_ui`, `enter_text`, `scroll`, `tap`, `reveal`, `hover`, `attach`, then dictation group) and line 47 driver module list (`attachment_driver_extension.dart`, driver-only, never installed by `main.dart`).
- [x] Keep `scripts/flutter_driver_cli/AGENTS.md` consistent only if a durable rule changes.

### G7 — Re-check 1 rework
- [x] REOPENED (re-check 1): `ComposerInputRouter.routeItem` maps a rejected `DraftAttachmentAdmission` to `outcome: rejected` with `error: admission.error` (typed `errorCode`); router test makes `addDraftAttachment` reject at routing time and asserts `rejected`, `too_many`, and no second draft attachment. Closed in 9c651dd7 (`client/lib/features/conversations/presentation/utils/composer_input_router.dart`; `client/test/unit/presentation/composer_input_router_test.dart`, 18 tests).
- [x] REOPENED (re-check 1): the attach extension no longer trims a non-empty path; only empty/whitespace-only values are `invalid_path`; extension-level widget test proves a filename with surrounding whitespace keeps its exact path and a whitespace-only path fails closed. Closed in 566aa642 (`client/lib/driver/attachment_driver_extension.dart`; `client/test/widget/composer_driver_attach_test.dart`, 14 tests).
- [x] REOPENED (re-check 1): the CLI tracks whether the attach RPC was actually sent; a post-send timeout reports `data.dispatched: "unknown"` with `rpc_sent: true` and a do-not-retry warning, never `dispatched: false`; post-send timeout test uses a hanging fake VM service. Closed in 15f4f4e8 (`scripts/flutter_driver_cli/flutter_vm_controller.dart`; `client/test/unit/scripts/flutter_driver_cli_test.dart`, 98 tests).

### G5 — Live verification
- [-] (coordinator live check pending) No driver-enabled runtime was launched in this delivery turn per scope; static/widget/CLI coverage proves the hook, and live attach evidence remains a coordinator-owned follow-up on a driver runtime.
- [-] (coordinator live check pending) On a driver-enabled runtime (consent/permission per runtime rules), open a conversation with an attachments-capable capability, run `sanad-dev ui attach --path <tmp-image.png>`, observe the attachment rail tile via snapshot, send, and observe upload/sending/completion without OS input.
- [-] (coordinator live check pending) Confirm at least one negative path (missing file) fails closed with a stable code.

### G6 — Delivery
- [x] BLOCKER 5 (review): investigate the "Supervisor skill tests" CI failure at d21ec06f (pre-existing vs PR-caused), fix if PR-caused, report either way; add required `type/*`/`comp/*` labels. Finding: not PR-caused — the failing test is `2026-12-17/continue-restores-launch-budget` (20 s timing wait) in `.agents/skills/delegate-task-supervisor/test/incident_regression_test.mjs`, which the PR does not modify; the lane runs only because `.agents/skills/*` maps to `agent=true`; `main` run 50186169642 (head 7cb696fe) passed the lane (job 154771473992), and three targeted local reruns passed. PR #654 labeled `type/feature`, `comp/client`, `comp/tools`.
- [x] Merge latest `origin/main`, resolve conflicts, rerun touched test files one per process + ratchets + hardcoded-strings guard + analyzers with bounded output.
- [x] No graphify-out directory; commit with `sanad-agent@eaststarai.com`; push `chore/653-driver-attach-hook`; mark PR ready.

## Acceptance Criteria

- [x] Given a mounted composer and a valid local image, when the driver attach hook runs, then the image is admitted as a draft attachment with `DraftAttachmentSource.picker` and no OS-level input (widget coverage; live runtime evidence blocked by scope).
- [x] Given missing, directory/symlink, oversize, duplicate-content, count/total-limit, or unattachments-capable-composer conditions, when attach runs, then it fails closed or reports the documented typed outcome before mutating the draft unexpectedly.
- [x] Given two mounted composers, when attach runs, then it fails closed with `composer_ambiguous` before mutating either draft.
- [x] Given a release entry (`client/lib/main.dart`), when dependencies are inspected, then no path imports `lib/driver/` or `driver_main.dart` and the guard test passes.
- [x] Given `--path` equal to a launcher flag value, when `sanad-dev ui` plans the run, then the value is forwarded unchanged; attach never activates the Client window.
- [x] Given tests, when focused suites run, then all new tests fail before implementation and pass after, with analyzers clean.

## Definition of Done

- [x] `fvm flutter analyze` in `client/` passes; focused client unit/widget/guard tests pass.
- [x] `fvm dart analyze` and focused tests in `scripts/sanad_dev/` pass (standalone package ownership).
- [x] Technical spec, QA matrix, tester skill reference, and `client/AGENTS.md` updated.
- [-] Live acceptance evidence deferred to coordinator (coordinator live check pending; no driver runtime launched in this delivery turn).
- [x] Task file status/checkboxes updated; branch pushed; PR opened for #653 and marked ready.

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
