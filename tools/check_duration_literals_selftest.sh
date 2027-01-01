#!/usr/bin/env bash
# `tools/check_duration_literals.sh` 的自测（§6.141）。
#
# ## 为什么守卫需要自己的测试
#
# 判定里有四处**容易写反**：
#
#   1. `Duration(milliseconds: 200)` 必须报错；`SpbDuration.fast` 必须放行；
#   2. **注释里的**字面量必须放行（那是解释，不是使用）；
#   3. 豁免注释要带理由且只在命中行或前两行生效；
#   4. `Duration(seconds: 1)` **不**在规则内（定时器周期不是动效）。
#
# 外加两条结构性保护：
#
#   5. 空转保护：扫描范围内没有 `SpbDuration.` 调用时硬失败；
#   6. 范围：`spb_domain` 等非 UI 包的毫秒数是数据，不能误报。
set -euo pipefail

cd "$(dirname "$0")/.."

if [ ! -f tools/check_duration_literals.sh ]; then
  echo "❌ 找不到 tools/check_duration_literals.sh"
  exit 1
fi

failures=()

note_fail() { failures+=("$1"); }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

repo="$work/repo"
mkdir -p "$repo/tools" "$repo/packages/spb_ui/lib/src" "$repo/packages/spb_domain/lib/src"
cp tools/check_duration_literals.sh "$repo/tools/"
chmod +x "$repo/tools/check_duration_literals.sh"

ui="$repo/packages/spb_ui/lib/src/demo.dart"
domain="$repo/packages/spb_domain/lib/src/demo.dart"

run_guard() {
  (cd "$repo" && bash tools/check_duration_literals.sh 2>&1)
}

# ---------------------------------------------------------------------------
# 1) 毫秒字面量 → 必须报错（并指出行号）
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return AnimatedOpacity(duration: SpbDuration.fast, opacity: 1, child: child);
}

Widget b() {
  return AnimatedSize(duration: const Duration(milliseconds: 200), child: child);
}
DART

out=$(run_guard) && {
  note_fail "毫秒字面量未被检出（应报错却退出 0）"
} || true
case "$out" in
  *"动效时长令牌检查失败"*) ;;
  *) note_fail "报错文案不含「动效时长令牌检查失败」：$out" ;;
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
  return AnimatedOpacity(duration: SpbDuration.normal, opacity: 1, child: child);
}
DART

if ! out=$(run_guard); then
  note_fail "令牌写法被误报：$out"
fi

# ---------------------------------------------------------------------------
# 3) 带理由的豁免注释 → 必须放行
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return AnimatedOpacity(duration: SpbDuration.fast, opacity: 1, child: child);
}

Timer b() {
  // 时长守卫豁免：输入防抖，不是动效。
  return Timer(const Duration(milliseconds: 300), () {});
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
  return AnimatedOpacity(duration: SpbDuration.fast, opacity: 1, child: child);
}

Timer b() {
  // 时长守卫豁免：
  return Timer(const Duration(milliseconds: 300), () {});
}
DART

if out=$(run_guard); then
  note_fail "无理由的豁免注释被放行"
fi

# ---------------------------------------------------------------------------
# 5) 注释里的字面量 → 必须放行
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  // 以前写的是 Duration(milliseconds: 150)，现在走令牌。
  return AnimatedOpacity(duration: SpbDuration.fast, opacity: 1, child: child);
}
DART

if ! out=$(run_guard); then
  note_fail "注释里的字面量被误报：$out"
fi

# ---------------------------------------------------------------------------
# 6) 秒级定时器周期 → 不在规则内（不是动效）
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return AnimatedOpacity(duration: SpbDuration.fast, opacity: 1, child: child);
}

Timer b() => Timer.periodic(const Duration(seconds: 1), (_) {});
DART

if ! out=$(run_guard); then
  note_fail "Duration(seconds:) 被误报：$out"
fi

# ---------------------------------------------------------------------------
# 7) 非 UI 包（spb_domain）不扫 → 不能误报
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return AnimatedOpacity(duration: SpbDuration.fast, opacity: 1, child: child);
}
DART
cat > "$domain" <<'DART'
const Duration timeout = Duration(milliseconds: 500);
DART

if ! out=$(run_guard); then
  note_fail "spb_domain 被误报：$out"
fi

# ---------------------------------------------------------------------------
# 8) 空转保护：没有 SpbDuration 调用 → 必须硬失败
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() {
  return const SizedBox.shrink();
}
DART

if out=$(run_guard); then
  note_fail "没有任何 SpbDuration 调用时仍报通过（空转）"
fi
case "$out" in
  *"空转"*) ;;
  *) note_fail "空转保护的报错文案不含「空转」：$out" ;;
esac

# ---------------------------------------------------------------------------
if [ ${#failures[@]} -gt 0 ]; then
  echo "❌ check_duration_literals 自测失败："
  for f in "${failures[@]}"; do
    echo "   - $f"
  done
  exit 1
fi

echo "✅ check_duration_literals 自测通过（8 项）"
