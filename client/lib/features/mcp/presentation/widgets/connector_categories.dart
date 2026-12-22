import 'package:flutter/material.dart';

import 'package:sanad_client/features/mcp/presentation/widgets/connector_list_item.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Category token of a hand-configured server.
///
/// The daemon catalog only declares its own categories, so custom servers are
/// grouped under this stable, locale-independent token.
const String connectorCustomCategoryToken = 'custom';

/// Category token of a catalog entry without a declared category.
const String connectorOtherCategoryToken = 'other';

/// The stable category token of [item].
String connectorCategoryToken(ConnectorListItem item) {
  if (item.isCustom) return connectorCustomCategoryToken;
  final category = item.category.trim();
  return category.isEmpty ? connectorOtherCategoryToken : category;
}

/// The localized heading of one category token.
///
/// Unknown tokens from a newer daemon fall back to the generic heading instead
/// of leaking a wire token into the interface.
String connectorCategoryLabel(AppLocalizations l10n, String token) =>
    switch (token) {
      'mail_calendar' => l10n.connectorsCategoryMailCalendar,
      'documentation' => l10n.connectorsCategoryDocumentation,
      'chat' => l10n.connectorsCategoryChat,
      'project_management' => l10n.connectorsCategoryProjectManagement,
      'developer_tools' => l10n.connectorsCategoryDeveloperTools,
      'observability' => l10n.connectorsCategoryObservability,
      'data' => l10n.connectorsCategoryData,
      connectorCustomCategoryToken => l10n.connectorsSectionCustom,
      _ => l10n.connectorsCategoryOther,
    };

/// The one-line explanation under a category heading.
String connectorCategoryDescription(AppLocalizations l10n, String token) =>
    switch (token) {
      'mail_calendar' => l10n.connectorsCategoryMailCalendarDescription,
      'documentation' => l10n.connectorsCategoryDocumentationDescription,
      'chat' => l10n.connectorsCategoryChatDescription,
      'project_management' =>
        l10n.connectorsCategoryProjectManagementDescription,
      'developer_tools' => l10n.connectorsCategoryDeveloperToolsDescription,
      'observability' => l10n.connectorsCategoryObservabilityDescription,
      'data' => l10n.connectorsCategoryDataDescription,
      connectorCustomCategoryToken => l10n.connectorsCategoryCustomDescription,
      _ => l10n.connectorsCategoryOtherDescription,
    };

/// One heading and its ordered rows.
class ConnectorCategoryGroup {
  const ConnectorCategoryGroup({required this.token, required this.items});

  final String token;
  final List<ConnectorListItem> items;
}

/// Groups already-ordered rows into category sections.
///
/// Section order follows the first appearance of each category, so the curated
/// rank and needs-attention ordering inside the daemon order still decide what
/// the user sees first. Custom servers always come last because they are the
/// user's own additions rather than catalog entries.
List<ConnectorCategoryGroup> groupConnectorItems(
  List<ConnectorListItem> items, {
  String? category,
}) {
  final grouped = <String, List<ConnectorListItem>>{};
  for (final item in items) {
    final token = connectorCategoryToken(item);
    if (category != null && token != category) continue;
    grouped.putIfAbsent(token, () => <ConnectorListItem>[]).add(item);
  }
  final custom = grouped.remove(connectorCustomCategoryToken);
  final groups = [
    for (final entry in grouped.entries)
      ConnectorCategoryGroup(token: entry.key, items: entry.value),
  ];
  if (custom != null) {
    groups.add(
      ConnectorCategoryGroup(
        token: connectorCustomCategoryToken,
        items: custom,
      ),
    );
  }
  return groups;
}

/// The category tokens present in [items], in section order.
List<String> connectorCategoryTokens(List<ConnectorListItem> items) => [
  for (final group in groupConnectorItems(items)) group.token,
];

/// A category section: heading, one-line description, and its responsive rows.
class ConnectorCategorySection extends StatelessWidget {
  const ConnectorCategorySection({
    super.key,
    required this.group,
    required this.columns,
    required this.rowBuilder,
  });

  final ConnectorCategoryGroup group;

  /// 1 on a narrow surface, 2 on a wide one.
  final int columns;

  final Widget Function(ConnectorListItem item) rowBuilder;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          connectorCategoryLabel(l10n, group.token),
          key: Key('connectors_category_heading_${group.token}'),
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          connectorCategoryDescription(l10n, group.token),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) {
            const gap = 10.0;
            final width = columns > 1
                ? (constraints.maxWidth - gap) / columns
                : constraints.maxWidth;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final item in group.items)
                  SizedBox(width: width, child: rowBuilder(item)),
              ],
            );
          },
        ),
      ],
    );
  }
}
