#!/usr/bin/env bash
# 守卫：平台样式层的原生通道名 / 方法名在 Dart 与四端原生代码之间逐字一致。
#
# ## 它防的是什么
#
# `com.atjog.spb/system_appearance` 这条通道的失败模式是**静默**的：名字写错
# 不会报错，只表现为 Dart 侧收到 `MissingPluginException` 并回退品牌色——与
# 「这个平台本来就不提供」完全无法区分。P5 又加了 `chromeBackgrounds`（外壳
# 表面色），同样只有一条字符串连着两端。
#
# 本机是 Linux 开发机：编译不了 Windows / macOS / Android / iOS 的原生侧，
# 拼写错误只能靠这里拦。四端 + Dart 共五处必须一致：
#
#   1. 通道名 `com.atjog.spb/system_appearance`（5 个文件都出现）
#   2. 方法名 `accentColor` / `chromeBackgrounds`（5 个文件都出现）
#   3. 返回结构：`chromeBackgrounds` 回 `{light, dark}` 两个键（四端都带）
#   4. 各端读的是「平台自己的颜色」而不是硬编码品牌色（macOS
#      `windowBackgroundColor` / iOS `secondarySystemBackgroundColor` /
#      Android `system_neutral1_*` / Windows 常量基色）
set -euo pipefail

cd "$(dirname "$0")/.."

DART=packages/spb_platform/lib/src/system_appearance.dart
WIN=apps/spb_desktop/windows/runner/flutter_window.cpp
MAC=apps/spb_desktop/macos/Runner/AppDelegate.swift
ANDROID=apps/spb_mobile/android/app/src/main/kotlin/com/atjog/spb/spb_mobile/MainActivity.kt
IOS=apps/spb_mobile/ios/Runner/AppDelegate.swift

fail() {
  echo "❌ $*" >&2
  exit 1
}

for f in "$DART" "$WIN" "$MAC" "$ANDROID" "$IOS"; do
  [ -s "$f" ] || fail "缺少或空文件：$f（守卫的解析目标已不存在，规则需要更新）"
done

# ── 1) 通道名：Dart 常量 vs 四端字符串 ────────────────────────────────
channel=$(sed -n "s/.*kSystemAppearanceChannelName = '\([^']*\)'.*/\1/p" "$DART" | head -1)
[ -n "$channel" ] || fail "无法从 $DART 解析 kSystemAppearanceChannelName（解析规则已过时）"

for f in "$WIN" "$MAC" "$ANDROID" "$IOS"; do
  grep -q "\"$channel\"" "$f" ||
    fail "$f 里没有通道名 \"$channel\" —— Dart 侧会收到 MissingPluginException 并静默回退品牌色"
done

# ── 2) 方法名：Dart 常量 vs 四端字符串 ────────────────────────────────
method_const() {
  local name="$1"
  local value
  value=$(sed -n "s/.*const $name = '\([^']*\)'.*/\1/p" "$DART" | head -1)
  [ -n "$value" ] || fail "无法从 $DART 解析 $name"
  echo "$value"
}

accent=$(method_const _accentColorMethod)
chrome=$(method_const _chromeBackgroundsMethod)

for f in "$WIN" "$MAC" "$ANDROID" "$IOS"; do
  grep -q "\"$accent\"" "$f" || fail "$f 没有实现方法 \"$accent\"（强调色读不到 → 静默回退）"
  grep -q "\"$chrome\"" "$f" ||
    fail "$f 没有实现方法 \"$chrome\"（外壳表面色读不到 → 静默回退品牌表面）"
done

# ── 3) chromeBackgrounds 的返回结构：两侧键都要有 ──────────────────────
for f in "$WIN" "$MAC" "$ANDROID" "$IOS"; do
  grep -q '"light"' "$f" || fail "$f 的 chromeBackgrounds 缺 \"light\" 键"
  grep -q '"dark"' "$f" || fail "$f 的 chromeBackgrounds 缺 \"dark\" 键"
done

# ── 4) 各端读的是平台自己的颜色（不是硬编码品牌色） ────────────────────
grep -q 'windowBackgroundColor' "$MAC" ||
  fail "macOS 侧不再读 NSColor.windowBackgroundColor（外壳色来源被换掉？）"
grep -q 'secondarySystemBackgroundColor' "$IOS" ||
  fail "iOS 侧不再读 UIColor.secondarySystemBackgroundColor"
grep -q 'system_neutral1_50' "$ANDROID" ||
  fail "Android 侧不再读 system_neutral1_50（Material You 中性色）"
grep -q 'system_neutral1_900' "$ANDROID" ||
  fail "Android 侧不再读 system_neutral1_900"
grep -q '0xFFF3F3F3' "$WIN" || fail "Windows 侧缺 Mica 基色浅色 0xFFF3F3F3"
grep -q '0xFF202020' "$WIN" || fail "Windows 侧缺 Mica 基色深色 0xFF202020"

echo "✅ 平台样式通道一致（通道 $channel；方法 $accent / $chrome；四端均回 light/dark 外壳色）"
