part of 'quick_capture_pages.dart';

/// 个人助手页（`/hands-free`）：语音优先的无归属对话页。
///
/// ## 为什么是独立页面，而不是快速输入窗的一个模式
///
/// 两页共用同一套状态机（[_QuickCaptureCore]），但**呈现与控件**不同：
/// 快速输入窗是「带附件的紧凑输入框」，助手页是「一问一答 + 播报 + 采集」。
/// 此前助手页是 `OverlayQuickCapturePage(handsFree: true)`，一个 5600 行的
/// State 同时服务两页，改一页要跑另一页的用例，两页的控件也互相漏
/// （助手页挂着附件门控，快速输入窗挂着播报状态）。拆开之后：
///
/// - 路由各自指向自己的类（`/overlay` → [OverlayQuickCapturePage]，
///   `/hands-free` → [AssistantPage]），不再有「模式」这个构造参数；
/// - 页面布局、状态文案、专属控件各在自己文件里；
/// - 共用的状态机只有一份（[_QuickCaptureCore]），不会漂移出两套发送门控。
///
/// ## 还没拆干净的部分
///
/// 附件、生成并填入、窗口贴合高度、键盘快捷键提示这些**只属于快速输入窗**的
/// 成员目前仍住在 [_QuickCaptureCore] 里（构造参数表也还共用），因此
/// [AssistantPage] 仍能收到 `dragDrop` / `fillController` 这类参数。
/// 下一步把它们挪回 [OverlayQuickCapturePage]，让两边的参数表也各自收敛。
class AssistantPage extends QuickCaptureHost {
  const AssistantPage({
    super.key,
    required super.submit,
    super.dragDrop,
    super.onContentHeight,
    super.onClose,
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
    super.createVoiceReply,
    super.loadVoiceReplyMedia,
    super.createVoiceReplyPlayer,
    super.screenAwake,
    super.agentNameOf,
  });

  @override
  State<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends _QuickCaptureCore<AssistantPage> {
  @override
  bool get handsFree => true;

  /// 页面外壳：助手页没有附件与拖拽，只有「贴合高度 / 全屏」两种布局。
  @override
  Widget _buildContent(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (widget.onContentHeight != null) {
      return Scaffold(
        backgroundColor: scheme.surface,
        body: SingleChildScrollView(
          child: _ContentHeightReporter(
            onHeight: widget.onContentHeight!,
            child: _withTouchTargets(
              _buildHandsFreeCard(scheme, fitContent: true),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: _withTouchTargets(_buildHandsFreeCard(scheme, fitContent: false)),
    );
  }

  /// 免手页回复区：正文与控制。
  ///
  /// 顺序按免手场景的优先级排：先正文（要大字号），再等待/提示，然后重播与
  /// 播放器，最后才是自动播报偏好。不要把设置项放在回答前面：它属于设置页，
  /// 也可以在这里临时调，但不应占据首个视觉位置（§6.125 §11.14）。
  Widget _buildReplyPlayer() {
    final audio = _selectedReply?.audio ?? _voiceReplyPlaybackAudio;
    final load = widget.loadVoiceReplyMedia;
    final createPlayer = widget.createVoiceReplyPlayer;
    final activityEpoch = _pageActivityEpoch;
    final account = widget.submissionAccountId?.call() ?? '';
    final playbackEpoch = _voiceReplyPlaybackEpoch;
    final round = _handsFreeRound;
    final canPlay =
        (_voiceReplyAutoPlay || _voiceReplyManualPlay) &&
        _pageActive &&
        account == (_selectedReply?.accountId ?? _voiceReplyAccountId) &&
        audio.isNotEmpty &&
        load != null &&
        createPlayer != null;
    if (!canPlay) return const SizedBox.shrink();
    return SizedBox(
      key: ValueKey(playbackEpoch),
      child: AgentMediaPreview(
        compactAudio: true,
        key: const ValueKey('hands-free-voice-reply-player'),
        file: audio.first,
        siblings: audio,
        awaitingAudio: _selectedReply == null && _voiceReplyLoading,
        orderedTts: _selectedReply == null,
        siblingUpdates: _selectedReply == null
            ? _voiceReplyAudioUpdates.stream
            : null,
        load: load,
        createPlayer: createPlayer,
        controller: _voiceReplyPlayerControl,
        beforePlayback: () =>
            _prepareReplyPlayback(round, account, activityEpoch),
        onPlaybackEnded: (end) =>
            _replyPlaybackEnded(round, account, activityEpoch, end),
        playbackActive: () =>
            mounted &&
            (_voiceReplyAutoPlay || _voiceReplyManualPlay) &&
            playbackEpoch == _voiceReplyPlaybackEpoch &&
            activityEpoch == _pageActivityEpoch &&
            _pageActive &&
            account == (widget.submissionAccountId?.call() ?? ''),
      ),
    );
  }

  /// 当前是否有可展示的一问一答（正文或已取得的语音）。
  ///
  /// 刚进页面准备说话的第一屏不该出现空卡片：那会被误认为「上一轮没说完」
  /// （§6.125 §2「没有可重播的内容就不摆按钮」）。
  bool get _showExchangeFlow =>
      _displayedReplyText.trim().isNotEmpty ||
      _displayedReplyAudio.isNotEmpty ||
      // 等回复时对话流要先把「正在想」那一块摆出来：否则等待与它要变成的
      // 那条回复不在同一个位置，看起来像两条无关的 UI。
      _voiceReplyLoading ||
      // 展开回看时，流里要先放得下更早的几轮。
      (_historyExpanded && _earlierReplies.isNotEmpty) ||
      // 思考填充语先于正文到达：语音已就绪就该能播（播放器在流里），
      // 也保住「锚点已存在」——正文首帧到达时的自动滚动依赖它。
      (_selectedReply == null && _voiceReplyPlaybackAudio.isNotEmpty);

  /// 对话流：更早的轮次（展开时）+ 当前（或选中的历史）一问一答。
  ///
  /// ## 为什么历史在流里而不是另一张列表
  ///
  /// 助手页的隐式模型是「往上滚能看到刚才几轮」。把旧轮次放在草稿**下方**的
  /// 列表里，会形成「新在上、旧在下」与「旧在页面底部」两套时间顺序，
  /// 免手用户不能靠滚动手势拿到一致的方向感。
  ///
  /// 展开仍由「之前的回复（N）」那个入口控制（不默认展开）：首屏只给当前
  /// 一轮，避免在小屏上把输入区挤走。预览行不解析 Markdown（成本与长度
  /// 都不受控），点进去才在流里全量渲染。
  Widget _buildExchangeFlow() {
    final selected = _selectedReply;
    final identity = selected == null
        ? _currentIdentity
        : _identityOf(selected);
    final utterance = selected?.input ?? _voiceReplyInput;
    final List<_HandsFreeReplyRecord> older = _historyExpanded
        ? _earlierReplies
        : const [];
    // 顶栏已经给出当前身份：同一条流里再给每轮加一条头像行是噪音。
    // 只有那一轮跟顶栏不是同一个助手时才标注（分类链可以换落点）。
    final header = _currentIdentity;
    // 等待回复：把等待放在助手那一侧（见 `AssistantThinking` 的类文档）。
    // 正文还没到就只摆「正在想」，不要先摆一张空回复卡片；正文开始流式
    // 到达后卡片才出现，等待行退到它下面（「仍在生成」）——「停止等待」
    // 始终可达，否则流式卡住时用户没有自救入口。
    //
    // 回看历史（`_selectedReply != null`）时等待行同样得在：那一轮仍在服务端
    // 跑，用户只是暂时翻看旧回复（§11.22）。
    final waiting = _voiceReplyLoading;
    final hasExchangeContent =
        _displayedReplyText.trim().isNotEmpty ||
        _displayedReplyAudio.isNotEmpty ||
        _voiceReplyPlaybackAudio.isNotEmpty ||
        _selectedReply != null;
    final waitingForFirstToken = waiting && !hasExchangeContent;
    Widget thinking() => AssistantThinking(
      label: waitingForFirstToken ? '正在想…' : '仍在生成回复…',
      actionLabel: '停止等待（不撤回消息）',
      actionKey: const ValueKey('hands-free-stop-waiting'),
      onAction: _stopVoiceReplyWaiting,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (index, record) in older.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
            child: AssistantExchange(
              selectKey: ValueKey('hands-free-reply-history-$index'),
              utterance: record.input,
              reply: record.text,
              identity: _identityOf(record),
              showIdentity: !_identityOf(record).sameAssistantAs(header),
              ttsState: AssistantTtsState.hidden,
              onReplay: null,
              preview: true,
              selected: false,
              onSelect: _selectingReply || _busy || _fillBusy
                  ? null
                  : () => _selectReplyFromHistory(record),
              textStyle: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        if (waitingForFirstToken)
          Padding(
            padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
            child: thinking(),
          )
        else
          AssistantExchange(
            bodyKey: _replyAnchorKey,
            utterance: utterance,
            reply: _displayedReplyText,
            identity: identity,
            showIdentity: !identity.sameAssistantAs(header),
            ttsState: _ttsIconState(),
            onReplay: _canReplayReply ? _replayVoiceReply : null,
            streaming: selected == null && !_voiceReplyTextComplete,
            selected: selected != null,
            textStyle: Theme.of(context).textTheme.titleLarge,
          ),
        if (waiting && !waitingForFirstToken)
          Padding(
            padding: const EdgeInsets.only(top: SpbSpacing.sm),
            child: thinking(),
          ),
        _buildReplyPlayer(),
        // 回复正文的到达提示：整段正文不挂 liveRegion（逐字变化会反复播报），
        // 只在这里宣告一次「回复已到达」。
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

  /// 播报图标的当前状态。
  ///
  /// 图标**表达状态**：准备中 / 播放中 / 可播 / 本轮静音 / 不可用。
  /// 颜色不承担唯一语义——每种状态都有 tooltip 与语义标签。
  AssistantTtsState _ttsIconState() {
    final audio = _displayedReplyAudio;
    // 思考旁白在播、正式回复语音未到。**必须排在 `audio.isEmpty` 前面**：
    // [_displayedReplyAudio] 只看正式回复前缀，旁白阶段它是空的，否则会
    // 被判成「正在准备语音回复」，用户以为答案还没开始出声。
    if (_isReplyPlaying &&
        _voiceReplyAudio.isEmpty &&
        _voiceReplyPlaybackAudio.isNotEmpty) {
      return AssistantTtsState.thinking;
    }
    if (audio.isEmpty) {
      if (_voiceReplyLoading) return AssistantTtsState.preparing;
      final status = _selectedReply?.ttsStatus ?? _voiceReplyTtsStatus;
      return switch (status) {
        null => AssistantTtsState.hidden,
        QuickCaptureTtsStatus.completed ||
        QuickCaptureTtsStatus.partial => AssistantTtsState.hidden,
        _ => AssistantTtsState.unavailable,
      };
    }
    if (_isReplyPlaying) return AssistantTtsState.playing;
    if (!_voiceReplyAutoPlay && !_voiceReplyManualPlay) {
      return AssistantTtsState.muted;
    }
    return AssistantTtsState.ready;
  }

  /// 重播入口的可用性（与 [_replayVoiceReply] 的前置判断同源）。
  /// 重播入口的可用性（与 [_replayVoiceReply] 的前置判断同源）。
  bool get _canReplayReply =>
      handsFree &&
      _pageActive &&
      !_busy &&
      !_fillBusy &&
      !_selectingReply &&
      !_voiceReplyLoading &&
      _displayedReplyAudio.isNotEmpty;

  Widget _buildVoiceReplySection() {
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final scheme = theme.colorScheme;
    final audio = _displayedReplyAudio;
    final canSkipPlayback =
        _handsFreeManaged &&
        _handsFreeStage == _HandsFreeStage.playing &&
        (_voiceReplyAutoPlay || _voiceReplyManualPlay);
    final canRevokeContinue = _handsFreeManaged && _handsFreeContinue;
    return Column(
      key: const ValueKey('hands-free-voice-reply'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!_showReplyActivityInHeader &&
            _voiceReplyHint != null &&
            _voiceReplyHint!.isNotEmpty)
          Text(
            _voiceReplyHint!,
            key: const ValueKey('hands-free-voice-reply-status'),
            maxLines: _voiceReplyLoading ? 1 : 3,
            overflow: TextOverflow.ellipsis,
            style: textTheme.titleMedium,
          ),
        if (audio.isNotEmpty && !_voiceReplyAutoPlay)
          Text(
            '回复语音已保留，本次不会自动播报',
            key: const ValueKey('hands-free-reply-audio-available'),
            style: textTheme.bodyLarge,
          ),
        // 重播已改成对话流里助手行上的扬声器图标（[AssistantTtsButton]）：
        // 它同时表达「准备中 / 播放中 / 可播 / 静音 / 不可用」五个状态，
        // 而一个占满宽度的「重播最近回复」大按钮只能表达「可点」一个状态，
        // 还会与固定的主按钮（发送）抢视线（§6.125 §11.16）。
        // 针对回复本身的两个动作跟在播放器附近，不再挤进固定操作条：
        // 它们只在播放阶段有意义，放在这里不增加草稿操作条的高度。
        if (canSkipPlayback || canRevokeContinue)
          Wrap(
            spacing: SpbSpacing.md,
            runSpacing: SpbSpacing.sm,
            children: [
              if (canSkipPlayback)
                OutlinedButton.icon(
                  key: const ValueKey('hands-free-skip-playback'),
                  onPressed: _skipReplyPlayback,
                  icon: const Icon(Icons.skip_next),
                  label: const Text('跳过播放，继续听'),
                ),
              if (canRevokeContinue)
                OutlinedButton.icon(
                  key: const ValueKey('hands-free-revoke-continue'),
                  onPressed: _revokeHandsFreeContinue,
                  icon: const Icon(Icons.mic_off),
                  label: const Text('播完不再听'),
                ),
            ],
          ),
        const SizedBox(height: SpbSpacing.md),
        // 播报偏好放最后：设置页已有同一个开关，这里只做就地调整。
        Row(
          children: [
            Expanded(child: Text('发送后自动播报回复', style: textTheme.titleMedium)),
            Switch(
              key: const ValueKey('hands-free-tts'),
              value: _ttsEnabled,
              onChanged: _busy ? null : _setTtsEnabled,
            ),
          ],
        ),
        Text(
          '开启后，发送时会为目标群开启语音回复。关闭自动播报会保留群设置。',
          style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
        // 只想安静这一轮：不碰保存的偏好，避免一次性需求改写长期配置。
        if (_voiceReplyAutoPlay)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('hands-free-skip-tts-once'),
              onPressed: _revokeAutoplayThisRound,
              icon: const Icon(Icons.volume_off),
              label: const Text('本次不播报'),
            ),
          ),
        // 之前的回复：展开后作为**预览行进入上方对话流**（见
        // [_buildExchangeFlow]），这里只留展开/收起入口。
        if (_earlierReplies.isNotEmpty)
          TextButton.icon(
            key: const ValueKey('hands-free-reply-history'),
            onPressed: () =>
                setState(() => _historyExpanded = !_historyExpanded),
            icon: Icon(
              _historyExpanded ? Icons.expand_less : Icons.expand_more,
            ),
            label: Text('之前的回复（${_earlierReplies.length}）'),
          ),
      ],
    );
  }

  /// 除当前这条之外的回复（最近的在最前）。
  List<_HandsFreeReplyRecord> get _earlierReplies => _replyHistory
      .where(
        (r) =>
            r.accountId == (widget.submissionAccountId?.call() ?? '') &&
            r.requestId != (_selectedReply?.requestId ?? _voiceReplyRequestId),
      )
      .toList()
      .reversed
      .toList();

  /// 免手流程的诊断事件：只记**类别与固定码**，不记正文、草稿与回复内容。
  ///
  /// 这条链路有租约、决策、改写、TTS、续听、重输等大量分支，线上「说完没
  /// 反应」时无法复现就只能猜；写进 `SpbLog.recentLogs` 后可由「导出诊断日志」
  /// 带出（§6.125 §11.20）。
  /// 免手布局：状态、草稿、反馈三块，字号放大，按钮只留必要兜底。
  ///
  /// 复用同一个 [_controller]、[_continuousSession] 与提交门控；这里只换呈现，
  /// 不额外复制语音状态机。
  Widget _buildHandsFreeCard(ColorScheme scheme, {required bool fitContent}) {
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final voice = widget.voiceActivation;
    final pending = _continuousSession.pendingToken;
    final status = _handsFreeStatus(voice);
    final visual = _handsFreeStatusVisual(voice);
    final statusColor = _handsFreeStatusColor(visual.tone, scheme);
    final hint = _hint;
    final heard = _handsFreeHeard();
    // 草稿即「用户的下一条消息」：与对话流里的用户气泡同一套形态（右对齐、
    // `secondaryContainer`、无边框），不再是页面顶部一个带边框的大输入框。
    // 旧版用 `headlineMedium` + 空草稿占三行，在没回复时它就是首屏最大的
    // 一块，看起来像一个与对话无关的表单（§11.26）。
    //
    // 「暂停 / 继续」紧贴草稿：它作用在「这一句」上，与顶栏的采集总开关
    // 不是同一层级（§11.27）。
    final showPause = _continuousActive && !_handsFreeManaged;
    final paused =
        _continuousSession.phase == ContinuousVoicePhase.paused ||
        (voice?.continuousIdle ?? false);
    final draft = Row(
      key: _draftAnchorKey,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.secondaryContainer,
                  borderRadius: SpbRadius.bubbleAll,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: SpbSpacing.md,
                    vertical: SpbSpacing.sm,
                  ),
                  child: TextField(
                    key: const ValueKey('overlay-input'),
                    controller: _controller,
                    focusNode: _focusNode,
                    autofocus: widget.autofocus && !widget.autoStartVoice,
                    enabled: !_busy && !_fillBusy,
                    // 单行起、随内容长高：空草稿不再预先占三行。
                    minLines: 1,
                    maxLines: 8,
                    keyboardType: TextInputType.multiline,
                    style: textTheme.headlineSmall?.copyWith(
                      height: 1.35,
                      color: scheme.onSecondaryContainer,
                    ),
                    textAlignVertical: TextAlignVertical.top,
                    decoration: InputDecoration(
                      // 正在听的时候不再邀请打字：提示语和「正在听」互相矛盾。
                      hintText: _continuousActive ? null : '说一句话，或直接在这里输入',
                      hintStyle: textTheme.headlineSmall?.copyWith(
                        color: scheme.onSecondaryContainer.withValues(
                          alpha: 0.6,
                        ),
                      ),
                      border: InputBorder.none,
                      isDense: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (showPause) ...[
          const SizedBox(width: SpbSpacing.xs),
          IconButton.outlined(
            key: const ValueKey('overlay-continuous-pause'),
            onPressed: _toggleContinuousPause,
            tooltip: paused ? '继续' : '暂停',
            icon: Icon(
              paused ? Icons.play_circle_outline : Icons.pause_circle_outline,
            ),
          ),
        ],
      ],
    );

    // 触控下限由 [_withTouchTargets] 统一套在卡片外；横屏、键盘和大字体
    // 通过滚动保留操作入口。
    return DecoratedBox(
      decoration: BoxDecoration(color: scheme.surface),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(SpbSpacing.lg),
          child: _buildHandsFreeLayout(
            fitContent: fitContent,
            scrollable: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // 助手页顶栏：身份（服务端轮次解析）+ 麦克风状态 + 关闭。
                //
                // 旧版把状态与关闭挤在一行、没有身份：免手用户说完就走，
                // 看不到「谁在回答、回在哪个对话里」。
                AssistantHeader(
                  identity: _currentIdentity,
                  status: status,
                  statusIcon: visual.icon,
                  statusColor: statusColor,
                  listening: visual.tone == _HandsFreeTone.listening,
                  statusMaxLines: _showReplyActivityInHeader ? 1 : 2,
                  captureActive: _continuousActive,
                  onToggleCapture: _busy || _fillBusy
                      ? null
                      : (_continuousActive
                            ? () => _stopContinuousMode()
                            : _startContinuousMode),
                  onClose: _handleSystemBack,
                ),
                const SizedBox(height: SpbSpacing.md),
                // 对话流在草稿**之上**：免手流程的主回报是「听回复」，提交后
                // 草稿通常是空的（`8f8dbbe` 的「优先展示回复正文」）。
                if (_showExchangeFlow) ...[
                  _buildExchangeFlow(),
                  const SizedBox(height: SpbSpacing.md),
                ],
                draft,
                // 转写失败时给两条出口：「重试转写」重发同一段音频，
                // 「重说这一句」丢掉这段录音直接回到监听。只留前者的用户会
                // 在录音本身有问题（杂音、太轻、断续）时陷入反复重试的死路
                // （§6.125 §11.17）。
                if (voice?.canRetry ?? false)
                  Wrap(
                    spacing: SpbSpacing.sm,
                    runSpacing: SpbSpacing.xs,
                    children: [
                      TextButton.icon(
                        key: const ValueKey('hands-free-transcription-retry'),
                        onPressed: _busy || _fillBusy
                            ? null
                            : voice!.retryTranscription,
                        icon: const Icon(Icons.refresh),
                        label: const Text('重试转写'),
                      ),
                      TextButton.icon(
                        key: const ValueKey('hands-free-rerecord-utterance'),
                        onPressed: _busy || _fillBusy
                            ? null
                            : () => _discardTranscription(pending),
                        icon: const Icon(Icons.mic),
                        label: const Text('重说这一句'),
                      ),
                    ],
                  ),
                // 改写差异承载本轮反馈，必须跟草稿同一量级；本页只换字级，
                // 复用同一面板避免两套 diff 展示（§6.125 §11.14）。
                DefaultTextStyle.merge(
                  style: textTheme.titleLarge,
                  child: _buildEditPanel(),
                ),
                if (hint != null) ...[
                  const SizedBox(height: SpbSpacing.sm),
                  // 提示不再是一行漂在页面上的大字：给它图标、容器与一档
                  // 更小的字号，读起来是「一条系统提示」而不是又一块正文
                  // （§11.26）。图标不单独承担语义：颜色 + 图标 + 文字同时变。
                  _HandsFreeNotice(hint: hint),
                  // 三行以外的失败原因（服务端错误码、附件名清单）会被省略号
                  // 吃掉，而免手页恰恰不允许用户「凑近点看」。长错误给一个
                  // 展开入口，短错误不占位（§6.125 §11.16）。
                  if (hint.kind == HintKind.error &&
                      hint.text.characters.length > 40)
                    TextButton.icon(
                      key: const ValueKey('hands-free-feedback-detail'),
                      onPressed: () => _showHintDetail(hint.text),
                      icon: const Icon(Icons.unfold_more, size: 18),
                      label: const Text('查看完整提示'),
                    ),
                ],

                if (heard != null) ...[
                  const SizedBox(height: SpbSpacing.sm),
                  Text(
                    heard,
                    key: const ValueKey('hands-free-heard'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: SpbSpacing.md),
                _buildVoiceReplySection(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 免手页骨架：滚动区（状态 / 草稿 / 反馈 / 回复）+ 底部固定操作条。
  ///
  /// 操作条不能跟着内容漂移：回复正文、改写差异或长反馈会把「发送」挤出首屏，
  /// 免手场景每轮都得重新找目标（§6.125 §11.14）。贴合高度宿主（桌面悬浮窗）
  /// 没有额外空间，操作条仍跟在内容之后。
  Widget _buildHandsFreeLayout({
    required bool fitContent,
    required Widget scrollable,
  }) {
    final actions = _buildHandsFreeActions();
    if (fitContent) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          scrollable,
          const SizedBox(height: SpbSpacing.md),
          actions,
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: SingleChildScrollView(
            key: const ValueKey('hands-free-scroll'),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: scrollable,
          ),
        ),
        const SizedBox(height: SpbSpacing.sm),
        actions,
      ],
    );
  }

  /// 免手页固定操作条：只剩唯一主按钮「发送」与它的上下文。
  ///
  /// 采集开关（开始听 / 结束听写）在顶栏，暂停 / 继续在草稿旁，「跳过这句」
  /// 跟着拦住发送的那条提示——它们都不是「对草稿做什么」，没有理由挤在这里
  /// 稀释主按钮（§11.27）。播放控件留在回复区。
  Widget _buildHandsFreeActions() {
    final voice = widget.voiceActivation;
    final pending = _continuousSession.pendingToken;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (pending != null &&
            !_handsFreeManaged &&
            voice?.phase == VoiceActivationPhase.transcribing)
          _TranscriptionWait(
            key: ObjectKey(pending),
            onCancel: () => _discardTranscription(pending),
          )
        else if (_hint == null)
          if (_submitBlockedReason() case final reason?)
            Padding(
              padding: const EdgeInsets.only(bottom: SpbSpacing.xs),
              child: Text(
                reason,
                key: const ValueKey('hands-free-submit-gate'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        // 「跳过这句，继续听」紧跟拦住发送的那道门控，而不是混在按钮条里：
        // 它解的是「重输未完成」这一道门，用户看到原因就该看到出口。
        // 文案带上「继续听」是为了说清后果（只说「跳过这句」分不清丢什么），
        // 同时保留「跳过这句」这个已经能说的本地语音命令（§11.27）。
        if (_reentry.hasUnresolved)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('hands-free-skip-utterance'),
              onPressed: _busy || _fillBusy ? null : _skipUnresolvedUtterance,
              icon: const Icon(Icons.skip_next),
              label: const Text('跳过这句，继续听'),
            ),
          ),
        FilledButton.icon(
          key: const ValueKey('overlay-submit'),
          onPressed: _canSubmit && !_hasOversizedAttachment
              ? _handleSubmit
              : null,
          icon: const Icon(Icons.send),
          label: const Text('发送'),
        ),
      ],
    );
  }

  /// 发送门控原因；可发送时为 null。两种布局共用。
  ///
  /// 发送按钮禁用时点它没有任何反应，用户看不到「为什么不能发」。
  /// 这里只给非显然的原因（草稿为空、正在发送由状态行自己说明）。
  /// [continuousStatusVisible] 为 true 时跳过「连续听写状态行已经在说」的
  /// 几条原因。普通页把 `overlay-continuous-status` 渲染在语音工具条里，
  /// 那几句与门控行逐字相同时，窗口里会出现两行一样的字（且把窗口撑高）。
  /// 免手模式状态行：优先说明当前采集相位，其次才回落到提示。
  bool get _showReplyActivityInHeader =>
      _voiceReplyLoading &&
      (_voiceReplyHint == QuickCaptureReplyTask.thinkingStatus ||
          _voiceReplyHint == QuickCaptureReplyTask.executingStatus);

  String _handsFreeStatus(VoiceActivationController? voice) {
    if (_showReplyActivityInHeader) return _voiceReplyHint!;
    if (_handsFreeManaged) return _continuousStatus(voice);
    if (_busy) return '正在发送…';
    if (_fillBusy) return '正在生成…';
    if (_decideBusy) return '正在听懂这句话…';
    if (_editBusy) return '正在修改草稿…';
    if (voice?.phase == VoiceActivationPhase.transcribing) {
      return '正在转写，请稍候再说';
    }
    if (_handsFreeNotice != null) return _handsFreeNotice!;
    if (voice?.phase == VoiceActivationPhase.error) {
      return voice?.error ?? '语音采集失败，请重试';
    }
    if (_continuousActive) {
      if (_continuousSession.phase == ContinuousVoicePhase.paused ||
          (voice?.continuousIdle ?? false)) {
        return '已暂停（草稿已保留）';
      }
      if (voice?.phase == VoiceActivationPhase.starting) {
        return '正在打开麦克风…';
      }
      if (_continuousSession.isProcessing) return '正在处理上一句…';
      return voice?.phase == VoiceActivationPhase.recording
          ? '正在听，说完停一下'
          : '正在听，可以直接说话';
    }
    return '未开始采集';
  }

  /// 当前状态对应的图标与色调。
  ///
  /// 旧实现只看 `_continuousActive`，于是发送、等待、播放这些「麦克风已暂停」
  /// 的阶段也挂着声波图标，错误态也用正常主色渲染（§6.125 §11.14）。
  _HandsFreeStatusVisual _handsFreeStatusVisual(
    VoiceActivationController? voice,
  ) {
    if (_handsFreeManaged) {
      return switch (_handsFreeStage) {
        _HandsFreeStage.sending || _HandsFreeStage.waiting =>
          const _HandsFreeStatusVisual(_HandsFreeTone.busy, Icons.mic_off),
        _HandsFreeStage.playing => const _HandsFreeStatusVisual(
          _HandsFreeTone.playing,
          Icons.volume_up,
        ),
        _ => const _HandsFreeStatusVisual(_HandsFreeTone.listening, Icons.mic),
      };
    }
    if (_busy || _fillBusy || _decideBusy || _editBusy) {
      return const _HandsFreeStatusVisual(
        _HandsFreeTone.busy,
        Icons.hourglass_top,
      );
    }
    if (voice?.phase == VoiceActivationPhase.error) {
      return const _HandsFreeStatusVisual(
        _HandsFreeTone.error,
        Icons.error_outline,
      );
    }
    if (_continuousActive) {
      if (_continuousSession.phase == ContinuousVoicePhase.paused ||
          (voice?.continuousIdle ?? false)) {
        return const _HandsFreeStatusVisual(
          _HandsFreeTone.paused,
          Icons.mic_off,
        );
      }
      if (voice?.phase == VoiceActivationPhase.starting) {
        return const _HandsFreeStatusVisual(_HandsFreeTone.busy, Icons.mic);
      }
      if (_continuousSession.isProcessing ||
          voice?.phase == VoiceActivationPhase.transcribing ||
          voice?.phase == VoiceActivationPhase.review) {
        return const _HandsFreeStatusVisual(
          _HandsFreeTone.busy,
          Icons.hourglass_top,
        );
      }
      // 监听中用**麦克风**族图标：与 idle（`mic_none`）/ 暂停（`mic_off`）
      // 同一族，用户只需认一个形状。旧的声波图标不能表达「麦克风开着」。
      return const _HandsFreeStatusVisual(_HandsFreeTone.listening, Icons.mic);
    }
    if (voice?.phase == VoiceActivationPhase.transcribing) {
      return const _HandsFreeStatusVisual(
        _HandsFreeTone.busy,
        Icons.hourglass_top,
      );
    }
    return const _HandsFreeStatusVisual(_HandsFreeTone.idle, Icons.mic_none);
  }

  Color _handsFreeStatusColor(_HandsFreeTone tone, ColorScheme scheme) =>
      switch (tone) {
        _HandsFreeTone.listening || _HandsFreeTone.playing => scheme.primary,
        _HandsFreeTone.busy => scheme.tertiary,
        _HandsFreeTone.paused || _HandsFreeTone.idle => scheme.onSurfaceVariant,
        _HandsFreeTone.error => scheme.error,
      };

  /// 本轮听到的那句话；没有转写时不渲染空的「刚听到：」标签。
  /// 本轮听到的那句话；没有转写时不渲染空的「刚听到：」标签。
  String? _handsFreeHeard() {
    if (!_continuousActive) return null;
    final voice = widget.voiceActivation;
    final text = (voice?.transcript ?? _continuousSession.staged?.text ?? '')
        .trim();
    if (text.isEmpty) return null;
    return '刚听到：$text';
  }

  /// 记录一次「需要重说」，并给免手用户一个可辨的非视觉提示。
  ///
  /// 包装 [VoiceReentrySession.begin]：所有进入重输的路径都必须经过这里，
  /// 否则新的失败类型会静默进入「发送被禁用但没有任何提示」的状态。
}

/// 免手页的提示条：图标 + 文案 + 容器。
///
/// 提示旧版是一行裸的 `titleLarge` 彩色字：它既不像对话的一部分，也不像
/// 表单校验，看上去是另一块与上下文无关的大字。给图标、容器和一档更小
/// 的字号之后，它读作「一条系统提示」；语义靠图标 + 文字 + 颜色三重编码，
/// 不只靠颜色（色觉障碍用户也能分辨）。
class _HandsFreeNotice extends StatelessWidget {
  const _HandsFreeNotice({required this.hint});

  final Hint hint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (background, foreground, icon) = switch (hint.kind) {
      HintKind.error => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        Icons.error_outline,
      ),
      HintKind.warn => (
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
        Icons.warning_amber_outlined,
      ),
      HintKind.info => (
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
        Icons.info_outline,
      ),
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: SpbRadius.cardAll,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: SpbSpacing.sm,
          vertical: SpbSpacing.xs,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(icon, size: 20, color: foreground),
            ),
            const SizedBox(width: SpbSpacing.xs),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  hint.text,
                  key: const ValueKey('hands-free-feedback'),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: foreground,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HandsFreeStatusVisual {
  const _HandsFreeStatusVisual(this.tone, this.icon);

  final _HandsFreeTone tone;
  final IconData icon;
}

/// 每秒只更新等待行，避免反复构建回复正文或让读屏逐秒播报。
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
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final elapsed = _timer.tick;
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: SpbSpacing.sm,
        children: [
          Text(
            '${elapsed == 0 ? '正在转写…' : '转写已等 $elapsed 秒'}\n暂不接收下一句',
            semanticsLabel: '正在转写，暂不接收下一句',
            style: theme.textTheme.titleMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          TextButton(
            key: const ValueKey('hands-free-cancel-transcription'),
            onPressed: widget.onCancel,
            child: const Text('取消本句'),
          ),
        ],
      ),
    );
  }
}
