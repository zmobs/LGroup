param(
  [string]$Version = '8.1',
  [string]$Asset = '',
  [string]$ZipPath = '',
  [string]$ChecksumsPath = '',
  [string]$Url = '',
  [string]$Mirrors = '',
  [string]$MirrorPrefix = '',
  [string]$Executable = 'bin/ffmpeg.exe',
  [string]$UnpackRoot = '',
  [string]$WorkDir = '',
  [switch]$SkipChecksum,
  [switch]$SkipRegister
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

$desktopRoot = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path -LiteralPath (Join-Path $desktopRoot 'pubspec.yaml'))) {
  throw "Cannot locate desktop project root from $PSScriptRoot"
}

$defaultAsset = "ffmpeg-n$Version-latest-win64-lgpl-shared-$Version.zip"
if ([string]::IsNullOrWhiteSpace($Asset)) { $Asset = $defaultAsset }
$releaseBase = 'https://github.com/FFmpeg-Builds/FFmpeg-Builds/releases/download/latest'
$assetUrl = "$releaseBase/$Asset"
$checksumsUrl = "$releaseBase/checksums.sha256"
if (-not [string]::IsNullOrWhiteSpace($MirrorPrefix)) {
  $prefix = $MirrorPrefix.TrimEnd('/') + '/'
  $assetUrl = "$prefix$assetUrl"
  $checksumsUrl = "$prefix$checksumsUrl"
}

if ([string]::IsNullOrWhiteSpace($WorkDir)) {
  $WorkDir = Join-Path $env:LOCALAPPDATA 'Temp\deveco\ffmpeg-component'
}
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

if ([string]::IsNullOrWhiteSpace($ZipPath)) {
  $ZipPath = Join-Path $WorkDir $Asset
  if (-not (Test-Path -LiteralPath $ZipPath) -or (Get-Item -LiteralPath $ZipPath).Length -eq 0) {
    Write-Host "Downloading $assetUrl"
    Invoke-WebRequest -Uri $assetUrl -OutFile $ZipPath -UseBasicParsing
  }
}
if (-not (Test-Path -LiteralPath $ZipPath)) {
  throw "Zip not found: $ZipPath"
}
$ZipPath = (Resolve-Path -LiteralPath $ZipPath).Path
$zipItem = Get-Item -LiteralPath $ZipPath
$sha256 = (Get-FileHash -LiteralPath $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Host "Zip   : $ZipPath"
Write-Host "Size  : $($zipItem.Length) bytes ($([math]::Round($zipItem.Length / 1MB, 1)) MiB)"
Write-Host "SHA256: $sha256"

if (-not $SkipChecksum) {
  if ([string]::IsNullOrWhiteSpace($ChecksumsPath)) {
    $ChecksumsPath = Join-Path $WorkDir 'checksums.sha256'
    if (-not (Test-Path -LiteralPath $ChecksumsPath)) {
      Write-Host "Downloading $checksumsUrl"
      Invoke-WebRequest -Uri $checksumsUrl -OutFile $ChecksumsPath -UseBasicParsing
    }
  }
  $expected = $null
  foreach ($line in Get-Content -LiteralPath $ChecksumsPath) {
    if ($line -match "^\s*([0-9a-fA-F]{64})\s+\*?(.+?)\s*$") {
      if ([System.IO.Path]::GetFileName($Matches[2]) -eq [System.IO.Path]::GetFileName($ZipPath)) {
        $expected = $Matches[1].ToLowerInvariant()
        break
      }
    }
  }
  if (-not $expected) {
    throw "No checksum entry for $([System.IO.Path]::GetFileName($ZipPath)) in $ChecksumsPath"
  }
  if ($expected -ne $sha256) {
    throw "SHA256 mismatch: expected $expected, got $sha256"
  }
  Write-Host "Checksum OK against $ChecksumsPath"
}

$probeLeaf = $Executable.Replace('ffmpeg', 'ffprobe')
$archive = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
try {
  $entries = @{}
  foreach ($entry in $archive.Entries) {
    $name = $entry.FullName.Replace('\', '/').TrimStart('/')
    $entries[$name] = $true
  }
  if ([string]::IsNullOrWhiteSpace($UnpackRoot)) {
    $matched = $null
    foreach ($name in $entries.Keys) {
      if ($name -eq $Executable) {
        $matched = $name
        $UnpackRoot = ''
        break
      }
      if ($name.EndsWith("/$Executable")) {
        $matched = $name
        $UnpackRoot = $name.Substring(0, $name.Length - $Executable.Length - 1)
        break
      }
    }
    if (-not $matched) {
      throw "Archive has no entry ending with '$Executable'. Rebuild/repack the zip or pass -Executable."
    }
  }
  $ffmpegEntryName = if ([string]::IsNullOrWhiteSpace($UnpackRoot)) { $Executable } else { "$UnpackRoot/$Executable" }
  $ffprobeEntryName = if ([string]::IsNullOrWhiteSpace($UnpackRoot)) { $probeLeaf } else { "$UnpackRoot/$probeLeaf" }
  if (-not $entries.ContainsKey($ffmpegEntryName)) {
    throw "Archive has no entry '$ffmpegEntryName' (unpackRoot='$UnpackRoot')."
  }
  if (-not $entries.ContainsKey($ffprobeEntryName)) {
    throw "Archive has no ffprobe entry '$ffprobeEntryName' next to '$ffmpegEntryName'."
  }
} finally {
  $archive.Dispose()
}

$extractDir = Join-Path $WorkDir 'extract'
if (Test-Path -LiteralPath $extractDir) {
  Remove-Item -LiteralPath $extractDir -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $extractDir | Out-Null
Write-Host "Extracting to $extractDir"
Expand-Archive -LiteralPath $ZipPath -DestinationPath $extractDir -Force
$ffmpegExe = Join-Path $extractDir ($UnpackRoot.Replace('/', '\'))
$ffmpegExe = Join-Path $ffmpegExe ($Executable.Replace('/', '\'))
if (-not (Test-Path -LiteralPath $ffmpegExe)) {
  throw "Extracted ffmpeg not found: $ffmpegExe"
}
$ffprobeExe = Join-Path (Split-Path -Parent $ffmpegExe) 'ffprobe.exe'
if (-not (Test-Path -LiteralPath $ffprobeExe)) {
  throw "Extracted ffprobe not found: $ffprobeExe"
}

$versionOutput = (& $ffmpegExe -version 2>&1 | Out-String)
if ($LASTEXITCODE -ne 0) {
  throw "ffmpeg -version failed with exit code $LASTEXITCODE"
}
$versionLine = ($versionOutput -split "`r?`n" | Select-Object -First 1)
Write-Host "ffmpeg: $versionLine"
if ($versionOutput -match '--enable-gpl' -or $versionOutput -match '--enable-nonfree') {
  throw "Artifact is not an LGPL build (--enable-gpl / --enable-nonfree found); aborting."
}
& $ffprobeExe -version > $null
if ($LASTEXITCODE -ne 0) {
  throw "ffprobe -version failed with exit code $LASTEXITCODE"
}

$encoders = (& $ffmpegExe -hide_banner -encoders 2>&1 | Out-String)
if ($encoders -match '(?m)\s(libx264|libx265|libxvid)\s') {
  throw "Artifact contains GPL codecs (libx264/libx265/libxvid); aborting."
}
$interesting = @(
  'libopenh264', 'libkvazaar', 'libvpx-vp9', 'libsvtav1', 'libaom-av1',
  'h264_nvenc', 'h264_qsv', 'h264_amf', 'h264_videotoolbox',
  'hevc_nvenc', 'hevc_qsv', 'hevc_amf', 'hevc_videotoolbox',
  'libmp3lame', 'aac', 'libopus', 'libvorbis'
)
$found = @()
foreach ($name in $interesting) {
  if ($encoders -match "(?m)\s$([regex]::Escape($name))\s") { $found += $name }
}
Write-Host "Encoders: $($found -join ', ')"

Write-Host ''
Write-Host '--- registration inputs ---'
Write-Host "id         : ffmpeg"
Write-Host "version    : $Version"
Write-Host "platform   : windows / x64"
Write-Host "unpackRoot : $UnpackRoot"
Write-Host "executable : $Executable"
Write-Host "sha256     : $sha256"
Write-Host "size       : $($zipItem.Length)"

if ($SkipRegister -or [string]::IsNullOrWhiteSpace($Url)) {
  Write-Host ''
  Write-Host 'Upload the zip to R2/COS, then rerun with -Url <https://...> (and optional -Mirrors) to register and rebuild snapshot.'
  exit 0
}

$registerArgs = @(
  'run', 'tool/apps/register_component.dart',
  '--id', 'ffmpeg',
  '--version', $Version,
  '--platform', 'windows',
  '--arch', 'x64',
  '--zip', $ZipPath,
  '--url', $Url,
  '--executable', $Executable
)
if (-not [string]::IsNullOrWhiteSpace($UnpackRoot)) {
  $registerArgs += @('--unpackRoot', $UnpackRoot)
}
if (-not [string]::IsNullOrWhiteSpace($Mirrors)) {
  $registerArgs += @('--mirrors', $Mirrors)
}
Push-Location $desktopRoot
try {
  Write-Host ''
  Write-Host 'Registering component artifact...'
  & dart @registerArgs
  if ($LASTEXITCODE -ne 0) { throw "register_component.dart failed ($LASTEXITCODE)" }
  & dart run tool/apps/build_snapshot.dart
  if ($LASTEXITCODE -ne 0) { throw "build_snapshot.dart failed ($LASTEXITCODE)" }
  & dart run tool/apps/build_snapshot.dart --check
  if ($LASTEXITCODE -ne 0) { throw "build_snapshot.dart --check failed ($LASTEXITCODE)" }
} finally {
  Pop-Location
}
Write-Host ''
Write-Host 'Done: ffmpeg component artifact registered and snapshot rebuilt.'
