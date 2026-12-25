import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../../../../utils/app_platform.dart';
import '../../../domain/models/device_suspended_request.dart';
import '../../bloc/conversation_input_cubit.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';
import 'permission_request_presentation.dart';
import 'waiting_card_frame.dart';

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
  final bool highlighted;
  final bool translucent;

  const PermissionRequestCard({
    super.key,
    required this.request,
    required this.borderColor,
    this.highlighted = false,
    this.translucent = true,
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

  void _toggleDenyComment() {
    setState(() {
      _showDenyComment = !_showDenyComment;
      if (!_showDenyComment) {
        _denyCommentController.clear();
      }
    });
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
    if (labelSpan != null && detail.isLtr && Directionality.of(context) == TextDirection.rtl) {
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

  Future<void> _openAlwaysAllowMenu(BuildContext context, BuildContext buttonContext) async {
    final l10n = AppLocalizations.of(context)!;
    final box = buttonContext.findRenderObject() as RenderBox?;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    final position = box != null && overlay != null
        ? RelativeRect.fromRect(
            Rect.fromPoints(
              box.localToGlobal(Offset.zero, ancestor: overlay),
              box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
            ),
            Offset.zero & overlay.size,
          )
        : RelativeRect.fill;
    final scope = await showMenu<String>(
      context: context,
      position: position,
      items: [
        PopupMenuItem<String>(
          key: const ValueKey('permission_option_session'),
          value: 'session',
          child: Text(l10n.permissionAllowSession),
        ),
        PopupMenuItem<String>(
          key: const ValueKey('permission_option_workspace'),
          value: 'workspace',
          child: Text(l10n.permissionAllowWorkspace),
        ),
      ],
    );
    if (scope == null || !mounted) return;
    _approveSuspendedRequest(context, widget.request, scope);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    final presentation = PermissionRequestPresentation.fromRequest(widget.request, l10n);
    final detailStyle = TextStyle(
      color: colorScheme.onSurface,
      fontSize: 12.5,
      height: 1.4,
    );

    final details = Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          colorScheme.onSurface.withValues(alpha: 0.06),
          colorScheme.surfaceContainerHighest,
        ),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: widget.borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var index = 0; index < presentation.details.length; index++) ...[
            if (index > 0) const SizedBox(height: 6),
            _buildDetail(context, presentation.details[index], detailStyle),
          ],
        ],
      ),
    );

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        details,
        if (_showDenyComment) ...[
          const SizedBox(height: 10),
          TextField(
            cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,
            key: const ValueKey('permission_deny_comment_input'),
            controller: _denyCommentController,
            minLines: 1,
            maxLines: 3,
            decoration: InputDecoration(
              hintText: l10n.permissionDenyHint,
              hintStyle: AppTypography.text(context, fontSize: 13),
              filled: true,
              fillColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.25),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(9),
                borderSide: BorderSide(color: widget.borderColor),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(9),
                borderSide: BorderSide(color: widget.borderColor),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: WaitingCardActionButton(
              key: const ValueKey('permission_deny_submit_button'),
              label: l10n.submit,
              emphasised: true,
              onTap: () => _denySuspendedRequest(context, widget.request),
            ),
          ),
        ],
      ],
    );

    final actions = WaitingCardActions(
      children: [
        WaitingCardActionButton(
          key: const ValueKey('permission_option_deny'),
          label: l10n.permissionDeny,
          onTap: _toggleDenyComment,
        ),
        Builder(
          builder: (buttonContext) => WaitingCardActionButton(
            key: const ValueKey('permission_option_always'),
            label: l10n.permissionAlwaysAllow,
            icon: Icons.arrow_drop_down,
            onTap: () => unawaited(_openAlwaysAllowMenu(context, buttonContext)),
          ),
        ),
        WaitingCardActionButton(
          key: const ValueKey('permission_option_once'),
          label: l10n.permissionAllowOnce,
          emphasised: true,
          onTap: () => _approveSuspendedRequest(context, widget.request, 'once'),
        ),
      ],
    );

    return Focus(
      focusNode: _focusNode,
      onKeyEvent: _handleKeyEvent,
      child: WaitingCardFrame(
        icon: Icons.shield_outlined,
        title: presentation.title,
        highlighted: widget.highlighted,
        translucent: widget.translucent,
        body: body,
        actions: actions,
      ),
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
}
