---
base_branch: fix/771-background-card-answer
merge_into: fix/771-background-card-answer
plan: docs/plans/252-background-tools.md
size: S
weight: 2
estimate_lines: 50
estimate_time: 30m
estimate_rationale: "S by two small Client edits and focused tests; weight 2 by one live-only cloud boundary that this repo cannot inspect."
---

## Goal
On the phone, the Background tasks tab entry shows in the plus menu and the moved tool row's open icon opens the tab in the sheet for the same capability condition as on the desktop, without treating a missing `SessionCubit` or `DeviceCapabilitiesCubit` scope as "not supported".

## Root cause analysis (file:line)

A probe through the real phone composition (`AppRouter` -> `HomeScreen` -> `ConversationSidebarScope` -> `ConversationWorkspaceLayout` -> `_scopeSheetContent` -> `RightPanelSheetHost` -> `RightPanelSheet` -> `RightPanelTabStrip` -> `composeRightPanelTabRegistry` -> `backgroundTasksMenuEntry`, and `_MainContent` -> `RightPanelOpenIntent` -> `BackgroundToolControlsHost` -> `BrainActivityView` -> `EventTile` -> `BackgroundToolControls`) at `390x844` with `AppPlatform.overrideIsMobile = true` and `background_tools_v1` in `DeviceCapabilitiesCubit` returned:
`caps={shell_execute, system_ask_user, system_request_secret} chip=1 openIcon=1 menu(details=1, files=1, bg=1)`.

1. **Silent missing-scope fallback (proven in repo):** `client/lib/features/right_panel/presentation/tabs/background_tasks_menu_entry.dart:22-29` reads both `SessionCubit?` and `DeviceCapabilitiesCubit?` as nullable (`context.select<SessionCubit?, String?>`, `context.select<DeviceCapabilitiesCubit?, bool>`) and returns `false` when either scope is absent, making a missing scope look identical to an Agent that does not advertise `background_tools_v1`. Every sibling consumer in the panel composition (`right_panel_tab_registry_composition.dart:45-46,69-70`, `conversation_details_connector.dart:33,43,49`, `home_screen.dart:749`, `background_tool_controls.dart:70`) reads them as non-nullable.
2. **Phone tool-row overflow (proven in repo):** `client/lib/features/conversations/presentation/widgets/event_tile.dart:578` places the title, chevron, timer, `BackgroundToolBadge`, `BackgroundToolControls`, and error icon in one non-wrapping `Row`, which overflows by 49 px at 390 px width when a backgrounded call shows its chip, open icon, and cancel icon together.
3. **Why both controls were absent in live report C1 (live-only / outside this repo):** `RightPanelSheetHost` (`right_panel_sheet.dart:99-100`) and `ConversationWorkspaceLayout._scopeSheetContent` (`conversation_workspace_layout.dart:136-154`) **do** re-provide both cubits into the sheet route, and `RightPanelOpenIntent.openBackgroundTasks` (`home_screen.dart:944-949`) is **not** null when `DeviceCapabilitiesCubit.state.getForAgent(session.deviceId).backgroundCapableTools` is non-empty. Both absent controls read that single lookup (`background_tasks_menu_entry.dart:27`, `home_screen.dart:751`, `background_tool_controls.dart:72`), while `BackgroundToolBadge` (`background_tool_controls.dart:195`) only reads `event.background != null`. On macOS the Client reads `capabilities` from `local_daemon_server_platform.dart:499-513` (same source as `/capabilities`); on iOS (cloud-only, `device_connection_coordinator.dart:301`) it queries `get_capabilities` over the Cloud Gateway (`device_capabilities_store.dart:101-104`), whose server code is outside this repository. Also note `client/lib/features/devices/domain/models/capability.dart:176` casts `json['capabilities'] as Map<String, dynamic>?`, and `device_capabilities_store.dart:107` swallows exceptions from that parse.

Out of scope: changing `stream_reveal_timeline_controller.dart`, `pending_card_lifecycle.dart`, or `conversation_state.dart` (owned by parallel `fix/774-waiting-row-reveal`); modifying the Cloud Gateway server (not in this workspace); starting any runtime or simulator; speculative parser changes without cloud payload evidence.

## Gates

### G0 - Root cause and task plan
- [x] Record file:line root causes separating proven repo defects from the live-only cloud capability path.

### G1 - Red tests through the real phone path and missing-scope boundary
- [x] Real phone composition test (`390x844`, `AppPlatform.overrideIsMobile = true`, `AppRouter` + `HomeScreen` + `ConversationWorkspaceLayout` + `RightPanelSheetHost` + `composeRightPanelTabRegistry` + `BackgroundToolControlsHost` + `EventTile`) checks the plus menu entry, the tool row open icon opening the Background tasks tab in the sheet, and zero layout overflow.
- [x] Missing-scope test proves `agentAdvertisesBackgroundTools` throws `ProviderNotFoundException` instead of returning `false` when `SessionCubit` or `DeviceCapabilitiesCubit` is absent.

### G2 - Fix
- [x] Read `SessionCubit` and `DeviceCapabilitiesCubit` as non-nullable in `client/lib/features/right_panel/presentation/tabs/background_tasks_menu_entry.dart`, and pass explicit menu scopes in `right_panel_host_test.dart` / `right_panel_sheet_test.dart` where `buildTestRightPanelRegistry()` is used without scopes.
- [x] Wrap `BackgroundToolBadge` and `BackgroundToolControls` in `client/lib/features/conversations/presentation/widgets/event_tile.dart:578` so a narrow phone row never overflows while wide rows keep their single-line layout.

### G3 - Verification and archive
- [x] `fvm flutter analyze` clean in `client/` (13.1s).
- [x] `sanad-dev test test/guards` passes in `client/` (32/32, 13.2s, log `1798060622998-50605-d905c.log`).
- [x] Focused tests pass through `sanad-dev test` (68/68, 21.0s, log `1798060593516-50194-d768f.log`).
- [x] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main` exit 0.
- [x] Move task file to `docs/plans/tasks/done/776-phone-background-tab.md` and add its `docs/llms.txt` line.

## Acceptance Criteria
- [x] On the real phone composition (`390x844`, `AppPlatform.overrideIsMobile = true`) with `background_tools_v1` advertised for `session.deviceId`, the plus menu lists Background tasks third, the tool row shows `tool_open_background_tasks_*` with no overflow, and tapping it opens the Background tasks tab in the phone sheet.
- [x] Outside `SessionCubit` or `DeviceCapabilitiesCubit`, `agentAdvertisesBackgroundTools` fails loudly (`ProviderNotFoundException`) instead of returning `false`.
- [x] Existing desktop and phone right-panel host/sheet tests keep passing with explicit scopes.

## Definition of Done
- [x] Analyzer, guards, focused tests, and CI plan scripts pass.
- [x] Local commits only, no push, no PR, no attribution lines.
- [x] Live-only cloud capability checks recorded in the final report.
- [x] Task plan moved to `docs/plans/tasks/done/776-phone-background-tab.md` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
