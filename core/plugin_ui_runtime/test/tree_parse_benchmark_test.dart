import 'package:dobuilder_plugin_ui_runtime/dobuilder_plugin_ui_runtime.dart';
import 'package:test/test.dart';

/// 组件树规模基准：决定后续是否需要做增量更新。
///
/// 上限取宽松值，只拦数量级回归（真机上 2000 节点应在个位数到十几毫秒）。
void main() {
  Map<String, Object?> buildTree({int rows = 39, int leavesPerRow = 50}) {
    return <String, Object?>{
      'type': 'column',
      'key': 'root',
      'children': <Object?>[
        for (var row = 0; row < rows; row++)
          <String, Object?>{
            'type': 'row',
            'key': 'row-$row',
            'children': <Object?>[
              for (var leaf = 0; leaf < leavesPerRow; leaf++)
                <String, Object?>{
                  'type': 'text',
                  'key': 'row-$row-leaf-$leaf',
                  'text': '第 $row 行第 $leaf 列',
                },
            ],
          },
      ],
    };
  }

  int countNodes(Map<String, Object?> node) {
    final children = node['children'];
    var total = 1;
    if (children is List) {
      for (final child in children) {
        if (child is Map) {
          total += countNodes(child.cast<String, Object?>());
        }
      }
    }
    return total;
  }

  test('2000 节点整树解析与 diff 基准', () {
    final tree = buildTree();
    final nodeCount = countNodes(tree);
    expect(nodeCount, greaterThan(1900));
    expect(nodeCount, lessThanOrEqualTo(2000));

    PluginUiRenderResult parse() =>
        parsePluginUiScriptRender(tree, allowedActions: const <String>{});

    // 预热，避免把 JIT 首次编译算进样本。
    for (var i = 0; i < 3; i++) {
      expect(parse().ok, isTrue);
    }

    const runs = 10;
    final samples = <int>[];
    PluginUiRenderResult? last;
    for (var i = 0; i < runs; i++) {
      final stopwatch = Stopwatch()..start();
      last = parse();
      stopwatch.stop();
      samples.add(stopwatch.elapsedMicroseconds);
    }
    samples.sort();
    final median = samples[samples.length ~/ 2];
    // 输出到测试日志，方便在 CI 上观察趋势。
    // ignore: avoid_print
    print(
      '[benchmark] 解析 $nodeCount 节点：中位 ${median / 1000} ms，'
      '最快 ${samples.first / 1000} ms，最慢 ${samples.last / 1000} ms',
    );

    final root = last!.root!;
    final stopwatch = Stopwatch()..start();
    final same = diffPluginUiTrees(previous: root, next: root);
    stopwatch.stop();
    expect(same.changed, isFalse);
    // ignore: avoid_print
    print('[benchmark] 同树 diff：${stopwatch.elapsedMicroseconds} µs');

    expect(median, lessThan(500000), reason: '2000 节点解析不应超过 500 ms');
  });
}
