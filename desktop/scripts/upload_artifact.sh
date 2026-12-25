#!/usr/bin/env bash
# 把一个分身产物上传到自有产物服务器（Worker 的 `PUT /api/artifacts/upload`）。
#
# 用法：
#   ARTIFACT_SERVER=https://… ARTIFACT_TOKEN=… \
#     bash scripts/upload_artifact.sh <文件> <platform> <arch> <kind>
#
# 只为 CI 服务：sha 取当前提交（`$GITHUB_SHA`），sha256 现算，产物原样上传、
# 不做二次打包。真正「哪个组合能收」由服务端白名单决定（server/src/artifacts.ts）。
#
# 退出码：0 成功；3 未配置（调用方应当跳过而不是报错）；其余为失败。
set -euo pipefail

src="${1:-}"
platform="${2:-}"
arch="${3:-}"
kind="${4:-agent}"
server="${ARTIFACT_SERVER:-}"
token="${ARTIFACT_TOKEN:-}"

fail() { printf '错误：%s\n' "$*" >&2; exit 1; }

if [[ -z "$server" || -z "$token" ]]; then
  echo "跳过产物上传：未配置 ARTIFACT_SERVER / ARTIFACT_TOKEN" >&2
  exit 3
fi
if [[ -z "$src" || ! -f "$src" ]]; then
  fail "找不到待上传产物：${src:-<空>}"
fi
if [[ -z "$platform" || -z "$arch" ]]; then
  fail "缺少 platform / arch（收到：'$platform' '$arch'）"
fi

name="$(basename "$src")"
sha="${GITHUB_SHA:-}"
if [[ -z "$sha" ]]; then
  sha="$(git rev-parse HEAD 2>/dev/null || true)"
fi
if [[ ! "$sha" =~ ^[0-9a-f]{7,40}$ ]]; then
  fail "无法确定提交号（GITHUB_SHA='$sha'）：产物必须能按 SHA 对应"
fi

# Linux 有 sha256sum，macOS 只有 shasum -a 256：两种都要能跑（两个 runner 都会调本脚本）。
# 必须从 stdin 读：coreutils 的 sha256sum 遇到含反斜杠的文件名（Windows 路径就有）
# 会在行首加 `\` 并转义文件名，直接 awk 第一列会拿到 `\<hash>` 这种脏值。
if command -v sha256sum >/dev/null 2>&1; then
  digest="$(sha256sum < "$src" | awk '{print $1}')"
else
  digest="$(shasum -a 256 < "$src" | awk '{print $1}')"
fi
if [[ ! "$digest" =~ ^[0-9a-f]{64}$ ]]; then
  fail "sha256 计算异常：'$digest'"
fi

# builtAt 用毫秒：服务端与客户端都按 Date.now() 的量级解释（见 artifacts.ts）。
built_at_millis="$(( $(date -u +%s) * 1000 ))"

# 构建标识：优先用构建脚本旁路产出的 BUILD_INFO.json（`ARTIFACT_BUILD_INFO`），
# 它和二进制里编进去的 `AgentBuildInfo.label` 是同一份数据；没有就退回
# `ARTIFACT_VERSION`，再没有就不送——不在这里用 CI 时间现拼，避免与管理台或
# `dobuilder-agent status` 显示的值差一天。
build_version="${ARTIFACT_VERSION:-}"
build_info="${ARTIFACT_BUILD_INFO:-}"
if [[ -z "$build_version" && -n "$build_info" ]]; then
  if [[ ! -f "$build_info" ]]; then
    fail "找不到构建信息文件：${build_info}"
  fi
  build_version="$(sed -n 's/.*"label"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$build_info" | head -n 1)"
fi
version_headers=()
if [[ -n "$build_version" ]]; then
  if [[ ! "$build_version" =~ ^[0-9A-Za-z.+-]{1,64}$ ]]; then
    fail "构建标识不合法：'${build_version}'"
  fi
  version_headers=(-H "x-artifact-version: ${build_version}")
fi

# 文件名只含字母数字与 ._-（服务端 NAME_RE 会校验），这里不再做 URL 编码。
url="${server%/}/api/artifacts/upload?platform=${platform}&arch=${arch}&kind=${kind}&sha=${sha}&file=${name}"

echo "==> 上传产物：${name}（${platform}/${arch}/${kind}，sha256 ${digest:0:12}…）"
# `${arr[@]+...}` 是给 macOS 自带 bash 3.2 用的：空数组直接展开在 set -u 下会报错。
curl -fsS --max-time 300 -X PUT \
  -H "Authorization: Bearer ${token}" \
  -H "Content-Type: application/octet-stream" \
  -H "x-artifact-sha256: ${digest}" \
  -H "x-artifact-built-at: ${built_at_millis}" \
  -H "x-artifact-runner: ${ARTIFACT_RUNNER:-unknown}" \
  ${version_headers[@]+"${version_headers[@]}"} \
  --data-binary "@$src" "$url"
echo
echo "==> 上传完成：${platform}/${arch}/${kind} @ ${sha:0:7}"
