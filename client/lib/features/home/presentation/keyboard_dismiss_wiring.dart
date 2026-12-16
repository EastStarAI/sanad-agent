import 'package:flutter/foundation.dart';
import 'package:sanad_client/utils/app_platform.dart';

/// Eligibility and test seam for the Home shell's interactive keyboard wrapper.
///
/// Only iOS conversation Home surfaces enable the native wrapper; Android,
/// desktop, web, and Schedules (`deviceContent != null`) stay pass-through.
class HomeKeyboardDismissWiring {
  HomeKeyboardDismissWiring._();

  /// Platform override for Home wiring tests; null delegates to [AppPlatform].
  @visibleForTesting
  static bool? debugIsIOSOverride;

  static bool isEnabled({required bool hasDeviceContent}) {
    final isIOS = debugIsIOSOverride ?? AppPlatform.isIOS;
    return isIOS && !hasDeviceContent;
  }
}
