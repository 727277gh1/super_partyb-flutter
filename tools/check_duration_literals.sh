#!/usr/bin/env bash
# 守卫：UI 层的 `Duration(milliseconds: N)` 必须来自 `SpbDuration` 令牌，
# 或就地写豁免说明。
#
# ## 它防的是什么
#
# §6.119 已经点过名：`group_deliverables_panel` 的展开箭头写死
# `Duration(milliseconds: 150)`（等同 `SpbDuration.fast`）——两端各写一个数，
# 同一操作在两端的反馈节奏就会漂移，这正是 `SpbDuration` 存在的理由。
# §6.139 又补了桌面端页面切换。但清扫没有守卫必然回流（§6.78 的教训）：
# 下一个人写 `AnimatedSize(duration: Duration(milliseconds: 200))` 不会有
# 任何测试变红。
#
# ## 判定规则
#
# 只查 `Duration(milliseconds: <数字>)`（含 `microseconds:`）：
#
# - **动画时长** → 改 `SpbDuration.instant/fast/normal/slow`
#   （80 / 150 / 220 / 320，均 < 500ms；改它们先看 `tokens_test.dart`）；
# - **功能性等待**（防抖、双击判定、轮询周期、超时）**不是动效**，
#   归零会坏功能（§6.119 的「不归零」清单）→ 就地写
#   `// 时长守卫豁免：<为什么它不是动效>`；
# - 减少动效（`MediaQuery.disableAnimations`）仍要调用方走
#   `SpbMotion.duration` / `SpbMotion.scrollTo`，本守卫不管这一层。
#
# ⚠️ 为什么**不**查 `Duration(seconds: N)`：UI 层里它几乎全是定时器 / 轮询
# 周期（`Timer.periodic(const Duration(seconds: 1), …)`），不是动效时长；
# 全拦下来只会逼出一屏豁免注释。
#
# ## 为什么只扫 UI 三处
#
# `packages/spb_ui/lib`、`packages/spb_features/lib`、`apps/*/lib`。
# `spb_platform` / `spb_api` 的毫秒数基本都是超时与轮询（功能），
# 扫进来只会得到假红。不扫 `spb_design/lib`：令牌本身就住在那里。
#
# ## 为什么扫 `lib/` 而不扫 `test/`
#
# 测试里 `pump(const Duration(milliseconds: 200))` 是**时间推进**，不是渲染
# 参数；扫进来只会得到一堆假红。
#
# ## 空转保护
#
# 扫描路径写错会扫到 0 个文件却报「通过」。故要求至少命中一处 `SpbDuration.`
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

LITERAL = re.compile(
    r'\bDuration\(\s*(?:milliseconds|microseconds)\s*:\s*[0-9]+(?:\.[0-9]+)?\s*\)'
)
MARKER = re.compile(r'时长守卫豁免[：:]\s*\S')
TOKEN_USE = re.compile(r'\bSpbDuration\.')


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
        if not LITERAL.search(code):
            continue
        if exempted(lines, i):
            continue
        violations.append((path, i + 1, lines[i].strip()))

if token_calls == 0:
    print(
        '❌ 空转：扫描范围内没有任何 `SpbDuration.` 调用——路径或包名可能已改动。',
        file=sys.stderr,
    )
    sys.exit(1)

if violations:
    print(f'❌ 动效时长令牌检查失败（{len(violations)} 处）：', file=sys.stderr)
    for path, line_no, text in violations:
        print(f'   {path}:{line_no}', file=sys.stderr)
        print(f'      {text}', file=sys.stderr)
    print(
        '\n改法（令牌见 packages/spb_design/lib/src/tokens.dart）：\n'
        '  • 微交互 / 状态过渡 → `SpbDuration.instant`（80）\n'
        '  • 按钮、展开、hover → `SpbDuration.fast`（150）\n'
        '  • 页面内过渡 → `SpbDuration.normal`（220）\n'
        '  • 较慢的入场 → `SpbDuration.slow`（320）\n'
        '减少动效还要经 `SpbMotion.duration(context, …)` 归零。\n'
        '功能性等待（防抖 / 轮询 / 超时 / 双击判定）不是动效，在该行或前两行写：\n'
        '  // 时长守卫豁免：<为什么它不是动效>',
        file=sys.stderr,
    )
    sys.exit(1)

print(f'✅ 动效时长令牌检查通过（{len(FILES)} 个文件、{token_calls} 处 SpbDuration 调用）')
PY
