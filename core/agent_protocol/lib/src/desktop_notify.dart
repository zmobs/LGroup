/// Windows toast 通知脚本（纯 Dart，daemon 与 Flutter 主端共用一份）。
///
/// 未打包的 Win32 应用没有快捷方式，Windows 不允许直接弹 toast；只要在
/// `HKCU\Software\Classes\AppUserModelId\<id>` 下登记 DisplayName，就能用
/// 这个 id 创建通知，通知中心里也会显示成应用名而不是 PowerShell。
const String kWindowsNotificationAppId = 'DoBuilder.Reminder';

/// 生成 PowerShell toast 脚本。
///
/// 先确保 AppUserModelID 已登记（幂等），再按「标题 + 正文」模板弹一条通知。
/// 文本走单引号字面量转义，标题/正文里的引号不会破坏脚本结构。
String windowsToastScript({
  required String title,
  required String body,
  String appId = kWindowsNotificationAppId,
}) {
  final appIdLiteral = _psString(appId);
  return '''
\$ErrorActionPreference = 'Stop'
\$key = 'HKCU:\\Software\\Classes\\AppUserModelId\\$appId'
if (-not (Test-Path \$key)) { New-Item -Path \$key -Force | Out-Null }
New-ItemProperty -Path \$key -Name 'DisplayName' -Value 'DoBuilder' -PropertyType String -Force | Out-Null
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
\$xml = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)
\$texts = \$xml.GetElementsByTagName('text')
\$texts.Item(0).AppendChild(\$xml.CreateTextNode(${_psString(title)})) | Out-Null
\$texts.Item(1).AppendChild(\$xml.CreateTextNode(${_psString(body)})) | Out-Null
\$toast = [Windows.UI.Notifications.ToastNotification]::new(\$xml)
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appIdLiteral).Show(\$toast)
''';
}

/// PowerShell 单引号字面量：单引号用两个单引号转义，换行压成空格。
String _psString(String value) {
  final flattened = value
      .replaceAll('\r\n', ' ')
      .replaceAll('\r', ' ')
      .replaceAll('\n', ' ');
  return "'${flattened.replaceAll("'", "''")}'";
}
