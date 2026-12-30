import 'dart:io';

import 'package:path/path.dart' as p;

import 'app_update_service.dart';

enum AppUpdateApplyResult {
  /// 已拉起后台更新脚本，当前进程退出后会自动替换并重启。
  restarting,

  /// 已打开系统安装程序，用户完成安装后自行重启。
  installerOpened,
}

/// 把已下载并校验通过的更新包交给平台安装：
///
/// - 免安装压缩包（zip / tar.gz）：写一次性脚本等待当前进程退出 → 备份安装目录
///   → 覆盖安装目录（失败回滚）→ 重启；
/// - 安装包（exe / msi / dmg / pkg / deb / AppImage）：直接拉起安装程序。
///
/// Windows 脚本把过程写入 `<logDirectory>/update.log`，并把结果写入
/// `<logDirectory>/apply_result.json`，下次启动时由控制器读取失败原因。
class AppUpdateInstaller {
  const AppUpdateInstaller();

  bool supportsAutoApply(String format) {
    final normalized = format.trim().toLowerCase();
    if (Platform.isWindows) {
      return normalized == 'zip' || normalized == 'exe' || normalized == 'msi';
    }
    if (Platform.isMacOS) {
      return normalized == 'zip' || normalized == 'dmg' || normalized == 'pkg';
    }
    if (Platform.isLinux) {
      return normalized == 'tar.gz' ||
          normalized == 'tgz' ||
          normalized == 'zip' ||
          normalized == 'deb' ||
          normalized == 'appimage';
    }
    return false;
  }

  bool isRestartingFormat(String format) {
    final normalized = format.trim().toLowerCase();
    if (Platform.isWindows) {
      return normalized == 'zip';
    }
    if (Platform.isMacOS) {
      return normalized == 'zip';
    }
    if (Platform.isLinux) {
      return normalized == 'tar.gz' ||
          normalized == 'tgz' ||
          normalized == 'zip';
    }
    return false;
  }

  Future<AppUpdateApplyResult> apply({
    required File file,
    required String format,
    String? logDirectory,
  }) async {
    if (!await file.exists()) {
      throw const AppUpdateException('更新包不存在，请重新下载');
    }
    final normalized = format.trim().toLowerCase();
    final exePath = Platform.resolvedExecutable;
    if (Platform.isWindows) {
      final dir = logDirectory?.trim() ?? '';
      String logPath = '';
      String resultPath = '';
      if (dir.isNotEmpty) {
        final logDir = Directory(dir);
        await logDir.create(recursive: true);
        logPath = p.join(dir, 'update.log');
        resultPath = p.join(dir, 'apply_result.json');
      }
      if (normalized == 'zip') {
        await _applyWindowsZip(
          file,
          exePath,
          logPath: logPath,
          resultPath: resultPath,
        );
        return AppUpdateApplyResult.restarting;
      }
      if (normalized == 'msi') {
        await Process.start('msiexec.exe', <String>[
          '/i',
          file.path,
        ], mode: ProcessStartMode.detached);
        return AppUpdateApplyResult.installerOpened;
      }
      if (normalized == 'exe') {
        await Process.start(
          file.path,
          const <String>[],
          mode: ProcessStartMode.detached,
        );
        return AppUpdateApplyResult.installerOpened;
      }
    }
    if (Platform.isMacOS) {
      if (normalized == 'zip') {
        await _applyMacZip(file, exePath);
        return AppUpdateApplyResult.restarting;
      }
      if (normalized == 'dmg' || normalized == 'pkg') {
        await Process.start('open', <String>[
          file.path,
        ], mode: ProcessStartMode.detached);
        return AppUpdateApplyResult.installerOpened;
      }
    }
    if (Platform.isLinux) {
      if (normalized == 'tar.gz' ||
          normalized == 'tgz' ||
          normalized == 'zip') {
        await _applyLinuxArchive(file, exePath, normalized);
        return AppUpdateApplyResult.restarting;
      }
      if (normalized == 'deb' || normalized == 'appimage') {
        await Process.start('xdg-open', <String>[
          file.path,
        ], mode: ProcessStartMode.detached);
        return AppUpdateApplyResult.installerOpened;
      }
    }
    throw AppUpdateException(
      '当前平台不支持自动安装 ${format.isEmpty ? '该格式' : format} 更新包',
    );
  }

  Future<void> _applyWindowsZip(
    File archive,
    String exePath, {
    String logPath = '',
    String resultPath = '',
  }) async {
    final installDir = p.dirname(exePath);
    final script = File(
      p.join(
        Directory.systemTemp.path,
        'lgroup-update-${DateTime.now().microsecondsSinceEpoch}.ps1',
      ),
    );
    await script.writeAsString(_windowsZipScript);
    await Process.start('powershell.exe', <String>[
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-WindowStyle',
      'Hidden',
      '-File',
      script.path,
      '-ProcessId',
      '$pid',
      '-Archive',
      archive.path,
      '-InstallDir',
      installDir,
      '-ExePath',
      exePath,
      if (logPath.isNotEmpty) ...<String>['-LogPath', logPath],
      if (resultPath.isNotEmpty) ...<String>['-ResultPath', resultPath],
    ], mode: ProcessStartMode.detached);
  }

  Future<void> _applyMacZip(File archive, String exePath) async {
    final script = File(
      p.join(
        Directory.systemTemp.path,
        'lgroup-update-${DateTime.now().microsecondsSinceEpoch}.sh',
      ),
    );
    await script.writeAsString(_macZipScript);
    await Process.start('/bin/bash', <String>[
      script.path,
      '$pid',
      archive.path,
      exePath,
    ], mode: ProcessStartMode.detached);
  }

  Future<void> _applyLinuxArchive(
    File archive,
    String exePath,
    String format,
  ) async {
    final script = File(
      p.join(
        Directory.systemTemp.path,
        'lgroup-update-${DateTime.now().microsecondsSinceEpoch}.sh',
      ),
    );
    await script.writeAsString(_linuxArchiveScript);
    await Process.start('/bin/bash', <String>[
      script.path,
      '$pid',
      archive.path,
      exePath,
      format,
    ], mode: ProcessStartMode.detached);
  }

  static const String _windowsZipScript = r'''
param(
  [int]$ProcessId,
  [string]$Archive,
  [string]$InstallDir,
  [string]$ExePath,
  [string]$LogPath = '',
  [string]$ResultPath = ''
)
$ErrorActionPreference = 'Stop'

function Write-Log([string]$Message) {
  $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
  if ($LogPath) {
    try { Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8 } catch {}
  }
}

function Write-Result([string]$Status, [string]$Message) {
  if (-not $ResultPath) { return }
  try {
    $payload = [ordered]@{
      status = $Status
      message = $Message
      at = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
    } | ConvertTo-Json -Compress
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($ResultPath, $payload, $utf8)
  } catch {}
}

$stage = $null
$backup = $null
$keepBackup = $false
try {
  Write-Log "等待旧进程退出：$ProcessId"
  $deadline = (Get-Date).AddSeconds(120)
  while ((Get-Process -Id $ProcessId -ErrorAction SilentlyContinue) -and ((Get-Date) -lt $deadline)) {
    Start-Sleep -Milliseconds 500
  }
  if (Get-Process -Id $ProcessId -ErrorAction SilentlyContinue) {
    throw '旧进程在 120 秒内未退出'
  }
  Start-Sleep -Milliseconds 500

  Write-Log "解压更新包：$Archive"
  $stage = Join-Path $env:TEMP ('lgroup-update-' + [guid]::NewGuid().ToString('N'))
  Expand-Archive -LiteralPath $Archive -DestinationPath $stage -Force
  $exe = Get-ChildItem -LiteralPath $stage -Recurse -Filter 'lgroup.exe' | Select-Object -First 1
  if (-not $exe) {
    throw '更新包中未找到 lgroup.exe'
  }
  $source = $exe.Directory.FullName

  Write-Log "检查安装目录写权限：$InstallDir"
  $probe = Join-Path $InstallDir ('.lgroup-update-probe-' + [guid]::NewGuid().ToString('N'))
  try {
    [System.IO.File]::WriteAllText($probe, 'ok')
    Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
  } catch {
    throw "安装目录不可写，请以管理员身份运行或检查权限：$InstallDir"
  }

  $backup = Join-Path $env:TEMP ('lgroup-update-backup-' + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $backup -Force | Out-Null
  $robocopy = Join-Path $env:SystemRoot 'System32\robocopy.exe'
  $backupArgs = @($InstallDir, $backup, '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/XF', 'do_builder.db*')
  $diaryDir = Join-Path $InstallDir 'data\diary'
  if (Test-Path -LiteralPath $diaryDir) {
    $backupArgs += @('/XD', $diaryDir)
  }
  Write-Log '备份当前安装目录'
  & $robocopy @backupArgs | Out-Null
  if ($LASTEXITCODE -ge 8) {
    throw "备份当前安装目录失败（robocopy $LASTEXITCODE）"
  }

  Write-Log "覆盖安装目录：$InstallDir"
  & $robocopy $source $InstallDir /E /NFL /NDL /NJH /NJS /NP | Out-Null
  $copyCode = $LASTEXITCODE
  if ($copyCode -ge 8) {
    Write-Log "覆盖失败（robocopy $copyCode），开始回滚"
    & $robocopy $backup $InstallDir /E /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) {
      $keepBackup = $true
      throw "覆盖安装目录失败（robocopy $copyCode），回滚也失败，旧版本备份保留在 $backup"
    }
    throw "覆盖安装目录失败（robocopy $copyCode），已回滚到旧版本"
  }

  Write-Log "启动新版本：$ExePath"
  Start-Process -FilePath $ExePath -WorkingDirectory $InstallDir
  Write-Result 'restarted' "已更新到新版本并重启"
  Write-Log '更新完成'
} catch {
  $message = $_.Exception.Message
  Write-Log "更新失败：$message"
  Write-Result 'failed' $message
  exit 1
} finally {
  if ($stage -and (Test-Path -LiteralPath $stage)) {
    Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
  }
  if (-not $keepBackup -and $backup -and (Test-Path -LiteralPath $backup)) {
    Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction SilentlyContinue
  }
}
''';

  static const String _macZipScript = r'''
#!/bin/bash
set -u
PID="$1"
ARCHIVE="$2"
EXE="$3"
while kill -0 "$PID" 2>/dev/null; do sleep 0.5; done
sleep 0.5
APP_PATH="$EXE"
case "$APP_PATH" in
  *.app/Contents/MacOS/*) APP_PATH="${APP_PATH%%.app/Contents/MacOS/*}.app" ;;
  *) APP_PATH="" ;;
esac
STAGE="$(mktemp -d)"
if ! unzip -q "$ARCHIVE" -d "$STAGE" 2>/dev/null; then
  ditto -x -k "$ARCHIVE" "$STAGE" || { rm -rf "$STAGE"; exit 1; }
fi
NEW_APP="$(find "$STAGE" -maxdepth 4 -name '*.app' -print -quit)"
if [ -n "$NEW_APP" ] && [ -n "$APP_PATH" ]; then
  rm -rf "$APP_PATH"
  mv "$NEW_APP" "$APP_PATH"
  rm -rf "$STAGE"
  open "$APP_PATH"
else
  rm -rf "$STAGE"
  open "$EXE"
fi
''';

  static const String _linuxArchiveScript = r'''
#!/bin/bash
set -u
PID="$1"
ARCHIVE="$2"
EXE="$3"
FORMAT="$4"
while kill -0 "$PID" 2>/dev/null; do sleep 0.5; done
sleep 0.5
STAGE="$(mktemp -d)"
if [ "$FORMAT" = "zip" ]; then
  unzip -q "$ARCHIVE" -d "$STAGE" || { rm -rf "$STAGE"; exit 1; }
else
  tar -xzf "$ARCHIVE" -C "$STAGE" || { rm -rf "$STAGE"; exit 1; }
fi
BIN="$(find "$STAGE" -maxdepth 5 -type f -name 'lgroup' -print -quit)"
if [ -n "$BIN" ]; then
  SRC="$(dirname "$BIN")"
  DIR="$(dirname "$EXE")"
  cp -a "$SRC"/. "$DIR"/
fi
rm -rf "$STAGE"
"$EXE" >/dev/null 2>&1 &
''';
}
