part of 'dictation_cubit.dart';

/// Rebuilds the model projection from one whole `stt_status` answer: the
/// daemon's status is authoritative, so nothing merges against the previous
/// projection (a refresh can neither erase a running download nor invent one).
DictationModelStatus _modelStatusFromEvent(Map<String, dynamic> event) {
  final selected = event['selected'] as String?;
  final supported = event['supported'] != false;
  final rawModels = event['models'];
  final candidates = rawModels is List ? rawModels : const [];
  final models = <DictationModelOption>[];
  for (final entry in candidates) {
    if (entry is! Map) continue;
    final description = entry['description'];
    models.add(
      DictationModelOption(
        id: (entry['id'] as String?) ?? '',
        name: entry['name'] as String?,
        labelCode: entry['label_code'] as String?,
        // A locale map, so a model's own copy travels with the model and the
        // Client never has to grow a string per catalog entry.
        description: description is Map
            ? {
                for (final item in description.entries)
                  if (item.key is String && item.value is String)
                    item.key as String: item.value as String,
              }
            : const {},
        badge: entry['badge'] as String?,
        speedTier: (entry['speed_tier'] as num?)?.toInt(),
        sizeBytes: (entry['size_bytes'] as num?)?.toInt(),
        streaming: entry['streaming'] == true,
        location: (entry['location'] as String?) ?? 'local',
        hosted: entry['hosted'] == true,
        installed: entry['installed'] == true,
      ),
    );
  }
  // The daemon states the running install in its status. Absent means nothing
  // is in flight, which is the only honest way for a reopened sheet, a device
  // switch, or a reconnect to know that a download ended.
  final install = event['install'];
  final installFields = install is Map ? install : const {};
  final installModelId = installFields['model_id'] as String?;
  final installReceived = (installFields['received_bytes'] as num?)?.toInt();
  final installTotal = (installFields['total_bytes'] as num?)?.toInt();
  final installRate = (installFields['bytes_per_second'] as num?)?.toInt();
  final installPhase = installFields['phase'] as String?;
  final selectedEntry = models.where((m) => m.id == selected).firstOrNull;
  // `ready` is authoritative; the installed flag is only a catalog echo and is
  // absent for an override model that is on disk but not in the catalog.
  final readyFlag = event['ready'];
  final reason = event['reason'] as String?;
  return DictationModelStatus(
    source: DictationTranscriptionSource.fromJson(event['source']),
    selectedModelId: selected,
    isReady: readyFlag is bool ? readyFlag : (selectedEntry?.installed ?? false),
    installedBytes: selectedEntry?.sizeBytes,
    // Same field, two meanings: unsupported is a platform verdict, while a
    // supported-but-not-ready device (native runtime missing or preparing)
    // must keep its reason so the sheet can offer the prepare action.
    unavailableReason: supported ? null : reason,
    readinessReason: supported ? reason : null,
    isPlatformSupported: supported,
    busy: event['busy'] == true,
    models: models,
    installingModelId: installModelId,
    downloadProgress: installTotal != null &&
            installTotal > 0 &&
            installReceived != null
        ? (installReceived / installTotal).clamp(0.0, 1.0)
        : null,
    installReceivedBytes: installReceived,
    installTotalBytes: installTotal,
    installBytesPerSecond: installRate,
    installPhase: installPhase,
  );
}
