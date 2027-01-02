import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:lgroup_vision_core/lgroup_vision_core.dart';

import '../../../core/app_logger.dart';
import '../../../data/app_config.dart';
import '../../../models/llm_agent.dart';
import '../../../models/llm_config.dart';
import '../../../services/automation/script_validator.dart';
import '../../../services/llm/llm_service.dart';
import '../data/custom_vision_point_store.dart';
import '../domain/custom_vision_point.dart';
import 'custom_vision_point_executor.dart';
import 'vision_service.dart';

/// LLM 生成的自定义观测点草案。
class CustomVisionDraft {
  const CustomVisionDraft({required this.point, this.notes = ''});

  final CustomVisionPoint point;
  final String notes;
}

/// 自定义观测点服务：负责本地持久化、注册进千里眼、LLM 生成与试运行。
class CustomVisionPointService extends ChangeNotifier {
  CustomVisionPointService({
    this.llmCompleter,
    this.configLoader,
    this.scriptChecker,
    this.executorFactory,
  });

  static final CustomVisionPointService instance = CustomVisionPointService();

  final Future<String> Function(List<Map<String, String>> messages)?
  llmCompleter;
  final Future<LlmConfig?> Function()? configLoader;
  final Future<String?> Function(String script)? scriptChecker;
  final CustomVisionPointExecutor Function(
    CustomVisionPoint point,
    ObservationPoint observationPoint,
  )?
  executorFactory;

  VisionService? _vision;
  CustomVisionPointStore? _store;
  bool _allowExecution = true;
  bool _loaded = false;
  List<CustomVisionPoint> _points = const <CustomVisionPoint>[];

  List<CustomVisionPoint> get points => List.unmodifiable(_points);

  bool get isAttached => _store != null;

  bool get loaded => _loaded;

  Future<void> attach({
    required VisionService vision,
    required Directory dataDirectory,
    bool allowExecution = true,
  }) async {
    _vision = vision;
    _allowExecution = allowExecution;
    _store = CustomVisionPointStore(dataDirectory);
    if (_loaded && _points.isNotEmpty) {
      await _registerAll();
      return;
    }
    _points = await _store!.load();
    _loaded = true;
    await _registerAll();
    notifyListeners();
  }

  /// 测试或切换目录后可重置内存状态。
  Future<void> reload() async {
    final store = _store;
    if (store == null) {
      return;
    }
    _points = await store.load();
    await _registerAll();
    notifyListeners();
  }

  CustomVisionPoint? pointForObservationId(String pointId) {
    for (final point in _points) {
      if (point.observationPointId == pointId) {
        return point;
      }
    }
    return null;
  }

  CustomVisionPoint? pointById(String id) {
    for (final point in _points) {
      if (point.id == id) {
        return point;
      }
    }
    return null;
  }

  Future<void> savePoint(CustomVisionPoint point) async {
    final issues = point.validate();
    if (issues.isNotEmpty) {
      throw CustomVisionException('观测点不合法：${issues.join('；')}');
    }
    final next = <CustomVisionPoint>[
      for (final item in _points)
        if (item.id != point.id) item,
      point,
    ];
    await _store?.save(next);
    _points = next;
    final vision = _vision;
    if (vision != null) {
      vision.unregisterPoint(point.observationPointId);
      if (point.enabled && _allowExecution) {
        _register(point, vision);
        unawaited(vision.refreshPoint(point.observationPointId));
      }
    }
    notifyListeners();
  }

  Future<void> deletePoint(String id) async {
    final next = <CustomVisionPoint>[
      for (final item in _points)
        if (item.id != id) item,
    ];
    if (next.length == _points.length) {
      return;
    }
    await _store?.save(next);
    _points = next;
    _vision?.unregisterPoint('${CustomVisionPoint.idPrefix}$id');
    notifyListeners();
  }

  Future<void> setEnabled(CustomVisionPoint point, bool enabled) async {
    await savePoint(point.copyWith(enabled: enabled));
  }

  Future<ObservationSnapshot> preview(CustomVisionPoint point) async {
    final issues = point.validate();
    if (issues.isNotEmpty) {
      throw CustomVisionException('观测点不合法：${issues.join('；')}');
    }
    final error = await _checkScript(point.script);
    if (error != null) {
      throw CustomVisionException(error);
    }
    final executor = _executorFor(point);
    final observationPoint = point.toObservationPoint();
    try {
      await executor.start(observationPoint);
      return await executor.fetch(observationPoint);
    } finally {
      await executor.stop(observationPoint);
    }
  }

  /// 把自然语言需求交给大模型生成定义与采集脚本。
  Future<CustomVisionDraft> generate(String text, {String? existingId}) async {
    final input = text.trim();
    if (input.isEmpty) {
      throw const CustomVisionException('请先描述你想采集什么数据');
    }
    final content = await _complete(_messagesFor(input));
    final decoded = _decodeJsonObject(content);
    final point = _pointFromLlm(decoded, input: input, existingId: existingId);
    final issues = point.validate();
    if (issues.isNotEmpty) {
      throw CustomVisionException('模型生成的定义不合法：${issues.join('；')}');
    }
    final error = await _checkScript(point.script);
    if (error != null) {
      throw CustomVisionException(error);
    }
    return CustomVisionDraft(point: point);
  }

  Future<void> _registerAll() async {
    final vision = _vision;
    if (vision == null) {
      return;
    }
    for (final point in _points) {
      vision.unregisterPoint(point.observationPointId);
      if (point.enabled && _allowExecution) {
        _register(point, vision);
      }
    }
  }

  void _register(CustomVisionPoint point, VisionService vision) {
    final observationPoint = point.toObservationPoint();
    vision.registerPoint(observationPoint, _executorFor(point), alwaysOn: true);
  }

  CustomVisionPointExecutor _executorFor(CustomVisionPoint point) {
    final observationPoint = point.toObservationPoint();
    final factory = executorFactory;
    if (factory != null) {
      return factory(point, observationPoint);
    }
    return CustomVisionPointExecutor(point);
  }

  Future<String?> _checkScript(String script) async {
    final checker = scriptChecker;
    if (checker != null) {
      return checker(script);
    }
    final result = await validateAutomationScript(script);
    return result.isValid ? null : result.error;
  }

  List<Map<String, String>> _messagesFor(String input) {
    return <Map<String, String>>[
      <String, String>{'role': 'system', 'content': _systemPrompt},
      <String, String>{'role': 'user', 'content': input},
    ];
  }

  Future<String> _complete(List<Map<String, String>> messages) async {
    final completer = llmCompleter;
    if (completer != null) {
      return completer(messages);
    }
    final config = await _resolveConfig();
    if (config == null || !config.isConfigured) {
      throw const CustomVisionException('尚未配置大模型，请先在设置里填写 API 地址与模型名称后再生成观测点');
    }
    final service = LlmService();
    try {
      return await service.complete(
        config: config,
        messages: messages,
        maxTokens: 1800,
        temperature: 0.1,
        source: '自定义观测点',
        agent: LlmAgentId.chat,
      );
    } on LlmException catch (error) {
      throw CustomVisionException(error.message);
    } finally {
      service.close();
    }
  }

  Future<LlmConfig?> _resolveConfig() async {
    final loader = configLoader;
    if (loader != null) {
      return loader();
    }
    try {
      final configs = await AppConfig.instance.readLlmAgentConfigs();
      final chat = configs[LlmAgentId.chat];
      if (chat != null && chat.isConfigured) {
        return chat;
      }
      final review = configs[LlmAgentId.review];
      if (review != null && review.isConfigured) {
        return review;
      }
      for (final config in configs.values) {
        if (config != null && config.isConfigured) {
          return config;
        }
      }
    } catch (error) {
      AppLogger.instance.warn('Vision', '读取大模型配置失败', error: error);
    }
    return null;
  }

  Map<String, Object?> _decodeJsonObject(String content) {
    var text = content.trim();
    final fence = RegExp(r'^```(?:json)?\s*([\s\S]*?)\s*```$');
    final fenced = fence.firstMatch(text);
    if (fenced != null) {
      text = fenced.group(1)!.trim();
    }
    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start < 0 || end <= start) {
      throw const CustomVisionException('模型没有返回合法的 JSON 定义');
    }
    try {
      final decoded = jsonDecode(text.substring(start, end + 1));
      if (decoded is Map) {
        return <String, Object?>{
          for (final entry in decoded.entries) '${entry.key}': entry.value,
        };
      }
    } catch (error) {
      throw CustomVisionException('模型返回的 JSON 无法解析：$error');
    }
    throw const CustomVisionException('模型没有返回合法的 JSON 定义');
  }

  CustomVisionPoint _pointFromLlm(
    Map<String, Object?> raw, {
    required String input,
    String? existingId,
  }) {
    final title = _string(raw['title'], fallback: '自定义观测点');
    final description = _string(raw['description']);
    final metrics = _metricsFrom(raw['metrics']);
    if (metrics.isEmpty) {
      throw const CustomVisionException('模型生成的定义里没有指标');
    }
    final script = _string(raw['script']).trim();
    if (script.isEmpty) {
      throw const CustomVisionException('模型生成的定义里没有采集脚本');
    }
    final hosts = _normalizeHosts(raw['allowedHosts'], script);
    if (hosts.isEmpty) {
      throw const CustomVisionException('模型生成的定义里没有可访问的主机');
    }
    final seconds = raw['scheduleSeconds'];
    final intervalSeconds = seconds is num
        ? seconds.toInt().clamp(30, 86400)
        : 300;
    final timeoutSeconds = raw['timeoutSeconds'];
    final timeout = timeoutSeconds is num
        ? Duration(seconds: timeoutSeconds.toInt().clamp(5, 120))
        : const Duration(seconds: 30);
    final id = _uniqueId(
      existingId ?? _slug(_string(raw['id'], fallback: title)),
    );
    return CustomVisionPoint(
      id: id,
      title: title.length > 40 ? title.substring(0, 40) : title,
      description: description,
      prompt: input,
      script: script,
      metrics: metrics,
      schedule: RecurrenceSchedule.interval(Duration(seconds: intervalSeconds)),
      allowedHosts: hosts,
      timeout: timeout,
      stalenessTtl: Duration(seconds: (intervalSeconds * 3).clamp(60, 86400)),
    );
  }

  List<MetricDescriptor> _metricsFrom(Object? raw) {
    if (raw is! List) {
      return const <MetricDescriptor>[];
    }
    final result = <MetricDescriptor>[];
    final seen = <String>{};
    for (final item in raw) {
      if (item is! Map) {
        continue;
      }
      final map = <String, Object?>{
        for (final entry in item.entries) '${entry.key}': entry.value,
      };
      final id = _metricId(_string(map['id']));
      if (id.isEmpty || !seen.add(id)) {
        continue;
      }
      final label = _string(map['label'], fallback: id);
      final kind = MetricKind.fromWire(
        _string(map['kind'], fallback: 'number'),
      );
      final role = MetricRole.fromWire(_string(map['role'], fallback: 'gauge'));
      final polarity = MetricPolarity.fromWire(
        _string(map['polarity'], fallback: 'neutral'),
      );
      final bands = <MetricBand>[];
      if (map['bands'] is List) {
        for (final band in map['bands'] as List) {
          if (band is! Map) {
            continue;
          }
          final at = band['at'];
          final severity = Severity.fromWire(band['severity']);
          if (at is num) {
            bands.add(MetricBand(at: at, severity: severity));
          } else if (band['value'] is String) {
            bands.add(
              MetricBand(value: band['value'] as String, severity: severity),
            );
          }
        }
      }
      final valueLabels = <String, String>{};
      if (map['valueLabels'] is Map) {
        for (final entry in (map['valueLabels'] as Map).entries) {
          valueLabels['${entry.key}'] = '${entry.value}';
        }
      }
      final min = map['min'];
      final max = map['max'];
      final unit = _string(map['unit']);
      result.add(
        MetricDescriptor(
          id: id,
          label: label.length > 40 ? label.substring(0, 40) : label,
          kind: kind,
          role: role,
          unit: unit.length > 12 ? unit.substring(0, 12) : unit,
          min: min is num ? min : null,
          max: max is num ? max : null,
          polarity: polarity,
          bands: bands,
          valueLabels: valueLabels,
        ),
      );
      if (result.length >= 12) {
        break;
      }
    }
    return result;
  }

  List<String> _normalizeHosts(Object? raw, String script) {
    final hosts = <String>{};
    void add(String value) {
      var host = value.trim().toLowerCase();
      if (host.isEmpty) {
        return;
      }
      final uri = Uri.tryParse(host);
      if (uri != null && uri.host.isNotEmpty) {
        host = uri.host;
      }
      host = host.replaceFirst(RegExp(r'^https?://'), '');
      host = host.split('/').first.split(':').first;
      if (host.isEmpty || host.contains(' ')) {
        return;
      }
      if (host == 'localhost' || host.endsWith('.localhost')) {
        return;
      }
      hosts.add(host);
    }

    if (raw is List) {
      for (final item in raw) {
        if (item is String) {
          add(item);
        } else if (item is Map && item['host'] is String) {
          add(item['host'] as String);
        }
      }
    }
    final urlPattern = RegExp(r'''https?://[^\s'"`)]+''');
    for (final match in urlPattern.allMatches(script)) {
      add(match.group(0)!);
    }
    return hosts.toList(growable: false);
  }

  String _uniqueId(String base) {
    var candidate = base;
    var suffix = 2;
    while (pointById(candidate) != null) {
      candidate = '${base}_$suffix';
      suffix += 1;
    }
    return candidate;
  }

  static String _slug(String source) {
    final normalized = source
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    if (normalized.length >= 2 && RegExp(r'^[a-z]').hasMatch(normalized)) {
      return normalized.length > 32 ? normalized.substring(0, 32) : normalized;
    }
    return 'point_${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
  }

  static String _metricId(String value) {
    final cleaned = value
        .trim()
        .replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    if (cleaned.isEmpty) {
      return '';
    }
    if (RegExp(r'^[0-9]').hasMatch(cleaned)) {
      return 'm_$cleaned';
    }
    return cleaned.length > 64 ? cleaned.substring(0, 64) : cleaned;
  }

  static String _string(Object? value, {String fallback = ''}) {
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.isNotEmpty) {
        return trimmed;
      }
    }
    return fallback;
  }

  static const String _systemPrompt = '''
你是 LGroup「千里眼」的自定义观测点生成器。用户会用自然语言描述想自动采集的数据。
请只返回一个 JSON 对象，不要输出解释、Markdown 或代码围栏。JSON 结构：
{
  "id": "小写字母开头的英文下划线标识，2~32位",
  "title": "中文短标题，不超过 40 字",
  "description": "一句话说明采集内容",
  "scheduleSeconds": 300,
  "timeoutSeconds": 30,
  "allowedHosts": ["只填 URL 的主机名，如 api.example.com"],
  "metrics": [
    {
      "id": "camelCase指标id",
      "label": "中文指标名",
      "kind": "number 或 bool 或 text",
      "role": "gauge 或 display",
      "unit": "单位，可留空",
      "polarity": "higherIsWorse 或 lowerIsWorse 或 neutral",
      "bands": [{"at": 80, "severity": "warning"}],
      "valueLabels": {}
    }
  ],
  "script": "JavaScript 脚本体"
}

脚本约束（放在 script 字符串里，不要自己包成函数，直接写语句并用 return 返回结果）：
- 可用 `await app.http.get(url, { headers: {...} })`，返回 `{ status, headers, body }`；
- 可用 `console.log(...)`；不能使用 fetch、定时器、文件或 DOM；
- 只允许访问 allowedHosts 里的主机，必须是 http/https 公网地址；
- 脚本最后必须 `return { metrics: { <指标id>: <number|bool|string> } }`；
- 解析响应可用 `JSON.parse(res.body)`，不要硬编码无法获取的凭据或密钥；
- 若页面是纯静态 HTML 且没有接口，尽量用正则提取明确字段；需要登录或无法稳定抓取时，仍然给出最接近的脚本。
- scheduleSeconds 最短 30，超时 5~60 秒。
''';
}
