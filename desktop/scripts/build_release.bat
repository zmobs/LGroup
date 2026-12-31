@echo off
setlocal EnableExtensions

cd /d "%~dp0.."
set "PROJECT_ROOT=%CD%"

set "PACKAGE_NAME=LGroup-release"
set "BUILD_DIR=%PROJECT_ROOT%\build\windows\x64\runner\Release"
set "DIST_ROOT=%PROJECT_ROOT%\dist"
set "PACKAGE_DIR=%DIST_ROOT%\%PACKAGE_NAME%"
set "ZIP_PATH=%DIST_ROOT%\%PACKAGE_NAME%.zip"

echo === LGroup release build ===
echo Project: %PROJECT_ROOT%

rem CMakeCache.txt stores absolute paths: after the repo folder moves the cache
rem points at the old path and the build fails with "directory ... is different".
rem Self-check here and drop the stale cache before building.
rem Keep this .bat pure ASCII: cmd.exe parses it in the OEM code page (CP936 on
rem zh-CN Windows) and UTF-8 Chinese bytes can swallow the line break.

set "PROJECT_FWD=%PROJECT_ROOT:\=/%"
if exist "%PROJECT_ROOT%\build\windows\x64\CMakeCache.txt" (
    findstr /C:"%PROJECT_FWD%" "%PROJECT_ROOT%\build\windows\x64\CMakeCache.txt" >nul 2>nul
    if errorlevel 1 (
        echo Stale CMake cache from another path, cleaning build\windows\x64
        rmdir /s /q "%PROJECT_ROOT%\build\windows\x64"
    )
)

call flutter pub get
if errorlevel 1 goto :error

powershell -NoProfile -ExecutionPolicy Bypass -File "%PROJECT_ROOT%\scripts\generate_build_info.ps1"
if errorlevel 1 goto :error

rem The desktop app auto-launches lgroup-hub and speaks the same control endpoint
rem protocol, so a stale hub binary makes it show "hub not running" (404 on
rem /v1/events). Stop any running hub (it locks dist\hub\bin\lgroup-hub.exe) and
rem rebuild it from the same source as the app, then bundle it with the package.
taskkill /F /IM lgroup-hub.exe >nul 2>nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%PROJECT_ROOT%\scripts\build_hub_cli.ps1"
if errorlevel 1 goto :error
if not exist "%PROJECT_ROOT%\dist\hub\bin\lgroup-hub.exe" (
    echo Hub build output not found: %PROJECT_ROOT%\dist\hub\bin\lgroup-hub.exe
    goto :error
)

rem Build date is read at runtime from the executable mtime (packaging keeps
rem timestamps). Never pass a changing --dart-define: it makes flutter's build
rem cache unreusable and keeps growing it.
rem Native plugins require the market public key compiled into the client.
rem The key is public; pass it via environment so every build stays verifiable.
set "PLUGIN_DEFINES="
if not defined DOBUILDER_PLUGIN_MARKET_PUBLIC_KEY if exist "%USERPROFILE%\.config\dobuilder\plugin_public_key" set /p DOBUILDER_PLUGIN_MARKET_PUBLIC_KEY=<"%USERPROFILE%\.config\dobuilder\plugin_public_key"
if defined DOBUILDER_PLUGIN_MARKET_PUBLIC_KEY set "PLUGIN_DEFINES=--dart-define=DOBUILDER_PLUGIN_MARKET_PUBLIC_KEY=%DOBUILDER_PLUGIN_MARKET_PUBLIC_KEY%"
if defined DOBUILDER_PLUGIN_MARKET_KEY_FINGERPRINTS set "PLUGIN_DEFINES=%PLUGIN_DEFINES% --dart-define=DOBUILDER_PLUGIN_MARKET_KEY_FINGERPRINTS=%DOBUILDER_PLUGIN_MARKET_KEY_FINGERPRINTS%"

call flutter build windows --release %PLUGIN_DEFINES%
if errorlevel 1 goto :error

if not exist "%BUILD_DIR%\lgroup.exe" (
    echo Build output not found: %BUILD_DIR%
    goto :error
)

rem Dart code lives in data\app.so, so incremental builds often do not relink
rem the runner exe. Stamp it so the About dialog shows this build's time.
powershell -NoProfile -Command "(Get-Item '%BUILD_DIR%\lgroup.exe').LastWriteTime = Get-Date"
if errorlevel 1 goto :error

set "BACKUP_DIR=%TEMP%\LGroup-release-data"
if exist "%BACKUP_DIR%" rmdir /s /q "%BACKUP_DIR%"
if exist "%PACKAGE_DIR%\data\do_builder.db" (
    mkdir "%BACKUP_DIR%" >nul 2>nul
    copy /y "%PACKAGE_DIR%\data\do_builder.db*" "%BACKUP_DIR%\" >nul
    if errorlevel 1 (
        echo Failed to preserve data. Close LGroup and retry.
        goto :error
    )
)
if exist "%PACKAGE_DIR%\data\diary" (
    robocopy "%PACKAGE_DIR%\data\diary" "%BACKUP_DIR%\diary" /E /NFL /NDL /NJH /NJS /NP >nul
    if errorlevel 8 (
        echo Failed to preserve diary data. Close LGroup and retry.
        goto :error
    )
)

if exist "%PACKAGE_DIR%" rmdir /s /q "%PACKAGE_DIR%"
if exist "%ZIP_PATH%" del /q "%ZIP_PATH%"
mkdir "%PACKAGE_DIR%"
if errorlevel 1 goto :error

robocopy "%BUILD_DIR%" "%PACKAGE_DIR%" /E /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 goto :error

robocopy "%PROJECT_ROOT%\dist\hub" "%PACKAGE_DIR%\hub" /E /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 goto :error

if exist "%PROJECT_ROOT%\config" (
    robocopy "%PROJECT_ROOT%\config" "%PACKAGE_DIR%\config" /E /NFL /NDL /NJH /NJS /NP >nul
    if errorlevel 8 goto :error
)

if exist "%BACKUP_DIR%" (
    robocopy "%BACKUP_DIR%" "%PACKAGE_DIR%\data" /E /NFL /NDL /NJH /NJS /NP >nul
    if errorlevel 8 goto :error
    rmdir /s /q "%BACKUP_DIR%"
)

set "ZIP_STAGE=%TEMP%\LGroup-release-zip"
if exist "%ZIP_STAGE%" rmdir /s /q "%ZIP_STAGE%"
mkdir "%ZIP_STAGE%"
robocopy "%BUILD_DIR%" "%ZIP_STAGE%\%PACKAGE_NAME%" /E /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 goto :error
robocopy "%PROJECT_ROOT%\dist\hub" "%ZIP_STAGE%\%PACKAGE_NAME%\hub" /E /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 goto :error
if exist "%PROJECT_ROOT%\config" (
    robocopy "%PROJECT_ROOT%\config" "%ZIP_STAGE%\%PACKAGE_NAME%\config" /E /NFL /NDL /NJH /NJS /NP >nul
    if errorlevel 8 goto :error
)
if exist "%ZIP_STAGE%\%PACKAGE_NAME%\data\do_builder.db" del /q "%ZIP_STAGE%\%PACKAGE_NAME%\data\do_builder.db*"
if exist "%ZIP_STAGE%\%PACKAGE_NAME%\data\diary" rmdir /s /q "%ZIP_STAGE%\%PACKAGE_NAME%\data\diary"

rem Use the Windows bsdtar explicitly: a GNU tar inherited from Git/MSYS PATH
rem misreads the drive letter ("D:\...") as a remote host.
if exist "%SystemRoot%\System32\tar.exe" (
    "%SystemRoot%\System32\tar.exe" -a -c -f "%ZIP_PATH%" -C "%ZIP_STAGE%" "%PACKAGE_NAME%"
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Compress-Archive -LiteralPath '%ZIP_STAGE%\%PACKAGE_NAME%' -DestinationPath '%ZIP_PATH%' -Force"
)
if errorlevel 1 goto :error
rmdir /s /q "%ZIP_STAGE%"

echo.
echo Release package created:
echo   Folder: %PACKAGE_DIR%
echo   Zip:    %ZIP_PATH%
goto :success

:error
echo.
echo Build failed.
if /i not "%~1"=="--no-pause" pause
exit /b 1

:success
if /i not "%~1"=="--no-pause" pause
exit /b 0
