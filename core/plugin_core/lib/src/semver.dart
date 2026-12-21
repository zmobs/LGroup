/// 插件版本号：严格的 `major.minor.patch`。
///
/// 插件 manifest 与 `minAppVersion` 都用它比较；不接受预发布/构建元数据，
/// 避免「1.0.0-beta」这类版本在宿主里产生不确定的兼容判断。
final class PluginVersion implements Comparable<PluginVersion> {
  const PluginVersion(this.major, this.minor, this.patch);

  /// 解析失败抛 [FormatException]。
  factory PluginVersion.parse(String value) {
    final parsed = tryParse(value);
    if (parsed == null) {
      throw FormatException('版本号必须是 major.minor.patch', value);
    }
    return parsed;
  }

  static final RegExp _pattern = RegExp(
    r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$',
  );

  /// 解析失败返回 null。
  static PluginVersion? tryParse(String value) {
    final match = _pattern.firstMatch(value.trim());
    if (match == null) {
      return null;
    }
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    final patch = int.tryParse(match.group(3)!);
    if (major == null || minor == null || patch == null) {
      return null;
    }
    return PluginVersion(major, minor, patch);
  }

  final int major;
  final int minor;
  final int patch;

  @override
  int compareTo(PluginVersion other) {
    if (major != other.major) {
      return major.compareTo(other.major);
    }
    if (minor != other.minor) {
      return minor.compareTo(other.minor);
    }
    return patch.compareTo(other.patch);
  }

  bool operator <(PluginVersion other) => compareTo(other) < 0;
  bool operator <=(PluginVersion other) => compareTo(other) <= 0;
  bool operator >(PluginVersion other) => compareTo(other) > 0;
  bool operator >=(PluginVersion other) => compareTo(other) >= 0;

  @override
  bool operator ==(Object other) =>
      other is PluginVersion &&
      other.major == major &&
      other.minor == minor &&
      other.patch == patch;

  @override
  int get hashCode => Object.hash(major, minor, patch);

  @override
  String toString() => '$major.$minor.$patch';
}
