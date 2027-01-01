#!/usr/bin/env bash
# 守卫：弹层动画参数必须显式传入（§6.153）。
#
# ## 它防的是什么
#
# 框架给弹出菜单的默认时长是 300ms（`_kMenuDuration`）、曲线是
# `Curves.linear`——比本仓的 `SpbDuration.fast`（150ms）+ `SpbCurves.standard`
# 慢一倍，匀速弹出没有减速收尾，观感「拖」且「网页」。
# `showModalBottomSheet` 默认进入 250ms / 退出 200ms，同样慢于本仓节奏。
#
# 框架**没有主题级入口**（`PopupMenuThemeData` / `BottomSheetThemeData` 都没有
# `animationStyle` 字段），只能调用点逐个传：
# - `PopupMenuButton` → `popUpAnimationStyle: spbOverlayAnimationStyle(context)`
# - `showModalBottomSheet` → `sheetAnimationStyle: spbSheetAnimationStyle(context)`
# 没有守卫的话，新加一个弹层就会静默退回框架默认，任何测试都不会变红。
#
# ## 判定规则
#
# 取调用点的**参数区**（按括号配平，跳过字符串与注释），要求其中出现对应参数。
# 确实不需要（例如刻意保留框架默认）时，在该调用前两行内写
# `// 弹层动画豁免：<理由>`。
#
# ## 扫描范围
#
# `packages/spb_ui/lib`、`packages/spb_features/lib`、`apps/*/lib`
# （与 `check_icon_tooltip.sh` 同范围：只有这三处会渲染弹层）。
#
# ## 空转保护
#
# 两类调用一个都没找到时硬失败——那通常意味着路径写错了。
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

TARGETS = [
    (
        'PopupMenuButton',
        re.compile(r'\bPopupMenuButton\s*(?:<[^>()]*>)?\s*\('),
        re.compile(r'\bpopUpAnimationStyle\s*:'),
        'popUpAnimationStyle: spbOverlayAnimationStyle(context),',
    ),
    (
        'showModalBottomSheet',
        re.compile(r'\bshowModalBottomSheet\s*(?:<[^>()]*>)?\s*\('),
        re.compile(r'\bsheetAnimationStyle\s*:'),
        'sheetAnimationStyle: spbSheetAnimationStyle(context),',
    ),
    (
        'ModalBottomSheetRoute',
        re.compile(r'\bModalBottomSheetRoute\s*(?:<[^>()]*>)?\s*\('),
        re.compile(r'\bsheetAnimationStyle\s*:'),
        'sheetAnimationStyle: spbSheetAnimationStyle(context),',
    ),
]
MARKER = re.compile(r'弹层动画豁免[：:]\s*\S')


def args_of(src: str, open_idx: int) -> str:
    """取 `(` 之后的参数区（括号配平），**去掉注释与字符串内容**。

    去掉注释是必须的：否则 `// popUpAnimationStyle: …` 会被当成真参数放行。
    """
    depth = 1
    i = open_idx
    quote = None
    escaped = False
    line_comment = False
    block_comment = False
    out = []
    while i < len(src) and depth:
        ch = src[i]
        nxt = src[i + 1] if i + 1 < len(src) else ''
        if line_comment:
            if ch == '\n':
                line_comment = False
                out.append(ch)
            i += 1
            continue
        if block_comment:
            if ch == '*' and nxt == '/':
                block_comment = False
                i += 2
                continue
            i += 1
            continue
        if quote:
            if escaped:
                escaped = False
            elif ch == '\\':
                escaped = True
            elif ch == quote:
                quote = None
            i += 1
            continue
        if ch == '/' and nxt == '/':
            line_comment = True
            i += 2
            continue
        if ch == '/' and nxt == '*':
            block_comment = True
            i += 2
            continue
        if ch in ('"', "'"):
            quote = ch
            i += 1
            continue
        if ch == '(':
            depth += 1
        elif ch == ')':
            depth -= 1
            if depth == 0:
                break
        out.append(ch)
        i += 1
    return ''.join(out)


def exempted(lines, line_idx: int) -> bool:
    for j in (line_idx, line_idx - 1, line_idx - 2):
        if j >= 0 and MARKER.search(lines[j]):
            return True
    return False


violations = []
counts = {name: 0 for name, _, _, _ in TARGETS}

for path in FILES:
    src = path.read_text(encoding='utf-8')
    lines = src.split('\n')
    for name, call_re, param_re, fix in TARGETS:
        for m in call_re.finditer(src):
            # 跳过注释里的调用示例（例如 `/// showModalBottomSheet(...)`）。
            line_start = src.rfind('\n', 0, m.start()) + 1
            if src[line_start:m.start()].lstrip().startswith('//'):
                continue
            counts[name] += 1
            args = args_of(src, m.end() - 1)
            if param_re.search(args):
                continue
            line_idx = src[: m.start()].count('\n')
            if exempted(lines, line_idx):
                continue
            violations.append((path, line_idx + 1, lines[line_idx].strip(), fix))

total = sum(counts.values())

if total == 0:
    print(
        '❌ 空转：扫描范围内没有任何 `PopupMenuButton(` / `showModalBottomSheet(` / `ModalBottomSheetRoute(` 调用——路径或包名可能已改动。',
        file=sys.stderr,
    )
    sys.exit(1)

if violations:
    print(f'❌ 弹层动画时长检查失败（{len(violations)} 处）：', file=sys.stderr)
    for path, line_no, text, fix in violations:
        print(f'   {path}:{line_no}', file=sys.stderr)
        print(f'      {text}', file=sys.stderr)
        print(f'      → 加 `{fix}`', file=sys.stderr)
    print(
        '\n改法：给 `PopupMenuButton` 加 `popUpAnimationStyle: spbOverlayAnimationStyle(context),`；\n'
        '给 `showModalBottomSheet` / `ModalBottomSheetRoute` 加 `sheetAnimationStyle: spbSheetAnimationStyle(context),`；\n'
        '确实要保留框架默认时，在该行或前两行写：\n'
        '  // 弹层动画豁免：<为什么它要保留默认>',
        file=sys.stderr,
    )
    sys.exit(1)

summary = '、'.join(f'{n} 个 {name}' for name, _, _, _ in TARGETS for n in [counts[name]])
print(f'✅ 弹层动画时长检查通过（{len(FILES)} 个文件、{summary}）')
PY
