import 'dart:async';

import 'package:flutter/material.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_platform/spb_platform.dart';
import 'package:spb_ui/spb_ui.dart';

/// 读取主题模式偏好。
typedef LoadThemeMode = Future<ThemeMode> Function();

/// 保存主题模式偏好。
///
/// ## 为什么这个不是「整份提交」的 draft 的一部分
///
/// 主题是**即时反馈**项：用户点了「深色」就该立刻变深色。若并进 draft，
/// 用户得再点一次「保存」才生效——而那时他已经在看着浅色界面确认「没生效」。
/// 故本项独立注入、选中即保存（与通知订阅额度同一取舍）。
typedef SaveThemeMode = Future<void> Function(ThemeMode mode);

/// 「生物识别解锁」的当前状态（纯数据，issue #94）。
///
/// ## 为什么把「开关」和「设备可用性」一起返回
///
/// 两者必须同时展示，否则会出现两种骗人的界面：
///
/// - 设备不支持却把开关显示成「已关闭」——用户点开、验证、发现永远失败；
/// - 设备可用但没读到时显示成「已开启」——用户以为手机在保护他，其实没有。
///
/// 故一次读到两者，由页面按可用性禁用开关并给出**具体**原因
/// （「去系统设置录入指纹」与「这台设备没有指纹硬件」是两件事）。
class BiometricLockStatus {
  const BiometricLockStatus({
    required this.enabled,
    required this.availability,
    this.gracePeriod = const Duration(seconds: 30),
  });

  /// 用户是否开启了本机门禁。
  final bool enabled;

  /// 设备可用性（`spb_platform` 的 `BiometricAvailability`）。
  final BiometricAvailability availability;

  /// 切后台多久后回来需要重新解锁（用于说明文字）。
  final Duration gracePeriod;

  /// 是否可以在本机完成验证。「有设备凭据但没录指纹」也算可以（会降级到密码）。
  bool get usable => availability == BiometricAvailability.available;

  /// 不可用时的原因（可用时为 null）。
  String? get unavailableReason => switch (availability) {
    BiometricAvailability.available => null,
    BiometricAvailability.noCredentials => '未录入指纹 / Face ID，也未设置设备密码',
    BiometricAvailability.noHardware => '此设备没有指纹 / Face ID 硬件',
    BiometricAvailability.unsupported => '此平台不支持本机验证',
  };
}

/// 读取「生物识别解锁」状态。
typedef LoadBiometricLock = Future<BiometricLockStatus> Function();

/// 保存「生物识别解锁」开关（选中即保存，与主题同理：需要即时反馈）。
typedef SaveBiometricLock = Future<void> Function(bool enabled);

/// 即时保存的设置独立于同步表单。列表滚动和标签切换都保留在途操作。
class InstantSettingsCards extends StatefulWidget {
  const InstantSettingsCards({
    super.key,
    this.loadThemeMode,
    this.saveThemeMode,
    this.loadBiometricLock,
    this.saveBiometricLock,
  });
  final LoadThemeMode? loadThemeMode;
  final SaveThemeMode? saveThemeMode;
  final LoadBiometricLock? loadBiometricLock;
  final SaveBiometricLock? saveBiometricLock;
  @override
  State<InstantSettingsCards> createState() => _InstantSettingsCardsState();
}

class _InstantSettingsCardsState extends State<InstantSettingsCards>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  @override
  void initState() {
    super.initState();
    unawaited(_loadThemeMode());
    unawaited(_loadBiometricLock());
  }

  /// 当前主题模式。null = 尚未读到（或未接入）。
  ///
  /// ## 为什么单独存一份而不直接读 provider
  ///
  /// 本页不依赖 Riverpod（是纯 `StatefulWidget`，全靠注入），故主题值也走
  /// 注入：读回来的值放这里供 RadioGroup 渲染，切换时调注入的保存回调。
  /// 应用层（`MaterialApp.router` 的 `themeMode`）由 provider 驱动，
  /// 本页只是它的一个编辑入口。
  ThemeMode? _themeMode;

  /// 「生物识别解锁」状态（null = 还没读到 / 未注入）。
  ///
  /// 与 [_themeMode] 同一处理：读不到就禁用开关，不假装成「已关闭」。
  BiometricLockStatus? _biometricLock;

  /// 正在写开关（防止连点产生两个并发写入）。
  bool _togglingBiometric = false;

  /// 「生物识别解锁」的副标题。
  ///
  /// 三种情况必须给出**不同**的文案：可用（说明什么时候会要求验证）、
  /// 设备不可用（说明为什么，以及该去哪儿修）、还没读到（别假装已知）。
  String get _biometricLockSubtitle {
    final status = _biometricLock;
    if (status == null) return '读取中…';
    final reason = status.unavailableReason;
    if (reason != null) return '不可用：$reason';
    final grace = status.gracePeriod.inSeconds;
    return '开启后冷启动、或离开超过 $grace 秒再回来，需指纹 / Face ID 解锁'
        '（未录入时用设备密码）';
  }

  /// 读取主题模式。
  ///
  /// 与首屏设置分开放：它要走数据库（`PreferencesStore`），不该拖慢首屏。
  /// 读不到时保持 null → 区块渲染成「禁用」，而不是假装「跟随系统」
  /// ——后者会让用户以为当前就是跟随系统，而实际只是没读到。
  Future<void> _loadThemeMode() async {
    final loader = widget.loadThemeMode;
    if (loader == null) return;
    try {
      final mode = await loader();
      if (!mounted) return;
      setState(() => _themeMode = mode);
    } catch (e) {
      SpbLog.warn('读取主题模式失败', {'error': e.toString()});
    }
  }

  /// 读取「生物识别解锁」状态（issue #94）。
  ///
  /// 与主题同理不阻塞首屏：它要走偏好库 + 平台能力探测（`local_auth` 可能
  /// 需要一次平台通道往返），不该拖慢设置页首帧。
  Future<void> _loadBiometricLock() async {
    final loader = widget.loadBiometricLock;
    if (loader == null) return;
    try {
      final status = await loader();
      if (!mounted) return;
      setState(() => _biometricLock = status);
    } catch (e) {
      // 读不到就保持 null（开关禁用）。刻意**不**回落成「已关闭」：
      // 那会让用户以为门禁确实关着，而事实是「不知道」。
      SpbLog.warn('读取生物识别解锁状态失败', {'error': e.toString()});
    }
  }

  /// 切换「生物识别解锁」：选中即保存（即时反馈项，与主题同一取舍）。
  Future<void> _toggleBiometricLock(bool enabled) async {
    final saver = widget.saveBiometricLock;
    final current = _biometricLock;
    if (saver == null || current == null || _togglingBiometric) return;
    // 乐观更新：开关必须立刻跟手，等落盘再变会让用户以为没点中。
    setState(() {
      _togglingBiometric = true;
      _biometricLock = BiometricLockStatus(
        enabled: enabled,
        availability: current.availability,
        gracePeriod: current.gracePeriod,
      );
    });
    try {
      await saver(enabled);
    } catch (e) {
      // 失败回滚：界面不能显示一个「看起来开着、实际没生效」的门禁。
      if (!mounted) return;
      setState(() => _biometricLock = current);
      SpbLog.warn('保存生物识别解锁设置失败', {'error': e.toString()});
    } finally {
      if (mounted) setState(() => _togglingBiometric = false);
    }
  }

  /// 切换主题模式：选中即保存（不走 draft，见 [SaveThemeMode] 的说明）。
  Future<void> _setThemeMode(ThemeMode mode) async {
    final saver = widget.saveThemeMode;
    if (saver == null || _themeMode == mode) return;
    final previous = _themeMode;
    // 乐观更新：主题是即时反馈项，等落盘再变会让用户觉得「点了没反应」。
    // 失败时回滚到 previous，避免界面显示的值与库里不一致。
    setState(() => _themeMode = mode);
    try {
      await saver(mode);
    } catch (e) {
      if (!mounted) return;
      setState(() => _themeMode = previous);
      SpbLog.warn('保存主题模式失败', {'error': e.toString()});
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 外观：与其余设置项不同，**选中即保存**（不走 draft）。见
        // [SaveThemeMode] 的说明——主题需要即时反馈。
        if (widget.loadThemeMode != null && widget.saveThemeMode != null) ...[
          const SectionTitle('外观', highlight: true),
          Card(
            key: const ValueKey('settings-appearance'),
            margin: EdgeInsets.zero,
            child: RadioGroup<ThemeMode>(
              groupValue: _themeMode,
              onChanged: (v) {
                if (v != null) _setThemeMode(v);
              },
              child: Column(
                children: [
                  for (final mode in SpbThemeMode.all)
                    RadioListTile<ThemeMode>(
                      key: ValueKey('settings-theme-${mode.name}'),
                      value: mode,
                      title: Text(SpbThemeMode.label(mode)),
                      // 未读到当前值时禁用：宁可让用户等一帧，也不显示一个
                      // 可能错的选中项。
                      enabled: _themeMode != null,
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: SpbSpacing.lg),
        ],
        // 安全：本机门禁（issue #94）。与外观同属「选中即保存」，
        // 因为开/关的效果要立刻能看到（下次冷启动弹不弹验证框）。
        if (widget.loadBiometricLock != null &&
            widget.saveBiometricLock != null) ...[
          const SectionTitle('安全', highlight: true),
          Card(
            key: const ValueKey('settings-security'),
            margin: EdgeInsets.zero,
            child: SwitchListTile(
              key: const ValueKey('settings-biometric-lock'),
              secondary: const Icon(Icons.fingerprint),
              title: const Text('生物识别解锁'),
              subtitle: Text(_biometricLockSubtitle),
              // 读不到状态 / 设备不可用时禁用：一个点不动的开关，
              // 比一个不显示的开关更容易让人以为「应用坏了」——
              // 故同时用 subtitle 说明原因（见 _biometricLockSubtitle）。
              value: _biometricLock?.enabled ?? false,
              onChanged:
                  (_biometricLock == null ||
                      !_biometricLock!.usable ||
                      _togglingBiometric)
                  ? null
                  : _toggleBiometricLock,
            ),
          ),
          const SizedBox(height: SpbSpacing.lg),
        ],
      ],
    );
  }
}
