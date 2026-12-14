import 'package:flutter/material.dart';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/utils/device_ui_mapper.dart';

/// The one device identity the product renders anywhere it names a device.
///
/// It is the composition the sidebar device selector established, extracted so
/// no surface rebuilds it by hand: the operating-system glyph the device
/// reported, the device name, and a status dot painted with the reachability
/// colour.
///
/// Reuse is the contract, not a convenience. An offline device must read grey
/// and a macOS, Windows or Linux device must keep its glyph in the sidebar
/// header, the conversation context line, the sidebar's conversation list and
/// the cross-device window alike; a second hand-built copy is how those drifted
/// apart before.
class DeviceIdentity extends StatelessWidget {
  /// The device to identify. Its platform metadata selects the glyph and its
  /// [DeviceConfig.isOnline] selects the dot colour.
  final DeviceConfig device;

  /// Operating-system glyph size. Every current surface uses 16; dense rows may
  /// shrink it, but they keep the same glyph and dot.
  final double iconSize;

  /// Diameter of the reachability dot: 7 in the header, 5 in dense rows.
  final double dotSize;

  /// Gap between the glyph and the name.
  final double nameGap;

  /// Gap between the name and the dot.
  final double dotGap;

  /// Style of the name; each surface owns its own type ramp.
  final TextStyle? nameStyle;

  /// Reading direction of the name. Device names can be Arabic while the
  /// surrounding interface is English, so the surfaces pass the resolved
  /// direction instead of this widget guessing one.
  final TextDirection? nameDirection;

  /// Lets a surface key the dot for its own assertions; the identity itself
  /// stays key-free so the same widget can appear many times in one list.
  final Key? dotKey;

  const DeviceIdentity({
    super.key,
    required this.device,
    this.iconSize = 16,
    this.dotSize = 7,
    this.nameGap = 6,
    this.dotGap = 6,
    this.nameStyle,
    this.nameDirection,
    this.dotKey,
  });

  @override
  Widget build(BuildContext context) {
    final glyph = device.buildIcon(context, size: iconSize);
    final dot = _DeviceStatusDot(
      key: dotKey,
      isOnline: device.isOnline,
      size: dotSize,
    );

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        glyph,
        SizedBox(width: nameGap),
        Flexible(
          child: Text(
            device.name,
            textDirection: nameDirection,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: nameStyle,
          ),
        ),
        SizedBox(width: dotGap),
        dot,
      ],
    );
  }
}

/// Reachability dot: green while the device is reachable, the offline grey
/// otherwise. The colour is the only status signal, so it is never omitted —
/// an unreachable device must not look merely unnamed.
class _DeviceStatusDot extends StatelessWidget {
  final bool isOnline;
  final double size;

  const _DeviceStatusDot({super.key, required this.isOnline, required this.size});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: isOnline ? kDeviceOnlineStatusColor : kDeviceOfflineColor,
        shape: BoxShape.circle,
      ),
    );
  }
}
