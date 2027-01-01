#!/usr/bin/env bash
# `tools/check_icon_size.sh` 的自测（§6.127 T11）。
#
# ## 为什么守卫需要自己的测试
#
# 这条守卫的判定有三处**容易写反**：
#
#   1. 数字字面量 `size: 18` 必须报错；而 `size: SpbIconSize.inline` 必须放行
#      （守卫若把 `size:` 整个拦掉，令牌写法也没法用）；
#   2. **注释里的 `size: 18`** 必须放行（那是解释为什么禁止，不是使用）；
#   3. 豁免注释要**带理由**且只在命中行或前两行生效——否则开发者会直接删掉
#      注释而不是加豁免，守卫就死了。
#
# 外加两条结构性保护：
#
#   4. **空转保护**：扫描范围内没有任何 `SpbIconSize.` 调用时硬失败，不能报
#      「通过」——会假绿的守卫比没有守卫更危险；
#   5. **范围**：`spb_domain` 等非 UI 包的 `size:` 是数据字段（上传任务大小），
#      不能误报。
#
# ## 测法：受控的最小仓库
#
# 守卫用 `cd "$(dirname "$0")/.."` 定位仓库根，故**必须把守卫真身复制进受控
# 仓库的 tools/ 下再执行**，否则它会在本仓库上跑。
set -euo pipefail

cd "$(dirname "$0")/.."

if [ ! -f tools/check_icon_size.sh ]; then
  echo "❌ 找不到 tools/check_icon_size.sh"
  exit 1
fi

failures=()

note_fail() { failures+=("$1"); }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

repo="$work/repo"
mkdir -p "$repo/tools" "$repo/packages/spb_ui/lib/src" "$repo/packages/spb_domain/lib/src"
cp tools/check_icon_size.sh "$repo/tools/"
chmod +x "$repo/tools/check_icon_size.sh"

ui="$repo/packages/spb_ui/lib/src/demo.dart"
domain="$repo/packages/spb_domain/lib/src/demo.dart"

run_guard() {
  (cd "$repo" && bash tools/check_icon_size.sh 2>&1)
}

# ---------------------------------------------------------------------------
# 1) 数字字面量 → 必须报错（并指出行号）
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return const Icon(Icons.add, size: SpbIconSize.inline);
}

Widget b() {
  return const Icon(Icons.add, size: 18);
}
DART

out=$(run_guard) && {
  note_fail "数字 size: 18 未被检出（应报错却退出 0）"
} || true
case "$out" in
  *"图标尺寸令牌检查失败"*) ;;
  *) note_fail "报错文案不含「图标尺寸令牌检查失败」：$out" ;;
esac
case "$out" in
  *demo.dart:6*) ;;
  *) note_fail "未指出正确行号（期望 demo.dart:6）：$out" ;;
esac

# ---------------------------------------------------------------------------
# 2) 令牌写法 → 必须放行
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return const Icon(Icons.add, size: SpbIconSize.inline);
}

Widget b() {
  return SpbSpinner(size: SpbIconSize.list);
}
DART

if ! out=$(run_guard); then
  note_fail "令牌写法被误报：$out"
fi

# ---------------------------------------------------------------------------
# 3) 带理由的豁免注释（命中行或前两行）→ 必须放行
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return const Icon(Icons.add, size: SpbIconSize.inline);
}

Widget b() {
  // 图标守卫豁免：与 12px 元数据同行，13px 才是视觉等高。
  return const Icon(Icons.add, size: 13);
}
DART

if ! out=$(run_guard); then
  note_fail "带理由的豁免注释被误报：$out"
fi

# ---------------------------------------------------------------------------
# 4) 豁免注释没写理由 → 必须报错（光写「豁免」不算想过）
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return const Icon(Icons.add, size: SpbIconSize.inline);
}

Widget b() {
  // 图标守卫豁免：
  return const Icon(Icons.add, size: 13);
}
DART

if out=$(run_guard); then
  note_fail "无理由的豁免注释被放行"
fi

# ---------------------------------------------------------------------------
# 5) 注释里的 size: 18 → 必须放行（那是解释，不是使用）
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  // 以前写的是 size: 18，现在走令牌。
  return const Icon(Icons.add, size: SpbIconSize.inline);
}
DART

if ! out=$(run_guard); then
  note_fail "注释里的 size 字面量被误报：$out"
fi

# ---------------------------------------------------------------------------
# 6) 非 UI 包（spb_domain）的 size: 是数据字段 → 不能误报
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return const Icon(Icons.add, size: SpbIconSize.inline);
}
DART
cat > "$domain" <<'DART'
class Upload {
  const Upload({this.size = 0});
  final int size;
}
DART

if ! out=$(run_guard); then
  note_fail "spb_domain 的数据字段被误报：$out"
fi

# ---------------------------------------------------------------------------
# 7) 空转保护：扫描范围内没有 SpbIconSize 调用 → 必须硬失败
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return const Icon(Icons.add);
}
DART

if out=$(run_guard); then
  note_fail "没有任何 SpbIconSize 调用时仍报通过（空转）"
fi
case "$out" in
  *"空转"*) ;;
  *) note_fail "空转保护的报错文案不含「空转」：$out" ;;
esac

# ---------------------------------------------------------------------------
if [ ${#failures[@]} -gt 0 ]; then
  echo "❌ check_icon_size 自测失败："
  for f in "${failures[@]}"; do
    echo "   - $f"
  done
  exit 1
fi

echo "✅ check_icon_size 自测通过（7 项）"
