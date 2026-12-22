#!/usr/bin/env bash
# 构建 Linux 分身 bundle 的纯出包步骤：pub get → flutter build linux → 归整目录 → tar.gz。
#
# 本脚本只产出 dist 里「解压即用」的目录与压缩包，不碰运行中的分身、systemd
# 服务，也不做安装/重启。CI 直接调用本脚本（见 .github/workflows/build-agents.yml），
# 与本机构建共用同一段逻辑，避免构建参数漂移。
#
# 构建依赖（Ubuntu 22.04+，CI runner 在 job 里手动装）：
#   sudo apt-get install -y clang cmake ninja-build pkg-config libgtk-3-dev
#
# 产物白名单注意：服务端 COMBOS 目前只有 linux/x64/app——arm64 机器也能出包，
# 但上传产物服务器会被白名单拒收（上传脚本报错）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_DIR_NAME="DoBuilder-Agent-Linux"
MODE="release"
OUTPUT_DIR="$ROOT/dist/linux-app"
FLUTTER_BIN="${FLUTTER_BIN:-}"

usage() {
  cat <<'EOF'
用法: bash scripts/build_linux_bundle.sh [--output PATH] [--flutter PATH] [--debug]

  --output PATH   产物输出目录（默认 dist/linux-app）
  --flutter PATH  指定 flutter 可执行文件（默认从 PATH 查找）
  --debug         构建 debug 版（默认 release）
EOF
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --output) OUTPUT_DIR="$(realpath "$2")"; shift 2 ;;
    --flutter) FLUTTER_BIN="$2"; shift 2 ;;
    --release) MODE="release"; shift ;;
    --debug) MODE="debug"; shift ;;
    -h|--help) usage ;;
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

MODE_FLAG="--release"
if [[ "$MODE" == "debug" ]]; then
  MODE_FLAG="--debug"
fi

log "flutter pub get"
"$FLUTTER" pub get >/dev/null

# 与 mac 出包同一套产物标记：satellite 产物走 main_agent 入口，构建日期进版本巡检。
BUILD_DATE="$(date '+%Y-%m-%dT%H:%M:%S')"
log "构建 ${APP_DIR_NAME}（${MODE}）"
"$FLUTTER" build linux "$MODE_FLAG" -t lib/main_agent.dart \
  --dart-define="DOBUILDER_ARTIFACT=satellite" \
  --dart-define="APP_BUILD_DATE=$BUILD_DATE"

ARCH="$(uname -m)"
case "$ARCH" in
  x86_64) ARCH_DIR="x64" ;;
  aarch64) ARCH_DIR="arm64" ;;
  *) echo "错误：不支持的 CPU 架构：$ARCH" >&2; exit 1 ;;
esac

SRC="$ROOT/build/linux/$ARCH_DIR/$MODE/bundle"
[[ -d "$SRC" ]] || { echo "错误：找不到构建产物 $SRC" >&2; exit 1; }

OUT_DIR="$OUTPUT_DIR/$MODE"
DST="$OUT_DIR/$APP_DIR_NAME"
mkdir -p "$OUT_DIR"
rm -rf "$DST"
cp -a "$SRC" "$DST"

TARBALL="$OUT_DIR/DoBuilder-Agent-linux-app-$ARCH_DIR.tar.gz"
tar -czf "$TARBALL" -C "$OUT_DIR" "$APP_DIR_NAME"

log "产物目录：$DST"
log "压缩包：$TARBALL"
printf '%s\n' "$DST" > "$OUT_DIR/.manifest"
printf '%s\n' "$TARBALL" >> "$OUT_DIR/.manifest"
