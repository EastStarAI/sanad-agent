import 'package:flutter/material.dart';

/// Resolves a connector icon entirely inside the running Client.
///
/// Order is fixed: a **bundled mark** keyed by the real catalog entry id, then
/// a **declared icon** the catalog names, then the connector's **first
/// letter**. Every shipped catalog entry resolves to an icon; the letter is
/// only for an unknown or true custom server. Nothing here reads the entry
/// URL, and no favicon or remote image is ever requested, because a connector
/// endpoint can name a private host.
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
    final icon = connectorIconData(connectorId, declaredIcon: declaredIcon);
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

/// The icon this build resolves for a connector id and optional declared name.
///
/// Returns null only when neither the real catalog id nor the declared name is
/// known to this build, which leaves the first-letter fallback for unknown or
/// custom servers.
IconData? connectorIconData(String connectorId, {String? declaredIcon}) {
  final bundled = bundledConnectorIcons[connectorId.trim().toLowerCase()];
  if (bundled != null) return bundled;
  return declaredConnectorIcons[declaredIcon?.trim().toLowerCase()];
}

/// The first visible character of [name], uppercased for use as a mark.
String connectorInitial(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return '?';
  return trimmed.substring(0, 1).toUpperCase();
}

/// Bundled brand marks for every reviewed connector this build ships.
///
/// Keys are the real catalog entry ids, so the mapping and the daemon catalog
/// stay one vocabulary. A mark is bundled glyph art from the Client's own icon
/// font, never a remote asset: adding one is a code change and can never be
/// driven by catalog data.
const Map<String, IconData> bundledConnectorIcons = <String, IconData>{
  'airtable': Icons.table_chart_outlined,
  'algolia': Icons.search,
  'alltrails': Icons.terrain,
  'amplitude': Icons.insights,
  'asana': Icons.checklist_rtl,
  'atlassian': Icons.view_kanban_outlined,
  'attio': Icons.contacts_outlined,
  'aws-knowledge': Icons.cloud_outlined,
  'azure-devops': Icons.account_tree_outlined,
  'betterstack': Icons.monitor_outlined,
  'buildkite': Icons.build_circle_outlined,
  'calendly': Icons.event_outlined,
  'canva': Icons.palette_outlined,
  'circleci': Icons.loop,
  'clickup': Icons.task_alt,
  'close': Icons.handshake_outlined,
  'cloudflare': Icons.shield_outlined,
  'cloudinary': Icons.image_outlined,
  'comfy-cloud': Icons.auto_awesome_outlined,
  'context7': Icons.menu_book_outlined,
  'craft': Icons.edit_note,
  'datadog': Icons.monitor_heart_outlined,
  'deepwiki': Icons.auto_stories_outlined,
  'dropbox': Icons.cloud_download_outlined,
  'figma': Icons.draw_outlined,
  'fireflies': Icons.mic_outlined,
  'gamma': Icons.slideshow_outlined,
  'gitlab': Icons.merge_outlined,
  'globalping': Icons.public,
  'gmail': Icons.mail_outline,
  'googledrive': Icons.folder_outlined,
  'grafana': Icons.bar_chart_outlined,
  'hugging-face': Icons.face_outlined,
  'indeed': Icons.work_outline,
  'intercom': Icons.chat_bubble_outline,
  'kiwi': Icons.flight_takeoff,
  'klaviyo': Icons.email_outlined,
  'linear': Icons.linear_scale,
  'microsoft-learn': Icons.school_outlined,
  'miro': Icons.gesture,
  'mixpanel': Icons.analytics_outlined,
  'monday': Icons.view_week_outlined,
  'motherduck': Icons.water_drop_outlined,
  'neon': Icons.bolt_outlined,
  'netlify': Icons.rocket_launch_outlined,
  'notion': Icons.description_outlined,
  'paypal': Icons.payments_outlined,
  'plaid': Icons.account_balance_outlined,
  'postman': Icons.api,
  'prisma-postgres': Icons.dns_outlined,
  'railway': Icons.train_outlined,
  'rentahuman': Icons.person_search,
  'robinhood': Icons.trending_up,
  'semgrep': Icons.security_outlined,
  'sentry': Icons.bug_report_outlined,
  'square': Icons.storefront_outlined,
  'strava': Icons.directions_run,
  'stripe': Icons.credit_card_outlined,
  'supabase': Icons.storage_outlined,
  'todoist': Icons.check_box_outlined,
  'trivago': Icons.hotel_outlined,
  'twelve-data': Icons.show_chart,
  'twilio-docs': Icons.article_outlined,
  'vercel': Icons.change_history,
  'webflow': Icons.web_asset_outlined,
  'wolfram': Icons.calculate_outlined,
  'wordpress-com': Icons.language,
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
