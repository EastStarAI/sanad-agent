import '../../../domain/models/device_suspended_request.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

class PermissionRequestDetail {
  final String? label;
  final String value;
  final bool isLtr;
  final bool isCommand;

  const PermissionRequestDetail({
    this.label,
    required this.value,
    this.isLtr = false,
    this.isCommand = false,
  });
}

class PermissionRequestPresentation {
  final String title;
  final List<PermissionRequestDetail> details;

  const PermissionRequestPresentation({
    required this.title,
    required this.details,
  });

  factory PermissionRequestPresentation.fromRequest(
    DeviceSuspendedRequest request,
    AppLocalizations l10n,
  ) {
    final action = _normalizedAction(request);
    final toolSource = request.tool['source'];
    final isMcp =
        action.startsWith('mcp__') ||
        request.tool['category'] == 'mcp' ||
        (toolSource is Map && toolSource['type'] == 'mcp_server');

    if (isMcp) {
      return PermissionRequestPresentation(
        title: l10n.allowMcpToolTitle,
        details: _mcpDetails(request, action, l10n),
      );
    }

    final title = switch (action) {
      'shell_execute' => l10n.allowShellExecuteTitle,
      'file_read' => l10n.allowFileReadTitle,
      'file_write' => l10n.allowFileWriteTitle,
      'file_edit' => l10n.allowFileEditTitle,
      'search_glob' => l10n.allowSearchGlobTitle,
      'search_grep' => l10n.allowSearchGrepTitle,
      _ => l10n.allowToolTitle,
    };

    final details = <PermissionRequestDetail>[];
    if (action == 'shell_execute') {
      _addDetail(
        details,
        null,
        request.toolInput['command'],
        l10n,
        isLtr: true,
        isCommand: true,
      );
      _addDetail(
        details,
        l10n.permissionWorkingDirectoryLabel,
        request.toolInput['cwd'],
        l10n,
        isLtr: true,
      );
      _addRemainingInputs(
        details,
        request.toolInput,
        l10n,
        excludedKeys: const {'action', 'command', 'cwd'},
      );
    } else if (_knownActions.contains(action)) {
      _addDetail(details, null, request.toolInput['path'], l10n, isLtr: true);
      _addDetail(
        details,
        l10n.permissionPatternLabel,
        request.toolInput['pattern'],
        l10n,
        isLtr: true,
      );
      if (action == 'file_edit') {
        final edits = request.toolInput['edits'];
        if (edits is List && edits.isNotEmpty) {
          _addDetail(
            details,
            l10n.permissionEditsLabel,
            l10n.permissionModificationsCount(edits.length),
            l10n,
          );
        }
      }
      _addRemainingInputs(
        details,
        request.toolInput,
        l10n,
        excludedKeys: const {
          'action',
          'path',
          'pattern',
          'edits',
          'old_string',
          'new_string',
          'replace_all',
        },
      );
    } else {
      _addDetail(
        details,
        null,
        request.tool['display_name'] ?? request.toolName,
        l10n,
        isLtr: true,
      );
      _addRemainingInputs(
        details,
        request.toolInput,
        l10n,
        excludedKeys: const {'action'},
      );
    }

    if (details.isEmpty) {
      _addDetail(details, null, request.toolName, l10n, isLtr: true);
    }
    return PermissionRequestPresentation(title: title, details: details);
  }

  static const _knownActions = {
    'shell_execute',
    'file_read',
    'file_write',
    'file_edit',
    'search_glob',
    'search_grep',
  };

  static String _normalizedAction(DeviceSuspendedRequest request) {
    final displayAction = request.toolInput['action']?.toString().trim();
    if (displayAction != null && displayAction.isNotEmpty) {
      return displayAction;
    }
    return request.toolName.trim();
  }

  static List<PermissionRequestDetail> _mcpDetails(
    DeviceSuspendedRequest request,
    String action,
    AppLocalizations l10n,
  ) {
    final details = <PermissionRequestDetail>[];
    final source = request.tool['source'];
    final sourceMap = source is Map ? source : const <String, dynamic>{};
    final nameParts = action.split('__');
    final server = request.tool['server_name'] ?? sourceMap['id'] ?? (nameParts.length >= 3 ? nameParts[1] : null);
    final toolName =
        request.tool['display_name'] ??
        sourceMap['original_name'] ??
        (nameParts.length >= 3 ? nameParts.sublist(2).join('__') : action);

    final identity = [
      server,
      toolName,
    ].where((value) => value != null && value.toString().trim().isNotEmpty).join(' / ');
    _addDetail(details, null, identity, l10n, isLtr: true);
    _addRemainingInputs(
      details,
      request.toolInput,
      l10n,
      excludedKeys: const {'action'},
    );
    return details;
  }

  static void _addRemainingInputs(
    List<PermissionRequestDetail> details,
    Map<String, dynamic> inputs,
    AppLocalizations l10n, {
    required Set<String> excludedKeys,
  }) {
    for (final entry in inputs.entries) {
      if (excludedKeys.contains(entry.key)) continue;
      _addDetail(details, _humanize(entry.key, l10n), entry.value, l10n);
    }
  }

  static void _addDetail(
    List<PermissionRequestDetail> details,
    String? label,
    Object? value,
    AppLocalizations l10n, {
    bool isLtr = false,
    bool isCommand = false,
  }) {
    if (value == null) return;
    final formatted = _formatValue(value, l10n);
    if (formatted.isEmpty) return;
    details.add(
      PermissionRequestDetail(
        label: label,
        value: formatted,
        isLtr: isLtr,
        isCommand: isCommand,
      ),
    );
  }

  static String _humanize(String key, AppLocalizations l10n) {
    final words = key
        .replaceAllMapped(
          RegExp(r'([a-z0-9])([A-Z])'),
          (match) => '${match[1]} ${match[2]}',
        )
        .replaceAll(RegExp(r'[_-]+'), ' ')
        .trim();
    if (words.isEmpty) return l10n.permissionValueLabel;
    return '${words[0].toUpperCase()}${words.substring(1)}';
  }

  static String _formatValue(
    Object? value,
    AppLocalizations l10n, {
    int depth = 0,
  }) {
    if (value == null) return l10n.permissionNoneValue;
    if (value is Map) {
      if (value.isEmpty) return l10n.permissionNoneValue;
      return value.entries
          .map(
            (entry) => '${_humanize(entry.key.toString(), l10n)}: ${_formatValue(entry.value, l10n, depth: depth + 1)}',
          )
          .join('\n');
    }
    if (value is Iterable) {
      if (value.isEmpty) return l10n.permissionNoneValue;
      return value.map((item) => '• ${_formatValue(item, l10n, depth: depth + 1)}').join('\n');
    }
    return value.toString();
  }
}

/// The one title of a waiting request: a clarifying question, a secret form,
/// or the permission it asks for.
///
/// The timeline card and the Background tasks list render the same request, so
/// they resolve its title here instead of wording it twice.
String suspendedRequestTitle(
  DeviceSuspendedRequest request,
  AppLocalizations l10n,
) {
  if (request.toolName == 'system_ask_user') {
    final total = request.questions.length;
    return l10n.clarifyingQuestionHeader(1, total == 0 ? 1 : total);
  }
  if (request.isSecretRequest) return l10n.secretRequestTitle;
  return PermissionRequestPresentation.fromRequest(request, l10n).title;
}
