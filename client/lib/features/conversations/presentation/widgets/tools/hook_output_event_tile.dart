import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_row.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// A configured hook's output as one ordinary finished tool row: its own
/// leading icon, one-line title with the source suffix, and a collapsed
/// expandable output body. It carries no tool controls or runtime.
class HookOutputEventTile extends StatefulWidget {
  const HookOutputEventTile({super.key, required this.event});

  final CanonicalEvent event;

  @override
  State<HookOutputEventTile> createState() => _HookOutputEventTileState();
}

class _HookOutputEventTileState extends State<HookOutputEventTile> with SingleTickerProviderStateMixin {
  bool _expanded = false;
  late final AnimationController _expansionController;
  late final Animation<double> _expansionAnimation;

  @override
  void initState() {
    super.initState();
    _expansionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    _expansionController.addStatusListener((status) {
      if (status == AnimationStatus.dismissed || status == AnimationStatus.completed) {
        if (mounted) {
          setState(() {});
        }
      }
    });
    _expansionAnimation = CurvedAnimation(
      parent: _expansionController,
      curve: Curves.easeInOut,
    );
  }

  @override
  void dispose() {
    _expansionController.dispose();
    super.dispose();
  }

  void _toggleExpanded() {
    setState(() {
      _expanded = !_expanded;
      if (_expanded) {
        unawaited(_expansionController.forward());
      } else {
        unawaited(_expansionController.reverse());
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final event = widget.event;
    final keyId = event.messageId ?? event.id;
    final l10n = AppLocalizations.of(context)!;
    final titleColor = Theme.of(
      context,
    ).colorScheme.onSurface.withValues(alpha: 0.7);
    final source = event.hookSource;
    final sourceSuffix = source == null || source.isEmpty ? '' : ' $source';
    final body = event.text.trim();
    final canExpand = body.isNotEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ToolRowHeader(
          inkWellKey: Key('hook-output-event-$keyId'),
          onTap: canExpand ? _toggleExpanded : null,
          statusMark: Icon(
            Icons.phishing_rounded,
            key: const Key('hook-output-icon'),
            size: 18,
            color: Colors.grey.withValues(alpha: 0.7),
          ),
          title: ToolRowTitle(
            title: ToolRowTitleText(
              textKey: Key('hook-output-title-$keyId'),
              textDirection: Directionality.of(context),
              children: [
                TextSpan(
                  text: l10n.hookTitlePrefix,
                  style: ToolRowTitleText.prefixStyle(context),
                ),
                TextSpan(
                  text: event.hookEvent,
                  style: ToolRowTitleText.detailStyle(titleColor),
                ),
                if (sourceSuffix.isNotEmpty)
                  TextSpan(
                    text: sourceSuffix,
                    style: ToolRowTitleText.prefixStyle(context),
                  ),
              ],
            ),
            expanded: _expanded,
            expansionAnimation: _expansionAnimation,
            showChevron: canExpand,
          ),
        ),
        if (canExpand)
          SizeTransition(
            sizeFactor: _expansionAnimation,
            alignment: AlignmentDirectional.topStart,
            child: !_expanded && _expansionController.isDismissed
                ? const SizedBox.shrink()
                : SizedBox(
                    width: double.infinity,
                    child: ToolRowExpandedBox(
                      child: Directionality(
                        textDirection: TextUtils.getTextDirection(body),
                        child: Text(
                          body,
                          key: Key('hook-output-content-$keyId'),
                          style: AppTypography.mono(
                            fontSize: 11,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
      ],
    );
  }
}
