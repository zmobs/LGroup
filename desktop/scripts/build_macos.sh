#!/usr/bin/env bash
# 一键构建 macOS 分身端。Mac 上日常只需要分身，主力端在 Windows。
# 默认构建 release 产物到 dist/macos/release/DoBuilder Agent.app，不碰 /Applications。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

APP_NAME="DoBuilder Agent"
BUNDLE_ID="com.dobuilder.agent"
MODE="release"
INSTALL=0
OPEN_AFTER_INSTALL=1
RESTART=1
WAS_RUNNING=0
RUNNING_PATH=""
FLUTTER_BIN="${FLUTTER_BIN:-}"
USE_RELEASE=1
REUSE_HIT=0
SERVICE_LABEL="com.dobuilder.agent.keepalive"
SERVICE_PLIST="$HOME/Library/LaunchAgents/$SERVICE_LABEL.plist"
SERVICE_SUSPENDED=0

usage() {
  cat <<'EOF'
用法: bash scripts/build_macos.sh [选项]

默认：构建 release 版分身到 dist/macos/release/DoBuilder Agent.app，不安装。

选项:
  --debug           构建 debug 版（更快，产物在 dist/macos/debug/）
  --release         构建 release 版（默认）
  --install         构建后安装到 /Applications（旧版备份为 *.app.bak）
  --no-open         --install 时不自动打开分身
  --no-restart      构建前若有分身在运行，构建后不自动从新产物重启
  --no-release      不尝试从 GitHub Release 复用产物（强制本地构建）
  --flutter <path>  指定 flutter 可执行文件（默认自动查找）
  -h, --help        显示本帮助

产物复用（默认开启）：按当前 commit SHA 从 GitHub Release 拉取已构建产物，
校验通过后直接使用，跳过 flutter build；未配置 token 或未命中时自动回退本地构建，
本地构建成功后会按 SHA 上传，供其他机器复用。可用 --no-release 关闭。

示例:
  bash scripts/build_macos.sh
  bash scripts/build_macos.sh --debug
  bash scripts/build_macos.sh --install
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug) MODE="debug"; shift ;;
    --release) MODE="release"; shift ;;
    --install) INSTALL=1; shift ;;
    --no-open) OPEN_AFTER_INSTALL=0; shift ;;
    --no-restart) RESTART=0; shift ;;
    --no-release) USE_RELEASE=0; shift ;;
    --flutter)
      [[ $# -ge 2 ]] || { echo "错误：--flutter 需要一个路径" >&2; exit 1; }
      FLUTTER_BIN="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "错误：未知参数 $1" >&2; usage; exit 1 ;;
  esac
done

log() { printf '==> %s\n' "$*"; }

# 分身进程命令行里带自己的 app 包路径，用它区分主力端并反推 bundle 路径。
bundle_path_from_pid() {
  local pid="$1" cmd
  cmd="$(ps -p "$pid" -o command= 2>/dev/null)" || return 1
  case "$cmd" in
    *"DoBuilder Agent.app/Contents/MacOS/DoBuilder"*)
      local prefix="${cmd%%DoBuilder Agent.app/Contents/MacOS/DoBuilder*}"
      printf '%s\n' "${prefix}DoBuilder Agent.app"
      ;;
  esac
}

# 构建前若分身正在运行，先优雅退出。避免替换 dist 里的同一路径时碰到运行中的 bundle。
detect_and_quit_agent() {
  local pids pid path
  pids="$(pgrep -f 'DoBuilder Agent.app/Contents/MacOS/DoBuilder' 2>/dev/null || true)"
  [[ -n "$pids" ]] || return 1

  for pid in $pids; do
    path="$(bundle_path_from_pid "$pid" || true)"
    if [[ -n "$path" ]]; then
      RUNNING_PATH="$path"
      break
    fi
  done

  log "检测到分身正在运行${RUNNING_PATH:+：$RUNNING_PATH}，先退出再构建"
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 1 20); do
    pgrep -f 'DoBuilder Agent.app/Contents/MacOS/DoBuilder' >/dev/null 2>&1 || break
    sleep 0.25
  done
  pkill -f 'DoBuilder Agent.app/Contents/MacOS/DoBuilder' >/dev/null 2>&1 || true
  return 0
}

# launchctl unload（含旧版脚本遗留调用）会往 disabled 覆盖库写标记，导致重启后
# RunAtLoad 不生效、daemon 永远不拉起，分身 UI 只能停在「无法连接 daemon」。
# 每次构建显式清掉这个标记；enable 在已启用时是幂等的，不会打扰正在跑的服务。
ensure_agent_service_enabled() {
  [[ -f "$SERVICE_PLIST" ]] || return 0
  launchctl enable "gui/$(id -u)/$SERVICE_LABEL" >/dev/null 2>&1 || true
}

# 构建期间暂停 launchd 常驻服务：否则它在替换 bundle 时可能把旧产物重新拉起。
suspend_agent_service() {
  [[ -f "$SERVICE_PLIST" ]] || return 0
  # 服务已指向无界面 worker 时不应打断它（worker 与 App bundle 无关）。
  service_is_worker && return 0
  local loaded_services
  loaded_services="$(launchctl list 2>/dev/null || true)"
  if grep -q "$SERVICE_LABEL" <<<"$loaded_services"; then
    launchctl unload "$SERVICE_PLIST" >/dev/null 2>&1 || true
    SERVICE_SUSPENDED=1
    log "构建期间暂停分身常驻服务：$SERVICE_LABEL"
  fi
}

resume_agent_service() {
  ensure_agent_service_enabled
  [[ "$SERVICE_SUSPENDED" == 1 ]] || return 0
  # -w 同时清掉 unload 写入的 disabled 覆盖，避免下次开机 RunAtLoad 被跳过。
  launchctl load -w "$SERVICE_PLIST" >/dev/null 2>&1 || true
  log "已恢复分身常驻服务：$SERVICE_LABEL"
}

# 常驻服务可能已从「Flutter 分身」切到「无界面 worker」。
# 判定 worker 模式必须同时满足：plist 指向 worker 且服务确实已加载。
# 若只满足前者（plist 已写好但因会话受限未 bootstrap，worker 其实没在跑），
# 构建时退出分身后又会跳过 open 分身，导致没有任何分身可用。
service_is_worker() {
  [[ -f "$SERVICE_PLIST" ]] && grep -q 'dobuilder-agent' "$SERVICE_PLIST" || return 1
  # 先抓输出再 grep：`launchctl list | grep -q` 在 pipefail 下会因 SIGPIPE 误判为未加载。
  local loaded
  loaded="$(launchctl list 2>/dev/null || true)"
  grep -q "$SERVICE_LABEL" <<<"$loaded"
}

OUT_DIR="$ROOT/dist/macos/$MODE"
DST="$OUT_DIR/$APP_NAME.app"

suspend_agent_service
if detect_and_quit_agent; then
  WAS_RUNNING=1
fi

# 产物复用：按当前 commit SHA 从 GitHub Release 拉取已构建产物。
# 只对 release 生效（上传的是 release 产物）；命中就直接跳过 flutter build。
# fetch 返回非 0 表示未配置 token / 未命中 / 校验失败，一律回退本地构建。
if [[ "$USE_RELEASE" == 1 && "$MODE" == "release" ]]; then
  log "尝试复用远端产物（当前 commit SHA）"
  REUSE_RC=0
  set +e
  bash "$ROOT/scripts/macos_release.sh" fetch --output "$ROOT/dist/macos"
  REUSE_RC=$?
  set -e
  if [[ "$REUSE_RC" == 0 ]]; then
    REUSE_HIT=1
    log "复用成功，跳过本地构建"
  else
    log "复用未命中（退出码 ${REUSE_RC}），回退本地构建"
  fi
fi

if [[ "$REUSE_HIT" == 0 ]]; then
  # 构建与签名交给共享脚本，本机只负责运维（退出旧分身、装包、重启）。
  log "构建 ${APP_NAME}（${MODE}）"
  # 共享脚本用 --release/--debug 开关，MODE 变量值恰好与之对应。
  MODE_ARG="--$MODE"
  BUNDLE_ARGS=(--output "$ROOT/dist/macos" "$MODE_ARG")
  if [[ -n "$FLUTTER_BIN" ]]; then
    BUNDLE_ARGS+=(--flutter "$FLUTTER_BIN")
  fi
  bash "$ROOT/scripts/build_macos_bundle.sh" "${BUNDLE_ARGS[@]}"

  # 本地构建成功后上传，供同一 commit 的其他机器复用。上传失败不影响本次产物。
  # 退出码 3 = 未配置 token 的主动跳过，不算失败。
  if [[ "$USE_RELEASE" == 1 && "$MODE" == "release" ]]; then
    log "上传本次产物到 Release"
    UPLOAD_RC=0
    set +e
    bash "$ROOT/scripts/macos_release.sh" upload --output "$ROOT/dist/macos"
    UPLOAD_RC=$?
    set -e
    if [[ "$UPLOAD_RC" == 3 ]]; then
      log "未配置 token，跳过上传（产物已在本地，配置后可复用）"
    elif [[ "$UPLOAD_RC" != 0 ]]; then
      log "上传失败（退出码 ${UPLOAD_RC}），不影响本地产物，下次可重试"
    fi
  fi
fi

if [[ "$INSTALL" == 1 ]]; then
  TARGET="/Applications/$APP_NAME.app"
  log "安装 ${TARGET}（${BUNDLE_ID}）"

  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 1 20); do
    pgrep -f "$TARGET/Contents/MacOS/DoBuilder" >/dev/null 2>&1 || break
    sleep 0.25
  done
  pkill -f "$TARGET/Contents/MacOS/DoBuilder" >/dev/null 2>&1 || true

  if [[ -d "$TARGET" ]]; then
    rm -rf "${TARGET}.bak"
    mv "$TARGET" "${TARGET}.bak"
    log "旧版已备份到 ${TARGET}.bak"
  fi
  ditto "$DST" "$TARGET"

  if [[ "$OPEN_AFTER_INSTALL" == 1 ]] && ! service_is_worker; then
    open "$TARGET"
  fi
elif [[ "$WAS_RUNNING" == 1 && "$RESTART" == 1 && "$SERVICE_SUSPENDED" == 0 ]] && ! service_is_worker; then
  # 没装到 /Applications 时，直接从刚构建出的新产物重启，保证跑的是新代码。
  # 装了常驻服务时交给 launchd 在 resume_agent_service 里拉起，避免双开。
  # 常驻服务已切到 worker 时不再 open 分身，否则会和 worker 抢同一终端名额。
  log "重新启动分身（新产物）：$DST"
  open "$DST"
fi

resume_agent_service

log "完成。产物清单：$OUT_DIR/.manifest"
