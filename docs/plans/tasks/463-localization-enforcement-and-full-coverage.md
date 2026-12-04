---
title: "Task 463 — Localization Enforcement and Full Client Coverage"
issue: "https://github.com/EastStarAI/sanad-agent/issues/463"
status: in-progress
gate: G0
created: 2026-12-04
branch: fix/463-localization-coverage-and-guard
---

# Task 463 — Localization Enforcement and Full Client Coverage

## Goal

Every user-visible Client string resolves through `AppLocalizations`, every date and time formats in the active
locale, and a newly added hard-coded UI literal fails a guard test before merge. The remaining-string inventory stops
being hand-maintained and is generated from the guard's own data.

## Locked Decisions & Scope

Closed by the issue report (2026-11-15) and the owner (2026-12-04):

- **D1 — enforcement style:** per-file ratchet that freezes the current count and only allows it to drop, in the same
  shape as `client/test/guards/file_size_ratchet_guard_test.dart`.
- **D2 — guard scope:** UI sinks only (`Text`, `SelectableText`, `Tooltip`/`tooltip:`, `ToastUtils.*`, dialog helper
  arguments) plus the text-bearing named arguments listed in the guard, not every English-looking literal.
- **D3 — where the check runs:** a Dart guard test under `client/test/guards/`, inside the existing client test lane.
- **D4 — dates:** one shared locale-aware formatter that resolves `Localizations.localeOf(context)` itself.
- **D5 — migration order:** by literal count — `provider_setup` → `settings` → `mcp` → `conversations` → `devices` →
  `auth`/`home` → the remaining `core`/`shared`/`infrastructure`/`voice`/`schedules`/`client_cli` surfaces.
- **D7 — intentionally unlocalized text:** code blocks, inline code, terminal output, tabular elapsed times, protocol
  tokens, and platform/OS-provided strings stay English and are recorded explicitly in the guard's intentional-English
  list with a reason each.

Delivery constraint from the owner: **all of it lands in one pull request**, not a chain of pull requests. Commits
inside that branch may be staged per area.

Exclusions: no Arabic literal in hand-written Dart source (root contract), no daemon/protocol copy, no new locale.

## Gates

### G0 — Discovery
- [x] Build the sink scanner as a reusable Dart library under `client/tool/` (comment stripping, literal extraction,
      sink attribution, per-file counts, per-literal hits with line numbers).
- [x] Confirm the scan reproduces the issue's magnitude on this commit and list every affected file.
- [x] Read the owning contracts (`client/AGENTS.md`, `docs/technical/client_multilanguage.md`,
      `docs/qa_maintenance/task95-remaining-ui-strings.md`).

### G1 — Guard, ratchet, and generator
- [x] `client/test/guards/no_hardcoded_ui_strings_guard_test.dart` fails on a new literal, on an increased per-file
      count, on a stale allowlist entry, and on new text introduced into a non-allowlisted file.
- [x] Allowlist contains every currently offending file at its measured count; the intentional-English list carries a
      reason per entry.
- [x] The guard message tells the contributor how to fix the failure (add an ARB key, or record an intentional entry).
- [x] `client/tool/l10n_inventory.dart` regenerates `docs/qa_maintenance/task95-remaining-ui-strings.md` from the guard
      data, and a test asserts the committed document matches the generated output.
- [ ] A deliberately added hard-coded string fails the guard locally (demonstrated before delivery).

### G2 — Locale-aware date and time
- [x] One shared formatter resolves the active locale itself and keeps the contextless path usable.
- [x] The five raw `DateFormat` call sites route through it; no `DateFormat` remains outside the formatter.

### G3 — provider_setup
- [x] Every UI literal in `features/provider_setup` resolves through ARB keys in `app_en.arb` + `app_ar.arb`.
- [x] Area tests updated and green in both locales.

### G4 — settings
- [ ] Every UI literal in `features/settings` localized; ARB parity preserved; area tests green.

### G5 — mcp
- [ ] Every UI literal in `features/mcp` localized; area tests green.

### G6 — conversations
- [ ] Every UI literal in `features/conversations` localized; area tests green.

### G7 — devices, auth, home
- [ ] Every UI literal in `features/devices`, `features/auth`, `features/home` localized; area tests green.

### G8 — remaining surfaces
- [ ] UI-bearing literals in `core`, `shared`, `infrastructure`, `features/voice`, `features/schedules`,
      `features/client_cli` localized or recorded as intentional English with a reason.

### G9 — Inventory, docs, and final verification
- [ ] Regenerated inventory matches the guard; its scan scope covers all of `client/lib`.
- [ ] `docs/technical/client_multilanguage.md` documents the guard, the ratchet, the generated inventory, and the
      date/time helper.
- [ ] `client/AGENTS.md` updated only where a durable law changed.
- [ ] `fvm flutter analyze`, guard tests, focused area tests, and the full fast Client suite pass.
- [ ] `graphify update .` run after the code changes.

## Acceptance Criteria

- [ ] Given a newly added `Text('New thing')` in `client/lib`, when the guard test runs, then it fails and names the
      file, the line, and the fix.
- [ ] Given the same string authored as an ARB key, when the guard test runs, then it passes.
- [ ] Given a per-file count above its allowlisted number, then the guard fails; allowlisted numbers only decrease.
- [ ] Given the Client running in `ar`, then no interface surface renders an English sentence from the scanned sinks,
      and dates/times render Arabic month and weekday names.
- [ ] Given the regenerated inventory, then it matches the guard data exactly and covers all of `client/lib`.
- [ ] Given `en`, the interface renders the same copy as before for every migrated surface (no placeholder or lost
      string).

## Definition of Done

- [ ] `fvm flutter analyze` clean.
- [ ] `fvm flutter test test/guards/` green; the new guard demonstrated failing on an injected literal.
- [ ] Focused tests for each migrated area, plus the full fast suite.
- [ ] Widget coverage renders one migrated area in both locales, including RTL, and asserts a locale-formatted date.
- [ ] Docs updated per G9; graph refreshed.
- [ ] No commit/push/PR without explicit user permission.

## Current Status

- Gate: G7 (conversations and remaining surfaces) — settings, mcp, and devices are complete and committed
- Baseline: 290 literals in 67 files (from 657 in 119 at discovery)
- Scanner coverage widened during the mcp pass: `hint` joined the text-bearing argument sinks and `decoration:` no
  longer exempts `InputDecoration` copy, so form hints and labels are counted from then on
- Localized to zero: `provider_setup`, `settings`, `mcp`, `devices` (including the install flow, whose failure copy is
  now a localized sentence instead of the data-layer diagnostic)
- Remaining work: conversations, auth/home, and the remaining core/shared/infrastructure surfaces, plus the final
  documentation and full-suite proof
