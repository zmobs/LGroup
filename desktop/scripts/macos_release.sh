#!/usr/bin/env bash
# 通过 GitHub Releases 复用 macOS 分身构建产物，避免每次拉代码都跑一遍 flutter build。
#
# 产物按 commit SHA 精确匹配：asset 名为 DoBuilder-Agent-macos-<sha>.zip，
# 配套 .sha256 校验文件。拉取命中后做 SHA256 + 签名 + bundle id + entitlements
# 四重校验，全通过才替换 dist 里的产物；任何一步失败都返回非 0，
# 由调用方（build_macos.sh）回退到本地构建。
#
# 仓库是私有的，GitHub API 需要 token：
#   - 优先读环境变量 DOBUILDER_GITHUB_TOKEN
#   - 其次读 ~/.config/dobuilder/github_token （单行纯 token）
# 没有 token 时 fetch 返回 3，upload 返回 3，均视为「跳过复用」，不影响本地构建。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

APP_NAME="DoBuilder Agent"
BUNDLE_ID="com.dobuilder.agent"
RELEASE_TAG="satellite-artifacts"
GH_HOST="https://api.github.com"

CMD=""
SHA=""
OUTPUT_DIR="$ROOT/dist/macos"
APP_PATH=""
TOKEN=""
OWNER=""
REPO=""
ALLOW_DIRTY=0

usage() {
  cat <<'EOF'
用法: bash scripts/macos_release.sh <命令> [选项]

命令:
  fetch    按 SHA 从 Release 拉取并校验产物，安装到 dist/<mode>/
  upload   把本地构建好的产物打包，按 SHA 上传到 Release
  info     显示解析出的仓库、token 状态与当前 SHA（不联网）

选项:
  --sha <sha>          commit SHA（默认：git rev-parse HEAD）
  --output <dir>       产物根目录（默认 dist/macos）
  --app <path>         upload 用的 .app 路径（默认 dist/macos/release/DoBuilder Agent.app）
  --tag <tag>          Release tag（默认 satellite-artifacts）
  --allow-dirty        允许在脏工作区上传（仅 CI 用：sed 改了 pubspec 但产物仍对应 SHA）
  -h, --help           显示本帮助

token:
  环境变量 DOBUILDER_GITHUB_TOKEN，或 ~/.config/dobuilder/github_token。
  需要 repo 权限（私有仓库读写 Release 资源）。
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    fetch|upload|info)
      [[ -z "$CMD" ]] || { echo "错误：只能指定一个命令" >&2; exit 1; }
      CMD="$1"; shift ;;
    --sha)
      [[ $# -ge 2 ]] || { echo "错误：--sha 需要一个值" >&2; exit 1; }
      SHA="$2"; shift 2 ;;
    --output)
      [[ $# -ge 2 ]] || { echo "错误：--output 需要一个目录" >&2; exit 1; }
      OUTPUT_DIR="$2"; shift 2 ;;
    --app)
      [[ $# -ge 2 ]] || { echo "错误：--app 需要一个路径" >&2; exit 1; }
      APP_PATH="$2"; shift 2 ;;
    --tag)
      [[ $# -ge 2 ]] || { echo "错误：--tag 需要一个值" >&2; exit 1; }
      RELEASE_TAG="$2"; shift 2 ;;
    --allow-dirty) ALLOW_DIRTY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "错误：未知参数 $1" >&2; usage; exit 1 ;;
  esac
done

[[ -n "$CMD" ]] || { usage; exit 1; }
log() { printf '==> [release] %s\n' "$*"; }
fail() { printf '==> [release] %s\n' "$*" >&2; }

load_token() {
  if [[ -n "${DOBUILDER_GITHUB_TOKEN:-}" ]]; then
    TOKEN="$DOBUILDER_GITHUB_TOKEN"
  elif [[ -f "$HOME/.config/dobuilder/github_token" ]]; then
    TOKEN="$(tr -d '\r\n ' < "$HOME/.config/dobuilder/github_token")"
  fi
  [[ -n "$TOKEN" ]]
}

resolve_repo() {
  local url
  # CI 里 remote 名不固定，用 DOBUILDER_GITHUB_REPO=owner/repo 显式指定；
  # 本地默认从名为 github 的 remote 解析。
  if [[ -n "${DOBUILDER_GITHUB_REPO:-}" ]]; then
    url="${DOBUILDER_GITHUB_REPO}"
  else
    url="$(git -C "$ROOT" remote get-url github 2>/dev/null)" || return 1
  fi
  url="${url%.git}"
  if [[ "$url" =~ github\.com[:/]?([^/]+)/([^/]+)$ || "$url" =~ ^([^/]+)/([^/]+)$ ]]; then
    OWNER="${BASH_REMATCH[1]}"
    REPO="${BASH_REMATCH[2]}"
  else
    return 1
  fi
  [[ -n "$OWNER" && -n "$REPO" ]]
}

resolve_sha() {
  if [[ -z "$SHA" ]]; then
    SHA="$(git -C "$ROOT" rev-parse HEAD)"
  fi
  [[ -n "$SHA" ]]
}

# asset 按 commit SHA 命名，只有工作区干净时产物才与 SHA 一一对应。
# 有未提交改动时产物含额外代码，复用会污染同 SHA 的其他机器，必须禁用复用与上传。
worktree_is_clean() {
  [[ -z "$(git -C "$ROOT" status --porcelain)" ]]
}

case "$CMD" in
  info)
    resolve_repo && echo "repo:     $OWNER/$REPO" || echo "repo:     <无法从 github remote 解析>"
    resolve_sha && echo "sha:      $SHA" || echo "sha:      <无法解析>"
    echo "tag:      $RELEASE_TAG"
    load_token && echo "token:    已配置" || echo "token:    未配置（fetch/upload 会跳过）"
    echo "api:      $GH_HOST/repos/${OWNER:-<owner>}/${REPO:-<repo>}"
    exit 0
    ;;
esac

resolve_repo || { fail "无法从 github remote 解析仓库 owner/repo"; exit 4; }
resolve_sha || { fail "无法解析 commit SHA"; exit 4; }

API_BASE="$GH_HOST/repos/$OWNER/$REPO"
ZIP_NAME="DoBuilder-Agent-macos-$SHA.zip"
SUM_NAME="$ZIP_NAME.sha256"

api_get() {
  local path="$1" out="$2"
  curl -fsSL --max-time 30 \
    -H "Authorization: Bearer $TOKEN" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "$API_BASE${path}$([[ "$path" == *'?' ]] && echo '&' || echo '?')per_page=100" -o "$out"
}

# JSON 解析统一走这里：文件缺失 / 非法 JSON / 字段缺失都返回空，不抛栈。
json_query() {
  local file="$1" code="$2"
  [[ -s "$file" ]] || return 1
  python3 - "$file" "$code" <<'PY' 2>/dev/null || return 1
import json, sys
try:
    data = json.load(open(sys.argv[1]))
    print(eval(sys.argv[2], {"data": data}))
except Exception:
    sys.exit(1)
PY
}

json_release_id() {
  json_query "$1" 'data["id"]'
}

json_upload_url() {
  json_query "$1" 'data["upload_url"].split("{")[0]'
}

# 按文件名在 release 元数据里找 asset id；找不到返回空。
json_asset_id() {
  [[ -s "$1" ]] || return 1
  python3 - "$1" "$2" <<'PY' 2>/dev/null || return 1
import json, sys
try:
    data = json.load(open(sys.argv[1]))
    name = sys.argv[2]
    for asset in data.get("assets", []):
        if asset.get("name") == name:
            print(asset["id"])
            break
except Exception:
    sys.exit(1)
PY
}

# 确保 release 存在，成功后把元数据写到 $1。
ensure_release() {
  local meta="$1"
  if api_get "/releases/tags/$RELEASE_TAG" "$meta"; then
    return 0
  fi
  local create_body
  create_body="$(mktemp "${TMPDIR:-/tmp}/dobuilder-rel.XXXXXX")"
  printf '{"tag_name":"%s","name":"%s","prerelease":true,"body":"编译产物缓存，按 commit SHA 精确匹配。"}\n' \
    "$RELEASE_TAG" "DoBuilder macOS satellite artifacts" > "$create_body"
  local rc=0
  curl -fsSL --max-time 30 -X POST \
    -H "Authorization: Bearer $TOKEN" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    -H "Content-Type: application/json" \
    --data-binary "@$create_body" \
    "$API_BASE/releases" -o "$meta" || rc=$?
  rm -f "$create_body"
  if [[ "$rc" != 0 ]]; then
    # 并发出包（build-agents.yml 的 linux job 也在传同一个 Release tag）时，
    # 对方抢先创建会让 POST 返回 422；重新 GET 一次能读到就直接用。
    api_get "/releases/tags/$RELEASE_TAG" "$meta" && return 0
  fi
  return "$rc"
}

validate_app() {
  local app="$1"
  [[ -d "$app" ]] || { fail "产物目录不存在：$app"; return 1; }
  codesign -v "$app" >/dev/null 2>&1 || { fail "签名校验失败：$app"; return 1; }
  local bundle_id
  bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null)" || {
    fail "无法读取 bundle id"; return 1;
  }
  [[ "$bundle_id" == "$BUNDLE_ID" ]] || { fail "bundle id 不符：$bundle_id"; return 1; }
  local entitlements
  # 先抓输出再 grep：`codesign ... | grep -q` 在 pipefail 下会因 SIGPIPE 误判为缺失。
  entitlements="$(codesign -d --entitlements :- "$app" 2>/dev/null || true)"
  grep -q 'com.apple.security.files.user-selected.read-write' <<<"$entitlements" || {
    fail "entitlements 缺少 user-selected 文件权限，文件选择器会失效"; return 1;
  }
  log "产物校验通过：bundle id / 签名 / entitlements 均正确"
}

install_app() {
  local src="$1" dst
  dst="$OUTPUT_DIR/release/$APP_NAME.app"
  mkdir -p "$(dirname "$dst")"
  # 与 build_macos_bundle.sh 一致：旧产物先移到系统临时目录，避免批量删除保护。
  local old_stage=""
  if [[ -d "$dst" ]]; then
    old_stage="$(mktemp -d "${TMPDIR:-/tmp}/dobuilder-old.XXXXXX")"
    mv "$dst" "$old_stage/"
  fi
  ditto "$src" "$dst"
  printf '%s\n' "$dst" > "$OUTPUT_DIR/release/.manifest"
  if [[ -n "$old_stage" ]]; then
    rm -rf "$old_stage"
  fi
  log "已安装产物：$dst"
}

do_fetch() {
  load_token || { log "未配置 GitHub token，跳过远端复用，走本地构建"; return 3; }
  worktree_is_clean || { log "工作区有未提交改动，产物与 SHA 不对应，跳过复用走本地构建"; return 1; }
  local work meta zip_path sum_path asset_id app
  work="$(mktemp -d "${TMPDIR:-/tmp}/dobuilder-fetch.XXXXXX")"
  meta="$work/release.json"
  zip_path="$work/$ZIP_NAME"
  sum_path="$work/$SUM_NAME"

  log "查询 Release：$OWNER/$REPO @ $RELEASE_TAG"
  if ! api_get "/releases/tags/$RELEASE_TAG" "$meta"; then
    log "Release $RELEASE_TAG 不存在或不可访问，走本地构建"
    rm -rf "$work"; return 1
  fi

  asset_id="$(json_asset_id "$meta" "$ZIP_NAME")"
  if [[ -z "$asset_id" ]]; then
    log "没有 commit $SHA 对应的产物，走本地构建"
    rm -rf "$work"; return 1
  fi
  local sum_id
  sum_id="$(json_asset_id "$meta" "$SUM_NAME")"
  if [[ -z "$sum_id" ]]; then
    log "产物缺少 $SUM_NAME 校验文件，走本地构建"
    rm -rf "$work"; return 1
  fi

  log "下载产物 $ZIP_NAME"
  curl -fsSL --max-time 300 -L \
    -H "Authorization: Bearer $TOKEN" \
    -H "Accept: application/octet-stream" \
    "$API_BASE/releases/assets/$asset_id" -o "$zip_path" || {
      fail "产物下载失败"; rm -rf "$work"; return 1;
    }
  curl -fsSL --max-time 30 -L \
    -H "Authorization: Bearer $TOKEN" \
    -H "Accept: application/octet-stream" \
    "$API_BASE/releases/assets/$sum_id" -o "$sum_path" || {
      fail "校验文件下载失败"; rm -rf "$work"; return 1;
    }

  log "校验 SHA256"
  ( cd "$work" && shasum -a 256 -c "$SUM_NAME" ) || {
    fail "SHA256 校验失败，产物可能损坏或被篡改"; rm -rf "$work"; return 1;
  }

  log "解压产物"
  ditto -x -k "$zip_path" "$work/unpacked" || {
    fail "解压失败"; rm -rf "$work"; return 1;
  }
  app="$work/unpacked/$APP_NAME.app"
  validate_app "$app" || { rm -rf "$work"; return 1; }

  install_app "$app"
  rm -rf "$work"
  log "复用成功：commit $SHA 的产物已就位，跳过本地编译"
  return 0
}

do_upload() {
  load_token || { log "未配置 GitHub token，跳过上传"; return 3; }
  # 本地有改动时产物与 SHA 不对应，禁止上传，避免污染同 SHA 的产物。
  # CI 的 sed 只改下载镜像配置、产物仍对应 GITHUB_SHA，用 --allow-dirty 显式豁免。
  if [[ "$ALLOW_DIRTY" == 0 ]]; then
    worktree_is_clean || { log "工作区有未提交改动，跳过上传（避免污染同 SHA 产物）"; return 1; }
  fi
  local app="${APP_PATH:-$OUTPUT_DIR/release/$APP_NAME.app}"
  [[ -d "$app" ]] || { fail "找不到待上传产物：$app"; return 1; }
  validate_app "$app" || return 1

  local work meta upload_url zip_path sum_path asset_id rel_id
  work="$(mktemp -d "${TMPDIR:-/tmp}/dobuilder-upload.XXXXXX")"
  meta="$work/release.json"
  zip_path="$work/$ZIP_NAME"
  sum_path="$work/$SUM_NAME"

  log "打包产物：$app"
  ditto -c -k --sequesterRsrc --keepParent "$app" "$zip_path" || {
    fail "打包失败"; rm -rf "$work"; return 1;
  }
  ( cd "$work" && shasum -a 256 "$ZIP_NAME" > "$SUM_NAME" )

  ensure_release "$meta" || { fail "创建/获取 Release 失败"; rm -rf "$work"; return 1; }
  rel_id="$(json_release_id "$meta")"
  upload_url="$(json_upload_url "$meta")"
  [[ -n "$rel_id" && -n "$upload_url" ]] || {
    fail "Release 元数据缺少 id 或 upload_url"; rm -rf "$work"; return 1;
  }

  # 同名 asset 先删，避免同一 SHA 重复上传时 GitHub 返回 422。
  for name in "$ZIP_NAME" "$SUM_NAME"; do
    asset_id="$(json_asset_id "$meta" "$name")"
    if [[ -n "$asset_id" ]]; then
      curl -fsSL --max-time 30 -X DELETE \
        -H "Authorization: Bearer $TOKEN" \
        -H "Accept: application/vnd.github+json" \
        "$API_BASE/releases/assets/$asset_id" >/dev/null 2>&1 || true
    fi
  done

  log "上传产物到 Release ${RELEASE_TAG}（commit ${SHA}）"
  for file in "$ZIP_NAME" "$SUM_NAME"; do
    curl -fsSL --max-time 300 -X POST \
      -H "Authorization: Bearer $TOKEN" \
      -H "Accept: application/vnd.github+json" \
      -H "Content-Type: application/zip" \
      --data-binary "@$work/$file" \
      "$upload_url?name=$file" -o /dev/null || {
        fail "上传 $file 失败"; rm -rf "$work"; return 1;
      }
  done

  rm -rf "$work"
  log "上传完成：release=$RELEASE_TAG commit=$SHA"
  return 0
}

case "$CMD" in
  fetch) do_fetch ;;
  upload) do_upload ;;
esac
