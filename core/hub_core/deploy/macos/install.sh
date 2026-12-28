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
set -euo pipefail

bin_source=""
data_dir="$HOME/Library/Application Support/DoBuilder/data"
install_dir="$HOME/Library/Application Support/LGroupHub"
autostart=1
start_now=1
label="com.dobuilder.hub"

usage() {
  cat <<'EOF'
用法：bash deploy/macos/install.sh --binary <dist/hub 目录> [选项]

  --binary DIR       必填，包含 bin/lgroup-hub 与 lib/ 的产物目录
  --data-dir DIR     数据目录（默认 ~/Library/Application Support/DoBuilder/data）
  --install-dir DIR  安装目录（默认 ~/Library/Application Support/LGroupHub）
  --no-autostart     不安装 LaunchAgent
  --no-start         安装 LaunchAgent 但不立即加载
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
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数：$1" >&2; usage >&2; exit 64 ;;
  esac
done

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
  cat >"$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$label</string>
  <key>ProgramArguments</key>
  <array>
    <string>$target_bin</string>
    <string>serve</string>
    <string>--data-dir</string>
    <string>$data_dir</string>
  </array>
  <key>WorkingDirectory</key>
  <string>$install_dir</string>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ProcessType</key>
  <string>Background</string>
  <key>StandardOutPath</key>
  <string>$log_dir/hub.out.log</string>
  <key>StandardErrorPath</key>
  <string>$log_dir/hub.err.log</string>
</dict>
</plist>
EOF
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
