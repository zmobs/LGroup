import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:lgroup_vision_core/lgroup_vision_core.dart';

import '../../../services/automation/automation_engine.dart';
import '../../../services/automation/task_api.dart';
import '../../../services/automation/url_policy.dart';
import '../domain/custom_vision_point.dart';

/// 自定义观测点采集失败时抛出，带上可展示的原因。
class CustomVisionException implements Exception {
  const CustomVisionException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 自定义观测点执行器：用受限 QuickJS 运行用户脚本。
///
/// 脚本可用的宿主能力只有 `app.http.get`（受 [CustomVisionPoint.allowedHosts]
/// 白名单与内网地址策略约束）与 `console.log`；脚本需返回
/// `{ metrics: { <指标 id>: 数值/文本 } }`。
class CustomVisionPointExecutor implements ObservationExecutor {
  CustomVisionPointExecutor(
    this.point, {
    this.engineFactory,
    this.httpClient,
    this.resolver,
  });

  final CustomVisionPoint point;
  final AutomationEngine Function(TaskApiHost api)? engineFactory;
  final http.Client? httpClient;
  final Future<List<InternetAddress>> Function(String host)? resolver;

  @override
  Future<void> start(ObservationPoint point) async {}

  @override
  Future<void> stop(ObservationPoint point) async {}

  @override
  Future<ObservationSnapshot> fetch(ObservationPoint observationPoint) async {
    final api = TaskApiHost(
      permissions: const TaskPermissions(
        capabilities: <TaskCapability>{TaskCapability.http},
      ),
      urlPolicy: UrlPolicy(allowedHosts: point.allowedHosts.toSet()),
      client: httpClient,
      resolver: resolver,
      requestTimeout: point.timeout,
    );
    final engine =
        engineFactory?.call(api) ?? QuickJsAutomationEngine(api: api);
    try {
      final result = await engine.run(point.script, timeout: point.timeout);
      if (result.isError) {
        throw CustomVisionException(
          result.text.trim().isEmpty ? '采集脚本执行失败' : result.text.trim(),
        );
      }
      final raw = _decodeResult(result.value, result.text);
      final samples = _samplesFrom(raw);
      if (samples.isEmpty) {
        throw const CustomVisionException('采集结果里没有可识别的指标值');
      }
      return ObservationSnapshot(
        pointId: observationPoint.id,
        observedAt: DateTime.now(),
        metrics: Map<String, MetricSample>.unmodifiable(samples),
        freshness: Freshness.fresh,
      );
    } finally {
      engine.dispose();
      api.dispose();
    }
  }

  Map<String, Object?> _decodeResult(Object? value, String text) {
    Object? decoded = value;
    if (decoded is String) {
      try {
        decoded = jsonDecode(decoded);
      } catch (_) {
        decoded = null;
      }
    }
    if (decoded is Map) {
      return <String, Object?>{
        for (final entry in decoded.entries) '${entry.key}': entry.value,
      };
    }
    final trimmed = text.trim();
    if (trimmed.startsWith('{')) {
      try {
        final fallback = jsonDecode(trimmed);
        if (fallback is Map) {
          return <String, Object?>{
            for (final entry in fallback.entries) '${entry.key}': entry.value,
          };
        }
      } catch (_) {}
    }
    throw const CustomVisionException('采集脚本需返回对象，例如 { metrics: { value: 1 } }');
  }

  Map<String, MetricSample> _samplesFrom(Map<String, Object?> raw) {
    final metricsRaw = raw['metrics'];
    final samples = <String, MetricSample>{};
    void read(String metricId, Object? value) {
      final sample = _sampleFor(metricId, value);
      if (sample != null) {
        samples[metricId] = sample;
      }
    }

    if (metricsRaw is Map) {
      for (final entry in metricsRaw.entries) {
        read('${entry.key}', entry.value);
      }
    } else if (metricsRaw is List) {
      for (final item in metricsRaw) {
        if (item is! Map) {
          continue;
        }
        final id = item['id'];
        if (id is String && id.isNotEmpty) {
          read(id, item['value']);
        }
      }
    }
    if (samples.isEmpty) {
      for (final metric in point.metrics) {
        if (raw.containsKey(metric.id)) {
          read(metric.id, raw[metric.id]);
        }
      }
    }
    return samples;
  }

  MetricSample? _sampleFor(String metricId, Object? value) {
    if (value == null) {
      return null;
    }
    if (value is num) {
      return MetricSample(number: value);
    }
    if (value is bool) {
      return MetricSample(boolean: value);
    }
    if (value is String) {
      MetricDescriptor? descriptor;
      for (final metric in point.metrics) {
        if (metric.id == metricId) {
          descriptor = metric;
          break;
        }
      }
      return descriptor?.kind == MetricKind.enumeration
          ? MetricSample(enumValue: value)
          : MetricSample(text: value);
    }
    return null;
  }
}
