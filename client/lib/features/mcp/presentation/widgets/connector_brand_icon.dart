import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Resolves a connector icon entirely inside the running Client.
///
/// Order is fixed: a **bundled colored brand mark** keyed by the real catalog
/// entry id, then a **bundled monochrome mark**, then a **declared icon** the
/// catalog names, then the connector's **first letter**. The marks are SVG or
/// PNG files shipped in `assets/connector_icons/`; nothing here reads the entry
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
    final logo = connectorLogoAsset(connectorId);
    final icon = connectorIconData(connectorId, declaredIcon: declaredIcon);
    final backdrop = connectorBrandBackdrop(connectorId);
    final tileColor = switch (backdrop) {
      ConnectorBrandBackdrop.theme => theme.colorScheme.surfaceContainerHighest,
      ConnectorBrandBackdrop.light => connectorLogoLightBackdrop,
      ConnectorBrandBackdrop.dark => connectorLogoDarkBackdrop,
    };
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: tileColor,
        borderRadius: BorderRadius.circular(10),
        // A near-white tile on a dark surface keeps a hairline edge so the
        // tile reads as a deliberate plate, not a glowing square.
        border: backdrop == ConnectorBrandBackdrop.light
            ? Border.all(
                color: theme.colorScheme.outline.withValues(alpha: 0.28),
              )
            : null,
      ),
      alignment: Alignment.center,
      child: switch (logo) {
        null => icon != null
            ? Icon(icon, size: size * 0.55, color: theme.colorScheme.onSurfaceVariant)
            : Text(
                connectorInitial(name),
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
        ConnectorLogo(isVector: true, :final path) => SvgPicture.asset(
          path,
          width: size * 0.62,
          height: size * 0.62,
          semanticsLabel: name,
        ),
        ConnectorLogo(:final path) => Image.asset(
          path,
          width: size * 0.62,
          height: size * 0.62,
          filterQuality: FilterQuality.medium,
          semanticLabel: name,
        ),
      },
    );
  }
}

/// The tile a connector brand mark is painted on.
///
/// The theme surface is the default: it is light in the light themes and dark
/// in the dark ones. A mark whose own colors cannot read on that surface gets a
/// fixed neutral instead, chosen per brand from the shipped asset.
enum ConnectorBrandBackdrop {
  /// The theme's `surfaceContainerHighest`.
  theme,

  /// A near-white neutral for dark and saturated marks.
  light,

  /// The approved neutral `0xFF252525` for light marks.
  dark,
}

/// The neutral behind a mark that needs a light backdrop.
const Color connectorLogoLightBackdrop = Color(0xFFF7F7F7);

/// The neutral behind a mark that needs a dark backdrop.
const Color connectorLogoDarkBackdrop = Color(0xFF252525);

/// Brand ids whose mark needs [connectorLogoLightBackdrop].
///
/// Derived from the mark's own colors: every color reaches the WCAG non-text
/// ratio against this tile but not against the theme surface. A brand whose
/// mark is self-contained (an opaque badge) stays on the theme surface.
const Set<String> lightBackdropConnectorLogoIds = <String>{
  'algolia',
  'alltrails',
  'amplitude',
  'atlassian',
  'betterstack',
  'calendly',
  'circleci',
  'clickup',
  'cloudinary',
  'craft',
  'datadog',
  'dropbox',
  'figma',
  'fireflies',
  'gmail',
  'googledrive',
  'indeed',
  'linear',
  'miro',
  'mixpanel',
  'netlify',
  'notion',
  'paypal',
  'plaid',
  'prisma-postgres',
  'railway',
  'sentry',
  'square',
  'strava',
  'stripe',
  'todoist',
  'trivago',
  'vercel',
  'webflow',
  'wolfram',
  'wordpress-com',
};

/// Brand ids whose mark needs [connectorLogoDarkBackdrop].
const Set<String> darkBackdropConnectorLogoIds = <String>{
  'airtable',
  'asana',
  'attio',
  'azure-devops',
  'buildkite',
  'close',
  'cloudflare',
  'comfy-cloud',
  'gitlab',
  'grafana',
  'hugging-face',
  'intercom',
  'klaviyo',
  'neon',
  'postman',
  'robinhood',
  'supabase',
};

/// The backdrop [connectorId]'s mark is painted on.
ConnectorBrandBackdrop connectorBrandBackdrop(String connectorId) {
  final id = connectorId.trim().toLowerCase();
  if (lightBackdropConnectorLogoIds.contains(id)) {
    return ConnectorBrandBackdrop.light;
  }
  if (darkBackdropConnectorLogoIds.contains(id)) {
    return ConnectorBrandBackdrop.dark;
  }
  return ConnectorBrandBackdrop.theme;
}

/// One bundled brand mark file.
class ConnectorLogo {
  const ConnectorLogo(this.path, {required this.isVector});

  final String path;

  /// True for SVG, false for a raster PNG.
  final bool isVector;
}

/// The bundled brand mark for [connectorId], or null when this build ships
/// none.
ConnectorLogo? connectorLogoAsset(String connectorId) {
  final id = connectorId.trim().toLowerCase();
  if (bundledConnectorLogoIds.contains(id)) {
    return ConnectorLogo('assets/connector_icons/$id.svg', isVector: true);
  }
  if (bundledConnectorRasterLogoIds.contains(id)) {
    return ConnectorLogo('assets/connector_icons/$id.png', isVector: false);
  }
  return null;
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

/// Catalog ids that ship a colored SVG brand mark in
/// `assets/connector_icons/<id>.svg`.
///
/// The files come from Simple Icons at authoring time; the Client never fetches
/// an icon at runtime. The mark is a design asset, not catalog data, so adding
/// one is a code change. Brand marks identify their connector only and remain
/// trademarks of their owners (Simple Icons art is CC0).
const Set<String> bundledConnectorLogoIds = <String>{
  'airtable',
  'algolia',
  'alltrails',
  'asana',
  'atlassian',
  'betterstack',
  'buildkite',
  'calendly',
  'circleci',
  'clickup',
  'cloudflare',
  'cloudinary',
  'datadog',
  'dropbox',
  'figma',
  'gitlab',
  'gmail',
  'googledrive',
  'grafana',
  'hugging-face',
  'indeed',
  'intercom',
  'linear',
  'miro',
  'mixpanel',
  'neon',
  'netlify',
  'notion',
  'paypal',
  'postman',
  'prisma-postgres',
  'railway',
  'robinhood',
  'sentry',
  'square',
  'strava',
  'stripe',
  'supabase',
  'todoist',
  'trivago',
  'vercel',
  'webflow',
  'wolfram',
  'wordpress-com',
};

/// Catalog ids whose colored brand mark is a PNG in
/// `assets/connector_icons/<id>.png`.
///
/// These brands are not published by Simple Icons, so their official site
/// favicon was captured at authoring time. Like the SVG marks, the files are
/// bundled and never fetched at runtime.
const Set<String> bundledConnectorRasterLogoIds = <String>{
  'amplitude',
  'attio',
  'aws-knowledge',
  'azure-devops',
  'canva',
  'close',
  'comfy-cloud',
  'context7',
  'craft',
  'deepwiki',
  'fireflies',
  'gamma',
  'globalping',
  'kiwi',
  'klaviyo',
  'microsoft-learn',
  'monday',
  'motherduck',
  'plaid',
  'rentahuman',
  'semgrep',
  'twelve-data',
  'twilio-docs',
};

/// Catalog ids with no bundled mark at all.
///
/// Empty today: every catalog brand ships a colored mark, so the monochrome
/// Material fallback is exercised only by an unknown or custom server. A new
/// catalog entry must bundle a mark or be recorded here.
const Set<String> connectorLogoFallbackIds = <String>{};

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
