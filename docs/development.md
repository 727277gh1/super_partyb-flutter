# 开发环境

> 本文件由 `AGENTS.md` 拆出（内容等价，仅按主题重排）。本机工具链、已知环境限制，以及「无头验证能证明什么、不能证明什么」。

> 编号（`§6.x` / `§5.x` / `[§7](design-decisions/build-and-release.md)` …）**全局稳定**，跨文件引用已改成相对链接；完整索引见 [`设计决策索引`](design-decisions/README.md)。

---

## 9. 开发环境

### 本机（Debian 12, LXC 容器）

| 项 | 值 |
|---|---|
| Flutter | 3.47.5 stable（Dart 3.13.4） |
| 安装位置 | `~/.local/opt/flutter` |
| Android SDK | `~/.local/share/android-sdk`（build-tools 35/36、platforms 35/36、NDK r28c） |
| `~/.zshenv` | `PATH` / `PUB_CACHE` / `JAVA_HOME` / `ANDROID_HOME` |

```bash
export PATH="$HOME/.local/opt/flutter/bin:$HOME/.local/bin:$PATH"
export PUB_CACHE="$HOME/.local/share/pub-cache"
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
export ANDROID_HOME="$HOME/.local/share/android-sdk"
export PATH="$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"
```

### 已知环境限制

| 限制 | 影响 | 说明 |
|---|---|---|
| **无 `/dev/kvm`** | Android 模拟器**不可用** | LXC 容器未透传。宿主 `kvm_amd` 已加载且 `nested=1`，CPU 有 `svm`——**只是设备节点缺失**。修复需在 PVE 宿主 LXC 配置加 `lxc.cgroup2.devices.allow: c 10:232 rwm` + `lxc.mount.entry`。**已决议不改宿主**（`super_partyb#30`）：回归验证走 CI（analyze + 逐包 test + APK 构建与验签），UI 交互走真机 |
| **无真 X11 会话** | GUI 交互无法直接验证 | 容器无 X/Wayland 会话。**可自建 `Xvfb`** 拿到真实渲染画面与截图（见下「Xvfb 验证」）；但无合成输入（点击/拖拽需另装 `python-xlib`），托盘 / 焦点这类桌面集成仍无法验证 |
| 无 Windows/macOS | 无法出对应包 | 见 [§8](design-decisions/build-and-release.md) |

### 无头验证的边界

可可靠验证的：
- ✅ `dart analyze` 无问题
- ✅ `flutter test` 通过
- ✅ `flutter build linux --release` 成功
- ✅ `ldd` 无缺失动态库
- ✅ 进程能启动并存活（`timeout 15 ./spb_desktop` 退出码 124 = 正常）
- ✅ Impeller 初始化（日志 `Using the Impeller rendering backend`）

### Xvfb 验证（真实渲染 + 截图）

`Xvfb` 能跑出**真实画面**（2026-12 实测），前提是**等够时间**：

```bash
Xvfb :99 -screen 0 1600x1000x24 -nolisten tcp &
DISPLAY=:99 xfwm4 --display=:99 &   # 没有窗口管理器时窗口停在 10x10 占位
(cd apps/spb_desktop/build/linux/x64/debug/bundle && \
  DISPLAY=:99 LD_LIBRARY_PATH=/tmp/mpvroot/usr/lib/x86_64-linux-gnu:$PWD/lib \
  XDG_DATA_HOME=/tmp/spb-verify/data XDG_CONFIG_HOME=/tmp/spb-verify/config \
  ./spb_desktop &)
# 软件光栅（llvmpipe）下首帧要 30–60 秒，等 50 秒再截图
python3 -c "from PIL import ImageGrab; ImageGrab.grab(xdisplay=':99').save('/tmp/shot.png')"
```

判据：

- **「黑屏 / 10x10 占位窗」多半是还没出帧**：llvmpipe 下引擎起第一帧要 ~30–50 秒
  （`flutter create` 的原版应用也要 32 秒）。等够再看，不要提前判定渲染坏了。
- 依赖：系统**缺 `libmpv.so.2`**。`apt-get download libmpv2` + 其依赖包
  `dpkg-deb -x` 解到 `/tmp/mpvroot`，用 `LD_LIBRARY_PATH` 即可（不需要 root）。
  重新构建还需要 `libmpv-dev` 的 `mpv.pc`（`PKG_CONFIG_PATH` 指向解出的 `pkgconfig/`）。
- 空数据目录只能到登录页（`flutter_secure_storage` 解不开 keyring 时按未登录处理）。
- **无合成输入**：`xdotool` / `wmctrl` / `python-xlib` 都没装，点击与键盘需另装
  `python-xlib` 才能驱动。
- 能证明的是**静态渲染**；帧率与手感（hover、滚动、托盘、焦点）仍需真机。

**需真机/有桌面环境手测**：多窗口、托盘、`Alt+Space`、OIDC 登录回跳、交付物同步。

## 常用命令

以下命令从 workspace 根执行，纯 Dart 测试在对应包目录运行。§6.x 见 [设计决策索引](design-decisions/README.md)，分层与验证入口见 [项目规则](../AGENTS.md)。

```bash
# 依赖（workspace 根执行，所有包共享一份 lockfile；CI 用 --enforce-lockfile，
# 改依赖要把根 pubspec.lock 一起提交——否则构建不可复现）
flutter pub get
# 升级依赖只能走这一条（Dependabot 不管 pub：它的 lock 被 flutter_test 的
# 精确 pin 判死，见 §6.93）。先 `flutter upgrade` 到 FLUTTER_VERSION 再升级。
# 两个故意锁住的 major 及升级触发条件见 §6.101（别顺手升、也别当欠债）。
flutter pub upgrade

# 静态分析 / 格式化
dart analyze .
dart format .

# 全部仓库守卫（用途见 tools/README.md；改某个守卫时必跑它的 *_selftest.sh）
(set -e; for f in tools/check_*.sh; do bash "$f"; done)

# 测试
(cd apps/spb_desktop && flutter test)   # 桌面端
(cd apps/spb_mobile && flutter test)   # 移动端
dart test                             # 纯 Dart 包（spb_core/models/api/domain）
(cd packages/spb_data && flutter test)  # ⚠️ 依赖链含 Flutter，dart test 会报 dart:ui 不可用

# 覆盖率（逐包采集汇总，默认剔除生成代码；用法见 tools/coverage.sh 文件头）
bash tools/coverage.sh [包名] [--summary-only]

# golden 基线——更新前先确认 diff 是你有意改的！
(cd packages/spb_ui && flutter test --update-goldens test/golden_test.dart)
(cd packages/spb_features && flutter test --update-goldens test/chat/golden_test.dart)

# 构建
(cd apps/spb_desktop && flutter build linux --release)
(cd apps/spb_mobile && flutter build apk --release)

# Linux 分发包（必须：把非系统依赖库打进 bundle，见 §7）
bash tools/bundle_linux_deps.sh

# 代码生成（drift：spb_data 的 database.g.dart）
# ⚠️ 必须 cd 进包目录（根目录跑静默空转），跑完必须 format——见 tools/check_codegen.sh 文件头
(cd packages/spb_data && dart run build_runner build && dart format lib)
```

### App 装配代码入口

两端 `lib/router.dart` 保留路由表与认证重定向，路径定义在
`lib/routing/route_paths.dart`；各功能的页面宿主放在 `lib/pages/<功能>/`，负责将
provider 与共享页面连接。现有 `router.dart` import 仍可访问 `SpbRoutes`。

`lib/providers.dart` 是 export 入口，实际定义位于 `lib/providers/`，按认证、网络、
聊天、语音、同步等功能组织。模块内部直接 import 所需模块，避免通过 export 入口
形成循环；provider 名称、实例定义与生命周期沿用原实现，两端各自装配。
`tools/check_wiring_parity.sh` 同时扫描路由入口与 `pages/` 下的宿主。

### Melos（可选）

`melos run analyze|layering|gen|build:linux|...` 等价上面的命令，清单见 `melos.yaml`。

---

正式发布只使用 GitHub Actions 产物；以下本机能力用于调试验证。

## 本机构建能力

| 平台 | 本机可构建 | 调试构建环境 | 备注 |
|---|---|---|---|
| Linux | ✅ | 本地 / CI 调试 | 需 GTK、`libmpv-dev` + `bundle_linux_deps.sh` |
| Android | ✅ | 本地 / CI 调试 | **模拟器不可用**（无 `/dev/kvm`），回归与验签一律走 CI，依据见上方环境限制 |
| Windows | ❌ | GitHub `windows-2022` | 无代码签名（运行弹 SmartScreen） |
| macOS | ❌ | GitHub `macos-15`（**仅 tag**，10× 计费） | 未公证（首开需绕过 Gatekeeper） |
| iOS | ❌ | 未出包 | 需 Apple Developer 账号 |

为什么（MSVC runner / Gatekeeper / 三个 Windows 坑 / `ditto` 打包）见
[`build-and-release.md`](design-decisions/build-and-release.md) §8。
