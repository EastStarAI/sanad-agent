---
title: "Flutter VM Driver CLI QA Matrix"
description: "Static, managed-runtime, live interaction, and platform compatibility coverage for agent-driven Flutter control."
---

# Flutter VM Driver CLI QA Matrix

## Static and Unit Coverage

| Scenario | Expected result |
| --- | --- |
| CLI help without a running Client | Succeeds without VM discovery |
| `enter-text` with only a key and no text | Fails before connecting; the key value is never treated as input text |
| Missing batch recipe | Fails before connecting with a bounded error |
| Explicit VM endpoint | Is preserved exactly and does not trigger process-table discovery |
| Active authentication URL | The controller selects the isolate advertising `ext.sanad_client.auth_url` and returns the HTTP(S) URL from that Client only |
| Missing authentication challenge | `auth-url` exits nonzero with a bounded error and no fallback to another isolate, Client, browser, or heap object |
| Invalid authentication URL | Non-HTTP(S) values are rejected without echoing the rejected value |
| Authentication URL output | Human mode writes only the URL to stdout; the value is absent from general snapshots and persisted runtime surfaces |
| Element query | Matches key, tooltip, type suffix, and free-text query deterministically |
| Rich text extraction | `Text.rich`, `RichText`, and `SelectableText.rich` expose their rendered plain text rather than an empty `Text.data` value |
| Message body identity | User and assistant Markdown each render exactly one event-scoped `*_message_body:<eventId>` key |
| Batch message-body evidence | `message_bodies` returns only event-scoped user/assistant bodies, at most the latest 50, with total count and explicit truncation metadata |
| Markdown consolidation | Multi-block Markdown text is joined in display order on the keyed message-body row without duplicate descendant rows |
| Element enabled state | Buttons, icon buttons, list tiles, ink wells, popup menus, and text fields report `enabled` from their live callbacks (keyed wrappers resolve the first descendant control); widgets without enabled state omit the field, and human output marks only disabled rows `(disabled)` |
| Workspace browser driver keys | Each folder row exposes `workspace_browser_folder_row:<name>`, and its rename/delete buttons expose `workspace_browser_rename_button:<name>` / `workspace_browser_delete_button:<name>`; mutation buttons are absent at the managed root |
| Permission card driver keys | Options expose `permission_option_once`, `permission_option_deny`, and the `permission_option_always` menu trigger; the menu items expose `permission_option_session` (Allow in this conversation) and `permission_option_workspace` (Allow in this workspace); the deny comment and submit expose `permission_deny_comment_input` and `permission_deny_submit_button` |
| Secret request driver keys | The composer secret card exposes `secret_request_card`, `secret_request_reason`, one `secret_input_<NAME>` per field, `secret_toggle_visibility_<NAME>` for masked fields, `secret_replaces_<NAME>` when a stored value is replaced, `secret_request_error`, `secret_request_save_btn`, and `secret_request_skip_btn`. `sanad-dev ui enter-text` must use dummy values only; inspection never echoes a field value |
| Elicitation request driver keys | The composer elicitation card exposes `elicitation_request_card`, `elicitation_request_connector`, `elicitation_request_message`, `elicitation_input_<NAME>` for text/number/integer fields, `elicitation_enum_<NAME>` for the inline enum radio-list container, one `elicitation_enum_option_<NAME>_<INDEX>` per enum option (index in schema order; tap the option key to select it), `elicitation_bool_<NAME>`, `elicitation_masked_notice_<NAME>`, `elicitation_field_type_<NAME>`, `elicitation_field_requirement_<NAME>`, `elicitation_request_error`, `elicitation_accept_btn`, `elicitation_decline_btn`, and `elicitation_cancel_btn`. `sanad-dev ui enter-text` must use dummy values only; masked field values never appear in inspection snapshots. A zero-field confirmation in a Full Access workspace is auto-accepted by the daemon and produces no card; default-mode confirmations and all field forms still render |
| Workspace security driver keys | Composer permission menu items expose `composer_permission_mode_default` and `composer_permission_mode_full_access`; the Workspace Settings security card segments expose `workspace_security_mode_direct`, `workspace_security_mode_protected`, `workspace_security_discovery_owner_only`, and `workspace_security_discovery_disabled`, each reporting `selected` through `Semantics(selected:)`. The sidebar `workspace_settings_btn` stays hover-only (an invisible tappable target would invite accidental taps); drivers open Workspace Settings from the Settings navigation instead |
| Analyzer and formatter | All changed Client and script sources pass |
| Snapshot generation | Two consecutive `snapshot --json` invocations report a strictly increasing `generation` and a stable `signature` for an unchanged tree |
| Generation concurrency | The counter is incremented under an advisory lock keyed by the resolved endpoint, so concurrent invocations never return the same value and no endpoint token reaches the filesystem |
| Fresh snapshot | `snapshot --fresh` re-captures until two consecutive trees agree and reports `fresh: true` with `settled: true` |
| Fresh snapshot that never settles | `snapshot --fresh` still returns the last tree but reports `fresh: true` with `settled: false` instead of claiming quiescence |
| Default snapshot freshness | A snapshot without `--fresh` reports `fresh: false` and omits `settled`, so the field is never read as a failed quiesce |
| Verification field types | Every action result (single action and every batch step) reports `verified` as a JSON boolean and `verification` as one of `key`, `present`, `absent`, `text`, `tree`, `no_observable_change`, `none`, `type_census`; no channel is emitted as a string into `verified` |
| Verification channel stability | The same physical outcome reports the same `verification` with and without `--verify`: an inert tap is `no_observable_change` in both cases, and only the exit status and success flag differ |
| Observation-only result | A batch `snapshot`, `sleep`, or `message_bodies` step still reports both fields, with `verified: false` and `verification: none` because the step asserts no post-condition |
| Disabled verification | `tap --no-verify` and `enter-text --no-verify` report `verified: false` with `verification: none` instead of omitting the fields |
| Cold artifact cost | The first `ui` call after a source or dependency change reports `build_ms` equal to the compile time; a call served by the cached artifact omits `build_ms` |
| Wait with elapsed time | `wait-for --key` returns `duration_ms` and `data.waited_ms`, and succeeds after a late element appears |
| Wait for absence | `wait-for --absent` fails closed when the element persists past `--timeout`, reporting `<target> is still present after Nms; absence not observed` plus the probe count, never a bare timeout |
| Type absence proof | `wait-for --absent --type` succeeds only when the rendered type census shows the type is not rendered, and fails closed with a `type census truncated` message rather than a timeout diagnostic when the census was truncated |
| Type absence that arrives late | A rendered type that stops being rendered inside `--timeout` is reported as a success (`verification: absent`, `data.evidence: type_census`); the wait is never capped at the first census |
| Type absence that persists | A type still rendered at the deadline fails with `<type> is still rendered (proven by the rendered type census) after Nms; absence not observed`, `data.evidence: type_census`, `data.still_rendered: true`, and `verification: type_census` |
| Fail-fast absence | `wait-for --type --absent --no-wait` (or `no_wait: true` on a batch step) judges the first census and returns the same evidence-bearing failure in one probe, with `after a single check (Nms)` in the message |
| Census bound | The rendered type census is bounded by the elements it walks (20000) and not by the number of distinct rendered types, so a tree with hundreds of distinct widget types is still a complete census |
| Rendered but uninspected type | `wait-for --type CircularProgressIndicator` fails immediately with `<type> is still rendered (proven by the rendered type census) …, but it is not inspected`, `data.evidence: type_census`, and `verification: type_census` instead of waiting out the timeout |
| Offstage scroll target | `scroll --until-visible` fails fast with `target offstage/not found; navigate first` instead of hanging, and succeeds without scrolling when the target is already rendered |
| Plain tap on an inert widget | Exits `0` with `verified: false` and `verification: no_observable_change`; the message contains `tap dispatched; no observable change` and warns against a blind retry |
| Strict tap post-condition | `tap --verify`, `--expect`, or `--expect-absent` make an unchanged tree a failure with `verified: false`, `verification: no_observable_change`, and the same dispatched-once wording; `--no-verify` accepts a deliberate no-op and reports `verification: none` |
| Tap baseline placement | The controller reveals the selector (`ext.sanad_client.reveal`) before capturing the baseline, so an auto-scroll that moves bounds is not credited to the tap as `verified: tree` |
| Tap after auto-scroll | After `ext.sanad_client.reveal` scrolls an offscreen target, the tap waits for `WidgetsBinding.instance.endOfFrame` before reading its rect, so the pointer is dispatched to the laid-out position rather than a fixed-delay guess; a widget test proves the synthetic tap path delivers one tap |
| Unrevealed baseline | A Client that does not register `ext.sanad_client.reveal` still taps and verifies, and both the verified and the failed messages state that verification may be affected by auto-scroll |
| Tap result shape | JSON reports `key`, `x`, `y`, `generation`, and `duration_ms` in addition to the existing fields |
| Enter-text post-condition | A changed rendered value verifies as `text` without echoing the value; an obscured field verifies as `tree` when the widget tree changes and fails with `--no-verify` offered when it does not |
| Enter-text controller mismatch | A `controller_matched: false` answer still runs the observable-tree window: an observed text change succeeds as `text`, and no change fails with a message naming both the controller mismatch and the missing tree evidence |
| Wall-clock kill | A driver child that overruns the computed cap is killed and the command exits `124` with a bounded diagnostic |
| Wall-clock budget | The cap includes each action's post-delay and verify window, a hover's dwell instead of a post-delay, and a batch recipe adds every step's own timeout, delay, verify window, hold, hover dwell, and sleep |
| Explicit wall clock | `--wall-timeout <sec>` replaces the derived cap for the whole child process, is never forwarded to the driver, and is documented in `sanad-dev ui -h` under `Launcher Options` |
| Batch deadline source | A step without its own timeout runs under the batch `--timeout`, so the launcher's budget and the driver's enforced deadline are the same value; a step with its own longer timeout keeps it and the transport timeout follows the longest step |
| Process-tree kill | A killed driver child leaves no live descendant, so the `dart` grandchild behind an `fvm` wrapper cannot keep acting |
| Compile deadline | A driver CLI compilation that exceeds its deadline is killed with its process tree and falls back to the JIT path |
| Partial batch evidence | A batch killed at the wall clock reports the steps that completed, both as persisted per-step evidence and as a partial result (`timed_out`, `partial`, `steps_total`, `completed`) |
| Stale screen after agent restart | A batch that ran `snapshot`, then sees a changed daemon pid in the active Home's endpoint record, refuses the next step with the pid reason (`111 -> 222`) and a fresh-snapshot instruction; an unchanged pid runs the step |
| Restart during effect preflight | A restart landing while a tap resolves its target (after the step-entry check) still refuses the effect before dispatch, and the batch summary names the rejected step and the unexecuted remainder |
| Batch failure summary | A batch that stops at a rejected step prints one summary line naming that step and the number of later steps that did not run, in addition to the one progress line per executed step |
| Artifact cache | A source-matched native artifact is compiled once per fingerprint, reused afterwards, replaced after a source change, and pruned when stale while a fresh staging file of another invocation survives |
| Artifact dependency invalidation | Changing `client/pubspec.lock`, `client/.dart_tool/package_config.json`, `.fvmrc`, or the Dart SDK version produces a new artifact and a rebuild |
| Artifact disappearance | An artifact that disappears after the cache check falls back to the JIT path instead of failing the action |
| Launcher argument fidelity | A driver value that equals a launcher flag (for example `enter-text --text --home`) is forwarded verbatim, while launcher flags before the sub-command or after `--` are stripped |
| Batch action plus wait | One `batch` recipe chains a tap with a `wait_for` step and returns both results from a single connection |
| Long press | `tap --hold-ms 800` forwards `hold_ms` to `ext.sanad_client.tap`, which holds the press before `PointerUp`; a batch tap step's `hold_ms` does the same |
| Long-press bound | `--hold-ms` above 5000, negative, or non-numeric fails before connecting with the bound named, and the Client rejects the same range authoritatively without dispatching |
| Long-press wall clock | The launcher cap includes the requested hold for a single tap and for a batch step, so a hold is never killed by a budget that ignored it |
| Hover dwell | `hover --key <row> --ms 800` enters the target through `ext.sanad_client.hover`, keeps the pointer there for 800 ms while the tree is observed, then removes it; both phases share one pointer id |
| Hover bound | `--ms` above 5000, negative, or non-numeric fails before connecting with the bound named, and the Client rejects the same range without dispatching a pointer event |
| Hover exit guarantee | A hover exits after a failed observation, a failed `--expect`, and a strict verdict; the Client additionally schedules its own exit at the dwell plus 500 ms so a driver killed mid-hover cannot leave a control expanded |
| Hover-only affordance | `hover --key <row> --expect <row>_menu` reports `verified: true` and `verification: key` when a key that is built only while hovered appears during the dwell; with nothing else observed, the same command without `--expect` exits `0` with `no_observable_change` |
| Hover on a covered target | A hover is dispatched, never refused, because it cannot click; the result names the blocking key so an unchanged tree cannot be mistaken for a dead row |
| Hover wall clock | The launcher cap adds the `--ms` dwell (default 2000 ms) for a single hover and a batch step's `hover_ms`, because the dwell is the observation window |
| Batch hover | A batch `hover` step accepts `hover_ms` and forwards it as the dwell of the same two-phase call |
| Batch `press_key` | A batch `press_key` step with `modifiers` forwards the key and each held modifier to `ext.sanad_client.press_key`; the seam dispatches meta+enter to a shortcut that plain enter does not trigger, and an unknown key or modifier is rejected before any event is dispatched. Letters a-z and digits 0-9 are typed into a focused TextField at the caret (`a`, `7`, Shift+`z` gives `a7Z`) while unsupported modifiers still suppress typing; meta+v reaches a meta+V shortcut and does not type `v`. A permission-card recipe is: `wait_for` `permission_option_once` (timeout_seconds 120) then `tap` `permission_option_once`; Session/Workspace first `tap` `permission_option_always` to open its menu then `tap` `permission_option_session` or `permission_option_workspace`; Deny `tap`s `permission_option_deny` to open the form then `tap`s `permission_deny_submit_button` (optional `enter_text` on `permission_deny_comment_input`). |
| Batch paste step | Focus the composer, populate the clipboard with an image or long text, then `press_key` `v` with `meta` (or `control`) through the driver seam; `ComposerPasteCapture`'s `ComposerPasteIntent` calls `_handlePaste` and routes the image or text once. The driver never replaces the field text; `ExternalPasteManager.handlePaste(text)` remains available for supplied text at the caret but not for images. Covered by `client/test/widget/composer_input_routing_and_paste_test.dart`. |
| Batch `resize_window` | A `resize_window` step takes positive `width`/`height` pixels and optional `x`/`y` and calls `ext.sanad_client.resize_window`, a driver-only extension that invokes `windowManager.setBounds` on macOS, Windows, and Linux; phones and non-desktop targets return a clear desktop-only refusal. The extension is registered only from `driver_main.dart` and is unreachable from the release Client. Covered by `client/test/unit/driver/window_resize_extension_test.dart` and `client/test/unit/scripts/flutter_driver_cli_test.dart`. |
| Batch `find` | A `find` step reuses the inspect projection and returns `count` plus matching element data; an empty match fails with `target_absent` so an `optional` step skips it |
| Batch `drag` | A `drag` step forwards selector/coordinate fields, non-zero `dx`/`dy`, and bounded `duration_ms` to `ext.sanad_client.drag` in the same connection; the Client's named synthetic touch drag updates a pan gesture target without OS input |
| Batch `texts` cap | A `texts` step returns every non-empty inspectable text leaf in the keyed row/subtree in order, each capped by `max_length` (default 200, max 10000) with original `length`, per-text `truncated`, and aggregate `truncated`; credential/obscured fields stay absent |
| Machine stdout purity | `--json` progress lines and `Prepared driver CLI artifact` go to stderr; validation failures emit one `{status: "error", error: ...}` JSON document on stdout |
| Tooltip projection | A keyed control whose `Tooltip` is a child (for example `IconButton(tooltip: …)`) exposes that message in `snapshot` and `find`, and a descendant tooltip probe stops at its bound |
| Tooltip bound | A tooltip longer than 200 characters is cut and reported with `tooltip_truncated: true` instead of inflating the snapshot |
| Snapshot text bound | Human `snapshot`/`find` output prints at most 200 characters of one text field with `… (+N chars; --full-text for the full value)`; `--only-keys` uses the same projection, `--full-text` prints the whole value, and `--json` always keeps it whole |
| Scroll delta signs and directions | `--dy 300` moves a vertical scroller from offset 0 toward 300 (positive = larger offset) while `--dy -300` moves back; `--direction right`/`--dx 300` moves a horizontal list forward, `left`/negative moves back, and an option-free scroll stays one 300 px down step |
| Connector form driver keys | The add/edit connector form exposes `mcp_form_auth_type_dropdown`, one `mcp_form_auth_type_<name>` per auth type, `mcp_form_back_btn`, `mcp_form_cancel_btn`, `mcp_form_bearer_token_input`, `mcp_form_oauth_client_id_input`, and `mcp_form_oauth_client_secret_input`; a widget test reads them through the inspection projection |
| Credential field text | A bearer or OAuth client-secret field projects no text in `snapshot`/`find` even when revealed (`obscureText` off); its key and hint stay readable. A widget test covers both keys with a dummy value, including the inner `TextField` row |
| Connector tool viewport | The bounded tool viewport (`connectors_tools_list_<id>`) keeps its lazy list, so an offscreen toggle is reached by scrolling to `connectors_tool_toggle_<id><tool>`; a widget test scrolls to the last of 81 tools |
| Attach driver hook | `sanad-dev ui attach --path <tmp.png>` attaches an image through the composer's picker entry (`DraftAttachmentSource.picker`, `ready`), with tree-change verification and no OS input |
| Attach validation | Missing (`path_not_found`), directory or symlinked final component (`not_regular_file`), oversize (`too_large` + limit), and `attachments_unsupported` paths fail closed before any draft mutation; a regular file under a symlinked `$TMPDIR` parent is accepted |
| Attach composer lookup | Zero mounted `composer_add_attachment` keys returns `composer_not_mounted`; two or more return `composer_ambiguous` with no draft mutation |
| Attach limits and duplicates | Count/total rejections report `admitted: 0` with `too_many`/`total_too_large` and the limit; duplicate content reports `already_present: 1` without adding an attachment; same-machine non-images report `path_tokens: 1` |
| Attach release absence | The driver-only guard test asserts `lib/driver/attachment_driver_extension.dart` registers `ext.sanad_client.attach` and `driver_main.dart` calls `registerAttachExtension()`, while no non-driver `lib/` file or release `main.dart` imports the driver entry or modules |
| Attach launcher fidelity | `attach --path --home` keeps `--home` as the path value, launcher `--home` is stripped, and attach never activates the Client window |
| Attach verification | Default `attach` requires an observable tree change (`verification: tree`); `--no-verify` reports `verification: none` |
| Attach filename whitespace | A valid filename with leading/trailing spaces is accepted with its exact path un-trimmed; only an empty or whitespace-only path returns `invalid_path` |
| Attach post-send timeout | An attach RPC that times out after the request was sent reports `data.dispatched: "unknown"` with `rpc_sent: true` and a do-not-retry warning; `dispatched: false` appears only when no request was sent |
| Generic extension call | `ext --name ext.sanad_client.<name> --args <json>` runs on the isolate that advertises that extension and prints one `{status, extension, result}` document with its arguments flattened to strings |
| Debug key seam | `ext --name ext.sanad_client.press_key --args '{"key":"enter","meta":true}'` holds Cmd and presses Enter through the engine key path, reaching the composer's queue shortcut while a turn runs; one ASCII letter `a`-`z` or digit `0`-`9` is also accepted as `key` and types into the focused TextField at the caret, while meta/control/alt combinations skip typing and still reach shortcuts. An unknown key or modifier is rejected before dispatch, and the result reports only the dispatched key and modifiers, so the tester verifies the queued message in the UI |
| Extension allowlist | Any name outside `ext.sanad_client.` (`ext.flutter.reassemble`), a missing `--name`, and `--args` that is not a flat object of scalars are all refused before a connection is opened |
| Extension failure | A Client rejection is printed as `{status: error, extension, error}` with exit status `1`, and the failed extension is named |
| Extension focus | `ext` never activates the owning Client window, because it may be a read-only probe |
| Obscured target | A keyed target whose hit test does not include it reports `verified: false`, `verification: obscured`, the blocker's bounds and nearest key, and dispatches no pointer event |
| Obscured evidence bound | `blocker_probe_truncated` is set when the bounded element probe runs out before naming the blocker, so an unnamed blocker is never presented as no blocker |
| Unobscured target | A target whose hit test reaches its own render subtree taps normally and reports no `obscured` channel |

## Managed Runtime Coverage

| Scenario | Expected result |
| --- | --- |
| Current worktree has no live driver client | `sanad-dev ui` fails closed and explains the driver prerequisite |
| Current worktree has a live driver client | Its recorded VM endpoint is forwarded to the standalone CLI |
| Current worktree has multiple live driver Clients | Automatic selection fails closed; `auth-url` and other commands require the intended Client's explicit VM endpoint |
| Explicit VM endpoint is supplied | The caller endpoint is preserved, including equals-style options |
| Windows host | FVM child execution uses shell resolution for the platform wrapper |
| Help request with no runtime | Help remains available, and `sanad-dev ui -h` documents the launcher-only options (`--wall-timeout`, `--home`, `--activate`) together with the `verified`/`verification` contract |
| Transient missing Client | Discovery is retried once before the missing-Client failure is reported |
| Selected macOS window covered while two other Sanad windows are open | No window is activated for any command; the covered driver keeps drawing and answering (`hidden` lifecycle unchanged for the app), and only `--activate` may raise the selected app PID, never before snapshot, find, wait-for, screenshot, or hover; no system prompt or new Client instance |
| Selected macOS app missing or ambiguous, or activation refused or timed out | One stderr warning; the UI action still runs |
| Activation opt-in | `--activate` enables activation for UI-changing commands without changing the forwarded action; without it no activation command runs |
| Background driver start | `sanad-dev run --background --driver` gives the front back once to the application directly behind the Client at restore time, only after the Client took it (nothing is activated when that order cannot be read), and never shows an Accessibility or Automation prompt |
| Driver hot restart | `sanad-dev restart client` on a driver runtime does not raise the Client window |
| Missing Client package configuration | Fails closed with the setup recovery command instead of a compile error |

## Live Interaction Coverage

| Scenario | Expected result |
| --- | --- |
| Snapshot | Returns keyed/textual elements and the current worktree badge |
| Fresh macOS authentication | After UI-driven sign-out and sign-in, `auth-url` for the explicit macOS VM can be captured directly into a temporary shell variable, opened in the automation browser, unset, and followed by a Client snapshot proving Cloud reconnection |
| Completed or absent authentication | The same explicit VM returns a nonzero `auth-url` result after the in-memory challenge is cleared |
| Tooltip-wrapped action | Actionable child contains the inherited tooltip |
| Disabled keyed control | `ui snapshot` and `ui find` report `enabled: false` (JSON) or `(disabled)` (human) for a keyed control whose callback is absent, and `enabled: true` once it becomes actionable |
| Selected semantic action | Keyed output reports semantic label, button role, and selected state without duplicate wrapper rows |
| Obscured text field | Snapshot omits its current value |
| Missing `--within` scope | Fails; it never broadens to the complete tree |
| Exact keyed tap | Scrolls into view, taps the requested element, and returns coordinates |
| Invalid tap index | Fails with match count; it never clamps to another element |
| Keyed offset scroll | Targets the exact Scrollable, emits forward/reverse user intent, returns post-motion offset plus min/max extents, and activates the same pagination/follow rules as mouse or trackpad input. |
| Scroll until visible | Repeats bounded offset scrolling plus tree probes until the target is visible, or fails with `target offstage/not found; navigate first` inside the deadline |
| Driver starts before any automation command | Flutter Driver text emulation is disabled; clicking an editable field accepts normal physical-keyboard characters and system IME input. |
| Keyed automated text entry | `sanad-dev ui enter-text` focuses the exact field and updates its `EditableTextState` through the Sanad extension; follow-up inspection shows the new value without echoing it in the action result. |
| User message inspection | After one send, exact-key `find` returns one `user_message_body:<eventId>` element whose `text` contains the rendered message without clipboard access. |
| Assistant Markdown inspection | After response completion, exact-key `find` returns one `assistant_message_body:<eventId>` element whose `text` contains every displayed Markdown block once and omits footer metadata. |
| Message key disambiguation | Two mounted user or assistant messages remain independently addressable by event id; a lookup never resolves a generic kind-only key. |
| Automated entry followed by physical typing | The system text channel was never mocked, so physical typing remains functional after the automated command. |
| Older instrumented Client without the Sanad text extension | Fails closed with a bounded extension error; text entry never degrades to an unscoped legacy path. |
| Action during animation/streaming | Tree probes replace Flutter Driver frame synchronization, so a busy Client still answers inspection, waits, and verification inside the deadline. |
| Wait for presence/absence | Returns success only for the requested terminal condition |
| Inert widget tap | A `ui tap --key <inert_control>` exits `0` with `verified: false` and `verification: no_observable_change`; the same command with `--verify` exits nonzero with `tap dispatched; no observable change` and the same `verification: no_observable_change` |
| Sidebar row hover | `ui hover --key <row> --ms 800 --verify` lays the row's hover-only menu out while the pointer rests on the row and collapses it again once the command returns; the menu stays mounted inside `Visibility(maintainState: true)`, so the proof is its layout change (`verification: tree`) rather than its key appearing, and `--expect <key>` alone is not used as the evidence |
| Hover without a hover state | `ui hover --key <plain_text>` exits `0` with `verification: no_observable_change` and the message names `--verify`/`--expect`; with `--verify` the same command exits nonzero |
| Hover never takes focus | A hover leaves the foreground application unchanged, because the pointer events are synthesized inside the Client rather than through the operating system |
| Obscured field entry | `ui enter-text --key <password_field> --text <dummy>` verifies through a tree change when the Client updates the field's visible state, and otherwise fails with the tree-check explanation and no echoed value |
| Unsupported type wait | `ui wait-for --type CircularProgressIndicator --timeout 5` fails within seconds with `<type> is still rendered (proven by the rendered type census) … is not inspected` and `verification: type_census` |
| Persisting type absence | `ui wait-for --type CircularProgressIndicator --absent --timeout 10` runs the full deadline and then fails with `<type> is still rendered (proven by the rendered type census) after Nms; absence not observed`, `data.evidence: type_census`, and `data.still_rendered: true`; adding `--no-wait` returns the same failure in one probe |
| Screenshot | Produces a non-empty PNG outside tracked source artifacts |
| Batch JSON mode | Emits exactly one parseable JSON result and a nonzero status when any step fails; stdout stays JSON-only even for pre-flight validation errors |
| Same-connection response evidence | A send/wait/`message_bodies` batch captures the target conversation before closing its shared Driver connection, avoiding a follow-up navigation race |

## Platform Matrix

Desktop macOS is the required live PR gate because it addresses the accessibility gap. Windows and Linux require static/unit coverage plus a managed-runtime smoke test when runners are available. Android, iOS, and web are compatibility targets: verification requires the driver entry point and an explicitly reachable VM Service endpoint; no claim of arbitrary installed-app control is made.

## Residual Risk

Flutter Driver remains a development-only protocol and may vary across Flutter upgrades. Tests should pin selector behavior and VM connection semantics to the repository's FVM version. Production builds must not expose the driver service extensions.
