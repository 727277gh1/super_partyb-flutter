#!/usr/bin/env bash
# 守卫：单个测试文件不得超过 1500 行（§6.27 的验收标准）。
#
# ## 为什么需要一条守卫
#
# §6.27 把「11 个巨型测试文件拆成 34 个，全部 < 1500 行」写成了**验收标准**，
# 但**没有任何脚本盯着它**。实测三个月后（2026-12）就有 4 个文件重新越线：
#
#   hands_free_quick_chat_test.dart   3799 行（新增的免手流程用例堆在同一个文件）
#   spb_ui_test.dart                  2481 行
#   settings_page_test.dart           2467 行（拆分时 1363 行，翻了一倍）
#   group_list_page_test.dart         2462 行（拆分时 1033 行，翻了一倍）
#
# 没有任何东西报警——标准写在文档里、验收靠人记得，等价于没有标准。这与
# §6.19 的「改代码时不会有人回头改 AGENTS.md」是同一类缺陷。
#
# ## 判定规则（三条 + 空转保护）
#
# | 情形 | 判定 |
# |---|---|
# | 非存量文件 > 1500 行 | ❌ 报错（新代码不许再堆巨型文件） |
# | 存量文件 > **登记的行数** | ❌ 报错（棘轮：债务不得增长） |
# | 存量文件已 ≤ 1500 行 | ❌ 报错（条目过期，请从债务清单删掉） |
# | 一个测试文件都没扫到 | ❌ 报错（空转保护：扫描范围写错会「通过」） |
#
# ## 为什么是「棘轮 + 存量清单」而不是一步拆完
#
# 四个存量文件里有两个带着 10 个跨用例共享的 fake（`hands_free_quick_chat_test`
# 的 `_FakeSource` / `_Player` / `_FakeVoiceReply` …），拆分必须先做「把私有
# fake 提到 `test/support/*_harness.dart`」这一层搬运——那是独立的一轮工作
# （照 §6.27 的做法，判据是「拆分前后用例名集合逐条一致」）。
#
# 在那之前，棘轮至少做到**债务不增长、新文件不越线**；每拆完一个，把条目
# 删掉即可（不删会被「条目过期」拦下，清单不会腐化）。
#
# ## 为什么用行数而不是用例数
#
# 行数是**可判定**的（`wc -l`，零解析），且与 §6.27 的验收标准逐字一致
# （「< 1500 行门禁」）。用例数会随 `for`/`$phase` 展开漂移；`settings_page_test`
# 这类把用例包在 `_xxxTests()` 函数里的文件更是数不准。
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

python3 <<'PY'
import pathlib
import sys

LIMIT = 1500

# 存量债务：文件 → 登记行数（棘轮上限）。
#
# ⚠️ 新增条目**不是**错误处理方式：新文件越线请按 §6.27 在 group 边界拆分，
# 共享 helper 提到 `test/support/<name>_harness.dart`。这里只登记本轮之前
# 就已经存在的四个文件。
DEBT = {
    'packages/spb_features/test/quick_capture/hands_free_quick_chat_test.dart': 3799,
    'packages/spb_ui/test/spb_ui_test.dart': 2481,
    'packages/spb_features/test/settings/settings_page_test.dart': 2467,
    'packages/spb_features/test/chat/group_list_page_test.dart': 2462,
}

import glob

files = []
for pattern in (
    'packages/*/test/**/*_test.dart',
    'apps/*/test/**/*_test.dart',
):
    files += glob.glob(pattern, recursive=True)
files = sorted(set(files))

if not files:
    print('❌ 空转：一个测试文件都没扫到，glob 模式可能写错了')
    sys.exit(1)

failed = False
for path in files:
    with open(path, encoding='utf-8', errors='ignore') as fh:
        lines = sum(1 for _ in fh)
    if path in DEBT:
        cap = DEBT[path]
        if lines > cap:
            print(f'❌ 存量债务增长：{path}')
            print(f'   登记 {cap} 行，现在 {lines} 行（+{lines - cap}）。')
            print('   请按 §6.27 在 group 边界拆分成新文件，不要继续往这个文件堆用例。')
            failed = True
        elif lines <= LIMIT:
            print(f'❌ 过期条目：{path} 已降到 {lines} 行（≤ {LIMIT}）。')
            print('   请删除 tools/check_test_file_size.sh 的 DEBT 里这一行。')
            failed = True
    elif lines > LIMIT:
        print(f'❌ 测试文件过长：{path}（{lines} 行 > {LIMIT}）')
        print('   请按 §6.27 在 group 边界拆分：新增 <name>_test.dart，'
              '共享 helper 提到 test/support/<name>_harness.dart。')
        failed = True

# 过期条目（文件已被删除/改名）同样要报——否则清单会随重构腐化。
for path in sorted(DEBT):
    if path not in files:
        print(f'❌ 过期条目：{path} 不存在（已删除或改名）。')
        print('   请删除 tools/check_test_file_size.sh 的 DEBT 里这一行。')
        failed = True

if failed:
    sys.exit(1)

print(f'✅ 测试文件长度检查通过（{len(files)} 个文件，上限 {LIMIT} 行，'
      f'{len(DEBT)} 个存量债务未增长）')
PY
