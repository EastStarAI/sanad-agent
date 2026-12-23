---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 160
estimate_time: "35m"
estimate_rationale: "S by extending the existing ConnectorFailureCopy mapping, ARB entries, and timeout error code on DeviceCommandClient; weight 2 by EN/AR widget tests across timeout, auth_state, transport, and unknown codes."
---

# 734 — Localize raw texts in the connector form (card 329)

## Goal

Replace raw technical strings in the custom-server / connector form and its
inspection review card with localized English and Arabic copy through the
existing `ConnectorFailureCopy` mapping, falling back to the general sentence
for unknown codes and never showing raw exceptions or enum values.

## Locked decisions and scope

1. `DeviceCommandClient.requestViaEndpoint` (`client/lib/features/devices/data/device_command_client.dart:120`)
   throws `DeviceCommandException(..., code: 'timeout', command: command)` on
   `TimeoutException`. Because `DeviceCommandException extends StateError`,
   existing `on StateError` catches and `isA<StateError>()` checks remain valid.
2. `SecretsClient` and `SchedulesClient` preserve `deviceUnavailable` when
   `error.code == 'timeout'` instead of classifying it as `unknown`.
3. Reuse `ConnectorFailureCopy` (`client/lib/features/mcp/presentation/widgets/connector_failure_copy.dart`)
   with no new mapping pattern:
   - `connectFailureMessage` maps `'timeout'` to `mcpServerTimedOut`.
   - `inspectionFailureMessage(String? code)` maps `'timeout'` to
     `mcpServerTimedOut`, `'connector_authorization_unavailable'` to
     `connectorsErrorAuthorizationUnavailable`, and any unknown/null code to
     `mcpConnectionFailed`.
   - `mcpAuthStateLabel(String? state)` maps `not_required`, `approved`,
     `authorization_required`, and `error` to localized labels, and unknown
     values to `mcpUnknown`.
   - `mcpAuthTypeLabel(McpAuthType)` and `mcpTransportLabel(McpTransportType?)`
     localize every authentication and transport dropdown/review value
     (`null` -> `mcpUnknown`).
   - `mcpOAuthStatusLabel(McpOAuthStatus)` localizes the in-form OAuth status
     tile instead of rendering `status.name`.
4. `McpServerInspection` gains optional `errorCode` (parsed from `error_code`).
   `McpInspectionReview` renders `inspectionFailureMessage(result.errorCode)`
   for non-sign-in failures instead of raw `result.error`, and localizes both
   transport and authentication detail rows.
5. `AddMcpServerScreen` renders `_test()` failures (including timeout) in the
   inspection area with retry enabled, maps `_authorizeOAuth()`, `_cancelOAuth()`,
   `_save()`, `_import()`, and the OAuth status tile through
   `ConnectorFailureCopy` / l10n, and handles an unlaunchable authorization URL
   with `mcpCouldNotOpenAuthUrl` directly instead of `error.toString()`.
6. `McpServerManagementScreen` replaces raw `error.toString()` / `result.error`
   in its card error line and toasts with `inspectionFailureMessage`, and
   `McpServerCard` localizes `authType`.
7. `McpServerFormFields` localizes Transport and Authentication dropdown labels.
8. Audit of other screens consuming `DeviceCommandClient`:
   - `capabilities_tools_tab.dart` (`_writeFailureMessage`, `_grantFailureMessage`): already localized.
   - `skills_page.dart` (`_failureMessage`): already localized; line 156 (`snapshot.error.toString()`) still displays raw errors on initial load (out of scope, reported for follow-up).
   - `workspace_security_card.dart` (`_reason`): line 126 returns `StateError.message` (out of scope, reported for follow-up).
   - `connectors_tab_screen.dart`: already maps through `ConnectorFailureCopy` (`timeout` now maps to `mcpServerTimedOut`).
   - `session_workspace_coordinator.dart`: maps to typed `WorkspacePolicyChangeFailure` (no raw text).
   - `mcp_advanced_json_dialog.dart`: lines 96/120 show `value.toString()` (out of scope, noted).
9. Out of scope: Agent-side token refresh (`fix/335-refresh-owner`).

## Gates

### G0 — Task file
- [x] Confirm plan number 734 is free on `main` and in all worktrees/branches.
- [x] Write this task file before code edits.

### G1 — Red tests
- [x] Add failing tests for `DeviceCommandClient` timeout `code: 'timeout'`,
      `McpInspectionReview` localized auth_state / transport / unknown / timeout
      values in EN and AR, `AddMcpServerScreen` timeout rendering in EN and AR
      with no raw `Bad state:` / `inspect_mcp_server` / `not_required`, and
      `McpServerManagementScreen` timeout error card text.
- [x] Record the failing test run output before production edits.

Evidence: Before production edits (after `fvm flutter gen-l10n`), 6 test files ran with 7 failures (`+62 -7`, 13s): `device_command_client_test.dart`, `secrets_client_test.dart`, `schedules_client_test.dart`, both tests in `mcp_inspection_review_test.dart`, the timeout test in `mcp_server_form_test.dart`, and the timeout test in `mcp_server_management_screen_test.dart` (raw `Bad state:` / `not_required` / `unknown` mapping).

### G2 — Minimal fix and docs
- [x] Update `device_command_client.dart`, `secrets_client.dart`,
      `schedules_client.dart`, `app_en.arb`, `app_ar.arb` (and run
      `fvm flutter gen-l10n`).
- [x] Update `mcp_runtime_models.dart`, `connector_failure_copy.dart`,
      `mcp_inspection_review.dart`, `mcp_server_form_fields.dart`,
      `add_mcp_server_screen.dart`, `mcp_server_management_screen.dart`, and
      `mcp_server_card.dart`.
- [x] Update `client/lib/features/mcp/AGENTS.md` to record the localized
      inspection/timeout contract.

### G3 — Verification and landing checks
- [x] Run focused tests with durations, `fvm flutter analyze`, and
      `client/test/guards` (`TMPDIR=/Volumes/Storage/development/.tmp-tests`).
- [x] Run `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and
      `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main`.
- [x] Local commits only; no push, no runtime, no attribution lines.

Evidence: `fvm flutter analyze` clean (8.2s); 8 focused test files 125 passed (20s); `client/test/guards` 32 passed (14s); `check_plan_numbers.rb` and `check_done_gates.rb main` exited 0.

## Acceptance Criteria

- [x] A timeout from `DeviceCommandClient` carries `code: 'timeout'` and
      still satisfies `isA<StateError>()`.
- [x] In both English and Arabic, an inspection timeout renders one localized
      line telling the user the server did not respond in time and to try again,
      with no `Bad state:` or `inspect_mcp_server` text.
- [x] Every `auth_state` (`not_required`, `approved`, `authorization_required`,
      `error`), every `McpAuthType`, and every `McpTransportType` (plus `null`)
      renders localized in both English and Arabic, and unknown codes show the
      general localized fallback (`mcpUnknown` / `mcpConnectionFailed`).
- [x] `SecretsClient` and `SchedulesClient` keep returning `deviceUnavailable`
      on command timeout.

## Definition of Done

- [x] Focused tests, analyzer, and `client/test/guards` pass with durations.
- [x] `client/lib/features/mcp/AGENTS.md` updated.
- [x] Task plan stays in `docs/plans/tasks/` for coordinator landing/move.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 6.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-329-form-texts] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 6.1 | 2.9 | seat wait | route terminal-only |
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 18.7 | 8.6 | provider limit or slowness, seat wait, unclassified | cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 0.8m; seat wait 7.6m; unclassified 0.2m |
| reviewer r1 [review-329-form-texts-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 4.2 | 0.3 | provider limit or slowness, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; unclassified 0m |

Estimate vs actual: time 35m vs 47.8m wall; lines 160 vs 872; weight 2 vs -; review rounds 2
