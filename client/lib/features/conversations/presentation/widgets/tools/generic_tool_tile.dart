import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/conversations/presentation/utils/tool_presentation_helper.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/app_markdown_renderer.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/core/presentation/activity/activity_dots_indicator.dart';

/// The body of every tool that has no dedicated view: the effective inputs as
/// readable fields, a thin divider, then the result as fields or text. A text
/// button swaps in exactly the raw input and output JSON.
class GenericToolTile extends StatefulWidget {
  final CanonicalEvent event;

  const GenericToolTile({
    super.key,
    required this.event,
  });

  @override
  State<GenericToolTile> createState() => _GenericToolTileState();
}

class _GenericToolTileState extends State<GenericToolTile> {
  static const int _maxTextChars = 3000;
  static const int _maxStructuredChars = 128000;
  static const int _maxPreviewNodes = 120;
  static const int _maxFields = 40;
  static const int _maxListItems = 40;
  static const int _maxDepth = 3;
  static const int _markdownMinChars = 120;
  static const double _labelWidth = 100;

  bool _showRawJson = false;
  int _previewNodes = 0;

  CanonicalEvent get event => widget.event;

  @override
  Widget build(BuildContext context) {
    _previewNodes = 0;
    if (event.status == EventStatus.running) {
      return _buildRunningIndicator(context);
    }

    if (event.status == EventStatus.error) {
      return _buildErrorState(context);
    }

    final resolved = ToolPresentationHelper.resolveToolCall(event);
    final background = event.background;
    var output = event.toolOutput;
    if (output is String && background != null) {
      final shown = background.withoutModelNotice(output);
      output = shown.isEmpty ? null : shown;
    }

    if (_showRawJson) {
      return Column(
        key: const Key('tool_raw_json_view'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildRawJson(context, output),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: _buildToggle(context),
          ),
        ],
      );
    }

    final inputWidget = _buildInputSection(context, resolved);
    final resultWidget = _buildResultSection(context, output);
    final hasRaw = event.toolInput != null || output != null;

    return Column(
      key: const Key('tool_fields_view'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (inputWidget != null) inputWidget,
        if (inputWidget != null && resultWidget != null) ...[
          const SizedBox(height: 12),
          _buildDivider(context),
          const SizedBox(height: 12),
        ],
        if (resultWidget != null) resultWidget,
        if (hasRaw) ...[
          const SizedBox(height: 6),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: _buildToggle(context),
          ),
        ],
      ],
    );
  }

  Widget _buildDivider(BuildContext context) {
    return Divider(
      height: 1,
      thickness: 1,
      color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.08),
    );
  }

  Widget _buildToggle(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final label = _showRawJson ? l10n.hideOriginalJson : l10n.showOriginalJson;
    return TextButton(
      key: const Key('tool_json_toggle'),
      onPressed: () => setState(() => _showRawJson = !_showRawJson),
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        minimumSize: const Size(0, 28),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
      child: Text(
        label,
        textDirection: TextUtils.getTextDirection(label),
        style: AppTypography.text(
          context,
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }

  // ── Fields view ────────────────────────────────────────────────────────────

  Widget? _buildInputSection(BuildContext context, ResolvedToolCall resolved) {
    final fields = resolved.arguments;
    if (fields.isNotEmpty) return _buildFields(context, fields);
    final input = resolved.input;
    if (input == null) return null;
    if (input is Map && input.isEmpty) return null;
    if (input is String && input.trim().isEmpty) return null;
    return _buildValue(context, input, 0);
  }

  Widget? _buildResultSection(BuildContext context, dynamic output) {
    if (output == null) return null;
    if (output is String) {
      if (output.length > _maxStructuredChars) return _buildText(context, output, 0);
      final trimmed = output.trim();
      if (trimmed.isEmpty) return null;
      final decoded = (trimmed.startsWith('{') || trimmed.startsWith('[')) ? _tryDecode(trimmed) : null;
      if (decoded is Map) {
        final map = decoded.cast<String, dynamic>();
        final contentText = _mcpContentText(map);
        if (contentText != null) return _buildText(context, contentText, 0);
        if (map.isEmpty) return null;
        return _buildFields(context, map);
      }
      if (decoded is List) return _buildValue(context, decoded, 0);
      return _buildText(context, output, 0);
    }
    if (output is Map) {
      final map = output.cast<String, dynamic>();
      final contentText = _mcpContentText(map);
      if (contentText != null) return _buildText(context, contentText, 0);
      if (map.isEmpty) return null;
      return _buildFields(context, map);
    }
    if (output is List) return _buildValue(context, output, 0);
    return _buildText(context, output.toString(), 0);
  }

  Widget _buildFields(BuildContext context, Map<String, dynamic> fields) {
    final entries = fields.entries.take(_maxFields).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var index = 0; index < entries.length; index++)
          Padding(
            padding: EdgeInsets.only(top: index == 0 ? 0 : 10),
            child: _buildFieldRow(
              context,
              entries[index].key,
              entries[index].value,
              0,
              _labelWidth,
            ),
          ),
        if (fields.length > entries.length)
          _buildText(context, '…', 0),
      ],
    );
  }

  Widget _buildFieldRow(
    BuildContext context,
    String key,
    dynamic value,
    int depth,
    double labelWidth,
  ) {
    final valueWidget = _buildValue(context, value, depth);
    return LayoutBuilder(builder: (context, constraints) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: constraints.maxWidth < labelWidth * 2 ? constraints.maxWidth / 2 : labelWidth,
          child: Text(
            _fieldLabel(key),
            textDirection: TextDirection.ltr,
            style: AppTypography.text(
              context,
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.45),
            ),
          ),
        ),
        SizedBox(width: constraints.maxWidth < 20 ? 0 : 10),
        Expanded(child: valueWidget),
      ],
    ));
  }

  Widget _buildNestedFields(
    BuildContext context,
    Map<String, dynamic> map,
    int depth,
  ) {
    final entries = map.entries.take(_maxFields).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var index = 0; index < entries.length; index++)
          Padding(
            padding: EdgeInsets.only(top: index == 0 ? 0 : 6),
            child: _buildFieldRow(
              context,
              entries[index].key,
              entries[index].value,
              depth + 1,
              _labelWidth - 16,
            ),
          ),
        if (map.length > entries.length) _buildText(context, '…', depth),
      ],
    );
  }

  Widget _buildValue(BuildContext context, dynamic value, int depth) {
    if (_previewNodes++ >= _maxPreviewNodes) return _buildText(context, '…', _maxDepth);
    if (value is Map) {
      final map = value.cast<String, dynamic>();
      if (map.isEmpty) return _buildText(context, '—', depth);
      if (map.length == 1) {
        final only = map.values.first;
        if (only is! Map && only is! List) {
          return _buildValue(context, only, depth);
        }
      }
      if (depth >= _maxDepth) return _buildText(context, '…', depth);
      return Padding(
        padding: const EdgeInsetsDirectional.only(start: 10),
        child: _buildNestedFields(context, map, depth),
      );
    }
    if (value is List) {
      if (value.isEmpty) return _buildText(context, '—', depth);
      if (depth >= _maxDepth) return _buildText(context, '…', depth);
      final shown = value.take(_maxListItems).toList();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var index = 0; index < shown.length; index++)
            Padding(
              padding: EdgeInsets.only(top: index == 0 ? 0 : 4),
              child: _buildValue(context, shown[index], depth + 1),
            ),
          if (value.length > shown.length) _buildText(context, '…', depth),
        ],
      );
    }
    if (value is String) return _buildText(context, value, depth);
    if (value == null) return _buildText(context, '—', depth);
    return _buildText(context, value.toString(), depth);
  }

  Widget _buildText(BuildContext context, String raw, int depth) {
    if (depth < _maxDepth) {
      final structured = _maybeStructured(raw);
      if (structured != null) return _buildValue(context, structured, depth);
    }
    final text = raw.length <= _maxTextChars
        ? raw
        : '${raw.substring(0, _maxTextChars)}…';
    if (text.trim().isEmpty) return const SizedBox.shrink();
    final direction = TextUtils.getTextDirection(text);
    if (text.length >= _markdownMinChars || text.contains('\n')) {
      return Directionality(
        textDirection: direction,
        child: AppMarkdownRenderer(
          data: text,
          isFinal: true,
          safeMode: true,
        ),
      );
    }
    return Text(
      text,
      textDirection: direction,
      style: AppTypography.text(
        context,
        fontSize: 13,
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.9),
      ),
    );
  }

  /// A string field that is itself a JSON object or array shows as fields or
  /// list lines instead of one line of braces.
  dynamic _maybeStructured(String raw) {
    if (raw.length > _maxStructuredChars) return null;
    final trimmed = raw.trim();
    if (trimmed.length < 2) return null;
    final object = trimmed.startsWith('{') && trimmed.endsWith('}');
    final list = trimmed.startsWith('[') && trimmed.endsWith(']');
    if (!object && !list) return null;
    final decoded = _tryDecode(trimmed);
    if (decoded is Map || decoded is List) return decoded;
    return null;
  }

  dynamic _tryDecode(String text) {
    try {
      return jsonDecode(text);
    } catch (_) {
      return null;
    }
  }

  /// An MCP result wrapped as `{content: [{type: text, text: ...}]}` shows the
  /// text inside.
  String? _mcpContentText(Map<String, dynamic> map) {
    final content = map['content'];
    if (content is! List || content.isEmpty) return null;
    final texts = <String>[];
    var remaining = _maxStructuredChars;
    for (final block in content.take(_maxListItems)) {
      if (block is! String && block is! Map) return null;
      final text = block is Map ? block['text'] : block;
      if (text is! String) continue;
      if (text.length >= remaining) {
        texts.add('${text.substring(0, remaining)}…');
        break;
      }
      texts.add(text);
      remaining -= text.length + 1;
    }
    if (texts.isEmpty) return null;
    if (content.length > _maxListItems) texts.add('…');
    return texts.join('\n');
  }

  static String _fieldLabel(String key) {
    final spaced = key
        .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
        .replaceAll(RegExp(r'[_\-.]+'), ' ')
        .trim();
    if (spaced.isEmpty) return key;
    final lower = spaced.toLowerCase();
    return lower[0].toUpperCase() + lower.substring(1);
  }

  // ── Raw JSON view (today's exact input/output boxes) ───────────────────────

  Widget _buildRawJson(BuildContext context, dynamic output) {
    final l10n = AppLocalizations.of(context)!;
    final input = event.toolInput;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (input != null) ...[
          Text(
            l10n.inputParameters,
            style: AppTypography.text(context,
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4),
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          _rawBox(context, _formatValue(input)),
          const SizedBox(height: 10),
        ],
        if (output != null) ...[
          Text(
            l10n.outputResult,
            style: AppTypography.text(context,
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4),
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          _rawBox(context, _formatValue(output)),
        ],
      ],
    );
  }

  Widget _rawBox(BuildContext context, String text) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.05),
        ),
      ),
      child: Text(
        text,
        style: AppTypography.mono(
          fontSize: 11,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  // ── Running and error states ───────────────────────────────────────────────

  Widget _buildRunningIndicator(BuildContext context) {
    final resolved = ToolPresentationHelper.resolveToolCall(event);
    final inputWidget = _buildInputSection(context, resolved);

    return Padding(
      padding: const EdgeInsets.all(8.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (inputWidget != null) ...[
            Text(
              AppLocalizations.of(context)!.inputParameters,
              style: AppTypography.text(context,
                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4),
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 4),
            inputWidget,
            const SizedBox(height: 10),
          ],
          Row(
            children: [
              const SizedBox(
                width: kActivityDotsInlineSize,
                height: kActivityDotsInlineSize,
                child: ActivityDotsIndicator(),
              ),
              const SizedBox(width: 12),
              Text(
                AppLocalizations.of(context)!.toolExecuting,
                style: AppTypography.text(context,
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildErrorState(BuildContext context) {
    final errorColor = Theme.of(context).colorScheme.error;
    final background = event.background;
    final message = background == null
        ? (event.text.isNotEmpty
              ? event.text
              : (event.toolOutput?.toString() ??
                    AppLocalizations.of(context)!.toolExecutionFailed))
        : background.withoutModelNotice(
            event.text.isNotEmpty
                ? event.text
                : (event.toolOutput?.toString() ?? ''),
          );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.errorContainer.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: errorColor.withValues(alpha: 0.2)),
      ),
      child: Text(
        message.isEmpty
            ? AppLocalizations.of(context)!.toolExecutionFailed
            : message,
        style: AppTypography.mono(fontSize: 11, color: errorColor),
      ),
    );
  }

  String _formatValue(dynamic value) {
    try {
      if (value is String) {
        try {
          final decoded = jsonDecode(value);
          return const JsonEncoder.withIndent('  ').convert(decoded);
        } catch (_) {
          return value;
        }
      }
      return const JsonEncoder.withIndent('  ').convert(value);
    } catch (_) {
      return value.toString();
    }
  }
}
