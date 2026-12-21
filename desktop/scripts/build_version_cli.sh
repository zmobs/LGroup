#!/usr/bin/env bash
# 把 dobuilder-version 编译成单文件（macOS / Linux）。
#
# 用法:
#   bash scripts/build_version_cli.sh [输出路径]
#   默认输出 dist/version/dobuilder-version
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PACKAGE="$ROOT/../core/satellite_core"
OUTPUT="${1:-$ROOT/dist/version/dobuilder-version}"

mkdir -p "$(dirname "$OUTPUT")"
( cd "$PACKAGE" && dart pub get )
dart compile exe "$PACKAGE/bin/dobuilder_version.dart" -o "$OUTPUT"

printf '已生成：%s\n' "$OUTPUT"
printf '试试：\n  %s check\n  %s check --json\n' "$OUTPUT" "$OUTPUT"
