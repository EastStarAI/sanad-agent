import 'package:flutter/material.dart';

/// Resolves a connector icon entirely inside the running Client.
///
/// Order is fixed: a **bundled brand mark** for a connector this build knows,
/// then a **declared icon** the catalog names, then the connector's **first
/// letter**. Nothing here reads the entry URL, and no favicon or remote image is
/// ever requested, because a connector endpoint can name a private host.
class ConnectorBrandIcon extends StatelessWidget {
  const ConnectorBrandIcon({
    super.key,
    required this.connectorId,
    required this.name,
    this.declaredIcon,
    this.size = 40,
  });

  /// Stable connector id, used to find a bundled brand mark.
  final String connectorId;

  /// Display name, whose first letter is the last fallback.
  final String name;

  /// Optional icon name the catalog declares for this entry.
  final String? declaredIcon;

  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bundled = bundledConnectorIcons[connectorId.trim().toLowerCase()];
    final icon = bundled ?? declaredConnectorIcons[declaredIcon?.trim().toLowerCase()];
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      alignment: Alignment.center,
      child: icon != null
          ? Icon(icon, size: size * 0.55, color: theme.colorScheme.onSurfaceVariant)
          : Text(
              connectorInitial(name),
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
    );
  }
}

/// The first visible character of [name], uppercased for use as a mark.
String connectorInitial(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return '?';
  return trimmed.substring(0, 1).toUpperCase();
}

/// Bundled brand marks for connectors this build ships.
///
/// A mark is bundled glyph art from the Client's own icon font, never a remote
/// asset: adding one is a code change and can never be driven by catalog data.
const Map<String, IconData> bundledConnectorIcons = <String, IconData>{
  'asana': Icons.checklist_rtl,
  'azure-devops': Icons.cloud_outlined,
  'confluence': Icons.menu_book_outlined,
  'datadog': Icons.monitor_heart_outlined,
  'deepwiki': Icons.auto_stories_outlined,
  'figma': Icons.draw_outlined,
  'github': Icons.code,
  'gitlab': Icons.merge_outlined,
  'gmail': Icons.mail_outline,
  'google-calendar': Icons.calendar_month_outlined,
  'google-drive': Icons.folder_outlined,
  'jira': Icons.view_kanban_outlined,
  'linear': Icons.linear_scale,
  'notion': Icons.description_outlined,
  'postgres': Icons.storage_outlined,
  'sentry': Icons.bug_report_outlined,
  'slack': Icons.forum_outlined,
  'teams': Icons.groups_outlined,
};

/// Icon names a catalog entry may declare today.
///
/// The catalog has no icon field, so this allowlist is forward-compatible data:
/// a declared name this build does not recognize falls through to the letter
/// instead of failing the entry, and no name can ever select a remote asset.
const Map<String, IconData> declaredConnectorIcons = <String, IconData>{
  'calendar': Icons.calendar_month_outlined,
  'chat': Icons.forum_outlined,
  'code': Icons.code,
  'database': Icons.storage_outlined,
  'docs': Icons.description_outlined,
  'mail': Icons.mail_outline,
  'monitor': Icons.monitor_heart_outlined,
  'tasks': Icons.checklist_rtl,
};
