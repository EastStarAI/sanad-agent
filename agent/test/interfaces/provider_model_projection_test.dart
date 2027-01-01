import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/provider_model_projection.dart';
import 'package:test/test.dart';

void main() {
  test('the snapshot relays one effective window and no raw evidence', () {
    final projected = ProviderModelProjection.normalizeCachedModels(
      [
        {
          'value': 'deepseek-v4.1-flash',
          'label': 'Deepseek V4.1 Flash',
          'context_window': 358000,
          'context_window_raw': 1000000,
          'model_metadata': {'object': 'model'},
        },
      ],
      templateId: 'opencode-go',
      protocol: 'openai',
    );

    final entry = projected.single as Map<String, dynamic>;
    expect(entry['context_window'], 358000);
    expect(entry.containsKey('context_window_raw'), isFalse);
    expect(entry.containsKey('model_metadata'), isFalse);
    // The existing normalizations are untouched.
    expect(entry['id'], 'deepseek-v4.1-flash');
    expect(entry['name'], 'Deepseek V4.1 Flash');
    expect(entry.containsKey('input_kinds'), isFalse);
  });

  test('attaches input_kinds from the resolver callback (Task 1430)', () {
    final projected = ProviderModelProjection.normalizeCachedModels(
      [
        {
          'value': 'vision-model',
          'label': 'Vision Model',
          'model_metadata': {
            'modalities': {
              'input': ['text', 'image'],
            },
          },
        },
        {
          'value': 'mystery-model',
          'label': 'Mystery Model',
          'model_metadata': <String, Object?>{},
        },
      ],
      templateId: 'openai',
      protocol: 'openai',
      inputKindsFor: (modelId, metadata) =>
          modelId == 'vision-model' ? {'image': true, 'pdf': false} : const {},
    );

    final vision = projected[0] as Map<String, dynamic>;
    expect(vision['input_kinds'], {'image': true, 'pdf': false});
    // The raw metadata stays Agent-internal even when kinds are attached.
    expect(vision.containsKey('model_metadata'), isFalse);

    final mystery = projected[1] as Map<String, dynamic>;
    expect(mystery.containsKey('input_kinds'), isFalse);
  });
}
