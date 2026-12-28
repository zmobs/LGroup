import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';

import 'workday_package_client.dart';

/// 法定工作日本机采集：直接从开源整理的 `holiday-cn` 年度文件抓取并合并。
///
/// 采集由本机（桌面主终端）完成，服务端不再充当采集器；分发接口只作为
/// 抓取失败或离线时的兜底镜像。镜像顺序与插件侧一致，单个镜像失败自动换下一个。
class WorkdayLocalCollector {
  WorkdayLocalCollector({
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 20),
    DateTime Function()? clock,
    List<String>? mirrors,
  }) : _http = httpClient ?? http.Client(),
       _ownsHttp = httpClient == null,
       _clock = clock ?? DateTime.now,
       mirrors = mirrors ?? defaultMirrors;

  static const List<String> defaultMirrors = <String>[
    'https://cdn.jsdelivr.net/gh/NateScarlet/holiday-cn@master',
    'https://gcore.jsdelivr.net/gh/NateScarlet/holiday-cn@master',
    'https://fastly.jsdelivr.net/gh/NateScarlet/holiday-cn@master',
    'https://ghproxy.net/https://raw.githubusercontent.com/NateScarlet/holiday-cn/master',
  ];

  final Duration timeout;
  final List<String> mirrors;

  final http.Client _http;
  final bool _ownsHttp;
  final DateTime Function() _clock;

  static const int maxPayloadBytes = 2 * 1024 * 1024;
  static final RegExp _datePattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  /// 抓取当年与次年的安排并合并成 `cn-workday` 数据包。
  Future<WorkdayFetchResult> collect() async {
    final now = _clock();
    final year = now.toUtc().add(beijingOffset).year;
    final holidays = <String>{};
    final workdays = <String>{};
    var minYear = 10000;
    var maxYear = -1;
    var anyParsed = false;
    String? lastError;

    for (final target in <int>[year, year + 1]) {
      final parsed = await _fetchYear(target);
      if (parsed == null) {
        lastError ??= '未获取到 $target 年安排';
        continue;
      }
      anyParsed = true;
      for (final date in parsed.holidays) {
        holidays.add(date);
        final parsedYear = int.tryParse(date.substring(0, 4)) ?? target;
        if (parsedYear < minYear) minYear = parsedYear;
        if (parsedYear > maxYear) maxYear = parsedYear;
      }
      for (final date in parsed.workdays) {
        workdays.add(date);
        final parsedYear = int.tryParse(date.substring(0, 4)) ?? target;
        if (parsedYear < minYear) minYear = parsedYear;
        if (parsedYear > maxYear) maxYear = parsedYear;
      }
    }

    if (!anyParsed || maxYear < 0) {
      return WorkdayFetchResult(
        status: WorkdayPackageStatus.unavailable,
        message: lastError ?? '本机采集法定工作日数据失败',
      );
    }

    final data = HolidayDataSet(
      id: 'cn-workday',
      version: '$minYear-$maxYear',
      coverageStart: '$minYear-01-01',
      coverageEnd: '$maxYear-12-31',
      holidays: holidays,
      workdays: workdays,
    );
    final today = beijingDateKey(now);
    if (data.coverageEnd.compareTo(today) < 0) {
      return WorkdayFetchResult(
        status: WorkdayPackageStatus.unavailable,
        message: '采集到的工作日数据覆盖期已过期（截至 ${data.coverageEnd}）',
      );
    }
    return WorkdayFetchResult(
      status: WorkdayPackageStatus.updated,
      package: WorkdayPackage(
        data: data,
        checksum: workdayPayloadChecksum(data.toJson()),
      ),
    );
  }

  Future<_HolidayYear?> _fetchYear(int year) async {
    for (final mirror in mirrors) {
      final uri = Uri.parse(
        mirror.endsWith('/')
            ? '${mirror.substring(0, mirror.length - 1)}/$year.json'
            : '$mirror/$year.json',
      );
      try {
        final response = await _http
            .get(
              uri,
              headers: const <String, String>{'accept': 'application/json'},
            )
            .timeout(timeout);
        if (response.statusCode != HttpStatus.ok) {
          continue;
        }
        if (response.bodyBytes.length > maxPayloadBytes) {
          continue;
        }
        final parsed = _parseHolidayCnYear(response.body);
        if (parsed != null) {
          return parsed;
        }
      } on Object {
        // 单个镜像超时/证书/断网只换下一个来源。
      }
    }
    return null;
  }

  void dispose() {
    if (_ownsHttp) {
      _http.close();
    }
  }
}

class _HolidayYear {
  const _HolidayYear({required this.holidays, required this.workdays});

  final List<String> holidays;
  final List<String> workdays;
}

/// 解析 `holiday-cn` 年度文件：`{ year, days: [{ date, isOffDay }] }`。
_HolidayYear? _parseHolidayCnYear(String body) {
  Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) {
    return null;
  }
  final days = decoded['days'];
  if (days is! List) {
    return null;
  }
  final holidays = <String>{};
  final workdays = <String>{};
  for (final item in days) {
    if (item is! Map) {
      continue;
    }
    final date = item['date'];
    if (date is! String ||
        !WorkdayLocalCollector._datePattern.hasMatch(date.trim())) {
      continue;
    }
    final key = date.trim();
    if (item['isOffDay'] == true) {
      holidays.add(key);
    } else if (item['isOffDay'] == false) {
      workdays.add(key);
    }
  }
  if (holidays.isEmpty && workdays.isEmpty) {
    return null;
  }
  return _HolidayYear(
    holidays: holidays.toList()..sort(),
    workdays: workdays.toList()..sort(),
  );
}
