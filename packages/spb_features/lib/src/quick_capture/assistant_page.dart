part of 'quick_capture_pages.dart';

/// 个人助手页（/hands-free）。与快速输入窗共用发送资格、采集和回复会话。
class AssistantPage extends QuickCaptureHost {
  const AssistantPage({
    super.key,
    required super.submit,
    super.dragDrop,
    super.onContentHeight,
    super.onClose,
    this.onExpand,
    super.hintText,
    super.autofocus,
    super.showKeyboardHints,
    super.autoStartVoice,
    super.initialText,
    super.initialFiles,
    super.initialError,
    super.voiceActivation,
    super.voiceDecide,
    super.voiceEdit,
    super.voiceDecideCancellable,
    super.voiceEditCancellable,
    super.commandIntent,
    super.handsFreeWakeIntent,
    super.onOpenSettings,
    super.onOpenHandsFree,
    super.settingsDiscardsDraft,
    super.fillController,
    super.fillMode,
    super.submissionStore,
    super.submissionAccountId,
    super.submissionSessionId,
    super.submissionActive,
    super.voiceSendSettings,
    super.voiceprintEvidence,
    super.handsFreeTtsEnabled,
    super.onHandsFreeTtsChanged,
    super.handsFreeStatusTtsEnabled,
    super.onHandsFreeStatusTtsChanged,
    super.handsFreeDeliveryMode,
    super.onHandsFreeDeliveryModeChanged,
    super.systemTts,
    super.createVoiceReply,
    super.loadTurns,
    super.loadVoiceReplyMedia,
    super.createVoiceReplyPlayer,
    super.screenAwake,
    super.agentNameOf,
    this.loadAgent,
  });

  /// 由桌面宿主在悬浮模式下注入。展开时保留本页的草稿和语音会话。
  final VoidCallback? onExpand;

  /// 读取当前助手的安全配置（只读弹层用）；null 表示宿主未接入。
  final HandsFreeAgentLoader? loadAgent;

  @override
  State<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends _QuickCaptureCore<AssistantPage> {
  @override
  bool get handsFree => true;

  final _scroll = ScrollController();

  /// 播报播放器在两种形态（含桌面双栏）之间移动时保住同一个 Element/State，
  /// 切换形态不重建播放器、不打断正在播的回复。
  final _playerHostKey = GlobalKey(debugLabel: 'hands-free-player-host');

  /// 底部大输入框默认折叠为语音坞；只有需要核对/编辑草稿时才展开。
  bool _composerExpanded = false;

  /// 交付方式（§11.46）。默认语音（通话式）；切模式不重建采集、不重提
  /// 请求、不改草稿，也不自动开麦或开外放。
  ///
  /// 本页选过就以本页为准，否则跟随宿主偏好（偏好异步加载，加载完成后随
  /// 重建生效）。
  VoiceHandsFreeDeliveryMode? _deliveryModeLocal;

  VoiceHandsFreeDeliveryMode get _deliveryMode =>
      _deliveryModeLocal ??
      widget.handsFreeDeliveryMode ??
      VoiceHandsFreeDeliveryMode.voice;

  /// 语音模式下「详情」（正文/步骤/历史）的显式选择；null 表示按有没有
  /// 音频交付自动决定。用户点过一次开关后就一直按他的选择（直到换形态）。
  bool? _voiceDetailsChoice;

  /// 本轮已经自动展开过详情（§11.50）：音频后到或用户点重播都不再自动
  /// 收起，避免正文刚出现/正在读时突然消失。新轮次开始与换形态时清零。
  bool _detailsSticky = false;

  bool get _voiceMode => _deliveryMode == VoiceHandsFreeDeliveryMode.voice;

  /// 语音模式下正文是否直接可读（§11.46 自动判据 + §11.50 本轮粘住）。
  ///
  /// 有音频交付时收起（用户在听，不在读）；没有音频（自动播报关闭、
  /// TTS 不可用/失败/超时）时正文就是唯一交付，必须可见。
  ///
  /// 纯查询：粘住状态由 [_syncVoiceDetailsSticky] 在会话事件里更新，
  /// 不在 build 里改字段。
  bool get _voiceDetailsDelivering =>
      _displayedReplyAudio.isNotEmpty &&
      (_isReplyPlaying || _currentReply.autoPlay || _currentReply.manualPlay);

  bool get _voiceDetailsAutoVisible =>
      !_currentReply.loading &&
      _displayedReplyText.trim().isNotEmpty &&
      !_voiceDetailsDelivering;

  bool _resolveVoiceDetailsVisible() {
    if (!_voiceMode) return true;
    final choice = _voiceDetailsChoice;
    if (choice != null) return choice;
    if (_detailsSticky) return true;
    return _voiceDetailsAutoVisible;
  }

  /// 本轮已经自动展开过详情（§11.50）：新轮次开始或清空时失效；
  /// 自动可读时置位。只在会话/形态变化时调用。
  void _syncVoiceDetailsSticky() {
    if (_currentReply.text.isEmpty && _currentReply.audio.isEmpty) {
      _detailsSticky = false;
    }
    if (_voiceMode &&
        _voiceDetailsChoice == null &&
        !_detailsSticky &&
        _voiceDetailsAutoVisible) {
      _detailsSticky = true;
    }
  }

  /// 新一轮回复开始或清空时，粘住的详情选择失效。
  @override
  void _onSessionChanged() {
    _syncVoiceDetailsSticky();
    super._onSessionChanged();
  }

  @override
  void _onPresentationChanged() => _syncVoiceDetailsSticky();

  /// 头像短反应：id 每次递增，同一事件不重复播放。
  AssistantAvatarReaction? _avatarReaction;
  int _avatarReactionSeq = 0;

  /// 真实播放进度（0..1），供播报状态驱动嘴巴与喇叭动效；非循环动画。
  final _playbackActivity = ValueNotifier<double>(0);

  @override
  void dispose() {
    _playbackActivity.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 真实活动信号：流式正文长度 / 工具步骤变化；只用于推进当前状态动效。
  double _avatarActivityFor(AssistantPresenceStage stage) {
    if (stage == AssistantPresenceStage.replying) {
      return _currentReply.text.length.toDouble();
    }
    if (stage == AssistantPresenceStage.tooling) {
      var activity = 0;
      for (final step in _currentReply.steps) {
        activity += step.count * 17 + step.action.index + 1;
      }
      return activity.toDouble();
    }
    return 0;
  }

  @override
  void _onDraftChangedForPage() {
    // 发送成功清空草稿后自动收回；用户正在输入（有焦点）时不打断。
    if (_composerExpanded &&
        _controller.text.trim().isEmpty &&
        !_focusNode.hasFocus &&
        !_busy) {
      _composerExpanded = false;
    }
  }

  @override
  void _onHandsFreeDraftReview() {
    if (!mounted || _composerExpanded) return;
    setState(() => _composerExpanded = true);
  }

  @override
  void _onHandsFreeSubmitted() {
    _focusNode.unfocus();
    SpbHaptics.lightImpact(context);
    _onHandsFreeAvatarReaction(AssistantAvatarReactionType.send);
    if (mounted && _composerExpanded) {
      setState(() => _composerExpanded = false);
    }
  }

  @override
  void _onHandsFreeAvatarReaction(AssistantAvatarReactionType type) {
    if (!mounted) return;
    setState(() {
      _avatarReaction = AssistantAvatarReaction(type, ++_avatarReactionSeq);
    });
  }

  void _setDeliveryMode(VoiceHandsFreeDeliveryMode mode) {
    if (mode == _deliveryMode || !mounted) return;
    setState(() {
      _deliveryModeLocal = mode;
      // 换形态时重新按自动判据决定要不要展开详情。
      _voiceDetailsChoice = null;
      _detailsSticky = false;
      _syncVoiceDetailsSticky();
    });
    widget.onHandsFreeDeliveryModeChanged?.call(mode);
    _logHandsFree('切换交付方式', {'mode': mode.name});
    // 文字形态把当前回复作为落点：切过去直接定位到正文，不让人从头找。
    if (mode == VoiceHandsFreeDeliveryMode.text) {
      _revealReplyText();
    }
  }

  /// 顶栏/输入区的形态切换：补一次头像反应，触觉由调用入口补。
  void _switchDeliveryModeFromUi(VoiceHandsFreeDeliveryMode mode) {
    _onHandsFreeAvatarReaction(AssistantAvatarReactionType.modeSwitch);
    _setDeliveryMode(mode);
  }

  /// 语音模式拇指区的「键盘」：保留草稿/会话/播放，切到文字形态。
  void _switchToTextFromVoice() {
    SpbHaptics.selectionClick(context);
    _switchDeliveryModeFromUi(VoiceHandsFreeDeliveryMode.text);
  }

  /// 文字模式输入区的语音入口：保留草稿/会话/播放，切回通话形态。
  void _switchToVoiceFromText() {
    SpbHaptics.selectionClick(context);
    _switchDeliveryModeFromUi(VoiceHandsFreeDeliveryMode.voice);
  }

  /// §11.47：「文字模式 / 通话模式」口令。悬浮窗没有第二种形态。
  @override
  bool _canSwitchDeliveryModeByVoice(bool voiceMode) => true;

  @override
  void _switchDeliveryModeByVoice(bool voiceMode) {
    // 已经是这个形态也要接住这句：口令不能变成草稿正文，而且要让用户听到
    // 「现在就是这个形态」，而不是静默丢掉。
    if (_voiceMode == voiceMode) {
      _cueVoiceAction(voiceMode ? '现在就是语音模式' : '现在就是文字模式');
      return;
    }
    _onHandsFreeAvatarReaction(AssistantAvatarReactionType.modeSwitch);
    _setDeliveryMode(
      voiceMode
          ? VoiceHandsFreeDeliveryMode.voice
          : VoiceHandsFreeDeliveryMode.text,
    );
    _cueVoiceAction(voiceMode ? '已切到语音模式' : '已切到文字模式');
  }

  /// §11.47：「我能做什么」口令——打开口令清单，同时给一句听觉确认。
  @override
  void _onVoiceHelpRequested() {
    _onHandsFreeAvatarReaction(AssistantAvatarReactionType.modeSwitch);
    _cueVoiceAction('口令清单已打开');
    unawaited(_showCommandHelp());
  }

  /// 按需展开「可用口令」（§11.43 的可发现性不改：从常驻小字→按需弹层）。
  Future<void> _showCommandHelp() async {
    await showModalBottomSheet<void>(
      context: context,
      sheetAnimationStyle: spbSheetAnimationStyle(context),

      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _CommandHelpSheet(phase: _handsFreePhase()),
    );
  }

  Future<void> _showVoiceGuide() async {
    await showModalBottomSheet<void>(
      context: context,
      sheetAnimationStyle: spbSheetAnimationStyle(context),
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => const _VoiceGuideSheet(),
    );
  }

  /// 当前相位：哪几条口令现在能用（与 `_consumeLocalCommand` 的相位门一致）。
  _CommandPhase _handsFreePhase() {
    if (_handsFreeManaged) {
      return switch (_handsFreeStage) {
        ReplyPlaybackStage.playing => _CommandPhase.playing,
        ReplyPlaybackStage.waiting => _CommandPhase.waiting,
        _ => _CommandPhase.sending,
      };
    }
    final voice = widget.voiceActivation;
    if (!_continuousActive) {
      return voice?.phase == VoiceActivationPhase.error
          ? _CommandPhase.error
          : _CommandPhase.idle;
    }
    if (_continuousSession.phase == ContinuousVoicePhase.paused ||
        voice?.continuousIdle == true) {
      return _CommandPhase.paused;
    }
    if (voice?.phase == VoiceActivationPhase.error) {
      return _CommandPhase.error;
    }
    if (_continuousStarting || voice?.phase == VoiceActivationPhase.starting) {
      return _CommandPhase.starting;
    }
    if (_continuousSession.isProcessing ||
        _decideBusy ||
        _editBusy ||
        voice?.phase == VoiceActivationPhase.transcribing ||
        voice?.phase == VoiceActivationPhase.review) {
      return _CommandPhase.processing;
    }
    return _CommandPhase.listening;
  }

  /// 语音模式的主状态（§11.46）。
  ///
  /// 与顶栏共用 `_captureStatus` 的措辞与判据，只有一处不同：回复轮次不再
  /// 把口令表当状态（改成「正在思考 / 正在执行 / 正在回答」），而且具体错误
  /// 已由输入反馈区完整展示，这里只给一句短状态，不重复长文。
  ///
  /// 派生状态优先级表（高 → 低，审计后收敛）：
  /// - `_voiceStageStatus`：error hint > 待确认/待选（在 `_captureStatus` 内）>
  ///   `_captureStatus(stage: true)`
  /// - `_captureStatus`：待确认 > 待选 > managed（monitoring → stage；否则
  ///   已关麦/未开启）> notice > voice.error > !active > paused > starting >
  ///   processing > recording > listening 校验 > unresolved「请重说」>「请说」
  /// - `_avatarMood`：error > speaking > thinking > listening（仅真实监听且未
  ///   暂停）> idle
  /// - `_captureControlState`：managed（停播并关麦/关麦/已关麦/无法开麦）>
  ///   active（继续/暂停）>「开始听」
  String _voiceStageStatus() {
    final hint = _hint;
    if (hint != null && hint.kind == HintKind.error) {
      return hint.shortLabel ?? '出错了';
    }
    final voice = widget.voiceActivation;
    final paused =
        _continuousSession.phase == ContinuousVoicePhase.paused ||
        voice?.continuousIdle == true;
    return _captureStatus(voice, paused: paused, stage: true).$1;
  }

  void _expandComposer() {
    if (_composerExpanded) return;
    SpbHaptics.selectionClick(context);
    setState(() => _composerExpanded = true);
  }

  void _collapseComposer() {
    _focusNode.unfocus();
    if (!_composerExpanded) return;
    setState(() => _composerExpanded = false);
  }

  bool get _waveformActive {
    final voice = widget.voiceActivation;
    if (voice == null || _handsFreeManaged) return false;
    return switch (voice.phase) {
      VoiceActivationPhase.listening ||
      VoiceActivationPhase.recording ||
      VoiceActivationPhase.enrolling => true,
      _ => false,
    };
  }

  /// 回复失败/超时：与普通提示文案区分开，避免头像把错误画成完成/空闲。
  bool get _replyFailed =>
      _currentReply.failed ||
      _currentReply.ttsStatus == QuickCaptureTtsStatus.failed ||
      (_currentReply.ttsStatus == QuickCaptureTtsStatus.timedOut &&
          _currentReply.audio.isEmpty);

  /// 部分语音可用：`partial` 或已拿到部分音频但等待超时。
  bool get _partialTts =>
      _currentReply.ttsStatus == QuickCaptureTtsStatus.partial ||
      (_currentReply.ttsStatus == QuickCaptureTtsStatus.timedOut &&
          _currentReply.audio.isNotEmpty);

  AssistantAvatarMood get _avatarMood {
    final voice = widget.voiceActivation;
    if (voice?.phase == VoiceActivationPhase.error ||
        _hint?.kind == HintKind.error ||
        _replyFailed) {
      return AssistantAvatarMood.error;
    }
    if (_handsFreeStage == ReplyPlaybackStage.playing || _isReplyPlaying) {
      return AssistantAvatarMood.speaking;
    }
    if (_currentReply.loading ||
        _handsFreeStage == ReplyPlaybackStage.waiting ||
        _handsFreeStage == ReplyPlaybackStage.sending ||
        _decideBusy ||
        _editBusy ||
        _continuousSession.isProcessing ||
        voice?.phase == VoiceActivationPhase.transcribing ||
        voice?.phase == VoiceActivationPhase.review) {
      return AssistantAvatarMood.thinking;
    }
    // 开麦中与处理中是两种不同的「正在进行」：先把连接/授权阶段单独表达，
    // 不要都画成思考中。
    if (_continuousStarting ||
        voice?.phase == VoiceActivationPhase.starting ||
        voice?.phase == VoiceActivationPhase.enrolling) {
      return AssistantAvatarMood.connecting;
    }
    // 只有真的在听（且没有暂停/空闲超时）才是倾听态：开麦中/已暂停/
    // 采集失败时 `_continuousActive` 仍可能为真，不能拿它当 listening。
    final paused =
        _continuousSession.phase == ContinuousVoicePhase.paused ||
        voice?.continuousIdle == true;
    if (_waveformActive && !paused) return AssistantAvatarMood.listening;
    if (voice == null) return AssistantAvatarMood.disabled;
    return AssistantAvatarMood.idle;
  }

  /// 视图层状态模型：主阶段只取客户端可核实的信号，不改业务转移。
  ///
  /// 优先级与 `docs/design-decisions/assistant-persona.md` §3.2/§3.4 对齐：
  /// error > awaitingUser > 回看/准备语音/播报 > 发送 > 工具/正文 > 思考 >
  /// 识别/理解 > 连接/倾听 > 暂停 > 空闲/不可用。
  AssistantPresence get _avatarPresence {
    final voice = widget.voiceActivation;
    final paused =
        _continuousSession.phase == ContinuousVoicePhase.paused ||
        voice?.continuousIdle == true ||
        voice?.phase == VoiceActivationPhase.paused;
    final error =
        voice?.phase == VoiceActivationPhase.error ||
        _hint?.kind == HintKind.error ||
        _replyFailed;
    final awaiting =
        _pendingVoiceConfirmation != null ||
        _pendingVoiceAction != null ||
        _decisions.hasUnresolved ||
        _decisionSession.hasPending ||
        _editSession.hasPending ||
        _editSession.retryInstruction != null;
    final historyReview = _selectedTurn != null;
    final playing =
        _handsFreeStage == ReplyPlaybackStage.playing || _isReplyPlaying;
    final tts = _ttsIconState();
    // 思考旁白在播时正式回复未到：属于准备语音，不是正式播报。
    final narration = tts == AssistantTtsState.thinking;
    final preparing = tts == AssistantTtsState.preparing || narration;
    final streaming =
        _currentReply.loading &&
        _currentReply.text.trim().isNotEmpty &&
        !_currentReply.textComplete;
    final tooling =
        _currentReply.loading &&
        assistantRunningStep(_currentReply.steps) != null;
    final sending = _busy || _handsFreeStage == ReplyPlaybackStage.sending;
    final waiting =
        _handsFreeStage == ReplyPlaybackStage.waiting &&
        _currentReply.loading &&
        _currentReply.text.trim().isEmpty &&
        _currentReply.steps.isEmpty;
    final transcribing =
        voice?.phase == VoiceActivationPhase.transcribing ||
        (_continuousSession.isProcessing &&
            _continuousSession.pendingToken != null);
    final understanding =
        _decideBusy ||
        _editBusy ||
        voice?.phase == VoiceActivationPhase.review ||
        (_continuousSession.isProcessing &&
            _continuousSession.pendingToken == null);
    final connecting =
        _continuousStarting ||
        voice?.phase == VoiceActivationPhase.starting ||
        voice?.phase == VoiceActivationPhase.enrolling;
    final listening = _waveformActive && !paused;
    final fillBusy = _fillBusy;
    final stage = error
        ? AssistantPresenceStage.error
        : awaiting
        ? AssistantPresenceStage.awaitingUser
        : historyReview
        ? AssistantPresenceStage.paused
        : preparing
        ? AssistantPresenceStage.preparingSpeech
        : playing
        ? AssistantPresenceStage.speaking
        : streaming
        ? AssistantPresenceStage.replying
        : tooling
        ? AssistantPresenceStage.tooling
        : sending
        ? AssistantPresenceStage.sending
        : waiting
        ? AssistantPresenceStage.waiting
        : transcribing
        ? AssistantPresenceStage.transcribing
        : understanding
        ? AssistantPresenceStage.understanding
        : _currentReply.loading || fillBusy
        ? AssistantPresenceStage.thinking
        : connecting
        ? AssistantPresenceStage.connecting
        : listening
        ? AssistantPresenceStage.listening
        : paused && _continuousActive && !_handsFreeManaged
        ? AssistantPresenceStage.paused
        : voice == null
        ? AssistantPresenceStage.unavailable
        : AssistantPresenceStage.idle;
    final turnCompleted =
        (stage == AssistantPresenceStage.idle ||
            stage == AssistantPresenceStage.paused) &&
        !historyReview &&
        _currentReply.textComplete &&
        !_currentReply.loading &&
        _currentReply.text.trim().isNotEmpty &&
        !_isReplyPlaying &&
        !_replyFailed;
    final progress = _currentReply.progress;
    final muted =
        _mutedDuringReply ||
        (_handsFreeManaged && voice?.monitoringReply != true);
    return AssistantPresence(
      stage: stage,
      modifiers: AssistantPresenceModifiers(
        muted: muted,
        needsConfirmation: _pendingVoiceConfirmation != null,
        needsChoice: _pendingVoiceAction != null || _decisionSession.hasPending,
        historyReview: historyReview,
        textMode: !_voiceMode,
        reducedMotion: MediaQuery.disableAnimationsOf(context),
        dragging: _dragging,
        attachmentsLoading: _attachments.loading,
        oversizedAttachment: _hasOversizedAttachment,
        editPending:
            _editSession.hasPending || _editSession.retryInstruction != null,
        fillBusy: _fillBusy || _fillMode,
        retrying: progress == QuickCaptureReplyTask.retryStatus,
        blockedByMainWindow: progress == QuickCaptureReplyTask.pendingStatus,
        partialTts: _partialTts,
        turnCompleted: turnCompleted,
      ),
    );
  }

  Future<void> _showAgentInfo() async {
    final identity = _currentIdentity;
    await showModalBottomSheet<void>(
      context: context,
      sheetAnimationStyle: spbSheetAnimationStyle(context),

      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => AssistantAgentInfoSheet(
        identity: identity,
        loadAgent: widget.loadAgent,
      ),
    );
  }

  @override
  Widget _buildContent(BuildContext context) {
    final report = widget.onContentHeight;
    final scheme = Theme.of(context).colorScheme;
    final content = _withTouchTargets(
      SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: LayoutBuilder(
            builder: (context, outer) {
              // 桌面宽屏（主窗口）把阅读宽度放宽，允许通话主区与对话双栏；
              // 悬浮窗/窄窗仍收在 752 的单栏阅读宽度里。
              final desktopWide =
                  SpbTheme.isDesktopTheme(Theme.of(context)) &&
                  outer.maxWidth >= 1040;
              return ConstrainedBox(
                constraints: BoxConstraints(maxWidth: desktopWide ? 1120 : 752),
                child: LayoutBuilder(builder: _layout),
              );
            },
          ),
        ),
      ),
    );
    // 语音形态是单屏 hero（通话界面）：垫一层静态背景光晕给页面体积感；
    // 文字形态是阅读流，保持干净表面。贴合高度宿主（悬浮窗）高度无界，
    // 不包 `SpbHeroGlow`（它要求有界尺寸）。
    final body = report == null && _voiceMode
        ? SpbHeroGlow(child: content)
        : content;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: report == null
          ? body
          : SingleChildScrollView(
              child: _ContentHeightReporter(onHeight: report, child: content),
            ),
    );
  }

  Widget _layout(BuildContext context, BoxConstraints constraints) {
    final fit = !constraints.hasBoundedHeight;
    final height = constraints.maxHeight;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final compact = height < 320 * scale;
    final short = height < 320;
    final gutter = constraints.maxWidth < 400 ? SpbSpacing.md : SpbSpacing.lg;
    final feedback = _inputFeedback();
    // 语音模式：主区先一句状态，对话/步骤/历史收进「详情」（§11.46）。
    final details = _resolveVoiceDetailsVisible();
    final landscape = !fit && constraints.maxWidth > constraints.maxHeight;
    // 桌面宽屏的通话形态：左边主区 + 底部输入，右边完整对话流，不再把
    // 对话藏在「查看对话详情」后面。移动端/窄窗保持单栏。
    final dualPane =
        SpbTheme.isDesktopTheme(Theme.of(context)) &&
        !fit &&
        constraints.maxWidth >= 900 &&
        _voiceMode &&
        !compact;
    // 主区只有「安静首屏」（无回复/无等待/无提示）才在视口里垂直居中：
    // 390×844 上「查看对话详情」与底部控制条之间空出 309px 会像没排完。
    // 一旦开始等待或已有回复，改为顶对齐：头像/状态钉在上方，正文卡片
    // 向下长，不会因为内容变高把主区整块抽走。
    final stageQuiet =
        _displayedReplyText.trim().isEmpty &&
        !_currentReply.loading &&
        _currentReply.hint == null &&
        _currentReply.input.isEmpty &&
        _hint == null &&
        _pendingVoiceConfirmation == null;
    final centerStage =
        _voiceMode && !details && !compact && !landscape && stageQuiet;
    final voiceControls = _voiceControlBar(compact: compact);
    // 语音收起态：控制条 + 草稿行收进同一个底部 dock，避免两条同宽横条
    // 上下堆在拇指区；展开编辑或紧凑屏仍各自独立。
    final docked =
        !compact && _voiceMode && voiceControls != null && !_composerExpanded;
    final flow = !_voiceMode
        ? _conversation()
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _voiceStage(
                context,
                expanded: details,
                landscape: landscape,
                compact: compact,
              ),
              if (details) _conversation(voiceDetails: true),
              // 矮屏/大字号下底部固定区会被挤爆（小屏+键盘只剩几十像素）：
              // 控制条改成主区可滚动的一部分（§11.50）。
              if (compact && voiceControls != null) voiceControls,
            ],
          );
    final conversation = fit
        ? flow
        : NotificationListener<UserScrollNotification>(
            onNotification: (event) {
              // 手动滚动优先于首段正文的自动定位。
              if (event.depth == 0 && event.metrics.axis == Axis.vertical) {
                _readingEarlier = true;
              }
              return false;
            },
            // 居中靠 `minHeight` + `Center`：滚动区里高度无界，`Center` 必须
            // 有个有界的盒子可居中（`SliverFillRemaining` 等价，但这里
            // 还得保住 `hands-free-scroll` 这个 `SingleChildScrollView` 键）。
            child: LayoutBuilder(
              builder: (context, viewport) => SingleChildScrollView(
                controller: _scroll,
                key: const ValueKey('hands-free-scroll'),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.symmetric(vertical: SpbSpacing.sm),
                child: centerStage
                    ? ConstrainedBox(
                        // 减掉滚动区自己的上下内边距，否则永远多出 16px 可滚。
                        constraints: BoxConstraints(
                          minHeight: viewport.maxHeight - SpbSpacing.sm * 2,
                        ),
                        child: Center(child: flow),
                      )
                    : Padding(
                        padding: const EdgeInsets.only(top: SpbSpacing.sm),
                        child: flow,
                      ),
              ),
            ),
          );
    final player = _buildReplyPlayer();
    final lines = fit ? 8 : (height / (130 * scale)).floor().clamp(1, 5);
    final header = _header(compact: compact);
    final composer = _composer(lines, compact: compact, docked: docked);
    final attachments = _attachments.isEmpty
        ? null
        : KeyedSubtree(
            key: const ValueKey('hands-free-attachments'),
            child: CaptureAttachmentList(
              attachments: _attachments,
              busy: _busy,
            ),
          );
    final column = Column(
      mainAxisSize: fit ? MainAxisSize.min : MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        const Divider(height: 1),
        if (dualPane)
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  flex: 5,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(
                              vertical: SpbSpacing.md,
                            ),
                            child: _voiceStage(
                              context,
                              expanded: false,
                              landscape: false,
                              compact: false,
                              showPreview: false,
                              showDetailsToggle: false,
                              showIdleGuidance: false,
                            ),
                          ),
                        ),
                      ),
                      if (feedback != null)
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: short ? 54 : height * .25,
                          ),
                          child: SingleChildScrollView(
                            primary: false,
                            child: feedback,
                          ),
                        ),
                      if (attachments != null)
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: short ? 54 : height * .2,
                          ),
                          child: SingleChildScrollView(
                            primary: false,
                            child: attachments,
                          ),
                        ),
                      if (voiceControls != null)
                        docked
                            ? _voiceDock(
                                controls: voiceControls,
                                composer: composer,
                              )
                            : Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [voiceControls, composer],
                              )
                      else
                        composer,
                    ],
                  ),
                ),
                const VerticalDivider(width: 1),
                Expanded(
                  flex: 6,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: NotificationListener<UserScrollNotification>(
                          onNotification: (event) {
                            if (event.depth == 0 &&
                                event.metrics.axis == Axis.vertical) {
                              _readingEarlier = true;
                            }
                            return false;
                          },
                          child: SingleChildScrollView(
                            controller: _scroll,
                            key: const ValueKey('hands-free-scroll'),
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            padding: const EdgeInsets.symmetric(
                              vertical: SpbSpacing.sm,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.only(
                                top: SpbSpacing.sm,
                              ),
                              child: _conversation(voiceDetails: true),
                            ),
                          ),
                        ),
                      ),
                      if (player != null) player,
                    ],
                  ),
                ),
              ],
            ),
          )
        else ...[
          if (fit) conversation else Expanded(child: conversation),
          if (player != null) player,
          if (feedback != null)
            if (fit)
              feedback
            else
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: short ? 54 : height * .25,
                ),
                child: SingleChildScrollView(primary: false, child: feedback),
              ),
          // 附件属于「下一句」：跟随固定输入区，不随对话滚走（§6.125 §11.32）。
          if (attachments != null)
            if (fit)
              attachments
            else
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: short ? 54 : height * .2,
                ),
                child: SingleChildScrollView(
                  primary: false,
                  child: attachments,
                ),
              ),
          if (docked)
            _voiceDock(controls: voiceControls, composer: composer)
          else ...[
            if (!compact && voiceControls != null) voiceControls,
            composer,
          ],
        ],
      ],
    );
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: gutter,
        vertical: short ? 0 : SpbSpacing.sm,
      ),
      child: !fit && height < 210
          ? SingleChildScrollView(child: SizedBox(height: 270, child: column))
          : column,
    );
  }

  Widget _header({required bool compact}) {
    final voice = widget.voiceActivation;
    final scheme = Theme.of(context).colorScheme;
    final paused =
        _continuousSession.phase == ContinuousVoicePhase.paused ||
        voice?.continuousIdle == true;
    final error = voice?.phase == VoiceActivationPhase.error;
    final active = _continuousActive && !_handsFreeManaged;
    final canToggle =
        !_busy && !_fillBusy && !_continuousStarting && voice != null;
    final control = _captureControlState();
    final (status, detail) = _captureStatus(voice, paused: paused);
    return AssistantHeader(
      compact: compact,
      identity: _currentIdentity,
      avatarMood: _avatarMood,
      avatarPresence: _avatarPresence,
      avatarReaction: _avatarReaction,
      avatarLevel: widget.voiceActivation?.inputLevel,
      onAvatarTap: _showAgentInfo,
      avatarInHeader: !_voiceMode,
      showStatus: !_voiceMode,
      showCapture: !_voiceMode,
      deliveryMode: _deliveryMode,
      onDeliveryModeChanged: _switchDeliveryModeFromUi,
      onShowCommands: _showCommandHelp,
      onShowVoiceGuide: _showVoiceGuide,
      onShowAgentInfo: _showAgentInfo,
      status: status,
      statusDetail: detail,
      statusIcon: control.icon,
      statusColor: error
          ? scheme.error
          : control.icon == Icons.mic
          ? scheme.primary
          : scheme.onSurfaceVariant,
      action: control.action,
      onToggleCapture: !canToggle || !control.enabled ? null : _toggleCapture,
      onEndCapture: !_voiceMode && active && canToggle
          ? _stopContinuousMode
          : null,
      onExpand: widget.onExpand,
      onClose: _handleSystemBack,
    );
  }

  /// 播报策略关麦（§11.50）：状态写「已关麦」，不能再说「无法开麦」。
  bool get _mutedDuringReply =>
      _roundMonitoring &&
      widget.voiceActivation?.muteDuringPlayback == true &&
      widget.voiceActivation?.replySuspended == true;

  /// 采集开关的文案/图标/可用性：文字模式顶栏与语音模式底部控制条共用。
  ({String action, IconData icon, bool enabled}) _captureControlState() {
    final voice = widget.voiceActivation;
    final monitoring = voice?.monitoringReply == true;
    final paused =
        _continuousSession.phase == ContinuousVoicePhase.paused ||
        voice?.continuousIdle == true;
    final error = voice?.phase == VoiceActivationPhase.error;
    final playing = _handsFreeStage == ReplyPlaybackStage.playing;
    final protectedPlayback =
        playing &&
        _roundMonitoring &&
        voice?.muteDuringPlayback == true &&
        voice?.replySuspended == true &&
        !monitoring;
    final active = _continuousActive && !_handsFreeManaged;
    final action = _handsFreeManaged
        ? (monitoring || protectedPlayback
              ? (playing ? '停播并关麦' : '关麦')
              : (_mutedDuringReply ? '已关麦' : '无法开麦'))
        : active
        ? (paused ? '继续' : '暂停')
        : '开始听';
    final icon = _handsFreeManaged
        ? (monitoring ? Icons.mic : Icons.mic_off)
        : error
        ? Icons.error_outline
        : !active
        ? Icons.mic_none
        : paused
        ? Icons.mic_off
        : Icons.mic;
    final enabled = _handsFreeManaged
        ? (monitoring || protectedPlayback)
        : true;
    return (action: action, icon: icon, enabled: enabled);
  }

  void _toggleCapture() {
    SpbHaptics.selectionClick(context);
    if (_handsFreeManaged) {
      if (_handsFreeStage == ReplyPlaybackStage.playing) {
        _stopReplyPlaybackAndListen();
      } else {
        _capture.suppressListening();
        _pauseReplyLoop('已暂停监听');
      }
    } else if (_continuousActive) {
      unawaited(_toggleContinuousPause());
    } else {
      unawaited(_startContinuousMode());
    }
  }

  /// 语音收起态的底部 dock：采集控制条与草稿行共用一个圆角容器。
  Widget _voiceDock({required Widget controls, required Widget composer}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('hands-free-voice-dock'),
      padding: const EdgeInsets.all(SpbSpacing.xs),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: SpbRadius.cardAll,
        border: Border.all(color: SpbLine.hairline(scheme)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          controls,
          const SizedBox(height: SpbSpacing.xs),
          composer,
        ],
      ),
    );
  }

  /// 语音模式的底部拇指区控制条（§11.50）：暂停/继续/关麦 + 结束听写。
  ///
  /// 顶栏不再放采集主操作：窄屏上「停播并关麦」会截断，拇指也够不到；
  /// 文字模式仍在顶栏保留同一开关（不重复渲染）。
  Widget? _voiceControlBar({required bool compact, bool docked = false}) {
    final voice = widget.voiceActivation;
    if (!_voiceMode || voice == null) return null;
    final scheme = Theme.of(context).colorScheme;
    final control = _captureControlState();
    final canToggle = !_busy && !_fillBusy && !_continuousStarting;
    final active = _continuousActive && !_handsFreeManaged;
    final failing = voice.phase == VoiceActivationPhase.error;
    final row = Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: SpbSpacing.xs,
      runSpacing: SpbSpacing.xs,
      children: [
        if (active && canToggle)
          IconButton(
            key: const ValueKey('hands-free-end-capture'),
            tooltip: '结束听写',
            onPressed: () => _stopContinuousMode(),
            icon: const Icon(Icons.stop_circle_outlined),
          ),
        TextButton.icon(
          key: const ValueKey('overlay-continuous-voice'),
          onPressed: canToggle && control.enabled ? _toggleCapture : null,
          style: TextButton.styleFrom(
            backgroundColor: control.enabled
                ? (control.icon == Icons.mic
                      ? scheme.primaryContainer
                      : scheme.surfaceContainerHighest)
                : null,
            foregroundColor: control.icon == Icons.mic
                ? scheme.onPrimaryContainer
                : scheme.onSurfaceVariant,
            shape: const StadiumBorder(),
            padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.md),
          ),
          icon: Icon(
            control.icon,
            key: const ValueKey('hands-free-status-icon'),
            color: failing
                ? scheme.error
                : control.icon == Icons.mic
                ? scheme.onPrimaryContainer
                : scheme.onSurfaceVariant,
          ),
          label: Text(
            control.action,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        // 拇指区的显式退路：不用去右上角找图标，切到文字不丢草稿/播放。
        TextButton.icon(
          key: const ValueKey('hands-free-voice-to-text'),
          onPressed: _switchToTextFromVoice,
          style: TextButton.styleFrom(
            foregroundColor: scheme.onSurfaceVariant,
            shape: const StadiumBorder(),
            padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.sm),
          ),
          icon: const Icon(Icons.keyboard_outlined),
          label: const Text('键盘', maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ],
    );
    if (docked) {
      return Padding(
        key: const ValueKey('hands-free-voice-controls'),
        padding: EdgeInsets.zero,
        child: Center(child: row),
      );
    }
    return Padding(
      key: const ValueKey('hands-free-voice-controls'),
      padding: EdgeInsets.only(top: compact ? SpbSpacing.xs : SpbSpacing.sm),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.xs),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: const BorderRadius.all(
              Radius.circular(SpbRadius.pill),
            ),
            border: Border.all(color: SpbLine.hairline(scheme)),
          ),
          child: row,
        ),
      ),
    );
  }

  String _waitingLabel() =>
      _currentReply.progress ??
      (_currentReply.text.isEmpty
          ? '正在想…'
          : _currentReply.textComplete
          ? '等待语音…'
          : '仍在生成回复…');

  /// 空白首屏的听写引导条件（语音主区与文本对话流共用）。
  bool get _idleGuidanceReady =>
      _selectedTurn == null &&
      _controller.text.isEmpty &&
      _currentReply.input.isEmpty &&
      _displayedReplyText.isEmpty &&
      !_currentReply.loading &&
      _currentReply.hint == null &&
      _hint == null &&
      !_busy &&
      _continuousSession.canListen &&
      widget.voiceActivation?.phase == VoiceActivationPhase.listening;

  /// 语音模式的主区（§11.46）：大头像 + 一句主状态 + 当前一步 + 控件。
  ///
  /// [expanded] 为真时详情已经展开：这里收成一行，不重复详情里已有的
  /// 步骤摘要与回复预览。常驻小字（口令/门控说明）不进这里：口令改按需
  /// 弹层（`_showCommandHelp`），错误与确认仍由输入反馈区固定在埘上。
  Widget _voiceStage(
    BuildContext context, {
    required bool expanded,
    required bool landscape,
    required bool compact,
    bool showPreview = true,
    bool showDetailsToggle = true,
    bool showIdleGuidance = true,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = _voiceStageStatus();
    final voice = widget.voiceActivation;
    final failing =
        _hint?.kind == HintKind.error ||
        voice?.phase == VoiceActivationPhase.error;
    final steps = _selectedTurn == null
        ? _currentReply.steps
        : const <ReplyStep>[];
    final active =
        steps.isNotEmpty &&
        _currentReply.loading &&
        !_currentReply.textComplete;
    String? stepLine;
    String? summary;
    if (!expanded) {
      final running = assistantRunningStep(steps);
      // 主状态已经说了「正在思考/正在执行」：这里只在有具体步骤或服务端
      // 进度时补一行，避免两行同义（§11.50）。
      if (active && running != null) {
        stepLine = assistantActivityLabel(steps: steps, label: _waitingLabel());
      } else if (_currentReply.loading &&
          _selectedTurn == null &&
          (_currentReply.progress ?? '').trim().isNotEmpty) {
        stepLine = _currentReply.progress!.trim();
      } else if (showIdleGuidance && _idleGuidanceReady) {
        // 空白首屏的听写引导：语音模式下主区就是首屏，不能没。
        stepLine = '说完停一下，先核对草稿';
      }
      if (steps.isNotEmpty) {
        summary = assistantActivitySummary(
          steps: steps,
          elapsed: _currentReply.elapsed,
        );
      }
    }
    // 本轮已收尾但无正文/无音频（停止等待、超时、未播报）的提示：
    // 详情收起时也不能丢（§11.46）。它和「正在做」的进度行分开渲染，
    // 免得收尾后看起来还在转圈。
    final stageHint = _selectedTurn == null && _currentReply.hint != null
        ? _currentReply.hint!.trim()
        : '';
    final reply = _displayedReplyText.trim();
    final identity = _selectedTurn == null
        ? _currentIdentity
        : _identityOf(_selectedTurn!);
    final tts = _ttsIconState();
    // 语音模式大头像只做状态展示：配置入口收进「更多 → 助手信息」，
    // 通话中点到页面中心不再弹配置（§11.50）。
    //
    // 尺寸四档：详情展开 80（让位给正文）、紧凑/横屏 96（矮屏与大字号
    // 下收一档）、有正文预览 144（把高度让给要读的字）、其余（空白首屏/
    // 纯听） 180——那是通话形态的主体，不是意外。144 的盒子里气泡本体
    // 只占约 100dp，180 才有「主区」的视觉重量。
    final avatarSize = expanded
        ? 80.0
        : (compact || landscape)
        ? 96.0
        : (reply.isNotEmpty ? 144.0 : 180.0);
    final avatarPresence = _avatarPresence;
    final avatar = AssistantAvatar(
      key: const ValueKey('hands-free-agent-avatar'),
      initial: _currentIdentity.initial,
      mood: _avatarMood,
      presence: avatarPresence,
      agentInitial: _currentIdentity.initial,
      reaction: _avatarReaction,
      activity: _avatarActivityFor(avatarPresence.stage),
      level: avatarPresence.stage == AssistantPresenceStage.speaking
          ? _playbackActivity
          : voice?.inputLevel,
      size: avatarSize,
      semanticLabel: '当前助手：${_currentIdentity.label}',
    );
    // 非展开态的头像后面垫一圈柔光（静态绘制、不占布局）：通话主区要有一个
    // 视觉锚点，否则大尺寸头像浮在平底色上像「没排完」。展开态头像只是
    // 状态行前的小图标，不需要垫。监听时柔光随真实输入电平呼吸（数据驱动，
    // 不是循环动画）。
    final mood = _avatarMood;
    final haloAvatar = _AssistantAvatarHalo(
      size: avatarSize,
      color: failing
          ? scheme.error
          : mood == AssistantAvatarMood.disabled
          ? scheme.outline
          : scheme.primary,
      level: mood == AssistantAvatarMood.listening ? voice?.inputLevel : null,
      child: avatar,
    );
    final statusText = Semantics(
      container: true,
      liveRegion: true,
      excludeSemantics: true,
      label: status,
      // 主状态变化时做一次短促淡入 + 上移（单子树，不复制 widget，键仍是
      // 同一个）；减少动效时时长归零。
      child: TweenAnimationBuilder<double>(
        key: ValueKey(status),
        tween: Tween(begin: 0, end: 1),
        duration: SpbMotion.duration(context, SpbDuration.normal),
        curve: SpbCurves.standard,
        builder: (context, t, child) => Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, 6 * (1 - t)),
            child: child,
          ),
        ),
        child: Text(
          status,
          key: const ValueKey('hands-free-status'),
          textAlign: expanded || landscape ? TextAlign.start : TextAlign.center,
          maxLines: expanded ? 1 : 2,
          overflow: TextOverflow.ellipsis,
          style:
              (expanded
                      ? theme.textTheme.titleMedium
                      : landscape
                      ? theme.textTheme.titleLarge
                      : theme.textTheme.headlineSmall)
                  ?.copyWith(
                    color: failing ? scheme.error : scheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
        ),
      ),
    );
    final controls = <Widget>[
      // 回看历史时本轮仍在等待：停止入口不能因为回看而消失。
      if (_currentReply.loading)
        IconButton(
          key: const ValueKey('hands-free-stop-waiting'),
          tooltip: '停止等待（不撤回消息）',
          onPressed: _stopWaitingFromUi,
          icon: const Icon(Icons.stop_circle_outlined),
        ),
      if (_currentReply.autoPlay &&
          !_hasPlayer &&
          _selectedTurn == null &&
          !expanded)
        IconButton(
          key: const ValueKey('hands-free-skip-tts-once'),
          tooltip: '本次不播报',
          onPressed: _revokeAutoplayThisRound,
          icon: const Icon(Icons.voice_over_off_outlined),
        ),
      if (tts != AssistantTtsState.hidden)
        AssistantTtsButton(
          state: tts,
          onReplay: _canReplayReply ? _replayVoiceReply : null,
        ),
    ];
    final toggle = TextButton.icon(
      key: const ValueKey('hands-free-details-toggle'),
      onPressed: () {
        SpbHaptics.selectionClick(context);
        setState(() {
          _voiceDetailsChoice = !expanded;
          _detailsSticky = false;
        });
      },
      style: TextButton.styleFrom(
        backgroundColor: scheme.surfaceContainerLow,
        foregroundColor: scheme.onSurfaceVariant,
        // 细线守卫豁免：按钮轮廓是可点控件边界（SC 1.4.11）。
        shape: StadiumBorder(side: BorderSide(color: scheme.outlineVariant)),
        padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.md),
      ),
      icon: AnimatedSwitcher(
        duration: SpbMotion.duration(context, SpbDuration.fast),
        switchInCurve: SpbCurves.standard,
        transitionBuilder: (child, animation) => RotationTransition(
          turns: Tween(begin: 0.5, end: 1.0).animate(animation),
          child: FadeTransition(opacity: animation, child: child),
        ),
        child: Icon(
          expanded ? Icons.expand_less : Icons.expand_more,
          key: ValueKey(expanded),
        ),
      ),
      label: Text(expanded ? '收起详情' : '查看对话详情'),
    );
    // 折叠态与展开态是两套布局（居中大头像 vs 行内小头像）：切换时用
    // AnimatedSize 把高度变化变成一次 220ms 过渡，而不是瞬间换掉整块——
    // 原先点「查看对话详情」只是硬切，用户感觉点了没反应。
    Widget stageTransition(Widget child) {
      final duration = SpbMotion.duration(context, SpbDuration.normal);
      if (duration == Duration.zero) return child;
      return AnimatedSize(
        duration: duration,
        curve: SpbCurves.standard,
        alignment: Alignment.topCenter,
        child: child,
      );
    }

    if (expanded) {
      final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
      return stageTransition(
        Padding(
          padding: const EdgeInsets.only(bottom: SpbSpacing.xs),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final details = Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  statusText,
                  if (controls.isNotEmpty)
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: controls,
                    ),
                ],
              );
              // 窄屏或大字号时右侧「查看详情」会挤掉状态列，导致重播/停止
              // 按钮被压到 48dp 以下；改为把切换按钮放到状态列下方。
              final stackToggle =
                  constraints.maxWidth < 360 || textScale >= 1.5;
              if (stackToggle) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    avatar,
                    const SizedBox(width: SpbSpacing.sm),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          details,
                          const SizedBox(height: SpbSpacing.xs),
                          Align(alignment: Alignment.centerLeft, child: toggle),
                        ],
                      ),
                    ),
                  ],
                );
              }
              return Row(
                children: [
                  avatar,
                  const SizedBox(width: SpbSpacing.sm),
                  Expanded(child: details),
                  const SizedBox(width: SpbSpacing.xs),
                  toggle,
                ],
              );
            },
          ),
        ),
      );
    }
    final aligned = landscape ? TextAlign.start : TextAlign.center;
    final interruptHint = !expanded && _isReplyPlaying && _selectedTurn == null;
    final detailsColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: landscape
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.stretch,
      children: [
        statusText,
        // 状态行是「出现/消失」而不是「换内容」：用 SpbCollapsible 让高度与
        // 透明度一起过渡，不再硬切（文本为空时占位空串，收起动画结束后卸载）。
        SpbCollapsible(
          expanded: interruptHint,
          child: Padding(
            padding: const EdgeInsets.only(top: SpbSpacing.xs),
            child: Text(
              '说「停」可打断，或点跳过',
              key: const ValueKey('hands-free-interrupt-hint'),
              textAlign: aligned,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        SpbCollapsible(
          expanded: stepLine != null,
          child: Padding(
            padding: const EdgeInsets.only(top: SpbSpacing.sm),
            child: Align(
              alignment: landscape ? Alignment.centerLeft : Alignment.center,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: SpbSpacing.md,
                  vertical: SpbSpacing.xs,
                ),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: const BorderRadius.all(
                    Radius.circular(SpbRadius.pill),
                  ),
                  border: Border.all(color: SpbLine.hairline(scheme)),
                ),
                child: Text(
                  stepLine ?? '',
                  key: const ValueKey('hands-free-thinking'),
                  textAlign: aligned,
                  // 同上：短阶段文字必须单行，其余说明允许两行。
                  maxLines:
                      stepLine == QuickCaptureReplyTask.thinkingStatus ||
                          stepLine == QuickCaptureReplyTask.executingStatus
                      ? 1
                      : 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
        ),
        SpbCollapsible(
          expanded: summary != null,
          child: Padding(
            padding: const EdgeInsets.only(top: SpbSpacing.xs),
            child: Text(
              summary ?? '',
              key: const ValueKey('hands-free-stage-summary'),
              textAlign: aligned,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SpbType.numeric(
                theme.textTheme,
                base: theme.textTheme.bodySmall,
              )?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ),
        SpbCollapsible(
          expanded: stageHint.isNotEmpty,
          child: Padding(
            padding: const EdgeInsets.only(top: SpbSpacing.sm),
            child: Text(
              stageHint,
              key: const ValueKey('hands-free-stage-hint'),
              textAlign: aligned,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        if (controls.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: SpbSpacing.sm),
            child: Wrap(
              alignment: landscape ? WrapAlignment.start : WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: controls,
            ),
          ),
      ],
    );
    final stage = landscape
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              haloAvatar,
              const SizedBox(width: SpbSpacing.md),
              Expanded(child: detailsColumn),
            ],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: SpbSpacing.sm),
              Center(child: haloAvatar),
              const SizedBox(height: SpbSpacing.sm),
              detailsColumn,
            ],
          );
    return stageTransition(
      Padding(
        padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            stage,
            // 通话页预览只留回复：用户那句在详情里，不重复占首屏（§11.50）。
            // 用卡片托住正文，否则正文直接浮在页面底色上，和状态文字同层。
            if (showPreview && reply.isNotEmpty) ...[
              DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: SpbRadius.cardAll,
                  border: Border.all(color: SpbLine.hairline(scheme)),
                  boxShadow: SpbElevation.low(scheme),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: SpbSpacing.md,
                  ),
                  child: AssistantExchange(
                    bodyKey: _replyAnchorKey,
                    utterance: '',
                    reply: reply,
                    identity: identity,
                    preview: true,
                  ),
                ),
              ),
              const SizedBox(height: SpbSpacing.sm),
            ],
            if (showDetailsToggle) Center(child: toggle),
          ],
        ),
      ),
    );
  }

  (String, String?) _captureStatus(
    VoiceActivationController? voice, {
    required bool paused,
    bool stage = false,
  }) {
    // 等待用户确认/选择的页面动作优先于采集与回复状态：语音与文字两种
    // 形态都要在状态行说清楚现在卡在用户这里。
    if (_pendingVoiceConfirmation != null) return ('需要你确认', null);
    if (_pendingVoiceAction != null) return ('需要选择', null);
    if (_handsFreeManaged) {
      if (voice?.monitoringReply != true) {
        if (_mutedDuringReply) {
          return _handsFreeStage == ReplyPlaybackStage.playing
              ? ('播报中 · 已关麦', '播报时已关麦，请用按钮跳过或停止')
              : ('等待回复 · 已关麦', '等待回复，麦克风已关闭');
        }
        return ('麦克风未开启', null);
      }
      return switch (_handsFreeStage) {
        ReplyPlaybackStage.playing => (
          stage ? '正在回答' : '只听口令：“跳过”“停止”或“不播了”',
          null,
        ),
        ReplyPlaybackStage.waiting => (
          _handsFreeNotice ??
              (stage
                  ? (_currentReply.loading
                        ? (assistantRunningStep(_currentReply.steps) == null
                              ? '正在思考'
                              : '正在执行')
                        : '等待回复')
                  : '只听口令：“算了”或“不播了”'),
          null,
        ),
        _ => ('发送中', stage ? null : '麦克风已开启，暂不接收下一句'),
      };
    }
    if (_handsFreeNotice case final notice?) return (notice, null);
    if (voice?.phase == VoiceActivationPhase.error) {
      return (
        voice?.canRetry == true ? '转写失败' : voice?.error ?? '麦克风未开启',
        null,
      );
    }
    if (!_continuousActive) return ('麦克风未开启', null);
    if (paused) return ('已暂停', '已暂停，草稿已保留，点击继续可恢复听写');
    if (_continuousStarting || voice?.phase == VoiceActivationPhase.starting) {
      return ('开麦中', '正在打开麦克风');
    }
    if (_continuousSession.isProcessing ||
        _decideBusy ||
        _editBusy ||
        voice?.phase == VoiceActivationPhase.transcribing ||
        voice?.phase == VoiceActivationPhase.review) {
      return ('处理中', '正在处理上一句，暂不接收下一句');
    }
    if (voice?.phase == VoiceActivationPhase.recording) {
      return ('正在听', '正在听，说完停一下');
    }
    if (voice?.phase != VoiceActivationPhase.listening ||
        voice?.continuousMode != true) {
      return ('麦克风未开启', null);
    }
    if (_decisions.hasUnresolved) return ('请重说', _reentryNotice);
    return ('请说', '正在听，可以直接说话');
  }

  Widget _composer(int lines, {required bool compact, bool docked = false}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // 桌面端有物理键盘：进入助手页就聚焦输入框（可直接打字 + Enter 提交）。
    // 移动端自动开麦时不抢焦点，否则软键盘会盖住语音界面（§6.125 §11.32）。
    final desktop = SpbTheme.isDesktopTheme(theme);
    // 文字模式默认就是完整输入区；语音模式保持可折叠的语音埘（§11.46）。
    final expanded = _voiceMode ? _composerExpanded : true;
    final collapsible = _voiceMode;
    final canAttach =
        !_fillMode && !_attachments.loading && !_busy && !_fillBusy;
    final canSubmit = _canSubmit && !_hasOversizedAttachment;
    final waveform = AssistantWaveform(
      key: const ValueKey('hands-free-waveform'),
      level: widget.voiceActivation?.inputLevel,
      active: _waveformActive,
      color: scheme.primary,
    );
    final attach = IconButton(
      key: const ValueKey('overlay-attach'),
      tooltip: widget.dragDrop.isSupported ? '添加文件（也可直接拖入）' : '添加文件',
      onPressed: canAttach ? _pickFiles : null,
      icon: const Icon(Icons.attach_file),
    );
    final submit = FilledButton(
      key: const ValueKey('overlay-submit'),
      onPressed: canSubmit ? _handleSubmit : null,
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        visualDensity: VisualDensity.standard,
        padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.md),
      ),
      child: Text(_busy ? '发送中' : '发送'),
    );
    final field = Focus(
      onKeyEvent: _onKey,
      child: TextField(
        key: const ValueKey('overlay-input'),
        controller: _controller,
        focusNode: _focusNode,
        autofocus: widget.autofocus && (!widget.autoStartVoice || desktop),
        enabled: !_busy && !_fillBusy,
        minLines: 1,
        maxLines: expanded ? lines : 1,
        keyboardType: TextInputType.multiline,
        textInputAction: expanded
            ? TextInputAction.newline
            : TextInputAction.done,
        onTap: expanded ? null : _expandComposer,
        onChanged: expanded ? null : (_) => _expandComposer(),
        style: theme.textTheme.bodyLarge?.copyWith(height: 1.5),
        decoration: expanded
            ? InputDecoration(
                hintText: widget.dragDrop.isSupported
                    ? '输入消息…（可拖入文件）'
                    : '输入消息…',
                hintMaxLines: 1,
                isDense: true,
                filled: true,
                fillColor: scheme.surface,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: SpbSpacing.md,
                  vertical: SpbSpacing.sm,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: SpbRadius.inputAll,
                  // 细线守卫豁免：输入框轮廓是控件边界（SC 1.4.11）。
                  borderSide: BorderSide(color: scheme.outlineVariant),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: SpbRadius.inputAll,
                  borderSide: BorderSide(color: scheme.primary, width: 2),
                ),
              )
            : InputDecoration(
                hintText: _hasDraft ? null : '轻点输入',
                hintMaxLines: 1,
                isDense: true,
                filled: false,
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: SpbSpacing.sm,
                  vertical: SpbSpacing.sm,
                ),
              ),
      ),
    );
    final composer = AnimatedContainer(
      key: ValueKey(
        expanded ? 'hands-free-composer-expanded' : 'hands-free-composer',
      ),
      duration: SpbMotion.duration(context, SpbDuration.fast),
      curve: SpbCurves.standard,
      decoration: docked
          ? const BoxDecoration()
          : BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: SpbRadius.cardAll,
              border: Border.all(
                color: expanded
                    ? scheme.primary.withValues(alpha: 0.32)
                    : SpbLine.hairline(scheme),
              ),
              boxShadow: expanded
                  ? [
                      BoxShadow(
                        color: scheme.shadow.withValues(alpha: .12),
                        blurRadius: 16,
                        offset: const Offset(0, -4),
                      ),
                    ]
                  : null,
            ),
      // 内边距放在子树上而不是 `AnimatedContainer.padding`：`AnimatedContainer`
      // 只负责底色/描边/阴影的过渡；折叠/展开的**高度**过渡交给下面的
      // `SpbCollapsible`（原先用 `Visibility` 是硬切，点了像没反应）。
      child: Padding(
        padding: EdgeInsets.all(expanded ? SpbSpacing.sm : 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (collapsible)
              SpbCollapsible(
                expanded: expanded,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '编辑草稿',
                        key: const ValueKey('hands-free-composer-title'),
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    TextButton.icon(
                      key: const ValueKey('hands-free-composer-collapse'),
                      onPressed: _collapseComposer,
                      icon: const Icon(Icons.expand_more),
                      label: const Text('收起'),
                    ),
                  ],
                ),
              ),
            Row(
              key: const ValueKey('hands-free-composer-row'),
              crossAxisAlignment: expanded
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.center,
              children: [
                AnimatedContainer(
                  duration: SpbMotion.duration(context, SpbDuration.fast),
                  curve: SpbCurves.standard,
                  padding: const EdgeInsets.symmetric(
                    horizontal: SpbSpacing.xs,
                  ),
                  decoration: BoxDecoration(
                    color: _waveformActive
                        ? scheme.primaryContainer
                        : scheme.surfaceContainerHighest,
                    borderRadius: SpbRadius.cardAll,
                  ),
                  child: waveform,
                ),
                const SizedBox(width: SpbSpacing.sm),
                Expanded(child: field),
                const SizedBox(width: SpbSpacing.xs),
                expanded ? const SizedBox.shrink() : attach,
                expanded ? const SizedBox.shrink() : submit,
              ],
            ),
            SpbCollapsible(
              expanded: expanded,
              child: Padding(
                padding: const EdgeInsets.only(top: SpbSpacing.sm),
                child: Row(
                  children: [
                    attach,
                    if (!collapsible) ...[
                      const SizedBox(width: SpbSpacing.xs),
                      IconButton.filledTonal(
                        key: const ValueKey('hands-free-composer-voice-mode'),
                        style: IconButton.styleFrom(
                          minimumSize: const Size(48, 48),
                          visualDensity: VisualDensity.standard,
                        ),
                        tooltip: '切到语音模式',
                        onPressed: _switchToVoiceFromText,
                        icon: const Icon(Icons.graphic_eq),
                      ),
                    ],
                    const Spacer(),
                    submit,
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return Padding(
      key: _draftAnchorKey,
      padding: EdgeInsets.only(top: compact ? SpbSpacing.xs : SpbSpacing.sm),
      child: composer,
    );
  }

  /// 输入问题只解释一次，动作与当前草稿相邻。回复错误归对应回复处理。
  Widget? _inputFeedback() {
    final voice = widget.voiceActivation;
    final pending = _continuousSession.pendingToken;
    final waiting =
        pending != null &&
        !_handsFreeManaged &&
        voice?.phase == VoiceActivationPhase.transcribing;
    final hint = _hint;
    final gate = _submitBlockedReason();
    final retry = voice?.canRetry == true;
    final heard = _continuousActive
        ? (voice?.transcript ?? _continuousSession.staged?.text ?? '').trim()
        : '';
    // 语音模式不铺纯进度类门控说明（正在录音、上一句还在处理…）；需要
    // 用户动手的那几条（附件超限、待处理的改写、没听清）仍保留（§11.46）。
    final gateNeedsAction =
        !_voiceMode ||
        _hasOversizedAttachment ||
        _editSession.retryInstruction != null ||
        _editSession.hasPending ||
        _decisions.hasUnresolved;
    final edit =
        _editSession.lastChanges.isNotEmpty ||
        _editSession.retryInstruction != null;
    final showHint =
        hint != null &&
        (gate == null ||
            hint.kind != HintKind.info ||
            _decisions.hasUnresolved);
    final children = <Widget>[
      if (_dragging)
        Row(
          children: [
            Icon(
              Icons.file_download_outlined,
              size: SpbIconSize.list,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: SpbSpacing.xs),
            Expanded(
              child: Text(
                '松开即可添加文件',
                key: const ValueKey('hands-free-dragging'),
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(color: Theme.of(context).colorScheme.primary),
              ),
            ),
          ],
        ),
      if (_localVoiceParseNotice case final notice?)
        Semantics(
          liveRegion: true,
          child: Text(
            notice,
            key: const ValueKey('hands-free-local-voice-parse'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: Theme.of(context).colorScheme.primary),
          ),
        ),
      if (waiting)
        _TranscriptionWait(
          key: ObjectKey(pending),
          onCancel: () => _discardTranscription(pending),
        )
      else if (showHint && hint.text != voice?.error) ...[
        _HandsFreeNotice(hint: hint),
        if (hint.kind == HintKind.error && hint.text.characters.length > 40)
          TextButton(
            key: const ValueKey('hands-free-feedback-detail'),
            onPressed: () => _showHintDetail(hint.text),
            child: const Text('查看完整提示'),
          ),
      ] else if (gateNeedsAction &&
          gate != null &&
          voice?.phase != VoiceActivationPhase.starting &&
          voice?.phase != VoiceActivationPhase.recording)
        Semantics(
          liveRegion: true,
          child: Text(gate, key: const ValueKey('hands-free-submit-gate')),
        )
      else if (heard.isNotEmpty &&
          !_controller.text.trimRight().endsWith(heard))
        Container(
          key: const ValueKey('hands-free-heard'),
          padding: SpbSpacing.bubblePadding,
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: SpbRadius.bubbleAll,
          ),
          child: Row(
            children: [
              Icon(
                Icons.hearing,
                size: SpbIconSize.compact,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: SpbSpacing.xs),
              Expanded(
                child: Text(
                  '刚听到：$heard',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      if (retry)
        Wrap(
          children: [
            TextButton.icon(
              key: const ValueKey('hands-free-transcription-retry'),
              onPressed: _busy || _fillBusy ? null : _retryTranscriptionFromUi,
              icon: const Icon(Icons.refresh),
              label: const Text('重试转写'),
            ),
            TextButton.icon(
              key: const ValueKey('hands-free-rerecord-utterance'),
              onPressed: _busy || _fillBusy
                  ? null
                  : () => _discardTranscription(
                      pending,
                      reaction: AssistantAvatarReactionType.rerecord,
                    ),
              icon: const Icon(Icons.keyboard_voice_outlined),
              label: const Text('重说这一句'),
            ),
          ],
        ),
      if (_decisions.hasUnresolved)
        TextButton(
          key: const ValueKey('hands-free-skip-utterance'),
          onPressed: _busy || _fillBusy ? null : _skipUnresolvedUtterance,
          child: const Text('跳过这句，继续听'),
        ),
      if (edit) _buildEditPanel(summarize: true),
    ];
    if (children.isEmpty) return null;
    return Column(
      key: const ValueKey('hands-free-input-feedback'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Future<void> _showTurn(HandsFreeTurn? turn) async {
    await _selectTurnFromHistory(turn);
    if (!mounted || _selectedTurn != turn) return;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (turn == null) _revealReplyText();
  }

  Widget _conversation({bool voiceDetails = false}) {
    final selected = _selectedTurn;
    final earlier = _groupTurns
        .where((turn) => turn.turnId != _currentReply.turnId)
        .toList();
    final identity = selected == null
        ? _currentIdentity
        : _identityOf(selected);
    final canSelect = !_selectingReply && !_busy && !_fillBusy;
    if (_idleGuidanceReady && earlier.isEmpty) {
      return EmptyState(
        message: _voiceMode ? '说完停一下，先核对草稿' : '输入消息开始对话，或点顶栏麦克风听写',
        icon: _voiceMode ? Icons.graphic_eq : Icons.chat_bubble_outline,
        action: Wrap(
          alignment: WrapAlignment.center,
          spacing: SpbSpacing.xs,
          runSpacing: SpbSpacing.xs,
          children: [
            TextButton.icon(
              key: const ValueKey('hands-free-empty-voice-guide'),
              onPressed: _showVoiceGuide,
              icon: const Icon(Icons.help_outline),
              label: const Text('语音模式怎么用'),
            ),
            TextButton.icon(
              key: const ValueKey('hands-free-empty-command-help'),
              onPressed: _showCommandHelp,
              icon: const Icon(Icons.settings_voice_outlined),
              label: const Text('可用口令'),
            ),
          ],
        ),
      );
    }
    final tts = _ttsIconState();
    final status = selected == null ? _currentReply.hint : _historyPlaybackHint;
    final waitingLabel = _waitingLabel();
    final hasSteps = selected == null && _currentReply.steps.isNotEmpty;
    final activeSteps =
        hasSteps && _currentReply.loading && !_currentReply.textComplete;
    final silent =
        _displayedReplyAudio.isNotEmpty &&
        !_currentReply.autoPlay &&
        !_currentReply.manualPlay;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (selected != null) ...[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text('正在回看'),
              TextButton(
                key: const ValueKey('hands-free-return-latest'),
                onPressed: canSelect ? () => _showTurn(null) : null,
                child: const Text('回到最新'),
              ),
            ],
          ),
          if (_currentReply.loading)
            AssistantThinking(
              label: '最新一轮 · $waitingLabel',
              onStop: voiceDetails ? null : _stopWaitingFromUi,
            )
          else if (_currentReply.hint case final latestHint?)
            Text(
              '最新一轮 · $latestHint',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          const Divider(),
        ] else if (earlier.isNotEmpty) ...[
          Center(
            child: TextButton.icon(
              key: const ValueKey('hands-free-reply-history'),
              onPressed: () =>
                  setState(() => _historyExpanded = !_historyExpanded),
              icon: Icon(
                _historyExpanded ? Icons.expand_less : Icons.expand_more,
              ),
              label: Text('更早的对话（${earlier.length}）'),
            ),
          ),
          SpbCollapsible(
            expanded: _historyExpanded,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (index, turn) in earlier.indexed) ...[
                  AssistantExchange(
                    selectKey: ValueKey('hands-free-reply-history-$index'),
                    utterance: turn.input,
                    reply: turn.reply,
                    identity: _identityOf(turn),
                    showIdentity: !_identityOf(turn)
                        .sameAssistantAs(_currentIdentity),
                    preview: true,
                    onSelect: canSelect ? () => _showTurn(turn) : null,
                  ),
                  const Divider(),
                ],
              ],
            ),
          ),
        ],
        AssistantExchange(
          bodyKey: _replyAnchorKey,
          activity: hasSteps
              ? AssistantActivity(
                  steps: _currentReply.steps,
                  elapsed: () => _currentReply.elapsed,
                  active: activeSteps,
                  label: waitingLabel,
                )
              : null,
          utterance: selected?.input ?? _currentReply.input,
          reply: _displayedReplyText,
          identity: identity,
          showIdentity: !identity.sameAssistantAs(_currentIdentity),
          streaming:
              selected == null &&
              _currentReply.loading &&
              !_currentReply.textComplete,
        ),
        if (selected == null && _currentReply.loading)
          AssistantThinking(
            label: waitingLabel,
            showLabel: !activeSteps,
            onStop: voiceDetails ? null : _stopWaitingFromUi,
            onMute: !voiceDetails && _currentReply.autoPlay && !_hasPlayer
                ? _revokeAutoplayThisRound
                : null,
          ),
        if (status != null ||
            (!voiceDetails && tts != AssistantTtsState.hidden) ||
            _displayedReplyText.trim().isNotEmpty)
          Row(
            key: const ValueKey('hands-free-voice-reply'),
            children: [
              Expanded(
                child: status == null
                    ? const SizedBox.shrink()
                    : Text(
                        status,
                        key: ValueKey(
                          silent
                              ? 'hands-free-reply-audio-available'
                              : 'hands-free-voice-reply-status',
                        ),
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
              ),
              // 语音模式的播报按钮在主区（阶段控件），不重复一个。
              if (!voiceDetails)
                AssistantTtsButton(
                  state: tts,
                  onReplay: _canReplayReply ? _replayVoiceReply : null,
                ),
              // 消息级操作常驻：不依赖 hover，长按/悬停/键盘都能找到复制入口。
              if (_displayedReplyText.trim().isNotEmpty)
                CopyIconButton(
                  key: const ValueKey('hands-free-copy-reply'),
                  text: _displayedReplyText,
                  tooltip: '复制回复',
                  style: IconButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    visualDensity: VisualDensity.standard,
                  ),
                ),
            ],
          ),
        if (_displayedReplyText.isNotEmpty)
          Semantics(
            key: const ValueKey('hands-free-reply-announce'),
            container: true,
            liveRegion: true,
            label: '回复已到达，正文可点选阅读',
            child: const SizedBox.shrink(),
          ),
      ],
    );
  }

  bool get _canReplayReply =>
      _pageActive &&
      !_busy &&
      !_fillBusy &&
      !_selectingReply &&
      !_currentReply.loading &&
      _displayedReplyAudio.isNotEmpty;

  AssistantTtsState _ttsIconState() {
    if (_isReplyPlaying &&
        _currentReply.audio.isEmpty &&
        _currentReply.playbackAudio.isNotEmpty &&
        _selectedTurn == null) {
      return AssistantTtsState.thinking;
    }
    if (_displayedReplyAudio.isNotEmpty) {
      if (_isReplyPlaying) return AssistantTtsState.playing;
      return _currentReply.autoPlay || _currentReply.manualPlay
          ? AssistantTtsState.ready
          : AssistantTtsState.muted;
    }
    if (_selectedTurn != null) return AssistantTtsState.unavailable;
    if (_currentReply.loading) {
      return _currentReply.autoPlay && _currentReply.textComplete
          ? AssistantTtsState.preparing
          : AssistantTtsState.hidden;
    }
    return switch (_currentReply.ttsStatus) {
      null ||
      QuickCaptureTtsStatus.completed ||
      QuickCaptureTtsStatus.partial => AssistantTtsState.hidden,
      _ => AssistantTtsState.unavailable,
    };
  }

  List<AgentFileItem> get _playerAudio => _selectedTurn == null
      ? _currentReply.playbackAudio
      : _displayedReplyAudio;
  bool get _hasPlayer =>
      (_currentReply.autoPlay || _currentReply.manualPlay) &&
      _pageActive &&
      (widget.submissionAccountId?.call() ?? '') == _currentReply.accountId &&
      _playerAudio.isNotEmpty &&
      widget.loadVoiceReplyMedia != null &&
      widget.createVoiceReplyPlayer != null;

  /// 播放条固定在对话与输入之间。滚动及键盘高度变化不会改变播放实例。
  Widget? _buildReplyPlayer() {
    if (!_hasPlayer) return null;
    final audio = _playerAudio;
    final activityEpoch = _pageActivityEpoch;
    final account = widget.submissionAccountId?.call() ?? '';
    final playbackEpoch = _currentReply.playbackEpoch;
    final round = _handsFreeRound;
    return KeyedSubtree(
      key: _playerHostKey,
      child: SizedBox(
        key: ValueKey(playbackEpoch),
        child: AgentMediaPreview(
          compactAudio: true,
          key: const ValueKey('hands-free-voice-reply-player'),
          file: audio.first,
          siblings: audio,
          awaitingAudio: _selectedTurn == null && _currentReply.loading,
          orderedTts: _selectedTurn == null,
          siblingUpdates: _selectedTurn == null
              ? _currentReply.audioUpdates
              : null,
          load: widget.loadVoiceReplyMedia!,
          createPlayer: widget.createVoiceReplyPlayer!,
          controller: _voiceReplyPlayerControl,
          compactActions: [
            if (_currentReply.autoPlay)
              IconButton(
                key: const ValueKey('hands-free-skip-tts-once'),
                onPressed: _revokeAutoplayThisRound,
                tooltip: '本次不播报',
                icon: const Icon(Icons.voice_over_off_outlined),
              ),
            if (_isReplyPlaying)
              IconButton(
                key: const ValueKey('hands-free-skip-playback'),
                onPressed: _skipReplyPlayback,
                tooltip: '跳过剩余播放',
                icon: const Icon(Icons.skip_next),
              ),
          ],
          beforePlayback: () =>
              _prepareReplyPlayback(round, account, activityEpoch),
          onPlaybackEnded: (end) =>
              _replyPlaybackEnded(round, account, activityEpoch, end),
          onPlaybackChanged: (playing, position, duration) {
            if (!mounted) return;
            final ms = duration.inMilliseconds;
            _playbackActivity.value = !playing
                ? 0
                : ms > 0
                ? (position.inMilliseconds / ms).clamp(0.0, 1.0)
                : 1.0;
          },
          playbackActive: () =>
              mounted &&
              (_currentReply.autoPlay || _currentReply.manualPlay) &&
              playbackEpoch == _currentReply.playbackEpoch &&
              activityEpoch == _pageActivityEpoch &&
              _pageActive &&
              account == (widget.submissionAccountId?.call() ?? ''),
        ),
      ),
    );
  }
}
