---
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 60
estimate_time: 2h
estimate_rationale: "Part 2 is one fixture ignore rule; part 1 needs at least 3157 moved lines, so the brief's 400-line escape clause defers it."
---

# Red Developer-Tool Tests (card 205)

## Goal

Make the two red `scripts/sanad_dev` test files green on `main`, so the landing
queue can run the whole tool suite: the runtime-fingerprint fixture failure and
the size guard's ten ratchet violations.

## Locked decisions and scope

- Fix each failure where its cause lives (test fixture or production), never by
  raising a recorded size.
- Owner decision (card 209, 12-22): split all ten over-limit files and keep the
  700-line limit; the split follows the separation of responsibilities. The
  400-line stop of the first brief no longer applies; option A is approved.
- Part 3 (lane runs the whole suite) is delivered only when the whole package
  suite is green.

## Gates

### G0 - Discovery

- [x] Both red files reproduced on the branch (`test/cli/sanad_dev_runtime_fingerprint_test.dart`, `test/cli/sanad_dev_size_guard_test.dart`).
- [x] Part 1 offenders enumerated: five `lib/` and five test files over 700 lines, minimum 3157 moved lines (see table).

### G1 - Part 2: runtime fingerprint fixture

- [x] `test/cli/sanad_dev_runtime_fingerprint_test.dart` is green (4/4, 5.5 s): the fixture checkout now ignores `agent/native/.stt-prepare.log` like the repository does, so `git add --all` no longer commits it and `git checkout` no longer refuses to overwrite it.

### G2 - Size guard: one gate per file

Sizes are lines today; the limit is 700 (250 for `cli.dart`). Each split leaves
room below the limit and keeps test names and assertions unchanged.

- [x] G2.1 `lib/src/developer/developer_test_shard_scratch.dart` (706): the shard-scratch input inventory (scanned node model, Git tracked inventory, recursive scan, included-byte accounting) leaves to `developer_test_shard_scratch_inventory.dart`.
- [x] G2.2 `lib/src/developer/developer_test_admission.dart` (722): machine capacity sampling (memory source, capacity model, platform parsers, macOS available-memory computation, capacity reader) leaves to `developer_test_admission_capacity.dart`.
- [x] G2.3 `lib/src/developer/developer_test_queue_graph.dart` (932): code-only path classification (path predicate and pinned extension sets) leaves to `developer_test_queue_graph_paths.dart`; output-tree inspection (tree model, inspector, root-marker check) leaves to `developer_test_queue_graph_output_tree.dart`.
- [x] G2.4 `lib/src/developer/developer_test_queue_lane_runners.dart` (913): the sharded package lane (dependency resolution, workspace preparation, shard plans, scratch inputs, shard listing/execution and the isolated pass) leaves to `developer_test_queue_sharded_lane.dart`.
- [x] G2.5 `lib/src/developer/developer_test_admission_ledger.dart` (1073): the durable ledger document model (root, reservation entry, pending request, document codec) leaves to `developer_test_admission_ledger_document.dart`; process evidence probes (process state, marker-file probe, escaped-work probe) leave to `developer_test_admission_process_evidence.dart`.
- [x] G2.6 `test/developer/sanad_dev_test_queue_performance_test.dart` (1485): each lane behaviour owns its fixture, so no fixture stays shared. The file keeps admission, supervisor and pressure (423); agent lane shards move to `test/developer/sanad_dev_test_agent_lane_shards_test.dart` (320); client lane shards to `test/developer/sanad_dev_test_client_lane_shards_test.dart` (259); sanad-dev lane selection to `test/developer/sanad_dev_test_sanad_dev_lane_selection_test.dart` (306); file-shard executor and plans to `test/developer/sanad_dev_test_shard_executor_test.dart` (229). 24 test names before and after.
- [x] G2.7 `test/developer/sanad_dev_test_runner_test.dart` (1308): argument and state groups stay (257); queue probes leave to `test/developer/sanad_dev_test_runner_queue_probes_test.dart` (566); holder probes to `test/developer/sanad_dev_test_runner_holder_probes_test.dart` (579). Private helpers stay with their users; 27 test names unchanged.
- [x] G2.8 `test/developer/sanad_dev_test_queue_graph_test.dart` (1251): the `rebuildTestQueueGraph` group leaves to `test/developer/sanad_dev_test_queue_graph_rebuild_test.dart`; the post-advance hook group leaves to `test/developer/sanad_dev_test_queue_graph_post_advance_test.dart`.
- [x] G2.9 `test/developer/sanad_dev_test_queue_lanes_test.dart` (901): the "admission decision" group leaves to `test/developer/sanad_dev_test_admission_decision_test.dart`.
- [x] G2.10 `test/developer/sanad_dev_test_admission_ledger_test.dart` (866): shared ledger test helpers leave to `test/support/test_admission_ledger_fixtures.dart`; the fit, order and grant tests leave to `test/developer/sanad_dev_test_admission_ledger_fit_test.dart`.

Each gate closes when its file and every new owner are under the limit and the
owning test files are green.

- [x] `test/cli/sanad_dev_size_guard_test.dart` is green (5/5): every production and test file is under 700 lines.

### G3 - Part 3: lane runs the whole tool suite

- [x] The `sanad-dev` lane runs the whole `scripts/sanad_dev` test suite through the sharded path, the shorter selection is deleted, and `docs/qa_maintenance/local_test_queue_qa.md` is updated.
- [x] The lane selection probes fail with the old selection and pass with the whole suite: an added test is discovered, an unchanged non-declared test runs, a deleted entry is skipped, and an empty declared list still runs the isolated file separately at concurrency 1. Measured lane duration before: 137 s (74 files, card 200); after: 103.2 s non-isolated + 6.4 s isolated (85 files).

### G4 - Delivery

- [x] `fvm dart analyze` clean in `scripts/sanad_dev/`.
- [x] Latest local `main` merged (`15ab09f4`), tests rerun, task moved to `docs/plans/tasks/done/` with its `docs/llms.txt` line, branch pushed to `gitlab`.

## Acceptance Criteria

- [x] Every test file of `scripts/sanad_dev` is green on the branch (85 files: 872 passed, 16 skipped, plus 5 isolated passed).
- [x] The lane selection test proves that the whole suite runs, red first.
- [x] Measured lane duration before and after.

## Definition of Done

- [x] Analyzer clean; touched suite green; pre-existing guard failures recorded rather than hidden.
- [x] No secrets, no absolute paths in tracked files, no attribution lines, no tracker writes.
- [x] `REPORT.md` records cause, change, tests with durations, what is not proven, and the loaded skills.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 42.8 | 11.1 | rework round, unclassified | 2 attempts; route terminal-only; rework round 10.4m; unclassified 0.8m |
| reviewer r1 [review-205-red-tool-tests] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 0.1 | 4.5 | provider limit or slowness | route terminal-only |
| reviewer r2 [review-205-red-tool-tests] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 10.1 | 1.7 | rework round | route terminal-only |

Estimate vs actual: time 120m vs 70.7m wall; lines 60 vs 10903; weight 5 vs -; review rounds 2
