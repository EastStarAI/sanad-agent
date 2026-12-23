---
base_branch: main
merge_into: main
size: L
weight: 8
estimate_lines: 420
estimate_time: 150m
estimate_rationale: "L because it spans one Flutter screen family, two driver-CLI packages, the sanad-dev adapter, and a recorded recipe; weight 8 because the live proof of the recipe and the sign-in flow stays with the coordinator."
---

## Goal

Make the connector screens testable through `sanad-dev ui`, so a live tester can
add a connector with sign-in and edit it in one recorded command instead of
guessing coordinates. The card's own points are the scope; points that landed
with cards 316 and 74 are dropped rather than reimplemented.

## Locked Decisions and Scope

- **Keys before new machinery.** A key (or a semantics label) on the widget the
  projection already walks is enough for the auth-type list, its rows, the
  form's back/cancel actions, and the per-tool switches. No new command exists
  for a target a key can name.
- **Already on main, therefore dropped:** the obscured/covered tap refusal and
  the optional-step, `--var`, settling, controller-check batch work of card 316
  (`docs/plans/tasks/done/728-recorded-ui-recipes.md`), and the connector card
  test/edit keys plus OAuth fixes of card 74. The card's "outside the card" note
  points at 316 as well.
- **Human snapshots shorten text, JSON does not.** A normal `snapshot`/`find`
  prints at most `maxSnapshotTextLength` characters of one text field with an
  explicit suffix, and `--full-text` restores the whole value. `--only-keys`
  uses the same formatter, so it shortens too. Machine JSON keeps the full text:
  it is the consumer that can handle it.
- **Typing reports what it can prove.** A controller mismatch is no longer an
  immediate failure: the observable-tree window still runs, and the final
  message names both the controller mismatch and the missing tree evidence.
- **A screen read is invalidated by an agent restart.** A batch records the
  daemon pid of the active Home's endpoint record when a `snapshot` step runs;
  a later step is refused with the reason when that pid changed, and every
  effect re-reads the same checkpoint immediately before it dispatches. With no
  endpoint record (standalone driver) the guard is inert, never guessing.
- **Batch failure summary names the rejected step and the remainder.** The
  per-step progress lines stay one line per step.
- **After an auto-scroll, wait for the frame, not a duration.** The tap path
  awaits `WidgetsBinding.instance.endOfFrame`; the fixed 16 ms sleep is gone.
- **`press_key` is a batch action, not a new command.** The debug-only
  `ext.sanad_client.press_key` seam (already written on the unmerged 736 branch)
  is the single-press path; a batch step presses a key with held modifiers so a
  sub-second sequence runs in one process.
- **Credential text is never projected.** A bearer token or OAuth client
  secret stays out of a snapshot whether the field is obscured or the user
  revealed it: the reveal toggle changes what is displayed, not what the field
  holds. The credential field keeps its key and hint so it stays addressable.
- **The tool panel stays lazy.** Per-tool rows keep their keys, and a tester
  reaches an offscreen tool by scrolling the panel's keyed list rather than by
  making production build every row for a test.
- **Out of scope:** the live connector run itself. The coordinator runs the
  recorded recipe on a real runtime; this task proves it with unit, widget, and
  package tests only.

## Gates

### G0 - Contracts and scope triage
- [x] Read `AGENTS.md`, `client/AGENTS.md`, `scripts/flutter_driver_cli/AGENTS.md`,
      `scripts/sanad_dev/AGENTS.md`, `docs/technical/flutter_vm_driver_cli.md`, and the
      tester skill reference.
- [x] Map every card and comment point to "already on main (dropped)" or "remaining", and
      record the list in this file.

### G1 - Connector screen keys
- [x] Tests first: a widget test reads the add/edit form through the inspection projection and
      finds the auth-type control, its rows, the back action, and the cancel action by key.
- [x] Key the auth-type `DropdownButtonFormField` and every `DropdownMenuItem` it shows.
- [x] Key the form's back `IconButton` and the bottom bar's cancel `TextButton`.
- [x] Per-tool switches stay keyed and the panel keeps its lazy list; a widget test
      scrolls the bounded tool viewport (81 tools) to the last toggle by key.

### G2 - Snapshot text shortening
- [x] Tests first: a long text field prints shortened in `snapshot` and in `snapshot --only-keys`,
      `--full-text` prints it whole, and `--json` keeps it whole.
- [x] Add `--full-text` to `snapshot` and `find`; route the human formatter through one bounded
      text projection with an explicit truncation suffix.

### G3 - Truthful typing result
- [x] Tests first: a controller mismatch with an observable text change succeeds as `text`;
      a mismatch with no tree change fails and names both the controller and the tree.
- [x] Fall through to the observable window on `controller_matched: false` instead of failing
      immediately; keep the failure message truthful.

### G4 - Stale screen after agent restart, and batch failure summary
- [x] Tests first: a batch with `snapshot`, then a changed endpoint-record pid, refuses the next
      step with the pid reason; an unchanged pid runs it. A failing middle step prints one
      summary line naming that step and the unexecuted remainder.
- [x] Pass the active Home's endpoint record to the driver child; checkpoint the daemon pid on a
      snapshot step and refuse a later step when it changed. _(Re-opened by review 330: the check
      ran only at step entry, so a restart during an effect's preflight still dispatched. Re-closed
      in round 2: every effect re-reads the checkpoint immediately before dispatch.)_
- [x] Extend the human batch summary with the rejected step and the count not executed.

### G5 - Tap after scroll waits for the frame
- [x] Tests first: after `ensureTapTargetVisible` scrolls an offscreen row, its laid-out rect is
      fresh only after the frame settles.
- [x] Replace the fixed 16 ms delay with `WidgetsBinding.instance.endOfFrame` on the tap path.

### G6 - `press_key` batch action
- [x] Tests first: a batch step with `modifiers` serializes and forwards them; the key seam
      dispatches meta+enter to a shortcut and rejects an unknown key or modifier.
- [x] Port `client/lib/driver/key_press_extension.dart` from the unmerged branch and register it
      in the driver entry only.
- [x] Add the `press_key` batch action and `modifiers` field; document it in the batch help.

### G7 - Recorded connector recipe
- [x] Add a recipe that adds a connector with sign-in and edits it, using only keys that exist,
      with variables for the connector and account fields. The path is the add form with
      sign-in, the saved entry, then edit: `connectors_connect_<id>` exists only for catalog
      entries, so a custom connector's second sign-in leg is not part of it. The recipe
      description records that every secret is a dummy value of a local scripted server,
      never a real one.
- [x] The recipe guard test passes for the new file. _(Review 330 re-opened the secret path:
      `--var` values are argv-visible. Re-closed by documenting in the recipe and the driver page
      that its values are dummy values of a local scripted server, never a real secret.)_

### G8 - Documentation
- [x] `docs/technical/flutter_vm_driver_cli.md`: `--full-text`, `press_key` batch action, stale
      screen refusal, and the batch summary line.
- [x] `docs/qa_maintenance/flutter_vm_driver_cli_qa.md`: one row per new verified behavior.
- [x] `docs/qa_maintenance/context_compaction_qa.md`: add the two live-run notes only if this
      file already carries the live matrix (it does not on main, so they belong in the report).
- [x] `scripts/flutter_driver_cli/AGENTS.md`, `scripts/sanad_dev/AGENTS.md`, and the tester skill
      reference only where a command or law changed.

### G9 - Verification and delivery
- [x] Focused tests with durations for every changed package.
- [x] Analyzers of the changed packages.
- [x] Guards of the changed packages, then `ruby scripts/ci/check_plan_numbers.rb` and
      `ruby scripts/ci/check_done_gates.rb main` with `LC_ALL=en_US.UTF-8`.
- [x] Merge local `main`, commit locally, and write the report.

## Round 2 Repairs (review 330)

- [x] Recipe: dropped the catalog-only `connectors_connect_<id>` /
      `connectors_authorizing_<id>` leg and stated in its description that every
      secret is a dummy value of a local scripted server. The recipe scrolls the
      keyed inspection list to Test in compact layouts and leaves the edit
      form's existing risk acknowledgement checked; a widget test replays the
      edit steps and checks the saved description.
- [x] Tool panel: restored the lazy `ListView.builder` as on `main`, kept the row
      keys, and made the long-list test scroll to the offscreen toggle through
      `connectors_tools_list_<id>`.
- [x] Credential fields: `mcp_form_bearer_token_input` keyed; bearer and OAuth
      client-secret text is never projected, revealed or not, with one
      dummy-value widget test covering both keys and the inner `TextField` row.
- [x] (Re-opened by review 330's third blocking finding, re-closed) Dispatch-time revalidation:
      one shared refusal re-reads the daemon-pid checkpoint immediately before every effect
      (`tap`, `enter_text`, `press_key`, targeted `scroll`) dispatches; a red-first batch test
      restarts the agent during a tap's preflight and gets the refusal plus the summary naming
      the rejected step and the unexecuted remainder.
- Follow-up (deferred, not done): a two-focus/modal `press_key` test that
  proves where a consequential key was delivered.

## Acceptance Criteria

- [x] A tester can read the auth-type list and its rows, the back action, the cancel action, and
      reach every per-tool switch by scrolling the panel's keyed list from a snapshot without
      coordinates.
- [x] A 208k-character message body prints shortened in a normal snapshot and in
      `--only-keys`, and `--full-text` still reaches the whole text.
- [x] A typed field that did receive its text is not reported as having no effect when the tree
      can prove the change.
- [x] A batch step that follows a snapshot is refused, naming the reason, once the agent
      restarted; the batch summary names that step and what never ran.
- [x] A tap after an auto-scroll is dispatched against the laid-out frame.
- [x] One batch step presses meta+enter through the real key path.
- [x] The connector recipe adds a connector with sign-in and edits it; its live proof run is
      the coordinator's step in the next live test.

## Definition of Done

- Analyzer, focused tests, and package guards are green with bounded output.
- Owning documentation is updated; no new policy rule is added to the tester skill.
- The branch is committed locally only: no push and no runtime start or stop from this task.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 105.0 | 22.4 | provider limit or slowness, resources or environment, rework round, unclassified | 3 attempts; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 7.9m; resources or environment 0.3m; rework round 9m; unclassified 5.3m |
| reviewer r1 [review-330-ui-keys] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 6.0 | 0.0 | - | route terminal-only |
| reviewer r1 [review-330-ui-keys-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 6.6 | 0.4 | provider limit or slowness, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; unclassified 0.2m |

Estimate vs actual: time 150m vs 134.7m wall; lines 420 vs 2742; weight 8 vs -; review rounds 2
