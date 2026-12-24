import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/theme/app_typography.dart';

import '../../../../../utils/app_platform.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import '../../../domain/models/device_suspended_request.dart';
import '../../bloc/conversation_input_cubit.dart';
import '../../utils/numbered_label.dart';
import 'permission_request_presentation.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';

final _needsCommandOverride = RegExp(r'[^\x00-\x7F]|[\r\x1C-\x1E]');
final _commandDisplayControl = RegExp(
  r'[\r\x1C-\x1E\u0085\u061C\u200E\u200F\u2028-\u202E\u2066-\u2069]',
);

class _CommandPreview extends StatelessWidget {
  const _CommandPreview(this.source, this.style);

  final String source;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    // Force source order per paragraph and expose any input that could undo it.
    final display = StringBuffer()..write('\u202D');
    final sourceOffsets = [0, 0];
    for (var i = 0; i < source.length; i++) {
      final char = source[i];
      final shown = _commandDisplayControl.hasMatch(char)
          ? '\\u{${char.codeUnitAt(0).toRadixString(16).toUpperCase()}}'
          : char == '\n'
          ? '\n\u202D'
          : char == r'\'
          ? r'\\'
          : char;
      display.write(shown);
      for (var j = 1; j < shown.length; j++) {
        sourceOffsets.add(char == '\n' ? i + 1 : i);
      }
      sourceOffsets.add(i + 1);
    }

    void copy(EditableTextState? editable) {
      final selection = editable?.textEditingValue.selection;
      if (selection == null || !selection.isValid || selection.isCollapsed) return;
      final text = source.substring(sourceOffsets[selection.start], sourceOffsets[selection.end]);
      if (text.isNotEmpty) unawaited(Clipboard.setData(ClipboardData(text: text)));
    }

    return Actions(
      actions: {
        CopySelectionTextIntent: CallbackAction<CopySelectionTextIntent>(
          onInvoke: (_) =>
              copy(FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>()),
        ),
      },
      child: SelectableText.rich(
        TextSpan(text: display.toString(), style: style),
        textDirection: TextDirection.ltr,
        contextMenuBuilder: (context, editable) => AdaptiveTextSelectionToolbar.buttonItems(
          anchors: editable.contextMenuAnchors,
          buttonItems: [
            for (final item in editable.contextMenuButtonItems)
              if (item.type == ContextMenuButtonType.copy)
                item.copyWith(
                  onPressed: () {
                    copy(editable);
                    editable.hideToolbar();
                  },
                )
              else
                item,
          ],
        ),
      ),
    );
  }
}

class PermissionRequestCard extends StatefulWidget {
  final DeviceSuspendedRequest request;
  final Color borderColor;

  const PermissionRequestCard({
    super.key,
    required this.request,
    required this.borderColor,
  });

  @override
  State<PermissionRequestCard> createState() => _PermissionRequestCardState();
}

class _PermissionRequestCardState extends State<PermissionRequestCard> {
  final TextEditingController _denyCommentController = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  bool _showDenyComment = false;

  @override
  void initState() {
    super.initState();
    if (!AppPlatform.isMobile) {
      _requestFocusIfIdle();
    }
  }

  /// Desktop number keys approve a request, so only take focus when no other
  /// widget owns it; a waiting card must never steal focus from the composer.
  void _requestFocusIfIdle() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary != null && primary != FocusManager.instance.rootScope && primary.context != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void didUpdateWidget(covariant PermissionRequestCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.requestId != widget.request.requestId) {
      setState(() {
        _showDenyComment = false;
        _denyCommentController.clear();
      });
      if (!AppPlatform.isMobile) {
        _requestFocusIfIdle();
      }
    }
  }

  @override
  void dispose() {
    _denyCommentController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (AppPlatform.isMobile || _showDenyComment) {
      return KeyEventResult.ignored;
    }

    if (event is KeyDownEvent) {
      final character = event.character;
      final logicalKey = event.logicalKey;

      final index = _matchDigit(character, logicalKey);
      if (index != null) {
        _triggerOption(index);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  int? _matchDigit(String? character, LogicalKeyboardKey logicalKey) {
    if (character == '1' || character == '١') return 0;
    if (character == '2' || character == '٢') return 1;
    if (character == '3' || character == '٣') return 2;
    if (character == '4' || character == '٤') return 3;

    if (logicalKey == LogicalKeyboardKey.digit1 || logicalKey == LogicalKeyboardKey.numpad1) {
      return 0;
    }
    if (logicalKey == LogicalKeyboardKey.digit2 || logicalKey == LogicalKeyboardKey.numpad2) {
      return 1;
    }
    if (logicalKey == LogicalKeyboardKey.digit3 || logicalKey == LogicalKeyboardKey.numpad3) {
      return 2;
    }
    if (logicalKey == LogicalKeyboardKey.digit4 || logicalKey == LogicalKeyboardKey.numpad4) {
      return 3;
    }

    return null;
  }

  void _triggerOption(int index) {
    switch (index) {
      case 0:
        _approveSuspendedRequest(context, widget.request, 'once');
      case 1:
        _approveSuspendedRequest(context, widget.request, 'session');
      case 2:
        _approveSuspendedRequest(context, widget.request, 'workspace');
      case 3:
        setState(() {
          _showDenyComment = true;
          _denyCommentController.clear();
        });
    }
  }

  Widget _buildDetail(
    BuildContext context,
    PermissionRequestDetail detail,
    TextStyle style,
  ) {
    final label = detail.label;
    final labelSpan = label == null
        ? null
        : TextSpan(
            text: '$label: ',
            style: const TextStyle(fontWeight: FontWeight.w600),
          );
    final mono = AppTypography.mono();
    if (detail.isCommand && _needsCommandOverride.hasMatch(detail.value)) {
      return _CommandPreview(detail.value, style.merge(mono));
    }
        if (labelSpan != null &&
        detail.isLtr && Directionality.of(context) == TextDirection.rtl) {
      // Give the label and value separate paragraphs, not clipboard characters.
      return Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text.rich(TextSpan(style: style, children: [labelSpan])),
          Flexible(
            child: SelectableText.rich(
              TextSpan(text: detail.value, style: style.merge(mono)),
              textDirection: TextDirection.ltr,
            ),
          ),
        ],
      );
    }
    return SelectableText.rich(
      TextSpan(
        style: style,
        children: [
          if (labelSpan != null) labelSpan,
          TextSpan(text: detail.value, style: mono),
        ],
      ),
      textDirection: label == null && detail.isLtr ? TextDirection.ltr : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final presentation = PermissionRequestPresentation.fromRequest(
      widget.request,
      AppLocalizations.of(context)!,
    );
    final showNumbers = !AppPlatform.isMobile;
    final detailStyle = TextStyle(
      color: colorScheme.onSurface,
      fontSize: 13,
      height: 1.45,
    );

    final cardContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.shield_outlined, size: 16, color: colorScheme.tertiary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                presentation.title,
                style: AppTypography.text(
                  context,
                  color: colorScheme.onSurface,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: Color.alphaBlend(
              colorScheme.onSurface.withValues(alpha: 0.07),
              colorScheme.surfaceContainerHighest,
            ),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: widget.borderColor),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var index = 0; index < presentation.details.length; index++) ...[
                if (index > 0) const SizedBox(height: 8),
                _buildDetail(context, presentation.details[index], detailStyle),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        _buildPermissionAction(
          context,
          key: const ValueKey('permission_option_once'),
          label: showNumbers
              ? numberedLabel(
                  1,
                  AppLocalizations.of(context)!.permissionAllowOnce,
                )
              : AppLocalizations.of(context)!.permissionAllowOnce,
          onTap: () => _approveSuspendedRequest(context, widget.request, 'once'),
          primary: true,
        ),
        const SizedBox(height: 8),
        _buildPermissionAction(
          context,
          key: const ValueKey('permission_option_session'),
          label: showNumbers
              ? numberedLabel(
                  2,
                  AppLocalizations.of(context)!.permissionAllowSession,
                )
              : AppLocalizations.of(context)!.permissionAllowSession,
          onTap: () => _approveSuspendedRequest(context, widget.request, 'session'),
        ),
        const SizedBox(height: 8),
        _buildPermissionAction(
          context,
          key: const ValueKey('permission_option_workspace'),
          label: showNumbers
              ? numberedLabel(
                  3,
                  AppLocalizations.of(context)!.permissionAllowWorkspace,
                )
              : AppLocalizations.of(context)!.permissionAllowWorkspace,
          onTap: () => _approveSuspendedRequest(context, widget.request, 'workspace'),
        ),
        const SizedBox(height: 8),
        _buildPermissionAction(
          context,
          key: const ValueKey('permission_option_deny'),
          label: showNumbers
              ? numberedLabel(4, AppLocalizations.of(context)!.deny)
              : AppLocalizations.of(context)!.deny,
          onTap: () {
            setState(() {
              _showDenyComment = !_showDenyComment;
              if (!_showDenyComment) {
                _denyCommentController.clear();
              }
            });
          },
        ),
        if (_showDenyComment) ...[
          const SizedBox(height: 10),
          TextField(
            cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,
            key: const ValueKey('permission_deny_comment_input'),
            controller: _denyCommentController,
            minLines: 1,
            maxLines: 3,
            decoration: InputDecoration(
              hintText: AppLocalizations.of(context)!.permissionDenyHint,
              hintStyle: AppTypography.text(context, fontSize: 13),
              filled: true,
              fillColor: colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.25,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: widget.borderColor),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: widget.borderColor),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              key: const ValueKey('permission_deny_submit_button'),
              onPressed: () => _denySuspendedRequest(context, widget.request),
              child: Text(AppLocalizations.of(context)!.submit),
            ),
          ),
        ],
      ],
    );

    return Focus(
      focusNode: _focusNode,
      onKeyEvent: _handleKeyEvent,
      child: cardContent,
    );
  }

  void _approveSuspendedRequest(
    BuildContext context,
    DeviceSuspendedRequest request,
    String scope,
  ) {
    setState(() {
      _showDenyComment = false;
      _denyCommentController.clear();
    });
    unawaited(
      context.read<ConversationInputCubit>().approvePendingSuspendedRequest(
        request: request,
        scope: scope,
      ),
    );
  }

  void _denySuspendedRequest(
    BuildContext context,
    DeviceSuspendedRequest request,
  ) {
    final comment = _denyCommentController.text.trim();
    setState(() {
      _showDenyComment = false;
      _denyCommentController.clear();
    });
    unawaited(
      context.read<ConversationInputCubit>().denyPendingSuspendedRequest(
        request: request,
        comment: comment.isEmpty ? null : comment,
      ),
    );
  }

  Widget _buildPermissionAction(
    BuildContext context, {
    required String label,
    required VoidCallback onTap,
    bool primary = false,
    Key? key,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: primary
              ? colorScheme.surfaceContainerHighest.withValues(alpha: 0.5)
              : colorScheme.surfaceContainerHighest.withValues(alpha: 0.28),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: primary ? colorScheme.primary.withValues(alpha: 0.25) : colorScheme.outline.withValues(alpha: 0.18),
          ),
        ),
        child: Text(
          label,
          style: AppTypography.text(
            context,
            color: colorScheme.onSurface,
            fontSize: 13,
            fontWeight: primary ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
