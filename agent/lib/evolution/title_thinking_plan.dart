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

  /// Whether thinking is provably off under this plan. A starved-reply retry
  /// is pointless then: the second request would differ only in its bound.
  bool thinkingOff,

  /// The off directive for the one starved-reply retry — the catalogue's own
  /// off option when the route declares one, else the off form in the same
  /// directive family the first request already used (the codec that carried
  /// the first directive carries its off sibling). Null when thinking is
  /// already off, so no second request is ever sent unchanged.
  NativeThinkingDirective? starvedRetryDirective,
});

/// The cheapest thinking plan the route's own catalogue admits: the off
/// option when one exists, otherwise the lowest ladder level the route
/// supports — never a model-name table. Without catalogue evidence the
/// provider default stands (null directive) and the bound leaves thinking
/// room, since a default-on model would otherwise spend a small bound
/// entirely on reasoning and return no text.
TitleThinkingPlan lowestTitleThinkingPlan(RouteSignature signature) {
  TitleThinkingPlan roomy(
    RouteCapabilityProfile? profile,
    NativeThinkingDirective? directive,
  ) {
    final off = _isThinkingOff(directive);
    return (
      thinkingMode: null,
      thinkingDirective: directive,
      routeCapabilityProfile: profile,
      maxOutputTokens: titleRoomyOutputTokens,
      thinkingOff: off,
      starvedRetryDirective: off
          ? null
          : _familyOffDirective(directive, signature.protocol),
    );
  }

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
    final off = pick.isOff || _isThinkingOff(directive);
    return (
      thinkingMode: resolved.thinkingSelectionId ?? pick.id,
      thinkingDirective: directive,
      routeCapabilityProfile: resolved,
      maxOutputTokens: _boundForThinking(directive, off: pick.isOff),
      thinkingOff: off,
      starvedRetryDirective: off
          ? null
          : (_catalogueOffDirective(resolver, signature, descriptor.options) ??
                _familyOffDirective(directive, signature.protocol)),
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

/// The route catalogue's own off directive, resolved through the same
/// resolver the first request used, so the retry speaks a wire the route is
/// known to understand. Null when the route declares no off option or its
/// resolution does not actually switch thinking off.
NativeThinkingDirective? _catalogueOffDirective(
  RouteCapabilityResolver resolver,
  RouteSignature signature,
  List<ThinkingControlOption> options,
) {
  ThinkingControlOption? offOption;
  for (final option in options) {
    if (option.isOff) {
      offOption = option;
      break;
    }
  }
  if (offOption == null) return null;
  try {
    final directive = resolver
        .resolveSync(
          providerInstanceId: signature.providerInstanceId,
          modelId: signature.modelId,
          thinkingMode: offOption.id,
        )
        .thinkingDirective;
    return _isThinkingOff(directive) ? directive : null;
  } catch (_) {
    return null;
  }
}

/// The off form in the same directive family as the directive the first
/// request already sent: each wire codec that carried that family carries
/// its off sibling (effort `none`, a disabled toggle, or a zero budget), so
/// the retry differs in a way the route understands. Without a first
/// directive the protocol family decides.
NativeThinkingDirective _familyOffDirective(
  NativeThinkingDirective? directive,
  String protocol,
) {
  return switch (directive) {
    GoogleLevelDirective() ||
    GoogleBudgetDirective() => const GoogleBudgetDirective(0),
    AnthropicAdaptiveDirective() ||
    AnthropicBudgetDirective() ||
    NativeThinkingEffortDirective() => const ThinkingToggleDirective(
      enabled: false,
    ),
    OpenAiEffortDirective() => const OpenAiEffortDirective('none'),
    ResponsesReasoningDirective() => const ResponsesReasoningDirective(
      effort: 'none',
    ),
    ThinkingToggleDirective() => const ThinkingToggleDirective(enabled: false),
    _ =>
      protocol.contains('anthropic')
          ? const ThinkingToggleDirective(enabled: false)
          : const OpenAiEffortDirective('none'),
  };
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
