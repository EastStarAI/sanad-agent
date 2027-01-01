import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

/// Palette of the Change sheets and the Sanad models page.
///
/// [dark] is the approved design palette, kept verbatim for every dark
/// theme. [of] derives the light variant from the local colour scheme
/// roles, so the surfaces follow the selected theme instead of staying
/// dark under a light theme; only the place chips keep design-specific
/// colours, with light equivalents defined alongside.
class ModelsChangeColors {
  const ModelsChangeColors({
    required this.surface,
    required this.box,
    required this.border,
    required this.rowDivider,
    required this.rowSelected,
    required this.primary,
    required this.muted,
    required this.text,
    required this.field,
    required this.placeholder,
    required this.buttonBorder,
    required this.error,
    required this.insideBackground,
    required this.insideForeground,
    required this.localBackground,
    required this.localForeground,
    required this.grab,
    required this.barrier,
    required this.emphasizedBackground,
    required this.emphasizedForeground,
    required this.buttonIcon,
    required this.errorBackground,
    required this.neutralBackground,
    required this.neutralForeground,
    required this.fieldBorder,
    required this.progressTrack,
  });

  final Color surface;
  final Color box;
  final Color border;
  final Color rowDivider;
  final Color rowSelected;
  final Color primary;
  final Color muted;
  final Color text;
  final Color field;
  final Color placeholder;
  final Color buttonBorder;
  final Color error;
  final Color insideBackground;
  final Color insideForeground;
  final Color localBackground;
  final Color localForeground;
  final Color grab;
  final Color barrier;
  final Color emphasizedBackground;
  final Color emphasizedForeground;
  final Color buttonIcon;
  final Color errorBackground;
  final Color neutralBackground;
  final Color neutralForeground;
  final Color fieldBorder;
  final Color progressTrack;

  /// The approved dark palette.
  static const ModelsChangeColors dark = ModelsChangeColors(
    surface: Color(0xFF1F1F1F),
    box: Color(0xFF2A2A2A),
    border: Color(0xFF3B3B3B),
    rowDivider: Color(0x663B3B3B),
    rowSelected: Color(0x1C60A5FA),
    primary: Color(0xFF60A5FA),
    muted: Color(0xFFA9A9A9),
    text: Color(0xFFF4F4F4),
    field: Color(0xFF2B2B2B),
    placeholder: Color(0xFF8D8D8D),
    buttonBorder: Color(0xFF4A4A4A),
    error: Color(0xFFFB7185),
    insideBackground: Color(0xFF0F3D2E),
    insideForeground: Color(0xFF5FD3A4),
    localBackground: Color(0xFF4A3410),
    localForeground: Color(0xFFF0B95A),
    grab: Color(0xFF5A5A5A),
    barrier: Color(0xAA000000),
    emphasizedBackground: Color(0xFF3B82F6),
    emphasizedForeground: Color(0xFFF4F4F4),
    buttonIcon: Color(0xFFCFCFCF),
    errorBackground: Color(0x33FB7185),
    neutralBackground: Color(0xFF3A3A3A),
    neutralForeground: Color(0xFFCFCFCF),
    fieldBorder: Color(0x883B3B3B),
    progressTrack: Color(0xFF3D3D3D),
  );

  /// The palette for [context]'s theme: the approved palette in dark
  /// themes, colour-scheme roles in light themes.
  factory ModelsChangeColors.of(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (scheme.brightness == Brightness.dark) return dark;
    return ModelsChangeColors(
      surface: scheme.surface,
      box: scheme.surfaceContainerLowest,
      border: scheme.outlineVariant,
      rowDivider: scheme.outlineVariant.withValues(alpha: 0.66),
      rowSelected: scheme.primary.withValues(alpha: 0.11),
      primary: scheme.primary,
      muted: AppGlass.mutedInk(context),
      text: scheme.onSurface,
      field: scheme.surfaceContainerLow,
      placeholder: AppGlass.placeholderInk(context),
      buttonBorder: scheme.outline,
      error: scheme.error,
      insideBackground: const Color(0xFFD1FAE5),
      insideForeground: const Color(0xFF065F46),
      localBackground: const Color(0xFFFEF3C7),
      localForeground: const Color(0xFF92400E),
      grab: scheme.onSurfaceVariant.withValues(alpha: 0.55),
      barrier: scheme.scrim.withValues(alpha: 0.5),
      emphasizedBackground: scheme.primary,
      emphasizedForeground: scheme.onPrimary,
      buttonIcon: scheme.onSurfaceVariant,
      errorBackground: scheme.error.withValues(alpha: 0.12),
      neutralBackground: scheme.surfaceContainerHigh,
      neutralForeground: scheme.onSurfaceVariant,
      fieldBorder: scheme.outlineVariant.withValues(alpha: 0.8),
      progressTrack: scheme.surfaceContainerHigh,
    );
  }
}

/// Width below which the phone presentation (bottom sheet / full page) applies.
const double kModelsChangePhoneBreakpoint = 640;

/// Stable keys owned by the Change sheets and the Sanad models page.
class ModelsChangeKeys {
  ModelsChangeKeys._();

  static const Key chatSheet = Key('models_change_sheet_chat');
  static const Key transcriptionSheet = Key('models_change_sheet_transcription');
  static const Key searchSheet = Key('models_change_sheet_search');
  static const Key sanadModelsPage = Key('models_sanad_page');
  static const Key searchField = Key('models_change_search_field');
  static const Key error = Key('models_change_error');
  static const Key retry = Key('models_change_retry');
  static const Key noProviders = Key('models_change_no_providers');
  static const Key searchOptionDdg = Key('models_change_search_option_ddg');
  static const Key searchOptionSerper = Key('models_change_search_option_serper');
  static const Key imageAddProvider = Key('models_change_image_add_provider');
  static const Key serperAddKey = Key('models_change_serper_add_key');
  static const Key serperKeyField = Key('models_change_serper_key_field');
  static const Key serperKeyEye = Key('models_change_serper_key_eye');
  static const Key serperKeySave = Key('models_change_serper_key_save');
  static const Key sanadBack = Key('models_sanad_back');
  static const Key sanadConfirmDelete = Key('models_sanad_confirm_delete');

  static Key sheet(String kind) => Key('models_change_sheet_$kind');
  static Key group(String providerId) => Key('models_change_group_$providerId');
  static Key option(String providerId, String model) => Key('models_change_option_${providerId}_$model');
  static Key transcriptionOption(String id) => Key('models_change_transcription_$id');
  static Key imageOption(String id) => Key('models_change_image_option_$id');
  static Key transcriptionSource(String id) => Key('models_change_transcription_source_$id');
  static const Key transcriptionGroqAddKey = Key(
    'models_change_transcription_groq_add_key',
  );
  static const Key transcriptionDeepgramAddKey = Key(
    'models_change_transcription_deepgram_add_key',
  );
  static const Key readAloudLocalRow = Key('models_change_read_aloud_local');
  static const Key readAloudSearchField = Key('models_change_read_aloud_search');
  static const Key readAloudAddProvider = Key('models_change_read_aloud_add_provider');
  static Key readAloudProvider(String id) => Key('models_change_read_aloud_provider_$id');
  static Key readAloudModel(String id) => Key('models_change_read_aloud_model_$id');
  static Key readAloudVoice(String id) => Key('models_change_read_aloud_voice_$id');
  static Key readAloudSample(String id) => Key('models_change_read_aloud_sample_$id');
  static Key readAloudVoicesRetry(String model) => Key('models_change_read_aloud_voices_retry_$model');
  static const Key readAloudLocalDownload = Key('models_change_read_aloud_local_download');
  static const Key readAloudLocalCancel = Key('models_change_read_aloud_local_cancel');
  static const Key readAloudLocalDelete = Key('models_change_read_aloud_local_delete');
  static const Key readAloudLocalDeleteConfirm = Key('models_change_read_aloud_local_delete_confirm');
  static Key sanadDelete(String id) => Key('models_sanad_delete_$id');
  static Key sanadUsed(String id) => Key('models_sanad_used_$id');
  static Key sanadRow(String id) => Key('models_sanad_row_$id');
}

/// Shows the Change surface: a phone bottom sheet or a small centered window
/// on desktop, with the same content.
Future<T?> showModelsChangeSurface<T>(
  BuildContext context, {
  required String kind,
  required Widget Function(BuildContext context, bool isSheet) builder,
}) {
  final compact = MediaQuery.sizeOf(context).width < kModelsChangePhoneBreakpoint;
  if (compact) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierColor: AppGlass.barrier,
      builder: (sheetContext) {
        return Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
          ),
          child: GlassDialogSurface(
            key: ModelsChangeKeys.sheet(kind),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
            child: Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.9,
              ),
              child: SafeArea(top: false, child: builder(sheetContext, true)),
            ),
          ),
        );
      },
    );
  }
  return showDialog<T>(
    context: context,
    barrierColor: AppGlass.barrier,
    builder: (dialogContext) => Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(24),
      child: GlassDialogSurface(
        key: ModelsChangeKeys.sheet(kind),
        borderRadius: BorderRadius.circular(18),
        child: Container(
          width: 480,
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.85,
          ),
          child: builder(dialogContext, false),
        ),
      ),
    ),
  );
}

/// Shared frame: grab handle and header on the phone, close/title row on
/// desktop, then a scrollable body.
class ModelsChangeLayout extends StatelessWidget {
  const ModelsChangeLayout({
    super.key,
    required this.isSheet,
    required this.title,
    required this.children,
    this.header,
    this.footer,
  });

  final bool isSheet;
  final String title;
  final Widget? header;
  final Widget? footer;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colors = ModelsChangeColors.of(context);
    final horizontal = isSheet ? 16.0 : 18.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isSheet)
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 10),
            child: Center(
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.grab,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            horizontal,
            isSheet ? 0 : 18,
            horizontal,
            isSheet ? 0 : 0,
          ),
          child:
              header ??
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        color: colors.text,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        height: 1.6,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const Key('models_change_close'),
                    tooltip: l10n.close,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 28,
                      height: 28,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(
                      Symbols.close,
                      size: 22,
                      color: colors.muted,
                    ),
                  ),
                ],
              ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              horizontal,
              0,
              horizontal,
              footer == null ? (isSheet ? 28 : 18) : 0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
        if (footer != null)
          Padding(
            padding: EdgeInsets.fromLTRB(horizontal + 4, 10, horizontal + 4, isSheet ? 28 : 18),
            child: footer,
          ),
      ],
    );
  }
}

class ModelsChangeSearchField extends StatelessWidget {
  const ModelsChangeSearchField({
    super.key,
    required this.controller,
    required this.hint,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = ModelsChangeColors.of(context);
    return Container(
      height: 42,
      decoration: BoxDecoration(
        color: AppGlass.innerSurface(context),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppGlass.innerBorder(context)),
      ),
      alignment: AlignmentDirectional.centerStart,
      child: TextField(
        key: ModelsChangeKeys.searchField,
        controller: controller,
        onChanged: onChanged,
        textAlignVertical: TextAlignVertical.center,
        cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,
        style: DefaultTextStyle.of(context).style.copyWith(
          color: colors.text,
          fontSize: 14,
          height: 1.4,
        ),
        decoration: InputDecoration(
          isDense: true,
          border: InputBorder.none,
          hintText: hint,
          hintStyle: TextStyle(
            color: colors.placeholder,
            fontSize: 14,
          ),
          prefixIcon: Icon(
            Symbols.search,
            size: 19,
            color: colors.muted,
          ),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 38,
            minHeight: 38,
          ),
          contentPadding: const EdgeInsetsDirectional.only(end: 12),
        ),
      ),
    );
  }
}

class ModelsChangeSectionHeader extends StatelessWidget {
  const ModelsChangeSectionHeader({super.key, this.title, this.chip});

  final Widget? title;
  final Widget? chip;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
      child: Row(
        children: [
          if (title != null) Flexible(child: title!),
          if (title != null && chip != null) const SizedBox(width: 8),
          if (chip != null) chip!,
        ],
      ),
    );
  }
}

enum ModelsChangeChipKind { insideSanad, local, cloud, neutral }

class ModelsChangeChip extends StatelessWidget {
  const ModelsChangeChip({super.key, required this.label, required this.kind});

  final String label;
  final ModelsChangeChipKind kind;

  @override
  Widget build(BuildContext context) {
    final colors = ModelsChangeColors.of(context);
    final (Color background, Color foreground) = switch (kind) {
      ModelsChangeChipKind.insideSanad => (
        colors.insideBackground,
        colors.insideForeground,
      ),
      ModelsChangeChipKind.local => (
        colors.localBackground,
        colors.localForeground,
      ),
      ModelsChangeChipKind.cloud => (colors.primary.withValues(alpha: 0.22), colors.primary),
      ModelsChangeChipKind.neutral => (
        colors.neutralBackground,
        colors.neutralForeground,
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: foreground,
          fontSize: 11.5,
          fontWeight: FontWeight.w500,
          height: 1.5,
        ),
      ),
    );
  }
}

/// Place chip derived from the wire place; unknown and cloud show nothing.
class ModelsChangePlaceChip extends StatelessWidget {
  const ModelsChangePlaceChip({super.key, required this.place});

  final String? place;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return switch (place) {
      'inside_sanad' => ModelsChangeChip(
        label: l10n.modelsPlaceInsideSanad,
        kind: ModelsChangeChipKind.insideSanad,
      ),
      'local' => ModelsChangeChip(
        label: l10n.modelsPlaceLocal,
        kind: ModelsChangeChipKind.local,
      ),
      _ => const SizedBox.shrink(),
    };
  }
}

class ModelsChangeBox extends StatelessWidget {
  const ModelsChangeBox({super.key, required this.children, this.pageCard = false});

  final List<Widget> children;

  /// On the full Sanad models page the box is a page card (its own blur);
  /// inside a Change window it is only the faint inner layer over the
  /// window's one blur.
  final bool pageCard;

  @override
  Widget build(BuildContext context) {
    final colors = ModelsChangeColors.of(context);
    final items = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        items.add(
          Divider(
            height: 1,
            thickness: 1,
            color: colors.rowDivider,
          ),
        );
      }
      items.add(children[i]);
    }
    final box = Container(
      decoration: BoxDecoration(
        color: pageCard ? AppGlass.cardColor(context, opaqueColor: colors.box) : AppGlass.innerSurface(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: pageCard
              ? (AppGlass.usesCustomBackground(context)
                    ? AppGlass.cardBorder(context, opaqueAlpha: 0.53)
                    : colors.fieldBorder)
              : AppGlass.innerBorder(context),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: items,
      ),
    );
    if (!pageCard) return box;
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: GlassBackdropFilter(filter: AppGlass.cardFilter, child: box),
    );
  }
}

class ModelsChangeRow extends StatelessWidget {
  const ModelsChangeRow({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.selected = false,
    this.onTap,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = ModelsChangeColors.of(context);
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 38),
        child: Row(
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: 10)],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: colors.text,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                      height: 1.5,
                    ),
                  ),
                  if (subtitle != null)
                    Text(
                      subtitle!,
                      style: TextStyle(
                        color: colors.muted,
                        fontSize: 12,
                        height: 1.5,
                      ),
                    ),
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 10),
              trailing!,
            ],
          ],
        ),
      ),
    );
    return Material(
      color: selected ? colors.rowSelected : Colors.transparent,
      child: onTap == null ? content : InkWell(onTap: onTap, child: content),
    );
  }
}

class ModelsChangeCheckMark extends StatelessWidget {
  const ModelsChangeCheckMark({super.key});

  @override
  Widget build(BuildContext context) => Icon(
    Symbols.check_circle,
    size: 22,
    color: ModelsChangeColors.of(context).primary,
  );
}

class ModelsChangeActionButton extends StatelessWidget {
  const ModelsChangeActionButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.emphasized = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final colors = ModelsChangeColors.of(context);
    final baseStyle = DefaultTextStyle.of(context).style.merge(
      const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
    );
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 14),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      textStyle: WidgetStatePropertyAll(baseStyle),
      side: WidgetStatePropertyAll(
        BorderSide(color: colors.buttonBorder),
      ),
      backgroundColor: emphasized
          ? WidgetStatePropertyAll(colors.emphasizedBackground)
          : const WidgetStatePropertyAll(Colors.transparent),
      foregroundColor: WidgetStatePropertyAll(
        emphasized ? colors.emphasizedForeground : colors.text,
      ),
      iconSize: const WidgetStatePropertyAll(18),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    final child = icon == null
        ? Text(label)
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: colors.buttonIcon),
              const SizedBox(width: 6),
              Text(label),
            ],
          );
    // A plain button keeps the chrome identical in every state; disabled
    // styling stays the platform default.
    return OutlinedButton(
      onPressed: onPressed,
      style: style,
      child: child,
    );
  }
}

class ModelsChangeErrorText extends StatelessWidget {
  const ModelsChangeErrorText({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = ModelsChangeColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: colors.errorBackground,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        message,
        style: TextStyle(
          color: colors.error,
          fontSize: 12.5,
          height: 1.5,
        ),
      ),
    );
  }
}

class ModelsChangeLoading extends StatelessWidget {
  const ModelsChangeLoading({super.key});

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.symmetric(vertical: 36),
    child: Center(child: AppProgressIndicator(strokeWidth: 2)),
  );
}

class ModelsChangeRetryCard extends StatelessWidget {
  const ModelsChangeRetryCard({
    super.key,
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colors = ModelsChangeColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            message,
            key: ModelsChangeKeys.error,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: colors.muted,
              fontSize: 13,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: ModelsChangeActionButton(
              key: ModelsChangeKeys.retry,
              label: l10n.retry,
              onPressed: onRetry,
            ),
          ),
        ],
      ),
    );
  }
}

/// Bytes formatted through the locale, matching the dictation sheet.
String? modelsChangeByteLabel(AppLocalizations l10n, int? bytes) {
  if (bytes == null || bytes <= 0) return null;
  const mb = 1024 * 1024;
  final value = bytes / mb;
  return value >= 1024
      ? l10n.dictationModelSizeGb((value / 1024).toStringAsFixed(1))
      : l10n.dictationModelSizeMb(value.toStringAsFixed(0));
}
