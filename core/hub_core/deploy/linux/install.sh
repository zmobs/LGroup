#!/usr/bin/env bash
# 在 Linux 上安装 LGroup Hub daemon 二进制与 systemd --user 单元（登录自启）。
#
# 用法：
#   bash deploy/linux/install.sh --binary /path/to/dist/hub [选项]
#     --binary DIR       必填，scripts/build_hub_cli.sh 产出的 bin/lib 目录
#     --data-dir DIR     数据目录（默认 $HOME/.do_builder/data）
#     --install-dir DIR  安装目录（默认 $HOME/.local/opt/lgroup-hub）
#     --no-autostart     只复制二进制，不写/启用 systemd 单元
#     --no-start         写完单元但暂不启动
#     --relay-url URL / --relay-token TOKEN  透传给 `lgroup-hub serve`
#     --backup-enabled / --backup-url URL / --backup-token TOKEN / --backup-interval SECONDS
#     --blob-stage-url URL / --blob-stage-token TOKEN / --blob-stage-threshold BYTES
#     --lan-inbound-port PORT / --primary-terminal-id ID
set -euo pipefail

bin_source=""
data_dir="$HOME/.do_builder/data"
install_dir="$HOME/.local/opt/lgroup-hub"
autostart=1
start_now=1
service_name="lgroup-hub.service"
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
用法：bash deploy/linux/install.sh --binary <dist/hub 目录> [选项]

  --binary DIR       必填，包含 bin/lgroup-hub 与 lib/ 的产物目录
  --data-dir DIR     数据目录（默认 $HOME/.do_builder/data）
  --install-dir DIR  安装目录（默认 $HOME/.local/opt/lgroup-hub）
  --no-autostart     不安装 systemd --user 单元
  --no-start         安装并启用单元但不立即启动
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

if [[ -z "$bin_source" || ! -f "$bin_source/bin/lgroup-hub" ]]; then
  echo "错误：请用 --binary 指定包含 bin/lgroup-hub 的产物目录（先跑 scripts/build_hub_cli.sh）" >&2
  exit 64
fi
if [[ "$(uname -s)" != "Linux" ]]; then
  echo "错误：这个脚本只能在 Linux 上运行（macOS 用 deploy/macos/install.sh）" >&2
  exit 1
fi

target_bin="$install_dir/bin/lgroup-hub"
target_exe_dir="$install_dir/bin"
target_lib_dir="$install_dir/lib"
mkdir -p "$target_exe_dir" "$target_lib_dir" "$data_dir"

# 停掉旧实例（best effort），再覆盖二进制。
if [[ -x "$target_bin" ]]; then
  "$target_bin" shutdown --data-dir "$data_dir" >/dev/null 2>&1 || true
  sleep 0.8
fi
if command -v systemctl >/dev/null 2>&1; then
  systemctl --user stop "$service_name" >/dev/null 2>&1 || true
fi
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
  exec_line=""
  for arg in "${serve_args[@]}"; do
    quoted="${arg//\\/\\\\}"
    quoted="${quoted//\"/\\\"}"
    quoted="${quoted//%/%%}"
    exec_line="${exec_line:+$exec_line }\"$quoted\""
  done
  unit_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
  mkdir -p "$unit_dir"
  unit_file="$unit_dir/$service_name"
  cat >"$unit_file" <<EOF
[Unit]
Description=LGroup Hub (primary terminal daemon)
After=network-online.target

[Service]
Type=simple
ExecStart=$exec_line
WorkingDirectory=$install_dir
Restart=always
RestartSec=2

[Install]
WantedBy=default.target
EOF
  systemctl --user daemon-reload
  systemctl --user enable "$service_name"
  if [[ "$start_now" -eq 1 ]]; then
    systemctl --user restart "$service_name"
    sleep 1
    "$target_bin" status --data-dir "$data_dir" >/dev/null
  fi
  echo "已安装并启用 systemd --user 单元：$unit_file"
  echo "提示：未登录会话也要常驻时可执行 loginctl enable-linger $USER"
fi

echo "LGroup Hub 已安装到 $install_dir"
echo "  二进制：$target_bin"
echo "  数据目录：$data_dir"
