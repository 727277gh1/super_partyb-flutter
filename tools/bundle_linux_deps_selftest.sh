#!/usr/bin/env bash
# 用真实 ELF 依赖验证媒体库闭包复制与 RUNPATH，不依赖系统安装 libmpv。
set -euo pipefail
cd "$(dirname "$0")/.."
script="$PWD/tools/bundle_linux_deps.sh"
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/source" "$fixture/bundle/lib"

cat > "$fixture/codec.c" <<'C'
int codec(void) { return 7; }
C
cat > "$fixture/mpv.c" <<'C'
extern int codec(void);
int mpv(void) { return codec(); }
C
cat > "$fixture/player.c" <<'C'
extern int mpv(void);
int main(void) { return mpv() == 7 ? 0 : 1; }
C
cc -shared -fPIC "$fixture/codec.c" -Wl,-soname,libspbf_test_codec.so.1 -o "$fixture/source/libspbf_test_codec.so.1"
cc -shared -fPIC "$fixture/mpv.c" -L"$fixture/source" -Wl,-l:libspbf_test_codec.so.1 -Wl,-soname,libmpv.so.2 -Wl,-rpath,"$fixture/source" -o "$fixture/source/libmpv.so.2"
cc "$fixture/player.c" -L"$fixture/source" -Wl,-l:libmpv.so.2 -Wl,-rpath,"$fixture/source" -o "$fixture/bundle/spb_desktop"
# 用已复制的库覆盖本机 ldconfig，保证每个环境都测到同一组 ELF。
cp "$fixture/source/libmpv.so.2" "$fixture/bundle/lib/"
LD_LIBRARY_PATH="$fixture/source" bash "$script" "$fixture/bundle" >"$fixture/result.log"
test -f "$fixture/bundle/lib/libspbf_test_codec.so.1"
test ! -f "$fixture/bundle/lib/libc.so.6"
test "$(patchelf --print-rpath "$fixture/bundle/spb_desktop")" = '$ORIGIN/lib'
test "$(patchelf --print-rpath "$fixture/bundle/lib/libmpv.so.2")" = '$ORIGIN'
# 隐藏构建前缀后，主程序仍能只依赖 bundle 运行。
mv "$fixture/source" "$fixture/source-hidden"
LD_LIBRARY_PATH= "$fixture/bundle/spb_desktop"
LD_LIBRARY_PATH= bash "$script" "$fixture/bundle" >"$fixture/repeat.log"
# 未解析的 codec 必须让打包失败，不能生成运行即崩的包。
cp "$fixture/source-hidden/libmpv.so.2" "$fixture/bundle/lib/libmpv.so.2"
rm "$fixture/bundle/lib/libspbf_test_codec.so.1"
if LD_LIBRARY_PATH= bash "$script" "$fixture/bundle" >"$fixture/missing.log" 2>&1; then
  echo '❌ 未拒绝缺失的媒体间接依赖'; exit 1
fi
grep -q '依赖不完整' "$fixture/missing.log"
echo '✅ Linux 媒体依赖自测通过（闭包复制 / 排除 libc / RUNPATH / 无构建前缀运行 / 重复打包 / 缺库拒绝）'
