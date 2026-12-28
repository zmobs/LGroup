#!/usr/bin/env bash
# 卸载 Linux 上的 LGroup Hub daemon（systemd --user 单元 + 二进制）。
#
# 用法：
#   bash deploy/linux/uninstall.sh [--data-dir DIR] [--install-dir DIR] [--purge]
set -euo pipefail

data_dir="$HOME/.do_builder/data"
install_dir="$HOME/.local/opt/lgroup-hub"
service_name="lgroup-hub.service"
purge=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --data-dir) data_dir="${2:-}"; shift 2 ;;
    --install-dir) install_dir="${2:-}"; shift 2 ;;
    --purge) purge=1; shift ;;
    -h|--help)
      echo "用法：bash deploy/linux/uninstall.sh [--data-dir DIR] [--install-dir DIR] [--purge]"
      exit 0 ;;
    *) echo "未知参数：$1" >&2; exit 64 ;;
  esac
done

if command -v systemctl >/dev/null 2>&1; then
  systemctl --user disable --now "$service_name" >/dev/null 2>&1 || true
fi
unit_file="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$service_name"
if [[ -f "$unit_file" ]]; then
  rm -f "$unit_file"
  if command -v systemctl >/dev/null 2>&1; then
    systemctl --user daemon-reload >/dev/null 2>&1 || true
  fi
  echo "已移除 systemd 单元：$unit_file"
fi

target_bin="$install_dir/bin/lgroup-hub"
if [[ -x "$target_bin" ]]; then
  "$target_bin" shutdown --data-dir "$data_dir" >/dev/null 2>&1 || true
  sleep 0.8
fi
pkill -f "^$target_bin serve" >/dev/null 2>&1 || true

if [[ -d "$install_dir" ]]; then
  rm -rf "$install_dir"
  echo "已移除 $install_dir"
fi

if [[ "$purge" -eq 1 ]]; then
  # 只删 Hub 子目录，不碰桌面主程序数据。
  if [[ -d "$data_dir/hub" ]]; then
    rm -rf "$data_dir/hub"
    echo "已清除 Hub 数据：$data_dir/hub"
  fi
else
  echo "Hub 数据保留在 $data_dir/hub（用 --purge 删除）"
fi
