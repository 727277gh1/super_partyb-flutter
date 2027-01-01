#!/usr/bin/env bash
# 守卫：单个 `lib/` 源文件不得超过 1500 行（与测试文件门禁 §6.27 同一口径）。
#
# ## 为什么需要它
#
# 测试文件已有 `check_test_file_size.sh`，源码侧**一条也没有**。实测（2026-12）
# 有 13 个源文件越线，最大的 `quick_capture_pages.dart` 4395 行、单类
# `_QuickCaptureCore` 3994 行、`event_reducer.dart` 的 `reduce` 单函数 949 行。
# 已拆掉 `event_reducer.dart`（1825 → 481）、`work_overview_page.dart`
# （1948 → 1041）、`chat_stream_controller.dart`（1797 → 1459）；`assistant_page.dart`
# 的弹层/提示组件迁到同库 part（3160 → 2284 行），棘轮上限随之下调；
# `assistant_view.dart` 的波形/播报/等待组件迁到同库 part（1596 → 1211）；
# `group_list_page.dart` 的页面声明与展示条目迁到同库 part（1612 → 1143）；
# `assistant_avatar_painter.dart` 的规格与纯绘制助手迁到同库 part（1735 → 1480）。
# `bootstrap.dart` 的主窗口几何恢复/落盘与键名映射迁到 shell/ 下的两个文件
# （1621 → 1490）；移动端 `chat_host_page.dart` 的底部弹层（交付物/待办/工作区待处理）
# 迁到同库 part（1622 → 1494）。存量债务剩 5 个。
# 文档里写了「拆分」但没有脚本盯着，等价于没有标准——与 §6.27 里
# 「测试文件重新越线」是同一类缺陷。
#
# ## 判定规则（三条 + 空转保护）
#
# | 情形 | 判定 |
# |---|---|
# | 非存量文件 > 1500 行 | ❌ 报错（新代码不许再堆巨型文件） |
# | 存量文件 > **登记的行数** | ❌ 报错（棘轮：债务不得增长） |
# | 存量文件已 ≤ 1500 行 | ❌ 报错（条目过期，请从债务清单删掉） |
# | 一个源文件都没扫到 | ❌ 报错（空转保护：扫描范围写错会「通过」） |
#
# ## 为什么不扫 `*.g.dart`
#
# `packages/spb_data/lib/src/database.g.dart` 是 drift 生成物（5680 行），
# 长度由生成器决定，人改不动也不该改。生成物漂移另由 `check_codegen.sh` 守。
#
# ## 为什么是「棘轮 + 存量清单」而不是一步拆完
#
# 存量文件的拆分是分轮工作（纯逻辑 → UI 单函数 → 状态类抽 controller），
# 每拆完一个把条目删掉即可（不删会被「条目过期」拦下，清单不会腐化）。
#
# ## 剩下的 5 条是**接受的历史债务**，不是待办清单
#
# 可以整块搬的部分（同库 part / 纯函数 / 协作类）已经搬完；剩下 5 个文件的主体
# 都是**单个巨型 State/Controller 类**，而 Dart 的类与方法不能跨文件——再往下
# 只能「抽展示 widget / 抽协作类」，属设计重构，收益递减、回归风险递增。
# 因此**不排期清零**：棘轮只保证它们不再长。
#
# 什么时候才动手拆：需要往这个文件里加较大的新功能（先拆再加），或某处 bug
# 的根因被它挡住、定位/写测试困难（只拆相关那一块，不追求降到 1500 以下）。
#
# ## 判据
#
# 行数可判定（`wc -l`，零解析），与 §6.27 的「< 1500 行门禁」逐字一致。
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

python3 <<'PY'
import glob
import sys

LIMIT = 1500

# 存量债务：文件 → 登记行数（棘轮上限）。
#
# ⚠️ 新增条目**不是**错误处理方式：新文件越线请按职责拆分（页面拆 widget 组、
# 状态类抽协作类）。这里只登记本轮之前就已经存在的文件。
DEBT = {
    # 4395 -> 4396：本轮为迁出弹层组件新增一行 `part 'assistant_sheets.dart';`
    # （只有指令行，没有代码增长）。再往这个库堆代码前请先拆 `_QuickCaptureCore`。
    'packages/spb_features/lib/src/quick_capture/quick_capture_pages.dart': 4396,
    'packages/spb_features/lib/src/quick_capture/assistant_page.dart': 2284,
    # 2984 -> 2242：ConversationPage 参数表与日期/未读/标题小组件迁到同库 part。
    'packages/spb_features/lib/src/chat/conversation_page.dart': 2242,
    'packages/spb_platform/lib/src/voice_activation.dart': 2462,
    # 2078 -> 1830：三栏布局 / 会话切换列表 / 可收起详情侧栏迁到同库 part。
    'apps/spb_desktop/lib/pages/chat/chat_host_page.dart': 1830,
}

files = []
for pattern in (
    'packages/*/lib/**/*.dart',
    'apps/*/lib/**/*.dart',
):
    files += glob.glob(pattern, recursive=True)
files = sorted(f for f in set(files) if not f.endswith('.g.dart'))

if not files:
    print('❌ 空转：一个源文件都没扫到，glob 模式可能写错了')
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
            print('   请按职责拆分成新文件，不要继续往这个文件堆代码。')
            failed = True
        elif lines <= LIMIT:
            print(f'❌ 过期条目：{path} 已降到 {lines} 行（≤ {LIMIT}）。')
            print('   请删除 tools/check_lib_file_size.sh 的 DEBT 里这一行。')
            failed = True
    elif lines > LIMIT:
        print(f'❌ 源文件过长：{path}（{lines} 行 > {LIMIT}）')
        print('   请按职责拆分：页面拆 widget 组，状态类抽协作类。')
        failed = True

# 过期条目（文件已被删除/改名）同样要报——否则清单会随重构腐化。
for path in sorted(DEBT):
    if path not in files:
        print(f'❌ 过期条目：{path} 不存在（已删除或改名）。')
        print('   请删除 tools/check_lib_file_size.sh 的 DEBT 里这一行。')
        failed = True

if failed:
    sys.exit(1)

print(f'✅ 源文件长度检查通过（{len(files)} 个文件，上限 {LIMIT} 行，'
      f'{len(DEBT)} 个存量债务未增长）')
PY
