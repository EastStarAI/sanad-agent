import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/utils/workspace_path_utils.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_row.dart';

/// The tool call an event really describes.
///
/// A deferred tool travels through the `tool_call` bridge with
/// `{name, arguments}`; every other event is its own tool call. The title,
/// suffix, icon, body and the specialized tiles read the effective name and
/// arguments from here so a bridged call presents as the tool it ran.
class ResolvedToolCall {
  const ResolvedToolCall({
    required this.event,
    required this.rawName,
    required this.name,
    required this.arguments,
    required this.input,
  });

  final CanonicalEvent event;
  final String rawName;

  /// The effective tool name, or [rawName] when a bridge carried none.
  final String name;

  /// The effective arguments map, parsed as far as the input was complete.
  final Map<String, dynamic> arguments;

  /// The effective input value handed to the specialized tiles.
  final dynamic input;

  bool get isBridged => rawName == 'tool_call' && name != rawName;

  /// The event as the real tool saw it, for tiles that read name and input
  /// from the event directly.
  CanonicalEvent get effectiveEvent {
    if (!isBridged) return event;
    final tool = Map<String, dynamic>.from(event.tool ?? const {});
    tool['name'] = name;
    tool['input'] = input;
    return event.copyWith(tool: tool);
  }
}

class ToolPresentationHelper {
  static const Set<String> _specializedCategories = {
    'Read',
    'Write',
    'Edit',
    'Search',
    'Grep',
    'Ran',
    'Search Web',
    'Fetch',
    'Ask',
    'Skill Load',
    'View Image',
  };

  static const Set<String> _mediaToolNames = {'view_image', 'show_image', 'system_screenshot'};

  static const List<String> _preferredMainInputKeys = ['query', 'name', 'action', 'id'];

  /// Resolves the real tool name and arguments of [event].
  /// A `system_secrets` request presents under the Plan 84 tool name every
  /// existing secret row and waiting view was drawn for; the other actions
  /// present under action names that cleanToolTitle reads as their action.
  static String _presentedToolName(
    String name,
    Map<String, dynamic> arguments,
  ) {
    if (name != 'system_secrets') return name;
    return switch (arguments['action']) {
      'request' => DeviceSuspendedRequest.secretRequestToolName,
      'list' => 'list_secrets',
      'save' => 'save_secret',
      'delete' => 'delete_secret',
      _ => name,
    };
  }

  static ResolvedToolCall resolveToolCall(CanonicalEvent event) {
    final rawName = event.toolName ?? '';
    if (rawName == 'tool_call') {
      final outer = _decodeLooseMap(event.toolInput);
      final rawInnerName = outer['name'];
      final innerName = rawInnerName is String ? rawInnerName.trim() : '';
      if (innerName.isNotEmpty) {
        final rawArguments = outer['arguments'];
        final inner = _decodeLooseMap(rawArguments);
        return ResolvedToolCall(
          event: event,
          rawName: rawName,
          name: _presentedToolName(innerName, inner),
          arguments: inner,
          input: inner.isEmpty && rawArguments is! Map ? rawArguments : inner,
        );
      }
      return ResolvedToolCall(
        event: event,
        rawName: rawName,
        name: rawName,
        arguments: outer,
        input: event.toolInput,
      );
    }
    final arguments = _decodeLooseMap(event.toolInput);
    return ResolvedToolCall(
      event: event,
      rawName: rawName,
      name: _presentedToolName(rawName, arguments),
      arguments: arguments,
      input: event.toolInput,
    );
  }

  /// Whether the tool has no dedicated view and renders the fields view.
  static bool usesFieldsView(String toolName) =>
      !_specializedCategories.contains(cleanToolTitle(toolName));

  /// Whether the row renders through the shared image media card, including a
  /// bridged call whose real tool is a media tool.
  static bool rendersAsMediaCard(CanonicalEvent event) {
    if (event.rendersAsMediaCard) return true;
    final resolved = resolveToolCall(event);
    if (!resolved.isBridged) return false;
    return _mediaToolNames.contains(resolved.name) &&
        (event.viewImageMedia != null ||
            event.status == EventStatus.running ||
            event.isError);
  }

  /// Decodes [raw] as a map, repairing a streaming or incomplete JSON string
  /// to its last complete value so a partial model call still shows what it
  /// already named.
  static Map<String, dynamic> _decodeLooseMap(dynamic raw) {
    if (raw is Map) return Map<String, dynamic>.from(raw);
    if (raw is! String) return const {};
    final text = raw.trim();
    if (text.isEmpty) return const {};
    final direct = _tryDecodeMap(text);
    if (direct != null) return direct;
    if (!text.startsWith('{')) return const {};
    final (first, last) = _completeValueEnds(text);
    for (final cut in {last, first}) {
      if (cut == null) continue;
      final repaired = _tryDecodeMap(_closeContainers(text.substring(0, cut)));
      if (repaired != null) return repaired;
    }
    return const {};
  }

  static Map<String, dynamic>? _tryDecodeMap(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return null;
  }

  static String? _nextNonSpace(String text, int index) {
    for (var i = index; i < text.length; i++) {
      final c = text[i];
      if (c != ' ' && c != '\n' && c != '\r' && c != '\t') return c;
    }
    return null;
  }

  static final _jsonNumber = RegExp(r'^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$');

  static bool _isScalarChar(String c) {
    final code = c.codeUnitAt(0);
    return (code >= 0x30 && code <= 0x39) ||
        (code >= 0x41 && code <= 0x5A) ||
        (code >= 0x61 && code <= 0x7A) ||
        c == '.' ||
        c == '+' ||
        c == '-';
  }

  /// Index just after the last complete JSON value that opens the rest of the
  /// document, or null when nothing complete was found.
  static (int?, int?) _completeValueEnds(String text) {
    var inString = false;
    var escaped = false;
    final stack = <String>[];
    int? firstEnd;
    int? lastEnd;
    for (var i = 0; i < text.length; i++) {
      final c = text[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (c == '\\') {
          escaped = true;
        } else if (c == '"') {
          inString = false;
          final next = _nextNonSpace(text, i + 1);
          if (next == ':') continue; // an object key, not a value
          if (next == null || next == ',' || next == '}' || next == ']') {
            firstEnd ??= i + 1;
            lastEnd = i + 1;
          }
        }
        continue;
      }
      if (c == '"') {
        inString = true;
      } else if (c == '{') {
        stack.add('}');
      } else if (c == '[') {
        stack.add(']');
      } else if (c == '}' || c == ']') {
        if (stack.isNotEmpty) stack.removeLast();
        final next = _nextNonSpace(text, i + 1);
        if (next == null || next == ',' || next == '}' || next == ']') {
          firstEnd ??= i + 1;
          lastEnd = i + 1;
        }
      } else if (_isScalarChar(c)) {
        var j = i;
        while (j < text.length && _isScalarChar(text[j])) {
          j++;
        }
        final next = _nextNonSpace(text, j);
        if (next == null || next == ',' || next == '}' || next == ']') {
          final token = text.substring(i, j);
          if (token == 'true' || token == 'false' || token == 'null' || _jsonNumber.hasMatch(token)) {
            firstEnd ??= j;
            lastEnd = j;
          }
        }
        i = j - 1;
      }
    }
    return (firstEnd, lastEnd);
  }

  static String _closeContainers(String prefix) {
    final stack = <String>[];
    var inString = false;
    var escaped = false;
    for (var i = 0; i < prefix.length; i++) {
      final c = prefix[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (c == '\\') {
          escaped = true;
        } else if (c == '"') {
          inString = false;
        }
        continue;
      }
      if (c == '"') {
        inString = true;
      } else if (c == '{') {
        stack.add('}');
      } else if (c == '[') {
        stack.add(']');
      } else if ((c == '}' || c == ']') && stack.isNotEmpty) {
        stack.removeLast();
      }
    }
    final buffer = StringBuffer(prefix);
    if (inString) buffer.write('"');
    for (final close in stack.reversed) {
      buffer.write(close);
    }
    return buffer.toString();
  }

  /// The short scalar a generic call is doing, for the row title suffix: a
  /// preferred key when it holds a short scalar, otherwise the first short
  /// scalar argument in input order.
  static String mainInputSummary(Map<String, dynamic> arguments) {
    if (arguments.isEmpty) return '';
    for (final key in _preferredMainInputKeys) {
      if (!arguments.containsKey(key)) continue;
      final scalar = _shortScalar(arguments[key]);
      if (scalar != null) return scalar;
    }
    for (final value in arguments.values) {
      final scalar = _shortScalar(value);
      if (scalar != null) return scalar;
    }
    return '';
  }

  static String? _shortScalar(dynamic value) {
    if (value is String) {
      final text = value.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (text.isEmpty || text.length > 60) return null;
      return text;
    }
    if (value is num || value is bool) return value.toString();
    return null;
  }

  static String getEventTitle(CanonicalEvent event, {bool isArabic = false}) {
    switch (event.kind) {
      case EventKind.toolCall:
        final resolved = resolveToolCall(event);
        final effectiveName = resolved.name.isEmpty ? 'Using Tool' : resolved.name;
        final cleanTitle = cleanToolTitle(effectiveName);
        final displayTitle = displayToolTitle(event, isArabic: isArabic);

        final mapInput = resolved.arguments;
        final mapOutput = _fileOutput(cleanTitle, event);

        String details = '';
        if (cleanTitle == 'Read') {
          details = _extractTargetFileName(mapInput, mapOutput);

          int? startLine;
          int? endLine;
          final offsetVal = mapInput['offset'];
          final limitVal = mapInput['limit'];
          if (offsetVal is num) {
            startLine = offsetVal.toInt() + 1;
            if (limitVal is num) {
              endLine = startLine + limitVal.toInt() - 1;
            }
          }

          if (startLine != null) {
            details += endLine != null ? '#L$startLine-$endLine' : '#L$startLine';
          }
        } else if (cleanTitle == 'Write') {
          details = _extractTargetFileName(mapInput, mapOutput);

          final content = mapInput['content']?.toString();
          if (content != null) {
            final lineCount = '\n'.allMatches(content).length + 1;
            details += ' +$lineCount';
          }
        } else if (cleanTitle == 'Edit') {
          details = _extractTargetFileName(mapInput, mapOutput);

          final patch = mapOutput['patch']?.toString();
          final oldString = mapInput['old_string']?.toString();
          final newString = mapInput['new_string']?.toString();

          int addedCount = 0;
          int deletedCount = 0;

          if (oldString != null || newString != null) {
            if (oldString != null) {
              deletedCount = '\n'.allMatches(oldString).length + 1;
            }
            if (newString != null) {
              addedCount = '\n'.allMatches(newString).length + 1;
            }
          } else if (patch != null && patch.trim().isNotEmpty) {
            if (patch.startsWith('-') &&
                patch.contains('\n+') &&
                !patch.contains('\n---')) {
              final parts = patch.split('\n+');
              if (parts.length >= 2) {
                deletedCount = '\n'.allMatches(parts[0]).length + 1;
                addedCount = '\n'.allMatches(parts[1]).length + 1;
              }
            } else {
              final lines = const LineSplitter().convert(patch);
              for (final line in lines) {
                if (line.startsWith('+') && !line.startsWith('+++')) {
                  addedCount++;
                } else if (line.startsWith('-') && !line.startsWith('---')) {
                  deletedCount++;
                }
              }
            }
          }

          if (addedCount > 0) details += ' +$addedCount';
          if (deletedCount > 0) details += ' -$deletedCount';
        } else {
          details = getToolDetailSuffix(event);
        }

        if (details.isNotEmpty) {
          return usesFieldsView(effectiveName)
              ? '$displayTitle  $details'
              : '$displayTitle: $details';
        }
        return displayTitle;
      case EventKind.plan:
        return event.text.isNotEmpty ? event.text : (isArabic ? 'خطة التنفيذ' : 'Execution Plan');
      case EventKind.error:
        return isArabic ? 'خطأ' : 'Error';
      case EventKind.reasoning:
        return isArabic ? 'استنتاج' : 'Reasoning';
      case EventKind.thinking:
        return event.text.isNotEmpty ? (isArabic ? 'أفكار' : 'Thoughts') : (isArabic ? 'تفكير...' : 'Thinking...');
      default:
        return '';
    }
  }

  static Widget buildTitleWidget({
    required BuildContext context,
    required CanonicalEvent event,
    required Color titleColor,
    TextDirection? textDirection,
    bool isArabic = false,
  }) {
    final title = getEventTitle(event, isArabic: isArabic);
    final resolvedDirection = textDirection ?? (isArabic ? TextDirection.rtl : TextDirection.ltr);

    if (event.kind != EventKind.toolCall) {
      return Text(
        title,
        textDirection: resolvedDirection,
        textAlign: resolvedDirection == TextDirection.rtl ? TextAlign.right : TextAlign.left,
        style: AppTypography.text(context,
          color: titleColor,
          fontSize: 13,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.5,
        ),
        overflow: TextOverflow.ellipsis,
      );
    }

    final resolved = resolveToolCall(event);
    final effectiveName = resolved.name.isEmpty ? 'Using Tool' : resolved.name;
    final cleanTitle = cleanToolTitle(effectiveName);
    final l10n = AppLocalizations.of(context);
    final displayTitle = displayToolTitle(event, l10n: l10n, isArabic: isArabic);
    final fieldsView = usesFieldsView(effectiveName);

    final mapInput = resolved.arguments;
    final mapOutput = _fileOutput(cleanTitle, event);

    final listSpans = <InlineSpan>[];

    // Category prefix (e.g. "Read: " or "Write: "), or the bare title for a
    // generic tool whose main input is the suffix.
    listSpans.add(
      TextSpan(
        text: fieldsView ? displayTitle : '$displayTitle: ',
        style: ToolRowTitleText.prefixStyle(context),
      ),
    );

    if (fieldsView) {
      final suffix = getToolDetailSuffix(event);
      if (suffix.isNotEmpty) {
        listSpans.add(
          TextSpan(
            // The mark keeps an English tool name first in an RTL row.
            text: resolvedDirection == TextDirection.rtl ? '\u200F  $suffix' : '  $suffix',
            style: ToolRowTitleText.detailStyle(titleColor),
          ),
        );
      }
    } else if (cleanTitle == 'Read') {
      final fileName = _extractTargetFileName(mapInput, mapOutput);

      listSpans.add(
        TextSpan(
          text: fileName,
          style: ToolRowTitleText.detailStyle(titleColor),
        ),
      );

      // Extract offset and limit to show line range
      int? startLine;
      int? endLine;
      final offsetVal = mapInput['offset'];
      final limitVal = mapInput['limit'];
      if (offsetVal is num) {
        startLine = offsetVal.toInt() + 1;
        if (limitVal is num) {
          endLine = startLine + limitVal.toInt() - 1;
        }
      }

      if (startLine != null) {
        final lineRangeStr = endLine != null ? '#L$startLine-$endLine' : '#L$startLine';
        listSpans.add(
          TextSpan(
            text: lineRangeStr,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.35),
              fontWeight: FontWeight.w500,
            ),
          ),
        );
      }
    } else if (cleanTitle == 'Write') {
      final fileName = _extractTargetFileName(mapInput, mapOutput);

      listSpans.add(
        TextSpan(
          text: fileName,
          style: ToolRowTitleText.detailStyle(titleColor),
        ),
      );

      final content = mapInput['content']?.toString();
      if (content != null) {
        final lineCount = '\n'.allMatches(content).length + 1;
        listSpans.add(
          TextSpan(
            text: ' +$lineCount',
            style: const TextStyle(
              color: Colors.green,
              fontWeight: FontWeight.bold,
            ),
          ),
        );
      }
    } else if (cleanTitle == 'Edit') {
      final fileName = _extractTargetFileName(mapInput, mapOutput);

      listSpans.add(
        TextSpan(
          text: fileName,
          style: ToolRowTitleText.detailStyle(titleColor),
        ),
      );

      final patch = mapOutput['patch']?.toString();
      final oldString = mapInput['old_string']?.toString();
      final newString = mapInput['new_string']?.toString();

      int addedCount = 0;
      int deletedCount = 0;

      if (patch != null && patch.trim().isNotEmpty) {
        final lines = const LineSplitter().convert(patch);
        for (final line in lines) {
          if (line.startsWith('+') && !line.startsWith('+++')) {
            addedCount++;
          } else if (line.startsWith('-') && !line.startsWith('---')) {
            deletedCount++;
          }
        }
      } else if (oldString != null || newString != null) {
        if (oldString != null) {
          deletedCount = '\n'.allMatches(oldString).length + 1;
        }
        if (newString != null) {
          addedCount = '\n'.allMatches(newString).length + 1;
        }
      }

      if (addedCount > 0) {
        listSpans.add(
          TextSpan(
            text: ' +$addedCount',
            style: const TextStyle(
              color: Colors.green,
              fontWeight: FontWeight.bold,
            ),
          ),
        );
      }
      if (deletedCount > 0) {
        listSpans.add(
          TextSpan(
            text: ' -$deletedCount',
            style: const TextStyle(
              color: Colors.red,
              fontWeight: FontWeight.bold,
            ),
          ),
        );
      }
    } else if (cleanTitle == 'Search' || cleanTitle == 'Grep') {
      final pattern = mapInput['pattern'] ?? '';
      final searchPath = mapInput['path'] ?? '';
      final relPath = searchPath.toString().isNotEmpty ? _toRelativePath(context, searchPath.toString()) : '';

      listSpans.add(
        TextSpan(
          text: cleanTitle == 'Grep' ? '"$pattern"' : pattern.toString(),
          style: ToolRowTitleText.detailStyle(titleColor),
        ),
      );

      if (relPath.isNotEmpty) {
        listSpans.add(
          TextSpan(
            text: ' in ',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.35),
              fontWeight: FontWeight.w500,
            ),
          ),
        );
        listSpans.add(
          TextSpan(
            text: relPath,
            style: ToolRowTitleText.detailStyle(titleColor),
          ),
        );
      }
    } else if (!fieldsView) {
      // Fallback details for the dedicated web, question, skill and terminal views.
      final details = getToolDetailSuffix(event);
      if (details.isNotEmpty) {
        listSpans.add(
          TextSpan(
            text: details,
            style: ToolRowTitleText.detailStyle(titleColor),
          ),
        );
      }
    }

    return ToolRowTitleText(
      children: listSpans,
      textDirection: resolvedDirection,
    );
  }

  /// Returns the basename of the file targeted by a tool call, or '' when no path is present.
  static Map<String, dynamic> _fileOutput(String category, CanonicalEvent event) =>
      category == 'Read' || category == 'Write' || category == 'Edit'
      ? _decodeLooseMap(event.toolOutput) : const {};

  static String _extractTargetFileName(Map<String, dynamic> mapInput, Map<String, dynamic> mapOutput) {
    final path = mapInput['path'] ?? mapOutput['filePath'] ?? mapOutput['path'];
    if (path == null) return '';
    return path.toString().split(RegExp(r'[\\/]')).last;
  }

  static String _toRelativePath(BuildContext context, String filePath) {
    try {
      final messagesCubit = context.read<SessionMessagesCubit>();
      return workspaceRelativePath(filePath, messagesCubit.state.selectedWorkspace?.path);
    } catch (_) {}
    return filePath;
  }

  static String getToolDetailSuffix(CanonicalEvent event) {
    final resolved = resolveToolCall(event);
    final mapInput = resolved.arguments;
    final rawName = resolved.name;
    // The request is the point of an image call, however long it is.
    if (rawName == 'generate_image') {
      return mapInput['prompt']?.toString().trim().replaceAll(RegExp(r'\s+'), ' ') ?? '';
    }
    if (usesFieldsView(rawName)) return mainInputSummary(mapInput);

    final cleanName = rawName.startsWith('mcp__filesystem__') ? rawName.replaceFirst('mcp__filesystem__', '') : rawName;

    // 1. Check path (for read, write, edit, replace, patch, view_image) - return basename only
    if (cleanName.contains('file') ||
        cleanName == 'patch' ||
        cleanName.contains('content') ||
        cleanName == 'view_image' ||
        cleanName == 'show_image' ||
        cleanName.contains('view_image')) {
      final mapOutput = _decodeLooseMap(event.toolOutput);
      final path = mapInput['path'] ?? mapOutput['filePath'] ?? mapOutput['path'];
      if (path != null) {
        return path.toString().split(RegExp(r'[\\/]')).last;
      }

      // Try nested file object (e.g. file: { filePath: ... }) in output
      final fileObj = mapOutput['file'];
      if (fileObj is Map) {
        final fPath = fileObj['filePath'] ?? fileObj['path'];
        if (fPath != null) {
          return fPath.toString().split(RegExp(r'[\\/]')).last;
        }
      }
    }

    // 2. Check pattern (for search_glob, search_files)
    if (cleanName.contains('search') && !cleanName.contains('web')) {
      final pattern = mapInput['pattern'];
      final searchPath = mapInput['path'] ?? '';
      if (pattern != null) {
        if (searchPath.toString().isNotEmpty) {
          final folder = searchPath.toString().split(RegExp(r'[\\/]')).last;
          return '$pattern in $folder';
        }
        return pattern.toString();
      }
    }

    // 3. Check pattern (for search_grep, grep_search)
    if (cleanName.contains('grep')) {
      final pattern = mapInput['pattern'];
      final searchPath = mapInput['path'] ?? '';
      if (pattern != null) {
        if (searchPath.toString().isNotEmpty) {
          final folder = searchPath.toString().split(RegExp(r'[\\/]')).last;
          return '"$pattern" in $folder';
        }
        return '"$pattern"';
      }
    }

    // 4. Check command (for shell_execute, run_command)
    if (cleanName.contains('shell') ||
        cleanName.contains('command') ||
        cleanName.contains('execute') ||
        cleanName == 'ran') {
      final description = mapInput['description']?.toString().trim();
      if (description != null && description.isNotEmpty) {
        return description;
      }
      final cmd = mapInput['command'];
      if (cmd != null) {
        return cmd.toString().trim().replaceAll('\n', ' ');
      }
    }

    // 5. Check query (for web_search, search_web)
    if (cleanName.contains('web') && cleanName.contains('search')) {
      final query = mapInput['query'];
      if (query != null) return '"$query"';
    }

    // 6. Check URL (for web_fetch, read_url)
    if (cleanName.contains('web') && cleanName.contains('fetch') || cleanName.contains('url')) {
      final url = mapInput['urls'] ?? mapInput['url'];
      if (url is List && url.isNotEmpty) return url.first.toString();
      if (url != null) return url.toString();
    }

    // 7. Check question (for system_ask_user)
    if (cleanName.contains('ask_user')) {
      final q = mapInput['questions'] ?? mapInput['question'];
      if (q is List && q.isNotEmpty && q.first is Map) {
        final firstQ = q.first['question'];
        if (firstQ != null) return firstQ.toString();
      }
      if (q != null) {
        final qStr = q.toString();
        return qStr.length > 30 ? '${qStr.substring(0, 27)}...' : qStr;
      }
    }

    // 8. Check skill_load
    if (cleanName == 'skill_load' || cleanName.contains('skill')) {
      final skill = mapInput['skill']?.toString();
      if (skill != null) return skill;
    }

    return '';
  }

  static String localizedTitle(String cleanTitle, {bool isArabic = false}) {
    if (cleanTitle == 'Generate image') {
      return lookupAppLocalizations(Locale(isArabic ? 'ar' : 'en')).toolTitleGenerateImage;
    }
    if (cleanTitle == 'Show image') {
      return lookupAppLocalizations(Locale(isArabic ? 'ar' : 'en')).toolTitleShowImage;
    }
    if (!isArabic) return cleanTitle;
    return switch (cleanTitle) {
      'Read' => 'قراءة',
      'Write' => 'كتابة',
      'Edit' => 'تعديل',
      'Search' => 'بحث',
      'Grep' => 'بحث نصي',
      'Ran' => 'تشغيل',
      'Running' => 'قيد التشغيل',
      'Search Web' => 'بحث في الويب',
      'Fetch' => 'جلب',
      'Ask' => 'سؤال',
      'Search Capabilities' => 'بحث الإمكانيات',
      'Skill Load' => 'تحميل مهارة',
      'Memory' => 'الذاكرة',
      'Cancelled' => 'ملغى',
      'Using Tool' => 'استخدام أداة',
      _ => cleanTitle,
    };
  }

  /// Shell terminal reasons that mean the command was refused before it ran
  /// (Protected execution without a backend, or an unreadable policy).
  static const _notRunReasons = {'protected_backend_unavailable', 'policy_unavailable'};

  /// Whether [event] is a call that never ran: the user or policy denied it
  /// (`permission_denied`, any tool), or the Agent refused a shell command
  /// before running it.
  static bool wasNotRun(CanonicalEvent event) {
    if (event.tool?['errorCode'] == 'permission_denied') return true;
    if (resolveToolCall(event).name != 'shell_execute') return false;
    var output = event.toolOutput;
    if (output is String) {
      try {
        output = jsonDecode(output);
      } catch (_) {
        return false;
      }
    }
    return output is Map && _notRunReasons.contains(output['terminal_reason']);
  }

  static String displayToolTitle(CanonicalEvent event, {AppLocalizations? l10n, bool isArabic = false}) {
    final resolved = resolveToolCall(event);
    final cleanTitle = cleanToolTitle(resolved.name.isEmpty ? 'Using Tool' : resolved.name);
    if (wasNotRun(event)) {
      return l10n?.statusNotRun ?? (isArabic ? 'لم يُنفَّذ' : 'Not run');
    }
    if (event.status == EventStatus.cancelled) {
      return l10n?.statusCancelled ?? (isArabic ? 'ملغى' : 'Cancelled');
    }
    if ((cleanTitle == 'Ran' || cleanTitle == 'تشغيل') && event.status == EventStatus.running) {
      return l10n?.statusRunning ?? (isArabic ? 'قيد التشغيل' : 'Running');
    }
    if (cleanTitle == 'Ran' &&
        event.metadata?['background_result_finished'] == true) {
      return l10n?.backgroundTaskFinishedInBackground ?? 'Finished in the background';
    }
    return localizedTitle(cleanTitle, isArabic: isArabic);
  }

  static String cleanToolTitle(String rawName) {
    // 1. Remove MCP prefixes; a server's own name is not repeated in its tool.
    String name = rawName;
    if (name.startsWith('mcp__filesystem__')) {
      name = name.replaceFirst('mcp__filesystem__', '');
    } else if (name.startsWith('mcp__')) {
      final parts = name.split('__');
      if (parts.length >= 3) {
        final server = parts[1];
        final tool = parts.sublist(2).join('_');
        final serverLabel = server.toLowerCase() == 'clickup'
            ? 'ClickUp'
            : (server.isEmpty ? '' : server[0].toUpperCase() + server.substring(1));
        final toolLabel = formatToolWord(_stripServerName(tool, server));
        if (toolLabel.isEmpty) return serverLabel;
        return '$serverLabel: $toolLabel';
      }
    }

    // 2. Format names nicely
    if (name == 'file_read') return 'Read';
    if (name == 'file_write') return 'Write';
    if (name == 'file_edit') return 'Edit';
    if (name == 'search_glob') return 'Search';
    if (name == 'search_grep') return 'Grep';
    if (name == 'shell_execute') return 'Ran';
    if (name == 'web_search') return 'Search Web';
    if (name == 'web_fetch') return 'Fetch';
    if (name == 'system_ask_user') return 'Ask';
    if (name == 'tool_search') return 'Search Capabilities';
    if (name == 'skill_load') return 'Skill Load';
    if (name == 'memory') return 'Memory';
    if (name == 'generate_image') return 'Generate image';
    if (name == 'show_image') return 'Show image';

    return formatToolWord(name);
  }

  /// `_tool` without the repeated server name, e.g. `clickup_get_task` under
  /// the `clickup` server becomes `get task`.
  static String _stripServerName(String tool, String server) {
    final normalizedTool = tool.toLowerCase().replaceAll(RegExp(r'[._-]+'), ' ').trim();
    final normalizedServer = server.toLowerCase().replaceAll(RegExp(r'[._-]+'), ' ').trim();
    if (normalizedServer.isEmpty) return tool;
    if (normalizedTool == normalizedServer) return '';
    if (normalizedTool.startsWith('$normalizedServer ')) {
      return normalizedTool.substring(normalizedServer.length + 1);
    }
    return tool;
  }

  static String formatToolWord(String raw) {
    final words = raw.replaceAll(RegExp(r'[._-]'), ' ').split(' ');
    return words
        .map((w) {
          if (w.isEmpty) return '';
          return w[0].toUpperCase() + w.substring(1);
        })
        .join(' ');
  }

  static (IconData, Color) getEventIconData(BuildContext context, CanonicalEvent event) {
    if (wasNotRun(event)) {
      return (Icons.block_outlined, Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6));
    }
    if (event.status == EventStatus.cancelled) {
      return (Icons.cancel_outlined, Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6));
    }
    if (event.status == EventStatus.error) {
      return (Icons.error_outline, Theme.of(context).colorScheme.error);
    }
    return switch (event.kind) {
      EventKind.toolCall => getToolIconData(context, resolveToolCall(event).name),
      EventKind.plan => (Icons.playlist_add_check_rounded, Colors.grey),
      EventKind.error => (Icons.error_outline, Theme.of(context).colorScheme.error),
      EventKind.reasoning => (Icons.psychology_outlined, Colors.grey),
      EventKind.thinking => (Icons.lightbulb_outline, Colors.grey),
      _ => (Icons.info_outline, Colors.grey),
    };
  }

  static (IconData, Color) getToolIconData(BuildContext context, String toolName) {
    final cleanName = toolName.startsWith('mcp__filesystem__')
        ? toolName.replaceFirst('mcp__filesystem__', '')
        : toolName;

    // 1. Web / Fetch
    if (cleanName.contains('web') || cleanName.contains('fetch') || cleanName.contains('read_url')) {
      return (Icons.language_outlined, Colors.grey);
    }

    // 2. File / Content
    if (cleanName.contains('file') ||
        cleanName.contains('read') ||
        cleanName.contains('write') ||
        cleanName.contains('edit') ||
        cleanName.contains('patch') ||
        cleanName.contains('content')) {
      return (Icons.insert_drive_file_outlined, Colors.grey);
    }

    // 3. Search / Grep / Glob
    if (cleanName.contains('search') || cleanName.contains('grep') || cleanName.contains('glob')) {
      return (Icons.search_rounded, Colors.grey);
    }

    // 4. Command / Shell
    if (cleanName.contains('shell') ||
        cleanName.contains('command') ||
        cleanName.contains('execute') ||
        cleanName == 'ran') {
      return (Icons.terminal_outlined, Colors.grey);
    }

    // 5. Ask user
    if (cleanName.contains('ask_user')) {
      return (Icons.help_outline_rounded, Colors.grey);
    }

    // 6. Memory
    if (cleanName.contains('memory')) {
      return (Icons.psychology_outlined, Colors.grey);
    }

    // 7. Skill Load
    if (cleanName.contains('skill')) {
      return (Icons.auto_awesome_outlined, Colors.grey);
    }

    return (Icons.construction_outlined, Colors.grey);
  }
}
