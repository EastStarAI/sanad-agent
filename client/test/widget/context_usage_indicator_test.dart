import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/llm_usage_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_model_chip.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/context_usage_indicator.dart';

void main() {
  testWidgets('screen readers can reach the route and its separate context usage action', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: ComposerModelChip(
              activeAgent: null,
              session: null,
              modelId: 'test-model',
              providerId: 'groq',
              contextUsage: const LlmUsageSnapshot(inputTokens: 5000, contextWindowTokens: 10000),
              dimTextColor: Colors.grey,
              chipBgColor: Colors.black,
              borderColor: Colors.grey,
              inComposerRow: true,
              onModelSelected: (_, _) {},
            ),
          ),
        ),
      ),
    );
    expect(find.bySemanticsLabel('Groq | test-model'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Context window:50% full')), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('shows latest cached input and never cache write', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: ContextUsageIndicator(
              usage: LlmUsageSnapshot(
                inputTokens: 194000,
                outputTokens: 2500,
                totalTokens: 196500,
                cachedTokens: 120000,
                contextWindowTokens: 258000,
                modelId: 'model-1',
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('context_usage_indicator')), findsOneWidget);
    await tester.tap(find.byKey(const Key('context_usage_indicator')));
    await tester.pump();

    expect(find.textContaining('Cached input: 120k tokens'), findsOneWidget);
    expect(find.textContaining('Context window:75% full'), findsOneWidget);
    expect(find.textContaining('Measurement:'), findsNothing);
    expect(find.textContaining('Cache write'), findsNothing);
  });

  testWidgets('stays hidden when context occupancy is unavailable', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ContextUsageIndicator(
          usage: LlmUsageSnapshot(cachedTokens: 120000),
        ),
      ),
    );

    expect(find.byKey(const Key('context_usage_indicator')), findsNothing);
  });
}
