part of '../../sanad_dev_cli.dart';

/// Where a memory-headroom sample came from.
enum TestQueueMemorySource { unknown, linuxMemAvailable, macosReclaimable }

/// One pre-start capacity sample.
///
/// Unknown values stay `null` with a recorded problem; they are never
/// defaulted to zero or to an idle machine. [loadAverage] is lagging demand,
/// not an exact core meter.
class TestQueueSystemCapacity {
  const TestQueueSystemCapacity({
    required this.cpuCores,
    required this.loadAverage,
    required this.freeMemoryBytes,
    required this.totalMemoryBytes,
    this.memorySource = TestQueueMemorySource.unknown,
    this.memoryPressureLevel,
    this.problems = const <String>[],
  });

  final int cpuCores;
  final double? loadAverage;
  final int? freeMemoryBytes;
  final int? totalMemoryBytes;
  final TestQueueMemorySource memorySource;

  /// macOS `kern.memorystatus_vm_pressure_level`: 1 normal, 2 warning,
  /// 4 critical. Pressure may veto admission even with nominal free pages.
  final int? memoryPressureLevel;
  final List<String> problems;

  bool get memoryPressureVeto => (memoryPressureLevel ?? 1) > 1;

  bool get hasUsableReading =>
      problems.isEmpty &&
      loadAverage != null &&
      freeMemoryBytes != null &&
      totalMemoryBytes != null &&
      totalMemoryBytes! > 0;
}

/// Parses the first field of a load-average line.
///
/// Accepts Linux `/proc/loadavg` (`2.50 1.00 0.50 ...`) and the braced macOS
/// `sysctl -n vm.loadavg` form (`{ 3.97 4.20 3.44 }`). Malformed or negative
/// input is unknown, not zero.
double? parseLoadAverage(String text) {
  var body = text.trim();
  if (body.startsWith('{')) body = body.substring(1).trim();
  if (body.endsWith('}')) body = body.substring(0, body.length - 1).trim();
  if (body.isEmpty) return null;
  final first = body.split(RegExp(r'\s+')).first;
  final value = double.tryParse(first);
  if (value == null || value.isNaN || value.isInfinite || value < 0) {
    return null;
  }
  return value;
}

/// Reads `MemTotal` and `MemAvailable` from `/proc/meminfo`.
///
/// A missing or malformed line is `null`; the reader never substitutes zero.
({int? total, int? available}) parseLinuxMeminfo(String text) {
  int? read(String key) {
    final match = RegExp(
      '^$key:\\s*(\\d+)\\s*kB\\s*\$',
      multiLine: true,
    ).firstMatch(text);
    final kb = int.tryParse(match?.group(1) ?? '');
    if (kb == null || kb < 0) return null;
    return kb * 1024;
  }

  return (total: read('MemTotal'), available: read('MemAvailable'));
}

/// Conservative macOS headroom floor: validated free + inactive pages at the
/// page size `vm_stat` reports.
///
/// The page size is required (never guessed) and both page counts must exist.
/// This is only the floor of [macOsAvailableMemoryBytes]: purgeable pages are
/// not added because they may overlap the inactive queue.
int? parseMacOsVmStatHeadroom(String text) {
  final pageSizeMatch = RegExp(r'page size of (\d+) bytes').firstMatch(text);
  final pageSize = int.tryParse(pageSizeMatch?.group(1) ?? '');
  if (pageSize == null || pageSize <= 0) return null;
  int? pages(String label) {
    final match = RegExp('$label:\\s+(\\d+)').firstMatch(text);
    return int.tryParse(match?.group(1) ?? '');
  }

  final free = pages('Pages free');
  final inactive = pages('Pages inactive');
  if (free == null || inactive == null) return null;
  return (free + inactive) * pageSize;
}

/// Parses `kern.memorystatus_vm_pressure_level`; malformed input is unknown.
int? parseMacOsMemoryPressureLevel(String text) {
  final value = int.tryParse(text.trim());
  if (value == null || value < 0) return null;
  return value;
}

/// Parses `kern.memorystatus_level`: the kernel's available-memory
/// percentage, printed by `memory_pressure(8)` as
/// "System-wide memory free percentage". Malformed or out-of-range input is
/// unknown.
int? parseMacOsMemoryStatusLevel(String text) {
  final value = int.tryParse(text.trim());
  if (value == null || value < 0 || value > 100) return null;
  return value;
}

/// macOS available memory for admission: the kernel's reclaimable-aware
/// figure, never below the validated `vm_stat` floor.
///
/// The kernel computes `kern.memorystatus_level` as
/// `memorystatus_available_pages * 100 / total_pages`, where on macOS the
/// available pages are `active + inactive + free + speculative`
/// (`AVAILABLE_NON_COMPRESSED_MEMORY` in `osfmk/vm/vm_page.h`, applied by
/// `vm_pressure_response` in `osfmk/vm/vm_pageout.c`); `memory_pressure(8)`
/// prints that level. The level is an integer percentage refreshed by pageout
/// activity, so the byte-precise free + inactive sum from `vm_stat` stays as a
/// floor: a stale-low level can only fall back to it, and a missing level uses
/// it entirely. A missing `vm_stat` reading stays unknown; the level alone is
/// never accepted as a validated sample.
int? macOsAvailableMemoryBytes({
  required int? vmStatHeadroomBytes,
  required int? memoryStatusLevel,
  required int? totalMemoryBytes,
}) {
  if (vmStatHeadroomBytes == null) return null;
  final level = memoryStatusLevel;
  final total = totalMemoryBytes;
  if (level == null || level < 0 || total == null || total <= 0) {
    return vmStatHeadroomBytes;
  }
  final levelBytes = total * level ~/ 100;
  return max(vmStatHeadroomBytes, levelBytes);
}

/// Samples machine capacity for admission decisions.
///
/// Linux uses `/proc/loadavg` and `MemAvailable`; macOS uses `vm.loadavg`,
/// `hw.memsize`, [macOsAvailableMemoryBytes] (the kernel's available-memory
/// level over the validated free + inactive floor) and the memory-pressure
/// level as a separate veto. A failed, missing or malformed required probe
/// records a problem and leaves the value null so admission fails closed with
/// a clear reason and bounded retry; a missing optional level only falls back
/// to the floor.
TestQueueSystemCapacity readTestQueueSystemCapacity() {
  final cores = Platform.numberOfProcessors < 1
      ? 1
      : Platform.numberOfProcessors;
  double? load;
  int? freeMemory;
  int? totalMemory;
  var memorySource = TestQueueMemorySource.unknown;
  int? pressure;
  final problems = <String>[];
  try {
    if (Platform.isLinux) {
      final loadFile = File('/proc/loadavg');
      if (loadFile.existsSync()) {
        load = parseLoadAverage(loadFile.readAsStringSync());
      }
      if (load == null) problems.add('load-average-unavailable');
      final memFile = File('/proc/meminfo');
      if (memFile.existsSync()) {
        final meminfo = parseLinuxMeminfo(memFile.readAsStringSync());
        totalMemory = meminfo.total;
        freeMemory = meminfo.available;
        if (freeMemory != null) {
          memorySource = TestQueueMemorySource.linuxMemAvailable;
        }
      }
      if (totalMemory == null) problems.add('total-memory-unavailable');
      if (freeMemory == null) problems.add('available-memory-unavailable');
    } else if (Platform.isMacOS) {
      final loadResult = Process.runSync('sysctl', ['-n', 'vm.loadavg']);
      if (loadResult.exitCode == 0) {
        load = parseLoadAverage(loadResult.stdout.toString());
      }
      if (load == null) problems.add('load-average-unavailable');

      final totalResult = Process.runSync('sysctl', ['-n', 'hw.memsize']);
      if (totalResult.exitCode == 0) {
        final parsed = int.tryParse(totalResult.stdout.toString().trim());
        if (parsed != null && parsed > 0) totalMemory = parsed;
      }
      if (totalMemory == null) problems.add('total-memory-unavailable');

      final vmStat = Process.runSync('vm_stat', const []);
      final vmStatHeadroom = vmStat.exitCode == 0
          ? parseMacOsVmStatHeadroom(vmStat.stdout.toString())
          : null;
      // The kernel's own available-memory percentage. It is optional: the
      // validated vm_stat floor remains a usable reading without it.
      int? memoryLevel;
      final levelResult = Process.runSync('sysctl', [
        '-n',
        'kern.memorystatus_level',
      ]);
      if (levelResult.exitCode == 0) {
        memoryLevel = parseMacOsMemoryStatusLevel(
          levelResult.stdout.toString(),
        );
      }
      freeMemory = macOsAvailableMemoryBytes(
        vmStatHeadroomBytes: vmStatHeadroom,
        memoryStatusLevel: memoryLevel,
        totalMemoryBytes: totalMemory,
      );
      if (freeMemory != null) {
        memorySource = TestQueueMemorySource.macosReclaimable;
      }
      if (freeMemory == null) problems.add('free-memory-unavailable');

      final pressureResult = Process.runSync('sysctl', [
        '-n',
        'kern.memorystatus_vm_pressure_level',
      ]);
      if (pressureResult.exitCode == 0) {
        pressure = parseMacOsMemoryPressureLevel(
          pressureResult.stdout.toString(),
        );
      }
      if (pressure == null) problems.add('memory-pressure-unavailable');
    } else {
      problems.add('unsupported-platform');
    }
  } on Object {
    problems.add('probe-failed');
  }
  return TestQueueSystemCapacity(
    cpuCores: cores,
    loadAverage: load,
    freeMemoryBytes: freeMemory,
    totalMemoryBytes: totalMemory,
    memorySource: memorySource,
    memoryPressureLevel: pressure,
    problems: problems,
  );
}

