import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import 'workday_calendar_service.dart';
import 'workday_capability_service.dart';

const String kCalendarDatasetFetchActionId = 'calendar.dataset.fetch';
const String kCalendarWorkdayActionId = 'calendar.workday';

/// `calendar.dataset.fetch`：返回宿主已验签的日历数据集。
///
/// 网络抓取、数据包验签、schema/checksum 校验与原子落盘都在宿主完成；
/// 区域插件只消费这份可信数据，再按自己的业务规则生成观测点/能力快照。
final class CalendarDatasetFetchHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  CalendarDatasetFetchHandler({WorkdayCalendarService? service})
    : _service = service ?? WorkdayCalendarService.instance;

  final WorkdayCalendarService _service;

  @override
  String get id => kCalendarDatasetFetchActionId;

  @override
  Duration get timeout => const Duration(seconds: 60);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final rawDatasetId = params['datasetId'];
    final datasetId = rawDatasetId is String ? rawDatasetId.trim() : '';
    const supported = <String>{'cn-workday', WorkdayCalendarService.sourceId};
    if (!supported.contains(datasetId)) {
      return const PluginActionResult.failure(
        '暂不支持该日历数据集',
        code: 'dataset_unknown',
      );
    }
    final refresh = params['refresh'] == true;
    try {
      if (refresh && _service.canSync) {
        await _service.sync(force: true);
      }
      await _service.reload();
      return PluginActionResult(
        state: <String, Object?>{
          'source': 'dataset',
          'datasetId': datasetId,
          'dataset': _service.data.toJson(),
        },
      );
    } catch (error) {
      return PluginActionResult.failure(
        '读取日历数据集失败：$error',
        code: 'dataset_unavailable',
      );
    }
  }
}

/// `calendar.workday`：工作日能力路由与快照/区间查询。
final class CalendarWorkdayActionHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  CalendarWorkdayActionHandler({WorkdayCapabilityService? service})
    : _service = service ?? WorkdayCapabilityService.instance;

  final WorkdayCapabilityService _service;

  @override
  String get id => kCalendarWorkdayActionId;

  @override
  Duration get timeout => const Duration(seconds: 30);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final rawOp = params['op'];
    final op = rawOp is String ? rawOp.trim() : '';
    switch (op) {
      case 'describe':
        final calendars = await _service.describeAll();
        return PluginActionResult(
          state: <String, Object?>{'calendars': calendars},
        );
      case 'snapshot':
        final calendarId = _calendarId(params);
        if (calendarId == null) {
          return const PluginActionResult.failure(
            '缺少 calendarId',
            code: 'invalid_params',
          );
        }
        final payload = await _service.snapshotPayload(
          calendarId,
          refresh: params['refresh'] == true,
        );
        if (payload == null) {
          return PluginActionResult.failure(
            '工作日能力「$calendarId」尚不可用',
            code: 'capability_unavailable',
          );
        }
        return PluginActionResult(state: payload);
      case 'classify':
        final calendarId = _calendarId(params);
        final from = params['from'];
        final to = params['to'];
        if (calendarId == null ||
            from is! String ||
            to is! String ||
            !_isDateKey(from) ||
            !_isDateKey(to)) {
          return const PluginActionResult.failure(
            '需要 calendarId、from、to（yyyy-MM-dd）',
            code: 'invalid_params',
          );
        }
        if (from.compareTo(to) > 0) {
          return const PluginActionResult.failure(
            'from 不能晚于 to',
            code: 'invalid_params',
          );
        }
        final days = await _service.classifyRange(
          calendarId: calendarId,
          from: from,
          to: to,
          refresh: params['refresh'] == true,
        );
        if (days == null) {
          return PluginActionResult.failure(
            '工作日能力「$calendarId」尚不可用',
            code: 'capability_unavailable',
          );
        }
        return PluginActionResult(
          state: <String, Object?>{
            'calendarId': calendarId,
            'from': from,
            'to': to,
            'days': days,
          },
        );
      default:
        return const PluginActionResult.failure(
          'op 只支持 describe / snapshot / classify',
          code: 'invalid_params',
        );
    }
  }

  static String? _calendarId(Map<String, Object?> params) {
    final raw = params['calendarId'];
    if (raw is! String) {
      return null;
    }
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static bool _isDateKey(String value) =>
      RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value);
}
