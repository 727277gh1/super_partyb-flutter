#!/usr/bin/env bash
# 守卫：对话页的行根不得包 `SpbFadeIn`。
#
# ## 它防的是什么
#
# §6.148 记录过一次试行与回滚：给「尾部那一行」包 `SpbFadeIn`（淡入 + 4px
# 上移）之后，两条既有不变量被打破——
#
#   1. 行的根渲染对象从 `RenderRepaintBoundary` 变成 `RenderOpacity`，
#      长对话滚动的重绘边界失效（`conversation_page_long_scroll_test` 红）；
#   2. 行级多包一层会插进 `TimelineRowMeasure` 与 `SelectionContainer` 的
#      注册顺序之间，选区算 bounding box 时行还没布局（perf 用例抛
#      `RenderBox was not laid out`）。
#
# 这两条都不是「看起来差一点」而是正确性问题，但下一个人加动效时不会有
# 任何测试提前变红——所以用守卫把结论钉住：**对话页要用淡入就写在气泡
# 内部（`_maybeHighlight` 那种装饰层），不要包行根**。
#
# ## 判定规则
#
# 只查 `packages/spb_features/lib/src/chat/conversation_page.dart` 里的
# `SpbFadeIn(`（注释里的不算）。`spb_features` 其它文件（列表页、搜索页）
# 用它是对的——那里的内容是整块替换，不是时间线行。
#
# ## 空转保护
#
# 扫描路径写错会「通过」。故要求 `SpbFadeIn(` 在整个 `spb_features/lib`
# 至少出现一次（当前有 3 处），否则硬失败。
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

python3 <<'PY'
import pathlib
import sys

FORBIDDEN = pathlib.Path(
    'packages/spb_features/lib/src/chat/conversation_page.dart'
)
SCOPE = pathlib.Path('packages/spb_features/lib')

if not FORBIDDEN.is_file():
    print(f'❌ 找不到 {FORBIDDEN}')
    sys.exit(1)

hits = []
for lineno, line in enumerate(FORBIDDEN.read_text(encoding='utf-8').splitlines(), 1):
    code = line.split('//', 1)[0]
    if 'SpbFadeIn(' in code:
        hits.append((lineno, line.strip()))

total = sum(
    f.read_text(encoding='utf-8').count('SpbFadeIn(')
    for f in SCOPE.rglob('*.dart')
)

if total == 0:
    print('❌ 空转：spb_features/lib 里没有任何 SpbFadeIn( 调用，扫描范围可能写错了')
    sys.exit(1)

if hits:
    print(f'❌ 对话页行根不得包 SpbFadeIn（§6.148 回滚原因）：{len(hits)} 处')
    for lineno, text in hits:
        print(f'   {FORBIDDEN}:{lineno}')
        print(f'      {text}')
    print()
    print('改法：')
    print('  • 整块内容替换（列表过滤 / 搜索结果）→ SpbFadeIn 是对的，放在列表页')
    print('  • 时间线里要淡入 → 写在气泡内部的装饰层（参考 _maybeHighlight）')
    print('  • 逐行错峰入场 → SpbEntranceFade（它也不包对话页行根）')
    sys.exit(1)

print(f'✅ 对话页行根未被 SpbFadeIn 包裹（spb_features/lib 共 {total} 处 SpbFadeIn）')
PY
