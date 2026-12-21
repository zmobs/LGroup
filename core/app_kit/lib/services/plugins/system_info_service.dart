import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/app_logger.dart';
import '../../data/app_config.dart';

class SystemInfoSample {
  const SystemInfoSample({
    required this.cpuPercent,
    required this.gpuPercent,
    required this.memoryUsedBytes,
    required this.memoryTotalBytes,
    required this.gpuDedicatedBytes,
    required this.gpuSharedBytes,
  });

  final double cpuPercent;
  final double gpuPercent;
  final int memoryUsedBytes;
  final int memoryTotalBytes;
  final int gpuDedicatedBytes;
  final int gpuSharedBytes;

  bool get cpuAvailable => cpuPercent >= 0;
  bool get gpuAvailable => gpuPercent >= 0;
  bool get memoryAvailable => memoryTotalBytes > 0;

  double get memoryPercent {
    if (!memoryAvailable) {
      return -1;
    }
    final value = memoryUsedBytes * 100 / memoryTotalBytes;
    if (value < 0) {
      return 0;
    }
    return value > 100 ? 100 : value;
  }

  bool isSameAs(SystemInfoSample other) =>
      cpuPercent == other.cpuPercent &&
      gpuPercent == other.gpuPercent &&
      memoryUsedBytes == other.memoryUsedBytes &&
      memoryTotalBytes == other.memoryTotalBytes &&
      gpuDedicatedBytes == other.gpuDedicatedBytes &&
      gpuSharedBytes == other.gpuSharedBytes;
}

class SystemInfoService extends ChangeNotifier {
  SystemInfoService({AppConfig? config})
    : _config = config ?? AppConfig.instance;

  static final SystemInfoService instance = SystemInfoService();

  static const String pluginId = 'system_info';
  static const int defaultIntervalSeconds = 5;
  static const int minIntervalSeconds = 1;
  static const int maxIntervalSeconds = 60;

  static const String _tag = 'SysInfo';
  static const String _intervalPlaceholder = '__INTERVAL_MS__';

  final AppConfig _config;

  SystemInfoSample? _sample;
  Process? _process;
  StreamSubscription<String>? _stdout;
  StreamSubscription<String>? _stderr;
  bool _starting = false;
  bool _disposed = false;
  bool _loaded = false;
  Future<void>? _loadFuture;
  int _intervalSeconds = defaultIntervalSeconds;
  int _generation = 0;

  SystemInfoSample? get sample => _sample;
  int get intervalSeconds => _intervalSeconds;
  bool get isRunning => _process != null;
  bool get loaded => _loaded;

  static const SystemInfoSample _unavailable = SystemInfoSample(
    cpuPercent: -1,
    gpuPercent: -1,
    memoryUsedBytes: -1,
    memoryTotalBytes: -1,
    gpuDedicatedBytes: -1,
    gpuSharedBytes: -1,
  );

  static const String _script = r'''
$ErrorActionPreference = 'SilentlyContinue'
function Get-CpuReading {
  $cpu = -1.0
  $samples = @(Get-Counter -Counter '\Processor(_Total)\% Processor Time' -ErrorAction SilentlyContinue | ForEach-Object { $_.CounterSamples })
  if ($samples.Count -gt 0) {
    $cpu = [double]$samples[0].CookedValue
  } else {
    $loads = @(Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue)
    if ($loads.Count -gt 0) {
      $cpu = [double](($loads | Measure-Object -Property LoadPercentage -Average).Average)
    }
  }
  if ($cpu -lt 0) { $cpu = 0.0 }
  if ($cpu -gt 100) { $cpu = 100.0 }
  return $cpu
}
function Get-GpuReading {
  $util = -1.0
  $ded = -1L
  $shr = -1L
  $samples = @(Get-Counter -Counter '\GPU Engine(*)\Utilization Percentage','\GPU Adapter Memory(*)\Dedicated Usage','\GPU Adapter Memory(*)\Shared Usage' -ErrorAction SilentlyContinue | ForEach-Object { $_.CounterSamples })
  if ($samples.Count -gt 0) {
    $byType = @{}
    $dedSum = 0L
    $shrSum = 0L
    $hasDed = $false
    $hasShr = $false
    foreach ($s in $samples) {
      $path = [string]$s.Path
      if ($path -like '*\utilization percentage') {
        $type = 'other'
        if ([string]$s.InstanceName -match 'engtype_([^_]+)') { $type = $Matches[1] }
        if (-not $byType.ContainsKey($type)) { $byType[$type] = 0.0 }
        $byType[$type] += [double]$s.CookedValue
      } elseif ($path -like '*\dedicated usage') {
        $dedSum += [int64]$s.CookedValue
        $hasDed = $true
      } elseif ($path -like '*\shared usage') {
        $shrSum += [int64]$s.CookedValue
        $hasShr = $true
      }
    }
    if ($byType.Count -gt 0) {
      $util = [math]::Min(100.0, [math]::Max(0.0, ($byType.Values | Measure-Object -Maximum).Maximum))
    }
    if ($hasDed) { $ded = $dedSum }
    if ($hasShr) { $shr = $shrSum }
  } else {
    $engines = @(Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -ErrorAction SilentlyContinue)
    if ($engines.Count -gt 0) {
      $byType = @{}
      foreach ($e in $engines) {
        $type = 'other'
        if ([string]$e.Name -match 'engtype_([^_]+)') { $type = $Matches[1] }
        if (-not $byType.ContainsKey($type)) { $byType[$type] = 0.0 }
        $byType[$type] += [double]$e.UtilizationPercentage
      }
      if ($byType.Count -gt 0) {
        $util = [math]::Min(100.0, [math]::Max(0.0, ($byType.Values | Measure-Object -Maximum).Maximum))
      }
    }
    $mems = @(Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUAdapterMemory -ErrorAction SilentlyContinue)
    if ($mems.Count -gt 0) {
      $ded = [int64](($mems | Measure-Object -Property DedicatedUsage -Sum).Sum)
      $shr = [int64](($mems | Measure-Object -Property SharedUsage -Sum).Sum)
    }
  }
  '{0}|{1}|{2}' -f ([math]::Round($util, 1)), $ded, $shr
}
$null = Get-Counter -Counter '\Processor(_Total)\% Processor Time' -ErrorAction SilentlyContinue
while ($true) {
  $cpu = Get-CpuReading
  $gpuParts = (Get-GpuReading).Split('|')
  $os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
  $total = -1L
  $used = -1L
  if ($null -ne $os) {
    $total = [int64]$os.TotalVisibleMemorySize * 1024L
    $free = [int64]$os.FreePhysicalMemory * 1024L
    $used = $total - $free
  }
  '{0}|{1}|{2}|{3}|{4}|{5}' -f ([math]::Round($cpu, 1)), $gpuParts[0], $used, $total, $gpuParts[1], $gpuParts[2]
  Start-Sleep -Milliseconds __INTERVAL_MS__
}
''';

  Future<void> load() {
    if (_loaded) {
      return Future.value();
    }
    return _loadFuture ??= _load().whenComplete(() {
      _loadFuture = null;
    });
  }

  Future<void> _load() async {
    final values = await _config.readPluginConfig(pluginId);
    _intervalSeconds = normalizeInterval(values['intervalSeconds']);
    _loaded = true;
    notifyListeners();
  }

  static int normalizeInterval(Object? value) {
    if (value is! num || value.isNaN || value.isInfinite) {
      return defaultIntervalSeconds;
    }
    final rounded = value.round();
    if (rounded < minIntervalSeconds) {
      return minIntervalSeconds;
    }
    if (rounded > maxIntervalSeconds) {
      return maxIntervalSeconds;
    }
    return rounded;
  }

  static SystemInfoSample? parseLine(String line) {
    final parts = line.trim().split('|');
    if (parts.length != 6) {
      return null;
    }
    final cpu = _parsePercent(parts[0]);
    final gpu = _parsePercent(parts[1]);
    if (cpu == null || gpu == null) {
      return null;
    }
    return SystemInfoSample(
      cpuPercent: cpu,
      gpuPercent: gpu,
      memoryUsedBytes: int.tryParse(parts[2]) ?? -1,
      memoryTotalBytes: int.tryParse(parts[3]) ?? -1,
      gpuDedicatedBytes: int.tryParse(parts[4]) ?? -1,
      gpuSharedBytes: int.tryParse(parts[5]) ?? -1,
    );
  }

  static double? _parsePercent(String raw) {
    final value = double.tryParse(raw);
    if (value == null || value.isNaN || value.isInfinite) {
      return null;
    }
    if (value < 0) {
      return -1;
    }
    return value > 100 ? 100 : value;
  }

  Future<void> saveInterval(int seconds) async {
    final next = normalizeInterval(seconds);
    await _config.writePluginConfig(pluginId, <String, dynamic>{
      if (next != defaultIntervalSeconds) 'intervalSeconds': next,
    });
    _intervalSeconds = next;
    _loaded = true;
    notifyListeners();
    if (isRunning) {
      await restart();
    }
  }

  Future<void> start() async {
    if (_starting || _process != null || _disposed) {
      return;
    }
    _starting = true;
    final generation = ++_generation;
    try {
      await load();
      if (_disposed || generation != _generation || _process != null) {
        return;
      }
      if (!Platform.isWindows) {
        _setSample(_unavailable);
        return;
      }
      final script = _script.replaceFirst(
        _intervalPlaceholder,
        '${_intervalSeconds * 1000}',
      );
      final process = await Process.start('powershell.exe', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        script,
      ], runInShell: false);
      if (_disposed || generation != _generation) {
        process.kill();
        return;
      }
      _process = process;
      _stdout = process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(_handleLine, onError: _handleStreamError);
      _stderr = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(_handleStderr, onError: _handleStreamError);
      unawaited(process.exitCode.then((code) => _handleExit(process, code)));
      AppLogger.instance.debug(_tag, '系统信息监控已启动，间隔 ${_intervalSeconds}s');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        _tag,
        '启动系统信息监控失败',
        error: error,
        stackTrace: stackTrace,
      );
      _setSample(_unavailable);
    } finally {
      _starting = false;
    }
  }

  Future<void> restart() async {
    stop();
    await start();
  }

  void stop() {
    _generation++;
    _starting = false;
    final process = _process;
    _process = null;
    process?.kill();
    _stdout?.cancel();
    _stderr?.cancel();
    _stdout = null;
    _stderr = null;
    _setSample(null);
  }

  void _handleLine(String line) {
    final sample = parseLine(line);
    if (sample != null) {
      _setSample(sample);
    }
  }

  void _handleStderr(String text) {
    final trimmed = text.trim();
    if (trimmed.isNotEmpty) {
      AppLogger.instance.debug(_tag, trimmed);
    }
  }

  void _handleStreamError(Object error) {
    AppLogger.instance.warn(_tag, '系统信息输出流异常', error: error);
  }

  void _handleExit(Process process, int code) {
    if (!identical(_process, process)) {
      return;
    }
    AppLogger.instance.debug(_tag, '系统信息监控进程退出，code=$code');
    _process = null;
    _stdout?.cancel();
    _stderr?.cancel();
    _stdout = null;
    _stderr = null;
  }

  void _setSample(SystemInfoSample? sample) {
    final current = _sample;
    if (identical(current, sample) ||
        (current != null && sample != null && current.isSameAs(sample))) {
      return;
    }
    _sample = sample;
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    super.dispose();
  }
}
