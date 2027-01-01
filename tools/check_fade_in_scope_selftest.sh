#!/usr/bin/env bash
# `tools/check_fade_in_scope.sh` 的自测（§6.150）。
#
# 判定里容易写反的三处：
#
#   1. 对话页出现 `SpbFadeIn(` 必须报错；
#   2. **注释里**的 `SpbFadeIn(` 必须放行（那是解释，不是使用）；
#   3. 其它文件（列表页 / 搜索页）出现 `SpbFadeIn(` 必须放行。
#
# 外加空转保护：整个范围里没有任何 `SpbFadeIn(` 时必须硬失败。
set -euo pipefail

cd "$(dirname "$0")/.."

if [ ! -f tools/check_fade_in_scope.sh ]; then
  echo "❌ 找不到 tools/check_fade_in_scope.sh"
  exit 1
fi

failures=()

note_fail() { failures+=("$1"); }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

repo="$work/repo"
mkdir -p "$repo/tools" "$repo/packages/spb_features/lib/src/chat"
cp tools/check_fade_in_scope.sh "$repo/tools/"
chmod +x "$repo/tools/check_fade_in_scope.sh"

page="$repo/packages/spb_features/lib/src/chat/conversation_page.dart"
list="$repo/packages/spb_features/lib/src/chat/search_page.dart"

# 1. 对话页出现调用 → 必须失败
printf 'Widget build() => SpbFadeIn(child: row);\n' > "$page"
printf 'Widget build() => SpbFadeIn(child: list);\n' > "$list"
if bash "$repo/tools/check_fade_in_scope.sh" >/dev/null 2>&1; then
  note_fail '对话页出现 SpbFadeIn( 时未报错'
fi

# 2. 注释里的调用 → 必须放行
printf '// 不要在这里用 SpbFadeIn(，见 §6.148\nWidget build() => row;\n' > "$page"
if ! bash "$repo/tools/check_fade_in_scope.sh" >/dev/null 2>&1; then
  note_fail '注释里的 SpbFadeIn( 被误报'
fi

# 3. 只有其它文件有调用 → 必须放行
printf 'Widget build() => row;\n' > "$page"
if ! bash "$repo/tools/check_fade_in_scope.sh" >/dev/null 2>&1; then
  note_fail '其它文件的 SpbFadeIn( 被误报'
fi

# 4. 空转保护：整个范围里没有 SpbFadeIn( → 必须失败
printf 'Widget build() => row;\n' > "$list"
if bash "$repo/tools/check_fade_in_scope.sh" >/dev/null 2>&1; then
  note_fail '空转保护失效（范围内没有任何 SpbFadeIn( 却通过）'
fi

if [ ${#failures[@]} -gt 0 ]; then
  echo "❌ check_fade_in_scope 自测失败："
  for f in "${failures[@]}"; do
    echo "   - $f"
  done
  exit 1
fi

echo "✅ check_fade_in_scope 自测通过（4 条）"
