import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_features/spb_features.dart';

/// 唤醒只发出导航意图，由持有 router 的 app 打开输入页。
final voiceWakeRequestProvider = NotifierProvider<VoiceWakeRequest, int>(
  VoiceWakeRequest.new,
);

class VoiceWakeRequest extends Notifier<int> {
  @override
  int build() => 0;
  void request() => state++;
}

/// 快捷入口要求直接录一条语音指令（不需要说唤醒词）。
///
/// 和 [voiceWakeRequestProvider] 分开：唤醒是“已经在输入页”，快捷入口还需要
/// 打开页面并主动开麦，两者的权限与失败表现不同，不能共用同一个计数器。
final voiceCommandRequestProvider = NotifierProvider<VoiceCommandRequest, int>(
  VoiceCommandRequest.new,
);

class VoiceCommandRequest extends Notifier<int> {
  @override
  int build() => 0;

  void request() => state++;

  /// 消费后归零：避免同一请求在重建时反复开麦。
  void consume() {
    if (state != 0) state = 0;
  }
}

/// 快捷入口（长按图标 / 桌面小组件）投给快速输入页的「录一条语音命令」意图。
///
/// ## 为什么不让 app 直接调控制器开麦
///
/// 免手页的可消费唤醒接管请求，独立于一次性命令入口。
final handsFreeWakeIntentProvider = Provider<HandsFreeWakeIntent>((ref) {
  final intent = HandsFreeWakeIntent();
  ref.onDispose(intent.dispose);
  return intent;
});

/// 命令模式是输入页的状态（提示文案、结束收尾、把转写分派成命令还是正文）。
/// app 若自己开麦，页面会按听写渲染：用户说「打开设置」，结果被追加成草稿。
/// 于是入口只投意图，页面自己开麦并负责模式；见 `VoiceCommandIntent` 的说明。
final voiceCommandIntentProvider = Provider<VoiceCommandIntent>((ref) {
  final intent = VoiceCommandIntent();
  ref.onDispose(intent.dispose);
  return intent;
});
