import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../models/startup_item.dart';

class StartupItemException implements Exception {
  const StartupItemException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 读取和管理 Windows 登录启动项。
///
/// 覆盖注册表 Run（当前用户、所有用户、32 位）与两个启动文件夹，
/// 启用状态读写 `Explorer\StartupApproved`，与任务管理器保持一致。
/// 系统服务和计划任务不在此范围内。
class StartupItemService {
  const StartupItemService();

  static const String _currentUserRunKey =
      r'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run';
  static const String _allUsersRunKey =
      r'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run';
  static const String _currentUserApprovedKey =
      r'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run';
  static const String _allUsersApprovedKey =
      r'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run';

  /// 插件动作允许操作的注册表 Run 键。
  ///
  /// 启动项页面与插件动作都只碰这几个键：插件传来的路径必须落在白名单里，
  /// 否则可能变成「让插件删任意注册表值」。
  static const Set<String> writableRegistryLocations = <String>{
    r'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
    r'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run',
    r'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run',
  };

  /// 插件动作允许操作的启用状态键（StartupApproved）。
  static const Set<String> writableApprovedLocations = <String>{
    r'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run',
    r'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run',
    r'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32',
  };

  /// 允许操作的启动文件夹（当前用户 / 所有用户）。
  static List<String> writableStartupFolders() {
    final result = <String>[];
    final appData = Platform.environment['APPDATA'];
    if (appData != null && appData.isNotEmpty) {
      result.add(
        p.join(
          appData,
          'Microsoft',
          'Windows',
          'Start Menu',
          'Programs',
          'Startup',
        ),
      );
    }
    final programData = Platform.environment['ProgramData'];
    if (programData != null && programData.isNotEmpty) {
      result.add(
        p.join(
          programData,
          'Microsoft',
          'Windows',
          'Start Menu',
          'Programs',
          'Startup',
        ),
      );
    }
    return result;
  }

  /// 启动项是否落在允许操作的范围内。
  ///
  /// 插件动作在执行前必须过这一关：注册表项只认白名单里的 Run 键，启动
  /// 文件夹项只认白名单里的启动文件夹路径。
  static bool isTrustedItem(StartupItem item) {
    if (item.isRegistry) {
      return writableRegistryLocations.contains(item.location) &&
          writableApprovedLocations.contains(item.approvedLocation);
    }
    final filePath = item.filePath;
    if (filePath == null || filePath.isEmpty) {
      return false;
    }
    for (final folder in writableStartupFolders()) {
      if (p.equals(p.normalize(filePath), p.normalize(folder)) ||
          p.isWithin(p.normalize(folder), p.normalize(filePath))) {
        return true;
      }
    }
    return false;
  }

  static const String _listScript = r'''
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
$items = New-Object System.Collections.ArrayList

function Get-ApprovedMap([string]$hive, [string]$key) {
  $map = @{}
  $path = "${hive}:\$key"
  if (Test-Path -LiteralPath $path) {
    $props = Get-ItemProperty -LiteralPath $path
    foreach ($prop in $props.PSObject.Properties) {
      if ($prop.Name -like 'PS*') { continue }
      $map[$prop.Name] = $prop.Value
    }
  }
  return $map
}

function Test-ApprovedEnabled($value) {
  if ($value -is [byte[]] -and $value.Length -gt 0) {
    return $value[0] -ne 3
  }
  return $true
}

$registrySources = @(
  @{ Hive = 'HKCU'; Key = 'Software\Microsoft\Windows\CurrentVersion\Run'; ApprovedHive = 'HKCU'; ApprovedKey = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'; Scope = 'currentUser' },
  @{ Hive = 'HKLM'; Key = 'Software\Microsoft\Windows\CurrentVersion\Run'; ApprovedHive = 'HKLM'; ApprovedKey = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'; Scope = 'allUsers' },
  @{ Hive = 'HKLM'; Key = 'Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; ApprovedHive = 'HKLM'; ApprovedKey = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32'; Scope = 'allUsers' }
)

foreach ($source in $registrySources) {
  $path = "$($source.Hive):\$($source.Key)"
  if (-not (Test-Path -LiteralPath $path)) { continue }
  $approved = Get-ApprovedMap $source.ApprovedHive $source.ApprovedKey
  $props = Get-ItemProperty -LiteralPath $path
  foreach ($prop in $props.PSObject.Properties) {
    if ($prop.Name -like 'PS*') { continue }
    $items.Add([pscustomobject]@{
      name = [string]$prop.Name
      command = [string]$prop.Value
      kind = 'registry'
      scope = $source.Scope
      location = "$($source.Hive):\$($source.Key)"
      approvedLocation = "$($source.ApprovedHive):\$($source.ApprovedKey)"
      filePath = $null
      enabled = (Test-ApprovedEnabled $approved[$prop.Name])
    }) | Out-Null
  }
}

$shell = New-Object -ComObject WScript.Shell
$folderSources = @(
  @{ Path = [Environment]::GetFolderPath('Startup'); ApprovedHive = 'HKCU'; ApprovedKey = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder'; Scope = 'currentUser' },
  @{ Path = [Environment]::GetFolderPath('CommonStartup'); ApprovedHive = 'HKLM'; ApprovedKey = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder'; Scope = 'allUsers' }
)

foreach ($source in $folderSources) {
  if ([string]::IsNullOrWhiteSpace($source.Path)) { continue }
  if (-not (Test-Path -LiteralPath $source.Path)) { continue }
  $approved = Get-ApprovedMap $source.ApprovedHive $source.ApprovedKey
  foreach ($file in (Get-ChildItem -LiteralPath $source.Path -File -ErrorAction SilentlyContinue)) {
    if ($file.Name -ieq 'desktop.ini') { continue }
    $command = $file.FullName
    if ($file.Extension -ieq '.lnk') {
      try {
        $shortcut = $shell.CreateShortcut($file.FullName)
        if (-not [string]::IsNullOrWhiteSpace($shortcut.TargetPath)) {
          $command = $shortcut.TargetPath
          if (-not [string]::IsNullOrWhiteSpace($shortcut.Arguments)) {
            $command = "$command $($shortcut.Arguments)"
          }
        }
      } catch {
      }
    }
    $items.Add([pscustomobject]@{
      name = $file.Name
      command = $command
      kind = 'startupFolder'
      scope = $source.Scope
      location = $source.Path
      approvedLocation = "$($source.ApprovedHive):\$($source.ApprovedKey)"
      filePath = $file.FullName
      enabled = (Test-ApprovedEnabled $approved[$file.Name])
    }) | Out-Null
  }
}

[Console]::Out.Write((ConvertTo-Json -InputObject @($items) -Compress -Depth 5))
''';

  Future<List<StartupItem>> listItems() async {
    if (!Platform.isWindows) {
      throw const StartupItemException('启动项管理仅支持 Windows');
    }
    try {
      final output = await _runPowerShell(_listScript);
      final items = StartupItem.decodeList(output)
        ..sort((a, b) {
          final scope = a.scope.index.compareTo(b.scope.index);
          if (scope != 0) {
            return scope;
          }
          final kind = a.kind.index.compareTo(b.kind.index);
          if (kind != 0) {
            return kind;
          }
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
      AppLogger.instance.info(
        'Startup',
        '已读取启动项 ${items.length} 个，'
            '${items.where((item) => item.enabled).length} 个已启用',
      );
      return items;
    } on StartupItemException catch (error, stackTrace) {
      AppLogger.instance.error(
        'Startup',
        '读取启动项失败',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Startup',
        '读取启动项失败',
        error: error,
        stackTrace: stackTrace,
      );
      throw StartupItemException('读取启动项失败：$error');
    }
  }

  Future<void> setEnabled(StartupItem item, bool enabled) async {
    if (!Platform.isWindows) {
      throw const StartupItemException('启动项管理仅支持 Windows');
    }
    final script = _buildSetEnabledScript(item, enabled);
    try {
      if (item.isUserLevel) {
        await _runPowerShell(script);
      } else {
        await _runElevated(script);
      }
      AppLogger.instance.info(
        'Startup',
        '${enabled ? '已启用' : '已停用'}启动项：${item.name}',
      );
    } on StartupItemException catch (error, stackTrace) {
      AppLogger.instance.error(
        'Startup',
        '修改启动项状态失败：${item.name}',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Startup',
        '修改启动项状态失败：${item.name}',
        error: error,
        stackTrace: stackTrace,
      );
      throw StartupItemException('修改启动项状态失败：$error');
    }
  }

  Future<void> deleteItem(StartupItem item) async {
    if (!Platform.isWindows) {
      throw const StartupItemException('启动项管理仅支持 Windows');
    }
    final script = _buildDeleteScript(item);
    try {
      if (item.isUserLevel) {
        await _runPowerShell(script);
      } else {
        await _runElevated(script);
      }
      AppLogger.instance.info('Startup', '已删除启动项：${item.name}');
    } on StartupItemException catch (error, stackTrace) {
      AppLogger.instance.error(
        'Startup',
        '删除启动项失败：${item.name}',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Startup',
        '删除启动项失败：${item.name}',
        error: error,
        stackTrace: stackTrace,
      );
      throw StartupItemException('删除启动项失败：$error');
    }
  }

  Future<void> addItem(StartupItemDraft draft) async {
    if (!Platform.isWindows) {
      throw const StartupItemException('启动项管理仅支持 Windows');
    }
    final script = _buildAddScript(draft);
    try {
      if (draft.scope == StartupItemScope.currentUser) {
        await _runPowerShell(script);
      } else {
        await _runElevated(script);
      }
      AppLogger.instance.info('Startup', '已新增启动项：${draft.name}');
    } on StartupItemException catch (error, stackTrace) {
      AppLogger.instance.error(
        'Startup',
        '新增启动项失败：${draft.name}',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Startup',
        '新增启动项失败：${draft.name}',
        error: error,
        stackTrace: stackTrace,
      );
      throw StartupItemException('新增启动项失败：$error');
    }
  }

  static String _buildSetEnabledScript(StartupItem item, bool enabled) {
    final key = _quote(item.approvedLocation);
    final name = _quote(item.name);
    final buffer = StringBuffer()
      ..writeln("\$ErrorActionPreference = 'Stop'")
      ..writeln("[Console]::OutputEncoding = [System.Text.Encoding]::UTF8")
      ..writeln("\$OutputEncoding = [System.Text.Encoding]::UTF8")
      ..writeln("\$key = '$key'")
      ..writeln(
        r"if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key -Force | Out-Null }",
      )
      ..writeln(r"$bytes = New-Object 'byte[]' 12");
    if (enabled) {
      buffer.writeln(r'$bytes[0] = 2');
    } else {
      buffer
        ..writeln(r'$bytes[0] = 3')
        ..writeln(
          r'[Array]::Copy([BitConverter]::GetBytes((Get-Date).ToFileTimeUtc()), 0, $bytes, 4, 8)',
        );
    }
    buffer.writeln(
      "Set-ItemProperty -LiteralPath \$key -Name '$name' -Value \$bytes -Type Binary",
    );
    return buffer.toString();
  }

  static String _buildDeleteScript(StartupItem item) {
    final buffer = StringBuffer()
      ..writeln("\$ErrorActionPreference = 'Stop'")
      ..writeln("[Console]::OutputEncoding = [System.Text.Encoding]::UTF8")
      ..writeln("\$OutputEncoding = [System.Text.Encoding]::UTF8");
    final filePath = item.filePath;
    if (item.isRegistry) {
      buffer.writeln(
        "Remove-ItemProperty -LiteralPath '${_quote(item.location)}' "
        "-Name '${_quote(item.name)}' -ErrorAction SilentlyContinue",
      );
    } else if (filePath != null && filePath.isNotEmpty) {
      buffer.writeln(
        "if (Test-Path -LiteralPath '${_quote(filePath)}') { "
        "Remove-Item -LiteralPath '${_quote(filePath)}' -Force }",
      );
    }
    buffer.writeln(
      "Remove-ItemProperty -LiteralPath '${_quote(item.approvedLocation)}' "
      "-Name '${_quote(item.name)}' -ErrorAction SilentlyContinue",
    );
    return buffer.toString();
  }

  static String _buildAddScript(StartupItemDraft draft) {
    final runKey = draft.scope == StartupItemScope.currentUser
        ? _currentUserRunKey
        : _allUsersRunKey;
    final approvedKey = draft.scope == StartupItemScope.currentUser
        ? _currentUserApprovedKey
        : _allUsersApprovedKey;
    return '''
\$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
\$OutputEncoding = [System.Text.Encoding]::UTF8
\$key = '${_quote(runKey)}'
if (-not (Test-Path -LiteralPath \$key)) { New-Item -Path \$key -Force | Out-Null }
New-ItemProperty -LiteralPath \$key -Name '${_quote(draft.name)}' -Value '${_quote(draft.command)}' -PropertyType String -Force | Out-Null
Remove-ItemProperty -LiteralPath '${_quote(approvedKey)}' -Name '${_quote(draft.name)}' -ErrorAction SilentlyContinue
''';
  }

  Future<String> _runPowerShell(String script) async {
    try {
      final result = await Process.run(
        'powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-EncodedCommand',
          _encodePowerShell(script),
        ],
        runInShell: false,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      final output = _cleanOutput(result.stdout.toString());
      if (result.exitCode != 0) {
        final error = _cleanOutput(result.stderr.toString());
        throw StartupItemException('系统命令执行失败${error.isEmpty ? '' : '：$error'}');
      }
      return output;
    } on ProcessException catch (error) {
      throw StartupItemException('无法启动系统命令：${error.message}');
    }
  }

  Future<void> _runElevated(String body) async {
    final temp = await Directory.systemTemp.createTemp('dobuilder-startup-');
    try {
      final status = File(p.join(temp.path, 'status.txt'));
      final statusPath = _quote(status.path);
      final inner =
          '''
\$ErrorActionPreference = 'Stop'
try {
$body
  Set-Content -LiteralPath '$statusPath' -Value 'OK' -Encoding UTF8
} catch {
  Set-Content -LiteralPath '$statusPath' -Value ('ERR|' + \$_.Exception.Message) -Encoding UTF8
}
''';
      final outer =
          '''
\$ErrorActionPreference = 'Stop'
try {
  \$process = Start-Process -FilePath 'powershell.exe' -Verb RunAs -PassThru -Wait -WindowStyle Hidden -ArgumentList @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-EncodedCommand','${_encodePowerShell(inner)}')
  exit \$process.ExitCode
} catch {
  exit 1
}
''';

      final result = await Process.run(
        'powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-EncodedCommand',
          _encodePowerShell(outer),
        ],
        runInShell: false,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );

      if (!await status.exists()) {
        throw StartupItemException('未获得管理员授权，操作已取消（退出码 ${result.exitCode}）');
      }

      final statusText = _cleanOutput(
        const Utf8Decoder(allowMalformed: true)
            .convert(await status.readAsBytes()),
      );
      if (statusText == 'OK') {
        return;
      }
      final detail = statusText.startsWith('ERR|')
          ? statusText.substring(4)
          : statusText;
      throw StartupItemException('操作失败：${detail.isEmpty ? '未知错误' : detail}');
    } on ProcessException catch (error) {
      throw StartupItemException('无法启动管理员权限进程：${error.message}');
    } finally {
      try {
        await temp.delete(recursive: true);
      } catch (_) {
        // 临时目录清理失败可以忽略。
      }
    }
  }

  static String _cleanOutput(String value) {
    var text = value;
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    return text.trim();
  }

  static String _quote(String value) => value.replaceAll("'", "''");

  /// PowerShell `-EncodedCommand` 需要 UTF-16LE + Base64。
  static String _encodePowerShell(String script) {
    final data = ByteData(script.length * 2);
    for (var index = 0; index < script.length; index++) {
      data.setUint16(index * 2, script.codeUnitAt(index), Endian.little);
    }
    return base64.encode(data.buffer.asUint8List());
  }
}
