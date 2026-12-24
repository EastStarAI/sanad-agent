import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_widths.dart';

void main() {
  test('dock width starts at 380 while the conversation keeps its 360', () {
    expect(RightPanelWidths.dockWidth(1040), 380);
    expect(RightPanelWidths.dockWidth(740), 380);
    expect(RightPanelWidths.dockWidth(2000), 380);
  });

  test('dock width shrinks between 380 and 320 exactly at the boundary', () {
    expect(RightPanelWidths.dockWidth(739), 379);
    expect(RightPanelWidths.dockWidth(700), 340);
    expect(RightPanelWidths.dockWidth(680), 320);
  });

  test('the panel has no maximum of its own, only the conversation budget', () {
    expect(RightPanelWidths.maxDockWidth(1040), 680);
    expect(RightPanelWidths.dockWidth(1040, requested: 5000), 680);
    expect(RightPanelWidths.dockWidth(2000, requested: 900), 900);
    expect(RightPanelWidths.dockWidth(1040, requested: 200), 320);
  });

  test('below the boundary the sheet presents instead', () {
    expect(RightPanelWidths.dockWidth(679), isNull);
    expect(RightPanelWidths.dockWidth(591), isNull);
    expect(RightPanelWidths.dockWidth(0), isNull);
  });
}
