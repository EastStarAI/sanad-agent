import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Task 546f — computer use has exactly one writable control.
///
/// The device overview used to own a second switch for the same setting. The
/// contract is structural, so this guard is too: the settings source that writes
/// the computer-use capability and the source that renders a switch for it must
/// be the same single file — the Tools tab group row.
void main() {
  final libRoot = Directory('lib');
  final sources = libRoot
      .listSync(recursive: true)
      .whereType<File>()
      .where((file) => file.path.endsWith('.dart'))
      // Generated localization carries translated labels, never UI mechanics.
      .where((file) => !file.path.replaceAll('\\', '/').contains('/l10n/app_localizations'))
      .toList(growable: false);

  String path(File file) => file.path.replaceAll('\\', '/');

  test('only the Tools tab writes the computer-use capability setting', () {
    final writers = sources
        .where((file) => file.readAsStringSync().contains('computer_use_enabled'))
        .map(path)
        .toList();

    expect(
      writers,
      ['lib/features/settings/presentation/widgets/settings_pages/capabilities_tools_tab.dart'],
      reason: 'a second writer of computer_use_enabled is a second control',
    );
  });

  test('only one source renders a switch for computer use', () {
    // A switch *widget* is what this guard owns. Matching the bare substring
    // `Switch(` also matched an identifier that merely ends in it (the
    // one-switch tool count label), which is a false control report.
    final switchWidget = RegExp(r'\bSwitch(ListTile)?\(');
    final switchSources = sources.where((file) {
      final source = file.readAsStringSync();
      if (!source.contains('computer_use')) return false;
      return switchWidget.hasMatch(source);
    }).map(path).toList();

    expect(
      switchSources,
      [
        'lib/features/settings/presentation/widgets/settings_pages/capability_tool_group_detail.dart',
      ],
      reason: 'the group detail owns the single computer-use switch',
    );
  });

  test('device overview states the state and links to the owning surface', () {
    final overview = File(
      'lib/features/settings/presentation/widgets/settings_pages/device_overview_page.dart',
    ).readAsStringSync();

    // No second switch, no second writer: the tile is a status line with a link.
    expect(overview.contains('computer_use_enabled'), isFalse);
    expect(overview.contains('system.toggle_computer_use'), isFalse);
    expect(overview.contains('device_overview_open_tool_groups'), isTrue);
    expect(overview.contains('onOpenToolGroups'), isTrue);
  });

  test('the group detail carries exactly one switch key template and one grant action', () {
    final detail = File(
      'lib/features/settings/presentation/widgets/settings_pages/capability_tool_group_detail.dart',
    ).readAsStringSync();

    expect(
      'capabilities_tool_group_switch_'.allMatches(detail).length,
      1,
      reason: 'one keyed switch per group, never a second writable control',
    );
    expect(
      "Key('capabilities_computer_use_grant')".allMatches(detail).length,
      1,
    );
  });
}
