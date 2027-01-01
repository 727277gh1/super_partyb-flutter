#!/usr/bin/env bash
# 守卫：XML 注释里不得出现连续两个连字符（`--`）。
#
# ## 它防的是什么
#
# XML 规范禁止注释内容出现 `--`。写文档式注释时顺手引用 CSS 变量名
# （`` `--primary` ``）就会踩到，而**本机不构建 Android/iOS 时完全看不出来**：
# `flutter test` / `dart analyze` 全绿，只有 `:app:packageReleaseResources`
# 或 Xcode 才报错。
#
# 2026-12 实际发生过：`values/colors.xml` 的注释里写了 `` `--primary` ``，
# CI 的 build-android 跑了 6 分钟后红在
#
#     values/colors.xml:4:40: Error: The string "--" is not permitted within comments.
#
# 扫描范围是 `apps/` 与 `packages/` 下的 XML 系文件（Android `res/**`、
# iOS `*.storyboard` / `*.xib` / `*.plist`），跳过 `build/` 与 `.dart_tool/`。
set -euo pipefail

cd "$(dirname "$0")/.."

python3 - <<'PY'
import pathlib
import re
import sys

SUFFIXES = ('.xml', '.storyboard', '.xib', '.plist')
SKIP_DIRS = {'build', '.dart_tool', '.git', 'ephemeral'}

bad = []
for root in (pathlib.Path('apps'), pathlib.Path('packages')):
    for path in root.rglob('*'):
        if path.suffix not in SUFFIXES:
            continue
        if SKIP_DIRS & set(path.parts):
            continue
        text = path.read_text(encoding='utf-8', errors='ignore')
        for match in re.finditer(r'<!--(.*?)-->', text, re.S):
            if '--' in match.group(1):
                line = text[: match.start()].count('\n') + 1
                bad.append(f'{path}:{line}')

if bad:
    print('❌ XML 注释含 `--`（XML 规范禁止，Android/iOS 构建会失败）：', file=sys.stderr)
    for item in bad:
        print(f'   - {item}', file=sys.stderr)
    sys.exit(1)

print('✅ XML 注释检查通过（无 `--`）')
PY
