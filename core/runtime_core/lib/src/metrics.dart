import 'dart:convert';
import 'dart:io';

/// 一次只读系统指标采样。字段与主工程 `system.metrics` 对齐，缺失项不返回。
class SystemMetrics {
  const SystemMetrics({
    required this.sampledAt,
    this.cpuPercent,
    this.memoryTotalBytes,
    this.memoryFreeBytes,
    this.uptimeSeconds,
    this.note = '',
  });

  final DateTime sampledAt;
  final double? cpuPercent;
  final int? memoryTotalBytes;
  final int? memoryFreeBytes;
  final double? uptimeSeconds;
  final String note;

  int? get memoryUsedBytes {
    final total = memoryTotalBytes;
    final free = memoryFreeBytes;
    if (total == null || free == null || free > total) {
      return null;
    }
    return total - free;
  }

  double? get memoryPercent {
    final used = memoryUsedBytes;
    final total = memoryTotalBytes;
    if (used == null || total == null || total <= 0) {
      return null;
    }
    final value = used * 100 / total;
    return value > 100 ? 100 : value;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'sampledAt': sampledAt.toIso8601String(),
    if (cpuPercent != null) 'cpuPercent': cpuPercent,
    if (memoryTotalBytes != null) 'memoryTotalBytes': memoryTotalBytes,
    if (memoryFreeBytes != null) 'memoryFreeBytes': memoryFreeBytes,
    if (memoryUsedBytes != null) 'memoryUsedBytes': memoryUsedBytes,
    if (memoryPercent != null) 'memoryPercent': memoryPercent,
    if (uptimeSeconds != null) 'uptimeSeconds': uptimeSeconds,
    if (note.isNotEmpty) 'note': note,
  };
}

/// Linux 只读采样：/proc/stat、/proc/meminfo、/proc/uptime，不执行命令。
/// 非 Linux 返回带 note 的空采样，能力本身仍能正常结束。
Future<SystemMetrics> readSystemMetrics() async {
  final now = DateTime.now();
  if (!Platform.isLinux) {
    return SystemMetrics(
      sampledAt: now,
      note: '实时指标只支持 Linux，当前平台为 ${Platform.operatingSystem}',
    );
  }
  final cpu = await _readCpuPercent();
  final memory = await _readMemory();
  final uptime = await _readUptime();
  return SystemMetrics(
    sampledAt: DateTime.now(),
    cpuPercent: cpu,
    memoryTotalBytes: memory?.$1,
    memoryFreeBytes: memory?.$2,
    uptimeSeconds: uptime,
  );
}

Future<double?> _readCpuPercent() async {
  try {
    final first = await _readProcStat();
    if (first == null) {
      return null;
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final second = await _readProcStat();
    if (second == null) {
      return null;
    }
    final total = second.total - first.total;
    final idle = second.idle - first.idle;
    if (total <= 0) {
      return null;
    }
    final value = (total - idle) * 100 / total;
    if (value.isNaN || value.isInfinite || value < 0) {
      return null;
    }
    return value > 100 ? 100 : value;
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

Future<({int total, int idle})?> _readProcStat() async {
  final text = await File('/proc/stat')
      .readAsString()
      .timeout(const Duration(seconds: 3));
  for (final line in const LineSplitter().convert(text)) {
    if (!line.startsWith('cpu ')) {
      continue;
    }
    final fields = line.split(RegExp(r'\s+')).skip(1).toList();
    var total = 0;
    for (final field in fields) {
      total += int.tryParse(field) ?? 0;
    }
    if (fields.length < 4) {
      return null;
    }
    // idle + iowait 都算空闲，与主工程口径一致。
    final idle =
        (int.tryParse(fields[3]) ?? 0) +
        (fields.length > 4 ? int.tryParse(fields[4]) ?? 0 : 0);
    return (total: total, idle: idle);
  }
  return null;
}

Future<(int, int)?> _readMemory() async {
  try {
    final text = await File('/proc/meminfo')
        .readAsString()
        .timeout(const Duration(seconds: 3));
    int? total;
    int? available;
    for (final line in const LineSplitter().convert(text)) {
      if (line.startsWith('MemTotal:')) {
        total = _parseKilobytes(line);
      } else if (line.startsWith('MemAvailable:')) {
        available = _parseKilobytes(line);
      } else if (line.startsWith('MemFree:') && available == null) {
        available = _parseKilobytes(line);
      }
    }
    if (total == null || available == null) {
      return null;
    }
    return (total, available);
  } on FileSystemException {
    return null;
  }
}

int? _parseKilobytes(String line) {
  final value = int.tryParse(
    line.split(':').last.trim().split(RegExp(r'\s+')).first,
  );
  return value == null ? null : value * 1024;
}

Future<double?> _readUptime() async {
  try {
    final text = await File('/proc/uptime')
        .readAsString()
        .timeout(const Duration(seconds: 3));
    return double.tryParse(text.trim().split(RegExp(r'\s+')).first);
  } on FileSystemException {
    return null;
  }
}
