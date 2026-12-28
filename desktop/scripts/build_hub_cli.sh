#!/usr/bin/env bash
# 构建 Hub daemon 产物（macOS / Linux，bin + lib 布局，保留 native assets 相对路径）。
#
# 用法：
#   bash scripts/build_hub_cli.sh [输出目录]
#   默认输出 desktop/dist/hub/
#     bin/lgroup-hub
#     lib/libsqlite3.* (随平台)
# 注：sqlite3 3.x 带 build hook，`dart compile exe` 不支持，必须用 `dart build cli`。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PACKAGE="$ROOT/../core/hub_core"
OUTPUT="${1:-$ROOT/dist/hub}"
TMP_BUNDLE="$ROOT/build/hub_cli_bundle"

rm -rf "$TMP_BUNDLE"
( cd "$PACKAGE" && dart pub get && dart build cli -o "$TMP_BUNDLE" )

BUNDLE="$TMP_BUNDLE/bundle"
if [[ ! -f "$BUNDLE/bin/lgroup_hub" ]]; then
    echo "错误：未找到构建产物 $BUNDLE/bin/lgroup_hub" >&2
    exit 1
fi

rm -rf "$OUTPUT"
mkdir -p "$OUTPUT/bin" "$OUTPUT/lib"
cp "$BUNDLE/bin/lgroup_hub" "$OUTPUT/bin/lgroup-hub"
chmod +x "$OUTPUT/bin/lgroup-hub"
if [[ -d "$BUNDLE/lib" ]]; then
    cp -R "$BUNDLE/lib/." "$OUTPUT/lib/"
fi

printf '已生成：%s\n' "$OUTPUT/bin/lgroup-hub"
