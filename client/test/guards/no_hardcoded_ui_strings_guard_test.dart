// Plan 463 / Issue #463 — no user-visible literal may bypass the catalog.
//
// Localization was enforced by convention only: a widget could add a
// hard-coded English string and every check stayed green. This guard freezes
// today's debt per file and only allows it to shrink, in the same shape as
// `file_size_ratchet_guard_test.dart`.
//
// A failure means one of three things:
//   1. A new UI sink literal was added — move the text into `app_en.arb` and
//      `app_ar.arb`, then use `AppLocalizations.of(context)!.<key>`.
//   2. A file's count grew — the same fix, and the number never goes up.
//   3. The number does not match the file any more — you localized something;
//      lower it (or delete the entry when it reaches zero). Lowering is the
//      point of the ratchet, so the recorded number is always the real one.
//
// Intentional English (code blocks, inline code, terminal output, tabular
// elapsed times, protocol tokens) belongs in `intentionalEnglish` in
// `client/tool/l10n_literals.dart`, with a reason, instead of here.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/l10n_inventory.dart';
import '../../tool/l10n_literals.dart';

/// Per-file literal counts that are still allowed while the debt is paid down.
///
/// Numbers only go down. A file whose count reaches zero loses its entry, and
/// a file that is not listed may not contain a single scanned literal.
const Map<String, int> allowlistedFiles = <String, int>{
  'lib/core/presentation/app/app_shell.dart': 1,
  'lib/core/presentation/screens/not_found_screen.dart': 4,
  'lib/core/presentation/widgets/app_progress_indicator.dart': 1,
  'lib/features/auth/presentation/screens/splash_screen.dart': 4,
  'lib/features/auth/presentation/widgets/device_login_challenge_overlay.dart':
      9,
  'lib/features/auth/presentation/widgets/user_profile_tile.dart': 1,
  'lib/features/client_cli/presentation/widgets/client_cli_approval_overlay.dart':
      3,
  'lib/features/conversations/data/transport/command_response_errors.dart': 1,
  'lib/features/conversations/domain/models/session.dart': 1,
  'lib/features/conversations/presentation/bloc/session_cubit.dart': 1,
  'lib/features/conversations/presentation/bloc/session_messages_cubit.dart': 1,
  'lib/features/conversations/presentation/widgets/compaction_event_tile.dart':
      1,
  'lib/features/conversations/presentation/widgets/conversation_activity_bar.dart':
      1,
  'lib/features/conversations/presentation/widgets/conversation_activity_tile.dart':
      5,
  'lib/features/conversations/presentation/widgets/conversation_app_bar.dart':
      2,
  'lib/features/conversations/presentation/widgets/conversation_fork_event_tile.dart':
      1,
  'lib/features/conversations/presentation/widgets/conversation_header_actions.dart':
      3,
  'lib/features/conversations/presentation/widgets/conversation_input/clarifying_question_card.dart':
      13,
  'lib/features/conversations/presentation/widgets/conversation_input/composer_attachment_rail.dart':
      3,
  'lib/features/conversations/presentation/widgets/conversation_input/composer_container.dart':
      2,
  'lib/features/conversations/presentation/widgets/conversation_input/composer_send_stop_button.dart':
      8,
  'lib/features/conversations/presentation/widgets/conversation_input/composer_workspace_chip.dart':
      4,
  'lib/features/conversations/presentation/widgets/conversation_input/composer_workspace_warning.dart':
      1,
  'lib/features/conversations/presentation/widgets/conversation_input/context_usage_indicator.dart':
      1,
  'lib/features/conversations/presentation/widgets/conversation_input/conversation_context_chips.dart':
      5,
  'lib/features/conversations/presentation/widgets/conversation_input/model_picker_dialog.dart':
      11,
  'lib/features/conversations/presentation/widgets/conversation_input/permission_request_card.dart':
      9,
  'lib/features/conversations/presentation/widgets/conversation_input/permission_request_presentation.dart':
      1,
  'lib/features/conversations/presentation/widgets/conversation_input/provider_selection_dialog.dart':
      3,
  'lib/features/conversations/presentation/widgets/conversation_input/queued_messages_box.dart':
      4,
  'lib/features/conversations/presentation/widgets/conversation_input/runtime_notice_card.dart':
      5,
  'lib/features/conversations/presentation/widgets/device_session_selector.dart':
      2,
  'lib/features/conversations/presentation/widgets/event_tile.dart': 10,
  'lib/features/conversations/presentation/widgets/sidebar/device_workspace_sidebar.dart':
      2,
  'lib/features/conversations/presentation/widgets/sidebar/sidebar_conversation_row.dart':
      12,
  'lib/features/conversations/presentation/widgets/sidebar/sidebar_device_header_bar.dart':
      6,
  'lib/features/conversations/presentation/widgets/sidebar/sidebar_sections.dart':
      2,
  'lib/features/conversations/presentation/widgets/sidebar/sidebar_workspace_group_tile.dart':
      8,
  'lib/features/conversations/presentation/widgets/tools/diff/diff_block_view.dart':
      1,
  'lib/features/conversations/presentation/widgets/tools/file_tool_tile.dart':
      14,
  'lib/features/conversations/presentation/widgets/tools/generic_tool_tile.dart':
      5,
  'lib/features/conversations/presentation/widgets/tools/memory_tool_tile.dart':
      6,
  'lib/features/conversations/presentation/widgets/tools/skill_load_tool_tile.dart':
      2,
  'lib/features/conversations/presentation/widgets/tools/terminal_tool_tile.dart':
      5,
  'lib/features/conversations/presentation/widgets/tools/tool_group_tile.dart':
      3,
  'lib/features/conversations/presentation/widgets/tools/view_image_tool_card.dart':
      5,
  'lib/features/conversations/presentation/widgets/tools/web_tool_tile.dart': 7,
  'lib/features/conversations/presentation/widgets/turn_replay_confirmation_dialog.dart':
      5,
  'lib/features/conversations/presentation/widgets/user_attachment_grid.dart':
      7,
  'lib/features/conversations/presentation/widgets/user_message_tile.dart': 19,
  'lib/features/devices/data/daemon/local_daemon_controller.dart': 1,
  'lib/features/devices/data/daemon/source_daemon_controller.dart': 2,
  'lib/features/devices/data/daemon/standalone_daemon_controller.dart': 3,
  'lib/features/devices/data/daemon/verified_agent_bootstrap_installer.dart': 7,
  'lib/features/devices/presentation/screens/add_device_screen.dart': 10,
  'lib/features/devices/presentation/screens/onboarding_setup_screen.dart': 1,
  'lib/features/devices/presentation/widgets/debug_console.dart': 2,
  'lib/features/devices/presentation/widgets/device_install_guide.dart': 5,
  'lib/features/devices/presentation/widgets/gateway_connection_indicator.dart':
      4,
  'lib/features/devices/presentation/widgets/installation_terminal_view.dart': 1,
  'lib/features/devices/presentation/widgets/onboarding_setup_choices.dart': 16,
  'lib/features/dictation/presentation/widgets/dictation_model_sheet.dart': 2,
  'lib/features/home/presentation/screens/home_screen.dart': 7,
  'lib/features/home/presentation/widgets/conversation_workspace_layout.dart': 2,
  'lib/features/home/presentation/widgets/mobile_app_bar.dart': 1,
  'lib/features/home/presentation/widgets/status_bar.dart': 4,
  'lib/features/mcp/presentation/screens/add_mcp_server_screen.dart': 10,
  'lib/features/mcp/presentation/screens/mcp_server_management_screen.dart': 8,
  'lib/features/mcp/presentation/widgets/mcp_advanced_json_dialog.dart': 3,
  'lib/features/mcp/presentation/widgets/mcp_inspection_review.dart': 6,
  'lib/features/mcp/presentation/widgets/mcp_server_card.dart': 6,
  'lib/features/mcp/presentation/widgets/mcp_server_form_fields.dart': 21,
  'lib/features/schedules/presentation/widgets/schedule_editor_sheet.dart': 1,
  'lib/features/schedules/presentation/widgets/schedule_row.dart': 2,
  'lib/features/schedules/presentation/widgets/schedule_run_history_tab.dart': 2,
  'lib/features/settings/presentation/screens/settings_screen.dart': 6,
  'lib/features/settings/presentation/widgets/sessions_devices_page.dart': 21,
  'lib/features/settings/presentation/widgets/settings_navigation.dart': 1,
  'lib/features/settings/presentation/widgets/settings_pages/agent_restart_confirmation_dialog.dart':
      7,
  'lib/features/settings/presentation/widgets/settings_pages/device_overview_page.dart':
      35,
  'lib/features/settings/presentation/widgets/settings_pages/device_rename_dialog.dart':
      4,
  'lib/features/settings/presentation/widgets/settings_pages/general_page.dart':
      8,
  'lib/features/settings/presentation/widgets/settings_pages/providers_page.dart':
      4,
  'lib/features/settings/presentation/widgets/settings_pages/skills_page.dart':
      3,
  'lib/features/settings/presentation/widgets/settings_pages/workspace_page.dart':
      15,
  'lib/features/settings/presentation/widgets/workspace_security_card.dart': 4,
  'lib/features/voice/presentation/widgets/voice_stream_panel.dart': 2,
  'lib/infrastructure/local_tools/tool_approval_service.dart': 9,
  'lib/infrastructure/platform/auto_update_service.dart': 3,
  'lib/infrastructure/platform/tray_menu_builder.dart': 9,
  'lib/infrastructure/platform/window_manager_service.dart': 1,
  'lib/shared/widgets/app_window_title_bar.dart': 1,
  'lib/shared/widgets/copy_button.dart': 4,
};

void main() {
  final packageRoot = _findPackageRoot();
  final report = scanClientLib(packageRoot);
  final counts = report.countsByFile;

  test('no user-visible literal exists outside the recorded baseline', () {
    final offenders = <String>[];
    for (final entry in counts.entries) {
      final recorded = allowlistedFiles[entry.key];
      if (recorded == null) {
        offenders.add(
          '${entry.key} — ${entry.value} scanned literal(s), no allowlist '
          'entry:',
        );
        for (final hit in report.hitsFor(entry.key)) {
          offenders.add('    :${hit.line} ${hit.sink} ${hit.source}');
        }
        continue;
      }
      if (entry.value > recorded) {
        offenders.add(
          '${entry.key} — ${entry.value} literals, allowlisted at $recorded',
        );
        for (final hit in report.hitsFor(entry.key)) {
          offenders.add('    :${hit.line} ${hit.sink} ${hit.source}');
        }
      }
    }
    expect(offenders, isEmpty, reason: _failureMessage(offenders));
  });

  test('the recorded baseline only moves down', () {
    final drifted = <String>[];
    for (final entry in allowlistedFiles.entries) {
      final measured = counts[entry.key];
      if (measured == null) {
        drifted.add(
          '${entry.key} — the file no longer contributes a scanned literal; '
          'delete its entry',
        );
        continue;
      }
      if (measured < entry.value) {
        drifted.add(
          '${entry.key} — allowlisted at ${entry.value}, now $measured; lower '
          'the number so the ratchet cannot be reused',
        );
      }
    }
    expect(drifted, isEmpty, reason: _failureMessage(drifted));
  });

  test('a newly added hard-coded Text literal is detected', () {
    final hits = scanSource(
      'lib/fixture.dart',
      "Widget buildLabel() => const Text('New thing');\n",
    );
    expect(hits, hasLength(1));
    expect(hits.single.text, 'New thing');
    expect(hits.single.sink, 'Text');
  });

  test('literals outside UI sinks are not counted', () {
    final hits = scanSource(
      'lib/fixture.dart',
      'void report() {\n'
      "  debugPrint('Cardinality is stable');\n"
      "  throw StateError('Unexpected shape');\n"
      "  const key = Key('stable_id');\n"
      '}\n',
    );
    expect(hits, isEmpty);
  });

  test('the committed inventory matches the scan', () {
    final document = File(inventoryDocumentPath);
    expect(
      document.existsSync(),
      isTrue,
      reason: 'Run `fvm dart run tool/l10n_inventory.dart --write`.',
    );
    expect(
      document.readAsStringSync(),
      renderInventoryDocument(report),
      reason:
          'The inventory document is generated. Run '
          '`fvm dart run tool/l10n_inventory.dart --write` from `client/` and '
          'commit the result; never edit it by hand.',
    );
  });
}

String _failureMessage(List<String> offenders) {
  if (offenders.isEmpty) return '';

  final buffer = StringBuffer()
    ..writeln('Localization guard failed for ${offenders.length} item(s):');
  for (final offender in offenders) {
    buffer.writeln('  - $offender');
  }
  buffer
    ..writeln('')
    ..writeln(
      'Move the text into `client/lib/l10n/app_en.arb` and '
      '`app_ar.arb`, then read it through '
      '`AppLocalizations.of(context)!.<key>`. Do not raise a recorded number.',
    )
    ..writeln(
      'Text that must stay English belongs in `intentionalEnglish` in '
      '`client/tool/l10n_literals.dart` with a reason.',
    );
  return buffer.toString();
}

Directory _findPackageRoot() {
  var directory = Directory.current;
  for (var depth = 0; depth < 4; depth++) {
    final hasPubspec = File('${directory.path}/pubspec.yaml').existsSync();
    final hasLib = Directory('${directory.path}/lib').existsSync();
    if (hasPubspec && hasLib) return directory;

    final parent = directory.parent;
    if (parent.path == directory.path) break;
    directory = parent;
  }

  fail(
    'Could not locate the Client package root from ${Directory.current.path}. '
    'Run this guard from the Client package root.',
  );
}
