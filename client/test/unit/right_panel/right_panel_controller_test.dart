import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_widths.dart';

void main() {
  group('RightPanelController', () {
    test('opens two tabs of one kind, activates, closes the active one, then the last', () {
      final controller = RightPanelController();
      addTearDown(controller.dispose);
      final first = RightPanelTab.file('lib/a.dart');
      final second = RightPanelTab.file('lib/b.dart');

      controller.open(first);
      controller.open(second);
      expect(controller.tabs, [first, second]);
      expect(controller.activeTab, second);
      expect(controller.isOpen, isTrue);

      controller.activate(first);
      expect(controller.activeTab, first);

      controller.close(first);
      expect(controller.tabs, [second]);
      expect(controller.activeTab, second, reason: 'the neighbour takes over');

      controller.close(second);
      expect(controller.tabs, isEmpty);
      expect(controller.activeTab, isNull);
      expect(controller.isOpen, isFalse);
    });

    test('ids stay stable and reopening a file path activates its tab', () {
      final controller = RightPanelController();
      addTearDown(controller.dispose);
      final tab = RightPanelTab.file('lib/a.dart');

      controller.open(tab);
      controller.open(RightPanelTab.file('lib/b.dart'));
      controller.open(RightPanelTab.file('lib/a.dart'));

      expect(controller.tabs, [tab, RightPanelTab.file('lib/b.dart')]);
      expect(controller.activeTab, tab);
      expect(controller.tabs.first.id, 'lib/a.dart');
    });

    test('dismissing keeps tabs, and reopening presents them again', () {
      final controller = RightPanelController();
      addTearDown(controller.dispose);
      final tab = RightPanelTab.conversationDetails();
      controller.open(tab);

      controller.dismiss();
      expect(controller.isOpen, isFalse);
      expect(controller.tabs, [tab]);

      controller.open(tab);
      expect(controller.tabs, [tab], reason: 'the singleton is not duplicated');
      expect(controller.isOpen, isTrue);
    });

    test('binding another device or conversation resets silently', () {
      final controller = RightPanelController();
      addTearDown(controller.dispose);
      expect(controller.bind(deviceId: 'd1', sessionId: 's1'), isTrue);
      controller.open(RightPanelTab.conversationDetails());

      expect(controller.bind(deviceId: 'd1', sessionId: 's1'), isFalse);
      expect(controller.tabs, hasLength(1));

      expect(controller.bind(deviceId: 'd1', sessionId: 's2'), isTrue);
      expect(controller.tabs, isEmpty);
      expect(controller.isOpen, isFalse);
      expect(controller.activeTab, isNull);
    });

    test('switching conversations and transient null bind keep each conversation tabs until restart', () {
      final controller = RightPanelController();
      addTearDown(controller.dispose);
      final tabA = RightPanelTab.file('a.dart');
      final tabB = RightPanelTab.file('b.dart');

      controller.bind(deviceId: 'd1', sessionId: 's1');
      controller.open(tabA);

      controller.bind(deviceId: 'd1', sessionId: 's2');
      expect(controller.tabs, isEmpty);
      controller.open(tabB);

      // Transient empty bind (e.g. during a route reload) must not wipe either conversation.
      controller.bind(deviceId: null, sessionId: null);
      expect(controller.tabs, isEmpty);
      expect(controller.isOpen, isFalse);

      expect(controller.bind(deviceId: 'd1', sessionId: 's1'), isTrue);
      expect(controller.tabs, [tabA]);
      expect(controller.activeTab, tabA);
      expect(controller.isOpen, isTrue);

      expect(controller.bind(deviceId: 'd1', sessionId: 's2'), isTrue);
      expect(controller.tabs, [tabB]);
      expect(controller.activeTab, tabB);
      expect(controller.isOpen, isTrue);

      // Only a fresh controller (app restart) starts empty and closed.
      final restarted = RightPanelController();
      addTearDown(restarted.dispose);
      restarted.bind(deviceId: 'd1', sessionId: 's1');
      expect(restarted.tabs, isEmpty);
      expect(restarted.isOpen, isFalse);
    });

    test('the docked width survives a conversation switch and resets on restart', () {
      final controller = RightPanelController();
      addTearDown(controller.dispose);
      expect(controller.width, RightPanelWidths.preferred);

      controller.setWidth(340);
      controller.bind(deviceId: 'd1', sessionId: 's1');
      controller.bind(deviceId: 'd1', sessionId: 's2');
      expect(controller.width, 340, reason: 'the width is the session\'s, not the conversation\'s');

      final restarted = RightPanelController();
      addTearDown(restarted.dispose);
      expect(restarted.width, RightPanelWidths.preferred, reason: 'nothing is persisted across a restart');
    });

    test('the width stays inside 320-380 and notifies only on change', () {
      final controller = RightPanelController();
      addTearDown(controller.dispose);
      var notifications = 0;
      controller.addListener(() => notifications++);

      controller.setWidth(200);
      expect(controller.width, RightPanelWidths.minimum);
      controller.setWidth(500);
      expect(controller.width, RightPanelWidths.preferred);
      controller.setWidth(RightPanelWidths.preferred);
      expect(notifications, 2);
    });

    test('a file whose path equals the details id never collides with it', () {
      final controller = RightPanelController();
      addTearDown(controller.dispose);
      final details = RightPanelTab.conversationDetails();
      final file = RightPanelTab.file(RightPanelTab.conversationDetailsId);

      controller.open(details);
      controller.open(file);
      expect(controller.tabs, [details, file]);
      expect(controller.activeTab, file);

      controller.activate(details);
      expect(controller.activeTab, details, reason: 'activation matches (kind, id), not the id alone');

      controller.close(file);
      expect(controller.tabs, [details], reason: 'closing the file must not close the details tab');
      expect(controller.activeTab, details);
    });

    test('a deleted conversation is forgotten and never restored', () {
      final controller = RightPanelController();
      addTearDown(controller.dispose);
      final tabA = RightPanelTab.file('a.dart');
      final tabB = RightPanelTab.file('b.dart');
      controller.bind(deviceId: 'd1', sessionId: 's1');
      controller.open(tabA);
      controller.bind(deviceId: 'd1', sessionId: 's2');
      controller.open(tabB);

      controller.forgetConversation('d1', 's1');
      expect(controller.bind(deviceId: 'd1', sessionId: 's1'), isTrue);
      expect(controller.tabs, isEmpty);
      expect(controller.isOpen, isFalse);

      controller.bind(deviceId: 'd1', sessionId: 's2');
      expect(controller.tabs, [tabB], reason: 'only the deleted conversation is dropped');
    });

    test('forgetting the current conversation closes its panel at once', () {
      final controller = RightPanelController();
      addTearDown(controller.dispose);
      controller.bind(deviceId: 'd1', sessionId: 's1');
      controller.open(RightPanelTab.file('a.dart'));

      controller.forgetConversation('d1', 's1');
      expect(controller.tabs, isEmpty);
      expect(controller.isOpen, isFalse);
      expect(controller.bind(deviceId: 'd1', sessionId: 's1'), isFalse, reason: 'the key is not re-created');
    });

    test('retaining the inventory forgets removed devices only', () {
      final controller = RightPanelController();
      addTearDown(controller.dispose);
      final tabB = RightPanelTab.file('b.dart');
      controller.bind(deviceId: 'd1', sessionId: 's1');
      controller.open(RightPanelTab.file('a.dart'));
      controller.bind(deviceId: 'd2', sessionId: 's2');
      controller.open(tabB);

      controller.retainDevices(['d2']);
      expect(controller.tabs, [tabB], reason: 'the live device is untouched');
      controller.bind(deviceId: 'd1', sessionId: 's1');
      expect(controller.tabs, isEmpty, reason: 'the removed device state is gone');

      // Store d2 again, then leave it while the inventory becomes empty: the
      // stored state must be removed, not merely the current one cleared.
      controller.bind(deviceId: 'd2', sessionId: 's2');
      expect(controller.tabs, [tabB]);
      controller.bind(deviceId: 'd3', sessionId: 's3');
      controller.open(RightPanelTab.file('c.dart'));
      controller.retainDevices(const <String>[]);
      expect(controller.tabs, isEmpty);
      expect(controller.isOpen, isFalse, reason: 'the current device is gone');
      controller.bind(deviceId: 'd2', sessionId: 's2');
      expect(controller.tabs, isEmpty, reason: 'the authoritative empty inventory removed the stored state');
    });

    test('signing out drops every conversation and the docked width', () {
      final controller = RightPanelController();
      addTearDown(controller.dispose);
      controller.setWidth(340);
      controller.bind(deviceId: 'd1', sessionId: 's1');
      controller.open(RightPanelTab.file('a.dart'));
      controller.bind(deviceId: 'd2', sessionId: 's2');
      controller.open(RightPanelTab.file('b.dart'));

      controller.clear();
      expect(controller.width, RightPanelWidths.preferred);
      expect(controller.tabs, isEmpty);
      expect(controller.isOpen, isFalse);

      controller.bind(deviceId: 'd1', sessionId: 's1');
      expect(controller.tabs, isEmpty, reason: 'the next account starts closed');
    });

    test('a dismiss intent closes a file tab only while another remains', () {
      final controller = RightPanelController();
      addTearDown(controller.dispose);

      controller.open(RightPanelTab.conversationDetails());
      expect(controller.canCloseActiveFileTab, isFalse);
      expect(controller.closeActiveFileTab(), isFalse);

      controller.open(RightPanelTab.file('a.dart'));
      controller.open(RightPanelTab.file('b.dart'));
      expect(controller.hasAnotherFileTab, isTrue);
      expect(controller.closeActiveFileTab(), isTrue);
      expect(controller.tabs.map((tab) => tab.id), ['conversationDetails', 'a.dart']);

      expect(controller.hasAnotherFileTab, isFalse);
      expect(controller.closeActiveFileTab(), isTrue);
      expect(controller.tabs.map((tab) => tab.id), ['conversationDetails']);
    });
  });
}
