#!/usr/bin/env bash
# 把 remind CLI 编译成单文件（macOS / Linux），方便外部应用直接调用。
#
# 用法:
#   bash scripts/build_remind_cli.sh [输出路径]
#   默认输出 dist/remind/remind
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PACKAGE="$ROOT/../core/reminder_core"
OUTPUT="${1:-$ROOT/dist/remind/remind}"

mkdir -p "$(dirname "$OUTPUT")"
( cd "$PACKAGE" && dart pub get )
dart compile exe "$PACKAGE/bin/remind.dart" -o "$OUTPUT"

printf '已生成：%s\n' "$OUTPUT"
printf '试试：\n  %s dirs\n  %s add --title "构建失败 #57" --severity error --json\n' \
    "$OUTPUT" "$OUTPUT"
