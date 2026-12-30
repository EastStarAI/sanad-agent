import 'package:flutter/material.dart';

import 'package:sanad_client/core/theme/activity_animation_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The client's one compact search field: live filter text, a leading search
/// glyph, and a clear action while there is a query. It never takes focus on
/// open, so entering a surface does not raise a keyboard before the user asks.
class AppSearchField extends StatelessWidget {
  const AppSearchField({
    super.key,
    required this.controller,
    required this.query,
    required this.hintText,
    required this.onChanged,
    required this.onClear,
    this.textFieldKey,
    this.clearButtonKey,
    this.textStyle,
  });

  final TextEditingController controller;
  final String query;
  final String hintText;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;
  final Key? textFieldKey;
  final Key? clearButtonKey;

  /// Optional input/hint style; callers that sit beside denser rows (the
  /// Files tree) pass their row style so the hint matches them. Null keeps
  /// the Material default, as before.
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide.none,
    );
    return TextField(
      cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,
      key: textFieldKey,
      controller: controller,
      onChanged: onChanged,
      style: textStyle,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: hintText,
        hintStyle: textStyle,
        isDense: true,
        prefixIcon: const Icon(Icons.search, size: 18),
        prefixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 36),
        suffixIcon: query.isNotEmpty
            ? IconButton(
                key: clearButtonKey,
                tooltip: l10n.clearSearch,
                icon: const Icon(Icons.close, size: 18),
                onPressed: onClear,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              )
            : null,
        filled: true,
        fillColor: theme.colorScheme.onSurface.withValues(alpha: 0.06),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        border: border,
        enabledBorder: border,
        focusedBorder: border,
      ),
    );
  }
}
