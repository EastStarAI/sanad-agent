---
title: Client Multilingual Interface (English / Arabic)
description: "English/Arabic localization architecture, `gen_l10n` scaffolding, locale ownership (`LocaleCubit`), RTL rules, and the remaining-string coverage report."
area: technical
status: current
task: 95
---

# Client Multilingual Interface

## Overview
The Sanad Client renders its interface in the user's chosen language. Launch locales: `en` (default, LTR) and `ar` (RTL). The localization stays in the Flutter presentation layer only; agent daemon protocol strings and logs are untouched.

## Architecture
- **CodeGen:** `client/l10n.yaml` points `gen_l10n` at `client/lib/l10n/*.arb`. `app_localizations*.dart` under `lib/l10n/` is generated build output and git-ignored.
- **English source of truth:** every key is authored in `app_en.arb` first. `app_ar.arb` mirrors it 1:1. A test locks parity by inspecting the `.arb` files directly (see `client/test/core/locale_cubit_test.dart`).
- **Locale state:** `LocaleCubit` (`client/lib/core/presentation/bloc/locale/locale_cubit.dart`) owns the runtime locale.
  - Persistence key: SharedPreferences `app_locale` (inside the home-derived preference isolation boundary).
  - Unknown stored codes silently reset to `en` — one applicative crash may not come back from locale parsing (`settings_pages/general_page.dart` runs the same silent-fallback rule as the rest of the app).
  - `supportedLocales = [en, ar]`; `MaterialApp.router` receives `localizationsDelegates` + the cubit's locale and rebuilds on change (hot switch, no restart).
- **Language switch UI:** Settings → General → "Language" segmented button (`key: language_selector`). Arabic has a native label (العربية) so the option is readable in both directions; RTL flip comes free from `Directionality`.
- **Time strings:** `formatCompactRelativeTime` accepts `localeOverride` when a `BuildContext` is available (`Localizations.maybeLocaleOf(context)`); contextless callers resolve the app locale via the shared binding.

## RTL Behavior
- `Directionality` flips automatically from the locale; the workspace sidebar orders through `Row` (automatic mirror), and mirrored overlays use `PositionedDirectional` rather than fixed `left`/`right`.
- **Sidebar Resizing:** Drag-delta (`details.delta.dx`) is inverted in RTL so dragging left widens the right-docked sidebar, and the resize handle translate offset flips horizontally.
- **Toasts:** `ToastUtils` reads ambient `Directionality.of(context)` and flips alignment to `topLeft` on desktop with `TextDirection.rtl`.
- **Mobile Header:** `ConversationAppBar` mobile/narrow layout never forces a `Directionality`; it inherits the ambient locale direction so header actions land on the leading side and titles use `TextAlign.start`. Window chrome geometry stays physical in both directions: the macOS title-bar bleed and traffic-light reserve (`SidebarBreakpoints.macOSTrafficLightsLeadingInset`) stay on the physical left and the window edge inset (`SidebarBreakpoints.macOSWindowEdgeInset`) stays on the physical right. A mirrored macOS compact header carries its actions on that physical right edge, so it uses the small leading inset there (4) and lands the menu about 17pt from the window edge instead of the 29pt the trailing content inset produces. Every other platform uses directional card padding (`start` 4 / `end` 16 on mobile), so the menu keeps the same small leading inset in both languages; the resolved padding lives in `ConversationAppBar.contentPaddingFor`. The narrow context line under the title mirrors too: device operating-system icon (primary accent while connected, muted grey when disconnected, same colors as the sidebar device dropdown), device name, a direction-aware chevron, then the workspace name. Mirrored actions share that card content inset; a surface that places them without the app bar card (`NewChatView`, `HomeShellScaffold`) adds `ConversationHeaderActions.floatingLeadingInset(context)` to its `PositionedDirectional(start: ...)` so the menu never hugs the physical window edge.
- **Message Footers & Activity:** Footers and activity labels flow with ambient directionality; thinking preview direction is resolved dynamically via `TextUtils.getTextDirection`.
- **User Message Attachments:** Attachment-bearing user rows (pending steer and delivered) align by the message's resolved text direction rather than ambient UI direction: Arabic text and the attachment grid align right together, English align left together, and text-only rows keep their existing layout. Queued rows remain text-only previews.
- **Inline Code in RTL Messages:** `AppInlineCodeBuilder` keeps inline code inside the paragraph's own `TextSpan` flow using a padded highlight and the normal monospace code colors; Arabic-direction code follows the paragraph's RTL order while LTR code is isolated with LRI/PDI, and messages without RTL text keep the rounded `WidgetSpan` chip. Flutter 3.47 lays multiple `WidgetSpan` placeholders out in source order inside bidi paragraphs, which reorders chips in RTL text.
- **Tool Row Titles:** A one-line tool row keeps its localized word at the start side and renders an LTR detail in its own `TextUtils.getTextDirection` paragraph, so a closing question mark and the ellipsis stay after the detail's last visible word; Arabic details and the English interface keep the single-paragraph rendering.
- **Intentional LTR Preservations:** Code blocks (`AppCodeBlock`), inline code content (`AppInlineCodeBuilder`), terminal logs (`InstallationTerminalView`), tabular elapsed seconds, and macOS window control insets remain strictly LTR for developer clarity and platform convention.
- Session timeline, composer, and dialogs render via Material's built-in RTL resolution.
- Details of the RTL regression found during Task 95 live in the task plan (`docs/plans/tasks/95-client-multilanguage.md`).

## Adding a New Locale
1. Copy `app_en.arb` to `app_<code>.arb`, translate every key (no extras/omissions — the parity test fails otherwise).
2. Add the locale to `kSupportedLocales` in `locale_cubit.dart`.
3. `fvm flutter gen-l10n && fvm flutter analyze && fvm flutter test test/core/locale_cubit_test.dart`.
4. If the locale is RTL, no layout changes should be required — flag any surface that hardcodes `left:` in a mirrored context.

## Enforcement (Plan 463)

Localization is no longer a convention. Two pieces make it a checkable law:

- **The guard:** `client/test/guards/no_hardcoded_ui_strings_guard_test.dart` scans all authored files under
  `client/lib` (generated `client/lib/l10n/` output and `*.g.dart`/`*.freezed.dart` excluded) and attributes every
  string literal to the argument slot that renders it — a `Text(...)` or `SelectableText(...)` argument, a
  `ToastUtils.*` argument, or one of the text-bearing named arguments (`label`, `labelText`, `hint`, `hintText`,
  `helperText`, `semanticsLabel`, `title`, `subtitle`, `message`, `description`, `placeholder`, `tooltip`,
  `confirmButtonText`, `cancelButtonText`, `emptyLabel`, `errorText`). Form copy counts even when it sits inside an
  `InputDecoration`: a technical `decoration:` wrapper never hides the `labelText`/`hintText` a user reads.
- **The ratchet:** the guard carries a per-file allowlist of the literals that are still unlocalized. A number may
  only go down: the guard fails when a file exceeds its recorded count, when a new file contributes a literal with no
  entry, when an entry no longer matches the file (it must be lowered or deleted), and when the recorded number was
  raised instead of lowered. This mirrors `file_size_ratchet_guard_test.dart`, so the existing debt never blocks an
  unrelated pull request while new debt cannot land.
- **The escape hatch:** text that must stay English (code blocks, inline code, terminal output, tabular elapsed times,
  protocol tokens) is recorded in `intentionalEnglish` in `client/tool/l10n_literals.dart` with a reason, and the scan
  drops those hits. It is a documented exception list, not folklore.

The scan is syntax-light by design (no analyzer dependency). Its known limit is a literal moved into a variable far
from the widget that renders it; review and the exception list cover that gap.

## Generated Inventory

`docs/qa_maintenance/task95-remaining-ui-strings.md` is generated output, not a hand-maintained checklist. Run:

```bash
cd client && fvm dart run tool/l10n_inventory.dart --write
```

A guard test compares the committed document with the live scan, so the inventory cannot disagree with the code.
The same tool prints a TSV worksheet (`--tsv`) or per-file counts (`--counts`) for a migration pass.

## Dates and Times

`client/lib/core/presentation/utils/locale_date_time.dart` owns absolute date and time formatting. It resolves
`Localizations.localeOf(context)` itself (`formatLocaleDateTime`) and keeps a contextless variant
(`formatLocaleDateTimeForLocale`) for helpers below the widget boundary. The `DateFormat` pattern stays a per-call-site
decision; the locale never does. No raw `DateFormat` call site exists outside this helper.

## Remaining Coverage

Remaining unlocalized literals are exactly the entries of the guard's allowlist, and the generated inventory lists
them per file with line numbers. A migration pass localizes one area, lowers or deletes its allowlist entries, and
regenerates the inventory in the same pull request.

| Area | Literals |
| --- | --- |
| `features/provider_setup` | 0 |
| `features/settings` | 0 |
| `features/mcp` | 0 |
| `features/devices` | 0 |
| `features/conversations` | 0 |
| `features/home` | 0 |
| `features/schedules`, `features/auth`, `features/voice`, `features/dictation`, `features/client_cli` | 0 |
| `core`, `shared`, `infrastructure` | 0 |

Total across `client/lib`: 0 literals in 0 files, down from 657 in 119 at discovery. The ratchet map is empty, so any
new UI-sink literal fails the guard immediately; the only remaining entries are the reviewed `intentionalEnglish`
records (brand names, protocol tokens, placeholder titles, and data-layer diagnostics).

### Reusable composition helpers

`client/lib/features/conversations/presentation/utils/numbered_label.dart` owns the punctuation-only joins
(`numberedLabel`, `bulletLabel`, `labelledValue`, `percentLabel`) so a widget never assembles wording around a
translated label with a hard-coded separator.

### Data-layer diagnostics

Results and exceptions produced below the widget boundary (daemon controllers, verified installer transport) keep
English diagnostic text for logs and the debug console. That text is recorded in `intentionalEnglish` with the reason
"data-layer diagnostic", and the interactive surface that shows a failure renders its own localized sentence instead
of promoting the diagnostic to primary copy (`installation_terminal_view.dart`).

