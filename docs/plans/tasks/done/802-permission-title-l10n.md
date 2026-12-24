---
base_branch: main
merge_into: main
size: S
weight: 1
estimate_lines: 90
estimate_time: 20m
estimate_rationale: "Single presentation helper, one card BiDi tweak, ARB entries, and focused EN/AR tests; no layout change."
---

## Goal
Localize every visible title, label, and fallback value in `PermissionRequestPresentation` through `AppLocalizations` (`en` and `ar` RTL) while keeping tool names, commands, and paths left-to-right inside Arabic text and leaving the card layout unchanged.

## Locked Decisions and Scope
- Keep the existing English wording verbatim for every title, label, and value.
- Reuse the existing `allowMcpToolTitle` key; add keys beside it in `client/lib/l10n/app_en.arb` and `client/lib/l10n/app_ar.arb`, then run `fvm flutter gen-l10n`.
- Keep `edits` count grammar in ARB ICU plural form (`one`/`other` in English, `zero`/`one`/`two`/`few`/`many`/`other` in Arabic).
- Keep one source of truth: `PermissionRequestCard` and `PendingInteractiveCards` already read `PermissionRequestPresentation.fromRequest(..., l10n)`. Notifications keep their separate short `notificationPermissionRequestTitle` key (enforced by `notifications_localization_guard_test.dart`), the right panel and sidebar hold no permission title copy, and `agent/lib/cli/ui/cli_tool_formatter.dart` stays English-only per `AGENTS.md` §5.
- Preserve LTR display for commands, paths, patterns, MCP identities, and tool names inside Arabic text without mutating `PermissionRequestDetail.value` or changing the card layout (redesign is deferred to card 443).
- Do not touch `pending_interactive_cards.dart` to avoid conflicts with `plan/252-background-tools`.

## Gates

### G1 — Discovery
- [x] Confirm plan number `802` is unused on `main` and local branches.
- [x] Audit every caller of `PermissionRequestPresentation` and permission title copy (card, waiting list, notifications, side panel, sidebar, CLI formatter).

### G2 — Implementation
- [x] Add all 13 missing keys (7 titles + 6 detail labels/values) to `client/lib/l10n/app_en.arb` and `client/lib/l10n/app_ar.arb`, keeping English wording unchanged.
- [x] Update `permission_request_presentation.dart` to resolve every visible string from `l10n` and mark commands, paths, patterns, MCP identities, and tool names as LTR.
- [x] Render labeled LTR values in a separate selectable LTR paragraph next to the Arabic label so copied paths have no added characters. Render shell previews in source order, showing input bidi controls as escapes and copying the original selection.
- [x] Regenerate localizations with `fvm flutter gen-l10n`.

### G3 — Verification and Delivery
- [x] Add one widget test per title kind in both English and Arabic, plus coverage for localized labels/plurals and LTR directionality inside Arabic text.
- [x] Pass `fvm flutter analyze`, focused tests with durations, and `sanad-dev test -- test/guards` in `client/`.
- [x] Archive this task plan to `docs/plans/tasks/done/802-permission-title-l10n.md` and update `docs/llms.txt`.
- [x] Run landing checks (`check_plan_numbers.rb`, `check_done_gates.rb main`) and commit locally (no push, no PR).

## Acceptance Criteria
- [x] Every title kind (`shell_execute`, `file_read`, `file_write`, `file_edit`, `search_glob`, `search_grep`, MCP, and generic fallback) renders in Arabic under `Locale('ar')` and keeps its exact English wording under `Locale('en')`.
- [x] Detail labels and fallback values (`Working directory`, `Pattern`, `Edits`, `<n> modifications`, `Value`, `None`) resolve from `AppLocalizations` with proper Arabic ICU pluralization for edit counts.
- [x] Tool names, commands, paths, and patterns retain left-to-right direction inside Arabic RTL text. Layout-only controls never enter the clipboard or permission payload.
- [x] Card layout is unchanged and `pending_interactive_cards.dart` is untouched.
- [x] No second copy of permission card titles exists in Client UI.

## Definition of Done
- [x] `fvm flutter analyze` passes in `client/`.
- [x] Focused unit/widget tests and `sanad-dev test -- test/guards` pass in `client/`.
- [x] Task plan moved to `docs/plans/tasks/done/802-permission-title-l10n.md` and `docs/llms.txt` updated.
- [x] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main` pass.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 6.7 | 0.0 | - | route terminal-only |
| reviewer r1 [review-802-permission-title-l10n] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 11.0 | 0.5 | unclassified | route terminal-only |

Estimate vs actual: time 20m vs 19m wall; lines 90 vs 668; weight 1 vs -; review rounds 1
