#!/usr/bin/env bash
# 安装 macOS 窄权限电源 helper（/usr/local/libexec/dobuilder-power）。
#
# 背景：分身执行 system.power 的 shutdown/restart 时，macOS 回退路径靠
# osascript 通知 System Events，需要「自动化」TCC 授权；无人值守的 mac mini
# 上没人点授权框，必然被权限违例 -10004 拒绝。装了本 helper 后，
# SystemPowerController 检测到该路径存在，改走 `sudo -n helper ...`，
# 完全绕开 AppleScript / TCC。分身无需重新编译。
#
# 安全性：
#   - helper 由 root:wheel 拥有、0755，普通用户无法改写；
#   - helper 只接受 shutdown|restart + 5~600 的整数秒，白名单严格校验；
#   - sudoers 只放行这一个固定脚本 + 固定参数形状，NOPASSWD 仅限这些命令；
#   - 关机在后台延迟执行，helper 立即返回真实退出码，不会被调用方 15s 超时打断。
#
# 用法：
#   sudo bash scripts/install_power_helper_macos.sh              # 安装/更新
#   sudo bash scripts/install_power_helper_macos.sh --uninstall   # 卸载
#   sudo bash scripts/install_power_helper_macos.sh --status      # 查看状态
set -euo pipefail

HELPER="/usr/local/libexec/dobuilder-power"
SUDOERS="/etc/sudoers.d/dobuilder-power"
MODE="install"

usage() {
  cat <<'EOF'
用法: sudo bash scripts/install_power_helper_macos.sh [选项]

选项:
  （无）       安装/更新 helper 与 sudoers 规则
  --uninstall  卸载 helper 与 sudoers 规则
  --status     查看安装状态与免密自检结果
  -h, --help   显示本帮助

安装后，DoBuilder 分身执行关机/重启会改走 sudo -n，不再依赖 System Events
的「自动化」TCC 授权。--status 会实测 sudo -n 链路（只读，不会关机）。
EOF
}

for arg in "$@"; do
  case "$arg" in
    --uninstall) MODE="uninstall" ;;
    --status) MODE="status" ;;
    -h|--help) usage; exit 0 ;;
    \#*) break ;;  # 容忍粘贴命令时带入的行尾注释（如 "$0 # 安装"）
    *) echo "未知参数：$arg" >&2; usage >&2; exit 2 ;;
  esac
done

log() { printf '==> %s\n' "$*"; }

if [[ "$(id -u)" -ne 0 ]]; then
  echo "请用 sudo 运行：sudo bash $0 $*" >&2
  exit 1
fi

uninstall() {
  log "卸载 $HELPER 与 $SUDOERS"
  rm -f "$HELPER" "$SUDOERS"
  log "完成。此后分身会回退到 AppleScript 路径（需要 TCC 自动化授权）"
}

status() {
  log "helper：$HELPER"
  if [[ -f "$HELPER" ]]; then
    ls -l "$HELPER"
  else
    echo "  未安装"
  fi
  log "sudoers：$SUDOERS"
  if [[ -f "$SUDOERS" ]]; then
    ls -l "$SUDOERS"
    /usr/sbin/visudo -cf "$SUDOERS" || true
  else
    echo "  未安装"
  fi
  log "免密自检（sudo -n + helper --check，只读不关机）"
  if [[ -x "$HELPER" ]]; then
    /usr/bin/sudo -n "$HELPER" --check shutdown 5 || {
      echo "  sudo -n 自检失败：当前 sudoers 未放行，或 visudo 规则未生效" >&2
      return 1
    }
  else
    echo "  helper 不可执行，跳过" >&2
    return 1
  fi
}

install_helper() {
  log "写入 helper：$HELPER"
  /bin/mkdir -p "$(dirname "$HELPER")"
  /usr/bin/tee "$HELPER" >/dev/null <<'HELPER_EOF'
#!/bin/bash
# DoBuilder 窄权限电源 helper。仅接受 shutdown|restart + 5~600 秒。
# 由 root:wheel 拥有，普通用户不可改写；参数白名单严格校验，无 eval、无注入面。
set -euo pipefail

usage() { echo "usage: dobuilder-power [--check] {shutdown|restart} <seconds:5-600>" >&2; exit 2; }

CHECK=0
if [[ "${1:-}" == "--check" ]]; then CHECK=1; shift; fi

[[ $# -eq 2 ]] || usage
ACTION="$1"
SEC="$2"

case "$ACTION" in
  shutdown) FLAG="-h" ;;
  restart)  FLAG="-r" ;;
  *) usage ;;
esac

[[ "$SEC" =~ ^[0-9]+$ ]] || usage
(( 10#$SEC >= 5 && 10#$SEC <= 600 )) || usage

# 只有 root 能真正排期/自检（正常由 sudo 提权调用）。
[[ "$(id -u)" -eq 0 ]] || { echo "helper 需要 root（由 sudo 调用）" >&2; exit 1; }

# --check：只读自检，校验参数与 root 身份后返回，不排期、不关机。
# 供 --status 端到端验证 sudo -n 链路（连 sudoers 规则一起测）。
if [[ "$CHECK" -eq 1 ]]; then
  echo "OK: $ACTION in ${SEC}s (check only)"
  exit 0
fi

/usr/bin/logger -t dobuilder-power "scheduled $ACTION in ${SEC}s"
# 后台延迟执行，立即返回 0，让调用方拿到真实退出码；
# 参数经位置参数传递（bash -c 的 $1/$2），不做字符串拼接，无注入面。
/usr/bin/nohup /bin/bash -c '
  sleep "$1"
  /sbin/shutdown "$2" now "DoBuilder 远程电源操作"
' dobuilder-power "$SEC" "$FLAG" >/dev/null 2>&1 &
echo "scheduled $ACTION in ${SEC}s"
exit 0
HELPER_EOF
  /usr/sbin/chown root:wheel "$HELPER"
  /bin/chmod 0755 "$HELPER"

  log "写入 sudoers：$SUDOERS"
  /usr/bin/tee "$SUDOERS" >/dev/null <<'SUDOERS_EOF'
# DoBuilder 电源 helper：仅放行固定脚本 + 固定参数形状，NOPASSWD 只作用于这些命令。
# 由 scripts/install_power_helper_macos.sh 生成，请勿手改。
Cmnd_Alias DOBUILDER_POWER = /usr/local/libexec/dobuilder-power shutdown [0-9]*, \
    /usr/local/libexec/dobuilder-power restart [0-9]*, \
    /usr/local/libexec/dobuilder-power --check shutdown [0-9]*, \
    /usr/local/libexec/dobuilder-power --check restart [0-9]*
ALL ALL=(root) NOPASSWD: DOBUILDER_POWER
SUDOERS_EOF
  /usr/sbin/chown root:wheel "$SUDOERS"
  /bin/chmod 0440 "$SUDOERS"

  log "校验 sudoers 语法"
  /usr/sbin/visudo -cf "$SUDOERS"

  log "自检：直接校验 helper 参数（只读）"
  "$HELPER" --check shutdown 5

  log "完成。分身现在会走 sudo -n helper，不再依赖 System Events 的自动化授权"
}

case "$MODE" in
  uninstall) uninstall ;;
  status) status ;;
  install) install_helper ;;
esac
