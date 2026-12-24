import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/utils/app_platform.dart';

/// Whether the selected Agent runs on this machine.
///
/// Same-machine routing requires a desktop Client: web and mobile are always
/// remote, and an unknown Agent identity is treated as remote. This is the one
/// definition shared by composer attachment routing and the direct workspace
/// file read.
bool isSameMachineAgent(DeviceConfig? activeAgent) {
  if (AppPlatform.isMobile || !AppPlatform.isDesktop) return false;
  if (activeAgent == null) return false;
  return activeAgent.isLocalCandidate;
}
