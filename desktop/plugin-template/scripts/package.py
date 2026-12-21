#!/usr/bin/env python3
"""把 dist/ 打成插件 zip，并生成纯 SHA256 旁路。

用法：
    python scripts/package.py --dist dist --target windows-x64 --output release

输出：
    release/<id>-<version>-<target>.zip
    release/<id>-<version>-<target>.zip.sha256
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
import zipfile
from pathlib import Path

TARGET_RE = re.compile(r"^(windows|macos)-(x64|arm64)$")


def fail(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    raise SystemExit(1)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--dist", default="dist")
    parser.add_argument("--target", required=True)
    parser.add_argument("--output", default="release")
    args = parser.parse_args()

    if not TARGET_RE.match(args.target):
        fail("target 必须是 windows-x64 / windows-arm64 / macos-x64 / macos-arm64")

    manifest_path = Path("manifest.json")
    if not manifest_path.exists():
        fail("仓库根目录缺少 manifest.json")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    plugin_id = manifest.get("id")
    version = manifest.get("version")
    if not isinstance(plugin_id, str) or not plugin_id:
        fail("manifest.id 缺失")
    if not isinstance(version, str) or not version:
        fail("manifest.version 缺失")

    dist = Path(args.dist)
    if not dist.is_dir():
        fail(f"dist 目录不存在：{dist}")
    output = Path(args.output)
    output.mkdir(parents=True, exist_ok=True)

    file_name = f"{plugin_id}-{version}-{args.target}.zip"
    zip_path = output / file_name
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(dist.rglob("*")):
            if path.is_file():
                archive.write(path, path.relative_to(dist).as_posix())

    digest = hashlib.sha256(zip_path.read_bytes()).hexdigest()
    (output / f"{file_name}.sha256").write_text(digest + "\n", encoding="utf-8")
    print(f"{zip_path}  sha256={digest}")


if __name__ == "__main__":
    main()
