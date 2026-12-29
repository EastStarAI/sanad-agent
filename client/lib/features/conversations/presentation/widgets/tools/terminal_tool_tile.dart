import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/background_tool_state.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/background_tool_controls.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';
import 'package:sanad_client/core/presentation/activity/activity_dots_indicator.dart';

class TerminalToolTile extends StatelessWidget {
  final CanonicalEvent event;

  /// The placeholder when the command produced no output; defaults to the
  /// ordinary "No output returned." line.
  final String? emptyOutputText;

  const TerminalToolTile({
    super.key,
    required this.event,
    this.emptyOutputText,
  });

  @override
  Widget build(BuildContext context) {
    if (event.status == EventStatus.running) {
      return _buildRunningIndicator(context);
    }

    Map<String, dynamic> mapInput = {};
    final input = event.kind == EventKind.toolCall ? event.toolInput : null;
    if (input is Map) {
      mapInput = Map<String, dynamic>.from(input);
    } else if (input is String) {
      try {
        final decoded = jsonDecode(input);
        if (decoded is Map) {
          mapInput = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }

    final output = event.toolOutput;
    final cmd = mapInput['command'] ?? '';
    final cwd = mapInput['cwd'] ?? '';

    // Parse output response
    bool hasError = event.status == EventStatus.error;
    String consoleText = '';

    if (output is String) {
      try {
        final decoded = jsonDecode(output);
        if (decoded is Map<String, dynamic> && decoded.containsKey('output')) {
          hasError = decoded['isError'] == true;
          consoleText = decoded['output']?.toString() ?? '';
        } else {
          consoleText = output;
        }
      } catch (_) {
        consoleText = output;
      }
    } else if (output is Map<String, dynamic>) {
      hasError = output['isError'] == true;
      consoleText = output['output']?.toString() ?? '';
    } else if (output != null) {
      consoleText = output.toString();
    }

    // Split stdout and stderr if parsed from 'STDERR:\n' separator
    final background = event.background;
    if (background != null) {
      consoleText = background.withoutModelNotice(consoleText);
    }
    String stdoutText = consoleText;
    String stderrText = '';
    final stderrIndex = consoleText.indexOf('STDERR:\n');
    if (stderrIndex != -1) {
      stdoutText = consoleText.substring(0, stderrIndex).trim();
      stderrText = consoleText.substring(stderrIndex + 'STDERR:\n'.length).trim();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (cwd.toString().isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 6.0),
            child: Text(
              AppLocalizations.of(context)!.terminalDirectory(cwd),
              style: AppTypography.text(context,
                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4),
                fontSize: 11,
              ),
            ),
          ),
        ],
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFF0D0D0D),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: hasError ? Colors.red.shade900 : Colors.grey.shade800,
              width: 1.5,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (cmd.toString().isNotEmpty) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      r'$ ',
                      style: AppTypography.mono(
                        fontSize: 11,
                        color: Colors.green.shade500,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        cmd.toString(),
                        style: AppTypography.mono(
                          fontSize: 11,
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Divider(color: Colors.grey.shade800, height: 1),
                const SizedBox(height: 8),
              ],
              if (stdoutText.isNotEmpty)
                Text(
                  stdoutText,
                  style: AppTypography.mono(
                    fontSize: 11,
                    color: Colors.green.shade400,
                  ),
                ),
              if (stderrText.isNotEmpty) ...[
                if (stdoutText.isNotEmpty) const SizedBox(height: 8),
                Text(
                  AppLocalizations.of(context)!.stderrLabel,
                  style: AppTypography.text(context,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: Colors.red.shade400,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  stderrText,
                  style: AppTypography.mono(
                    fontSize: 11,
                    color: Colors.red.shade300,
                  ),
                ),
              ],
              if (background != null) ...[
                if (stdoutText.isNotEmpty || stderrText.isNotEmpty)
                  const SizedBox(height: 8),
                _buildBackgroundLine(context, background),
              ] else if (stdoutText.isEmpty && stderrText.isEmpty)
                Text(
                  emptyOutputText ?? AppLocalizations.of(context)!.noOutputReturned,
                  style: AppTypography.mono(
                    fontSize: 11,
                    color: Colors.grey.shade500,
                    fontStyle: FontStyle.italic,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildBackgroundLine(
    BuildContext context,
    BackgroundToolState background,
  ) {
    final l10n = AppLocalizations.of(context)!;
    final label = background.isCancelled
        ? l10n.backgroundResultCancelled
        : background.isTimedOut
        ? l10n.backgroundResultTimedOut
        : background.isInterrupted
        ? l10n.backgroundResultInterrupted
        : background.isFailed
        ? l10n.backgroundResultFailed
        : background.isAwaitingUser
        ? l10n.backgroundTaskStateAwaiting
        : background.isRunning
        ? l10n.backgroundTasksRunningSection
        : l10n.backgroundTaskFinishedInBackground;
    final openBackgroundTasks = RightPanelOpenIntent.maybeOpenBackgroundTasks(context);
    final toolName = event.toolName;
    final controlsScope = BackgroundToolControlsScope.maybeOf(context);
    final canOpen =
        openBackgroundTasks != null &&
        controlsScope != null &&
        toolName != null &&
        controlsScope.supportsTool(toolName);
    final textStyle = AppTypography.text(
      context,
      fontSize: 12,
      color: Colors.grey.shade400,
    );
    final direction = TextUtils.getTextDirection(label);
    return SizedBox(
      width: double.infinity,
      child: Directionality(
        textDirection: direction,
        child: Wrap(
          key: Key('terminal_background_status_${background.taskId}'),
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          runSpacing: 2,
          children: [
            Text(
              label,
              key: Key('terminal_background_status_text_${background.taskId}'),
              textDirection: direction,
              style: textStyle,
            ),
            if (canOpen)
              Semantics(
                link: true,
                child: InkWell(
                  key: Key('terminal_open_background_tasks_${background.taskId}'),
                  onTap: openBackgroundTasks,
                  borderRadius: BorderRadius.circular(4),
                  child: Text(
                    l10n.openBackgroundTasksLink,
                    textDirection: direction,
                    style: textStyle.copyWith(
                      color: Colors.lightBlue.shade200,
                      decoration: TextDecoration.underline,
                      decorationColor: Colors.lightBlue.shade200,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildRunningIndicator(BuildContext context) {
    Map<String, dynamic> mapInput = {};
    final input = event.toolInput;
    if (input is Map) {
      mapInput = Map<String, dynamic>.from(input);
    } else if (input is String) {
      try {
        final decoded = jsonDecode(input);
        if (decoded is Map) {
          mapInput = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }

    final cmd = mapInput['command'] ?? '';
    final cwd = mapInput['cwd'] ?? '';

    return Padding(
      padding: const EdgeInsets.all(8.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (cwd.toString().isNotEmpty) ...[
            Text(
              AppLocalizations.of(context)!.terminalDirectory(cwd),
              style: AppTypography.text(context,
                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4),
                fontSize: 11,
              ),
            ),
            const SizedBox(height: 6),
          ],
          if (cmd.toString().isNotEmpty) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF0D0D0D),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: Colors.grey.shade800,
                  width: 1.5,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    r'$ ',
                    style: AppTypography.mono(
                      fontSize: 11,
                      color: Colors.green.shade500,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      cmd.toString(),
                      style: AppTypography.mono(
                        fontSize: 11,
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              const SizedBox(
                width: kActivityDotsInlineSize,
                height: kActivityDotsInlineSize,
                child: ActivityDotsIndicator(),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  AppLocalizations.of(context)!.executingTerminalCommand,
                  style: AppTypography.text(context,
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
