import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../../../../utils/app_platform.dart';
import '../../../domain/models/device_suspended_request.dart';
import '../../bloc/conversation_input_cubit.dart';
import '../../utils/text_utils.dart';
import '../multiline_submission_shortcuts.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';
import 'waiting_card_frame.dart';

class ClarifyingQuestionCard extends StatefulWidget {
  final DeviceSuspendedRequest request;
  final Color borderColor;
  final bool highlighted;
  final bool translucent;

  const ClarifyingQuestionCard({
    super.key,
    required this.request,
    required this.borderColor,
    this.highlighted = false,
    this.translucent = true,
  });

  @override
  State<ClarifyingQuestionCard> createState() => _ClarifyingQuestionCardState();
}

class _ClarifyingQuestionCardState extends State<ClarifyingQuestionCard> {
  final TextEditingController _clarifyingAnswerController = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  int _currentQuestionIndex = 0;
  final Map<int, String> _userAnswers = {};
  bool _customInputMode = false;

  @override
  void initState() {
    super.initState();
    // Auto-request focus for key detection on desktop only when idle.
    if (!AppPlatform.isMobile) {
      _requestFocusIfIdle();
    }
  }

  /// Desktop number keys answer a question, so only take focus when no other
  /// widget owns it; a waiting card must never steal focus from the composer.
  void _requestFocusIfIdle() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary != null && primary != FocusManager.instance.rootScope && primary.context != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void didUpdateWidget(covariant ClarifyingQuestionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.requestId != widget.request.requestId) {
      _resetRequestState();
      if (!AppPlatform.isMobile) {
        _requestFocusIfIdle();
      }
    }
  }

  @override
  void dispose() {
    _clarifyingAnswerController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _resetRequestState() {
    _currentQuestionIndex = 0;
    _userAnswers.clear();
    _customInputMode = false;
    _clarifyingAnswerController.clear();
  }

  bool _isCustomAnswerVisible(List<String> options) => _customInputMode || options.isEmpty;

  void _submitCustomAnswer() {
    final text = _clarifyingAnswerController.text.trim();
    if (text.isEmpty) return;
    unawaited(_handleAnswerSelected(widget.request, text));
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (AppPlatform.isMobile) {
      return KeyEventResult.ignored;
    }
    final questions = widget.request.questions;
    if (questions.isEmpty || _currentQuestionIndex >= questions.length) {
      return KeyEventResult.ignored;
    }
    final optionsRaw = questions[_currentQuestionIndex]['options'];
    final options = optionsRaw is List ? optionsRaw.map((o) => o.toString()).toList() : const <String>[];
    if (_isCustomAnswerVisible(options)) {
      return KeyEventResult.ignored;
    }

    if (event is KeyDownEvent) {
      final index = _matchDigit(event.character, event.logicalKey);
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
    if (character == '5' || character == '٥') return 4;

    if (logicalKey == LogicalKeyboardKey.digit1 || logicalKey == LogicalKeyboardKey.numpad1) return 0;
    if (logicalKey == LogicalKeyboardKey.digit2 || logicalKey == LogicalKeyboardKey.numpad2) return 1;
    if (logicalKey == LogicalKeyboardKey.digit3 || logicalKey == LogicalKeyboardKey.numpad3) return 2;
    if (logicalKey == LogicalKeyboardKey.digit4 || logicalKey == LogicalKeyboardKey.numpad4) return 3;
    if (logicalKey == LogicalKeyboardKey.digit5 || logicalKey == LogicalKeyboardKey.numpad5) return 4;

    return null;
  }

  void _triggerOption(int index) {
    final questionsList = widget.request.questions;
    if (_currentQuestionIndex >= questionsList.length) return;

    final currentQuestionData = questionsList[_currentQuestionIndex];
    final optionsRaw = currentQuestionData['options'];
    final List<String> options = [];
    if (optionsRaw is List) {
      options.addAll(optionsRaw.map((o) => o.toString()));
    }

    final hasPredefinedOptions = options.isNotEmpty;
    if (hasPredefinedOptions) {
      if (index < options.length) {
        unawaited(_handleAnswerSelected(widget.request, options[index]));
      } else if (index == options.length) {
        setState(() {
          _customInputMode = true;
          _clarifyingAnswerController.clear();
        });
      } else if (index == options.length + 1) {
        unawaited(_handleAnswerSelected(widget.request, 'user skipped this question'));
      }
    } else if (index == 0) {
      unawaited(_handleAnswerSelected(widget.request, 'user skipped this question'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    final questionsList = widget.request.questions;
    if (questionsList.isEmpty) {
      return const SizedBox.shrink();
    }

    if (_currentQuestionIndex >= questionsList.length) {
      _currentQuestionIndex = questionsList.length - 1;
    }
    if (_currentQuestionIndex < 0) {
      _currentQuestionIndex = 0;
    }

    final currentQuestionData = questionsList[_currentQuestionIndex];
    final questionText = currentQuestionData['question']?.toString() ?? 'Clarifying Question';
    final questionDirection = TextUtils.getTextDirection(questionText);
    final optionsRaw = currentQuestionData['options'];
    final List<String> options = [];
    if (optionsRaw is List) {
      options.addAll(optionsRaw.map((o) => o.toString()));
    }

    final isCustomMode = _isCustomAnswerVisible(options);
    final hasPrevious = _currentQuestionIndex > 0;

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          questionText,
          textDirection: questionDirection,
          textAlign: questionDirection == TextDirection.rtl ? TextAlign.right : TextAlign.left,
          style: TextStyle(
            color: colorScheme.onSurface,
            fontSize: 13,
            height: 1.45,
          ),
        ),
        if (isCustomMode) ...[
          const SizedBox(height: 10),
          MultilineSubmissionShortcuts(
            controller: _clarifyingAnswerController,
            onSubmit: _submitCustomAnswer,
            child: ValueListenableBuilder<TextEditingValue>(
              valueListenable: _clarifyingAnswerController,
              builder: (context, value, _) {
                final textDirection = TextUtils.getTextDirection(value.text);
                return TextField(
                  cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,
                  key: const Key('clarifying_question_input'),
                  controller: _clarifyingAnswerController,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  minLines: 2,
                  maxLines: 8,
                  textDirection: textDirection,
                  textAlign: textDirection == TextDirection.rtl ? TextAlign.right : TextAlign.left,
                  style: AppTypography.text(context, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: l10n.clarifyingAnswerHint,
                    hintStyle: AppTypography.text(
                      context,
                      fontSize: 13,
                      color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                    ),
                    filled: true,
                    fillColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.15),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: widget.borderColor),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: colorScheme.primary, width: 1.5),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );

    final Widget actions = isCustomMode
        ? WaitingCardActions(
            children: [
              if (hasPrevious)
                WaitingCardIconButton(
                  key: const Key('back_to_previous_question_btn'),
                  icon: Icons.arrow_back_rounded,
                  tooltip: l10n.clarifyingBackToPrevious,
                  onPressed: () => setState(() {
                    _currentQuestionIndex--;
                    _customInputMode = false;
                    _clarifyingAnswerController.clear();
                  }),
                ),
              if (options.isNotEmpty)
                WaitingCardIconButton(
                  key: const Key('back_to_options_btn'),
                  icon: Icons.arrow_back_rounded,
                  tooltip: l10n.clarifyingBackToOptions,
                  onPressed: () => setState(() => _customInputMode = false),
                ),
              WaitingCardIconButton(
                key: const Key('submit_question_answer_btn'),
                icon: Icons.send_rounded,
                tooltip: l10n.clarifyingSubmitCustomAnswer,
                emphasised: true,
                onPressed: _submitCustomAnswer,
              ),
              WaitingCardActionButton(
                key: const Key('skip_this_question_btn'),
                label: l10n.clarifyingSkipQuestion,
                onTap: () => _handleAnswerSelected(widget.request, 'user skipped this question'),
              ),
            ],
          )
        : LayoutBuilder(
            builder: (context, constraints) => _ClarifyingActionFlow(
              maxWidth: constraints.maxWidth,
              items: [
                if (hasPrevious)
                  _ClarifyingFlowItem(
                    width: 36,
                    widget: WaitingCardIconButton(
                      key: const Key('back_to_previous_question_btn'),
                      icon: Icons.arrow_back_rounded,
                      tooltip: l10n.clarifyingBackToPrevious,
                      onPressed: () => setState(() {
                        _currentQuestionIndex--;
                        _customInputMode = false;
                      }),
                    ),
                  ),
                for (var i = 0; i < options.length; i++)
                  _optionItem(
                    context,
                    maxWidth: constraints.maxWidth,
                    key: Key('predefined_option_${i + 1}'),
                    label: options[i],
                    onTap: () => _handleAnswerSelected(widget.request, options[i]),
                  ),
                _textItem(
                  context,
                  maxWidth: constraints.maxWidth,
                  key: const Key('custom_answer_option'),
                  label: l10n.clarifyingTypeCustomAnswer,
                  onTap: () => setState(() {
                    _customInputMode = true;
                    _clarifyingAnswerController.clear();
                  }),
                ),
                _textItem(
                  context,
                  maxWidth: constraints.maxWidth,
                  key: const Key('skip_this_question_btn'),
                  label: l10n.clarifyingSkipQuestion,
                  keepWithPrevious: true,
                  onTap: () => _handleAnswerSelected(widget.request, 'user skipped this question'),
                ),
              ],
            ),
          );

    return Focus(
      focusNode: _focusNode,
      onKeyEvent: _handleKeyEvent,
      child: WaitingCardFrame(
        icon: Icons.help_outline_rounded,
        title: l10n.clarifyingQuestionTitle,
        titleTrailing: Text(
          l10n.clarifyingQuestionProgress(_currentQuestionIndex + 1, questionsList.length),
          key: const Key('clarifying_question_count'),
          style: AppTypography.text(
            context,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
          ),
        ),
        highlighted: widget.highlighted,
        translucent: widget.translucent,
        body: body,
        actions: actions,
      ),
    );
  }

  _ClarifyingFlowItem _optionItem(
    BuildContext context, {
    required double maxWidth,
    required Key key,
    required String label,
    required VoidCallback onTap,
  }) {
    final width = _labelButtonWidth(context, label);
    final fullWidth = width > maxWidth * 0.58;
    return _ClarifyingFlowItem(
      width: fullWidth ? maxWidth : width,
      fullWidth: fullWidth,
      widget: WaitingCardActionButton(
        key: key,
        label: label,
        fullWidth: fullWidth,
        labelDirection: TextUtils.getTextDirection(label),
        onTap: onTap,
      ),
    );
  }

  _ClarifyingFlowItem _textItem(
    BuildContext context, {
    required double maxWidth,
    required Key key,
    required String label,
    required VoidCallback onTap,
    bool keepWithPrevious = false,
  }) {
    final width = _labelButtonWidth(context, label);
    final fullWidth = width > maxWidth;
    return _ClarifyingFlowItem(
      width: fullWidth ? maxWidth : width,
      fullWidth: fullWidth,
      keepWithPrevious: keepWithPrevious,
      widget: WaitingCardActionButton(
        key: key,
        label: label,
        fullWidth: fullWidth,
        labelDirection: TextUtils.getTextDirection(label),
        onTap: onTap,
      ),
    );
  }

  double _labelButtonWidth(BuildContext context, String label) {
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, height: 1.25),
      ),
      textDirection: TextUtils.getTextDirection(label),
      maxLines: 1,
    )..layout();
    final width = painter.width + 24 + 2;
    painter.dispose();
    return width;
  }

  Future<void> _handleAnswerSelected(
    DeviceSuspendedRequest request,
    String answerText,
  ) async {
    final questionsList = request.questions;
    _userAnswers[_currentQuestionIndex] = answerText;

    if (_currentQuestionIndex < questionsList.length - 1) {
      setState(() {
        _currentQuestionIndex++;
        _customInputMode = false;
        _clarifyingAnswerController.clear();
      });
      return;
    }

    final answersPayload = <Map<String, String>>[];
    for (var i = 0; i < questionsList.length; i += 1) {
      final qText = questionsList[i]['question']?.toString() ?? '';
      final ansText = _userAnswers[i] ?? '';
      answersPayload.add({
        'question': qText,
        'answer': ansText,
      });
    }

    await context.read<ConversationInputCubit>().answerPendingSuspendedRequest(
      request: request,
      answer: jsonEncode(answersPayload),
    );

    if (!mounted) return;
    setState(_resetRequestState);
  }
}

class _ClarifyingFlowItem {
  const _ClarifyingFlowItem({
    required this.width,
    required this.widget,
    this.fullWidth = false,
    this.keepWithPrevious = false,
  });

  final double width;
  final Widget widget;
  final bool fullWidth;
  final bool keepWithPrevious;
}

class _ClarifyingFlowRow {
  _ClarifyingFlowRow(this.items, this.width, {this.fullWidth = false});

  final List<_ClarifyingFlowItem> items;
  double width;
  final bool fullWidth;
}

/// Packs short options on one line, puts long options on their own line, and
/// never leaves Skip alone when it fits beside the control before it.
class _ClarifyingActionFlow extends StatelessWidget {
  const _ClarifyingActionFlow({required this.items, required this.maxWidth});

  final List<_ClarifyingFlowItem> items;
  final double maxWidth;

  static const double _gap = 8;

  List<_ClarifyingFlowRow> _pack() {
    final rows = <_ClarifyingFlowRow>[];
    var current = <_ClarifyingFlowItem>[];
    var currentWidth = 0.0;
    void flush() {
      if (current.isEmpty) return;
      rows.add(_ClarifyingFlowRow(current, currentWidth));
      current = [];
      currentWidth = 0;
    }

    for (final item in items) {
      if (item.fullWidth) {
        flush();
        rows.add(_ClarifyingFlowRow([item], maxWidth, fullWidth: true));
        continue;
      }
      final nextWidth = current.isEmpty ? item.width : currentWidth + _gap + item.width;
      if (current.isNotEmpty && nextWidth > maxWidth) {
        flush();
        current.add(item);
        currentWidth = item.width;
      } else {
        current.add(item);
        currentWidth = nextWidth;
      }
    }
    flush();

    if (rows.length >= 2) {
      final last = rows.last;
      final previous = rows[rows.length - 2];
      if (!last.fullWidth &&
          !previous.fullWidth &&
          last.items.length == 1 &&
          last.items.single.keepWithPrevious &&
          previous.items.isNotEmpty) {
        final candidate = previous.items.last;
        if (candidate.width + _gap + last.items.single.width <= maxWidth) {
          previous.items.removeLast();
          previous.width = previous.items.isEmpty
              ? 0
              : previous.items.fold<double>(0, (sum, item) => sum + item.width) + _gap * (previous.items.length - 1);
          last.items.insert(0, candidate);
          last.width = last.items.fold<double>(0, (sum, item) => sum + item.width) + _gap;
          if (previous.items.isEmpty) rows.removeAt(rows.length - 2);
        }
      }
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final rows = _pack();
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var rowIndex = 0; rowIndex < rows.length; rowIndex++)
            Padding(
              padding: EdgeInsets.only(top: rowIndex == 0 ? 0 : 6),
              child: rows[rowIndex].fullWidth
                  ? SizedBox(width: maxWidth, child: rows[rowIndex].items.single.widget)
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        for (var i = 0; i < rows[rowIndex].items.length; i++) ...[
                          if (i > 0) const SizedBox(width: _gap),
                          rows[rowIndex].items[i].widget,
                        ],
                      ],
                    ),
            ),
        ],
      ),
    );
  }
}
