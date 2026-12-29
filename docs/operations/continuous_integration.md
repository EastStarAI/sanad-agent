---
title: "Public CI Pipeline and Up-to-date Merges"
description: "Job layout, cross-component path classification, test sharding, toolchain caching, required-check aggregate, slow-test evidence, and the protected up-to-date merge runbook for Public CI."
---

# Public CI Pipeline and Up-to-date Merges

Public CI (`.github/workflows/ci.yml`) is the only producer of the required
branch-protection check `All required checks pass`. This page owns its job
layout, the reasons behind the shard and cache design, and the merge runbook the
repository owner and merge agent follow.

## Pipeline Model

Classification (`classify`) reads the changed paths and enables only the lanes
that the change touches. It publishes **one output per lane**, not one per
component, because a component and a lane are not the same set: the client
component feeds four lanes and the post-merge complement run has to be able to
skip exactly the lanes a proof run already proved.

### Light pull-request check and full matrix

Pull requests run a **light check**: `classify` looks at
`base...head`, enables only the lanes for the packages the change touches, and
the OS matrix jobs (`CLI automation`, `Native dictation`, `sanad-dev bootstrap`)
select only `ubuntu-24.04` unless the full matrix is requested. Jobs declare an
explicit short `timeout-minutes`; a docs-only change matches only the docs lane,
so analyzer and test lanes are skipped. Pull-request concurrency keeps
`cancel-in-progress: true`.

The **full matrix** — every OS runner in those three jobs plus every validation
lane, and `macos-full-suite.yml` — runs only for:

| Trigger | How it is recognised |
| --- | --- |
| `workflow_dispatch` | Every lane and `full=true` |
| Daily schedule on `main` | `schedule` at `0 3 * * *`; every lane and `full=true`; the `macos-full-suite` reusable job runs the complete macOS suite on the scheduled commit inside `All required checks pass` |
| Push to `main` touching a platform path | `platform_changed=true` in `classify`; forces every lane and `full=true` |
| Pull request with the opt-in label `ci-full` | Label read at run time through `GET /pulls/{number}` `.labels` by the shared `scripts/ci/pr_label_check.sh`; an API or response error fails the run instead of assuming no label; forces every lane and `full=true` |

Pushing a release tag starts `release.yml`, not Public CI. The release reuses a
complete same-commit `macOS full suite` proof when one already exists; otherwise
it runs the suite itself on the tagged commit before `validate`.

The platform paths are defined once in
[`scripts/ci/platform_paths.txt`](../../scripts/ci/platform_paths.txt) for
`classify`; because GitHub trigger filters cannot read a repository file,
`.github/workflows/macos-full-suite.yml` mirrors the same groups in its
`on.push.paths`. They are the native platform folders under `client/` and
`agent/` (`client/android`, `client/ios`, `client/linux`, `client/macos`,
`client/web`, `client/windows`, `client/release`, `client/third_party`,
`agent/native`, `agent/windows`, `agent/macos`, `agent/linux`), release build
inputs (`client/config/prod.json`, `.github/release/`,
`agent/tool/pubspec_overrides*.yaml`, `agent/tool/release_*.dart`,
`scripts/ci/list_test_shard.sh`, `scripts/ci/dart_sdk_version.txt`),
dependency manifests and lockfiles (`pubspec.yaml`, `pubspec.lock` at any
depth), build/signing configuration (`release/`, `scripts/release/`,
`.github/workflows/`, `.github/actions/`, the Windows and native STT build
tools), and the install and upgrade scripts (`scripts/install.sh`,
`scripts/install.ps1`, `scripts/sanad-dev`, `scripts/sanad-dev.ps1`). A
platform-path push to `main` therefore runs the full matrix; an ordinary
`agent/lib/` or `docs/` push classifies like a pull request and stays light.

### Native client compile lanes

Three compile-only lanes turn a native Client change into a compiler result
instead of a review opinion: `client-ios-compile` (`macos-26`, `fvm flutter
build ios --simulator --debug`), `client-macos-compile` (`macos-26`, `fvm
flutter build macos --debug`), and `client-android-compile` (`ubuntu-24.04`,
`fvm flutter build apk --debug`). Each runs when `classify` saw a path under
that platform's Client tree (`client/<platform>/` or
`client/third_party/*/<platform>/`) or a change to `client/pubspec.yaml` or
`client/pubspec.lock`; a full-matrix run selects all three. The Windows and
Linux native trees have no compile lane yet. They compile only: no signing
identity, secret, or private file is
needed (the Android build applies Google Services only when the untracked
`google-services.json` exists), and they start no app, so they also run in a
fork pull request. The D30 envelope sequences them so at most one extra macOS
runner runs at a time, and `All required checks pass` includes their results.

A classification failure, a changed path that matches no class at all, or a
changed path that matches one of the always-run triggers in
[`scripts/ci/lane_inputs.txt`](../../scripts/ci/lane_inputs.txt) still enables
every lane, so a broken classifier can never silently skip validation. On a
`push` to `main` that also fails closed to the full matrix (`full=true`). A
`push` to `main` classifies its pushed diff and then reduces the selected lanes
to the complement described in the next section, which is the only reduction a
`push` ever applies — except a full-matrix push (platform path or classifier
fallback), which runs every lane and never reuses a light pull-request proof. A
`merge_group` run is classified by changed paths like a pull request; the
trigger stays dormant as the queue rollback path.

The opt-in label name is `ci-full`; it is read at run time from
`GET /pulls/{number}` `.labels` by `scripts/ci/pr_label_check.sh`, shared by
Public CI and the macOS full suite (never from the event payload, and Public CI
does not declare a label-event trigger, which governance forbids). A missing
label is a normal no-opt-in answer; an API or response error is printed as a
runner error and fails the run instead of silently treating the label as
absent. Apply the label and re-run the workflow, or push the next commit, to
select the full matrix. The repository label itself is created once by the owner
because `.github/labels.yml` groups are validated as exact sets.

Every lane is an independent job. The client and agent test lanes are matrices
with one job per shard, so the critical path is the setup cost plus the
slowest single shard instead of the whole suite.

| Lane | Job names | Runs when |
| --- | --- | --- |
| History | `Verify branch history` | always |
| Client analysis | `Analyze client` | `client_analyze` |
| Client tests | `Test client (1/4)`, `Test client (2/4)`, `Test client (3/4)`, `Test client (4/4)` | `client_tests` |
| Client Web guard | `Web startup composition` | `client_web` |
| Native iOS compile | `Compile client for iOS` | `client_ios` |
| Native macOS compile | `Compile client for macOS` | `client_macos` |
| Native Android compile | `Compile client for Android` | `client_android` |
| Agent checks | `Agent contract checks and analyze` | `agent_checks` |
| Agent tests | `Test agent (1/4)`, `Test agent (2/4)`, `Test agent (3/4)`, `Test agent (4/4)` | `agent_tests` |
| Agent E2E | `Agent end-to-end (1/2)`, `Agent end-to-end (2/2)` | `agent_e2e` |
| Supervisor skill tests | `Supervisor skill tests` | `supervisor_skill` |
| CLI automation | `CLI automation (ubuntu-24.04)`, `CLI automation (ubuntu-24.04-arm)`, `CLI automation (macos-26)`, `CLI automation (windows-2025)` | `cli_automation`; light runs only `ubuntu-24.04`, full runs all four |
| Native dictation | `Native dictation (ubuntu-24.04)`, `Native dictation (ubuntu-24.04-arm)`, `Native dictation (macos-26)`, `Native dictation (macos-15-intel)`, `Native dictation (windows-2025)` | `native_stt`; light runs only `ubuntu-24.04`, full runs all five |
| `sanad-dev` bootstrap | `sanad-dev bootstrap (<os>)` | `sanad_dev`; light runs only `ubuntu-24.04`, full runs all three |
| Docs and governance | `Validate docs and governance` | `docs_governance` |
| Release and security | `Validate release and security boundaries` | `release_security` |
| Protected review | `Verify protected review labels` | always |
| Aggregate | `All required checks pass` | always |

Each lane output is its component's classification, except `native_stt`,
`sanad_dev`, and `agent_e2e`, which are decided by their declared input sets
(see [Lane Input Sets](#lane-input-sets)), and `release_security`, which is
never reduced by the post-merge complement run because its credential scan
covers the pushed range.


`All required checks pass` depends on every lane and on every shard of a
matrix, and it fails unless each dependency succeeded or was skipped by
classification. It reads the classifier's per-lane outputs alongside the results:
a lane the classifier marked `true` must end `success`, so a required lane that
ends `skipped` (or a missing output) fails the aggregate instead of passing. A new
lane that is not added to its `needs`, its result list, and the matching `REQUIRED`
position is a coverage hole, so all three edits belong to the same change.

### Workflow fork-safety lint

A `schedule:` trigger fires in every fork, where the repository-bound release
verification cannot succeed and the timer fails forever. Every job of a workflow
that declares a schedule must therefore carry
`github.repository == 'EastStarAI/sanad-agent'` in its own `if:`. The `Validate
release and security boundaries` lane runs
`scripts/ci/check_workflow_fork_guards.rb`, which parses each workflow document
instead of grepping it: a guard written in a comment, or on a job the timer does
not start, does not protect a fork, and a flow-style `on: {schedule: ...}` is
still a schedule. `scripts/ci/test_workflow_fork_guards.sh` proves each of those
rejections, so a new timer cannot merge and then fail in every fork.

Public CI is the only workflow with a schedule (`0 3 * * *`, daily on `main`).
Every job's `if:` carries the guard in the form
`github.event_name != 'schedule' || github.repository == 'EastStarAI/sanad-agent'`,
so a fork skips the timer while normal pull-request runs still work there; the
`macOS full suite on schedule` reusable job is canonical-repository only. No
schedule anywhere in `.github/workflows/` may run faster than hourly.
`release-surface-verifier.yml` has no timer: it runs on `workflow_run` after
`Prepare stable release` and on `workflow_dispatch`.

### Active plan-number guard

Active task plans under `docs/plans/tasks/` share one numbering namespace, so
the `Validate docs and governance` lane runs
`scripts/ci/check_plan_numbers.rb` to reject two active top-level `*.md` plans
claiming the same bare number. Only a `<digits>-` prefix counts: letter-suffixed
siblings such as `54a-` and `460b-` are distinct plans, non-numeric names carry
no number, and the `done/` archive keeps historical numbers as recorded and is
not scanned. Each conflicting file gets a runner annotation naming every file
in its duplicate group. `scripts/ci/test_plan_numbers.sh` proves the duplicate
failure, the letter-suffix and non-numeric passes, the real tree, and the
archive exemption, so a renumbering cannot reintroduce a collision.

### Archived plan gate guard

A task file is finished when its gates are closed, so the `done/` archive may
not gain an unfinished plan. The `Validate docs and governance` lane runs
`scripts/ci/check_done_gates.rb`, which selects only the files this branch
added or moved into `docs/plans/tasks/done/` (`git diff --diff-filter=AR`
against the merge base with `main`) and rejects any remaining `- [ ]` gate with
one runner annotation per open line naming the file. Older done files are
recorded history: modifying or renaming one inside the archive is not a
failure, and a `- [ ]` inside a fenced code block is an example, not a gate.
The base ref reuses the existing
sources: `BASE_SHA` from the pull-request or merge-group payload in CI (the
job checks out full history like `classify` and `history`), and local `main`
(fallback `origin/main`) in the queue candidate and on a developer machine.
`scripts/ci/test_done_gates.sh` walks one fixture branch through the failure,
the ticked and moved-back passes, the old-file exemption, the fenced example,
and a newly added file, so the guard cannot silently stop selecting the moved
file.

### Supervisor Skill Tests

`.agents/skills/delegate-task-supervisor/` is Node code, so no Dart lane can
execute it. `Supervisor skill tests` runs
`node --test test/*_test.mjs` in that directory on the runner's preinstalled
Node, and it is classified by the same `agent` output as the Agent lanes
(`.agents/skills/*` is an `agent` path). It exists because the alternative was
what actually happened: every supervisor fix was verified by hand once, so a
regression could not fail a pull request, and a live run could execute
code that was already several fixes behind.

`test/incident_regression_test.mjs` holds one named scenario per past supervisor
incident — outage alerting, daemon-restart follow survival, an expired restart
window, `follow_lost` actionability, gone-vs-unreachable classification, the
scheduled-retry stall rule, the `continue --new-session` pin, the stale-code
guard, and the lingering watcher — so a change that reintroduces one of them
fails here instead of in a coordinator round. The rest of `test/` is the
mechanism suite; both run in the same command.

Those files run concurrently, so a teardown may only sweep the fixture families
its own file creates (`sweepOrphanedFixtures({ prefixes })`): a broad prefix can
signal a live fixture that another running file still owns. A scenario that reads
a multi-write composition also awaits the exact record it asserts rather than the
transition before it, so a preempted worker cannot be mistaken for a wrong cause.

`CLI automation (ubuntu-24.04-arm)` runs the Agent AOT smoke on GitHub's arm64
runner, so a native arm64 executable is proved at pull-request time on the same
runner family the release matrix uses for the official Linux arm64 Agent
artifact. The pinned Flutter SDK publishes no Linux arm64 archive, so that lane
installs the standalone Dart SDK through `.github/actions/setup-dart` at the
version declared by `scripts/ci/dart_sdk_version.txt`; every other lane keeps the
FVM-managed Flutter SDK, `DART` selects the executable per lane, and
`agent/test/guards/dart_sdk_pin_test.dart` fails on the ordinary lanes when the
pin and the Flutter-bundled Dart version diverge.

`Native dictation (ubuntu-24.04-arm)` builds, verifies, loads, and stages the
whisper runtime on arm64 Linux for the same reason: the release matrix publishes
`linux-arm64` from that runner, so the slice is proven here rather than trusted
from an x64 host. It uses the same per-lane `DART` selector and a whisper build
cache keyed by the runner label.

`Native dictation` also runs `test/stt/stt_digest_test.dart` and
`test/stt/stt_download_pipeline_test.dart` on every operating system, because the
SHA-256 the download verifies is a per-OS native binding and the write pipeline
opens a second file handle for writeback; both fall back silently where the
binding is missing, so a single Linux lane would prove neither. The two files run
with `--concurrency 1`, which no longer guards an assertion — both cost ratios own
their own processes below — so the flag only keeps this step's shape stable, and
[Test Suite Performance and Ownership QA](../qa_maintenance/test_suite_performance_qa.md#native-dictation-lane-additions)
owns the measured cost.

Both arm64 lanes first copy `agent/tool/pubspec_overrides.no_sherpa.yaml` to
`agent/pubspec_overrides.yaml`: `sherpa_onnx` requires the Flutter SDK, which
those lanes do not install, so the Agent links the whisper-only engine stand-in.
The lane then analyzes the engine package it selected, because
`agent/analysis_options.yaml` excludes `packages/**` (only one variant can
resolve). A lane that forgets the overlay fails at `pub get` instead of shipping
a half-configured build.

`Native dictation` also runs two cost gates, each in its own file and therefore
its own process. A ratio measured beside another suite, or always in the same
order, charges one arm for the other's contention and warm-up; both gates
therefore warm both arms, run five alternating paired trials, judge the **median**
paired ratio, and print every trial so a lane log carries the evidence rather
than only a verdict.

`agent/test/stt/stt_digest_cost_test.dart` is the digest's speed claim: one 64 MiB
buffer, both arms fed in download-sized chunks, the native SHA-256 against the
pure-Dart one, both arms asserted to return the reference digest on every trial,
and the median gated at the unchanged `2.5`. It ran inside `stt_digest_test.dart`
until that concurrent copy measured 2.14 on `macos-15-intel` while the native
backend was selected and correct; a slower lane now reports its own numbers
instead of borrowing its neighbours' load.

`agent/test/stt/stt_pipeline_cost_test.dart` is the write pipeline's: it measures
the isolate hop against the same sink in-process and judges the median against
`0.5`, so the isolate may cost up to twice the in-process sink. The shape is the
contract — `windows-2025` charged the isolate 2.78x on a run where the pipeline had
not regressed.

Neither bound moves to meet a lane. A lane below its bound is reported with its
numbers and the change stops for an explicit performance-policy decision.

### Agent E2E Suites

`Agent end-to-end (1/2)` and `(2/2)` run every `*_test.dart` in
`agent/e2e_test/` against real daemon subprocesses. `scripts/ci/list_e2e_shard.sh`
lists the files from the directory, so a new suite runs without a workflow edit,
and each shard runs its files one at a time because the suites bind ports. The
lane fails when the executed-test count is zero, so an empty or all-skipped
shard cannot report green.

A suite that cannot run unattended skips itself by default with a reason.
`kiro_gateway_e2e_test.dart` and `kiro_gateway_anthropic_detailed_e2e_test.dart`
need a live Kiro Gateway with real credentials; `manual_routing` and
`manual_search` need the user's Home or live internet; `provider_model_picker_runtime`
needs a running local gateway with real providers; and
`durable_recovery_restart_e2e_test.dart` is manual-only because of its
pre-existing flaky failures. `--run-skipped` runs them by hand. Each suite
gives its daemon a temporary `SANAD_HOME`/`SANAD_STATE_HOME` and a loopback
port from a test-owned range or an ephemeral port, never the running
runtime's port; `agent/test/guards/e2e_state_isolation_contract_test.dart`
enforces it.

### Cross-Component Contract Fixtures

A path is classified by the component that *consumes* it, not only by the
directory that owns it. `agent/test/fixtures/cli_relay_grammar.json` belongs to
the Agent, but the Client reads it as the source of truth for the relay grammar,
so the `client` classifier case lists that fixture explicitly and a change to it
runs the Client analyze and test lanes. `agent/test/fixtures/workspace_file_read_contract.json`
is listed for the same reason: the Agent generates it from real `read_workspace_file`
handler replies and the Client decodes it with its own transport model.

Every Agent-to-Client contract artifact must be listed in the `client` case for
the same reason: a contract change that runs only the Agent lane leaves the
Client consumer unverified, which is how a stale relay table reached `main`.
Client-to-Agent contracts follow the inverse rule and belong in the `agent`
case. A new consumer also needs a test in the consuming component, because
classification only decides which lanes run, never whether the consumer agrees.

## Post-Merge Complement Run

A merge through the queue fast-forwarded `main` to the exact commit the queue had\njust built. Between 2026-11-08 and 2026-11-10 — while the queue was the live merge\npath — that was true for **46 of 46** pushes to `main`, so the `push` run of\nPublic CI was re-proving a tree that had already passed every lane the classifier\nselected for it. What the `push` run added was the lanes the proof run *skipped*,
plus roughly 60 runner-minutes per merge of repeated work — four macOS jobs among
them, against an account cap of five concurrent macOS jobs. That repeat is what
turned a normal merge into a 33-minute post-merge run: with `macOS full suite` and
a release candidate starting minutes later, the four duplicate jobs waited 28–30
minutes for a runner.

On `push` to `main`, classification first applies the same changed-path rules
(light lanes, or the full matrix on a platform path) and then, when a proof
exists, runs only the **complement** of that proof:

**Proof A — the merge queue (dormant).** Ask the Actions API for the runs of this
workflow with `event=merge_group` and `head_sha` equal to this commit, and keep the
most recent one whose conclusion is `success`. No such run exists while merges are
up-to-date merges, so this source is the rollback path.

**Proof B — the merged pull request's own run.** Accept only when *all* of these
hold: the commit resolves to exactly one pull request **merged into `main`**; that
pull request is the only one the API associates with its head SHA (a second pull
request with the same head, for example one targeting another base branch, would
own a run that tested a different merge, and a run is keyed by head SHA only); that
pull request's head tree is byte-identical to this commit's tree; the head contains
this commit's parent, so the run was made against the same `main` as well as the
same content; and there is a successful run with event `pull_request`, that head
SHA, and that head branch. Zero or several candidate pull requests mean no proof.
The commit-to-pull-request endpoint lists open and merged pull requests for a
commit outside the default branch; a closed, unmerged duplicate is the residual
case it may omit.

Proof B is the source the live merge model relies on. The merge path is a
repository setting rather than a property of this workflow: with **require
branches to be up to date** enforced, a pull-request head always contains the
`main` tip it will land on, the pull request's own run tested exactly that
content, and a squash merge lands the head's tree. Identical trees plus a
contained base is therefore the same guarantee the queue provided, and it is what
[Up-to-date Merges](#up-to-date-merges) depends on. A and B are tried in that
order, so a `merge_group` run still wins if the queue is re-enabled; the first
source that yields proof is used.

Then:

1. Read that run's jobs. A lane counts as **proven** only when a job for it
   actually executed and succeeded; a job the run skipped proves nothing.
2. Set a proven lane to `false` and leave every other lane as classified.

The reduction is fail-closed by construction. No matching run, a run that is not
successful, a tree that differs, a commit that maps to several pull requests, or
an unreadable API all leave the full lane set in place, so the worst case of this
step is today's behaviour. A `workflow_dispatch` run and any event other than
`push` never reduce anything.

These jobs never participate in the reduction, because their work is genuinely
post-merge:

- `Verify branch history` — the pushed range is the merge itself.
- `Verify protected review labels` — the label check belongs to the merge
  decision; on `push` the job still runs, but its label step is limited to
  `pull_request` and `merge_group`, so it is a no-op there rather than a re-check.
- `Validate release and security boundaries` — its credential scan is bounded to
  `BEFORE..AFTER` on a push and to `BASE...HEAD` on a pull request, so it is the
  one lane that scans the merged commit as pushed.

The complement run is also what keeps per-pull-request lane selection honest: a
lane the pull request's proof run skipped because the change did not select it
still runs on `push` to `main` when the pushed diff selects it (a platform-path
push selects every lane and never reuses a partial proof), and the release
workflow additionally proves macOS on the exact commit: a tag runs the complete
suite as a reusable job in the release run before `validate` unless a complete
same-commit proof already exists (in which case the suite job is skipped and
`validate` re-verifies that proof), and a publishing dispatch refuses a
same-commit run whose macOS test jobs did not execute and succeed (see
[Release, Signing, and Deployment Architecture](release_and_signing.md#release-gate-on-the-macos-full-suite)).

The selector itself is guarded, because a weakened selector silently drops
coverage from `main`. `scripts/ci/test_post_merge_proof.sh` extracts the two
proof functions and the `push` caller out of `ci.yml`, runs them against the
fixtures in `scripts/ci/fixtures/post_merge_proof/cases.json` with a fake `gh`,
and covers both sources, the ordering between them, and every mismatch listed
above. `agent/test/tool/ci_post_merge_proof_test.dart` asserts the same
invariants directly on the workflow text and runs that harness wherever `bash`
and `jq` exist. Moving either function fails the harness's own extraction check
instead of quietly narrowing the guard.

## Post-Merge Proof Concurrency

A `push` run of Public CI and a `macOS full suite` run are the post-merge proof
for one `main` commit. Both workflows used a single concurrency group per ref
with `cancel-in-progress: true`, so the next merge cancelled the running proof
of the previous commit: from 2026-11-11 to 2026-12-15, 10 of 65 push Public CI
runs and 14 of 65 `macOS full suite` runs were cancelled that way, leaving those
`main` commits without their post-merge proof.

GitHub keeps a concurrency group to one running run and, by default
(`queue: single`), at most one pending run: a new run in the same group cancels
the existing pending run and takes its place even when
`cancel-in-progress: false`, while `cancel-in-progress: true` also cancels the
running run. The optional `queue: max` allows up to 100 pending runs, but no
queue setting makes a shared ref group safe here: a third merge still replaces
or waits behind a queued run, and per-commit proof does not need a shared group.
See GitHub's [Control the concurrency of workflows and jobs](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/control-workflow-concurrency#using-concurrency-in-different-scenarios)
for the exact semantics.

Each workflow therefore keys its concurrency group by commit for every event
that is not a pull request:

| Workflow | Group | `cancel-in-progress` | Effect |
| --- | --- | --- | --- |
| `ci.yml`, `pull_request` | `ci-<workflow>-<ref>` | `true` | A new push to the same PR cancels its superseded run and saves runners. |
| `ci.yml`, `push` / `merge_group` / `workflow_dispatch` | `ci-<workflow>-<ref>-<sha>` | `false` | Every commit, and every dormant merge group, owns its group and cannot cancel another commit's proof. |
| `macos-full-suite.yml`, every event (including reusable calls) | `macos-full-suite-<ref>-<sha>` | `false` | Every run on a commit keeps its own complete suite and cannot be cancelled by another commit's run. |

Cancelling a superseded run has two halves. The group with
`cancel-in-progress: true` sends the cancel request, but GitHub still keeps or
starts a job whose `if:` condition is true after that request, and `always()` is
such a condition. So no lane in `ci.yml` uses `always()`: every lane uses
`!cancelled()`, which still runs after a failed or skipped `needs` job but stops
on cancellation, and only `All required checks pass` keeps `always()` so it
reports either way. Before that, the lanes' `always()` kept a superseded
pull-request run working: on pull request 660 a new push stayed pending while
the old run kept starting test shards for more than a minute.

`merge_group` stays valid while dormant: a rolled-back merge queue produces one
group per merge group SHA, so one queued group's run cannot cancel another
group's required check. The other workflows do not carry a `main` commit proof:
`protected-labels.yml` stays per pull request with `cancel-in-progress: true`
because its newest dispatch re-reads every label, and the deployment,
publication, release, and notification workflows keep their documented
`cancel-in-progress: false` serialization groups.

`agent/test/tool/ci_post_merge_proof_test.dart` parses both workflow files and
asserts these exact settings, so a future edit cannot silently restore
cancellation on `main` or stop pull requests from cancelling superseded runs.

### macOS contention without cancellation

The account runs on the Free plan cap of five concurrent macOS jobs, and the
D30 hosting envelope caps a Public CI run at **eight concurrent jobs and two
concurrent macOS jobs at any point**, including the called macOS suite. Public
CI enforces this by sequencing jobs into dependency stages, with each stage's
worst-case full-matrix concurrency capped:

- stage 0: `classify` + `history` (2 Ubuntu jobs);
- stage 1: `agent-checks`, `client-analyze`, `supervisor-skill`,
  `sensitive-review`, `docs-governance`, and `release-security` (6 Ubuntu
  jobs);
- stage 2: `agent-tests` and `client-tests`, each `max-parallel: 4`, after
  every stage-1 lane except `sensitive-review` (8 Ubuntu jobs, the ceiling);
- stage 3: `cli-automation` `max-parallel: 2`, `native-stt`
  `max-parallel: 1`, `client-web`, and `agent-e2e` `max-parallel: 4` (8 jobs,
  at most 2 macOS);
- stage 4: `sanad-dev-platforms` `max-parallel: 1`, `client-ios-compile`, and
  `client-android-compile` (3 jobs, at most 2 macOS);
- stage 5: `client-macos-compile` (1 macOS job);
- stage 6: the scheduled reusable `macos-full-suite.yml` call, after every
  other CI job and specifically after `cli-automation`, `native-stt`,
  `sanad-dev-platforms`, and the native compile lanes via `needs` (the called
  workflow runs at most 2 macOS jobs at once: its eight shards at
  `max-parallel: 2`, then the isolated matrix after the sharded matrix);
- stage 7: `All required checks pass` (1 Ubuntu job).

`scripts/ci/test_hosting_envelope.rb` parses both workflows, computes each
job's full-matrix active jobs and macOS jobs, sums them per dependency stage,
and fails if any stage exceeds eight concurrent jobs or two concurrent macOS
jobs; it also requires the reusable macOS suite job to depend transitively on
every other CI job (including CI's own macOS lanes) so scheduled macOS work
never overlaps, and pins that only the aggregate needs `sensitive-review`, that
every lane uses `!cancelled()`, and that no job except the aggregate uses
`always()`.

The test shard stage and the E2E stage both fill the eight-job ceiling, so the
guard proves nothing can run beside a full stage: every other CI job must be
an ancestor or a descendant of both `agent-tests` and `client-tests`.
`sensitive-review` is the single named exception - one job of a few seconds
that starts with the analyzers and feeds only the aggregate, so a
protected-label re-run restarts no shard.

### Measured baseline

The first hosted run of the four-job envelope (pull request 660), in minutes
from the run start: the analyzer stage ended at 1.7; the eight test shards
took 2.0 to 4.8 each but ended only at 11.4 because each lane ran two at a
time; `docs-governance` (9 s) and `release-security` (21 s) started after 12.8
and failed there; `client-web` took 4.0; the run ended at 17.5.

The eight-job graph keeps every job and changes only their overlap. Its first
hosted run (pull request 662) ended at 9.3 minutes with at most eight jobs at
once: the analyzer stage ended at 1.8, the eight shards at 6.0, and the web and
platform lanes at 9.1. It ran no macOS job; a change that needs the macOS lanes
takes longer, because `sanad-dev-platforms` sequences them.

Measured over the strict-mode period, macOS demand was about 43 runner-minutes
for the suite and about 65 macOS-minutes per merge including PR and push jobs,
which is about 13 minutes of five-runner capacity per merge. Cancelling older
runs used to hide that backlog by dropping proofs. With per-commit groups every
proof completes, so a burst of `K` merges queues their suites while the caps
keep one suite's active fan-out inside the envelope. No debounce is added: a
debounce that skipped commits would defeat "every `main` commit gets its own
proof", and per-commit groups already prevent the concurrency group from
replacing queued runs; the runner cap queues jobs without cancelling them. A
release gate on a publishing dispatch that sees the suite for its commit still
queued or running refuses rather than dispatching another run on top; a tag
release runs its own suite as a sequenced job instead of dispatching externally.

## Lane Input Sets

Three lanes do not follow a component. `Native dictation` builds, verifies,
loads, and stages the whisper and sherpa runtimes on five runners, and it
consumes a small slice of the Agent rather than the Agent. `sanad-dev bootstrap`
exercises the `sanad_dev` package and the Windows installer scripts, and it
consumes a developer tool that no component class names. `Agent end-to-end`
spawns the real daemon for the suites in `agent/e2e_test/`, so it consumes the
whole Agent runtime plus the shared test support they import. All three used to
be gated by a component - `agent/**` and `client` or `docs` respectively - which
cost real money: across the 48 merged pull requests of the reviewed population,
Native dictation ran on 38 and `sanad-dev bootstrap` on 47, while their actual
inputs changed far less often.

`scripts/ci/lane_inputs.txt` is the single declaration of what each of them
consumes. The `classify` job reads the `glob` lines with bash `case` semantics;
the guard suite reads the `entry` lines. Nothing else may restate them.

| Lane | Real inputs |
| --- | --- |
| `native-stt` | `agent/lib/infrastructure/stt/`, `agent/packages/stt_sherpa/`, `agent/packages/stt_sherpa_stub/`, `agent/test/stt/`, `agent/tool/ensure_native_stt.dart`, `agent/tool/stt_native_archive.dart`, `agent/tool/stt_native_runtime.dart`, `agent/tool/pubspec_overrides.no_sherpa.yaml` |
| `sanad-dev` | `scripts/sanad_dev/`, `scripts/sanad-dev`, `scripts/sanad-dev.ps1`, `client/config/`, `scripts/install.ps1`, `client/release/windows/` |
| `agent-e2e` | `agent/e2e_test/`, `agent/lib/`, `agent/bin/`, `agent/test/support/`, `agent/tool/scripted_provider.dart` |

Everything else keeps its component gate. `CLI automation` is deliberately **not**
gated by an input set: the import closure of `bin/sanad_agent.dart` plus
`tool/cli_aot_smoke.dart` is 575 of 585 `agent/lib` files, so a narrower trigger
would save nothing while adding a way to miss a change. The Linux agent and
client suites are not gated either — they are the coverage everything else
assumes.

### Always-run triggers

A path that can change the meaning of a lane it does not touch enables every
lane. Declared in the `all` section of the same file:

| Trigger | Why every lane |
| --- | --- |
| `.github/workflows/*`, `.github/actions/*` | the workflow graph and the composite actions every lane runs |
| `scripts/ci/*` | the shard listing, the event counters, the SDK pin, the proof-selector fixtures, and this declaration itself |
| `.fvmrc`, any `pubspec.yaml`, any `pubspec.lock` | toolchain and dependency resolution |
| `agent/native/*` | the shipped native sources and their checksums |
| `shared/*` | the runtime packages the Agent, the Client, and `sanad_dev` all consume |

The previous classifier named only `.github/workflows/*`, and only as a
`release` path, so a pull request that edited a lane in `ci.yml` did not run that
lane before merge. `shared/windows_path/`, `shared/public_service_endpoints/`,
and `scripts/sanad_dev/` matched no class at all, so alone they fell back to
running everything while mixed with an Agent change they skipped the `sanad-dev`
lane. Both holes are closed by the declaration above.

### Why this cannot lose coverage

1. **The guard fails the build, not the reviewer.** `agent/test/tool/ci_lane_inputs_test.dart`
   resolves the Dart import closure of every declared `native-stt` entrypoint
   through the package configuration and fails when any file in it matches none of
   that lane's globs. A new `lib/` file a smoke test imports therefore fails in the
   ordinary Agent shard, on the pull request that introduced it. The suite also
   reads the `Native dictation` job in `ci.yml` and fails when a Dart file the job
   runs is not declared as an `entry`, so a suite added to the lane cannot run
   outside the closure check. For `sanad-dev` it resolves every `'../…'`
   path literal in the package's tests (the bootstrap wrappers they copy and run,
   the Client configs they parse) and fails when an existing repository file read
   that way matches no `sanad-dev` or `all` glob.
2. **The same suite asserts the always-run triggers**, so narrowing a lane cannot
   quietly drop one.
3. **The complement run and the full-matrix triggers cover the merged commit.**
   A `push` to `main` classifies the pushed diff and then removes only lanes a
   proof run executed and passed on the same tree; a platform-path push selects
   every lane and the full OS matrix, and the release gate covers the release
   commit.
4. **The release gate covers the release commit.** `release.yml` refuses to build
   or publish without complete macOS test jobs succeeding on that exact commit —
   a tag runs the suite as a reusable job in the same release run before
   `validate`, and a publishing dispatch requires a same-commit run whose macOS
   test jobs executed and succeeded — and the macOS suite's definition comes
   from `list_test_shard.sh`, not from this classifier.

What this relaxation does **not** protect against is a dependency no import graph
shows: a suite that reads a fixture by path, an FFI library loaded by name, or a
runner-image change with no repository diff. Those are caught after merge by the
complement or full-matrix run and before release by the gate — not before merge.
That is the accepted trade: two lanes stop running on pull requests that cannot
affect them.

## Test Sharding

Client and agent tests are split by test **file**, not with `--total-shards`.
`flutter test --total-shards` and `dart test --total-shards` slice the tests
inside every suite, so every shard still loads and compiles all test files. On
the client suite that made one shard of four *slower* than the unsharded run.

`scripts/ci/list_test_shard.sh` prints the files of one deterministic shard by
round-robin over the sorted test-file list. Shards never overlap and never drop
a file. Each shard job prints the number of files it runs and the number of
tests it executed, so the sum over shards can be compared with the unsharded
total in the same run. `scripts/ci/list_e2e_shard.sh` applies the same
round-robin to the Agent's `e2e_test/` directory for the `Agent end-to-end`
lane.

A suite that assigns the process working directory cannot share a runner: all
suites in a `dart test` process share that directory, so a child process
started by another suite fails while the directory is held or deleted. The
listing keeps those suites out of every shard, `--isolated` prints them, and
the agent lane runs them alone with `--concurrency 1`. They still run exactly
once per CI run.

`--platform-macos` prints the third selection: the suites whose behavior
depends on the macOS host (real Keychain and file credential stores, launchd
service management, POSIX permissions and atomic rollback, file locks and Home
ownership, native dictation, build-tool paths) plus the process and filesystem
owners that use POSIX-only primitives. `release.yml` runs it on both macOS
agent lanes, and it excludes the `--isolated` suites for the same reason a
shard does; the lane runs those alone. The listing is the single source of truth
for what a macOS lane proves, so the release gate and the post-merge workflow
cannot drift into two different definitions of "macOS coverage".

Shard count is chosen from the measured critical path, not from the number of
test files: setup cost dominates when shards are too small, and the slowest
shard dominates when they are too large. Four shards keep the slowest client
shard well under the per-shard setup cost while leaving every lane on a stock
`ubuntu-24.04` runner.

## Full macOS Suite After Merge

The whole agent suite is 381 files. Running all of it unsharded on four lanes
was the largest single term of a release run: the `macos-15-intel` lane spent
10–15 minutes in `dart test` alone, executed the same work 2.4–3.0× slower per
unit than the arm64 lane, and set the critical path of the workflow because
`assemble` waits for it. Two structural facts made that spend redundant:

- `ci.yml` already runs every one of those files on four Ubuntu shards whenever
  the Agent lane is selected (a pull request or push touching `agent/`, or any
  full-matrix run).
- Every test that runs only on macOS — the two Keychain cases in
  `test/core/agent_secret_store_test.dart:500,527`, the launchd cases in
  `test/core/setup/service_manager_test.dart`, and the vault interaction policy —
  sits inside the `--platform-macos` subset.

So the coverage is split instead of duplicated:

| Where | What it proves |
| --- | --- |
| Public CI (`ci.yml`, light pull requests and non-platform pushes; full matrix on platform pushes, dispatch, opt-in, and the daily run) | The complete agent suite on four Ubuntu shards when the Agent lane is selected, the CWD-sensitive suites alone, and the full OS/native matrix when the full matrix is selected |
| Release (`release.yml`) | The complete agent suite on Linux x64 and arm64, and the `--platform-macos` subset plus the isolated suites on macOS arm64 and x64 — the platform-sensitive behavior a Linux lane cannot prove, on the same runners that build the shipped artifacts |
| `macos-full-suite.yml` (standalone on platform-path pushes to `main`, `workflow_dispatch`, and `ci-full` pull requests; reusable from the daily Public CI schedule and from a tag release without a complete same-commit proof) | The complete agent suite on `macos-26` and `macos-15-intel`, four file shards each, plus the CWD-sensitive suites alone on both |

`macos-full-suite.yml` is deliberately **not** a branch-protection required
check for pull requests. Its standalone runs report on the requested commit and
are fixed forward; wiring a post-merge signal into branch protection would block
every unrelated pull request. Its concurrency group is keyed by ref and commit
SHA with `cancel-in-progress: false`, so every run on a commit keeps its own
complete suite and cannot be cancelled by another commit's run (see
[Post-Merge Proof Concurrency](#post-merge-proof-concurrency)). The workflow's
gate job reads the `ci-full` label at run time through the shared
`scripts/ci/pr_label_check.sh` for pull requests and forces the complete suite
to execute when called by another workflow.

The **daily Public CI schedule** calls `macos-full-suite.yml` as a reusable job
on the scheduled run's exact commit, inside `All required checks pass`; it does
not dispatch a detached workflow run that could pick up a newer `main`. A
**tag release** calls the same workflow as a reusable job in `release.yml`
before `validate` and every artifact job when no complete same-commit proof
already exists; when such proof exists, the suite job is skipped and `validate`
re-verifies that external proof itself through the shared rule, so the tag
commit's macOS proof is always verified in the same run without racing or
polling. A tag is therefore never published without complete macOS test jobs
succeeding; a dispatch publication requires a same-commit run whose actual macOS
test jobs executed and succeeded, as the
[release gate](release_and_signing.md#release-gate-on-the-macos-full-suite)
describes. An ordinary non-platform commit on `main` may have no standalone
macOS full-suite run, and that does not block cutting a tag because the tag run
runs and verifies the suite itself if preflight finds no proof.

The split is safe in one direction only: a macOS-only regression is caught by a
full-matrix macOS run (a platform-path push to `main`, an opt-in pull request,
the daily scheduled run, a tag release's reusable suite, or a publishing
dispatch's same-commit evidence), so a red `macOS full suite` run is a blocking
defect for the next release even though it is not a required check for pull
requests. Do not treat "the release is green" as proof that the macOS suite is
green; the release's own complete-suite job or same-commit evidence is the
proof.

## Toolchain Caching

`.github/actions/setup-fvm` installs the Flutter SDK pinned by `.fvmrc` once,
with `subosito/flutter-action`, and points FVM at that same SDK through
`FVM_CACHE_PATH`. `fvm install` therefore registers the pinned version instead
of downloading a second copy, and the job still fails if FVM resolves a version
that `.fvmrc` does not declare.

The Apple release build jobs (`release.yml` `client-ios` and `client-macos`, and
`Internal TestFlight`) run on the GitHub-hosted `xcode-27` image and invoke
`.github/actions/select-xcode`. The action reads
`client/release/ios/sdk-requirement.txt`, selects an installed Xcode meeting the
Xcode 27 / iOS 27 SDK minimum, exports `DEVELOPER_DIR`, and fails closed if the
runner image has none. Public CI's macOS test lanes remain on `macos-26` and
`macos-15-intel`; the non-compiling store lanes (`release-stores.yml`,
`appstore-submit.yml`) keep their own image while the shared
`client/release/ios/upload_ipa.sh` still enforces the SDK assertion on every
uploaded IPA.

`PUB_CACHE` keeps its platform default and is restored with `actions/cache`,
keyed on the OS, `.fvmrc`, and every `pubspec.lock` in the repository: the
runner images already put the cache's bin directory on PATH, so no path is
overridden. Lockfile changes produce a new key, so a stale cache can never
resolve different dependency versions.

The client test shards and the Web guard install `libgtk-3-dev` and
`libasound2-dev` because the `nativeapi` build hook compiles against GTK 3, X11,
and Xi with `pkg-config`, and the image only ships those runtime libraries. The
analysis and agent lanes do not build native assets and install nothing.

### Bounded package installs

Every `apt-get` in `ci.yml` and `release.yml` goes through
`.github/actions/apt-install`, which owns the retry and timeout policy for
package installation, and every calling step declares its own
`timeout-minutes`.

`apt-get` has no timeout of its own: a mirror that accepts the connection and
then stops answering holds the step until the *job* timeout kills it. That is
not hypothetical here. On 2026-11-10 the `apt-get update` half of the client
shard dependency install in `Test client (3/4)` hung for 19m49s, was killed by
the 20-minute job timeout, and the clean re-run finished the same install in
17 seconds. The same step was slow or stalled 11 times in 2.5 days, across the
client shards, the Web guard, and the post-merge run.

The action therefore:

- bounds the acquire phase per command (`Acquire::Retries=3`,
  `Acquire::http::Timeout=20`, `Acquire::https::Timeout=20`, plus
  `Acquire::ForceIPv4=true` so an unroutable IPv6 path fails instead of
  blackholing);
- retries the whole `update` + `install` pair at most three times with a 10s
  then 20s backoff, so one late or truncated index costs seconds instead of the
  lane;
- fails with a single actionable error after the last attempt, and
- skips the install entirely when its `skip-if-command` input already resolves,
  which is how the instruction-set disassembler stays a no-op on runners that
  ship `objdump`.

A caller's `timeout-minutes` (8 minutes for the dependency installs and the
disassembler, 10 for the release Linux build dependencies) is the last bound: a
stall that survives three bounded attempts fails fast instead of consuming a
20–45 minute job budget. Nothing about which packages are installed, or on
which lane, changed — only how a stalled mirror is handled.

## Required Checks and Protected Labels

`All required checks pass` is the single branch-protection context. Job names
are display-only for this model; only the aggregate name must stay stable, and
the protected-label workflow re-runs the job names `Verify protected review
labels` and `All required checks pass`, so those two names are fixed.

## Up-to-date Merges

`main` requires every pull-request head to contain the current `main` tip
(**Require branches to be up to date before merging**, strict mode) and gates the
merge on one check, `All required checks pass`. The merge queue is not deleted, it
is disabled and left dormant: the ruleset stays in place, the `merge_group:`
trigger stays in the workflow, and the post-merge complement run accepts either
proof, so [the two settings calls below](#owner-settings) are the only switch
between the two merge paths.

Strict mode keeps the tested tree and the merged tree identical. PR CI runs on
`refs/pull/N/merge`, whose tree equals the head tree exactly when the head
contains the base, and a squash merge lands that head tree. The
[post-merge complement run](#post-merge-complement-run) relies on that identity
and therefore starts from the pull request's own run (proof B).

**Cost when `main` moves.** In the reviewed population, `main` moved after the
last PR CI for 28% of merges. Each of those needs `gh pr update-branch`, a full PR
CI (median 6m55s, p90 11m00s), and then the merge — the same minutes the queue
spent on the rebuild, but driven by the merge agent. The other 72% skip the
second run entirely, which puts expected merge latency near 2.5 minutes against
the queue's 7m54s median enqueue→merged. Back-to-back merges now serialize
instead of speculating in parallel, about 7 minutes each; the queue becomes worth
revisiting above roughly 25% back-to-back merges.

### Protected labels just before merge

A queued run re-read protected labels on the merge commit. Strict mode has no
queued run, so the merge agent performs that re-check itself, seconds before the
merge instead of minutes:

1. Read the latest Public CI run for the head SHA and the `completed_at` of its
   `Verify protected review labels` job.
2. Read `GET /issues/N/events` for `labeled` and `unlabeled` events on
   `maintainer-reviewed`, `security-reviewed`, or `release-reviewed` after that
   time.
3. If any exist — or the data is ambiguous — dispatch
   `gh workflow run protected-labels.yml -f pr_number=N`, wait for it, and
   require a green `All required checks pass` on the same head.
4. Merge with `gh pr merge N --squash --match-head-commit <sha>`.

The residual race is a label removed between step 2 and step 4, which is seconds
wide; the queue's window was the minutes between enqueue and merge.

### Owner settings

Both settings are repository-settings changes and stay with the repository owner.
Apply them in this order, and only after the change that documents them is on
`main`:

1. Settings → General → Pull Requests: keep **Allow auto-merge** enabled, keep
   **Allow squash merging** as the only merge method, and keep
   **Automatically delete head branches** on.
2. Settings → Rules → `main` ruleset (or branch protection): keep the single
   required check `All required checks pass` and enable **Require branches to be
   up to date before merging**. `.github/branch-protection.yml` already declares
   `strict: true`, so this clears the recorded drift instead of adding one.
3. Once the merge queue is empty, **disable** — do not delete — the
   `main-merge-queue` ruleset. Disabling it first would leave a window with
   neither guard.
4. Leave **Require merge queue** off.
5. Verify with a throwaway pull request: an up-to-date one merges directly, and a
   second one whose `main` moved is blocked until it is updated.

Unchanged: the single context `All required checks pass`, the protected-review
label model, conversation resolution, admin enforcement, and the force-push and
deletion blocks.

### Merge agent flow

The merge agent owns branch freshness, conflicts, and the label re-check; the
coordinator only reviews and dispatches. For each authorized merge:

1. Update the branch from current `main` with `gh pr update-branch <number>`, and
   resolve conflicts with the repository's fail-closed merge procedure.
2. Verify the head commit, the complete diff, resolved conversations, and the
   mandatory non-protected label set.
3. Re-check the protected labels against the current head as described above.
4. Merge:

   ```bash
   gh pr merge <number> --squash --match-head-commit <sha>
   ```

   `--match-head-commit` refuses the merge if the head moved after review. When
   GitHub rejects the merge because the branch is behind, update it, wait for the
   new PR CI run on the new head, and retry — at most three times before stopping
   and reporting the blocker.
5. Confirm the resulting `push` run of Public CI, the merge commit, and the branch
   deletion.

### Rollback appendix: the merge queue

The `merge_group:` trigger and the merge-group code paths are kept in `ci.yml`, so
a rollback changes no workflow. Apply these two calls in this order, so the guards
overlap instead of leaving a gap:

```bash
# 1. Re-enable the queue ruleset (disable, never delete, is what makes this one call).
gh api --method PUT repos/EastStarAI/sanad-agent/rulesets/26634537 \
  --input - <<<'{"enforcement": "active"}'

# 2. Drop strict mode: the queue rebuilds each entry against current `main`.
gh api --method PATCH \
  repos/EastStarAI/sanad-agent/branches/main/protection/required_status_checks \
  --input - <<<'{"strict": false}'
```

Then restore the queue settings — with one correction. The live ruleset has been
observed at **build concurrency 5 and maximum group size 5** with a 2-minute wait,
which contradicts this page's earlier 1/1 recommendation and the label invariant:
a merge group carries no pull-request payload, so a group that cannot be
attributed to exactly one pull request fails `Verify protected review labels`
closed. Set **Build concurrency** and **Maximum group size** to 1 when the queue
is re-enabled, and keep **Merge method** squash, **Wait time** 5 minutes,
**Check timeout** 60 minutes, and **Only merge non-failing pull requests**
enabled. Verify the rollback with a throwaway pull request: enqueue it, confirm a
`merge_group` Public CI run starts, confirm its `All required checks pass` is
green, and confirm the merge lands and deletes the branch.
