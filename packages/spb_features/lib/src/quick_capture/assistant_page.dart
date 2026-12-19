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
    final flow = _conversation();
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
    final canToggle =
        !_busy && !_fillBusy && !_continuousStarting && voice != null;
    final action = _handsFreeManaged
        ? (monitoring || protectedPlayback
              ? (playing ? '停播并关麦' : '关麦')
              : '无法开麦')
        : active
        ? (paused ? '继续' : '暂停')
        : '开始听';
    final status = _captureStatus(voice, paused: paused);
    final icon = _handsFreeManaged
        ? (monitoring ? Icons.mic : Icons.mic_off)
        : error
        ? Icons.error_outline
        : !active
        ? Icons.mic_none
        : paused
        ? Icons.mic_off
        : Icons.mic;
    return AssistantHeader(
      compact: compact,
      identity: _currentIdentity,
      avatarMood: _avatarMood,
      avatarReaction: _avatarReaction,
      avatarLevel: widget.voiceActivation?.inputLevel,
      onAvatarTap: _showAgentInfo,
      status: status,
      statusIcon: icon,
      statusColor: error
          ? scheme.error
          : icon == Icons.mic
          ? scheme.primary
          : scheme.onSurfaceVariant,
      action: action,
      onToggleCapture:
          !canToggle || (_handsFreeManaged && !monitoring && !protectedPlayback)
          ? null
          : () {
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
            },
      onEndCapture: active && canToggle ? () => _stopContinuousMode() : null,
      onExpand: widget.onExpand,
      onClose: _handleSystemBack,
    );
  }

  String _captureStatus(
    VoiceActivationController? voice, {
    required bool paused,
  }) {
    if (_handsFreeManaged) {
      if (voice?.monitoringReply != true) {
        if (_roundMonitoring &&
            voice?.muteDuringPlayback == true &&
            voice?.replySuspended == true) {
          return _handsFreeStage == ReplyPlaybackStage.playing
              ? '播报时已关麦，请用按钮跳过或停止'
              : '等待回复，麦克风已关闭';
        }
        return '麦克风未开启';
      }
      return switch (_handsFreeStage) {
        ReplyPlaybackStage.playing => '只听口令：“跳过”或“停止”',
        ReplyPlaybackStage.waiting => _handsFreeNotice ?? '只听口令：“算了”',
        _ => '麦克风已开启，暂不接收下一句',
      };
    }
    if (_handsFreeNotice != null) return _handsFreeNotice!;
    if (voice?.phase == VoiceActivationPhase.error) {
      return voice?.canRetry == true ? '转写失败' : voice?.error ?? '麦克风未开启';
    }
    if (!_continuousActive) return '麦克风未开启';
    if (paused) return '已暂停（草稿已保留）';
    if (_continuousStarting || voice?.phase == VoiceActivationPhase.starting) {
      return '正在打开麦克风…';
    }
    if (_continuousSession.isProcessing ||
        _decideBusy ||
        _editBusy ||
        voice?.phase == VoiceActivationPhase.transcribing) {
      return '暂不接收下一句';
    }
    return voice?.phase == VoiceActivationPhase.recording
        ? '正在听，说完停一下'
        : '正在听，可以直接说话';
  }

  Widget _composer(int lines, {required bool compact}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // 桌面端有物理键盘：进入助手页就聚焦输入框（可直接打字 + Enter 提交）。
    // 移动端自动开麦时不抢焦点，否则软键盘会盖住语音界面（§6.125 §11.32）。
    final desktop = SpbTheme.isDesktopTheme(theme);
    final expanded = _composerExpanded;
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
      ] else if (gate != null &&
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
              icon: const Icon(Icons.mic),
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

  Widget _conversation() {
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
    final waitingLabel =
        _currentReply.progress ??
        (_currentReply.text.isEmpty
            ? '正在想…'
            : _currentReply.textComplete
            ? '等待语音…'
            : '仍在生成回复…');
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
              onStop: _stopWaitingFromUi,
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
            onStop: _stopWaitingFromUi,
            onMute: _currentReply.autoPlay && !_hasPlayer
                ? _revokeAutoplayThisRound
                : null,
          ),
        if (status != null || tts != AssistantTtsState.hidden)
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
              icon: const Icon(Icons.volume_off_outlined),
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
