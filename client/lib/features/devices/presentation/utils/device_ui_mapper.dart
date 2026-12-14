import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

/// The unreachable-device grey, shared by the device glyph and the device
/// status dot so "offline" reads as one colour on every surface.
const Color kDeviceOfflineColor = Color(0xFF9E9E9E);

/// The reachable-device dot colour. The glyph itself uses the theme accent
/// while a device is online; the dot keeps this green so the sidebar header,
/// the conversation context line and the recent-conversation window agree.
const Color kDeviceOnlineStatusColor = Color(0xFF4CAF50);

extension DeviceConfigUI on DeviceConfig {
  IconData get icon {
    final platform = metadata?['platform'] as String?;
    switch (platform?.toLowerCase()) {
      case 'macos':
        return Icons.apple;
      case 'windows':
        return Icons.window;
      case 'linux':
        return Icons.terminal;
      default:
        return Icons.computer;
    }
  }

  Widget buildIcon(BuildContext context, {double size = 16, Color? color}) {
    final platform = metadata?['platform'] as String?;
    final resolvedColor = color ?? this.color(context);
    if (platform?.toLowerCase() == 'linux') {
      return SvgPicture.asset(
        'assets/linux.svg',
        width: size,
        height: size,
        colorFilter: ColorFilter.mode(resolvedColor, BlendMode.srcIn),
      );
    }
    return Icon(
      icon,
      size: size,
      color: resolvedColor,
    );
  }

  Color color(BuildContext context) {
    return isOnline ? Theme.of(context).colorScheme.primary : kDeviceOfflineColor;
  }

  Color iconBackground(BuildContext context) => color(context).withValues(alpha: 0.2);
}
