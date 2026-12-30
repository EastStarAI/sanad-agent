import 'dart:math' as math;

import 'package:logging/logging.dart';

import '../core/agent_runtime_service.dart';
import '../core/di.dart';
import '../core/provider_runtime/route_capability_resolver.dart';
import '../core/provider_thinking/native_thinking_directive.dart';
import '../core/provider_thinking/thinking_control_models.dart';

final _logger = Logger('TitleThinkingPlan');

/// Bound when thinking is off for a title request: the title text is the
/// only output, so a small bound cannot starve it.
const int titleSmallOutputTokens = 500;

/// Bound whenever thinking stays on (lowest catalogue level, or the provider
/// default when no catalogue evidence exists): thinking tokens count against
/// the same ceiling, so the bound must leave the title text room after them.
const int titleRoomyOutputTokens = 4096;

/// The thinking settings one title request sends on its route.
typedef TitleThinkingPlan = ({
  String? thinkingMode,
  NativeThinkingDirective? thinkingDirective,
  RouteCapabilityProfile? routeCapabilityProfile,
  int maxOutputTokens,
});

/// The cheapest thinking plan the route's own catalogue admits: the off
/// option when one exists, otherwise the lowest ladder level the route
/// supports — never a model-name table. Without catalogue evidence the
/// provider default stands (null directive) and the bound leaves thinking
/// room, since a default-on model would otherwise spend a small bound
/// entirely on reasoning and return no text.
TitleThinkingPlan lowestTitleThinkingPlan(RouteSignature signature) {
  ({
    String? thinkingMode,
    NativeThinkingDirective? thinkingDirective,
    RouteCapabilityProfile? routeCapabilityProfile,
    int maxOutputTokens,
  })
  roomy(RouteCapabilityProfile? profile, NativeThinkingDirective? directive) =>
      (
        thinkingMode: null,
        thinkingDirective: directive,
        routeCapabilityProfile: profile,
        maxOutputTokens: titleRoomyOutputTokens,
      );
  if (!getIt.isRegistered<RouteCapabilityResolver>()) {
    return roomy(null, null);
  }
  final resolver = getIt<RouteCapabilityResolver>();
  RouteCapabilityProfile base;
  try {
    base = resolver.resolveSync(
      providerInstanceId: signature.providerInstanceId,
      modelId: signature.modelId,
    );
  } catch (error) {
    _logger.info('Title thinking plan unavailable: ${error.runtimeType}');
    return roomy(null, null);
  }
  final descriptor = base.thinkingDescriptor;
  if (descriptor == null ||
      !descriptor.isSupported ||
      descriptor.options.isEmpty) {
    return roomy(base, base.thinkingDirective);
  }
  final pick = _lowestThinkingOption(descriptor.options);
  if (pick == null) return roomy(base, base.thinkingDirective);
  try {
    final resolved = resolver.resolveSync(
      providerInstanceId: signature.providerInstanceId,
      modelId: signature.modelId,
      thinkingMode: pick.id,
    );
    final directive = resolved.thinkingDirective;
    return (
      thinkingMode: resolved.thinkingSelectionId ?? pick.id,
      thinkingDirective: directive,
      routeCapabilityProfile: resolved,
      maxOutputTokens: _boundForThinking(directive, off: pick.isOff),
    );
  } catch (error) {
    _logger.info(
      'Title thinking selection ${pick.id} unavailable on this route: '
      '${error.runtimeType}',
    );
    return roomy(base, base.thinkingDirective);
  }
}

/// The off option when present, else the lowest effort-ladder level (a
/// numeric budget id ranks by its value). Options outside the ladder are
/// not guessed at.
ThinkingControlOption? _lowestThinkingOption(
  List<ThinkingControlOption> options,
) {
  ThinkingControlOption? best;
  var bestRank = 1 << 30;
  for (final option in options) {
    if (option.isOff) return option;
    final rank = _thinkingRank(option.id);
    if (rank != null && rank < bestRank) {
      best = option;
      bestRank = rank;
    }
  }
  return best;
}

const _effortLadder = ['minimal', 'low', 'medium', 'high', 'xhigh', 'max'];

int? _thinkingRank(String id) {
  final normalized = id.trim().toLowerCase();
  final ladderIndex = _effortLadder.indexOf(normalized);
  if (ladderIndex >= 0) return ladderIndex;
  final budget = num.tryParse(normalized);
  return budget == null ? null : 1000 + budget.toInt();
}

/// The output bound for one title request under [directive]: small only
/// when thinking is provably off; a token-budget directive gets its budget
/// plus room (its wire requires budget below max), and anything else that
/// may think gets the roomy bound.
int _boundForThinking(NativeThinkingDirective? directive, {required bool off}) {
  if (off || _isThinkingOff(directive)) return titleSmallOutputTokens;
  final budget = switch (directive) {
    AnthropicBudgetDirective(:final budgetTokens) => budgetTokens,
    GoogleBudgetDirective(:final budget) => budget,
    _ => null,
  };
  if (budget != null) {
    return math.max(titleRoomyOutputTokens, budget + 1024);
  }
  return titleRoomyOutputTokens;
}

bool _isThinkingOff(NativeThinkingDirective? directive) {
  return switch (directive) {
    ThinkingToggleDirective(:final enabled) => !enabled,
    GoogleBudgetDirective(:final budget) => budget <= 0,
    OpenAiEffortDirective(:final effort) => effort == 'none' || effort == 'off',
    NativeThinkingEffortDirective(:final effort) =>
      effort == 'none' || effort == 'off',
    ResponsesReasoningDirective(:final effort) =>
      effort == 'none' || effort == 'off',
    _ => false,
  };
}
