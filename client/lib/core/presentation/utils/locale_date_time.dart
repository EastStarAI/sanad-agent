/// Locale-aware date and time formatting for the Client interface (Plan 463).
///
/// Every absolute date or time the user sees must render in the active app
/// locale. The locale is resolved here instead of at the call site: five of the
/// six raw `DateFormat` call sites in the codebase forgot to pass it and printed
/// English month and weekday names inside an Arabic interface, so leaving the
/// choice to callers is the bug, not the pattern.
///
/// The pattern stays a per-call-site decision:
///
/// ```dart
/// final label = formatLocaleDateTime(context, window.resetAt!, 'EEE, MMM d');
/// ```
library;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Formats [value]'s local time with [pattern] in the active app locale.
String formatLocaleDateTime(
  BuildContext context,
  DateTime value,
  String pattern,
) {
  return formatLocaleDateTimeForLocale(
    Localizations.localeOf(context),
    value,
    pattern,
  );
}

/// Contextless variant for a helper that already resolved the app locale.
///
/// Use it only below a widget boundary that owns the locale; anything that can
/// read a `BuildContext` should call [formatLocaleDateTime] directly.
String formatLocaleDateTimeForLocale(
  Locale locale,
  DateTime value,
  String pattern,
) {
  return DateFormat(pattern, locale.toString()).format(value.toLocal());
}
