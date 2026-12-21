$ErrorActionPreference = 'Continue'

Write-Host 'Stopping Explorer...'
Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 900

$cacheDir = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Explorer'
Get-ChildItem -LiteralPath $cacheDir -Filter 'iconcache_*.db' -ErrorAction SilentlyContinue |
    Remove-Item -Force -ErrorAction SilentlyContinue
Get-ChildItem -LiteralPath $cacheDir -Filter 'thumbcache_*.db' -ErrorAction SilentlyContinue |
    Remove-Item -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath (Join-Path $env:LOCALAPPDATA 'IconCache.db') -Force -ErrorAction SilentlyContinue

Start-Process explorer.exe
Write-Host 'Icon cache cleared.'
Write-Host 'If the taskbar icon is still stale, unpin the app and pin it again.'
