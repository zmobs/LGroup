#!/usr/bin/env bash
# macOS 本地安装：构建 release 并替换 /Applications 下的 DoBuilder。
# 只替换程序本体，用户数据保留在 ~/Library/Application Support/DoBuilder。
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="DoBuilder"
SOURCE_APP="build/macos/Build/Products/Release/${APP_NAME}.app"
TARGET_APP="/Applications/${APP_NAME}.app"
DATA_DIR="${HOME}/Library/Application Support/${APP_NAME}"

log() { printf '==> %s\n' "$*"; }

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "此脚本只能在 macOS 上运行。" >&2
  exit 1
fi

log "flutter pub get"
flutter pub get

log "flutter build macos --release"
flutter build macos --release

if [[ ! -d "$SOURCE_APP" ]]; then
  echo "构建产物不存在：$SOURCE_APP" >&2
  exit 1
fi

if pgrep -x "$APP_NAME" >/dev/null; then
  log "退出正在运行的 ${APP_NAME}"
  osascript -e "tell application \"${APP_NAME}\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 1 20); do
    pgrep -x "$APP_NAME" >/dev/null || break
    sleep 0.25
  done
  pkill -x "$APP_NAME" >/dev/null 2>&1 || true
fi

log "安装到 ${TARGET_APP}"
rm -rf "$TARGET_APP"
ditto "$SOURCE_APP" "$TARGET_APP"

# Dart 代码在 App.framework 里，增量的纯 Dart 改动不会重链主可执行文件；
# 给它打上当前时间，关于框显示的构建时间才是本次构建。
touch "$TARGET_APP/Contents/MacOS/${APP_NAME}"

open "$TARGET_APP"
log "完成。数据保留在：${DATA_DIR}"
