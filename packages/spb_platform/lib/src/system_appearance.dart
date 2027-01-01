/// 系统外观读取：平台强调色（accent）。
///
/// ## 为什么需要它
///
/// 原生感的一半来自「用系统强调色回答选中/焦点」，而不是到处用品牌色：
/// macOS 的控制强调色、Windows 的 `AccentColor`、GNOME 的 accent、Android 12+
/// 的动态色都是用户可选的系统偏好。读不到时**回退品牌主色**，不报错。
///
/// ## 只影响焦点/选区，不覆盖品牌主色
///
/// 品牌色（`webapp_palette.dart`）仍是身份；系统强调色只喂
/// `ThemeData.focusColor` 与后续的选区/控件强调。这样：
/// - 用户的系统偏好被尊重；
/// - 品牌识别不被系统色冲掉；
/// - 没有系统色（Linux 旧版、读失败）时与改动前完全一致。
///
/// ## 外壳表面色（chrome surface）
///
/// 除强调色外，还读平台自己的**窗口/外壳底色**（macOS `windowBackgroundColor`、
/// Windows Mica 基色、Android 12+ 的 `system_neutral1` 中性色、iOS
/// `secondarySystemBackgroundColor`）。它**只喂外壳**（侧栏 / 抽屉底），
/// 内容表面仍是品牌真源——理由见 `docs/design-decisions/platform-style.md`
/// 的「表面/中性色（P5）」。
///
/// ## 为什么是进程级静态缓存
///
/// 主题在 `runApp` 之前就要构建（首帧不能先按品牌色渲染再切一次，那本身就是
/// 一次整窗重绘）。故装配层在启动时 `await probe()` 一次，之后全同步读。
library;

import 'dart:io' show Platform, Process, SystemEncoding;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:spb_core/spb_core.dart';

/// 系统外观通道名。
///
/// ⚠️ 必须与原生侧逐字一致：
/// - `apps/spb_desktop/windows/runner/flutter_window.cpp` 的
///   `kSystemAppearanceChannelName`
/// - `apps/spb_desktop/macos/Runner/AppDelegate.swift`
/// - `apps/spb_mobile/android/app/src/main/kotlin/com/atjog/spb/spb_mobile/MainActivity.kt`
/// - `apps/spb_mobile/ios/Runner/AppDelegate.swift`
///
/// 写错不会报错，只会表现为 Dart 侧收到 `MissingPluginException` 并静默回退
/// 品牌色——与「平台没实现」完全无法区分。Linux 不走通道（见
/// [_probeLinuxAccent]）。
const kSystemAppearanceChannelName = 'com.atjog.spb/system_appearance';

/// 原生方法名：返回系统强调色（ARGB int）或 null。
const _accentColorMethod = 'accentColor';

/// 原生方法名：返回平台外壳表面色（`{light: ARGB, dark: ARGB}`，键可缺）。
///
/// 返回**亮/暗两套**而不是「当前那一个」：用户可以在设置里强制亮/暗主题，
/// 那时系统外观（如 macOS 浅色）与应用主题亮度不一致，只读当前值会让深色
/// 主题配浅灰侧栏。
const _chromeBackgroundsMethod = 'chromeBackgrounds';

/// GNOME 47+ 的强调色名称 → sRGB 值。
///
/// 来源：GNOME 的 `accent-color` 取值集合（blue/teal/green/yellow/orange/red/
/// pink/purple/slate）。取的是各色的 500 档近似值；GNOME 自己也随主题微调，
/// 这里只求「同色系」而不是逐像素一致。
const Map<String, int> _gnomeAccentColors = {
  'blue': 0xFF3584E4,
  'teal': 0xFF2190A4,
  'green': 0xFF3A944A,
  'yellow': 0xFFC88800,
  'orange': 0xFFED5B00,
  'red': 0xFFE62D42,
  'pink': 0xFFD56199,
  'purple': 0xFF9141AC,
  'slate': 0xFF6F8396,
};

/// 平台外壳表面色（亮/暗两套，任一侧可为 null = 平台不提供）。
@immutable
class SpbSystemChrome {
  const SpbSystemChrome({this.light, this.dark});

  final Color? light;
  final Color? dark;

  /// 按应用主题亮度取外壳色；null = 未读到，调用方回退品牌表面色。
  Color? forBrightness(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  @override
  bool operator ==(Object other) =>
      other is SpbSystemChrome && other.light == light && other.dark == dark;

  @override
  int get hashCode => Object.hash(light, dark);

  @override
  String toString() => 'SpbSystemChrome(light: $light, dark: $dark)';
}

/// 系统外观（进程级缓存）。
abstract final class SpbSystemAppearance {
  static Color? _accentColor;
  static SpbSystemChrome _chrome = const SpbSystemChrome();

  /// 最近一次 [probe] 读到的系统强调色；null = 未读到 / 本平台不提供。
  static Color? get accentColor => _accentColor;

  /// 最近一次 [probe] 读到的平台外壳表面色（亮/暗两套）。
  static SpbSystemChrome get chrome => _chrome;

  /// 按主题亮度取外壳表面色；null = 未读到（回退品牌 `surfaceContainerLow`）。
  static Color? chromeSurfaceFor(Brightness brightness) =>
      _chrome.forBrightness(brightness);

  /// 探测一次并缓存。
  ///
  /// 返回探测值（null = 读不到）。**不抛异常**：旁路观测，失败一律降级。
  static Future<Color?> probe() async {
    final Color? color;
    if (Platform.isLinux) {
      color = await _probeLinuxAccent();
    } else {
      color = await _probeViaChannel();
    }
    _accentColor = color;
    _chrome = Platform.isLinux
        ? const SpbSystemChrome()
        : await _probeChromeViaChannel();
    if (color != null) {
      SpbLog.info('系统外观探测', {
        'accent':
            '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
      });
    }
    return color;
  }

  static Future<Color?> _probeViaChannel() async {
    try {
      final argb = await const MethodChannel(kSystemAppearanceChannelName)
          .invokeMethod<int>(_accentColorMethod);
      return argb == null ? null : Color(argb);
    } on MissingPluginException {
      // 平台没实现这条通道：预期内，静默回退品牌色。
      return null;
    } on Object catch (e) {
      SpbLog.warn('系统外观探测失败（回退品牌主色）', {'error': '$e'});
      return null;
    }
  }

  static Future<SpbSystemChrome> _probeChromeViaChannel() async {
    try {
      final raw = await const MethodChannel(kSystemAppearanceChannelName)
          .invokeMapMethod<String, Object?>(_chromeBackgroundsMethod);
      if (raw == null) return const SpbSystemChrome();
      Color? parse(Object? value) => value is int ? Color(value) : null;
      return SpbSystemChrome(
        light: parse(raw['light']),
        dark: parse(raw['dark']),
      );
    } on MissingPluginException {
      // 平台没实现这条方法（或只有 accentColor）：预期内，静默回退品牌表面。
      return const SpbSystemChrome();
    } on Object catch (e) {
      SpbLog.warn('外壳表面色探测失败（回退品牌表面）', {'error': '$e'});
      return const SpbSystemChrome();
    }
  }

  /// Linux：读 GNOME 的 `accent-color`（GNOME 47+）。
  ///
  /// 旧版 GNOME / 非 GNOME 桌面没有这个键（`gsettings` 会返回非零退出码），
  /// 此时返回 null 回退品牌色。用 `Process.run` 而不是原生 C：Linux 侧没有
  /// 对应的 GTK API（GTK 自身也不读这个键），而 `gsettings` 是 GNOME 的公开
  /// 命令行入口。
  static Future<Color?> _probeLinuxAccent() async {
    try {
      final result = await Process.run(
        'gsettings',
        ['get', 'org.gnome.desktop.interface', 'accent-color'],
        stdoutEncoding: const SystemEncoding(),
      ).timeout(const Duration(milliseconds: 500));
      if (result.exitCode != 0) return null;
      final raw = '${result.stdout}'.trim();
      // gsettings 的字符串值是带单引号的：`'blue'`。
      final name = raw.replaceAll("'", '').trim();
      final argb = _gnomeAccentColors[name];
      return argb == null ? null : Color(argb);
    } on Object {
      // gsettings 不存在（非 GNOME / 精简容器）/ 超时 / 键不存在。
      return null;
    }
  }

  /// 仅供测试：走平台通道分支探测（Linux 上 `probe()` 不走通道，见
  /// [_probeLinuxAccent]）。
  @visibleForTesting
  static Future<Color?> debugProbeViaChannel() => _probeViaChannel();

  /// 仅供测试：走平台通道分支探测外壳表面色。
  @visibleForTesting
  static Future<SpbSystemChrome> debugProbeChromeViaChannel() =>
      _probeChromeViaChannel();

  /// 仅供测试：直接设置强调色（null = 复位）。
  @visibleForTesting
  static void debugSetAccentColor(Color? color) => _accentColor = color;

  /// 仅供测试：直接设置外壳表面色（空 = 复位）。
  @visibleForTesting
  static void debugSetChrome(SpbSystemChrome chrome) => _chrome = chrome;
}
