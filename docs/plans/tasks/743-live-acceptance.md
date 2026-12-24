---
title: "252l: live acceptance of the background tool matrix"
status: "todo"
current_gate: "G1"
remaining_estimate: "100%"
priority: "normal"
parent_plan: "../done/252-background-tools.md"
depends_on: "252ab, 252gj, 252e, 252cd, 252i, 252f, 252k"
base_branch: "plan/252-background-tools"
merge_into: "main"
size: S
weight: 2
estimate_time: "3h"
estimate_lines: 120
estimate_rationale: "S by code; weight 2 because it writes no production code but is the gate that proves the matrix on a live daemon and both skew directions."
---

# 252l - Live acceptance

## Goal

Prove the whole plan on a real daemon and the real Client, and close it.

## Locked decisions and scope

- Run on a Test Home of the merged plan branch before it lands.
- Matrix: `background: true` at once; move after the wait; a given `timeout_ms`; a
  command and a card without one still waiting after 35 minutes; user Send to background; x cancel of one call; the model
  continues in the same turn; a result during a running turn; a result waking an
  idle session; the queued message merged in one request, result first
  (capture one provider request with the queued result first); several
  results finishing together; restart with a running command, a waiting card
  and a replay-safe call; an interactive card answered after the model moved
  on; permission denied late; a compaction in
  flight when the result arrives; a crash between append and delivered; a
  dev-server task never holding the queue, and an ordinary task draining it
  when it ends; Stop during a background run leaving the task alive; old/new
  Client skew in both directions from installed builds plus the joint fixture
  for the skew the installed pair cannot produce; the phone bottom sheet and
  the right panel with its   stop icon.
- Waiting permission card after restart (open; card 532): answer in the real
  Client and check that only the original call runs, once, without a second
  ask. The current branch does not fix the known second ask; record it as a
  deviation if observed.
- Delegation and the one-shot CLI are not part of live acceptance: the first
  critic drops both and the second keeps the one-shot CLI; the smaller form
  (drop) is taken.
- Full suites: every Agent test file and the Client suites once, in parallel
  groups.

## Gates

### G1 - Full suites
- [ ] Agent suites and Client suites pass on the merged branch; record the logs.
- [ ] **Commit:** none (evidence only).

### G2 - Live matrix (Agent)
- [ ] Every Agent-side matrix row passes with its log recorded.

### G3 - Live matrix (Client and skew)
- [ ] Every Client-side row passes, including both skew directions, the phone
      bottom sheet and the panel stop icon.

### G4 - Close
- [ ] Record the evidence, update the plan status, and archive this file.
- [ ] **Commit:** `docs(252l): close Plan 252`.

## Acceptance criteria

- [ ] Every matrix row passes or is recorded as a deviation returned to its task.
- [ ] No tracked reference-project detail is added by this plan.
- [ ] The plan's global acceptance list in the plan file is checked.
