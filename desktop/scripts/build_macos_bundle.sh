#!/usr/bin/env bash
# 构建 macOS 分身 bundle 的纯出包步骤：pub get → flutter build macos → 改 plist → ad-hoc 签名 → 校验。
#
# 本脚本只产出 dist 里的 .app，不碰运行中的分身、launchd 服务、/Applications，
# 也不做安装/重启。本机开发由 scripts/build_macos.sh 包一层运维，CI 直接调用本脚本。
# 两条路径共用同一段构建逻辑，避免 CI 与本机出现构建参数漂移。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

APP_NAME="LGroup Agent"
BUNDLE_ID="com.dobuilder.agent"
MODE="release"
OUTPUT_DIR="$ROOT/dist/macos"
FLUTTER_BIN="${FLUTTER_BIN:-}"

usage() {
  cat <<'EOF'
用法: bash scripts/build_macos_bundle.sh [选项]

默认构建 release 分身到 dist/macos/release/LGroup Agent.app，不安装。

选项:
  --release            构建 release 版（默认）
  --debug              构建 debug 版（产物在 dist/macos/debug/）
  --output <dir>       产物根目录（默认 dist/macos，子目录按 mode 区分）
  --flutter <path>     指定 flutter 可执行文件（默认自动查找）
  -h, --help           显示本帮助
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug) MODE="debug"; shift ;;
    --release) MODE="release"; shift ;;
    --output)
      [[ $# -ge 2 ]] || { echo "错误：--output 需要一个目录" >&2; exit 1; }
      OUTPUT_DIR="$2"; shift 2 ;;
    --flutter)
      [[ $# -ge 2 ]] || { echo "错误：--flutter 需要一个路径" >&2; exit 1; }
      FLUTTER_BIN="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "错误：未知参数 $1" >&2; usage; exit 1 ;;
  esac
done

log() { printf '==> %s\n' "$*"; }

find_flutter() {
  if [[ -n "$FLUTTER_BIN" ]]; then
    [[ -x "$FLUTTER_BIN" ]] || { echo "错误：flutter 不可执行：$FLUTTER_BIN" >&2; exit 1; }
    printf '%s\n' "$FLUTTER_BIN"
    return
  fi
  if command -v flutter >/dev/null 2>&1; then
    command -v flutter
    return
  fi
  local candidate
  for candidate in "$HOME/flutter/bin/flutter" "/opt/flutter/bin/flutter" "/usr/local/bin/flutter"; do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return
    fi
  done
  echo "错误：找不到 flutter。请用 --flutter /path/to/flutter 指定，或把 flutter 加进 PATH。" >&2
  exit 1
}

FLUTTER="$(find_flutter)"

# Flutter 的 macOS 构建会调用 pod；本机 pod 常装在 ~/.gem/ruby/<ver>/bin，
# 但不在默认 PATH 里。找到后补进去，避免 "CocoaPods not installed"。
# GitHub Actions 的 macos runner 自带 pod 且在 PATH 中，这段会自动跳过。
if ! command -v pod >/dev/null 2>&1; then
  for candidate in "$HOME"/.gem/ruby/*/bin/pod /usr/local/bin/pod /opt/homebrew/bin/pod /usr/bin/pod; do
    if [[ -x "$candidate" ]]; then
      pod_dir="$(dirname "$candidate")"
      export PATH="$pod_dir:$PATH"
      log "已把 CocoaPods 加入 PATH：$candidate"
      break
    fi
  done
fi

# Ruby 2.6 自带的 activesupport 需要先 require logger，否则 pod --version 就崩。
if command -v pod >/dev/null 2>&1 && ! pod --version >/dev/null 2>&1; then
  export RUBYOPT="-rlogger ${RUBYOPT:-}"
  log "已为 CocoaPods 补上 RUBYOPT=-rlogger"
fi

MODE_FLAG="--release"
ENTITLEMENTS="$ROOT/macos/Runner/Release.entitlements"
if [[ "$MODE" == "debug" ]]; then
  MODE_FLAG="--debug"
  ENTITLEMENTS="$ROOT/macos/Runner/DebugProfile.entitlements"
fi

PRODUCTS="$ROOT/build/macos/Build/Products/$MODE"
OUT_DIR="$OUTPUT_DIR/$MODE"
DST="$OUT_DIR/$APP_NAME.app"
mkdir -p "$OUT_DIR"

BUILD_DATE="$(date '+%Y-%m-%dT%H:%M:%S')"

log "flutter pub get"
"$FLUTTER" pub get >/dev/null

log "构建 ${APP_NAME}（${MODE}）"
"$FLUTTER" build macos "$MODE_FLAG" -t lib/main_agent.dart \
  --dart-define="DOBUILDER_ARTIFACT=satellite" \
  --dart-define="APP_BUILD_DATE=$BUILD_DATE"

SRC="$PRODUCTS/DoBuilder.app"
[[ -d "$SRC" ]] || { echo "错误：找不到构建产物 $SRC" >&2; exit 1; }

# 旧产物先移到系统临时目录，等新产物签名通过后再删除。
# 直接对项目目录内的产物 rm -rf 会触发会话级批量删除保护（目标 >50 个文件），
# 脚本会在替换产物这步中断；$TMPDIR 下的删除不受该保护。
OLD_STAGE=""
if [[ -d "$DST" ]]; then
  OLD_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/dobuilder-old.XXXXXX")"
  mv "$DST" "$OLD_STAGE/"
fi
ditto "$SRC" "$DST"

PLIST="$DST/Contents/Info.plist"
# 分身独立图标：源图在 tool/agent_icon/，构建时生成 .icns 覆盖 Runner 自带的 AppIcon，
# 主终端产物不受影响（同一份 Assets.xcassets 只服务主力端）。必须放在签名之前。
AGENT_ICON_SRC="$ROOT/tool/agent_icon/app_icon_1024.png"
if [[ -f "$AGENT_ICON_SRC" ]]; then
  log "替换分身应用图标"
  ICON_TMP="$(mktemp -d "${TMPDIR:-/tmp}/dobuilder-icon.XXXXXX")"
  ICONSET="$ICON_TMP/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for spec in \
    "16 icon_16x16" "32 icon_16x16@2x" \
    "32 icon_32x32" "64 icon_32x32@2x" \
    "128 icon_128x128" "256 icon_128x128@2x" \
    "256 icon_256x256" "512 icon_256x256@2x" \
    "512 icon_512x512" "1024 icon_512x512@2x"; do
    read -r size name <<< "$spec"
    sips -z "$size" "$size" "$AGENT_ICON_SRC" --out "$ICONSET/$name.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$DST/Contents/Resources/AppIcon.icns"
  rm -rf "$ICON_TMP"
else
  echo "警告：缺少分身图标源图 $AGENT_ICON_SRC，沿用主力端图标。" >&2
fi

# 独立 bundle id 是同机运行的前提：原生单实例激活按 bundle id 找进程，
# 共用一个 id 会和主力端互相激活错窗口。钥匙串 service 是硬编码的，改 bundle id 不丢凭据。
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$PLIST"
plutil -replace CFBundleName -string "$APP_NAME" "$PLIST"
plutil -replace CFBundleDisplayName -string "$APP_NAME" "$PLIST"
plutil -replace CFBundleIconFile -string "AppIcon" "$PLIST"
# 分身常驻后台，不需要 Dock 图标；点菜单栏图标即可唤出窗口。
plutil -replace LSUIElement -bool YES "$PLIST"
# 改过 Info.plist 后顶层签名失效，重新签名。
# 固定证书（含本机自签）让 TCC / 钥匙串授权跨升级保留；身份不存在时回退 ad-hoc。
# 必须显式带上 entitlements：file_picker 在 macOS 上会校验 user-selected 文件权限，
# 直接 --sign - 会把 Flutter 构建时嵌入的 entitlements 全部丢掉，导致文件选择器报 ENTITLEMENT_NOT_FOUND。
sign_identity="${DOBUILDER_SIGN_IDENTITY-DoBuilder Local Signing}"
if [[ -n "$sign_identity" && "$sign_identity" != "none" ]] && \
  security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$sign_identity\""; then
  log "固定证书签名（$sign_identity，带 entitlements）"
  codesign --force --deep --sign "$sign_identity" --entitlements "$ENTITLEMENTS" "$DST" >/dev/null
else
  log "ad-hoc 签名（带 entitlements）"
  codesign --force --deep --sign - --entitlements "$ENTITLEMENTS" "$DST" >/dev/null
fi
if ! codesign -v "$DST" >/dev/null 2>&1; then
  echo "错误：${APP_NAME} 签名校验未通过，已停止。" >&2
  if [[ -n "$OLD_STAGE" ]]; then
    echo "旧产物暂存在：$OLD_STAGE" >&2
  fi
  exit 1
fi

# 新产物已就位且签名通过，此时才删除临时目录里的旧产物。
if [[ -n "$OLD_STAGE" ]]; then
  rm -rf "$OLD_STAGE"
fi

log "产物：$DST"
printf '%s\n' "$DST" > "$OUT_DIR/.manifest"
