#!/usr/bin/env bash
# 守卫：`IconButton` 必须带 `tooltip` 或 `semanticLabel`（否则只有图标）。
#
# ## 它防的是什么
#
# 图标按钮的**唯一含义**是图标本身：鼠标悬停看不到名字、读屏只会念「按钮」。
# 全仓 92 个 `IconButton` 里 91 个已带 `tooltip:`（§6.118 / §6.127 的可访问性
# 批次），剩下 1 个把 `semanticLabel` 写在 `Icon` 上——读屏能读，但鼠标用户
# 仍然看不到提示。没有守卫的话，下一个图标按钮照旧「只有图标」，而且任何
# 测试都不会变红。
#
# ## 判定规则
#
# 取 `IconButton(` 的**参数区**（按括号配平，跳过字符串与注释），要求其中出现
# `tooltip:` 或 `semanticLabel:`（前者给鼠标用户、后者给读屏；两者都算有名字）。
# 确实无法给名字（纯装饰、旁边已有完整文案）时，在该调用前两行内写
# `// 图标按钮豁免：<理由>`。
#
# ## 为什么扫 UI 三处
#
# `packages/spb_ui/lib`、`packages/spb_features/lib`、`apps/*/lib`。
# 与 `check_icon_size.sh` 同一范围：只有这三处会渲染按钮。
#
# ## 空转保护
#
# 扫描范围内一个 `IconButton(` 都没找到时硬失败——那通常意味着路径写错了，
# 而不是「全仓没有图标按钮」。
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

CALL = re.compile(r'\bIconButton\s*\(')
MARKER = re.compile(r'图标按钮豁免[：:]\s*\S')
LABEL = re.compile(r'\b(?:tooltip|semanticLabel)\s*:')


def args_of(src: str, open_idx: int) -> str:
    """取 `(` 之后的参数区（括号配平），**去掉注释与字符串内容**。

    去掉注释是必须的：否则 `// tooltip: '以后再加'` 会被当成真参数放行
    （自测第 5 项钉住这件事）。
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
total = 0

for path in FILES:
    src = path.read_text(encoding='utf-8')
    lines = src.split('\n')
    for m in CALL.finditer(src):
        total += 1
        args = args_of(src, m.end() - 1)
        if LABEL.search(args):
            continue
        line_idx = src[: m.start()].count('\n')
        if exempted(lines, line_idx):
            continue
        violations.append((path, line_idx + 1, lines[line_idx].strip()))

if total == 0:
    print(
        '❌ 空转：扫描范围内没有任何 `IconButton(` 调用——路径或包名可能已改动。',
        file=sys.stderr,
    )
    sys.exit(1)

if violations:
    print(f'❌ 图标按钮命名检查失败（{len(violations)} 处）：', file=sys.stderr)
    for path, line_no, text in violations:
        print(f'   {path}:{line_no}', file=sys.stderr)
        print(f'      {text}', file=sys.stderr)
    print(
        '\n改法：给 `IconButton` 加 `tooltip: \'…\'`（鼠标提示 + 读屏标签）；\n'
        '纯装饰或旁边已有完整文案时，在该行或前两行写：\n'
        '  // 图标按钮豁免：<为什么它不需要名字>',
        file=sys.stderr,
    )
    sys.exit(1)

print(f'✅ 图标按钮命名检查通过（{len(FILES)} 个文件、{total} 个 IconButton）')
PY
