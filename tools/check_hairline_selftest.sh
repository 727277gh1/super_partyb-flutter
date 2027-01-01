#!/usr/bin/env bash
# `tools/check_hairline.sh` 的自测（§6.121）。
#
# ## 为什么守卫需要自己的测试
#
# 这条守卫有三处**容易写反**：
#
#   1. 裸 `outlineVariant` 必须报错；`SpbLine.hairline(scheme)` 必须放行；
#   2. 自己定了透明度的 `outlineVariant.withValues(alpha: ...)` 必须放行
#      （守卫若把整行拦掉，想显式定档的写法就没法用）；
#   3. 豁免注释要**带理由**且只在命中行或前两行生效——否则开发者会直接删掉
#      注释而不是加豁免，守卫就死了。
#
# 外加两条结构性保护：
#
#   4. **空转保护**：扫描范围内没有任何 `SpbLine.hairline(` 调用时硬失败，不能
#      报「通过」——会假绿的守卫比没有守卫更危险；
#   5. `ColorScheme` 角色赋值 `outlineVariant: p.border,` 是映射本身不是用法，
#      不能误报（否则 `theme.dart` 永远红）。
#
# ## 测法：受控的最小仓库
#
# 守卫用 `cd "$(dirname "$0")/.."` 定位仓库根，故**必须把守卫真身复制进受控
# 仓库的 tools/ 下再执行**，否则它会在本仓库上跑。
set -euo pipefail

cd "$(dirname "$0")/.."

if [ ! -f tools/check_hairline.sh ]; then
  echo "❌ 找不到 tools/check_hairline.sh"
  exit 1
fi

failures=()

note_fail() { failures+=("$1"); }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

repo="$work/repo"
mkdir -p "$repo/tools" "$repo/packages/spb_ui/lib/src" "$repo/packages/spb_design/lib/src"
cp tools/check_hairline.sh "$repo/tools/"
chmod +x "$repo/tools/check_hairline.sh"

ui="$repo/packages/spb_ui/lib/src/demo.dart"
theme="$repo/packages/spb_design/lib/src/theme.dart"

run_guard() {
  (cd "$repo" && bash tools/check_hairline.sh 2>&1)
}

# ---------------------------------------------------------------------------
# 1) 裸 outlineVariant 描边 → 必须报错（并指出行号）
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(ColorScheme scheme) {
  return DecoratedBox(
    decoration: BoxDecoration(
      border: Border.all(color: SpbLine.hairline(scheme)),
    ),
  );
}

Widget b(ColorScheme scheme) {
  return DecoratedBox(
    decoration: BoxDecoration(
      border: Border.all(color: scheme.outlineVariant),
    ),
  );
}
DART

out=$(run_guard) && {
  note_fail "裸 outlineVariant 描边未被检出（应报错却退出 0）"
} || true
case "$out" in
  *"细线令牌检查失败"*) ;;
  *) note_fail "报错文案不含「细线令牌检查失败」：$out" ;;
esac
case "$out" in
  *demo.dart:12*) ;;
  *) note_fail "未指出正确行号（期望 demo.dart:12）：$out" ;;
esac

# ---------------------------------------------------------------------------
# 2) 令牌写法 → 必须放行
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(ColorScheme scheme) {
  return Divider(color: SpbLine.hairline(scheme));
}
DART

if ! out=$(run_guard); then
  note_fail "令牌写法被误报：$out"
fi

# ---------------------------------------------------------------------------
# 3) 自带透明度 → 必须放行
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(ColorScheme scheme) {
  return Divider(color: SpbLine.hairline(scheme));
}

Widget b(ColorScheme scheme) {
  return Divider(color: scheme.outlineVariant.withValues(alpha: 0.25));
}
DART

if ! out=$(run_guard); then
  note_fail "withValues 写法被误报：$out"
fi

# ---------------------------------------------------------------------------
# 4) 带理由的豁免注释（命中行或前两行）→ 必须放行
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(ColorScheme scheme) {
  return Divider(color: SpbLine.hairline(scheme));
}

Widget b(ColorScheme scheme) {
  // 细线守卫豁免：输入框轮廓是控件边界（SC 1.4.11）。
  return BorderSide(color: scheme.outlineVariant);
}
DART

if ! out=$(run_guard); then
  note_fail "带理由的豁免注释被误报：$out"
fi

# ---------------------------------------------------------------------------
# 5) 豁免注释没写理由 → 必须报错（光写「豁免」不算想过）
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(ColorScheme scheme) {
  return Divider(color: SpbLine.hairline(scheme));
}

Widget b(ColorScheme scheme) {
  // 细线守卫豁免：
  return BorderSide(color: scheme.outlineVariant);
}
DART

if out=$(run_guard); then
  note_fail "无理由的豁免注释被放行"
fi

# ---------------------------------------------------------------------------
# 6) 注释里的 outlineVariant → 必须放行（那是解释，不是使用）
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(ColorScheme scheme) {
  // 以前写的是 scheme.outlineVariant，深色下太亮。
  return Divider(color: SpbLine.hairline(scheme));
}
DART

if ! out=$(run_guard); then
  note_fail "注释里的 outlineVariant 被误报：$out"
fi

# ---------------------------------------------------------------------------
# 7) ColorScheme 角色赋值 → 不能误报
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(ColorScheme scheme) {
  return Divider(color: SpbLine.hairline(scheme));
}
DART
cat > "$theme" <<'DART'
ColorScheme scheme(p) => ColorScheme(
  outline: p.input,
  outlineVariant: p.border,
);
DART

if ! out=$(run_guard); then
  note_fail "ColorScheme 角色赋值被误报：$out"
fi

# ---------------------------------------------------------------------------
# 8) 空转保护：扫描范围内没有 SpbLine.hairline 调用 → 必须硬失败
# ---------------------------------------------------------------------------
rm -f "$theme"
cat > "$ui" <<'DART'
Widget a(ColorScheme scheme) {
  return const SizedBox.shrink();
}
DART

if out=$(run_guard); then
  note_fail "没有任何 SpbLine.hairline 调用时仍报通过（空转）"
fi
case "$out" in
  *"空转"*) ;;
  *) note_fail "空转保护的报错文案不含「空转」：$out" ;;
esac

# ---------------------------------------------------------------------------
if [ ${#failures[@]} -gt 0 ]; then
  echo "❌ check_hairline 自测失败："
  for f in "${failures[@]}"; do
    echo "   - $f"
  done
  exit 1
fi

echo "✅ check_hairline 自测通过（8 项）"
