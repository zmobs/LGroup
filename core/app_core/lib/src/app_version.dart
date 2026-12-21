/// 应用版本的确定性排序，用于 `trackStable` 解析与 lock 快照。
///
/// 只支持应用中心自己发布的数字点分版本（`17.0.9` / `21.0.13.1` / `1.5.7`），
/// `+build` 作为同版本的次级区分；不引入语义版本库的整套规则，避免和公共库
/// 里已有的版本号口径打架。
abstract final class AppVersion {
  const AppVersion._();

  /// a < b 返回负数，a == b 返回 0，a > b 返回正数。
  static int compare(String a, String b) {
    final left = _split(a);
    final right = _split(b);
    final count = left.core.length > right.core.length
        ? left.core.length
        : right.core.length;
    for (var i = 0; i < count; i++) {
      final av = i < left.core.length ? left.core[i] : '0';
      final bv = i < right.core.length ? right.core[i] : '0';
      final an = int.tryParse(av);
      final bn = int.tryParse(bv);
      final result = an != null && bn != null
          ? an.compareTo(bn)
          : av.compareTo(bv);
      if (result != 0) {
        return result;
      }
    }
    return left.build.compareTo(right.build);
  }

  static ({List<String> core, String build}) _split(String raw) {
    var value = raw.trim();
    if (value.startsWith('v') || value.startsWith('V')) {
      value = value.substring(1);
    }
    final plus = value.indexOf('+');
    final core = plus >= 0 ? value.substring(0, plus) : value;
    final build = plus >= 0 ? value.substring(plus + 1) : '';
    return (
      core: core
          .split(RegExp(r'[.\-_]'))
          .where((part) => part.isNotEmpty)
          .toList(),
      build: build,
    );
  }
}
