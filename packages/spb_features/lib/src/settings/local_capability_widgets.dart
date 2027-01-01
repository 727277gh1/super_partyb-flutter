import 'dart:async';

import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

/// 本地能力授权的读写入口，由 app 层按当前登录账号注入。
typedef LoadLocalCapabilityGrants = Future<Set<LocalCapability>> Function();
typedef SaveLocalCapabilityGrant = Future<Set<LocalCapability>> Function(
  LocalCapability capability,
  bool enabled,
);

/// 可撤销、逐项授权的设置卡片。
class LocalCapabilitySettings extends StatefulWidget {
  const LocalCapabilitySettings({
    super.key,
    required this.load,
    required this.save,
  });

  final LoadLocalCapabilityGrants load;
  final SaveLocalCapabilityGrant save;

  @override
  State<LocalCapabilitySettings> createState() =>
      _LocalCapabilitySettingsCardState();
}

class _LocalCapabilitySettingsCardState extends State<LocalCapabilitySettings> {
  Set<LocalCapability> _grants = const {};
  final Set<LocalCapability> _saving = {};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final grants = await widget.load();
      if (!mounted) return;
      setState(() {
        _grants = grants;
        _loading = false;
        _error = null;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取本地能力授权失败';
      });
    }
  }

  Future<void> _set(LocalCapability capability, bool enabled) async {
    if (_saving.contains(capability)) return;
    setState(() => _saving.add(capability));
    try {
      final grants = await widget.save(capability, enabled);
      if (!mounted) return;
      setState(() {
        _grants = grants;
        _error = null;
      });
    } on Object {
      if (!mounted) return;
      setState(() => _error = '保存授权失败，请重试');
    } finally {
      if (mounted) setState(() => _saving.remove(capability));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const SpbCard.group(
        key: ValueKey('local-capability-settings'),
        child: SpbListRow(
          title: Text('本地能力授权'),
          trailing: SpbSpinner(size: SpbSpacing.xl),
        ),
      );
    }
    return SpbCard.group(
      key: const ValueKey('local-capability-settings'),
      child: Column(
        children: [
          const SpbListRow(
            leading: Icon(Icons.devices_other_outlined),
            title: Text('本地能力授权'),
            subtitle: Text('默认关闭；可随时逐项撤销。每次调用仍需单独确认。'),
          ),
          for (final capability in LocalCapability.values)
            SwitchListTile.adaptive(
              key: ValueKey('local-capability-grant-${capability.wire}'),
              value: _grants.contains(capability),
              onChanged: _saving.isNotEmpty
                  ? null
                  : (enabled) => _set(capability, enabled),
              title: Text(_capabilityTitle(capability)),
              subtitle: Text(_capabilityDescription(capability)),
            ),
          if (_error != null)
            SpbListRow(
              key: const ValueKey('local-capability-settings-error'),
              title: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              trailing: TextButton(onPressed: _load, child: const Text('重试')),
            ),
        ],
      ),
    );
  }
}

String _capabilityTitle(LocalCapability capability) => switch (capability) {
  LocalCapability.systemOpenUrl => '打开 HTTPS 链接',
  LocalCapability.appOpenSettings => '打开应用设置',
  LocalCapability.appOpenSearch => '打开应用搜索',
};

String _capabilityDescription(LocalCapability capability) =>
    switch (capability) {
      LocalCapability.systemOpenUrl => '使用系统默认浏览器；每次打开前展示完整链接并再次确认。',
      LocalCapability.appOpenSettings => '只导航到设置页，不修改任何设置值。',
      LocalCapability.appOpenSearch => '只预填搜索词，不自动读取或提交搜索结果。',
    };

/// 单次设备调用确认内容。按钮操作由宿主协调器执行。
class LocalCapabilityConfirmationDialog extends StatefulWidget {
  const LocalCapabilityConfirmationDialog({
    super.key,
    required this.call,
    required this.onAccept,
    required this.onReject,
    this.now,
  });

  final LocalCapabilityDeviceCall call;
  final VoidCallback onAccept;
  final VoidCallback onReject;
  final DateTime? now;

  @override
  State<LocalCapabilityConfirmationDialog> createState() =>
      _LocalCapabilityConfirmationDialogState();
}

class _LocalCapabilityConfirmationDialogState
    extends State<LocalCapabilityConfirmationDialog> {
  late bool _expired;
  Timer? _expiryTimer;

  LocalCapabilityDeviceCall get call => widget.call;
  VoidCallback get onAccept => widget.onAccept;
  VoidCallback get onReject => widget.onReject;
  DateTime? get now => widget.now;

  bool _isExpired() =>
      !(now ?? DateTime.now().toUtc()).isBefore(call.expiresAt.toUtc());

  @override
  void initState() {
    super.initState();
    _expired = _isExpired();
    // 时长守卫豁免：过期检查轮询周期，不是动效。
    _expiryTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      final expired = _isExpired();
      if (expired != _expired && mounted) {
        setState(() => _expired = expired);
      }
    });
  }

  @override
  void didUpdateWidget(covariant LocalCapabilityConfirmationDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    final expired = _isExpired();
    if (expired != _expired) _expired = expired;
  }

  @override
  void dispose() {
    _expiryTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final expired = _expired;
    final capability = LocalCapability.fromWire(call.capabilityWire);
    final title = switch (capability) {
      LocalCapability.systemOpenUrl => '打开 HTTPS 链接',
      LocalCapability.appOpenSettings => '打开应用设置',
      LocalCapability.appOpenSearch => '打开应用搜索',
      null => '未知能力（将拒绝执行）',
    };
    final args = call.args ?? const <String, Object?>{};
    final target = switch (capability) {
      LocalCapability.systemOpenUrl => args['url']?.toString() ?? '链接缺失',
      LocalCapability.appOpenSearch =>
        args['query']?.toString().trim().isNotEmpty == true
            ? args['query'].toString()
            : '（未预填搜索词）',
      LocalCapability.appOpenSettings => '应用设置页',
      null => '目标不可识别',
    };
    return PopScope(
      canPop: false,
      child: AlertDialog(
        key: const ValueKey('local-capability-confirmation'),
        title: Text(expired ? '请求已过期' : '确认本次设备操作'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, key: const ValueKey('local-capability-name')),
              const SizedBox(height: 8),
              const Text('目标'),
              SelectableText(
                target,
                key: const ValueKey('local-capability-target'),
              ),
              const SizedBox(height: 8),
              Text(
                '触发 turn：${call.turnId}',
                key: const ValueKey('local-capability-turn'),
              ),
              const SizedBox(height: 8),
              Text('请求有效期至：${call.expiresAt.toLocal()}'),
              if (expired) ...[
                const SizedBox(height: 12),
                const Text('此请求已过期，不会执行。'),
              ],
              if (capability == null) const Text('该能力不在本机允许的能力清单中。'),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('local-capability-reject'),
            onPressed: onReject,
            child: const Text('拒绝'),
          ),
          FilledButton(
            key: const ValueKey('local-capability-accept'),
            onPressed: expired || capability == null ? null : onAccept,
            child: const Text('确认并执行一次'),
          ),
        ],
      ),
    );
  }
}

/// 按能力生成展示名，供两端 router 与 widget tests 共用。
String localCapabilityTitle(LocalCapability? capability) =>
    switch (capability) {
      LocalCapability.systemOpenUrl => '打开 HTTPS 链接',
      LocalCapability.appOpenSettings => '打开应用设置',
      LocalCapability.appOpenSearch => '打开应用搜索',
      null => '未知能力',
    };

/// 通过不可点遮罩关闭的对话框承载待确认调用；不在构造/展示时执行动作。
Future<bool?> showLocalCapabilityConfirmation(
  BuildContext context, {
  required LocalCapabilityDeviceCall call,
}) => showDialog<bool>(
  context: context,
  barrierDismissible: false,
  builder: (context) => LocalCapabilityConfirmationDialog(
    call: call,
    onAccept: () => Navigator.of(context).pop(true),
    onReject: () => Navigator.of(context).pop(false),
  ),
);
