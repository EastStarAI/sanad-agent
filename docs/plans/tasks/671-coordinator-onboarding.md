---
title: "Coordinator onboarding: create the machine document and propose the tag"
description: "Make the coordinator skill self-sufficient on a new machine: a rule that creates the missing machine-local onboarding document with the owner from a new on-demand reference, a tag-proposal rule under D52, one situation-check step for the watcher, and matching sections 0-2 of the published onboarding document."
status: active
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 150
estimate_time: "45m"
estimate_rationale: "S by two short skill edits, one reference file, and one external text file; weight 3 because the tag and account wording must match the published document while the repository text stays free of a tracker name, address, account name, command, and secret."
---

# Coordinator onboarding: create the machine document and propose the tag

## Goal

A coordinator on a new machine finds every step in the skill itself: it can create the missing machine-local onboarding document with the owner, it proposes its tag instead of inventing it, and one situation-check step keeps the watcher running. The published onboarding document states the same tag and account rules.

## Locked decisions and scope

- **Owner decision (2026-12-22, card 168):** when the local onboarding document is missing, the skill explains how to create it; when no tag is registered, the coordinator proposes one and the owner approves or replaces it; the published document follows the same rule and names a dedicated account per machine.
- **D52:** the tag identifies the coordinator first and the machine second, and the coordinator always applies its own tag. A proposal never creates or adopts a tag on its own.
- The skill stays short: detail lives in `references/onboarding-template.md`, read only when the document is missing.
- English only; no tracker product name, address, account name, command, or secret value in repository text.

## Gates

### G0 - Task record
- [x] Confirm `671-coordinator-onboarding.md` is free with `ruby scripts/ci/check_plan_numbers.rb`.
- [x] Write and commit this task file.

### G1 - Onboarding reference
- [ ] `references/onboarding-template.md` states what the document contains, where each value comes from, what the agent does itself, and what it asks the owner for: the intent-to-command mapping, the dedicated account per machine, credential location but never values, inbox read key, tunnel host, watcher start command, checklist creation, first board read.
- [ ] `SKILL.md` points to it only when the document is missing.

### G2 - Tag proposal
- [ ] `SKILL.md` §3 (D52) says: propose a tag in the existing format when none is registered; the owner approves it or gives another value; never create or adopt one alone.

### G3 - Situation check
- [ ] `SKILL.md` §1 names one step: reading the checklist through its one command also ensures the watcher is running; no separate polling and no login-time autostart.

### G4 - Published document
- [ ] Replacement text for sections 0-2 of the published onboarding document is written to the run output directory, matching G2 and the dedicated account per machine; the coordinator applies it.

## Acceptance Criteria

- [ ] Given a new machine with no onboarding document, when a coordinator reads the skill, then it finds how to create the document and where each value comes from.
- [ ] Given no registered tag, when the coordinator needs a tag, then it proposes one and waits for the owner, and never creates or adopts one itself.
- [ ] Given the situation check, when the coordinator reads the checklist, then the watcher is ensured without a second polling step or a login-time autostart.
- [ ] Repository checks and focused tests pass; no tracker name, address, account name, command, or secret appears in repository text.

## Definition of Done

- [ ] Analyzer and focused tests pass at the touched boundary (bundled skills generator and its test, governance, plan numbers).
- [ ] Owning documentation updated in the same change.
- [ ] Branch backed up to `gitlab`; no attribution lines.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
