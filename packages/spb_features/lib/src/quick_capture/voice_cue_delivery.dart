part of 'quick_capture_pages.dart';

/// 动作分档的固定短句：闭集 8 条，不含任何动态内容。
String _replyActionCue(ReplyAction action) => switch (action) {
  ReplyAction.read => '正在查看文件',
  ReplyAction.search => '正在搜索内容',
  ReplyAction.find => '正在查找文件',
  ReplyAction.command => '正在执行命令',
  ReplyAction.edit => '正在修改文件',
  ReplyAction.write => '正在写入文件',
  ReplyAction.web => '正在搜索网络资料',
  ReplyAction.other => '正在处理任务',
};

/// 助手页的声音交付层（§6.125 §11.41 / §11.43 / §11.44 / §11.47）。
///
/// 从 `_QuickCaptureCore` 里抽出来的**唯一出声通道**：事件型固定提示
/// （`_HandsFreeCue`）、语音动作确认（`_cueVoiceAction`）、思考与工具期的限频
/// 进展（`_cueReplyProgress`），以及系统 TTS 的外放抑制窗口。
///
/// 抽出来的判据：这里的每个决定只回答「该不该出声、念哪句固定短句」，
/// 不碰采集、提交、播放与草稿状态机——那些仍在 `_QuickCaptureCore`。它只
/// 通过下面这组接口读宿主状态，因此不会反过来把语音细节散回宿主。
mixin _VoiceCueDelivery<T extends QuickCaptureHost> on State<T> {
  // ---- 宿主（`_QuickCaptureCore`）提供的接口 ----

  /// 本页是否为个人助手页（免手形态）。
  bool get handsFree;

  /// 页面是否还活着且在前台、路由可见（播放/提示都只在这里生效）。
  bool get _pageActive;

  /// 回复轮次阶段：idle 空闲 / sending 发送中 / waiting 等回复 / playing 播报。
  ReplyPlaybackStage get _handsFreeStage;

  /// 当前回复会话（步骤、正文、音频与自动播报开关）。
  CurrentReplySession get _currentReply;

  /// 是否处于同一轮（账号/页面活动代际未变），旧计时器不能改动新轮次。
  bool _replyRoundCurrent(int round, String account, int activity);

  /// 本轮回复是否真的在播报（自动或手动）。
  bool get _isReplyPlaying;

  /// 是否开启自动播报（服务端合成语音）。
  bool get _ttsEnabled;

  /// 头像短反应钩子；非免手页是空实现。
  void _onHandsFreeAvatarReaction(AssistantAvatarReactionType type);

  /// 采集反馈重算（外放窗口需要它把「自己的声音」排除掉）。
  void _scheduleCaptureFeedback();

  /// 上一次看到的采集相位（忽略提示限频用），由宿主更新；本层只在重置时清空。
  set _lastVoicePhase(VoiceActivationPhase? value);

  // ---- 状态（只属于声音交付） ----

  /// 状态提示语音的外放窗口（§6.125 §11.41）。
  ///
  /// 窗口内采到的句子大概率是我们自己念的提示：既不能追加草稿，也不能弹
  /// 「这句没有收」。按字数估时长，到点自动失效，不依赖平台回调。
  Timer? _statusTtsWindow;
  bool get _statusTtsSpeaking => _statusTtsWindow?.isActive ?? false;

  /// 是否真的起播过提示语音：没播过就不必向平台发停止（保持默认关闭时零调用）。
  bool _statusTtsStarted = false;
  bool get _statusTtsEnabled => handsFree && widget.handsFreeStatusTtsEnabled;

  /// 同一失败可能同时从会话启动回调和控制器状态回调上报；只提示一次。
  bool _microphoneFailureCued = false;

  /// 等待回复时连续听到无效语音，强提示至少间隔一段时间，避免噪声环境反复震动。
  Timer? _ignoredCueCooldown;

  /// 思考/工具期的固定短句提示（§6.125 §11.44）。
  ///
  /// 一段回复可能很久没有正文：思考无旁白、工具调用无声音。这里只在**确实
  /// 静默**时补一句固定短句，并严格限频：同一轮最多 3 句、两句间隔 ≥ 8 秒。
  Timer? _replySilenceTimer;
  Timer? _replyCueCooldown;
  int _replyCueRound = -1;
  int _replyCueCount = 0;
  bool _replyCueFailureCued = false;
  ReplyAction? _replyCueAction;

  static const _replySilenceThreshold = Duration(seconds: 8);
  static const _replyCueMinGap = Duration(seconds: 8);
  static const _replyCueMaxPerRound = 3;

  void _resetHandsFreeCueState() {
    _microphoneFailureCued = false;
    _ignoredCueCooldown?.cancel();
    _ignoredCueCooldown = null;
    _lastVoicePhase = null;
    _stopReplyCueWindow();
  }

  /// 无障碍播报：只在平台支持时发声（Android 的 announcement 已被官方标记
  /// 为干扰性行为，靠 `liveRegion` 承担；iOS/web 用这条通道）。
  ///
  /// 这是**读屏用户**的通道，不是「自己会说话」：不带读屏的固定状态提示走
  /// `SystemTts`（[SystemTts]，§6.125 §11.41），与这条通道并存、互不替代。
  void _announceStatus(String message) {
    final view = View.maybeOf(context);
    if (view == null || !MediaQuery.supportsAnnounceOf(context)) return;
    final direction = Directionality.maybeOf(context) ?? TextDirection.ltr;
    unawaited(SemanticsService.sendAnnouncement(view, message, direction));
  }

  /// 同一次开麦/租约失败只提示一次；重试进入 starting 后允许再次提示。
  void _cueMicrophoneFailure() {
    if (!handsFree || !_pageActive || _microphoneFailureCued) return;
    _microphoneFailureCued = true;
    _handsFreeCue(_HandsFreeCue.microphoneFailed);
  }

  /// 免手页的非视觉提示：不同事件给不同的触觉强度、系统提示音与（开启偏好后）
  /// 一句固定状态提示语音。
  ///
  /// 不朗读内容：状态语音只念
  /// 固定短句（§6.125 §11.41），回复正文仍走服务端 TTS 产物。桌面和不支持触觉
  /// 的平台自动退化为空操作，不能拿它替代状态文字。
  void _handsFreeCue(_HandsFreeCue cue) {
    if (!handsFree || !_pageActive) return;
    switch (cue) {
      case _HandsFreeCue.ignored:
      case _HandsFreeCue.paused:
      case _HandsFreeCue.transcriptionFailed:
      case _HandsFreeCue.microphoneFailed:
        if (_handsFreeStage == ReplyPlaybackStage.playing) return;
        unawaited(HapticFeedback.heavyImpact());
        unawaited(_playCueSound(urgent: true));
        _announceStatus(cue.message);
        _speakCue(cue.message);
      case _HandsFreeCue.sent:
        unawaited(HapticFeedback.mediumImpact());
        unawaited(_playCueSound(urgent: false));
        _announceStatus(cue.message);
        _speakCue(cue.message);
      case _HandsFreeCue.replyArrived:
        _onHandsFreeAvatarReaction(AssistantAvatarReactionType.replyArrived);
        unawaited(HapticFeedback.mediumImpact());
        unawaited(_playCueSound(urgent: true));
        _announceStatus(cue.message);
        // 自动播报马上就会出声：回复语音本身就是「到了」的信号，
        // 不再叠一句提示，也避免两个通道抢音频焦点。
        if (!_ttsEnabled) _speakCue(cue.message);
      case _HandsFreeCue.needsRepeat:
        _onHandsFreeAvatarReaction(AssistantAvatarReactionType.needsRepeat);
        unawaited(HapticFeedback.heavyImpact());
        unawaited(_playCueSound(urgent: true));
        _announceStatus(cue.message);
        _speakCue(cue.message);
      case _HandsFreeCue.stepFailed:
        // 工具调用失败不是致命错误：只是有一歩没成功，继续处理。
        if (_handsFreeStage == ReplyPlaybackStage.playing) return;
        _onHandsFreeAvatarReaction(AssistantAvatarReactionType.error);
        unawaited(HapticFeedback.heavyImpact());
        unawaited(_playCueSound(urgent: true));
        _announceStatus(cue.message);
        _speakCue(cue.message);
    }
  }

  /// 一轮回复开始：登记本轮提示配额，并起一个静默计时器（§6.125 §11.44）。
  ///
  /// 思考没旁白、工具调用没声音时，8 秒后补一句固定短句；有正文或音频到达
  /// 就不补——那种时候用户已经听得到东西了。
  void _startReplyCueWindow(int round, String account, int activity) {
    _stopReplyCueWindow();
    _replyCueRound = round;
    _replyCueCount = 0;
    _replyCueFailureCued = false;
    _replyCueAction = null;
    _replySilenceTimer = Timer(_replySilenceThreshold, () {
      _replySilenceTimer = null;
      if (!_replyRoundCurrent(round, account, activity)) return;
      if (_currentReply.text.trim().isNotEmpty) return;
      if (_currentReply.playbackAudio.isNotEmpty) return;
      _cueReplyProgress('还在处理，请稍等', round, account, activity);
    });
  }

  void _stopReplyCueWindow() {
    _replySilenceTimer?.cancel();
    _replySilenceTimer = null;
    _replyCueCooldown?.cancel();
    _replyCueCooldown = null;
    _replyCueRound = -1;
  }

  /// 工具步骤变化（动作/状态/计数）：只按动作分档说固定短句，不念工具名、
  /// 参数或输出；失败只在本轮第一次升级为错误类提示。
  void _onReplySteps(int round, String account, int activity) {
    if (!_replyRoundCurrent(round, account, activity)) return;
    final steps = _currentReply.steps;
    if (steps.isEmpty) return;
    final failed = steps.any((step) => step.state == ReplyActionState.failed);
    if (failed && !_replyCueFailureCued) {
      _replyCueFailureCued = true;
      _handsFreeCue(_HandsFreeCue.stepFailed);
      return;
    }
    ReplyAction? running;
    for (final step in steps) {
      if (step.state == ReplyActionState.running) running = step.action;
    }
    if (running == null || running == _replyCueAction) return;
    _replyCueAction = running;
    _cueReplyProgress(_replyActionCue(running), round, account, activity);
  }

  /// 思考/工具期的限频提示：一轮最多 3 句、两句间隔 ≥ 8 秒。
  void _cueReplyProgress(
    String message,
    int round,
    String account,
    int activity,
  ) {
    if (!_replyRoundCurrent(round, account, activity)) return;
    if (_replyCueRound != round) return;
    if (_handsFreeStage != ReplyPlaybackStage.waiting &&
        _handsFreeStage != ReplyPlaybackStage.playing) {
      return;
    }
    // 播报中不补：回复音频自己就占着声道。
    if (_isReplyPlaying) return;
    if (_replyCueCount >= _replyCueMaxPerRound) return;
    if (_replyCueCooldown?.isActive ?? false) return;
    _replyCueCount++;
    _replyCueCooldown?.cancel();
    _replyCueCooldown = Timer(_replyCueMinGap, () {
      _replyCueCooldown = null;
    });
    _cueVoiceAction(message);
  }

  /// 语音口令生效后的听觉确认（§6.125 §11.43）。
  ///
  /// 免手场景用户不看屏：口令生效必须有一条固定短句 + 触觉 + 提示音，
  /// 否则用户只能盯着状态行猜有没有生效。仍然只念固定文案，
  /// 不念草稿、回复正文或任何服务端文本（与 [_speakCue] 同一约束）。
  ///
  /// [stopsReplyAudio] 用于刚刚停掉播报的口令（跳过/停止/不播了）：此时
  /// 阶段还停在 `playing`，但喇叭已经被命令停掉，确认语音不会与回复抢声道。
  void _cueVoiceAction(String message, {bool stopsReplyAudio = false}) {
    if (!handsFree || !_pageActive) return;
    unawaited(HapticFeedback.selectionClick());
    unawaited(_playCueSound(urgent: false));
    _announceStatus(message);
    _speakCue(message, duringPlaybackStop: stopsReplyAudio);
  }

  /// 固定状态提示的系统语音播报（§6.125 §11.41）。
  ///
  /// 只念固定状态文案：回复正文、草稿、错误详情与任何服务端文本都不进
  /// 这条通道（音色不可控、长文本断句差，且外放会被自己的麦克风采到）。
  /// 偏好关闭、宿主未注入 [SystemTts] 或正在播回复语音时什么都不做。
  void _speakCue(String text, {bool duringPlaybackStop = false}) {
    if (!_statusTtsEnabled) return;
    final tts = widget.systemTts;
    if (tts == null) return;
    if (!duringPlaybackStop && _handsFreeStage == ReplyPlaybackStage.playing) {
      return;
    }
    _statusTtsWindow?.cancel();
    _statusTtsStarted = true;
    // 窗口按字数估：这段里采到的句子是我们自己的外放，不当用户输入。
    _statusTtsWindow = Timer(
      Duration(milliseconds: 900 + 110 * text.length),
      _scheduleCaptureFeedback,
    );
    unawaited(() async {
      try {
        await tts.speak(text);
      } on Object catch (error) {
        // 平台层已记失败；提示语音是冗余通道，不能影响页面状态。
        SpbLog.debug('状态提示语音失败', {'error': '$error'});
      }
    }());
  }

  /// 停掉提示语音并关掉外放窗口（页面离开、回复音频开始、用户暂停/跳过）。
  void _stopStatusTts() {
    final wasStarted = _statusTtsStarted;
    _statusTtsStarted = false;
    _statusTtsWindow?.cancel();
    _statusTtsWindow = null;
    final tts = widget.systemTts;
    if (!wasStarted || tts == null) return;
    unawaited(() async {
      try {
        await tts.stop();
      } on Object catch (error) {
        SpbLog.debug('状态提示语音停止失败', {'error': '$error'});
      }
    }());
  }

  /// 系统提示音：`alert` 只在桌面平台有实现，Android/iOS 会**静默忽略**
  /// （`SystemSound` 文档明写「desktop platforms are the only platforms that
  /// support a system alert sound」）。
  ///
  /// 所以移动端退回 `click`：它至少保证「不看屏也知道发生了一件事」，两个等级的
  /// 区别由触觉强度承担。真正的多音色 earcon 需要自带音频资源或播放器，会和
  /// 免手播放抢媒体租约，不在本页做（§6.125 §11.16）。
  Future<void> _playCueSound({required bool urgent}) {
    final desktop = switch (Theme.of(context).platform) {
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => true,
      _ => false,
    };
    return SystemSound.play(
      desktop && urgent ? SystemSoundType.alert : SystemSoundType.click,
    );
  }
}

/// 免手页的非视觉提示事件。
///
/// 常用状态只用单击/双击；异常增加强触觉与可选的固定语音。
enum _HandsFreeCue {
  sent('已发送，正在等待回复'),
  replyArrived('回复已到达'),
  needsRepeat('没听清，请再说一次'),
  ignored('正在等回复，这句没有收'),
  paused('听写已暂停'),
  transcriptionFailed('转写失败，请重试或重说'),
  microphoneFailed('麦克风未开启，请检查设备'),
  stepFailed('有一步没成功，仍在继续');

  const _HandsFreeCue(this.message);
  final String message;
}
