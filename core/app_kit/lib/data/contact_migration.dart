/// 旧版把账号、邮箱、手机号混在同一列（`password_entries.username`）里。
///
/// 数据库升级时按格式猜旧值原本属于哪一种，猜不出的原样保留在账号字段，
/// 由用户自己挪。
enum LegacyContactKind { account, email, phone }

/// 邮箱：本地部分@域名.后缀，允许中文等非 ASCII 字符。
final RegExp _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[A-Za-z]{2,}$');

/// 中国大陆手机号，容忍 +86 前缀与中间的分隔符。
final RegExp _cnMobilePattern = RegExp(r'^(?:\+?86[-\s]?)?1[3-9]\d{9}$');

/// 带国家码或分隔符的通用号码，例如 +14155552671、0755-88888888。
final RegExp _phonePattern = RegExp(r'^\+?[\d][\d\s\-()]{6,19}$');

final RegExp _separatorPattern = RegExp(r'[+\s\-()]');
final RegExp _digitPattern = RegExp(r'\D');

/// 按格式判断一个旧值更像账号、邮箱还是手机号。
///
/// 判定顺序：邮箱 → 中国手机号 → 带分隔符的通用号码 → 账号。
/// 纯数字且不带分隔符、又不符合手机号格式的值（例如 QQ 号）会留在账号，
/// 避免把短号误当成手机号。
LegacyContactKind classifyLegacyContact(String raw) {
  final value = raw.trim();
  if (value.isEmpty) {
    return LegacyContactKind.account;
  }
  if (_emailPattern.hasMatch(value)) {
    return LegacyContactKind.email;
  }
  if (_cnMobilePattern.hasMatch(value)) {
    return LegacyContactKind.phone;
  }
  if (_phonePattern.hasMatch(value) &&
      _separatorPattern.hasMatch(value) &&
      value.replaceAll(_digitPattern, '').length >= 7) {
    return LegacyContactKind.phone;
  }
  return LegacyContactKind.account;
}
