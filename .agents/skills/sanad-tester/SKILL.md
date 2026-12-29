---
name: Sanad Tester
description: Testing and verification protocol for Sanad across Client UI, Agent and CLI, and Mobile (iOS simulator/Android emulator) surfaces, including analyzer, unit, widget, E2E, managed-runtime, daemon CLI acceptance, and agent-driven UI testing through the Dart VM Service. Use whenever validating Client or Agent changes, controlling a driver-enabled Sanad UI, testing conversations or connection switching, executing live daemon CLI acceptance, running live phone simulator or emulator tests, or selecting the correct verification boundary.
---

# Sanad Tester

Use this skill to select and execute the smallest reliable verification surface for Sanad. The main file owns invariants and routing only; load the focused reference that matches the task instead of reading every procedure.

## Non-negotiable invariants

- Use `fvm` for every Flutter or Dart operation.
- Analyze before testing, then run focused unit/widget coverage; broaden only when the change surface requires it.
- Use `--concurrency=1` only for tests that bind ports or exclusive resources.
- Keep successful analyzer and test output to the final five lines while preserving exit status through `pipefail`; rerun only a failure unfiltered.
- Use `sanad-dev` for managed runtime discovery and control. Never infer ownership from process age, directory naming, or a hardcoded port.
- On a phone simulator/emulator, control the app UI only through `sanad-dev ui` and device-level actions only through `agent-device`; always pin `--platform` and the `--udid`/`--serial` device selector.
- Before a UI action, inspect current state and resolve a unique stable key. Do not fall back to coordinates while a keyed target can be added or discovered.
- Treat create, send, delete, submit, and similar effects as one-shot phases. Never retry an ambiguous irreversible action automatically.
- Wait on lifecycle or UI events rather than snapshot/model polling, then verify the resulting state deterministically.
- Stop only processes you started. Do not stop, restart, or mutate a runtime not proven to be owned by the current worktree. Runtime source switching requires explicit user authorization under the repository contract.
- Keep logs bounded and free of secrets or entered values.

## Database upgrade rehearsal

Run `cd agent && fvm dart run tool/database_upgrade_rehearsal.dart <old-database-path> [--keep]` on a copy of a real old state database; it prints opened/refused with both open durations and every table's before/after row counts with differences marked.
Owner data is private: reports carry only that summary, never row content, message text, or session ids — the command prints only sanitized causes, and you must not paste any row content into a report.

## Live evidence reporting

- Take a text snapshot (`sanad-dev ui snapshot`, `find`, `elements`) before any screenshot. Screenshots are only for layout evidence, and the report states how many were taken and why.
- A screenshot writes its file only after the driver returns the PNG, so a killed or timed-out action leaves nothing behind. On a heavy conversation pass `--timeout` (the launcher wall clock follows it) and an explicit `--out`; without `--out` the file lands in `client/test/interactive/screenshots/` inside the Client package, not in the run directory.
- Use OS-level mouse and keyboard only with the user's permission; otherwise stop with `needs_input`.
- Known limits end the step at once, marked "blocked by known limit": the desktop file/image attach dialog, and sign-in on any platform other than macOS desktop. Do not work around them or retry them.
- Never press "Reset limits".
- Read the test-data index first and reuse saved data and scripted servers; add new servers to the same collection. Keep Test Home data even during cleanup; a deletion test deletes only its own entry.
- Look for a recorded recipe before the first UI step; run a known path of three or more steps as one `sanad-dev ui batch` call; use single UI commands only for exploration. Save reusable paths in the recipe collection (`client/test/interactive/recipes/` for repository recipes) and index them. Report recipes used and added, and estimate single and batched commands from memory.
- Live reports MUST include `Result` and `Time` (per scenario and total) and end with `Obstacles`, outside the line limit: one line per testing obstacle (what, minutes lost, how passed, what removes it), or `none`; exclude product defects. A failure report's title says whether it is a product failure or an environment fault.
- On a phone simulator or emulator, the user only signs in.

## Canonical conversation fast path

When a request fits `scripts/sanad_conversation_workflow.py` and supplies its required device, conversation, provider/model, message, and return inputs, load only `references/jev-conversation-automation.md` and execute the runner immediately. Do not run separate `sanad-dev status`, `snapshot`, `find`, log reads, `--help`, or full `jev-dual-brain-automation` skill loading first. The runner's internal ownership resolution, snapshot, exact-key admission, one-shot phase ledger, event waits, Jev call, and return verification are the preflight and execution boundary.

Escalate to runtime/UI references and diagnostic commands only after a structured runner failure or when the requested workflow is outside the runner contract. Never retry an ambiguous send during escalation.

## Decision-layer routing rule

Use the decision layer whenever a step's next action depends on the current screen but is chosen from a known, finite set. Keep the agent whenever the step needs judgment a candidate table cannot express.

Route it directly: if a step can be done by the decision model, route it there directly, without LLM thinking. Build the candidate table, ask one closed-choice question, and dispatch the admitted answer; do not re-derive the choice in prose before the call or second-guess it afterwards.

**USE the decision layer** — navigation between known destinations, picking one listed option (model, `ask_user` option, search result, settings tile), confirming a reversible dialog, waiting for a state, and fixed form flows. One such step is a single closed-choice call of roughly 0.3–1 s and about $0.00006.

**KEEP the agent** — judging visual or semantic correctness, unknown or unclassifiable screens, authoring free text, diagnosing a failure, and any irreversible step the scenario has not explicitly pre-authorized. A guard refusal, a `model_unavailable` / `model_contradiction` escalation, an `unknown` mode, or an `abstain`/`reobserve` answer hands the step back to the agent; never answer an escalation by re-running the refused action.

Load [`references/decision-layer-routing.md`](references/decision-layer-routing.md) for the cost comparison, the guard rules, how to read an escalation, and how to resume.

## Routing table

Load only the references needed for the requested task:

| Surface | Task | Required reference |
| --- | --- | --- |
| Client UI | Select analyzer, unit, widget, integration, or E2E coverage | [`references/automated-testing.md`](references/automated-testing.md) |
| Client UI | Inspect or control a live driver-enabled Client | [`references/interactive-ui-testing.md`](references/interactive-ui-testing.md) |
| Client UI | Launch, discover, isolate, restart, or stop a managed runtime/worktree | [`references/runtime-and-worktrees.md`](references/runtime-and-worktrees.md) |
| Client UI | Verify local-to-cloud connection switching | [`references/connection-switching.md`](references/connection-switching.md) |
| Client UI | Send and verify one conversation through deterministic orchestration plus Jev | [`references/jev-conversation-automation.md`](references/jev-conversation-automation.md) |
| Client UI | Test multi-question `system.ask_user` parsing and navigation | [`references/multi-question-ui.md`](references/multi-question-ui.md) |
| Client UI | Decide whether a step belongs to the decision layer or the agent | [`references/decision-layer-routing.md`](references/decision-layer-routing.md) |
| Agent and CLI | Execute live acceptance or multi-phase turns against a background daemon via CLI | [`references/agent-cli.md`](references/agent-cli.md) |
| Mobile | Run a live phone test on an iOS simulator or Android emulator | [`references/phone-simulator-testing.md`](references/phone-simulator-testing.md) |

For manual or custom live UI work, load both `interactive-ui-testing.md` and `runtime-and-worktrees.md`. For a phone live test on a simulator/emulator, add `phone-simulator-testing.md`: the app UI goes through `sanad-dev ui` and device-level control through `agent-device`. A task that crosses surfaces loads each applicable surface reference. The canonical conversation fast path is the explicit exception: its bundled runner imports the reusable Jev layer programmatically, so loading the full Jev skill or manual UI/runtime references before execution is redundant. Load them only to design, modify, or diagnose custom automation.

## Boundary selection

1. Classify the change surface before running anything: Client UI, Agent and CLI, or Mobile.
2. Prefer static analysis and focused deterministic tests.
3. Add full fast-suite coverage only for broad/shared changes.
4. Add integration/E2E only for real socket, daemon/client, persistence, port, runtime-isolation, or other system boundaries that mocks cannot validate.
5. Use a live driver-enabled Client or live phone simulator/emulator last, only when static tests cannot prove behavior or interactive/visual evidence is explicitly required.

## Bundled resources

- `scripts/sanad_conversation_workflow.py` — canonical parameterized conversation runner.
- `scripts/dual_brain_sanad_ui.py` — thin exact-key `sanad-dev ui` adapter; it does not plan goals.
- `scripts/decision_layer/` — guarded decision layer: deterministic mode classifier, mode-scoped extractor, precondition guard, provider-agnostic model interface, escalation payload, and JSONL trace. Run it with `python3 -m decision_layer decide|smoke`.
- `tests/fixtures/` — 24 sanitized captured snapshots with labelled decisions: the offline evidence behind the routing rule.
- `tests/test_sanad_conversation_workflow.py` — focused deterministic runner tests.
- `evals/evals.json` — realistic routing scenarios for each specialized section.
