#!/usr/bin/env bash
# `tools/check_lib_file_size.sh` 的自测（1500 行门禁）。
#
# 判定里容易写反或假绿的七处：
#
#   1. 存量债务文件停在登记行数 → 必须放行（否则守卫一上线就假红，很快被删）；
#   2. 新文件超过 1500 行 → 必须报错；
#   3. 存量债务**增长** 1 行 → 必须报错（棘轮意义所在）；
#   4. 存量债务降到 ≤ 1500 行 → 必须报错（条目过期，防清单腐化）；
#   5. 债务文件被删除/改名 → 必须报错（同上）；
#   6. 一个源文件都扫不到 → 必须报错（空转保护）；
#   7. 生成物 `*.g.dart` 超长 → 必须**放行**（drift 生成物改不动）。
#
# ⚠️ 用例里的「登记行数」是从守卫脚本**抽出来**的（不是写死一份副本）：
# 否则守卫调阈值/换债务文件时自测会静默失真（照 check_wiring_parity 的教训）。
set -euo pipefail

cd "$(dirname "$0")/.."

if [ ! -f tools/check_lib_file_size.sh ]; then
  echo '❌ 找不到 tools/check_lib_file_size.sh'
  exit 1
fi

failures=()
note_fail() { failures+=("$1"); }

# 从守卫脚本抽出债务表：'path/to.dart': 1234,
mapfile -t debt_lines < <(
  sed -nE "s/^[[:space:]]*'([^']+\.dart)': ([0-9]+),[[:space:]]*$/\1 \2/p" \
    tools/check_lib_file_size.sh
)

if [ ${#debt_lines[@]} -eq 0 ]; then
  echo '❌ 没能从守卫脚本里抽出债务表（格式变了？自测会空转）'
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

repo="$work/repo"
mkdir -p "$repo/tools" "$repo/packages/spb_features/lib"
cp tools/check_lib_file_size.sh "$repo/tools/"
chmod +x "$repo/tools/check_lib_file_size.sh"

# 按登记的路径与行数造出债务文件。
for entry in "${debt_lines[@]}"; do
  path="${entry% *}"
  count="${entry##* }"
  mkdir -p "$repo/$(dirname "$path")"
  awk -v n="$count" 'BEGIN { for (i = 0; i < n; i++) print "// debt" }' > "$repo/$path"
done

# 一个小文件（1 行），用于验证正常文件不被误报。
printf 'void main() {}\n' > "$repo/packages/spb_features/lib/small.dart"

# 一个超长生成物，用于验证 `*.g.dart` 被跳过。
awk 'BEGIN { for (i = 0; i < 2000; i++) print "// generated" }' \
  > "$repo/packages/spb_features/lib/src.g.dart"

run_guard() { bash "$repo/tools/check_lib_file_size.sh"; }

# 1. 基线：债务停在登记行数 + 小文件 + 超长生成物 → 必须通过
if ! out=$(run_guard 2>&1); then
  note_fail "基线被误报：$out"
fi

# 2. 新文件超限 → 必须报错
big="$repo/packages/spb_features/lib/too_big.dart"
awk 'BEGIN { for (i = 0; i < 1501; i++) print "// big" }' > "$big"
if run_guard >/dev/null 2>&1; then
  note_fail '1501 行的新源文件未被报错'
fi
rm -f "$big"

# 3. 存量债务增长 1 行 → 必须报错
first_path="${debt_lines[0]% *}"
first_count="${debt_lines[0]##* }"
printf '// extra\n' >> "$repo/$first_path"
if run_guard >/dev/null 2>&1; then
  note_fail '存量债务增长了一行却未被报错'
fi
head -n "$first_count" "$repo/$first_path" > "$repo/$first_path.tmp"
mv "$repo/$first_path.tmp" "$repo/$first_path"

# 4. 存量债务降到 ≤ 1500 行 → 必须报错（条目过期）
head -n 1500 "$repo/$first_path" > "$repo/$first_path.tmp"
mv "$repo/$first_path.tmp" "$repo/$first_path"
if out=$(run_guard 2>&1); then
  note_fail '债务文件降到 1500 行以内却未报「过期条目」'
elif ! grep -q '过期条目' <<<"$out"; then
  note_fail "降线时报的不是「过期条目」：$out"
fi
head -n "$first_count" "$repo/$first_path" > "$repo/$first_path.tmp"
mv "$repo/$first_path.tmp" "$repo/$first_path"

# 5. 债务文件被删除 → 必须报错（同上）
rm -f "$repo/$first_path"
if out=$(run_guard 2>&1); then
  note_fail '债务文件被删除却未报「过期条目」'
elif ! grep -q '过期条目' <<<"$out"; then
  note_fail "文件消失时报的不是「过期条目」：$out"
fi
awk -v n="$first_count" 'BEGIN { for (i = 0; i < n; i++) print "// debt" }' \
  > "$repo/$first_path"

# 6. 空转保护：扫不到任何源文件 → 必须报错，且报的是「空转」
rm -rf "$repo/packages" "$repo/apps"
if out=$(run_guard 2>&1); then
  note_fail '一个源文件都没扫到却通过（空转）'
elif ! grep -q '空转' <<<"$out"; then
  note_fail "空扫描时报的不是「空转」：$out"
fi

if [ ${#failures[@]} -gt 0 ]; then
  echo '❌ check_lib_file_size 自测失败：'
  for f in "${failures[@]}"; do
    echo "   - $f"
  done
  exit 1
fi

echo "✅ check_lib_file_size 自测通过（7 条，债务条目 ${#debt_lines[@]} 个）"
