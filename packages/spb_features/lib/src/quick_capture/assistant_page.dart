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
  /// TTS 不可用/失败/超时）时正文就是唯一交付，必须可见。一旦自动展开，
  /// 本轮保持展开直到用户手动收起或换形态。
  bool _resolveVoiceDetailsVisible() {
    if (!_voiceMode) return true;
    final choice = _voiceDetailsChoice;
    if (choice != null) return choice;
    if (_detailsSticky) return true;
    final delivering =
        _displayedReplyAudio.isNotEmpty &&
        (_isReplyPlaying || _currentReply.autoPlay || _currentReply.manualPlay);
    if (delivering) return false;
    // 正文就是唯一交付（静音降级、自动播报关闭、服务器未给音频）：自动可读。
    final autoVisible =
        !_currentReply.loading && _displayedReplyText.trim().isNotEmpty;
    if (autoVisible) _detailsSticky = true;
    return autoVisible;
  }

  /// 新一轮回复开始或清空时，粘住的详情选择失效。
  @override
  void _onSessionChanged() {
    if (_currentReply.text.isEmpty && _currentReply.audio.isEmpty) {
      _detailsSticky = false;
    }
    super._onSessionChanged();
  }

  /// 头像短反应：id 每次递增，同一事件不重复播放。
  AssistantAvatarReaction? _avatarReaction;
  int _avatarReactionSeq = 0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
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
    });
    widget.onHandsFreeDeliveryModeChanged?.call(mode);
    _logHandsFree('切换交付方式', {'mode': mode.name});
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
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _CommandHelpSheet(phase: _handsFreePhase()),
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
    return _continuousActive ? _CommandPhase.listening : _CommandPhase.idle;
  }

  /// 语音模式的主状态（§11.46）。
  ///
  /// 与顶栏共用 `_captureStatus` 的措辞与判据，只有两处不同：回复轮次不再
  /// 把口令表当状态（改成「正在思考 / 正在执行 / 正在回答」），而且具体错误
  /// 已由输入反馈区完整展示，这里只给一句短状态，不重复长文。
  String _voiceStageStatus() {
    final hint = _hint;
    if (hint != null && hint.kind == HintKind.error) {
      return hint.shortLabel ?? '出错了';
    }
    if (_pendingVoiceConfirmation != null) return '需要你确认';
    final voice = widget.voiceActivation;
    final paused =
        _continuousSession.phase == ContinuousVoicePhase.paused ||
        voice?.continuousIdle == true;
    return _captureStatus(voice, paused: paused, stage: true).$1;
  }

  void _expandComposer() {
    if (_composerExpanded) return;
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

  AssistantAvatarMood get _avatarMood {
    final voice = widget.voiceActivation;
    if (voice?.phase == VoiceActivationPhase.error ||
        _hint?.kind == HintKind.error) {
      return AssistantAvatarMood.error;
    }
    if (_handsFreeStage == ReplyPlaybackStage.playing || _isReplyPlaying) {
      return AssistantAvatarMood.speaking;
    }
    if (_currentReply.loading ||
        _handsFreeStage == ReplyPlaybackStage.waiting ||
        _decideBusy ||
        _editBusy ||
        _continuousStarting ||
        _continuousSession.isProcessing ||
        voice?.phase == VoiceActivationPhase.transcribing) {
      return AssistantAvatarMood.thinking;
    }
    if (_waveformActive || _continuousActive) {
      return AssistantAvatarMood.listening;
    }
    return AssistantAvatarMood.idle;
  }

  Future<void> _showAgentInfo() async {
    final identity = _currentIdentity;
    await showModalBottomSheet<void>(
      context: context,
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
    final content = _withTouchTargets(
      SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 752),
            child: LayoutBuilder(builder: _layout),
          ),
        ),
      ),
    );
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: report == null
          ? content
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
    final voiceControls = _voiceControlBar(compact: compact);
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
            child: SingleChildScrollView(
              controller: _scroll,
              key: const ValueKey('hands-free-scroll'),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.symmetric(vertical: SpbSpacing.sm),
              child: flow,
            ),
          );
    final player = _buildReplyPlayer();
    final lines = fit ? 8 : (height / (130 * scale)).floor().clamp(1, 5);
    final header = _header(compact: compact);
    final composer = _composer(lines, compact: compact);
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
        if (fit) conversation else Expanded(child: conversation),
        if (player != null) player,
        if (feedback != null)
          if (fit)
            feedback
          else
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: short ? 54 : height * .25),
              child: SingleChildScrollView(primary: false, child: feedback),
            ),
        // 附件属于「下一句」：跟随固定输入区，不随对话滚走（§6.125 §11.32）。
        if (attachments != null)
          if (fit)
            attachments
          else
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: short ? 54 : height * .2),
              child: SingleChildScrollView(primary: false, child: attachments),
            ),
        if (!compact && voiceControls != null) voiceControls,
        composer,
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
      avatarReaction: _avatarReaction,
      avatarLevel: widget.voiceActivation?.inputLevel,
      onAvatarTap: _showAgentInfo,
      avatarInHeader: !_voiceMode,
      showStatus: !_voiceMode,
      showCapture: !_voiceMode,
      deliveryMode: _deliveryMode,
      onDeliveryModeChanged: _setDeliveryMode,
      onShowCommands: _showCommandHelp,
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

  /// 语音模式的底部拇指区控制条（§11.50）：暂停/继续/关麦 + 结束听写。
  ///
  /// 顶栏不再放采集主操作：窄屏上「停播并关麦」会截断，拇指也够不到；
  /// 文字模式仍在顶栏保留同一开关（不重复渲染）。
  Widget? _voiceControlBar({required bool compact}) {
    final voice = widget.voiceActivation;
    if (!_voiceMode || voice == null) return null;
    final scheme = Theme.of(context).colorScheme;
    final control = _captureControlState();
    final canToggle = !_busy && !_fillBusy && !_continuousStarting;
    final active = _continuousActive && !_handsFreeManaged;
    final failing = voice.phase == VoiceActivationPhase.error;
    return Padding(
      key: const ValueKey('hands-free-voice-controls'),
      padding: EdgeInsets.only(top: compact ? SpbSpacing.xs : SpbSpacing.sm),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (active && canToggle) ...[
            IconButton(
              key: const ValueKey('hands-free-end-capture'),
              tooltip: '结束听写',
              onPressed: () => _stopContinuousMode(),
              icon: const Icon(Icons.stop_circle_outlined),
            ),
            const SizedBox(width: SpbSpacing.xs),
          ],
          TextButton.icon(
            key: const ValueKey('overlay-continuous-voice'),
            onPressed: canToggle && control.enabled ? _toggleCapture : null,
            icon: Icon(
              control.icon,
              key: const ValueKey('hands-free-status-icon'),
              color: failing
                  ? scheme.error
                  : control.icon == Icons.mic
                  ? scheme.primary
                  : scheme.onSurfaceVariant,
            ),
            label: Text(
              control.action,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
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
      } else if (_idleGuidanceReady) {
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
    final avatar = AssistantAvatar(
      key: const ValueKey('hands-free-agent-avatar'),
      initial: _currentIdentity.initial,
      mood: _avatarMood,
      reaction: _avatarReaction,
      level: voice?.inputLevel,
      size: expanded ? 48 : (compact ? 64 : 96),
      semanticLabel: '当前助手：${_currentIdentity.label}',
    );
    final statusText = Semantics(
      container: true,
      liveRegion: true,
      excludeSemantics: true,
      label: status,
      child: Text(
        status,
        key: const ValueKey('hands-free-status'),
        textAlign: expanded || landscape ? TextAlign.start : TextAlign.center,
        maxLines: expanded ? 1 : 2,
        overflow: TextOverflow.ellipsis,
        style:
            (expanded
                    ? theme.textTheme.titleMedium
                    : theme.textTheme.headlineSmall)
                ?.copyWith(
                  color: failing ? scheme.error : scheme.onSurface,
                  fontWeight: FontWeight.w600,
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
      onPressed: () => setState(() {
        _voiceDetailsChoice = !expanded;
        _detailsSticky = false;
      }),
      icon: Icon(expanded ? Icons.expand_less : Icons.expand_more),
      label: Text(expanded ? '收起详情' : '查看对话详情'),
    );
    if (expanded) {
      return Padding(
        padding: const EdgeInsets.only(bottom: SpbSpacing.xs),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                avatar,
                const SizedBox(width: SpbSpacing.sm),
                Expanded(child: statusText),
                ...controls,
              ],
            ),
            Align(alignment: Alignment.centerRight, child: toggle),
          ],
        ),
      );
    }
    final aligned = landscape ? TextAlign.start : TextAlign.center;
    final detailsColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: landscape
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.stretch,
      children: [
        statusText,
        if (stepLine != null)
          Padding(
            padding: const EdgeInsets.only(top: SpbSpacing.xs),
            child: Text(
              stepLine,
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
        if (summary != null)
          Padding(
            padding: const EdgeInsets.only(top: SpbSpacing.xxs),
            child: Text(
              summary,
              key: const ValueKey('hands-free-stage-summary'),
              textAlign: aligned,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        if (stageHint.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: SpbSpacing.xs),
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
        if (controls.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: SpbSpacing.xs),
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
              avatar,
              const SizedBox(width: SpbSpacing.md),
              Expanded(child: detailsColumn),
            ],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: SpbSpacing.sm),
              Center(child: avatar),
              const SizedBox(height: SpbSpacing.sm),
              detailsColumn,
            ],
          );
    return Padding(
      padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          stage,
          // 通话页预览只留回复：用户那句在详情里，不重复占首屏（§11.50）。
          if (reply.isNotEmpty)
            AssistantExchange(
              bodyKey: _replyAnchorKey,
              utterance: '',
              reply: reply,
              identity: identity,
              preview: true,
            ),
          Center(child: toggle),
        ],
      ),
    );
  }

  (String, String?) _captureStatus(
    VoiceActivationController? voice, {
    required bool paused,
    bool stage = false,
  }) {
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

  Widget _composer(int lines, {required bool compact}) {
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
    final composer = Container(
      key: ValueKey(
        expanded ? 'hands-free-composer-expanded' : 'hands-free-composer',
      ),
      decoration: BoxDecoration(
        color: expanded ? scheme.surfaceContainerLow : scheme.surface,
        borderRadius: SpbRadius.inputAll,
        border: Border.all(
          color: expanded ? scheme.outlineVariant : Colors.transparent,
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
      padding: EdgeInsets.all(expanded ? SpbSpacing.sm : 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (collapsible)
            Visibility(
              visible: expanded,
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
              waveform,
              const SizedBox(width: SpbSpacing.sm),
              Expanded(child: field),
              const SizedBox(width: SpbSpacing.xs),
              expanded ? const SizedBox.shrink() : attach,
              expanded ? const SizedBox.shrink() : submit,
            ],
          ),
          Visibility(
            visible: expanded,
            child: Padding(
              padding: const EdgeInsets.only(top: SpbSpacing.sm),
              child: Row(children: [attach, const Spacer(), submit]),
            ),
          ),
        ],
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
              size: 20,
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
        Row(
          children: [
            Icon(
              Icons.hearing,
              size: 18,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: SpbSpacing.xs),
            Expanded(
              child: Text(
                '刚听到：$heard',
                key: const ValueKey('hands-free-heard'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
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
    final noReply =
        _currentReply.input.isEmpty &&
        _displayedReplyText.isEmpty &&
        !_currentReply.loading &&
        _currentReply.hint == null;
    if (noReply &&
        earlier.isEmpty &&
        _controller.text.isEmpty &&
        _hint == null &&
        !_busy &&
        _continuousSession.canListen &&
        widget.voiceActivation?.phase == VoiceActivationPhase.listening) {
      return Padding(
        padding: const EdgeInsets.only(top: SpbSpacing.xxl),
        child: Text(
          '说完停一下，先核对草稿',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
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
          if (_historyExpanded)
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
            (!voiceDetails && tts != AssistantTtsState.hidden))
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
    return SizedBox(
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
        playbackActive: () =>
            mounted &&
            (_currentReply.autoPlay || _currentReply.manualPlay) &&
            playbackEpoch == _currentReply.playbackEpoch &&
            activityEpoch == _pageActivityEpoch &&
            _pageActive &&
            account == (widget.submissionAccountId?.call() ?? ''),
      ),
    );
  }
}

class _HandsFreeNotice extends StatelessWidget {
  const _HandsFreeNotice({required this.hint});
  final Hint hint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (color, defaultIcon) = switch (hint.kind) {
      HintKind.error => (scheme.error, Icons.error_outline),
      HintKind.warn => (scheme.tertiary, Icons.warning_amber_outlined),
      HintKind.info => (scheme.onSurfaceVariant, Icons.info_outline),
    };
    final icon = hint.icon ?? defaultIcon;
    final label = hint.shortLabel ?? hint.text;
    final text = Text(
      label,
      key: const ValueKey('hands-free-feedback'),
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodyMedium?.copyWith(color: color),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(width: SpbSpacing.sm),
        Expanded(
          child: Semantics(
            liveRegion: true,
            label: hint.text,
            excludeSemantics: true,
            child: hint.shortLabel == null
                ? text
                : Tooltip(message: hint.text, child: text),
          ),
        ),
      ],
    );
  }
}

/// 计时只刷新这一行，不逐秒打断读屏。
class _TranscriptionWait extends StatefulWidget {
  const _TranscriptionWait({super.key, required this.onCancel});
  final VoidCallback onCancel;
  @override
  State<_TranscriptionWait> createState() => _TranscriptionWaitState();
}

class _TranscriptionWaitState extends State<_TranscriptionWait> {
  late final Timer _timer;
  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: SpbSpacing.xs,
        children: [
          Icon(
            Icons.hourglass_top,
            size: 18,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          Text(
            _timer.tick == 0 ? '正在转写…' : '转写已等 ${_timer.tick} 秒',
            semanticsLabel: '正在转写',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ],
      ),
      TextButton(
        key: const ValueKey('hands-free-cancel-transcription'),
        onPressed: widget.onCancel,
        child: const Text('取消本句'),
      ),
    ],
  );
}

/// 当前助手的只读配置弹层。
///
/// 只展示安全字段：名称、分组、描述、执行器、模型、声音方案、技能与标签。
/// `provider_config` / `env` / `content_md` 可能含凭据引用或内部提示词，
/// 不进入界面；配置真源仍在服务端 Agent 记录。
class AssistantAgentInfoSheet extends StatefulWidget {
  const AssistantAgentInfoSheet({
    super.key,
    required this.identity,
    this.loadAgent,
  });

  final AssistantIdentity identity;
  final HandsFreeAgentLoader? loadAgent;

  @override
  State<AssistantAgentInfoSheet> createState() =>
      _AssistantAgentInfoSheetState();
}

class _AssistantAgentInfoSheetState extends State<AssistantAgentInfoSheet> {
  Future<Agent?>? _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<Agent?>? _load() {
    final id = widget.identity.agentId;
    final loader = widget.loadAgent;
    if (id.isEmpty || loader == null) return null;
    return loader(id);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final maxHeight = MediaQuery.sizeOf(context).height * .72;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              key: const ValueKey('hands-free-agent-sheet'),
              padding: const EdgeInsets.fromLTRB(
                SpbSpacing.lg,
                0,
                SpbSpacing.lg,
                SpbSpacing.lg,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AssistantAvatar(
                        initial: widget.identity.initial,
                        mood: AssistantAvatarMood.idle,
                        semanticLabel: widget.identity.label,
                      ),
                      const SizedBox(width: SpbSpacing.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.identity.label,
                              key: const ValueKey(
                                'hands-free-agent-sheet-name',
                              ),
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (widget.identity.subtitle.isNotEmpty)
                              Text(
                                widget.identity.subtitle,
                                key: const ValueKey(
                                  'hands-free-agent-sheet-group',
                                ),
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('hands-free-agent-sheet-close'),
                        tooltip: '关闭',
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const SizedBox(height: SpbSpacing.md),
                  if (widget.identity.agentId.isEmpty)
                    _sheetNotice(
                      context,
                      key: const ValueKey('hands-free-agent-sheet-auto'),
                      title: '自动路由',
                      text: '尚未确定执行助手。发送第一条消息后由服务端判定本轮助手，这里会显示已确定的配置。',
                    )
                  else if (widget.loadAgent == null)
                    _sheetNotice(
                      context,
                      key: const ValueKey('hands-free-agent-sheet-unwired'),
                      title: '未接入助手配置查询',
                      text: '当前入口没有注入配置查询；仍可继续对话。',
                    )
                  else
                    FutureBuilder<Agent?>(
                      future: _future,
                      builder: (context, snapshot) {
                        if (snapshot.connectionState != ConnectionState.done) {
                          return const Padding(
                            key: ValueKey('hands-free-agent-sheet-loading'),
                            padding: EdgeInsets.all(SpbSpacing.lg),
                            child: Center(child: CircularProgressIndicator()),
                          );
                        }
                        if (snapshot.hasError) {
                          return _sheetNotice(
                            context,
                            key: const ValueKey('hands-free-agent-sheet-error'),
                            title: '无法读取助手配置',
                            text: '请稍后重试；当前仍可继续对话。',
                          );
                        }
                        final agent = snapshot.data;
                        if (agent == null) {
                          return _sheetNotice(
                            context,
                            key: const ValueKey(
                              'hands-free-agent-sheet-missing',
                            ),
                            title: '未找到助手配置',
                            text: '该助手可能已归档或不可用；当前仍可继续对话。',
                          );
                        }
                        return _agentBody(context, agent);
                      },
                    ),
                  const SizedBox(height: SpbSpacing.md),
                  Text(
                    '只读信息；本轮助手由服务端判定。',
                    style: SpbType.listMeta(theme.textTheme)
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _agentBody(BuildContext context, Agent agent) {
    final theme = Theme.of(context);
    final model = [
      agent.modelTier.trim(),
      agent.defaultModelId.trim(),
    ].where((part) => part.isNotEmpty).join(' · ');
    final description = agent.description.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (description.isNotEmpty)
          _sheetField(
            context,
            label: '说明',
            value: description,
            valueKey: const ValueKey('hands-free-agent-sheet-description'),
          ),
        _sheetField(
          context,
          label: '执行器',
          value: agent.providerType.trim().isEmpty
              ? '未配置'
              : agent.providerType.trim(),
          valueKey: const ValueKey('hands-free-agent-sheet-provider'),
        ),
        _sheetField(
          context,
          label: '模型',
          value: model.isEmpty ? '未配置' : model,
          valueKey: const ValueKey('hands-free-agent-sheet-model'),
        ),
        _sheetField(
          context,
          label: '声音方案',
          value: agent.ttsProfileId.trim().isEmpty
              ? '沿用默认音色'
              : agent.ttsProfileId.trim(),
          valueKey: const ValueKey('hands-free-agent-sheet-tts'),
        ),
        if (agent.groupName.trim().isNotEmpty)
          _sheetField(context, label: '分组', value: agent.groupName.trim()),
        if (agent.status.trim().isNotEmpty)
          _sheetField(
            context,
            label: '状态',
            value: agent.isActive ? '启用' : agent.status.trim(),
          ),
        if (agent.skills.isNotEmpty)
          _sheetTags(
            context,
            label: '技能',
            values: agent.skills,
            key: const ValueKey('hands-free-agent-sheet-skills'),
          ),
        if (agent.tags.isNotEmpty)
          _sheetTags(
            context,
            label: '标签',
            values: agent.tags,
            key: const ValueKey('hands-free-agent-sheet-tags'),
          ),
        if (description.isEmpty &&
            agent.providerType.trim().isEmpty &&
            model.isEmpty &&
            agent.ttsProfileId.trim().isEmpty &&
            agent.skills.isEmpty &&
            agent.tags.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: SpbSpacing.sm),
            child: Text(
              '该助手没有可展示的配置项。',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }

  Widget _sheetField(
    BuildContext context, {
    required String label,
    required String value,
    Key? valueKey,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: SpbType.listMeta(theme.textTheme)
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: SpbSpacing.xxs),
          Text(value, key: valueKey, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }

  Widget _sheetTags(
    BuildContext context, {
    required String label,
    required List<String> values,
    Key? key,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      key: key,
      padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: SpbType.listMeta(theme.textTheme)
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: SpbSpacing.xxs),
          Wrap(
            spacing: SpbSpacing.xs,
            runSpacing: SpbSpacing.xs,
            children: [
              for (final value in values)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: SpbSpacing.sm,
                    vertical: SpbSpacing.xxs,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: SpbRadius.inputAll,
                  ),
                  child: Text(
                    value,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sheetNotice(
    BuildContext context, {
    required Key key,
    required String title,
    required String text,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      key: key,
      padding: const EdgeInsets.all(SpbSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: SpbRadius.cardAll,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleSmall),
          const SizedBox(height: SpbSpacing.xxs),
          Text(
            text,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 免手轮的相位：决定哪几条口令现在能用（与 `_consumeLocalCommand` 一致）。
enum _CommandPhase {
  idle('空闲'),
  listening('听写中'),
  sending('发送中'),
  waiting('等回复'),
  playing('播报中');

  const _CommandPhase(this.label);
  final String label;
}

/// 按需展开的「可用口令」（§11.46）。
///
/// §11.43 把口令的可发现性放在「用户困惑时用声音教」；语音模式把常驻的
/// 口令小字收掉后，这里补一条可点开的清单，措辞仍只说相位与动作。
class _CommandHelpSheet extends StatelessWidget {
  const _CommandHelpSheet({required this.phase});

  final _CommandPhase phase;

  static const _commands =
      <({String phrase, String effect, Set<_CommandPhase> phases})>[
        (
          phrase: '发送',
          effect: '听写结束、草稿可以发送时（也可说「确认」）',
          phases: {_CommandPhase.listening},
        ),
        (
          phrase: '跳过',
          effect: '听写中丢弃没听清的那句；播报中跳过剩余播报',
          phases: {_CommandPhase.listening, _CommandPhase.playing},
        ),
        (phrase: '暂停听写', effect: '听写中暂停麦克风', phases: {_CommandPhase.listening}),
        (
          phrase: '重播上一条',
          effect: '再听一遍最近一次回复',
          phases: {_CommandPhase.listening},
        ),
        (
          phrase: '做到哪了',
          effect: '念一句当前进度',
          phases: {_CommandPhase.listening, _CommandPhase.waiting},
        ),
        (
          phrase: '我能做什么',
          effect: '打开这份口令清单',
          phases: {_CommandPhase.listening, _CommandPhase.waiting},
        ),
        (
          phrase: '文字模式',
          effect: '切到文字交付形态',
          phases: {_CommandPhase.listening, _CommandPhase.waiting},
        ),
        (
          phrase: '通话模式',
          effect: '切回语音通话形态',
          phases: {_CommandPhase.listening, _CommandPhase.waiting},
        ),
        (
          phrase: '算了',
          effect: '停止等待回复（不撤回已发出的消息）',
          phases: {_CommandPhase.waiting},
        ),
        (phrase: '停止', effect: '停止播报并关闭麦克风', phases: {_CommandPhase.playing}),
        (
          phrase: '不播了',
          effect: '这一轮不再自动播报（不改保存的偏好）',
          phases: {_CommandPhase.waiting, _CommandPhase.playing},
        ),
      ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: SingleChildScrollView(
            key: const ValueKey('hands-free-command-help'),
            padding: const EdgeInsets.fromLTRB(
              SpbSpacing.lg,
              0,
              SpbSpacing.lg,
              SpbSpacing.lg,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '可用口令',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '现在：${phase.label}',
                      key: const ValueKey('hands-free-command-help-phase'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: SpbSpacing.sm),
                for (final row in _commands)
                  _CommandRow(row: row, available: row.phases.contains(phase)),
                const SizedBox(height: SpbSpacing.sm),
                Text(
                  '每条口令生效都会有一声提示音与触觉确认；听不清时会回一句提示。',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CommandRow extends StatelessWidget {
  const _CommandRow({required this.row, required this.available});

  final ({String phrase, String effect, Set<_CommandPhase> phases}) row;
  final bool available;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = available ? scheme.onSurface : scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SpbSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            available
                ? Icons.check_circle_outline
                : Icons.remove_circle_outline,
            size: 20,
            color: available ? scheme.primary : scheme.outlineVariant,
          ),
          const SizedBox(width: SpbSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.phrase,
                  style: theme.textTheme.titleSmall?.copyWith(color: color),
                ),
                Text(
                  row.effect,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
