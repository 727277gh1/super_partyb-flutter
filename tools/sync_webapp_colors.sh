#!/usr/bin/env bash
# 同步 webapp 的色彩真源（`apps/webapp/src/app/globals.css`）到本仓库的
# vendored fixture 与生成令牌（`spb_design`）。
#
# ## 它解决什么
#
# 客户端与 webapp 此前有**三套品牌色**：webapp `--primary` 是墨青
# `hsl(189 100% 24%)`，客户端 `SpbTheme` 的 seed 还是旧 webapp 的蓝紫
# `#5B6ABF`（注释「取自 webapp 的 accent」已过期），品牌 logo 又是另一个蓝
# `#1a5cd7`。手工抄色值必然漂移，故以 webapp 的 CSS 变量为**唯一真源**：
#
#   - `packages/spb_design/test/fixtures/webapp_colors.json`：原始 CSS 变量
#     （light / dark 两套），供守卫测试与 webapp 对拍；
#   - `packages/spb_design/lib/src/webapp_palette.dart`：解析 + 派生后的 Dart
#     常量（含 M3 容器色 `*Container` / `on*Container` 的推导）。
#
# ## 为什么是 vendored 副本 + 手动脚本，而不是 CI 拉取
#
# 本仓库的 CI 与构建全在 GitHub Actions（AGENTS.md §8），到不了
# `<gitea-host>`（私有 + 内网）。所以对拍只能读仓库内的副本：本脚本负责刷新，
# 守卫测试（`packages/spb_design/test/webapp_palette_test.dart`）负责比对。
#
# ## 用法
#
#   bash tools/sync_webapp_colors.sh                       # 用默认路径找 webapp
#   WEBAPP_GLOBALS_CSS=/path/to/globals.css bash tools/sync_webapp_colors.sh
#
# 跑完把 fixture 与 `webapp_palette.dart` 一起提交，再跑
# `(cd packages/spb_design && flutter test)` 与 golden 更新。
#
# ## 派生规则（改这里要同步改文档 §6.138）
#
# webapp 用 `bg-primary/10` 这类 alpha 混合表达容器底，M3 的
# `*Container` / `on*Container` 是独立角色，故由本脚本推导：
#
#   container = mix(background, color, alpha)
#     alpha：light 0.08 / dark 0.18（实测：浅色下 on 色对容器 ≥ 4.5，
#            且容器与页面底对比 > 1.05；深色同理）
#   onContainer = color
#     ⚠️ 例外：highlight（暖橙）在浅色下对混合容器只有 3.96:1，故
#        onHighlightContainer = mix(highlight, foreground, 0.30)
#        （实测 light 6.04 / dark 8.24）。
#   secondaryContainer = secondary，onSecondaryContainer = foreground
#   tertiary = 可读的 highlight 强调色（M3 的第三色承载品牌暖橙）：
#     light = mix(highlight, foreground, 0.25)（原值对页面底仅 4.39:1，不足 AA）
#     dark  = highlight（对页面底 8.22:1，无需调整）
#     onTertiary = highlight-foreground（实测 light 6.44 / dark 8.1）
set -euo pipefail

cd "$(dirname "$0")/.."

SRC="${WEBAPP_GLOBALS_CSS:-../super_partyb/apps/webapp/src/app/globals.css}"
FIXTURE="packages/spb_design/test/fixtures/webapp_colors.json"
DART="packages/spb_design/lib/src/webapp_palette.dart"

if [ ! -f "$SRC" ]; then
  echo "找不到 webapp 样式真源：$SRC" >&2
  echo "同机开发时默认读 ../super_partyb/apps/webapp/src/app/globals.css；" >&2
  echo "否则用 WEBAPP_GLOBALS_CSS=<path> 指定。" >&2
  exit 1
fi

python3 - "$SRC" "$FIXTURE" "$DART" <<'PY'
import colorsys
import json
import re
import sys

src, fixture_path, dart_path = sys.argv[1], sys.argv[2], sys.argv[3]
css = open(src, encoding='utf-8').read()

# 去掉注释，避免注释里的 `--xxx:` 被当成变量。
css = re.sub(r'/\*.*?\*/', '', css, flags=re.S)


def block(selector):
    m = re.search(re.escape(selector) + r'\s*\{', css)
    if not m:
        raise SystemExit(f'找不到 CSS 块 {selector}')
    start = m.end()
    depth = 1
    i = start
    while i < len(css) and depth:
        if css[i] == '{':
            depth += 1
        elif css[i] == '}':
            depth -= 1
        i += 1
    if depth:
        raise SystemExit(f'CSS 块 {selector} 未闭合')
    return css[start:i - 1]


# 只收主题语义色；字体/圆角/字号/中性原色阶（neutral-*）不是主题语义，跳过。
SKIP = re.compile(r'^--(font|radius|text|neutral)')
COLOR = re.compile(
    r'^(?P<h>-?\d+(?:\.\d+)?)\s+(?P<s>\d+(?:\.\d+)?)%\s+(?P<l>\d+(?:\.\d+)?)%'
    r'(?:\s*/\s*(?P<a>[\d.]+))?$'
)


def parse_vars(text):
    out = {}
    for line in text.splitlines():
        line = line.strip()
        m = re.match(r'^(--[a-z0-9-]+)\s*:\s*(.+?)\s*;', line)
        if not m:
            continue
        name, value = m.group(1), m.group(2).strip()
        if SKIP.match(name):
            continue
        if not COLOR.match(value):
            continue
        out[name] = value
    return out


light = parse_vars(block(':root'))
dark = parse_vars(block('.dark'))

# dark 必须覆盖全部 light 语义色（否则派生会缺值）。
missing = sorted(set(light) - set(dark))
if missing:
    raise SystemExit(f'.dark 缺少变量：{missing}')


def to_rgb(name, value):
    m = COLOR.match(value)
    h = float(m.group('h')) % 360
    s = float(m.group('s')) / 100
    l = float(m.group('l')) / 100
    r, g, b = colorsys.hls_to_rgb(h / 360, l, s)
    return (r, g, b)


def to_int(rgb, alpha=1.0):
    r, g, b = (round(c * 255) for c in rgb)
    a = round(alpha * 255)
    return (a << 24) | (r << 16) | (g << 8) | b


def mix(a, b, t):
    return tuple(a[i] * (1 - t) + b[i] * t for i in range(3))


def field(var):
    return re.sub(r'^--', '', var).replace('-', '_')


def camel(name):
    parts = name.split('_')
    return parts[0] + ''.join(p[:1].upper() + p[1:] for p in parts[1:])


# 变量顺序：稳定输出（避免 diff 抖动）。
names = sorted(light)

raw = {}
derived = {}
for theme_name, table in (('light', light), ('dark', dark)):
    raw[theme_name] = {camel(field(n)): to_int(to_rgb(n, table[n]),
                                   float(COLOR.match(table[n]).group('a') or 1))
                       for n in names}
    rgb = {camel(field(n)): to_rgb(n, table[n]) for n in names}
    alpha = 0.08 if theme_name == 'light' else 0.18
    bg = rgb['background']
    fg = rgb['foreground']
    d = {}
    for key, var in (
        ('primary', 'primary'),
        ('error', 'destructive'),
        ('highlight', 'highlight'),
        ('success', 'success'),
        ('warning', 'warning'),
        ('info', 'info'),
        ('reasoning', 'reasoning'),
        ('aiAgent', 'aiAgent'),
    ):
        cont = mix(bg, rgb[var], alpha)
        d[f'{key}Container'] = to_int(cont)
        if key == 'highlight':
            # 浅色暖橙对混合容器不足 4.5:1，前景混入 foreground 加深。
            d[f'on{key[0].upper()}{key[1:]}Container'] = to_int(
                mix(rgb[var], fg, 0.30)
            )
        else:
            d[f'on{key[0].upper()}{key[1:]}Container'] = to_int(rgb[var])
    d['secondaryContainer'] = to_int(rgb['secondary'])
    d['onSecondaryContainer'] = to_int(fg)
    if theme_name == 'light':
        d['tertiary'] = to_int(mix(rgb['highlight'], fg, 0.25))
    else:
        d['tertiary'] = to_int(rgb['highlight'])
    d['onTertiary'] = to_int(rgb['highlightForeground'])
    derived[theme_name] = d

# ---- 写 fixture（原始 CSS 值，供守卫测试对拍）----
fixture = {
    'source': 'super_partyb/apps/webapp/src/app/globals.css',
    'light': light,
    'dark': dark,
}
with open(fixture_path, 'w', encoding='utf-8') as f:
    json.dump(fixture, f, ensure_ascii=False, indent=2, sort_keys=True)
    f.write('\n')

# ---- 写 Dart 生成物 ----
fields = []
for n in names:
    fields.append(camel(field(n)))
for k in sorted(derived['light']):
    fields.append(k)

header = '''// GENERATED — 由 tools/sync_webapp_colors.sh 从 webapp globals.css 生成，勿手改。
//
// 真源：super_partyb/apps/webapp/src/app/globals.css 的 :root / .dark。
// 修改流程：改 webapp 样式 → 跑 tools/sync_webapp_colors.sh → 跑
// packages/spb_design 测试与 golden。
//
// `*Container` / `on*Container` 是 M3 角色的派生值（webapp 用 alpha 混合
// 表达容器底），推导规则写在同一脚本的文件头注释里。
import 'package:flutter/painting.dart';

/// webapp 色彩真源（明暗两套）的生成令牌。
///
/// 字段对应 CSS 变量（`--ai-agent` → [aiAgent]），派生色见 [primaryContainer]
/// 等。`spb_design` 的 [SpbTheme] 把它映射到 Material 3 的 ColorScheme，
/// `SpbStatusColors` / `SpbBrandColors` 承载 M3 没有槽位的语义色。
class SpbWebappPalette {
  const SpbWebappPalette({
'''

body = []
for f in sorted(set(fields)):
    body.append(f'    required this.{f},')
ctor = '\n'.join(body)
decl = []
for f in sorted(set(fields)):
    decl.append(f'  final Color {f};')
decls = '\n'.join(decl)


def instance(name, table, extra):
    values = {**table, **extra}
    rows = '\n'.join(
        f'    {f}: Color(0x{values[f]:08X}),' for f in sorted(values)
    )
    return f'  static const SpbWebappPalette {name} = SpbWebappPalette(\n{rows}\n  );'


content = (
    header
    + ctor
    + '\n  });\n\n'
    + decls
    + '\n\n'
    + instance('light', raw['light'], derived['light'])
    + '\n\n'
    + instance('dark', raw['dark'], derived['dark'])
    + '\n}\n'
)
with open(dart_path, 'w', encoding='utf-8') as f:
    f.write(content)

print(f'已写入 {fixture_path} 与 {dart_path}')
PY

echo "⚠️ 颜色真源已刷新：请跑 (cd packages/spb_design && flutter test) 与 golden 更新。"
