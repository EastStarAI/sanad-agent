import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/recent/recent_switcher_machine.dart';

/// The VS Code-style keyboard contract, proven without a widget or a timer.
void main() {
  group('RecentSwitcherMachine', () {
    test('a quick tap moves to the neighbour and asks for an immediate jump', () {
      final machine = RecentSwitcherMachine();

      final jump = machine.tabDown(direction: 1, count: 4, selectedIndex: 0);

      expect(jump, 1);
      expect(machine.isOpen, isFalse);
      expect(machine.isPending, isTrue);
    });

    test('holding past the reveal delay opens the window on the pending press', () {
      final machine = RecentSwitcherMachine();
      machine.tabDown(direction: 1, count: 4, selectedIndex: 0);

      expect(machine.revealIfHeld(), isTrue);

      expect(machine.isOpen, isTrue);
      expect(machine.highlighted, 1);
      // A second reveal attempt is not a new transition.
      expect(machine.revealIfHeld(), isFalse);
    });

    test('a second press while pending reveals the window one step further', () {
      final machine = RecentSwitcherMachine();
      machine.tabDown(direction: 1, count: 4, selectedIndex: 0);

      final jump = machine.tabDown(direction: 1, count: 4, selectedIndex: 0);

      expect(jump, isNull);
      expect(machine.isOpen, isTrue);
      expect(machine.highlighted, 2);
    });

    test('repeated presses wrap around in both directions', () {
      final machine = RecentSwitcherMachine();
      machine.openAt(0, 3);

      machine.tabDown(direction: -1, count: 3, selectedIndex: 0);
      expect(machine.highlighted, 2);

      machine.tabDown(direction: 1, count: 3, selectedIndex: 0);
      expect(machine.highlighted, 0);
    });

    test('releasing the modifier commits the highlight and closes', () {
      final machine = RecentSwitcherMachine();
      machine.openAt(0, 3);
      machine.tabDown(direction: 1, count: 3, selectedIndex: 0);

      final committed = machine.releaseModifier();

      expect(committed, 1);
      expect(machine.isOpen, isFalse);
      // A key-up after the window closed is a no-op, never a second commit.
      expect(machine.releaseModifier(), isNull);
    });

    test('a release that never opened anything cancels the pending jump', () {
      final machine = RecentSwitcherMachine();
      machine.tabDown(direction: 1, count: 3, selectedIndex: 0);

      expect(machine.releaseModifier(), isNull);
      expect(machine.isOpen, isFalse);
      expect(machine.isPending, isFalse);
      expect(machine.revealIfHeld(), isFalse);
    });

    test('escape cancels without a commit', () {
      final machine = RecentSwitcherMachine();
      machine.openAt(2, 3);

      machine.cancel();

      expect(machine.isOpen, isFalse);
      expect(machine.releaseModifier(), isNull);
    });

    test('enter confirms the highlighted index once', () {
      final machine = RecentSwitcherMachine();
      machine.openAt(1, 3);

      expect(machine.confirm(), 1);
      expect(machine.confirm(), isNull);
    });

    test('a single conversation never opens or jumps', () {
      final machine = RecentSwitcherMachine();

      expect(machine.tabDown(direction: 1, count: 1, selectedIndex: 0), isNull);
      expect(machine.isPending, isFalse);
      expect(machine.revealIfHeld(), isFalse);
    });
  });
}
