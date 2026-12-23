import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../../domain/models/device_suspended_request.dart';
import '../../bloc/conversation_input_cubit.dart';
import '../../utils/text_utils.dart';

/// Composer card for a server-initiated MCP elicitation (`elicitation/create`).
///
/// Values typed here go only into the response command for this request. They
/// are never written to Client state, caches, the timeline or logs, and the
/// controllers are cleared as soon as the form is submitted or dismissed.
class ElicitationRequestCard extends StatefulWidget {
  final DeviceSuspendedRequest request;
  final Color borderColor;

  const ElicitationRequestCard({
    super.key,
    required this.request,
    required this.borderColor,
  });

  @override
  State<ElicitationRequestCard> createState() => _ElicitationRequestCardState();
}

class _ElicitationRequestCardState extends State<ElicitationRequestCard> {
  final Map<String, TextEditingController> _textControllers = {};
  final Map<String, bool> _boolValues = {};
  final Map<String, String?> _enumValues = {};
  String? _missingField;
  String? _invalidField;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _resetFields();
  }

  @override
  void didUpdateWidget(covariant ElicitationRequestCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.requestId != widget.request.requestId) {
      _resetFields();
    }
  }

  void _resetFields() {
    _disposeControllers();
    _boolValues.clear();
    _enumValues.clear();
    _missingField = null;
    _invalidField = null;
    _submitting = false;
    if (!widget.request.hasValidElicitationForm) return;
    for (final field in widget.request.elicitationFields) {
      if (field.isBoolean) {
        _boolValues[field.name] = false;
      } else if (field.isEnum) {
        _enumValues[field.name] = null;
      } else {
        _textControllers[field.name] = TextEditingController();
      }
    }
  }

  void _disposeControllers() {
    for (final controller in _textControllers.values) {
      controller.clear();
      controller.dispose();
    }
    _textControllers.clear();
  }

  void _clearValues() {
    for (final controller in _textControllers.values) {
      controller.clear();
    }
    _boolValues.updateAll((_, _) => false);
    _enumValues.updateAll((_, _) => null);
  }

  @override
  void dispose() {
    _disposeControllers();
    super.dispose();
  }

  String _typeLabel(AppLocalizations l10n, String type) {
    switch (type) {
      case 'number':
        return l10n.elicitationRequestFieldTypeNumber;
      case 'integer':
        return l10n.elicitationRequestFieldTypeInteger;
      case 'boolean':
        return l10n.elicitationRequestFieldTypeBoolean;
      default:
        return l10n.elicitationRequestFieldTypeString;
    }
  }

  Future<void> _accept() async {
    if (_submitting || !widget.request.hasValidElicitationForm) return;
    final fields = widget.request.elicitationFields;
    final values = <String, dynamic>{};
    for (final field in fields) {
      if (field.isBoolean) {
        values[field.name] = _boolValues[field.name] ?? false;
        continue;
      }
      if (field.isEnum && !field.masked) {
        final selected = _enumValues[field.name];
        if (selected == null || selected.isEmpty) {
          if (field.required) {
            setState(() {
              _missingField = field.label;
              _invalidField = null;
            });
            return;
          }
          continue;
        }
        values[field.name] = selected;
        continue;
      }
      final raw = _textControllers[field.name]?.text ?? '';
      if (raw.trim().isEmpty) {
        if (field.required) {
          setState(() {
            _missingField = field.label;
            _invalidField = null;
          });
          return;
        }
        continue;
      }
      if (field.isInteger) {
        final parsed = int.tryParse(raw.trim());
        if (parsed == null || !_withinNumericBounds(field, parsed)) {
          setState(() {
            _invalidField = field.label;
            _missingField = null;
          });
          return;
        }
        values[field.name] = parsed;
      } else if (field.isNumber) {
        final parsed = num.tryParse(raw.trim());
        if (parsed == null || !parsed.isFinite || !_withinNumericBounds(field, parsed)) {
          setState(() {
            _invalidField = field.label;
            _missingField = null;
          });
          return;
        }
        values[field.name] = parsed;
      } else {
        if (field.isEnum &&
            !field.options.any((option) => option.value == raw)) {
          setState(() {
            _invalidField = field.label;
            _missingField = null;
          });
          return;
        }
        final length = raw.runes.length;
        if ((field.minLength != null && length < field.minLength!) ||
            (field.maxLength != null && length > field.maxLength!)) {
          setState(() {
            _invalidField = field.label;
            _missingField = null;
          });
          return;
        }
        values[field.name] = raw;
      }
    }
    if (fields.isNotEmpty && values.isEmpty) {
      String? missing;
      for (final field in fields) {
        if (field.required) {
          missing = field.label;
          break;
        }
      }
      setState(() {
        _missingField = missing ?? '—';
        _invalidField = null;
      });
      return;
    }
    setState(() {
      _missingField = null;
      _invalidField = null;
      _submitting = true;
    });
    final cubit = context.read<ConversationInputCubit>();
    _clearValues();
    await cubit.submitElicitationResponse(
      request: widget.request,
      content: values,
    );
    if (mounted) {
      setState(() => _submitting = false);
    }
  }

  bool _withinNumericBounds(ElicitationRequestFieldSpec field, num value) {
    if (field.minimum != null && value < field.minimum!) return false;
    if (field.maximum != null && value > field.maximum!) return false;
    return true;
  }

  Future<void> _respond(String action) async {
    if (_submitting) return;
    setState(() => _submitting = true);
    final cubit = context.read<ConversationInputCubit>();
    _clearValues();
    await cubit.respondElicitationRequest(
      request: widget.request,
      action: action,
    );
    if (mounted) {
      setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    final validForm = widget.request.hasValidElicitationForm;
    final fields = validForm
        ? widget.request.elicitationFields
        : const <ElicitationRequestFieldSpec>[];
    final connector = widget.request.elicitationServerName;
    final message = widget.request.elicitationMessage;

    return Column(
      key: const Key('elicitation_request_card'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.fact_check_outlined,
              size: 16,
              color: colorScheme.secondary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.elicitationRequestTitle,
                    style: AppTypography.text(
                      context,
                      color: colorScheme.onSurface,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (connector.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      l10n.elicitationRequestConnector(connector),
                      key: const Key('elicitation_request_connector'),
                      style: AppTypography.text(
                        context,
                        color: colorScheme.onSurfaceVariant,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
        if (message.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: widget.borderColor),
            ),
            child: Text(
              message,
              key: const Key('elicitation_request_message'),
              textDirection: TextUtils.getTextDirection(message),
              style: AppTypography.text(
                context,
                color: colorScheme.onSurface,
                fontSize: 13,
                height: 1.45,
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        for (final field in fields) ...[
          _buildField(context, l10n, field),
          const SizedBox(height: 10),
        ],
        if (_missingField != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              l10n.elicitationRequestMissingField(_missingField!),
              key: const Key('elicitation_request_error'),
              style: AppTypography.text(
                context,
                color: colorScheme.error,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        if (_invalidField != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              l10n.elicitationRequestInvalidValue(_invalidField!),
              key: const Key('elicitation_request_error'),
              style: AppTypography.text(
                context,
                color: colorScheme.error,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.end,
          children: [
            OutlinedButton(
              key: const Key('elicitation_cancel_btn'),
              onPressed: _submitting ? null : () => _respond('cancel'),
              child: Text(l10n.elicitationRequestCancel),
            ),
            OutlinedButton(
              key: const Key('elicitation_decline_btn'),
              onPressed: _submitting ? null : () => _respond('decline'),
              child: Text(l10n.elicitationRequestDecline),
            ),
            if (validForm)
              FilledButton.icon(
                key: const Key('elicitation_accept_btn'),
                onPressed: _submitting ? null : _accept,
                icon: const Icon(Icons.check_rounded, size: 16),
                label: Text(l10n.elicitationRequestAccept),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildField(
    BuildContext context,
    AppLocalizations l10n,
    ElicitationRequestFieldSpec field,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final isEnumDropdown = field.isEnum && !field.masked;
    final isTextInput = !field.isBoolean && !isEnumDropdown;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    field.label,
                    style: AppTypography.text(
                      context,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onSurface,
                    ),
                  ),
                  if (field.description.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      field.description,
                      textDirection: TextUtils.getTextDirection(field.description),
                      style: AppTypography.text(
                        context,
                        fontSize: 11,
                        color: colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
                      ),
                    ),
                  ],
                  if (field.displayName != field.label) ...[
                    const SizedBox(height: 2),
                    Text(
                      field.displayName,
                      style: AppTypography.mono(
                        fontSize: 10,
                        color: colorScheme.onSurfaceVariant.withValues(alpha: 0.65),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  _typeLabel(l10n, field.type),
                  key: Key('elicitation_field_type_${field.name}'),
                  style: AppTypography.text(
                    context,
                    fontSize: 10,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  field.required
                      ? l10n.elicitationRequestRequired
                      : l10n.elicitationRequestOptional,
                  key: Key('elicitation_field_requirement_${field.name}'),
                  style: AppTypography.text(
                    context,
                    fontSize: 10,
                    fontWeight: field.required ? FontWeight.w600 : FontWeight.w400,
                    color: field.required
                        ? colorScheme.error
                        : colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (field.isBoolean)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Switch(
              key: Key('elicitation_bool_${field.name}'),
              value: _boolValues[field.name] ?? false,
              onChanged: _submitting
                  ? null
                  : (value) => setState(() => _boolValues[field.name] = value),
            ),
          )
        else if (isEnumDropdown)
          Container(
            key: Key('elicitation_enum_${field.name}'),
            width: double.infinity,
            constraints: const BoxConstraints(maxHeight: 224),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: widget.borderColor),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: RadioGroup<String>(
                  groupValue: _enumValues[field.name],
                  onChanged: _submitting
                      ? (_) {}
                      : (value) => setState(() => _enumValues[field.name] = value),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var index = 0; index < field.options.length; index++)
                        RadioListTile<String>(
                          key: Key('elicitation_enum_option_${field.name}_$index'),
                          value: field.options[index].value,
                          enabled: !_submitting,
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          controlAffinity: ListTileControlAffinity.leading,
                          selected:
                              _enumValues[field.name] == field.options[index].value,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          title: Text(
                            field.options[index].label,
                            style: AppTypography.text(
                              context,
                              color: colorScheme.onSurface,
                              fontSize: 13,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          )
        else if (isTextInput) ...[
          TextField(
            key: Key('elicitation_input_${field.name}'),
            controller: _textControllers[field.name],
            obscureText: field.masked,
            enableSuggestions: !field.masked,
            autocorrect: !field.masked,
            enableIMEPersonalizedLearning: !field.masked,
            keyboardType: field.isInteger
                ? const TextInputType.numberWithOptions(signed: true)
                : field.isNumber
                ? const TextInputType.numberWithOptions(signed: true, decimal: true)
                : field.format == 'email'
                ? TextInputType.emailAddress
                : field.format == 'uri'
                ? TextInputType.url
                : TextInputType.text,
            textDirection: field.masked ? TextDirection.ltr : null,
            style: AppTypography.text(context, fontSize: 13),
            onSubmitted: (_) => _accept(),
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.15),
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: widget.borderColor),
              ),
            ),
          ),
          if (field.masked) ...[
            const SizedBox(height: 4),
            Text(
              l10n.elicitationRequestMaskedNotice,
              key: Key('elicitation_masked_notice_${field.name}'),
              style: AppTypography.text(
                context,
                fontSize: 10,
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
              ),
            ),
          ],
        ],
      ],
    );
  }
}
