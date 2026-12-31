#!/usr/bin/env bash
# 在 macOS 上安装 LGroup Hub daemon 二进制与 LaunchAgent（登录自启）。
# 不要用 sudo/root 运行：LaunchAgent 必须装到登录用户的 ~/Library/LaunchAgents。
#
# 用法：
#   bash deploy/macos/install.sh --binary /path/to/dist/hub [选项]
#     --binary DIR       必填，scripts/build_hub_cli.sh 产出的 bin/lib 目录
#     --data-dir DIR     数据目录（默认 ~/Library/Application Support/DoBuilder/data）
#     --install-dir DIR  安装目录（默认 ~/Library/Application Support/LGroupHub）
#     --no-autostart     只复制二进制，不写 launchd
#     --no-start         写 plist 但不 bootstrap
#     --relay-url URL / --relay-token TOKEN  透传给 `lgroup-hub serve`
#     --backup-enabled / --backup-url URL / --backup-token TOKEN / --backup-interval SECONDS
#     --blob-stage-url URL / --blob-stage-token TOKEN / --blob-stage-threshold BYTES
#     --lan-inbound-port PORT / --primary-terminal-id ID
set -euo pipefail

bin_source=""
data_dir="$HOME/Library/Application Support/DoBuilder/data"
install_dir="$HOME/Library/Application Support/LGroupHub"
autostart=1
start_now=1
label="com.dobuilder.hub"
relay_url=""
relay_token=""
backup_enabled=0
backup_url=""
backup_token=""
backup_interval=""
blob_stage_url=""
blob_stage_token=""
blob_stage_threshold=""
lan_inbound_port=""
primary_terminal_id=""

usage() {
  cat <<'EOF'
用法：bash deploy/macos/install.sh --binary <dist/hub 目录> [选项]

  --binary DIR       必填，包含 bin/lgroup-hub 与 lib/ 的产物目录
  --data-dir DIR     数据目录（默认 ~/Library/Application Support/DoBuilder/data）
  --install-dir DIR  安装目录（默认 ~/Library/Application Support/LGroupHub）
  --no-autostart     不安装 LaunchAgent
  --no-start         安装 LaunchAgent 但不立即加载
  --relay-url URL    云端中继地址（ws:// 或 wss://），透传 `serve --relay-url`
  --relay-token T    中继鉴权令牌，透传 `serve --relay-token`
  --backup-enabled   开启可选加密备份，透传 `serve --backup-enabled`
  --backup-url URL   云端备份端点（http:// 或 https://），透传 `serve --backup-url`
  --backup-token T   备份端点鉴权令牌，透传 `serve --backup-token`
  --backup-interval SECONDS 备份周期（正整数），透传 `serve --backup-interval`
  --blob-stage-url URL      R2 临时投递端点，透传 `serve --blob-stage-url`
  --blob-stage-token T      R2 临时投递鉴权令牌，透传 `serve --blob-stage-token`
  --blob-stage-threshold BYTES 临时投递阈值（正整数），透传 `serve --blob-stage-threshold`
  --lan-inbound-port PORT   客户端 LAN 入站端口，透传 `serve --lan-inbound-port`
  --primary-terminal-id ID  首次启动写入主终端 ID，透传 `serve --primary-terminal-id`
  -h, --help         显示本帮助
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --binary) bin_source="${2:-}"; shift 2 ;;
    --data-dir) data_dir="${2:-}"; shift 2 ;;
    --install-dir) install_dir="${2:-}"; shift 2 ;;
    --no-autostart) autostart=0; shift ;;
    --no-start) start_now=0; shift ;;
    --relay-url) relay_url="${2:-}"; shift 2 ;;
    --relay-token) relay_token="${2:-}"; shift 2 ;;
    --backup-enabled) backup_enabled=1; shift ;;
    --backup-url) backup_url="${2:-}"; shift 2 ;;
    --backup-token) backup_token="${2:-}"; shift 2 ;;
    --backup-interval) backup_interval="${2:-}"; shift 2 ;;
    --blob-stage-url) blob_stage_url="${2:-}"; shift 2 ;;
    --blob-stage-token) blob_stage_token="${2:-}"; shift 2 ;;
    --blob-stage-threshold) blob_stage_threshold="${2:-}"; shift 2 ;;
    --lan-inbound-port) lan_inbound_port="${2:-}"; shift 2 ;;
    --primary-terminal-id) primary_terminal_id="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数：$1" >&2; usage >&2; exit 64 ;;
  esac
done

if [[ -n "$relay_url" && ! "$relay_url" =~ ^wss?://.+ ]]; then
  echo "错误：--relay-url 必须是 ws:// 或 wss:// 地址。" >&2
  exit 64
fi
if [[ -n "$backup_url" && ! "$backup_url" =~ ^https?://.+ ]]; then
  echo "错误：--backup-url 必须是 http:// 或 https:// 地址。" >&2
  exit 64
fi
if [[ -n "$blob_stage_url" && ! "$blob_stage_url" =~ ^https?://.+ ]]; then
  echo "错误：--blob-stage-url 必须是 http:// 或 https:// 地址。" >&2
  exit 64
fi
if [[ -n "$backup_interval" && ! "$backup_interval" =~ ^[1-9][0-9]*$ ]]; then
  echo "错误：--backup-interval 必须是正整数。" >&2
  exit 64
fi
if [[ -n "$blob_stage_threshold" && ! "$blob_stage_threshold" =~ ^[1-9][0-9]*$ ]]; then
  echo "错误：--blob-stage-threshold 必须是正整数。" >&2
  exit 64
fi
if [[ -n "$lan_inbound_port" && ! "$lan_inbound_port" =~ ^[0-9]+$ ]]; then
  echo "错误：--lan-inbound-port 必须是合法端口。" >&2
  exit 64
fi

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "错误：这个脚本只能在 macOS 上运行" >&2
  exit 1
fi
if [[ "$(id -u)" -eq 0 ]]; then
  echo "错误：不要用 sudo/root 运行：LaunchAgent 必须装到登录用户 ~/Library/LaunchAgents" >&2
  exit 1
fi
if [[ -z "$bin_source" || ! -f "$bin_source/bin/lgroup-hub" ]]; then
  echo "错误：请用 --binary 指定包含 bin/lgroup-hub 的产物目录（先跑 scripts/build_hub_cli.sh）" >&2
  exit 64
fi

target_bin="$install_dir/bin/lgroup-hub"
target_exe_dir="$install_dir/bin"
target_lib_dir="$install_dir/lib"
plist="$HOME/Library/LaunchAgents/$label.plist"
log_dir="$HOME/Library/Logs/LGroupHub"

mkdir -p "$target_exe_dir" "$target_lib_dir" "$data_dir" "$log_dir" "$HOME/Library/LaunchAgents"

# 停旧实例再覆盖二进制。
if [[ -x "$target_bin" ]]; then
  "$target_bin" shutdown --data-dir "$data_dir" >/dev/null 2>&1 || true
  sleep 0.8
fi
launchctl bootout "gui/$(id -u)/$label" >/dev/null 2>&1 || true
pkill -f "^$target_bin serve" >/dev/null 2>&1 || true

cp "$bin_source/bin/lgroup-hub" "$target_bin"
chmod +x "$target_bin"
if [[ -d "$bin_source/lib" ]]; then
  cp -R "$bin_source/lib/." "$target_lib_dir/"
fi

if [[ "$autostart" -eq 1 ]]; then
  serve_args=(serve --data-dir "$data_dir")
  if [[ -n "$relay_url" ]]; then serve_args+=(--relay-url "$relay_url"); fi
  if [[ -n "$relay_token" ]]; then serve_args+=(--relay-token "$relay_token"); fi
  if [[ "$backup_enabled" == 1 ]]; then serve_args+=(--backup-enabled); fi
  if [[ -n "$backup_url" ]]; then serve_args+=(--backup-url "$backup_url"); fi
  if [[ -n "$backup_token" ]]; then serve_args+=(--backup-token "$backup_token"); fi
  if [[ -n "$backup_interval" ]]; then serve_args+=(--backup-interval "$backup_interval"); fi
  if [[ -n "$blob_stage_url" ]]; then serve_args+=(--blob-stage-url "$blob_stage_url"); fi
  if [[ -n "$blob_stage_token" ]]; then serve_args+=(--blob-stage-token "$blob_stage_token"); fi
  if [[ -n "$blob_stage_threshold" ]]; then serve_args+=(--blob-stage-threshold "$blob_stage_threshold"); fi
  if [[ -n "$lan_inbound_port" ]]; then serve_args+=(--lan-inbound-port "$lan_inbound_port"); fi
  if [[ -n "$primary_terminal_id" ]]; then serve_args+=(--primary-terminal-id "$primary_terminal_id"); fi
  xml_escape() {
    sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
  }
  {
    printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>'
    printf '%s\n' '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    printf '%s\n' '<plist version="1.0">' '<dict>'
    printf '  <key>Label</key>\n  <string>%s</string>\n' "$(printf '%s' "$label" | xml_escape)"
    printf '  <key>ProgramArguments</key>\n  <array>\n'
    printf '    <string>%s</string>\n' "$(printf '%s' "$target_bin" | xml_escape)"
    for arg in "${serve_args[@]}"; do
      printf '    <string>%s</string>\n' "$(printf '%s' "$arg" | xml_escape)"
    done
    printf '  </array>\n'
    printf '  <key>WorkingDirectory</key>\n  <string>%s</string>\n' \
      "$(printf '%s' "$install_dir" | xml_escape)"
    printf '%s\n' '  <key>RunAtLoad</key>' '  <true/>'
    printf '%s\n' '  <key>KeepAlive</key>' '  <true/>'
    printf '%s\n' '  <key>ProcessType</key>' '  <string>Background</string>'
    printf '  <key>StandardOutPath</key>\n  <string>%s</string>\n' \
      "$(printf '%s' "$log_dir/hub.out.log" | xml_escape)"
    printf '  <key>StandardErrorPath</key>\n  <string>%s</string>\n' \
      "$(printf '%s' "$log_dir/hub.err.log" | xml_escape)"
    printf '%s\n' '</dict>' '</plist>'
  } >"$plist"
  echo "已写入 LaunchAgent：$plist"
  if [[ "$start_now" -eq 1 ]]; then
    launchctl bootstrap "gui/$(id -u)" "$plist"
    launchctl enable "gui/$(id -u)/$label"
    sleep 1
    "$target_bin" status --data-dir "$data_dir" >/dev/null
  fi
fi

echo "LGroup Hub 已安装到 $install_dir"
echo "  二进制：$target_bin"
echo "  数据目录：$data_dir"
