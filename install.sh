#!/usr/bin/env bash
set -euo pipefail

DIST_REPO="Sental-Hu/cdesk-beta-dist"
INSTALL_DIR="${CREWDESK_INSTALL_DIR:-/Applications}"
NO_OPEN="${CREWDESK_NO_OPEN:-0}"
APP_NAME="小部门"
APP_BUNDLE_ID="com.officedept.workbench.macos"

MANIFEST_URLS=(
  "https://raw.githubusercontent.com/${DIST_REPO}/main/latest.json"
  "https://ghfast.top/https://raw.githubusercontent.com/${DIST_REPO}/main/latest.json"
  "https://cdn.jsdelivr.net/gh/${DIST_REPO}@main/latest.json"
)

info() {
  printf '%s\n' "$*"
}

fail() {
  printf '安装未完成：%s\n' "$*" >&2
  exit 1
}

if [ "$(uname -s)" != "Darwin" ]; then
  fail "本安装包仅支持 macOS 系统。"
fi

ARCH="$(uname -m)"
if [ "$ARCH" != "arm64" ]; then
  fail "当前安装包仅支持 Apple Silicon（M 系列芯片）Mac，检测到本机芯片为 ${ARCH}。"
fi

for cmd in curl shasum tar xattr codesign osascript; do
  command -v "$cmd" >/dev/null 2>&1 || fail "缺少系统必需工具：${cmd}"
done

if [ ! -d "$INSTALL_DIR" ]; then
  mkdir -p "$INSTALL_DIR" 2>/dev/null || fail "无法创建安装目录：${INSTALL_DIR}"
fi
if [ ! -w "$INSTALL_DIR" ]; then
  fail "当前账号没有 ${INSTALL_DIR} 的写入权限，请使用管理员账号重试。"
fi

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/crewdesk-install.XXXXXX")"
cleanup() {
  rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

MANIFEST_FILE="$TMP_ROOT/latest.json"
MANIFEST_OK=0
for url in "${MANIFEST_URLS[@]}"; do
  if curl -fsSL --connect-timeout 6 --max-time 15 -H "Cache-Control: no-cache" "$url" -o "$MANIFEST_FILE" 2>/dev/null; then
    if [ -s "$MANIFEST_FILE" ]; then
      MANIFEST_OK=1
      break
    fi
  fi
done
[ "$MANIFEST_OK" -eq 1 ] || fail "暂时无法获取最新版本信息，请检查网络后重试。"

# Parse UTF-8 JSON with macOS built-in JXA (zero external tools, zero CLT prompts)
PARSED_META="$(osascript -l JavaScript - "$MANIFEST_FILE" <<'JXA' 2>/dev/null || true
ObjC.import('Foundation');
function run(argv) {
  var ns = $.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null);
  if (!ns || ns.isNil()) throw new Error('READ_FAILED');
  var data = JSON.parse(ObjC.unwrap(ns));
  if (!data || typeof data !== 'object' || Array.isArray(data)) throw new Error('INVALID_JSON');
  var clean = function(v) { return String(v == null ? '' : v).replace(/[\r\n\t]+/g, ' ').trim(); };
  var status = clean(data.status);
  if (status === 'commercial_upgrade') {
    var msg = clean(data.message || '正式版已上线，欢迎前往官网获取最新版本。');
    var actionUrl = clean(data.action_url || '');
    return ['STATUS=' + status, 'MESSAGE=' + msg, 'ACTION_URL=' + actionUrl].join('\n');
  }
  if (status !== 'active') throw new Error('UNKNOWN_STATUS');
  var version = clean(data.version);
  var sha256 = clean(data.sha256);
  var tarballUrl = clean(data.tarball_url);
  var mirrors = Array.isArray(data.mirror_urls) ? data.mirror_urls.map(clean).filter(Boolean) : [];
  var lines = [
    'STATUS=active',
    'VERSION=' + version,
    'SHA256=' + sha256,
    'TARBALL_URL=' + tarballUrl
  ];
  for (var i = 0; i < mirrors.length; i++) {
    lines.push('MIRROR_URL=' + mirrors[i]);
  }
  return lines.join('\n');
}
JXA
)"

[ -n "$PARSED_META" ] || fail "版本信息格式异常，请稍后重试。"

STATUS=""
VERSION=""
EXPECTED_SHA=""
TARBALL_URL=""
COMMERCIAL_MSG=""
COMMERCIAL_URL=""
MIRROR_URLS=()

while IFS= read -r line; do
  case "$line" in
    STATUS=*) STATUS="${line#STATUS=}" ;;
    VERSION=*) VERSION="${line#VERSION=}" ;;
    SHA256=*) EXPECTED_SHA="${line#SHA256=}" ;;
    TARBALL_URL=*) TARBALL_URL="${line#TARBALL_URL=}" ;;
    MIRROR_URL=*) MIRROR_URLS+=("${line#MIRROR_URL=}") ;;
    MESSAGE=*) COMMERCIAL_MSG="${line#MESSAGE=}" ;;
    ACTION_URL=*) COMMERCIAL_URL="${line#ACTION_URL=}" ;;
  esac
done <<< "$PARSED_META"

if [ "$STATUS" = "commercial_upgrade" ]; then
  info ""
  info "${COMMERCIAL_MSG:-正式版已上线，欢迎前往官网获取最新版本。}"
  if [ -n "$COMMERCIAL_URL" ]; then
    info "官网地址：${COMMERCIAL_URL}"
  fi
  info ""
  exit 0
fi

[ "$STATUS" = "active" ] || fail "未识别的发布状态。"
printf '%s' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || fail "版本号格式无效。"
printf '%s' "$EXPECTED_SHA" | grep -Eq '^[0-9a-f]{64}$' || fail "校验信息格式无效。"
printf '%s' "$TARBALL_URL" | grep -Eq '^https://' || fail "下载地址无效。"

DOWNLOAD_CANDIDATES=("$TARBALL_URL")
for mirror in "${MIRROR_URLS[@]}"; do
  if printf '%s' "$mirror" | grep -Eq '^https://'; then
    DOWNLOAD_CANDIDATES+=("$mirror")
  fi
done

TARBALL_FILE="$TMP_ROOT/CrewDesk-macos-arm64.tar.gz"
DOWNLOAD_OK=0
info "正在下载小部门 v${VERSION} …"
for url in "${DOWNLOAD_CANDIDATES[@]}"; do
  rm -f "$TARBALL_FILE"
  if curl -fL --connect-timeout 8 --max-time 600 --retry 1 "$url" -o "$TARBALL_FILE" 2>/dev/null; then
    if [ -s "$TARBALL_FILE" ]; then
      DOWNLOAD_OK=1
      break
    fi
  fi
done
[ "$DOWNLOAD_OK" -eq 1 ] || fail "安装包下载失败，请检查网络后重试。"

ACTUAL_SHA="$(shasum -a 256 "$TARBALL_FILE" | awk '{print $1}')"
if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
  fail "安装包完整性校验未通过，已停止安装（未修改你的应用程序目录）。"
fi

EXTRACT_DIR="$TMP_ROOT/extracted"
mkdir -p "$EXTRACT_DIR"
tar -xzf "$TARBALL_FILE" -C "$EXTRACT_DIR"

STAGED_APP="$EXTRACT_DIR/${APP_NAME}.app"
[ -d "$STAGED_APP" ] || fail "安装包内容缺少 ${APP_NAME}.app。"
[ -f "$STAGED_APP/Contents/Info.plist" ] || fail "安装包内容缺少 Info.plist。"
[ -x "$STAGED_APP/Contents/MacOS/OfficeDeptWorkbench" ] || fail "安装包内容缺少主程序。"

info "正在完成本机安全校验与安装…"
xattr -cr "$STAGED_APP" 2>/dev/null || true
codesign --force --deep --sign - "$STAGED_APP" </dev/null >/dev/null 2>&1
codesign --verify --deep --strict "$STAGED_APP" >/dev/null 2>&1 || fail "本地签名核验未通过。"

# Only stop a running copy when installing into the real /Applications directory
NORMALIZED_INSTALL_DIR="$(cd "$INSTALL_DIR" && pwd -P)"
if [ "$NORMALIZED_INSTALL_DIR" = "/Applications" ]; then
  if pgrep -f "^/Applications/${APP_NAME}\.app/Contents/MacOS/OfficeDeptWorkbench" >/dev/null 2>&1; then
    osascript -e "tell application id \"${APP_BUNDLE_ID}\" to quit" >/dev/null 2>&1 || true
    WAIT_I=0
    while pgrep -f "^/Applications/${APP_NAME}\.app/Contents/MacOS/OfficeDeptWorkbench" >/dev/null 2>&1 && [ "$WAIT_I" -lt 30 ]; do
      sleep 0.2
      WAIT_I=$((WAIT_I + 1))
    done
  fi
fi

TARGET_APP="${NORMALIZED_INSTALL_DIR}/${APP_NAME}.app"
STAGE_SAME_VOL="$(mktemp -d "${NORMALIZED_INSTALL_DIR}/.crewdesk-install-stage.XXXXXX")"
cleanup_all() {
  rm -rf "$TMP_ROOT" "$STAGE_SAME_VOL"
}
trap cleanup_all EXIT

mv "$STAGED_APP" "$STAGE_SAME_VOL/${APP_NAME}.app"

if [ -e "$TARGET_APP" ]; then
  BACKUP_APP="$STAGE_SAME_VOL/${APP_NAME}.app.backup"
  mv "$TARGET_APP" "$BACKUP_APP"
  if ! mv "$STAGE_SAME_VOL/${APP_NAME}.app" "$TARGET_APP"; then
    mv "$BACKUP_APP" "$TARGET_APP" 2>/dev/null || true
    fail "替换 ${TARGET_APP} 失败，已自动恢复原版本。"
  fi
else
  mv "$STAGE_SAME_VOL/${APP_NAME}.app" "$TARGET_APP"
fi

if [ "$NO_OPEN" != "1" ]; then
  open "$TARGET_APP" >/dev/null 2>&1 || true
fi

info ""
info "安装完成：小部门 v${VERSION} 已安装到 ${TARGET_APP}"
info "你的聊天记录、文件与个人设置均不受影响。"
info "以后在软件「设置 → 快捷键与关于」里即可一键检查并更新。"
