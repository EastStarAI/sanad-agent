import '../../core/models/message.dart';
import '../../core/models/tool_execution_result.dart';
import '../../core/models/agent_response.dart';
import '../../core/utils/turn_stage_trace.dart';
import '../../capabilities/models/tool_schema.dart';
import '../../interfaces/platforms/sanad_gateway/capabilities.dart';
import 'llm_request_options.dart';

typedef ModelContextLimitLookup = int? Function(String modelId);

enum ToolResultMediaCapability { textOnly, imageToolResults }

/// Measures adapter request preparation up to the transport send boundary for
/// the slow-preparation `first_model_send` summary.
class AdapterSendCheckpoint {
  AdapterSendCheckpoint._(this._trace, this._watch);

  factory AdapterSendCheckpoint.begin() {
    final trace = TurnStageTrace.current;
    return AdapterSendCheckpoint._(trace, trace?.begin());
  }

  final TurnStageTrace? _trace;
  final TurnStageWatch? _watch;

  /// Records build/encode time and closes the summary phase.
  void finishBeforeSend() {
    _trace?.noteSummaryPart(
      'first_model_send',
      'build_encode',
      _watch?.finish(),
    );
    _trace?.finishPhase('first_model_send');
  }
}

/// Explicit capability seam for adapters and transparent wrappers.
abstract interface class ToolResultMediaCapabilityProvider {
  ToolResultMediaCapability get toolResultMediaCapability;
}

extension LLMAdapterToolResultMedia on LLMAdapter {
  ToolResultMediaCapability get toolResultMediaCapability =>
      this is ToolResultMediaCapabilityProvider
      ? (this as ToolResultMediaCapabilityProvider).toolResultMediaCapability
      : ToolResultMediaCapability.textOnly;
}

const imageToolResultOmissionMarker =
    '[Image omitted: active provider does not accept image tool results.]';

/// Builds a detached provider-facing fallback without mutating [message].
String textOnlyToolResultContent(Message message) {
  final result = message.toolResult;
  if (result == null ||
      !result.blocks.any(
        (block) => block is ToolImageBlock && !block.clientOnly,
      )) {
    return message.content ?? '';
  }
  final text = result.displayText;
  if (text.contains(imageToolResultOmissionMarker)) return text;
  return '$text\n$imageToolResultOmissionMarker';
}

/// Adapter-owned measurement of the material that contributes input tokens on
/// the provider wire.
///
/// [stableMaterialFingerprint] covers non-conversation input such as
/// instructions and tool schemas. [inputItemFingerprints] preserves provider
/// ordering so a later request can prove that it is a strict extension of the
/// request measured by the provider.
class WireInputMeasurement {
  final int estimatedTokens;
  final String stableMaterialFingerprint;
  final List<String> inputItemFingerprints;

  WireInputMeasurement({
    required this.estimatedTokens,
    required this.stableMaterialFingerprint,
    required List<String> inputItemFingerprints,
  }) : inputItemFingerprints = List.unmodifiable(inputItemFingerprints);

  bool extendsMeasurement(WireInputMeasurement earlier) {
    if (stableMaterialFingerprint != earlier.stableMaterialFingerprint ||
        inputItemFingerprints.length < earlier.inputItemFingerprints.length) {
      return false;
    }
    for (var index = 0; index < earlier.inputItemFingerprints.length; index++) {
      if (inputItemFingerprints[index] !=
          earlier.inputItemFingerprints[index]) {
        return false;
      }
    }
    return true;
  }
}

/// Optional protocol owner for estimating only material placed on the wire.
abstract interface class WireInputTokenEstimator {
  Future<int?> estimateInputTokens(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  });
}

/// Optional stronger contract for adapters that can identify their exact wire
/// prefix, allowing provider-confirmed usage to remain authoritative while
/// only a newly appended suffix is estimated.
abstract interface class WireInputUsageMeasurer {
  Future<WireInputMeasurement?> measureInput(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  });
}

abstract class LLMAdapter {
  Future<int> getContextLimit([String? modelOverride]);

  Future<List<ModelOption>> getAvailableModels();

  Future<AgentResponse> generateResponse(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  });
  Stream<AgentResponse> generateStream(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  });
}
