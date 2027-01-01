#!/usr/bin/env bash
# 守卫：1px 装饰性描边 / 分隔线必须走 `SpbLine.hairline(scheme)`（§6.121）。
#
# ## 它防的是什么
#
# `outlineVariant` 映射 webapp 的 `--border`：浅色 `#DBE0E1`、深色 `#1E4651`。
# 浅色下它落在 `#F7FCFD` 上只有 1.29:1，几乎看不见；深色下落在 `#060A0C` 上
# 是 **1.94:1**——同一个颜色，两套亮度差了一个量级，于是深色界面里每张卡片、
# 每一条分区都描了一圈亮边。清扫（`SpbLine.hairline`，0.5 alpha）之后若没有
# 守卫，下一个页面照旧写 `Border.all(color: scheme.outlineVariant)`，几周后
# 又回到原点（§6.78 的教训：清扫没有守卫必然回流）。
#
# ## 判定规则
#
# 代码行里出现 `outlineVariant` 即命中，除非：
#   - 走令牌 `SpbLine.hairline(scheme)`（本行不含 `outlineVariant`，自然放行）；
#   - 自带透明度 `outlineVariant.withValues(...)`（已自行定档）；
#   - 是 `ColorScheme` 角色赋值 `outlineVariant: p.border,`（映射本身，不是用法）；
#   - 该行或**前两行**有 `细线守卫豁免：<理由>`（理由非空）。
#
# 用就地注释而不是白名单：白名单会随重构腐化，且新增项需要「记得去加白名单」
# ——那正是本脚本想避免的「靠人记得」。控件边界（输入框 / 按钮 / 把手 /
# 拖放区）与数据标记（图表网格 / 轨道刻度 / 引用条）不该弱化，就地写豁免。
#
# ## 为什么扫这些路径
#
# `packages/spb_ui/lib`、`packages/spb_features/lib`、`apps/*/lib`，外加
# `packages/spb_design/lib/src/theme.dart`（组件主题里也有分隔线）。不扫
# `spb_design/lib/src/tokens.dart`：令牌本身就住在那里。
#
# ## 空转保护
#
# 扫描路径写错会扫到 0 个文件却报「通过」。故要求至少命中一处
# `SpbLine.hairline(` 调用，否则硬失败。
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
theme = pathlib.Path('packages/spb_design/lib/src/theme.dart')
if theme.is_file():
    FILES.append(theme)

ROLE_ASSIGNMENT = re.compile(r'\boutlineVariant\s*:\s*p\.border\b')
ALPHA_MANAGED = re.compile(r'\boutlineVariant\s*\.\s*withValues\s*\(')
MARKER = re.compile(r'细线守卫豁免[：:]\s*\S')
TOKEN_USE = re.compile(r'\bSpbLine\.hairline\(')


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
        if 'outlineVariant' not in code:
            continue
        if ROLE_ASSIGNMENT.search(code) or ALPHA_MANAGED.search(code):
            continue
        if exempted(lines, i):
            continue
        violations.append((path, i + 1, lines[i].strip()))

if token_calls == 0:
    print(
        '❌ 空转：扫描范围内没有任何 `SpbLine.hairline(` 调用——路径或令牌名可能已改动。',
        file=sys.stderr,
    )
    sys.exit(1)

if violations:
    print(f'❌ 细线令牌检查失败（{len(violations)} 处）：', file=sys.stderr)
    for path, line_no, text in violations:
        print(f'   {path}:{line_no}', file=sys.stderr)
        print(f'      {text}', file=sys.stderr)
    print('', file=sys.stderr)
    print('改法（令牌见 packages/spb_design/lib/src/tokens.dart）：', file=sys.stderr)
    print('  • 卡片 / 分区 / 分隔线 → `SpbLine.hairline(scheme)`（0.5 alpha）', file=sys.stderr)
    print('  • 控件边界（输入框 / 按钮 / 把手 / 拖放区）与数据标记（网格 / 刻度）', file=sys.stderr)
    print('    保持不透明，并在该行或前两行写：', file=sys.stderr)
    print('    // 细线守卫豁免：<为什么它不是装饰性描边>', file=sys.stderr)
    sys.exit(1)

print(f'✅ 细线令牌检查通过（{token_calls} 处走 SpbLine.hairline）')
PY
