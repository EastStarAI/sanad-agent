import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Approved palette of the Change sheets and the Sanad models page.
abstract final class ModelsChangeColors {
  static const Color surface = Color(0xFF1F1F1F);
  static const Color box = Color(0xFF2A2A2A);
  static const Color border = Color(0xFF3B3B3B);
  static const Color rowDivider = Color(0x663B3B3B);
  static const Color rowSelected = Color(0x1C60A5FA);
  static const Color primary = Color(0xFF60A5FA);
  static const Color muted = Color(0xFFA9A9A9);
  static const Color text = Color(0xFFF4F4F4);
  static const Color field = Color(0xFF2B2B2B);
  static const Color placeholder = Color(0xFF8D8D8D);
  static const Color buttonBorder = Color(0xFF4A4A4A);
  static const Color error = Color(0xFFFB7185);
  static const Color insideBackground = Color(0xFF0F3D2E);
  static const Color insideForeground = Color(0xFF5FD3A4);
  static const Color localBackground = Color(0xFF4A3410);
  static const Color localForeground = Color(0xFFF0B95A);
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
  static const Key serperAddKey = Key('models_change_serper_add_key');
  static const Key serperKeyField = Key('models_change_serper_key_field');
  static const Key serperKeyEye = Key('models_change_serper_key_eye');
  static const Key serperKeySave = Key('models_change_serper_key_save');
  static const Key sanadBack = Key('models_sanad_back');
  static const Key sanadConfirmDelete = Key('models_sanad_confirm_delete');

  static Key sheet(String kind) => Key('models_change_sheet_$kind');
  static Key group(String providerId) => Key('models_change_group_$providerId');
  static Key option(String providerId, String model) =>
      Key('models_change_option_${providerId}_$model');
  static Key transcriptionOption(String id) =>
      Key('models_change_transcription_$id');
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
  final compact =
      MediaQuery.sizeOf(context).width < kModelsChangePhoneBreakpoint;
  if (compact) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierColor: const Color(0xAA000000),
      builder: (sheetContext) {
        return Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
          ),
          child: Container(
            key: ModelsChangeKeys.sheet(kind),
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.9,
            ),
            decoration: const BoxDecoration(
              color: ModelsChangeColors.surface,
              borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
              border: Border(
                top: BorderSide(color: ModelsChangeColors.border),
              ),
            ),
            child: SafeArea(top: false, child: builder(sheetContext, true)),
          ),
        );
      },
    );
  }
  return showDialog<T>(
    context: context,
    barrierColor: const Color(0xAA000000),
    builder: (dialogContext) => Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(24),
      child: Container(
        key: ModelsChangeKeys.sheet(kind),
        width: 480,
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.85,
        ),
        decoration: BoxDecoration(
          color: ModelsChangeColors.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: ModelsChangeColors.border),
        ),
        child: builder(dialogContext, false),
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
  });

  final bool isSheet;
  final String title;
  final Widget? header;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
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
                  color: const Color(0xFF5A5A5A),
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
                      style: const TextStyle(
                        color: ModelsChangeColors.text,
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
                    icon: const Icon(
                      Symbols.close,
                      size: 22,
                      color: ModelsChangeColors.muted,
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
              isSheet ? 28 : 18,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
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
    return Container(
      height: 42,
      decoration: BoxDecoration(
        color: ModelsChangeColors.field,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0x883B3B3B)),
      ),
      alignment: AlignmentDirectional.centerStart,
      child: TextField(
        key: ModelsChangeKeys.searchField,
        controller: controller,
        onChanged: onChanged,
        textAlignVertical: TextAlignVertical.center,
        cursorOpacityAnimates:
            ActivityAnimationPolicy.allowCaretOpacityAnimation,
        style: DefaultTextStyle.of(context).style.copyWith(
          color: ModelsChangeColors.text,
          fontSize: 14,
          height: 1.4,
        ),
        decoration: InputDecoration(
          isDense: true,
          border: InputBorder.none,
          hintText: hint,
          hintStyle: const TextStyle(
            color: ModelsChangeColors.placeholder,
            fontSize: 14,
          ),
          prefixIcon: const Icon(
            Symbols.search,
            size: 19,
            color: ModelsChangeColors.muted,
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

enum ModelsChangeChipKind { insideSanad, local, neutral }

class ModelsChangeChip extends StatelessWidget {
  const ModelsChangeChip({super.key, required this.label, required this.kind});

  final String label;
  final ModelsChangeChipKind kind;

  @override
  Widget build(BuildContext context) {
    final (Color background, Color foreground) = switch (kind) {
      ModelsChangeChipKind.insideSanad => (
        ModelsChangeColors.insideBackground,
        ModelsChangeColors.insideForeground,
      ),
      ModelsChangeChipKind.local => (
        ModelsChangeColors.localBackground,
        ModelsChangeColors.localForeground,
      ),
      ModelsChangeChipKind.neutral => (
        const Color(0xFF3A3A3A),
        const Color(0xFFCFCFCF),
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
  const ModelsChangeBox({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final items = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        items.add(
          const Divider(
            height: 1,
            thickness: 1,
            color: ModelsChangeColors.rowDivider,
          ),
        );
      }
      items.add(children[i]);
    }
    return Container(
      decoration: BoxDecoration(
        color: ModelsChangeColors.box,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0x883B3B3B)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: items,
      ),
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
                    style: const TextStyle(
                      color: ModelsChangeColors.text,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                      height: 1.5,
                    ),
                  ),
                  if (subtitle != null)
                    Text(
                      subtitle!,
                      style: const TextStyle(
                        color: ModelsChangeColors.muted,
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
      color: selected ? ModelsChangeColors.rowSelected : Colors.transparent,
      child: onTap == null
          ? content
          : InkWell(onTap: onTap, child: content),
    );
  }
}

class ModelsChangeCheckMark extends StatelessWidget {
  const ModelsChangeCheckMark({super.key});

  @override
  Widget build(BuildContext context) => const Icon(
    Symbols.check_circle,
    size: 22,
    color: ModelsChangeColors.primary,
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
      side: const WidgetStatePropertyAll(
        BorderSide(color: ModelsChangeColors.buttonBorder),
      ),
      backgroundColor: emphasized
          ? const WidgetStatePropertyAll(Color(0xFF3B82F6))
          : const WidgetStatePropertyAll(Colors.transparent),
      foregroundColor: const WidgetStatePropertyAll(ModelsChangeColors.text),
      iconSize: const WidgetStatePropertyAll(18),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    final child = icon == null
        ? Text(label)
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: const Color(0xFFCFCFCF)),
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
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: const Color(0x33FB7185),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        message,
        style: const TextStyle(
          color: ModelsChangeColors.error,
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
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            message,
            key: ModelsChangeKeys.error,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: ModelsChangeColors.muted,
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
