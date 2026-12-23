import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/driver_main.dart';

void main() {
  // Runs the same start sequence as driver_main's main(), in debug mode with
  // assertions on. A second binding anywhere in it fails with "Binding is
  // already initialized", which would leave every sanad-dev ui command dead.
  test('the driver start sequence installs exactly one binding', () {
    final binding = startDriverBinding();
    expect(binding, same(WidgetsBinding.instance));
  });
}
