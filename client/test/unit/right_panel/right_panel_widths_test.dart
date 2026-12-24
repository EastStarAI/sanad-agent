import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_widths.dart';

void main() {
  test('the panel docks by its 360 conversation budget with no maximum of its own', () {
    expect(RightPanelWidths.maxDockWidth(1040), 680);
    expect(RightPanelWidths.maxDockWidth(740), 380);
    expect(RightPanelWidths.maxDockWidth(680), 320);
    expect(RightPanelWidths.maxDockWidth(2000), 1640);
  });

  test('below the budget boundary the sheet presents instead', () {
    expect(RightPanelWidths.maxDockWidth(679), isNull);
    expect(RightPanelWidths.maxDockWidth(591), isNull);
    expect(RightPanelWidths.maxDockWidth(0), isNull);
  });

  test('the file tree column keeps a 140 minimum and two panes need 360', () {
    expect(RightPanelFileTreeWidths.preferred, 180);
    expect(RightPanelFileTreeWidths.minimum, 140);
    expect(RightPanelFileTreeWidths.twoPaneMinimum, 360);
  });
}
