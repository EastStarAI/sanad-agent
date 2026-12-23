import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/widgets/segmented_pill_bar.dart';

/// The segment's selection must reach assistive technology on the same node
/// that carries the label and the tap action.
void main() {
  testWidgets('each segment exposes one button node with its selected state', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SegmentedPillBar<String>(
              segments: const [
                SegmentedPillSegment(value: 'a', label: 'Alpha'),
                SegmentedPillSegment(value: 'b', label: 'Beta'),
              ],
              segmentKeyBuilder: (value) => Key('seg_$value'),
              selected: 'a',
              onSelected: (_) {},
            ),
          ),
        ),
      ),
    );

    expect(
      tester.getSemantics(find.text('Alpha')),
      isSemantics(
        isButton: true,
        hasSelectedState: true,
        isSelected: true,
        hasTapAction: true,
        label: 'Alpha',
      ),
    );
    expect(
      tester.getSemantics(find.text('Beta')),
      isSemantics(
        isButton: true,
        hasSelectedState: true,
        isSelected: false,
        hasTapAction: true,
        label: 'Beta',
      ),
    );
    handle.dispose();
  });
}
