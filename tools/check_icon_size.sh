#!/usr/bin/env bash
# 守卫：图标尺寸只能来自 `SpbIconSize` 令牌（或 `SpbSpacing` / `SpbIconSize.*`）。
#
# ## 它防的是什么
#
# 上提前全仓有 32 处 `size: 18` / `size: 20` / `size: 16` / `size: 48` /
# `size: 56` 的字面量，且同一页里 18 与 20 同时出现（`assistant_page` 两处
# 状态图标）——没人知道哪个是「有意更小」，哪个是随手写的。令牌化之后若没有
# 守卫，下一个图标照旧写 `size: 18`，几周后又回到原点（§6.78 的教训：清扫
# 没有守卫必然回流）。
#
# ## 判定规则
#
# `size: <数字>`（`Icon` / `SpbSpinner` / `IconThemeData` 都算）。令牌写法
# （`size: SpbIconSize.inline`、`size: size`）自然放行。
#
# 命中后要求该行或**前两行**有 `图标守卫豁免：<理由>`（理由非空）。
# 用就地注释而不是白名单：白名单会随重构腐化，且新增项需要「记得去加白名单」
# ——那正是本脚本想避免的「靠人记得」。
#
# ## 为什么只扫 UI 三处
#
# `packages/spb_ui/lib`、`packages/spb_features/lib`、`apps/*/lib`。
# 不扫 `spb_domain` / `spb_api` / `spb_models`：那里的 `size:` 是**数据字段**
# （例如上传任务的 `size: 0`），不是渲染尺寸，扫进来只会得到假红。
# 不扫 `spb_design/lib`：令牌本身就住在那里。
#
# ## 为什么扫 `lib/` 而不扫 `test/`
#
# 测试里断言尺寸是**读值**（`expect(icon.size, 16)`），不是渲染；扫进来只会
# 得到一堆假红。
#
# ## 空转保护
#
# 扫描路径写错会扫到 0 个文件却报「通过」。故要求至少命中一处 `SpbIconSize.`
# 调用，否则硬失败。
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

python3 <<'PY'
import pathlib
import re
import sys

ROOTS = [
    pathlib.Path('packages/spb_ui/lib'),
    pathlib.Path('packages/spb_features/lib'),
    *sorted(pathlib.Path('apps').glob('*/lib')),
]

FILES = sorted(
    p for root in ROOTS if root.is_dir() for p in root.rglob('*.dart') if p.is_file()
)

NUMERIC_SIZE = re.compile(r'\bsize:\s*[0-9]+(?:\.[0-9]+)?')
MARKER = re.compile(r'图标守卫豁免[：:]\s*\S')
TOKEN_USE = re.compile(r'\bSpbIconSize\.')


def strip_strings(line: str) -> str:
    out = []
    quote = None
    escaped = False
    for ch in line:
        if quote:
            if escaped:
                escaped = False
            elif ch == '\\':
                escaped = True
            elif ch == quote:
                quote = None
            continue
        if ch in ('"', "'"):
            quote = ch
            continue
        out.append(ch)
    return ''.join(out)


def code_part(line: str) -> str:
    text = strip_strings(line)
    idx = text.find('//')
    return text if idx < 0 else text[:idx]


def exempted(lines, i) -> bool:
    for j in (i, i - 1, i - 2):
        if j >= 0 and MARKER.search(lines[j]):
            return True
    return False


violations = []
token_calls = 0

for path in FILES:
    lines = path.read_text(encoding='utf-8').split('\n')
    codes = [code_part(raw) for raw in lines]
    for i, code in enumerate(codes):
        if TOKEN_USE.search(code):
            token_calls += 1
        if not NUMERIC_SIZE.search(code):
            continue
        if exempted(lines, i):
            continue
        violations.append((path, i + 1, lines[i].strip()))

if token_calls == 0:
    print(
        '❌ 空转：扫描范围内没有任何 `SpbIconSize.` 调用——路径或包名可能已改动。',
        file=sys.stderr,
    )
    sys.exit(1)

if violations:
    print(f'❌ 图标尺寸令牌检查失败（{len(violations)} 处）：', file=sys.stderr)
    for path, line_no, text in violations:
        print(f'   {path}:{line_no}', file=sys.stderr)
        print(f'      {text}', file=sys.stderr)
    print(
        '\n改法（令牌见 packages/spb_design/lib/src/tokens.dart）：\n'
        '  • 行内 / 按钮内 / 状态条 → `SpbIconSize.inline`（16）\n'
        '  • 紧凑工具条（高度受限宿主） → `SpbIconSize.compact`（18）\n'
        '  • 列表前导 / 活动卡 → `SpbIconSize.list`（20）\n'
        '  • 独立图标 → `SpbIconSize.standalone`（24）；大图标 → `hero`（48）\n'
        '确实只能写字面量时，在该行或前两行写：\n'
        '  // 图标守卫豁免：<为什么这里不能用令牌>',
        file=sys.stderr,
    )
    sys.exit(1)

print(f'✅ 图标尺寸令牌检查通过（{len(FILES)} 个文件、{token_calls} 处 SpbIconSize 调用）')
PY
