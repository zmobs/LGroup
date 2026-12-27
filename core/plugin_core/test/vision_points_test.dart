import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

void main() {
  group('vision.points manifest 解析', () {
    PluginDeserializeResult<PluginManifest> parse(Map<String, Object?> map) {
      return parsePluginManifest(map);
    }

    Map<String, Object?> baseManifest(Map<String, Object?> extra) {
      return <String, Object?>{
        'schemaVersion': 1,
        'apiVersion': 1,
        'id': 'example.quota',
        'name': '示例',
        'version': '1.0.0',
        'uses': <String>['example.fetch'],
        'ui': 'ui.json',
        ...extra,
      };
    }

    test('vision.dependsOn 解析为插件依赖观测点列表', () {
      final result = parse(
        baseManifest(<String, Object?>{
          'vision': <String, Object?>{
            'dependsOn': <Object?>['builtin.workday.calendar'],
          },
        }),
      );
      expect(result.value, isNotNull);
      expect(result.value!.visionDependsOn, <String>[
        'builtin.workday.calendar',
      ]);
      expect(result.issues.where((issue) => issue.isError), isEmpty);
    });

    test('非法或重复的 vision.dependsOn 报错', () {
      final result = parse(
        baseManifest(<String, Object?>{
          'vision': <String, Object?>{
            'dependsOn': <Object?>['Bad Id', 'a.b', 'a.b'],
          },
        }),
      );
      expect(result.value, isNull);
      expect(result.issues.where((issue) => issue.isError), hasLength(2));
    });

    test('合法声明解析出观测点、指标与周期', () {
      final result = parse(
        baseManifest(<String, Object?>{
          'vision': <String, Object?>{
            'points': <Object?>[
              <String, Object?>{
                'id': 'example.quota.rolling',
                'title': '滚动额度',
                'description': '5 小时滚动窗口额度',
                'mode': 'pull',
                'action': 'example.fetch',
                'schedule': <String, Object?>{
                  'kind': 'interval',
                  'intervalSeconds': 900,
                },
                'scheduleEditable': 'range',
                'minIntervalSeconds': 300,
                'maxIntervalSeconds': 3600,
                'stalenessTtlSeconds': 2700,
                'cache': <String, Object?>{
                  'scope': 'account',
                  'ttlSeconds': 900,
                },
                'primaryMetricId': 'usedPercent',
                'metrics': <Object?>[
                  <String, Object?>{
                    'id': 'usedPercent',
                    'label': '已用百分比',
                    'kind': 'number',
                    'role': 'gauge',
                    'unit': '%',
                    'min': 0,
                    'max': 100,
                    'polarity': 'higherIsWorse',
                    'bands': <Object?>[
                      <String, Object?>{'at': 80, 'severity': 'warning'},
                      <String, Object?>{'at': 100, 'severity': 'critical'},
                    ],
                  },
                  <String, Object?>{
                    'id': 'resetAt',
                    'label': '重置时间',
                    'kind': 'text',
                    'role': 'display',
                  },
                ],
                'priority': 200,
              },
            ],
          },
        }),
      );
      expect(result.value, isNotNull);
      final manifest = result.value!;
      expect(manifest.visionPoints, hasLength(1));
      final point = manifest.visionPoints.single;
      expect(point.id, 'example.quota.rolling');
      expect(point.title, '滚动额度');
      expect(point.mode, 'pull');
      expect(point.action, 'example.fetch');
      expect(point.schedule.kind, 'interval');
      expect(point.schedule.intervalSeconds, 900);
      expect(point.scheduleEditable, 'range');
      expect(point.minIntervalSeconds, 300);
      expect(point.maxIntervalSeconds, 3600);
      expect(point.stalenessTtlSeconds, 2700);
      expect(point.cacheScope, 'account');
      expect(point.cacheTtlSeconds, 900);
      expect(point.primaryMetricId, 'usedPercent');
      expect(point.metrics, hasLength(2));
      expect(point.metrics.first.bands, hasLength(2));
      expect(point.metrics.first.bands.first.at, 80);
      expect(point.metrics.first.bands.first.severity, 'warning');
      expect(point.priority, 200);
      expect(result.issues.where((issue) => issue.isError), isEmpty);
    });

    test('daily + 工作日日历解析为 calendar 调度声明', () {
      final result = parse(
        baseManifest(<String, Object?>{
          'vision': <String, Object?>{
            'points': <Object?>[
              <String, Object?>{
                'id': 'example.quota.morning',
                'title': '每日晨报',
                'mode': 'pull',
                'action': 'example.fetch',
                'schedule': <String, Object?>{
                  'kind': 'daily',
                  'time': '09:15',
                  'weekdays': <Object?>[1, 2, 3, 4, 5],
                  'calendar': 'cn-workday',
                },
                'metrics': <Object?>[
                  <String, Object?>{
                    'id': 'value',
                    'label': '数值',
                    'kind': 'number',
                    'role': 'gauge',
                  },
                ],
              },
            ],
          },
        }),
      );
      final point = result.value!.visionPoints.single;
      expect(point.schedule.kind, 'daily');
      expect(point.schedule.time, '09:15');
      expect(point.schedule.weekdays, <int>[1, 2, 3, 4, 5]);
      expect(point.schedule.useWorkdayCalendar, isTrue);
    });

    test('采集动作未声明时报错', () {
      final result = parse(
        baseManifest(<String, Object?>{
          'vision': <String, Object?>{
            'points': <Object?>[
              <String, Object?>{
                'id': 'example.quota.rolling',
                'title': '滚动额度',
                'mode': 'pull',
                'action': 'example.undeclared',
                'metrics': <Object?>[
                  <String, Object?>{'id': 'value', 'label': '数值'},
                ],
              },
            ],
          },
        }),
      );
      expect(result.value, isNull);
      expect(
        result.issues.any(
          (issue) =>
              issue.isError && issue.message.contains('没有在 uses 或 actions 里声明'),
        ),
        isTrue,
      );
    });

    test('push 模式与未知 schedule.kind 被拒绝', () {
      final result = parse(
        baseManifest(<String, Object?>{
          'vision': <String, Object?>{
            'points': <Object?>[
              <String, Object?>{
                'id': 'example.quota.rolling',
                'title': '滚动额度',
                'mode': 'push',
                'action': 'example.fetch',
                'schedule': <String, Object?>{
                  'kind': 'cron',
                  'expr': '* * * *',
                },
                'metrics': <Object?>[
                  <String, Object?>{'id': 'value', 'label': '数值'},
                ],
              },
            ],
          },
        }),
      );
      expect(result.value, isNull);
      expect(
        result.issues.any(
          (issue) => issue.isError && issue.message.contains('pull'),
        ),
        isTrue,
      );
      expect(
        result.issues.any(
          (issue) => issue.isError && issue.message.contains('schedule.kind'),
        ),
        isTrue,
      );
    });

    test('primaryMetricId 不在 metrics 里时报错；重复 id 被拒绝', () {
      final result = parse(
        baseManifest(<String, Object?>{
          'vision': <String, Object?>{
            'points': <Object?>[
              <String, Object?>{
                'id': 'example.quota.a',
                'title': '额度 A',
                'mode': 'pull',
                'action': 'example.fetch',
                'primaryMetricId': 'missing',
                'metrics': <Object?>[
                  <String, Object?>{'id': 'value', 'label': '数值'},
                ],
              },
              <String, Object?>{
                'id': 'example.quota.a',
                'title': '额度 A 副本',
                'mode': 'pull',
                'action': 'example.fetch',
                'metrics': <Object?>[
                  <String, Object?>{'id': 'value', 'label': '数值'},
                ],
              },
            ],
          },
        }),
      );
      expect(result.value, isNull);
      expect(
        result.issues.any(
          (issue) => issue.isError && issue.message.contains('primaryMetricId'),
        ),
        isTrue,
      );
      expect(
        result.issues.any(
          (issue) => issue.isError && issue.message.contains('重复声明'),
        ),
        isTrue,
      );
    });

    test('缺 metrics 时报错', () {
      final result = parse(
        baseManifest(<String, Object?>{
          'vision': <String, Object?>{
            'points': <Object?>[
              <String, Object?>{
                'id': 'example.quota.rolling',
                'title': '滚动额度',
                'mode': 'pull',
                'action': 'example.fetch',
              },
            ],
          },
        }),
      );
      expect(result.value, isNull);
      expect(
        result.issues.any(
          (issue) => issue.isError && issue.message.contains('metrics'),
        ),
        isTrue,
      );
    });

    test('toJson 往返保留 vision 块', () {
      final result = parse(
        baseManifest(<String, Object?>{
          'vision': <String, Object?>{
            'points': <Object?>[
              <String, Object?>{
                'id': 'example.quota.rolling',
                'title': '滚动额度',
                'mode': 'pull',
                'action': 'example.fetch',
                'metrics': <Object?>[
                  <String, Object?>{'id': 'value', 'label': '数值'},
                ],
              },
            ],
          },
        }),
      );
      final json = result.value!.toJson();
      final vision = json['vision'] as Map<String, Object?>;
      final points = vision['points'] as List<Object?>;
      expect(points, hasLength(1));
      final pointJson = points.single as Map<String, Object?>;
      expect(pointJson['id'], 'example.quota.rolling');
      expect(pointJson['action'], 'example.fetch');
    });

    test('没有 vision 块时 visionPoints 为空', () {
      final result = parse(baseManifest(<String, Object?>{}));
      expect(result.value, isNotNull);
      expect(result.value!.visionPoints, isEmpty);
    });
  });
}
