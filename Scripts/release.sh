#!/usr/bin/env bash
# 发布 DiskTreemap：递增版本号 → 归档 changelog → 打包 → 提交打 tag → 推送 → 创建 GitHub Release。
#
# 用法：
#   Scripts/release.sh [patch|minor|major|none] [--dry-run]
#
#   patch   默认。1.0.0 → 1.0.1
#   minor   1.0.0 → 1.1.0
#   major   1.0.0 → 2.0.0
#   none    不递增，直接发布当前 VERSION（仅用于首次发布）
#
# 前置条件：工作区干净、在 main 分支、CHANGELOG.md 的 [Unreleased] 段落已写好本次变更。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BUMP="patch"
DRY_RUN=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    patch|minor|major|none) BUMP="$arg" ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) echo "未知参数：$arg"; exit 1 ;;
  esac
done

die() { echo "✗ $*" >&2; exit 1; }
step() { echo ""; echo "==> $*"; }

# ---------- 预检 ----------
step "预检"

command -v gh >/dev/null || die "未安装 GitHub CLI（gh）"
command -v python3 >/dev/null || die "未安装 python3"

BRANCH="$(git rev-parse --abbrev-ref HEAD)"
[ "$BRANCH" = "main" ] || die "当前分支为 $BRANCH，请在 main 上发布"

if ! git diff --quiet || ! git diff --cached --quiet; then
  die "工作区有未提交的改动，请先提交或 stash"
fi
if [ -n "$(git ls-files --others --exclude-standard | head -1)" ]; then
  die "存在未跟踪文件，请先提交或加入 .gitignore"
fi

git remote get-url origin >/dev/null 2>&1 || die "未配置 origin 远程"
gh auth status >/dev/null 2>&1 || die "gh 未登录，请先执行 gh auth login"

python3 Scripts/changelog.py current || die "CHANGELOG.md 的 [Unreleased] 段落为空，请先写入本次变更"

# ---------- 计算版本号 ----------
step "计算版本号"

CURRENT="$(tr -d '[:space:]' < VERSION)"
[[ "$CURRENT" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "VERSION 格式非法：$CURRENT"

bump_version() {
  local v="$1" kind="$2"
  local major minor patch
  IFS=. read -r major minor patch <<< "$v"
  case "$kind" in
    major) major=$((major + 1)); minor=0; patch=0 ;;
    minor) minor=$((minor + 1)); patch=0 ;;
    patch) patch=$((patch + 1)) ;;
    none) ;;
    *) die "未知递增类型：$kind" ;;
  esac
  echo "$major.$minor.$patch"
}

if git rev-parse -q --verify "refs/tags/v$CURRENT" >/dev/null; then
  [ "$BUMP" = "none" ] && die "v$CURRENT 已发布，请选择 patch/minor/major 递增"
  NEW="$(bump_version "$CURRENT" "$BUMP")"
  echo "已有 tag v${CURRENT}，按 $BUMP 递增 → v$NEW"
else
  NEW="$CURRENT"
  echo "v$CURRENT 尚未发布，按当前版本发布 → v$NEW"
fi

if git rev-parse -q --verify "refs/tags/v$NEW" >/dev/null; then
  die "tag v$NEW 已存在，请检查版本号"
fi

# ---------- 归档 changelog ----------
step "归档 CHANGELOG（v${NEW}）"
python3 Scripts/changelog.py promote "$NEW"
echo "$NEW" > VERSION

NOTES="$(mktemp -t disktreemap-notes)"
cleanup() { rm -f "$NOTES"; }
trap cleanup EXIT
python3 Scripts/changelog.py notes "$NEW" > "$NOTES"
echo "发布说明：$(grep -c '^-' "$NOTES") 条"

if [ "$DRY_RUN" = "1" ]; then
  echo ""
  echo "==> dry-run：跳过打包 / 提交 / 推送"
  echo "版本号：$CURRENT → $NEW"
  echo "--- 发布说明 ---"
  cat "$NOTES"
  git checkout -- VERSION CHANGELOG.md
  echo ""
  echo "已还原 VERSION 与 CHANGELOG.md"
  exit 0
fi

# ---------- 打包 ----------
step "打包 App / DMG / PKG"
bash Scripts/package.sh
[ -f dist/DiskTreemap.dmg ] || die "缺少 dist/DiskTreemap.dmg"
[ -f dist/DiskTreemap.pkg ] || die "缺少 dist/DiskTreemap.pkg"

# ---------- 提交与打 tag ----------
step "提交版本变更并打 tag"
git add VERSION CHANGELOG.md
git commit -m "chore(release): v$NEW"
git tag -a "v$NEW" -m "DiskTreemap v$NEW"
echo "已创建提交与 tag v$NEW"

# ---------- 推送 ----------
step "推送到 origin"
git push origin main
git push origin "v$NEW"

# ---------- 创建 Release ----------
step "创建 GitHub Release"
gh release create "v$NEW" \
  --title "DiskTreemap v$NEW" \
  --notes-file "$NOTES" \
  dist/DiskTreemap.dmg dist/DiskTreemap.pkg

URL="$(gh release view "v$NEW" --json url -q .url 2>/dev/null || true)"
echo ""
echo "✓ 发布完成：v$NEW"
[ -n "$URL" ] && echo "  $URL"
echo "  产物：dist/DiskTreemap.dmg  dist/DiskTreemap.pkg"
