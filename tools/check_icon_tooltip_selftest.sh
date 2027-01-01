#!/usr/bin/env bash
# `tools/check_icon_tooltip.sh` 的自测（§6.141）。
#
# 判定里有四处容易写反：
#
#   1. 无 `tooltip` / `semanticLabel` 的 `IconButton` 必须报错并给出行号；
#   2. `tooltip:` 与 `semanticLabel:`（含写在 `Icon` 上的）都算有名字；
#   3. 豁免注释要带理由且只在命中行或前两行生效；
#   4. 参数里**注释掉的** `tooltip:` 不算（否则 `// tooltip: '…'` 就能绕过）。
#
# 外加一条结构性保护：空转保护——一个 `IconButton(` 都没找到时硬失败。
set -euo pipefail

cd "$(dirname "$0")/.."

if [ ! -f tools/check_icon_tooltip.sh ]; then
  echo "❌ 找不到 tools/check_icon_tooltip.sh"
  exit 1
fi

failures=()

note_fail() { failures+=("$1"); }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

repo="$work/repo"
mkdir -p "$repo/tools" "$repo/packages/spb_ui/lib/src"
cp tools/check_icon_tooltip.sh "$repo/tools/"
chmod +x "$repo/tools/check_icon_tooltip.sh"

ui="$repo/packages/spb_ui/lib/src/demo.dart"

run_guard() {
  (cd "$repo" && bash tools/check_icon_tooltip.sh 2>&1)
}

# ---------------------------------------------------------------------------
# 1) 只有图标的按钮 → 必须报错（并指出行号）
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return IconButton(onPressed: null, tooltip: '关闭', icon: const Icon(Icons.close));
}

Widget b() {
  return IconButton(onPressed: null, icon: const Icon(Icons.add));
}
DART

out=$(run_guard) && {
  note_fail "无名字的 IconButton 未被检出（应报错却退出 0）"
} || true
case "$out" in
  *"图标按钮命名检查失败"*) ;;
  *) note_fail "报错文案不含「图标按钮命名检查失败」：$out" ;;
esac
case "$out" in
  *demo.dart:6*) ;;
  *) note_fail "未指出正确行号（期望 demo.dart:6）：$out" ;;
esac

# ---------------------------------------------------------------------------
# 2) tooltip 与 Icon.semanticLabel → 都必须放行
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return IconButton(onPressed: null, tooltip: '刷新', icon: const Icon(Icons.refresh));
}

Widget b() {
  return IconButton(
    onPressed: null,
    icon: const Icon(Icons.close, semanticLabel: '关闭'),
  );
}
DART

if ! out=$(run_guard); then
  note_fail "带 tooltip / semanticLabel 的按钮被误报：$out"
fi

# ---------------------------------------------------------------------------
# 3) 带理由的豁免注释 → 必须放行
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return IconButton(onPressed: null, tooltip: '刷新', icon: const Icon(Icons.refresh));
}

Widget b() {
  // 图标按钮豁免：纯装饰性预览，旁边已有完整文案。
  return IconButton(onPressed: null, icon: const Icon(Icons.add));
}
DART

if ! out=$(run_guard); then
  note_fail "带理由的豁免注释被误报：$out"
fi

# ---------------------------------------------------------------------------
# 4) 豁免注释没写理由 → 必须报错
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return IconButton(onPressed: null, tooltip: '刷新', icon: const Icon(Icons.refresh));
}

Widget b() {
  // 图标按钮豁免：
  return IconButton(onPressed: null, icon: const Icon(Icons.add));
}
DART

if out=$(run_guard); then
  note_fail "无理由的豁免注释被放行"
fi

# ---------------------------------------------------------------------------
# 5) 注释掉的 tooltip → 不算（必须报错）
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return IconButton(onPressed: null, tooltip: '刷新', icon: const Icon(Icons.refresh));
}

Widget b() {
  return IconButton(
    // tooltip: '以后再加',
    onPressed: null,
    icon: const Icon(Icons.add),
  );
}
DART

if out=$(run_guard); then
  note_fail "注释里的 tooltip 被当成真参数放行"
fi

# ---------------------------------------------------------------------------
# 6) 空转保护：没有 IconButton → 必须硬失败
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() => const SizedBox.shrink();
DART

if out=$(run_guard); then
  note_fail "没有任何 IconButton 时仍报通过（空转）"
fi
case "$out" in
  *"空转"*) ;;
  *) note_fail "空转保护的报错文案不含「空转」：$out" ;;
esac

# ---------------------------------------------------------------------------
if [ ${#failures[@]} -gt 0 ]; then
  echo "❌ check_icon_tooltip 自测失败："
  for f in "${failures[@]}"; do
    echo "   - $f"
  done
  exit 1
fi

echo "✅ check_icon_tooltip 自测通过（6 项）"
