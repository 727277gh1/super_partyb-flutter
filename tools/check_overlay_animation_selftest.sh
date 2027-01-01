#!/usr/bin/env bash
# `tools/check_overlay_animation.sh` 的自测（§6.153）。
#
# 判定里四处容易写反：
#
#   1. 不传 `popUpAnimationStyle` 的 `PopupMenuButton` 必须报错并给出行号；
#   2. 传了就必须放行（含带泛型参数 `<String>` 的写法）；
#   3. 豁免注释要带理由且只在命中行或前两行生效；
#   4. 参数里**注释掉的** `popUpAnimationStyle:` 不算（否则注释就能绕过）；
#   5. `showModalBottomSheet` 同样要求 `sheetAnimationStyle:`（漏传 / 注释掉均报错）。
#
# 外加一条结构性保护：空转保护——两类调用一个都没找到时硬失败。
set -euo pipefail

cd "$(dirname "$0")/.."

if [ ! -f tools/check_overlay_animation.sh ]; then
  echo "❌ 找不到 tools/check_overlay_animation.sh"
  exit 1
fi

failures=()
note_fail() { failures+=("$1"); }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

repo="$work/repo"
mkdir -p "$repo/tools" "$repo/packages/spb_ui/lib/src"
cp tools/check_overlay_animation.sh "$repo/tools/"
chmod +x "$repo/tools/check_overlay_animation.sh"

ui="$repo/packages/spb_ui/lib/src/demo.dart"

run_guard() {
  (cd "$repo" && bash tools/check_overlay_animation.sh 2>&1)
}

# ---------------------------------------------------------------------------
# 1) 没传 popUpAnimationStyle → 必须报错（并指出行号）
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(BuildContext context) {
  return PopupMenuButton<String>(
    popUpAnimationStyle: spbOverlayAnimationStyle(context),
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}

Widget b(BuildContext context) {
  return PopupMenuButton<String>(
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}
DART

out=$(run_guard) && {
  note_fail "未传 popUpAnimationStyle 的菜单未被检出（应报错却退出 0）"
} || true
case "$out" in
  *"弹层动画时长检查失败"*) ;;
  *) note_fail "报错文案不含「弹层动画时长检查失败」：$out" ;;
esac
case "$out" in
  *demo.dart:9*) ;;
  *) note_fail "未指出正确行号（期望 demo.dart:9）：$out" ;;
esac

# ---------------------------------------------------------------------------
# 2) 带泛型 / 不带泛型、带与不带空格 → 传了就放行
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(BuildContext context) {
  return PopupMenuButton<String>(
    popUpAnimationStyle: spbOverlayAnimationStyle(context),
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}

Widget b(BuildContext context) {
  return PopupMenuButton(
    popUpAnimationStyle: spbOverlayAnimationStyle(context),
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}
DART

if ! out=$(run_guard); then
  note_fail "已传 popUpAnimationStyle 的菜单被误报：$out"
fi

# ---------------------------------------------------------------------------
# 3) 带理由的豁免注释 → 必须放行
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(BuildContext context) {
  return PopupMenuButton<String>(
    popUpAnimationStyle: spbOverlayAnimationStyle(context),
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}

Widget b(BuildContext context) {
  // 弹层动画豁免：这条路径刻意对齐框架默认，见 §6.153 的说明。
  return PopupMenuButton<String>(
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}
DART

if ! out=$(run_guard); then
  note_fail "带理由的豁免注释被误报：$out"
fi

# ---------------------------------------------------------------------------
# 4) 豁免注释没写理由 → 必须报错
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(BuildContext context) {
  return PopupMenuButton<String>(
    popUpAnimationStyle: spbOverlayAnimationStyle(context),
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}

Widget b(BuildContext context) {
  // 弹层动画豁免：
  return PopupMenuButton<String>(
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}
DART

if out=$(run_guard); then
  note_fail "无理由的豁免注释被放行"
fi

# ---------------------------------------------------------------------------
# 5) 注释掉的 popUpAnimationStyle → 不算（必须报错）
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(BuildContext context) {
  return PopupMenuButton<String>(
    popUpAnimationStyle: spbOverlayAnimationStyle(context),
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}

Widget b(BuildContext context) {
  return PopupMenuButton<String>(
    // popUpAnimationStyle: spbOverlayAnimationStyle(context),
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}
DART

if out=$(run_guard); then
  note_fail "注释里的 popUpAnimationStyle 被当成真参数放行"
fi

# ---------------------------------------------------------------------------
# 6) 空转保护：没有 PopupMenuButton → 必须硬失败
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a() => const SizedBox.shrink();
DART

if out=$(run_guard); then
  note_fail "没有任何 PopupMenuButton 时仍报通过（空转）"
fi
case "$out" in
  *"空转"*) ;;
  *) note_fail "空转保护的报错文案不含「空转」：$out" ;;
esac

# ---------------------------------------------------------------------------
# 7) showModalBottomSheet 没传 sheetAnimationStyle → 必须报错
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(BuildContext context) {
  return PopupMenuButton<String>(
    popUpAnimationStyle: spbOverlayAnimationStyle(context),
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}

Future<void> b(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    builder: (_) => const SizedBox.shrink(),
  );
}
DART

out=$(run_guard) && {
  note_fail "未传 sheetAnimationStyle 的底部弹层未被检出（应报错却退出 0）"
} || true
case "$out" in
  *"弹层动画时长检查失败"*) ;;
  *) note_fail "底部弹层报错文案不含「弹层动画时长检查失败」：$out" ;;
esac
case "$out" in
  *demo.dart:9*) ;;
  *) note_fail "未指出底部弹层正确行号（期望 demo.dart:9）：$out" ;;
esac

# ---------------------------------------------------------------------------
# 8) showModalBottomSheet 传了 sheetAnimationStyle（含泛型）→ 放行
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(BuildContext context) {
  return PopupMenuButton<String>(
    popUpAnimationStyle: spbOverlayAnimationStyle(context),
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}

Future<void> b(BuildContext context) {
  return showModalBottomSheet<String>(
    context: context,
    sheetAnimationStyle: spbSheetAnimationStyle(context),
    builder: (_) => const SizedBox.shrink(),
  );
}
DART

if ! out=$(run_guard); then
  note_fail "已传 sheetAnimationStyle 的底部弹层被误报：$out"
fi

# ---------------------------------------------------------------------------
# 9) 注释掉的 sheetAnimationStyle → 不算（必须报错）
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(BuildContext context) {
  return PopupMenuButton<String>(
    popUpAnimationStyle: spbOverlayAnimationStyle(context),
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}

Future<void> b(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    // sheetAnimationStyle: spbSheetAnimationStyle(context),
    builder: (_) => const SizedBox.shrink(),
  );
}
DART

if out=$(run_guard); then
  note_fail "注释里的 sheetAnimationStyle 被当成真参数放行"
fi

# ---------------------------------------------------------------------------
# 10) 直接构造 ModalBottomSheetRoute 没传 sheetAnimationStyle → 必须报错
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(BuildContext context) {
  return PopupMenuButton<String>(
    popUpAnimationStyle: spbOverlayAnimationStyle(context),
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}

Route<void> b(BuildContext context) {
  return ModalBottomSheetRoute<void>(
    isScrollControlled: true,
    builder: (_) => const SizedBox.shrink(),
  );
}
DART

out=$(run_guard) && {
  note_fail "未传 sheetAnimationStyle 的 ModalBottomSheetRoute 未被检出（应报错却退出 0）"
} || true
case "$out" in
  *demo.dart:9*) ;;
  *) note_fail "未指出 ModalBottomSheetRoute 正确行号（期望 demo.dart:9）：$out" ;;
esac

# ---------------------------------------------------------------------------
# 11) ModalBottomSheetRoute 传了 sheetAnimationStyle → 放行
# ---------------------------------------------------------------------------
cat > "$ui" <<'DART'
Widget a(BuildContext context) {
  return PopupMenuButton<String>(
    popUpAnimationStyle: spbOverlayAnimationStyle(context),
    itemBuilder: (_) => const <PopupMenuEntry<String>>[],
  );
}

Route<void> b(BuildContext context) {
  return ModalBottomSheetRoute<void>(
    isScrollControlled: true,
    sheetAnimationStyle: spbSheetAnimationStyle(context),
    builder: (_) => const SizedBox.shrink(),
  );
}
DART

if ! out=$(run_guard); then
  note_fail "已传 sheetAnimationStyle 的 ModalBottomSheetRoute 被误报：$out"
fi

# ---------------------------------------------------------------------------
if [ ${#failures[@]} -gt 0 ]; then
  echo "❌ check_overlay_animation 自测失败："
  for f in "${failures[@]}"; do
    echo "   - $f"
  done
  exit 1
fi

echo "✅ check_overlay_animation 自测通过（11 项）"
