---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 80
estimate_time: 45m
estimate_rationale: "S by files touched: one shared wrapper, two tool wordings, default constant, docs and pinned schema tests; weight 3 by the per-tool wording contract and the real-wire evidence."
---

# 896 - Background argument wording and 60-second default

## Goal
Every background-capable tool advertises the same three keys with wording about
its own work and one 60-second default, so the model no longer reads a question
or secret form as shell-only and reports no background parameter.

## Locked decisions and scope
- Agent package only. No new options, no new tool parameters, no rare-case handling.
- `BackgroundCallArguments` keeps one shared wrapper and owns the keys, the
  `defaultMoveAfter` constant (60 s), and the parameter texts. Each capable tool
  supplies its own wording (`BaseTool.backgroundWording`).
- `shell_execute` keeps the command wording and alone carries the sentence about
  `&`, `nohup` and repeated checks. `system_ask_user` reads about the question
  card and its answer; `system_request_secret` reads about the secret form and
  its result. `system_ask_user` no longer says it halts session execution.
- `background_after_ms` descriptions state the 60000 ms default (one minute)
  and the 1000..600000 range, built from the constants.
- The keys reach the real OpenAI-compatible request body for all three tools;
  the contradiction was misleading wording, not lost schema.

## Gates

### G0 - Discovery
- [x] A test through the real OpenAI-compatible adapter against a local HTTP
      server captured the request `tools` array: `background`,
      `background_after_ms`, and `timeout_ms` are present on `system_ask_user`,
      `system_request_secret`, and `shell_execute`.
- [x] Located every default/30-second mention and every pinned model-visible
      text.

### G1 - Implementation
- [x] Per-tool `BackgroundWording` with one shared wrapper; ask-user and
      request-secret supply their own texts and no command suffix.
- [x] One 60-second default constant; `ToolBackgroundRegistry` uses it; the
      `background_after_ms` description states default and range from constants.
- [x] `system_ask_user` description corrected; docs updated.

### G2 - Verification
- [x] Focused tests, analyzer, and guards pass; durations recorded in the report.
- [x] Landing checks (`check_plan_numbers.rb`, `check_done_gates.rb main`) pass.

### G3 - Delivery
- [x] Local commit, no attribution lines, no push, no runtime started.

## Acceptance Criteria
- [x] The real request body carries the three keys for `system_ask_user` and
      `system_request_secret` (and `shell_execute`).
- [x] `system_ask_user` and `system_request_secret` descriptions speak of the
      question/secret form; only `shell_execute` carries the `&`/`nohup` sentence.
- [x] Omitting `background_after_ms` moves after 60 seconds; the description
      states 60000 (one minute) and 1000..600000.
- [x] `docs/technical/background_tools_runtime.md` and remaining 30-second
      default references are updated.

## Definition of Done
- [x] Analyzer, affected tests, and `test/guards` for the changed package pass.
- [x] Owning docs updated; plan history left untouched.
- [ ] Remaining: coordinator review and pull-request landing.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 10.0 | 0.0 | - | route terminal-only |
| reviewer r1 | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.8 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 13.1m wall; lines 80 vs 566; weight 3 vs -; review rounds 1
