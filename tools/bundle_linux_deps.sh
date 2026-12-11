#!/usr/bin/env bash
# 把 Linux 桌面端 bundle 的非系统依赖库复制进 bundle/lib，使其可独立分发。
#
# ## 为什么需要这个脚本
#
# `hotkey_manager` 的 Linux 实现链接 `libkeybinder-3.0.so.0`。该库在多数发行版
# 不是默认安装项（Debian/Ubuntu 需要 `libkeybinder-3.0-dev`）。若开发机上它装在
# 非标准前缀（如本仓库约定的 `~/.local/opt`），构建产物会把该路径写进 RUNPATH，
# 结果**只在开发机可运行**——分发出去就报 `cannot open shared object file`。
#
# 本脚本把这些库复制进 `bundle/lib/`（主程序的 RUNPATH 已含 `$ORIGIN/lib`），
# 使 bundle 自包含。
#
# 用法：bash tools/bundle_linux_deps.sh [bundle目录]
set -euo pipefail

BUNDLE="${1:-apps/spb_desktop/build/linux/x64/release/bundle}"

if [ ! -d "$BUNDLE" ]; then
  echo "❌ 找不到 bundle 目录：$BUNDLE"
  echo "   先执行：cd apps/spb_desktop && flutter build linux --release"
  exit 1
fi

# 需要随包分发的非系统库。新增桌面插件依赖时在此登记。
EXTRA_LIBS=(
  "libkeybinder-3.0.so.0"
  "libmpv.so.2"
)
REQUIRED_LIBS=("libmpv.so.2")

# GTK/图形驱动和基础 C/C++ 运行库由目标发行版提供；媒体 codec 等随包复制。
# 不把另一套 glib 或图形驱动带进 bundle，避免与宿主 GTK 模块混用。
is_system_library() {
  case "$1" in
    ld-linux*|libc.so.*|libm.so.*|libdl.so.*|libpthread.so.*|librt.so.*|libresolv.so.*|libutil.so.*|libanl.so.*|libnss_*.so.*|libstdc++.so.*|libgcc_s.so.*) return 0 ;;
    libglib-2.0.so.*|libgobject-2.0.so.*|libgio-2.0.so.*|libgmodule-2.0.so.*|libgthread-2.0.so.*|libgtk-3.so.*|libgdk-3.so.*|libatk-1.0.so.*|libatk-bridge-2.0.so.*|libatspi.so.*|libpango*.so.*|libcairo*.so.*) return 0 ;;
    libGL*.so.*|libEGL.so.*|libgbm.so.*|libdrm*.so.*|libvulkan.so.*|libwayland*.so.*|libX*.so.*|libxcb*.so.*|libxkbcommon*.so.*) return 0 ;;
  esac
  return 1
}

if ! command -v patchelf >/dev/null 2>&1; then
  echo "❌ 缺少 patchelf；请先安装后再生成分发包。"
  exit 1
fi
mkdir -p "$BUNDLE/lib"

copied=0
for lib in "${EXTRA_LIBS[@]}"; do
  # 已在 bundle 里则跳过
  if [ -e "$BUNDLE/lib/$lib" ]; then
    echo "  ✓ $lib 已在 bundle 中"
    continue
  fi

  # 在动态链接器的搜索路径里找。
  # 注意 ldconfig 位于 /sbin，而普通用户的 PATH 通常不含它，必须写绝对路径。
  src=$(/sbin/ldconfig -p 2>/dev/null | awk -v l="$lib" '$1 == l {print $NF; exit}' || true)
  if [ -z "$src" ] || [ ! -e "$src" ]; then
    # 回退：本地前缀（本仓库约定的免 sudo 安装位置）。
    # 用 find 而非 glob：无匹配时 glob 会保留字面量，配合 set -u 易出错。
    src=$(find -L "$HOME/.local/opt" -maxdepth 4 -name "$lib" -type f 2>/dev/null | head -1 || true)
  fi

  if { [ -z "$src" ] || [ ! -e "$src" ]; } && [ "$lib" = 'libmpv.so.2' ]; then
    mpv_libdir=$(pkg-config --variable=libdir mpv 2>/dev/null || true)
    if [ -n "$mpv_libdir" ] && [ -f "$mpv_libdir/$lib" ]; then src="$mpv_libdir/$lib"; fi
  fi

  if [ -z "$src" ] || [ ! -e "$src" ]; then
    if [[ " ${REQUIRED_LIBS[*]} " == *" $lib "* ]]; then
      echo "❌ 必需运行库 $lib 未找到；请先安装提供该库的开发/运行时包。"
      exit 1
    fi
    echo "  ⚠️  $lib 未找到，跳过（运行时可能报缺库）"
    continue
  fi

  cp -L "$src" "$BUNDLE/lib/$lib"
  echo "  ✓ 复制 $lib  ← $src"
  copied=$((copied + 1))
done

# ldd 会展开传递依赖；不能只复制 libmpv，否则干净桌面缺 codec 库时无法启动。
# 必须在改 RUNPATH 前解析，让本地构建前缀仍能提供准确的源路径。
deps=$(ldd "$BUNDLE/lib/libmpv.so.2")
if [[ "$deps" == *"not found"* ]]; then
  echo "❌ libmpv 的构建环境依赖不完整："
  echo "$deps" | grep 'not found'
  exit 1
fi
while read -r name arrow source rest; do
  [ "$arrow" = '=>' ] || continue
  [ -f "$source" ] || continue
  if is_system_library "$name" || [ -e "$BUNDLE/lib/$name" ]; then continue; fi
  cp -L "$source" "$BUNDLE/lib/$name"
  echo "  ✓ 媒体依赖 $name"
  copied=$((copied + 1))
done <<< "$deps"

# 修正插件 RUNPATH，使其从 bundle 内解析依赖。
#
# ⚠️ 关键细节：主程序位于 bundle/，插件位于 bundle/lib/，两者 $ORIGIN 不同。
#   - 主程序：需要 "$ORIGIN/lib"（bundle/spb_desktop → bundle/lib）
#   - 插件：  需要 "$ORIGIN"（bundle/lib/xxx.so → bundle/lib）
# 若给插件也写 "$ORIGIN/lib"，实际指向 bundle/lib/lib（不存在），
# 加载器会回退到开发机的绝对路径——即「本地能跑、分发即挂」。
if command -v patchelf >/dev/null 2>&1; then
  # 主程序
  for exe in "$BUNDLE"/*; do
    [ -f "$exe" ] || continue
    [ -x "$exe" ] || continue
    cur=$(patchelf --print-rpath "$exe" 2>/dev/null || true)
    case "$cur" in
      '$ORIGIN/lib') ;;
      *) patchelf --set-rpath '$ORIGIN/lib' "$exe" ;;
    esac
  done
  # 插件（在 lib/ 内，用 $ORIGIN 而非 $ORIGIN/lib）
  for so in "$BUNDLE"/lib/*.so*; do
    [ -f "$so" ] || continue
    cur=$(patchelf --print-rpath "$so" 2>/dev/null || true)
    # 依赖已平铺到 lib/，移除所有构建机路径，不能只清理 /home。
    new='$ORIGIN'
    if [ "$cur" != "$new" ]; then
      patchelf --set-rpath "$new" "$so"
    fi
  done
  echo "  ✓ 已修正 RUNPATH（主程序 \$ORIGIN/lib，插件 \$ORIGIN）"
else
  echo "  ⚠️  未安装 patchelf，插件仍依赖绝对路径。"
  echo "     安装：sudo apt install patchelf（或 apt-get download + dpkg-deb -x 到 ~/.local/opt）"
fi

# 检查媒体引擎及其插件：仅检查主程序会漏掉动态加载的 libmpv。
# 其余 Dart native assets 可能有单独的加载条件（如 Android JNI），不在此断言。
for so in "$BUNDLE/spb_desktop" "$BUNDLE/lib/libmpv.so.2" "$BUNDLE/lib/libmedia_kit_video_plugin.so"; do
  [ -f "$so" ] || continue
  deps=$(LD_LIBRARY_PATH= ldd "$so")
  if [[ "$deps" == *"not found"* ]]; then
    echo "❌ 分发包缺少 $so 的依赖："
    echo "$deps" | grep 'not found'
    exit 1
  fi
done

echo ""
echo "完成（新增 $copied 个库）。bundle：$BUNDLE"
echo "自检：ldd $BUNDLE/spb_desktop | grep 'not found'"
