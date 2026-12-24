---
title: "829: Local file read - the desktop app reads workspace files straight from disk (card 493)"
status: completed
current_gate: done
remaining_estimate: none
priority: "normal"
parent_plan: "../308-right-panel.md"
base_branch: main
merge_into: main
size: M
weight: 5
estimate_time: "90m"
estimate_lines: 700
estimate_rationale: "M by one Client source seam with two paths, one conditional-import reader, a Client mirror of the Agent's secret/key rule with a parity guard, viewer image rendering, focused tests and docs; weight 5 by the filesystem security boundary and the cross-platform path checks."
---

# 829 - Local file read

## Goal

The desktop Client reads a workspace file straight from the disk when the
selected Agent runs on this machine and the workspace root exists here, so
images appear and large text is not split by the connection; every other
surface and every failure stays on today's Agent path.

## Locked decisions and scope

- **One source, two ways.** `WorkspaceFileSource` stays the one seam for the
  Files tab and viewer; its implementation (`WorkspaceFileContentSource`) keeps
  the tree on the Agent and reads file content either from the disk (direct) or
  through `ConversationCacheRepository` (today's way).
- **Direct conditions.** All must hold: desktop platform (`AppPlatform` is not
  web or mobile), the selected/session Agent passes the existing
  `isSameMachineAgent` (moved once to
  `features/devices/domain/same_machine_agent.dart`), and the workspace root
  path reported by the Agent exists as a directory on this disk.
- **Images.** Formats Flutter decodes itself (`png`, `jpg`, `jpeg`, `gif`,
  `webp`, `bmp`) up to 5 MB render from local bytes; a larger image shows the
  existing localized too-large message; no other format or new package.
- **Containment.** Every direct read resolves the workspace root and the
  target with real paths, walks every component without following links,
  refuses absolute/rooted/drive/UNC or `..` names, refuses any symbolic link
  (file or directory component) and the workspace `.sanad`/local Sanad home,
  and rechecks path and stat around the handle read so the check and the read
  concern the same file on macOS, Windows and Linux.
- **Sensitive files stay on the Agent path.** Credential/key files and project
  `.env` files (which the Agent refuses or redacts) and text carrying a
  private-key marker never use the direct read. The Agent cannot be changed, so
  the rule cannot move to `shared/`; the Client mirrors it in one module and a
  Client guard test parses the Agent's own source and fails on any difference,
  so the copy cannot drift silently. The mirrored rule is a conservative
  classification only (never a redactor): a direct read that matches it is
  discarded and the Agent reply is used.
- **Fallback.** Any direct failure (missing, unreadable, refused containment,
  revision mismatch, exception) returns null and the source calls today's
  repository path without surfacing an error.
- **Text policy.** Direct text pages keep the Agent reader's limits: 10 MiB
  read ceiling (larger is `tooLarge`), strict UTF-8/control-byte binary
  detection, the same revision token and `expectedRevision` refusal, the same
  logical-line splitting, 2000-line/2000-column/50000-character page rules and
  clip marker, and the viewer's existing display cap and changed-since states.
- **No other surface changes.** Phone, web, remote Agent, the tree, the Agent,
  the cloud server and the protocol stay exactly as today; client file access
  is behind a conditional import so `dart:io` never reaches the web build.
- **Out of scope:** editing, watching, a new protocol/command, Agent changes,
  live runtime or app runs.

## Gates

### G0 - Discovery and red tests

- [x] Read `client/AGENTS.md`, Plan 308, `WorkspaceFileContentReader`,
  `WorkspaceFileContentPolicy`, `ProjectEnvRedactor`, `FileViewerTab`,
  `WorkspaceFileSource` and `isSameMachineAgent`.
- [x] Write failing tests first for direct conditions (1), containment (3),
  sensitive files (4), fallback and text policy (5), plus image rendering (2)
  and the rule parity/web-boundary guards.

### G1 - Direct source and shared same-machine check

- [x] Move `isSameMachineAgent` to a shared domain helper and point the
  composer and its test at the one definition.
- [x] Add `WorkspaceFileContentSource` with the direct path and today's
  repository fallback, passing the Agent-reported workspace root from the
  session into `FileViewerStore` and the viewer.
- [x] Add the conditional-import local reader (stub for web) with normalized
  relative path checks, canonical root/target containment, no-link walk,
  protected paths, admitted read, and path/stat recheck.

### G2 - Images and viewer states

- [x] Add the `image` content state/bytes and the viewer image pane up to
  5 MB, the localized too-large message for larger images, and the binary
  fallback for undecodable bytes.

### G3 - Sensitive rule and text policy

- [x] Mirror the Agent's credential/key/project-env rule and private-key
  marker in one Client module, skip those files and matching text for direct
  reads, and enforce parity with the Agent source in a guard test.
- [x] Mirror text limits, binary detection, revision and paging so the viewer's
  size/binary/changed-since behavior is unchanged.

### G4 - Verification, docs and archive

- [x] Focused tests with durations, `fvm flutter analyze`, client guards,
  plan checks.
- [x] Update `client/AGENTS.md`, Plan 308, `docs/llms.txt`, and archive this
  file to `docs/plans/tasks/done/`.
- [x] Local commit only; report the safe-alternative rationale and the live
  steps only a real run can prove.

## Acceptance criteria

- [x] Given a desktop Client, a same-machine Agent and an existing workspace
  root, when a text file is read, then its page comes from disk with no
  connection read, and the tree still comes from the Agent.
- [x] Given web, phone, a remote Agent or a missing workspace root, when a
  file is read, then today's repository read is used unchanged.
- [x] Given a locally readable image of a Flutter-native format up to 5 MB,
  then the viewer shows it; a larger image shows a clear localized message.
- [x] Given `..`, absolute, drive, UNC, symlinked file/directory or `.sanad`
  paths inside/leaving the workspace, then no local content is returned and
  the Agent path decides.
- [x] Given a credential file, `.env` file or private-key text, then the
  Agent path hides the values as today; the Client rule equals the Agent rule.
- [x] Given any direct failure or revision mismatch, then the Agent path is
  used with no user-visible error; text limits, binary detection and
  changed-since behavior match today.
- [x] `dart:io` never reaches the web build; no Agent/server/protocol change.

## Definition of Done

- [x] Red-first evidence for 1, 3, 4 and 5, then green focused tests with
  durations; `fvm flutter analyze` clean; `client/test/guards` green.
- [x] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and
  `ruby scripts/ci/check_done_gates.rb main` pass.
- [x] Documentation updated in the owning contracts; task archived in `done/`.
- [x] Local commit only; no push, PR, tracker, runtime, environment or Home.

## Verification

- Red tests: `client/test/unit/right_panel/workspace_file_content_source_test.dart`
  was written first and failed to compile before the direct reader and
  `WorkspaceFileContentSource` existed, covering direct conditions (1),
  containment (3), sensitive fallback (4), fallback and text policy (5).
- Focused tests: unit source test + `file_viewer_tab_test.dart`,
  `files_tab_test.dart`, `files_tab_review_test.dart`,
  `right_panel_sheet_test.dart`, `file_tool_open_panel_test.dart` — 97 tests
  passed, duration 16.428s (runner wall 659.7s, queue wait 641.0s, log
  `1798101594462-20071-48a33.log`); `composer_input_router_test.dart` passed
  (20 tests in its batch with the guard); guards: parity guard 4 tests (3.965s),
  web-boundary guard 3 tests (8.364s).
- Analyzer: `fvm flutter analyze` — No issues found (5.5s).
- Guards and plan checks: full `client/test/guards` — 39 tests passed,
  duration 21.456s (queue wait 55.1s, log `1798102317096-35856-4638.log`),
  including the secret-rule parity guard and the web-boundary guard;
  `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and
  `ruby scripts/ci/check_done_gates.rb main` passed from the repository root.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 87.8 | 0.0 | - | route terminal-only |
| reviewer r1 [review-829-local-file-read] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.6 | 25.0 | provider limit or slowness | route terminal-only |
| reviewer r2 [review-829-local-file-read] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 6.7 | 0.1 | rework round | route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol to 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash; route terminal-only |

Estimate vs actual: time 90m vs 123.6m wall; lines 700 vs 1590; weight 5 vs -; review rounds 2
