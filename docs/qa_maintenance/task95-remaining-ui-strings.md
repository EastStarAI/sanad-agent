---
title: "Remaining Hard-Coded UI Strings"
description: "Generated inventory of hard-coded user-visible Client literals, produced from the localization guard scan over all of client/lib."
generated_by: "client/tool/l10n_inventory.dart --write"
---

# Remaining Hard-Coded UI Strings

This document is generated. Do not edit it by hand: run `fvm dart run tool/l10n_inventory.dart --write` from `client/` after a localization pass, and a guard test fails when the committed file differs from the scan.

Scope: every authored Dart file under `client/lib` except the generated output in `client/lib/l10n/`. A literal is counted once per occurrence in a UI sink (`Text`, `SelectableText`, `ToastUtils.*`, and the text-bearing named arguments listed in `client/tool/l10n_literals.dart`).

Total literals: 495

Affected files: 93

## Files

- `lib/features/settings/presentation/widgets/settings_pages/device_overview_page.dart` (35)
- `lib/features/settings/presentation/widgets/sessions_devices_page.dart` (21)
- `lib/features/mcp/presentation/widgets/mcp_server_form_fields.dart` (21)
- `lib/features/conversations/presentation/widgets/user_message_tile.dart` (19)
- `lib/features/devices/presentation/widgets/onboarding_setup_choices.dart` (16)
- `lib/features/settings/presentation/widgets/settings_pages/workspace_page.dart` (15)
- `lib/features/conversations/presentation/widgets/tools/file_tool_tile.dart` (14)
- `lib/features/conversations/presentation/widgets/conversation_input/clarifying_question_card.dart` (13)
- `lib/features/conversations/presentation/widgets/sidebar/sidebar_conversation_row.dart` (12)
- `lib/features/conversations/presentation/widgets/conversation_input/model_picker_dialog.dart` (11)
- `lib/features/conversations/presentation/widgets/event_tile.dart` (10)
- `lib/features/devices/presentation/screens/add_device_screen.dart` (10)
- `lib/features/mcp/presentation/screens/add_mcp_server_screen.dart` (10)
- `lib/features/auth/presentation/widgets/device_login_challenge_overlay.dart` (9)
- `lib/infrastructure/local_tools/tool_approval_service.dart` (9)
- `lib/features/conversations/presentation/widgets/conversation_input/permission_request_card.dart` (9)
- `lib/infrastructure/platform/tray_menu_builder.dart` (9)
- `lib/features/conversations/presentation/widgets/conversation_input/composer_send_stop_button.dart` (8)
- `lib/features/conversations/presentation/widgets/sidebar/sidebar_workspace_group_tile.dart` (8)
- `lib/features/settings/presentation/widgets/settings_pages/general_page.dart` (8)
- `lib/features/mcp/presentation/screens/mcp_server_management_screen.dart` (8)
- `lib/features/settings/presentation/widgets/settings_pages/agent_restart_confirmation_dialog.dart` (7)
- `lib/features/conversations/presentation/widgets/user_attachment_grid.dart` (7)
- `lib/features/conversations/presentation/widgets/tools/web_tool_tile.dart` (7)
- `lib/features/devices/data/daemon/verified_agent_bootstrap_installer.dart` (7)
- `lib/features/home/presentation/screens/home_screen.dart` (7)
- `lib/features/conversations/presentation/widgets/tools/memory_tool_tile.dart` (6)
- `lib/features/mcp/presentation/widgets/mcp_inspection_review.dart` (6)
- `lib/features/mcp/presentation/widgets/mcp_server_card.dart` (6)
- `lib/features/conversations/presentation/widgets/sidebar/sidebar_device_header_bar.dart` (6)
- `lib/features/settings/presentation/screens/settings_screen.dart` (6)
- `lib/features/conversations/presentation/widgets/conversation_input/conversation_context_chips.dart` (5)
- `lib/features/conversations/presentation/widgets/tools/generic_tool_tile.dart` (5)
- `lib/features/conversations/presentation/widgets/tools/terminal_tool_tile.dart` (5)
- `lib/features/conversations/presentation/widgets/tools/view_image_tool_card.dart` (5)
- `lib/features/conversations/presentation/widgets/turn_replay_confirmation_dialog.dart` (5)
- `lib/features/devices/presentation/widgets/device_install_guide.dart` (5)
- `lib/features/conversations/presentation/widgets/conversation_input/runtime_notice_card.dart` (5)
- `lib/features/conversations/presentation/widgets/conversation_activity_tile.dart` (5)
- `lib/features/settings/presentation/widgets/settings_pages/providers_page.dart` (4)
- `lib/features/settings/presentation/widgets/workspace_security_card.dart` (4)
- `lib/core/presentation/screens/not_found_screen.dart` (4)
- `lib/features/devices/presentation/widgets/gateway_connection_indicator.dart` (4)
- `lib/features/conversations/presentation/widgets/conversation_input/queued_messages_box.dart` (4)
- `lib/features/settings/presentation/widgets/settings_pages/device_rename_dialog.dart` (4)
- `lib/features/home/presentation/widgets/status_bar.dart` (4)
- `lib/features/auth/presentation/screens/splash_screen.dart` (4)
- `lib/features/conversations/presentation/widgets/conversation_input/composer_workspace_chip.dart` (4)
- `lib/shared/widgets/copy_button.dart` (4)
- `lib/features/mcp/presentation/widgets/mcp_advanced_json_dialog.dart` (3)
- `lib/infrastructure/platform/auto_update_service.dart` (3)
- `lib/features/devices/data/daemon/standalone_daemon_controller.dart` (3)
- `lib/features/conversations/presentation/widgets/tools/tool_group_tile.dart` (3)
- `lib/features/settings/presentation/widgets/settings_pages/skills_page.dart` (3)
- `lib/features/conversations/presentation/widgets/conversation_input/provider_selection_dialog.dart` (3)
- `lib/features/conversations/presentation/widgets/conversation_header_actions.dart` (3)
- `lib/features/client_cli/presentation/widgets/client_cli_approval_overlay.dart` (3)
- `lib/features/conversations/presentation/widgets/conversation_input/composer_attachment_rail.dart` (3)
- `lib/features/conversations/presentation/widgets/device_session_selector.dart` (2)
- `lib/features/conversations/presentation/widgets/sidebar/sidebar_sections.dart` (2)
- `lib/features/home/presentation/widgets/conversation_workspace_layout.dart` (2)
- `lib/features/conversations/presentation/widgets/tools/skill_load_tool_tile.dart` (2)
- `lib/features/conversations/presentation/widgets/conversation_app_bar.dart` (2)
- `lib/features/schedules/presentation/widgets/schedule_row.dart` (2)
- `lib/features/schedules/presentation/widgets/schedule_run_history_tab.dart` (2)
- `lib/features/dictation/presentation/widgets/dictation_model_sheet.dart` (2)
- `lib/features/devices/data/daemon/source_daemon_controller.dart` (2)
- `lib/features/conversations/presentation/widgets/sidebar/device_workspace_sidebar.dart` (2)
- `lib/features/voice/presentation/widgets/voice_stream_panel.dart` (2)
- `lib/features/devices/presentation/widgets/debug_console.dart` (2)
- `lib/features/conversations/presentation/widgets/conversation_input/composer_container.dart` (2)
- `lib/features/devices/presentation/widgets/installation_terminal_view.dart` (1)
- `lib/features/conversations/presentation/widgets/compaction_event_tile.dart` (1)
- `lib/features/conversations/presentation/widgets/tools/diff/diff_block_view.dart` (1)
- `lib/features/home/presentation/widgets/mobile_app_bar.dart` (1)
- `lib/features/conversations/presentation/widgets/conversation_input/composer_workspace_warning.dart` (1)
- `lib/features/conversations/presentation/widgets/conversation_input/context_usage_indicator.dart` (1)
- `lib/features/conversations/presentation/widgets/conversation_activity_bar.dart` (1)
- `lib/features/auth/presentation/widgets/user_profile_tile.dart` (1)
- `lib/features/conversations/presentation/widgets/conversation_input/permission_request_presentation.dart` (1)
- `lib/features/schedules/presentation/widgets/schedule_editor_sheet.dart` (1)
- `lib/core/presentation/widgets/app_progress_indicator.dart` (1)
- `lib/features/settings/presentation/widgets/settings_navigation.dart` (1)
- `lib/features/conversations/data/transport/command_response_errors.dart` (1)
- `lib/features/conversations/domain/models/session.dart` (1)
- `lib/features/devices/data/daemon/local_daemon_controller.dart` (1)
- `lib/core/presentation/app/app_shell.dart` (1)
- `lib/features/conversations/presentation/bloc/session_cubit.dart` (1)
- `lib/features/devices/presentation/screens/onboarding_setup_screen.dart` (1)
- `lib/features/conversations/presentation/bloc/session_messages_cubit.dart` (1)
- `lib/infrastructure/platform/window_manager_service.dart` (1)
- `lib/shared/widgets/app_window_title_bar.dart` (1)
- `lib/features/conversations/presentation/widgets/conversation_fork_event_tile.dart` (1)

## Literals

### `lib/features/settings/presentation/widgets/settings_pages/device_overview_page.dart`

- :130 `Update agent` (Text)
- :132 `Install version ${check!.availableVersion} on ${widget.device.name}?` (Text)
- :133 `The agent will wait for a safe checkpoint, then the connection will drop until it comes back online.` (Text)
- :139 `Cancel` (Text)
- :144 `Update` (Text)
- :264 `Device overview and runtime preferences.` (subtitle:)
- :284 `${widget.device.isOnline ?` (Text)
- :284 `} · ${route == ConnectionScope.local ?` (Text)
- :289 `Active` (Text)
- :294 `Set as active` (Text)
- :299 `Device ID` (label:)
- :303 `Agent version` (label:)
- :307 `Current route` (label:)
- :331 `Check for updates` (Text)
- :337 `Update agent` (Text)
- :343 `Restart agent` (Text)
- :358 `Retry` (Text)
- :369 `Cloud Connection` (Text)
- :372 `Managed by the process environment.` (Text)
- :373 `Allow this agent to connect through Sanad Gateway. Changing this restarts the agent.` (Text)
- :382 `Computer Use` (Text)
- :385 `OS permissions are granted.` (Text)
- :386 `Accessibility and screen-recording permissions are required.` (Text)
- :400 `Web Search` (Text)
- :423 `DuckDuckGo` (Text)
- :424 `Serper` (Text)
- :458 `Clear key` (Text)
- :468 `Save key` (Text)
- :491 `Danger zone` (Text)
- :498 `Remove this device from your Sanad account.` (Text)
- :502 `Remove device` (Text)
- :515 `Remove device?` (Text)
- :517 `${widget.device.name} will be removed from your account.` (Text)
- :522 `Cancel` (Text)
- :526 `Remove` (Text)

### `lib/features/settings/presentation/widgets/sessions_devices_page.dart`

- :45 `No sessions are available.` (message:)
- :48 `Retry` (Text)
- :57 `Sessions & Devices` (Text)
- :59 `Review signed-in Sanad Clients and connected Agent devices.` (Text)
- :63 `Sanad Cloud is unavailable. Showing the last synchronized snapshot.` (Text)
- :72 `Client Sessions` (title:)
- :83 `Connected Agents` (title:)
- :114 `Sign out this Client?` (Text)
- :114 `Revoke access?` (Text)
- :117 `This will sign out the current Client.` (Text)
- :118 `This Client or Agent will lose access until it is authorized again.` (Text)
- :124 `Cancel` (Text)
- :129 `Sign out` (Text)
- :129 `Revoke` (Text)
- :170 `$clientLabel${principal.isCurrent ?` (Text)
- :173 `Sanad $version` (Text)
- :184 `Sign out current Client` (tooltip:)
- :184 `Revoke Client session` (tooltip:)
- :225 `Open Agent overview` (tooltip:)
- :232 `Revoke Agent device` (tooltip:)
- :256 `Connection status: $label` (label:)

### `lib/features/mcp/presentation/widgets/mcp_server_form_fields.dart`

- :145 `Connection` (Text)
- :150 `Configure how Sanad connects to this remote MCP server.` (Text)
- :183 `Credentials` (Text)
- :188 `Select and configure credentials for this server.` (Text)
- :247 `Headers` (Text)
- :255 `Add header` (Text)
- :263 `Local Command` (Text)
- :268 `Specify the executable command to run locally.` (Text)
- :287 `Arguments` (Text)
- :289 `Command line arguments passed to the process.` (Text)
- :296 `Paste` (Text)
- :317 `Remove argument` (tooltip:)
- :330 `Add argument` (Text)
- :334 `Environment variables` (Text)
- :336 `Set environment variables for the subprocess.` (Text)
- :344 `Add variable` (Text)
- :380 `Secret value` (tooltip:)
- :380 `Visible value` (tooltip:)
- :385 `Remove row` (tooltip:)
- :415 `$label configured` (Text)
- :416 `Remove` (Text)

### `lib/features/conversations/presentation/widgets/user_message_tile.dart`

- :262 `See less` (Text)
- :262 `Read more` (Text)
- :307 `Pending` (Text)
- :323 `Delete pending message` (label:)
- :325 `Delete pending message` (tooltip:)
- :344 `Edit message` (label:)
- :347 `Edit message` (tooltip:)
- :361 `Retry message` (label:)
- :364 `Retry message` (tooltip:)
- :446 `Send` (Text)
- :452 `Cancel` (Text)
- :470 `${attachment.isExisting ?` (label:)
- :470 `} attachment ${attachment.name}` (label:)
- :501 `Failed` (Text)
- :503 `Ready · existing` (Text)
- :504 `Ready · new` (Text)
- :515 `Retry attachment` (tooltip:)
- :528 `Remove attachment` (tooltip:)
- :544 `Add` (Text)

### `lib/features/devices/presentation/widgets/onboarding_setup_choices.dart`

- :100 `Checking for your devices…` (Text)
- :110 `Loading your connected Sanad Agents.` (Text)
- :149 `Couldn\u2019t load your devices` (Text)
- :176 `Retry` (Text)
- :184 `Add a Remote Device` (Text)
- :216 `Sanad Agent` (Text)
- :252 `Set up Sanad Agent on this computer. No account is required.` (Text)
- :296 `Run Sanad Locally` (Text)
- :304 `Install Sanad Agent as a background service on this computer.` (Text)
- :322 `or` (Text)
- :378 `No devices connected` (Text)
- :378 `Connect to Sanad Agent` (Text)
- :389 `Install Sanad Agent on a computer or server to access it from this device.` (Text)
- :390 `Sign in to access Sanad Agent on your computers and servers.` (Text)
- :403 `Add a Remote Device` (Text)
- :403 `Sign In` (Text)

### `lib/features/settings/presentation/widgets/settings_pages/workspace_page.dart`

- :83 `Workspace Overview` (title:)
- :84 `Configuration scope on ${device.name}.` (subtitle:)
- :91 `Name` (label:)
- :92 `Path` (label:)
- :94 `Status` (label:)
- :97 `Trust` (label:)
- :106 `Rename Workspace` (Text)
- :115 `Change Path` (Text)
- :156 `Remove workspace?` (Text)
- :158 `This removes only the workspace record from Sanad. The folder and` (Text)
- :159 `its files will not be deleted, and existing conversations will` (Text)
- :160 `remain in the database.` (Text)
- :165 `Cancel` (Text)
- :170 `Remove workspace` (Text)
- :186 `Remove workspace` (Text)

### `lib/features/conversations/presentation/widgets/tools/file_tool_tile.dart`

- :220 `File Operation Failed` (Text)
- :231 `Unknown error occurred.` (Text)
- :273 `Directory Listing` (Text)
- :372 `Raw` (Text)
- :376 `MD` (Text)
- :549 `Changes applied:` (Text)
- :566 `File Content:` (Text)
- :582 `File size: $length characters.` (Text)
- :650 `File Changes (Diff):` (Text)
- :706 `Matching Files (${files.length}):` (Text)
- :716 `No matching files found.` (Text)
- :797 `Matching Lines (${matches.length}):` (Text)
- :807 `No matches found.` (Text)
- :878 `Output Result` (Text)

### `lib/features/conversations/presentation/widgets/conversation_input/clarifying_question_card.dart`

- :199 `Clarifying Question (${_currentQuestionIndex + 1} of ${questionsList.length})` (Text)
- :217 `Dismiss` (Text)
- :252 `1 ${options[0]}` (label:)
- :261 `2 ${options[1]}` (label:)
- :270 `3 ${options[2]}` (label:)
- :278 `${options.length + 1} Type custom answer...` (label:)
- :278 `Type custom answer...` (label:)
- :290 `${options.length + 2} Skip this question` (label:)
- :290 `Skip this question` (label:)
- :337 `Submit Custom Answer` (label:)
- :345 `Skip this question` (label:)
- :353 `Back to options` (label:)
- :367 `Back to previous question` (label:)

### `lib/features/conversations/presentation/widgets/sidebar/sidebar_conversation_row.dart`

- :161 `Conversation ${widget.session.title}` (label:)
- :331 `Rename` (Text)
- :340 `Delete` (Text)
- :368 `Rename Session` (Text)
- :377 `Cancel` (Text)
- :378 `Rename` (Text)
- :401 `Delete Session` (Text)
- :406 `Are you sure you want to delete "${session.title}"? This cannot be undone.` (Text)
- :414 `Cancel` (Text)
- :433 `Delete` (Text)
- :551 `Rename` (Text)
- :569 `Delete` (Text)

### `lib/features/conversations/presentation/widgets/conversation_input/model_picker_dialog.dart`

- :235 `Select Model` (Text)
- :241 `Refreshing models...` (tooltip:)
- :241 `Refresh models` (tooltip:)
- :258 `Configure providers` (tooltip:)
- :408 `No configured providers` (Text)
- :408 `No models match "$_query"` (Text)
- :536 `Load more ($moreCount more)` (Text)
- :575 `Show Less` (Text)
- :603 `Recently Used` (Text)
- :949 `Refresh usage` (tooltip:)
- :957 `$totalCount` (Text)

### `lib/features/conversations/presentation/widgets/event_tile.dart`

- :273 `Session route changed` (label:)
- :340 `تفكير` (label:)
- :340 `Thinking` (label:)
- :455 `• ${metaParts[i]}` (Text)
- :463 `Fork` (label:)
- :466 `Fork` (tooltip:)
- :603 `0s` (Text)
- :618 `0s` (Text)
- :698 `Waiting for your answer` (label:)
- :698 `Waiting for permission` (label:)

### `lib/features/devices/presentation/screens/add_device_screen.dart`

- :83 `Back` (tooltip:)
- :95 `Add Host Device` (Text)
- :148 `Create a remote host device` (Text)
- :149 `Install and connect your device` (Text)
- :156 `Create a device record, then run the generated install command on your computer or server.` (Text)
- :157 `Run one of these commands on the target machine. Sanad will continue automatically when it connects.` (Text)
- :208 `Create Host Device` (Text)
- :238 `Device Created Successfully` (Text)
- :263 `Waiting for the device to come online...` (Text)
- :272 `Continue to Home` (Text)

### `lib/features/mcp/presentation/screens/add_mcp_server_screen.dart`

- :358 `Warning: $warning` (Text)
- :359 `Unsupported: $field` (Text)
- :367 `Cancel` (Text)
- :658 `Cancel` (Text)
- :681 `I understand this server can access data and perform actions.` (Text)
- :684 `Only enable tools and servers you trust.` (Text)
- :712 `Cancel` (Text)
- :724 `Saving…` (Text)
- :726 `Save changes` (Text)
- :727 `Add server` (Text)

### `lib/features/auth/presentation/widgets/device_login_challenge_overlay.dart`

- :94 `Complete sign in` (Text)
- :103 `Enter this code in the browser window.` (Text)
- :112 `Copy sign in code` (label:)
- :145 `Copy` (Text)
- :153 `Cancel` (Text)
- :173 `Authenticating…` (Text)
- :182 `Complete sign in on the portal page that opened.\n` (Text)
- :183 `If the browser failed to authenticate, cancel and try again.` (Text)
- :194 `Cancel login` (Text)

### `lib/infrastructure/local_tools/tool_approval_service.dart`

- :59 `Approve Shell Command` (Text)
- :67 `Sanad Agent wants to run a shell command in this workspace.` (Text)
- :75 `Workspace` (label:)
- :77 `Path` (label:)
- :79 `Command` (label:)
- :86 `Deny` (Text)
- :90 `Allow Once` (Text)
- :94 `Allow for Session` (Text)
- :98 `Always Allow in Workspace` (Text)

### `lib/features/conversations/presentation/widgets/conversation_input/permission_request_card.dart`

- :191 `1 Yes, allow this time` (label:)
- :191 `Yes, allow this time` (label:)
- :199 `2 Yes, allow for this session` (label:)
- :199 `Yes, allow for this session` (label:)
- :206 `3 Yes, always allow in this workspace` (label:)
- :206 `Yes, always allow in this workspace` (label:)
- :213 `4 No` (label:)
- :213 `No` (label:)
- :253 `Submit` (Text)

### `lib/infrastructure/platform/tray_menu_builder.dart`

- :51 `Show` (label:)
- :62 `No recent conversations` (label:)
- :79 `Agent: Running` (label:)
- :79 `Agent: Stopped` (label:)
- :83 `Restart Agent` (label:)
- :83 `Start Agent` (label:)
- :90 `Client CLI: Enabled` (label:)
- :90 `Client CLI: Disabled` (label:)
- :97 `Quit` (label:)

### `lib/features/conversations/presentation/widgets/conversation_input/composer_send_stop_button.dart`

- :127 `Press to stop` (message:)
- :158 `Stopping response` (tooltip:)
- :160 `Stop response` (tooltip:)
- :173 `Waiting for message acceptance` (tooltip:)
- :203 `Stop voice session` (tooltip:)
- :203 `Start voice session` (tooltip:)
- :242 `Press Enter to steer • Ctrl/Cmd+Enter to queue` (tooltip:)
- :244 `Send message` (tooltip:)

### `lib/features/conversations/presentation/widgets/sidebar/sidebar_workspace_group_tile.dart`

- :72 `Workspace available` (message:)
- :72 `Workspace folder is missing` (message:)
- :82 `Workspace` (Text)
- :98 `Workspace settings` (tooltip:)
- :111 `New conversation` (tooltip:)
- :111 `Reconnect the workspace folder first` (tooltip:)
- :330 `Showing cached conversations` (Text)
- :344 `Retry` (Text)

### `lib/features/settings/presentation/widgets/settings_pages/general_page.dart`

- :98 `JSON` (label:)
- :124 `JSON` (label:)
- :243 `English` (Text)
- :248 `العربية` (Text)
- :462 `System` (Text)
- :466 `Cairo` (Text)
- :470 `Inter` (Text)
- :474 `Roboto` (Text)

### `lib/features/mcp/presentation/screens/mcp_server_management_screen.dart`

- :416 `Add to ${_workspaceName ??` (Text)
- :537 `Device` (Text)
- :542 `Workspace` (Text)
- :561 `Workspace definitions override same-name device servers. Overridden device servers: ${_overriddenDeviceServers.join(` (Text)
- :570 `All` (Text)
- :571 `Stdio` (Text)
- :572 `Remote` (Text)
- :603 `MCP` (Text)

### `lib/features/settings/presentation/widgets/settings_pages/agent_restart_confirmation_dialog.dart`

- :22 `Restart agent` (Text)
- :24 `Restart $deviceName? Restart waits for a safe checkpoint. Force restart` (Text)
- :25 `may interrupt active work. The connection will drop until the agent` (Text)
- :26 `comes back online.` (Text)
- :38 `Cancel` (Text)
- :49 `Force restart` (Text)
- :58 `Restart` (Text)

### `lib/features/conversations/presentation/widgets/user_attachment_grid.dart`

- :188 `Open attached image ${widget.attachment.safeName}` (label:)
- :213 `Open attached file ${widget.attachment.safeName}` (label:)
- :213 `Attached file unavailable` (label:)
- :239 `Unavailable` (Text)
- :297 `Close` (Text)
- :306 `Attachment unavailable` (label:)
- :307 `Unavailable` (Text)

### `lib/features/conversations/presentation/widgets/tools/web_tool_tile.dart`

- :152 `Web operation failed.` (Text)
- :220 `Search Results` (Text)
- :311 `Fetched Pages` (Text)
- :321 `No fetch output available.` (Text)
- :372 `HTTP $code` (Text)
- :401 `Input Parameters` (Text)
- :416 `Output Result` (Text)

### `lib/features/devices/data/daemon/verified_agent_bootstrap_installer.dart`

- :159 `Release manifest ${manifest.version} does not match required agent $requested.` (message:)
- :183 `Agent download failed with HTTP ${response.statusCode}.` (message:)
- :208 `The downloaded agent failed platform trust verification (${trust.summary}).` (message:)
- :234 `Could not install the verified agent: $error` (message:)
- :242 `Agent download failed: $error` (message:)
- :280 `Manifest request failed with HTTP ${response.statusCode}.` (message:)
- :310 `Unable to fetch the release manifest: $error` (message:)

### `lib/features/home/presentation/screens/home_screen.dart`

- :87 `Loading...` (title:)
- :666 `Provider setup required` (Text)
- :676 `Close provider setup` (tooltip:)
- :682 `${device.name} does not have a ready provider yet. Configure one now, or skip and continue to Home.` (Text)
- :924 `Loading conversation…` (Text)
- :932 `Could not load this conversation.` (Text)
- :937 `Retry` (Text)

### `lib/features/conversations/presentation/widgets/tools/memory_tool_tile.dart`

- :100 `Target Text to ${action ==` (Text)
- :128 `replace` (Text)
- :128 `New Content:` (Text)
- :128 `Content:` (Text)
- :194 `Updating persistent $target ($action)...` (Text)
- :214 `Failed to perform memory operation.` (Text)

### `lib/features/mcp/presentation/widgets/mcp_inspection_review.dart`

- :38 `Connection succeeded` (Text)
- :38 `Connection failed` (Text)
- :42 `Transport: ${result.transport?.displayName ??` (Text)
- :43 `Authentication: ${result.authState}` (Text)
- :46 `Allowed tools` (Text)
- :93 `Test the server connection to discover available tools and verify communication.` (Text)

### `lib/features/mcp/presentation/widgets/mcp_server_card.dart`

- :95 `${isExpanded ? AppLocalizations.of(context)!.mcpCollapse : AppLocalizations.of(context)!.mcpExpand} ${server.name} details` (label:)
- :131 `${tools.length} tools` (label:)
- :134 `${server.disabledTools.length} disabled` (label:)
- :154 `${server.enabled ? AppLocalizations.of(context)!.mcpDisable : AppLocalizations.of(context)!.mcpEnable} ${server.name}` (label:)
- :211 `${server.isToolDisabled(tool.name) ? AppLocalizations.of(context)!.mcpEnable : AppLocalizations.of(context)!.mcpDisable} tool ${tool.name}` (label:)
- :287 `${server.name}, ${server.enabled ? AppLocalizations.of(context)!.mcpEnabled : AppLocalizations.of(context)!.mcpDisabled}, ${tools.length} tools` (label:)

### `lib/features/conversations/presentation/widgets/sidebar/sidebar_device_header_bar.dart`

- :41 `Device selector` (label:)
- :89 `Loading devices…` (Text)
- :101 `No devices` (Text)
- :117 `No devices` (Text)
- :228 `Device Settings` (Text)
- :273 `local` (Text)

### `lib/features/settings/presentation/screens/settings_screen.dart`

- :142 `Rename Workspace` (Text)
- :153 `Cancel` (Text)
- :157 `Rename` (Text)
- :295 `Settings` (Text)
- :299 `Back to conversations` (tooltip:)
- :311 `Open settings menu` (tooltip:)

### `lib/features/conversations/presentation/widgets/conversation_input/conversation_context_chips.dart`

- :163 `Select Device` (tooltip:)
- :194 `Select Device` (Text)
- :221 `local` (Text)
- :279 `local` (Text)
- :306 `Manage Agents` (Text)

### `lib/features/conversations/presentation/widgets/tools/generic_tool_tile.dart`

- :34 `Input Parameters` (Text)
- :64 `Output Result` (Text)
- :105 `Input Parameters` (Text)
- :142 `Executing tool...` (Text)
- :166 `Tool execution failed.` (Text)

### `lib/features/conversations/presentation/widgets/tools/terminal_tool_tile.dart`

- :77 `Directory: $cwd` (Text)
- :138 `STDERR:` (Text)
- :156 `No output returned.` (Text)
- :194 `Directory: $cwd` (Text)
- :250 `Executing terminal command...` (Text)

### `lib/features/conversations/presentation/widgets/tools/view_image_tool_card.dart`

- :128 `Executing tool...` (Text)
- :161 `Image Inspection Failed` (Text)
- :205 `Open View Image preview` (label:)
- :300 `View Image unavailable` (label:)
- :301 `Image unavailable` (Text)

### `lib/features/conversations/presentation/widgets/turn_replay_confirmation_dialog.dart`

- :29 `Edit and rerun this turn?` (Text)
- :29 `Retry this turn?` (Text)
- :30 `\n\n` (Text)
- :35 `Cancel` (Text)
- :40 `Continue` (Text)

### `lib/features/devices/presentation/widgets/device_install_guide.dart`

- :47 `macOS & Linux` (title:)
- :48 `Terminal` (subtitle:)
- :55 `Windows` (title:)
- :56 `PowerShell` (subtitle:)
- :86 `$title installation command` (label:)

### `lib/features/conversations/presentation/widgets/conversation_input/runtime_notice_card.dart`

- :163 `Continuing automatically in ${_formatDuration(_remaining!)}.` (Text)
- :170 `Limit: ${widget.notice.requestsPerMinuteLimit} requests/min.` (Text)
- :182 `Stop` (label:)
- :187 `Retry` (label:)
- :193 `Change Provider` (label:)

### `lib/features/conversations/presentation/widgets/conversation_activity_tile.dart`

- :142 `$displayLabel ${text.detail}` (label:)
- :220 `Thinking:` (label:)
- :231 `Running:` (label:)
- :236 `Running:` (label:)
- :242 `Working…` (label:)

### `lib/features/settings/presentation/widgets/settings_pages/providers_page.dart`

- :54 `Providers` (title:)
- :55 `Models, credentials, and recovery policy for ${widget.device.name}.` (subtitle:)
- :63 `Provider Auto Failover` (Text)
- :65 `Allow eligible provider instances to replace a failed provider. Per-provider preferences are preserved while this is off.` (Text)

### `lib/features/settings/presentation/widgets/workspace_security_card.dart`

- :176 `workspace_security_mode_direct` (label:)
- :187 `workspace_security_mode_protected` (label:)
- :220 `workspace_security_discovery_owner_only` (label:)
- :232 `workspace_security_discovery_disabled` (label:)

### `lib/core/presentation/screens/not_found_screen.dart`

- :18 `Page Not Found` (Text)
- :35 `404` (Text)
- :43 `Oops! The page you are looking for doesn\'t exist.` (Text)
- :76 `Return to Home` (Text)

### `lib/features/devices/presentation/widgets/gateway_connection_indicator.dart`

- :22 `Gateway connection` (tooltip:)
- :28 `LocalGateway` (label:)
- :36 `SanadGateway` (label:)
- :68 `Gateway connection` (Text)

### `lib/features/conversations/presentation/widgets/conversation_input/queued_messages_box.dart`

- :59 `Queued Messages (${messages.length})` (Text)
- :109 `Steer` (Text)
- :120 `Delete queued message` (label:)
- :122 `Delete queued message` (tooltip:)

### `lib/features/settings/presentation/widgets/settings_pages/device_rename_dialog.dart`

- :32 `Rename device` (tooltip:)
- :114 `Rename device` (Text)
- :134 `Cancel` (Text)
- :144 `Rename` (Text)

### `lib/features/home/presentation/widgets/status_bar.dart`

- :131 `SanadAgent` (Text)
- :222 `Gateway connection status and actions` (tooltip:)
- :235 `Local Gateway` (label:)
- :245 `Sanad Cloud Gateway` (label:)

### `lib/features/auth/presentation/screens/splash_screen.dart`

- :106 `Sanad` (Text)
- :127 `Checking gateway connection...` (Text)
- :148 `Completing sign-in...` (Text)
- :166 `Sign In` (Text)

### `lib/features/conversations/presentation/widgets/conversation_input/composer_workspace_chip.dart`

- :76 `Workspace is locked for this session` (tooltip:)
- :76 `Select Workspace` (tooltip:)
- :185 `No workspace` (Text)
- :202 `Add New Workspace` (Text)

### `lib/shared/widgets/copy_button.dart`

- :120 `Copied` (label:)
- :120 `Copy to clipboard` (label:)
- :122 `Copied` (tooltip:)
- :122 `Copy` (tooltip:)

### `lib/features/mcp/presentation/widgets/mcp_advanced_json_dialog.dart`

- :32 `Advanced JSON · ${server.name}` (Text)
- :53 `${preview!.diff.length} fields changed` (Text)
- :54 `• ${item.field}` (Text)

### `lib/infrastructure/platform/auto_update_service.dart`

- :224 `Could not check the signed update feed: $error` (message:)
- :246 `Release discovery failed with HTTP ${response.statusCode}.` (message:)
- :258 `Could not reach the official release manifest: $error` (message:)

### `lib/features/devices/data/daemon/standalone_daemon_controller.dart`

- :369 `Agent update request failed: $error` (message:)
- :429 `Agent installation failed: $error` (message:)
- :445 `The update failed and the previous agent was restored: ${outcome.actionableMessage}` (message:)

### `lib/features/conversations/presentation/widgets/tools/tool_group_tile.dart`

- :337 `أدوات` (Text)
- :337 `Tools` (Text)
- :395 `${widget.prefix}${animatedValue.round()}${widget.suffix}` (Text)

### `lib/features/settings/presentation/widgets/settings_pages/skills_page.dart`

- :53 `No skills found.` (Text)
- :66 `No description` (Text)
- :66 `Shadowed by ${skill.shadowedBy}` (Text)

### `lib/features/conversations/presentation/widgets/conversation_input/provider_selection_dialog.dart`

- :37 `Continue With Provider` (Text)
- :59 `No configured providers` (Text)
- :86 `No default model` (Text)

### `lib/features/conversations/presentation/widgets/conversation_header_actions.dart`

- :58 `Open navigation menu` (tooltip:)
- :67 `Restore window size` (tooltip:)
- :67 `Use compact window` (tooltip:)

### `lib/features/client_cli/presentation/widgets/client_cli_approval_overlay.dart`

- :201 `1 ${l10n.clientCliAllowOnce}` (label:)
- :209 `2 ${l10n.clientCliAllowSession}` (label:)
- :217 `3 ${l10n.clientCliDeny}` (label:)

### `lib/features/conversations/presentation/widgets/conversation_input/composer_attachment_rail.dart`

- :75 `${formatAttachmentBytes(attachment.sizeBytes)} · ${attachment.status.name}` (Text)
- :84 `Retry attachment` (tooltip:)
- :91 `Remove attachment` (tooltip:)

### `lib/features/conversations/presentation/widgets/device_session_selector.dart`

- :139 `No agents available` (Text)
- :225 `No sessions` (Text)

### `lib/features/conversations/presentation/widgets/sidebar/sidebar_sections.dart`

- :186 `New conversation without a workspace` (tooltip:)
- :327 `Retry` (Text)

### `lib/features/home/presentation/widgets/conversation_workspace_layout.dart`

- :220 `Restore window size` (tooltip:)
- :220 `Use phone-size window` (tooltip:)

### `lib/features/conversations/presentation/widgets/tools/skill_load_tool_tile.dart`

- :58 `Loading skill...` (Text)
- :83 `Failed to load skill.` (Text)

### `lib/features/conversations/presentation/widgets/conversation_app_bar.dart`

- :116 `Conversation` (Text)
- :151 `Conversation` (Text)

### `lib/features/schedules/presentation/widgets/schedule_row.dart`

- :210 `$label:` (Text)
- :270 `$count` (Text)

### `lib/features/schedules/presentation/widgets/schedule_run_history_tab.dart`

- :185 `${l10n.scheduleRunTrigger}: ${scheduleRunTriggerLabel(run.trigger, l10n)}` (Text)
- :189 `${l10n.scheduleDuration}: ${duration ?? l10n.scheduleNotSet}` (Text)

### `lib/features/dictation/presentation/widgets/dictation_model_sheet.dart`

- :212 `${l10n.dictationUnavailableTitle} ·` (Text)
- :337 `${(progress! * 100).round()}%` (Text)

### `lib/features/devices/data/daemon/source_daemon_controller.dart`

- :234 `Could not query the source-managed agent: $error` (message:)
- :241 `Source agent updates remain developer-managed.` (message:)

### `lib/features/conversations/presentation/widgets/sidebar/device_workspace_sidebar.dart`

- :107 `Conversation sidebar` (label:)
- :557 `Retry` (Text)

### `lib/features/voice/presentation/widgets/voice_stream_panel.dart`

- :161 `Unmute Microphone` (tooltip:)
- :161 `Mute Microphone` (tooltip:)

### `lib/features/devices/presentation/widgets/debug_console.dart`

- :71 `Debug Console` (Text)
- :83 `Scroll to Bottom` (tooltip:)

### `lib/features/conversations/presentation/widgets/conversation_input/composer_container.dart`

- :392 `Add attachments` (label:)
- :396 `Add attachments` (tooltip:)

### `lib/features/devices/presentation/widgets/installation_terminal_view.dart`

- :228 `Downloading: ${(_downloadProgress * 100).toStringAsFixed(1)}%` (Text)

### `lib/features/conversations/presentation/widgets/compaction_event_tile.dart`

- :54 `${snapshot.timelineLabel}, ${snapshot.detailTriggerLabel}` (label:)

### `lib/features/conversations/presentation/widgets/tools/diff/diff_block_view.dart`

- :241 `$lineNumber` (Text)

### `lib/features/home/presentation/widgets/mobile_app_bar.dart`

- :38 `Sanad` (Text)

### `lib/features/conversations/presentation/widgets/conversation_input/composer_workspace_warning.dart`

- :30 `Select a workspace before your first Sanad Agent message.` (Text)

### `lib/features/conversations/presentation/widgets/conversation_input/context_usage_indicator.dart`

- :30 `\n` (label:)

### `lib/features/conversations/presentation/widgets/conversation_activity_bar.dart`

- :203 `Session activity: $text` (label:)

### `lib/features/auth/presentation/widgets/user_profile_tile.dart`

- :81 `General settings` (tooltip:)

### `lib/features/conversations/presentation/widgets/conversation_input/permission_request_presentation.dart`

- :31 `Allow Sanad to use this MCP tool?` (title:)

### `lib/features/schedules/presentation/widgets/schedule_editor_sheet.dart`

- :716 `${l10n.scheduleNextRunPreview}: $value` (Text)

### `lib/core/presentation/widgets/app_progress_indicator.dart`

- :59 `Loading` (label:)

### `lib/features/settings/presentation/widgets/settings_navigation.dart`

- :320 `local` (Text)

### `lib/features/conversations/data/transport/command_response_errors.dart`

- :37 `${error.code}: $message` (message:)

### `lib/features/conversations/domain/models/session.dart`

- :72 `New Chat` (title:)

### `lib/features/devices/data/daemon/local_daemon_controller.dart`

- :98 `Source agent updates remain developer-managed.` (message:)

### `lib/core/presentation/app/app_shell.dart`

- :125 `Sanad` (title:)

### `lib/features/conversations/presentation/bloc/session_cubit.dart`

- :834 `Loading...` (title:)

### `lib/features/devices/presentation/screens/onboarding_setup_screen.dart`

- :189 `Checking provider readiness...` (Text)

### `lib/features/conversations/presentation/bloc/session_messages_cubit.dart`

- :900 `${text.substring(0, 77)}...` (title:)

### `lib/infrastructure/platform/window_manager_service.dart`

- :274 `Sanad` (title:)

### `lib/shared/widgets/app_window_title_bar.dart`

- :34 `Sanad` (Text)

### `lib/features/conversations/presentation/widgets/conversation_fork_event_tile.dart`

- :38 `Conversation forked` (label:)

