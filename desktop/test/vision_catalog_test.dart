import 'dart:io';

import 'package:do_builder/composition/dashboard_catalog.dart';
import 'package:do_builder/composition/vision_catalog.dart';
import 'package:dobuilder_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_panel.dart';
import 'package:dobuilder_vision_core/dobuilder_vision_core.dart'
    show MetricSample;
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';

/// 复现历史白屏：插件把同一个数据源拆成多块面板（OpenCode 额度四张卡片），
/// 观测点按面板注册会在第二块面板上抛「观测点 id 重复」，打断 runApp 之前的启动。
void main() {
  tearDown(() => DashboardService.registerCatalog(panels: const []));

  test('多个面板共用同一数据源时只注册一个观测点，指标取并集', () async {
    final panels = <DashboardPanel>[
      _panel('opencode_quota.rolling', const <String>[
        'opencode_quota.rolling.usedPercent',
      ], priority: 20),
      _panel('opencode_quota.weekly', const <String>[
        'opencode_quota.weekly.usedPercent',
      ], priority: 21),
      _panel('opencode_quota.monthly', const <String>[
        'opencode_quota.monthly.usedPercent',
      ], priority: 22),
      _panel('opencode_quota', const <String>[
        'opencode_quota.rolling.usedPercent',
        'opencode_quota.weekly.usedPercent',
        'opencode_quota.monthly.usedPercent',
      ], priority: 23),
    ];
    DashboardService.registerCatalog(
      panels: panels,
      dataSources: DashboardCatalog.dataSources,
    );
    await DashboardService.instance.applyCatalog(
      panels: panels,
      dataSources: DashboardCatalog.dataSources,
    );

    final vision = buildVisionService(
      dataDirectory: Directory.systemTemp,
      allowExecution: true,
    );

    expect(vision.points.map((point) => point.id), ['opencode_quota']);
    final point = vision.pointFor('opencode_quota')!;
    expect(point.metrics.map((metric) => metric.id), <String>[
      'rolling.usedPercent',
      'weekly.usedPercent',
      'monthly.usedPercent',
    ]);
    // 局部指标 id 必须与执行器剥掉数据源前缀后的 key 一致，否则描述符失配。
    expect(point.globalMetricIds, <String>[
      'opencode_quota.rolling.usedPercent',
      'opencode_quota.weekly.usedPercent',
      'opencode_quota.monthly.usedPercent',
    ]);
    expect(point.primaryMetricId, 'rolling.usedPercent');
    // 描述符要带上原来数据源给的展示名与单位，卡片上不能露出裸指标 id。
    expect(point.metrics.map((metric) => metric.label), <String>[
      '5 小时额度',
      '本周额度',
      '本月额度',
    ]);
    expect(point.metrics.map((metric) => metric.unit), <String>['%', '%', '%']);
    expect(
      point
          .metric('monthly.usedPercent')!
          .ratioOf(const MetricSample.ofNumber(50)),
      0.5,
    );
  });
}

DashboardPanel _panel(
  String id,
  List<String> metricIds, {
  required int priority,
}) {
  return DashboardPanel(
    id: id,
    title: id,
    description: id,
    icon: Icons.dashboard_outlined,
    group: 'OpenCode 额度',
    ownerId: 'com.dobuilder.opencode',
    priority: priority,
    display: DashboardDisplayKind.progress,
    metricIds: metricIds,
    dataSourceId: 'opencode_quota',
  );
}
