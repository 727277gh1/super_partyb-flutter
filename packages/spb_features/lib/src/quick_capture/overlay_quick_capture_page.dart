part of 'quick_capture_pages.dart';

/// 全局悬浮输入窗页面。
///
/// ## 用途
///
/// 一个置顶的紧凑输入框：用户按 `Alt+Space` 唤起，打一句话（可拖入文件），
/// 回车提交。由服务端决定这句话属于哪个对话——与 MQ inbound 同语义
/// （两者都没有对话 UI）。
///
/// ## 为什么走 enqueue 而不是 `/me/quick-capture`
///
/// `/me/quick-capture`（同步返回归属、**无附件**）是 enqueue 的功能子集。
/// 选 enqueue 的唯一理由是附件：附件的「落用户级暂存区 → 建 turn 时搬进
/// workspace」这条链路只存在于 MQ 渠道。纯文本提交用哪个都行，
/// 但为了行为一致（同一入口不应因有无附件而改变返回语义），本页**统一**走 enqueue。
///
/// 同步端点那条页面（原 `QuickCapturePage`）已随两端路由一起删除
/// （2026-12，无生产调用点），见 `docs/design-decisions/chat.md`。
///
/// ## 键盘约定
///
/// | 按键 | 行为 |
/// |---|---|
/// | `Enter` | 提交（Shift+Enter 换行） |
/// | `Esc` | 清空输入；已空时关窗 |
/// | `Ctrl+V` | 粘贴剪贴板中的图片/文件 |
///
/// `Esc` 的两段语义是有意的：悬浮窗最常见的误触是「按 Esc 想清掉刚打的字，
/// 结果窗关了」。空输入时才关窗让这个操作可预期。
///
/// 这些键只在**有物理键盘**的宿主上成立，故状态行是否展示它们由
/// [showKeyboardHints] 决定（桌面端开、移动端关）。
///
/// ## 离开的两条路径（语义不同，别合并）
///
/// | 路径 | 有草稿时 | 无草稿时 |
/// |---|---|---|
/// | 页面内「取消」/ `Esc` | **清空**草稿（再按一次才关） | 关窗 |
/// | 系统返回键 / 返回手势 | **弹框确认**丢弃 | 关窗 |
///
/// 为什么返回键不照搬 `Esc` 的两段语义：手机上返回手势是高频误触动作，
/// 「第一次返回只是清空」会让用户以为返回无效；而静默丢弃又会「白打一遍」。
/// 明确的「丢弃 / 继续编辑」二选一没有歧义。
///
/// ## 页面不导航
///
/// 投递是异步的（worker 消费后才建 turn），本页拿不到 groupId，故**不导航**。
/// 提交成功后清空输入并关窗（或保留窗口由上层决定），结果由主窗口订阅 SSE 呈现。

class OverlayQuickCapturePage extends QuickCaptureHost {
  const OverlayQuickCapturePage({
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
    super.loadTurns,
    super.loadVoiceReplyMedia,
    super.createVoiceReplyPlayer,
    super.screenAwake,
    super.agentNameOf,
  });

  @override
  State<OverlayQuickCapturePage> createState() =>
      _OverlayQuickCapturePageState();
}

class _OverlayQuickCapturePageState
    extends _QuickCaptureCore<OverlayQuickCapturePage> {
  @override
  bool get handsFree => false;

  @override
  Widget _buildContent(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    // ## 两种宿主、两种布局（见 [OverlayQuickCapturePage.onContentHeight]）
    //
    // 有回调 = 悬浮窗贴合模式：卡片高度就是内容高度，桌面端把窗口缩到
    // 同一高度，多余空间根本不存在。此时**不能**用 `Expanded`/`Spacer`
    // （外层滚动视图给的是**无界**高度，flex 子节点会直接抛），也不能让
    // 卡片铺满视口（那会让「内容高度」永远等于窗口高度，窗口再也缩不回去）。
    //
    // 无回调 = 全屏页面（移动端）：卡片铺满视口、按钮行贴底。
    if (widget.onContentHeight != null) {
      return Scaffold(
        // 贴合完成后窗口高度 == 卡片高度，这层背景看不见；贴合前的一两帧
        // 里窗口可能比内容高一点——用不透明底色而不是 transparent，
        // 否则会透出窗口的原生背景色（闪一下白/黑）。
        backgroundColor: scheme.surface,
        body: SingleChildScrollView(
          child: _ContentHeightReporter(
            onHeight: widget.onContentHeight!,
            child: _withTouchTargets(_buildCard(scheme, fitContent: true)),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: _withTouchTargets(_buildCard(scheme, fitContent: false)),
    );
  }

  /// 给 [child] 套上 48 dp 触控下限（见 [_kTouchTarget]）。
  ///
  /// ## 为什么在布局之外再包一层 `Theme`
  ///
  /// 触控下限是**两种布局共用**的约束，不是某个分支的属性：此前只有免手
  /// 分支设了它，同一个页面在手机上走普通布局时按钮仍是 Material 默认高度
  /// （约 40 dp）。套在卡片外后两个分支自动一致，将来新增分支也不会漏。
  ///
  /// `Theme` 不参与布局，故不影响 `onContentHeight` 上报的内容高度。
  /// 卡片（背景 + 边框 + 内边距 + 内容）。
  ///
  /// [fitContent] 决定卡片是否随内容长高：
  /// - true（悬浮窗）：`mainAxisSize.min`，高度 = 内容高度；
  /// - false（全屏页面）：铺满视口，按钮行用 `Expanded` 贴底。
  Widget _buildCard(ColorScheme scheme, {required bool fitContent}) {
    return DecoratedBox(
      // 拖拽悬停时整窗高亮：让用户确认「松手就会加进来」。
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border.all(
          color: _dragging ? scheme.primary : scheme.outlineVariant,
          width: _dragging ? 2 : 1,
        ),
        borderRadius: SpbRadius.bubbleAll,
      ),
      // 安全区**在卡片内**（而不是把整张卡片缩进）：全屏页面（移动端）
      // 要避开刘海与手势条，但卡片底色仍须铺满屏幕边缘——否则顶部/底部会
      // 露出下面那一页的内容。悬浮窗（桌面）没有 inset，等价空操作。
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(SpbSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: fitContent ? MainAxisSize.min : MainAxisSize.max,
            children: [
              if (widget.fillController != null && widget.fillMode != null)
                Row(
                  children: [
                    Checkbox(
                      key: const ValueKey('overlay-fill-mode'),
                      value: _fillMode,
                      onChanged: _busy || _fillBusy
                          ? null
                          : (value) {
                              widget.fillMode!.value = value ?? false;
                              setState(() => _hint = null);
                            },
                    ),
                    const Expanded(child: Text('生成并填入原输入框')),
                    const Tooltip(
                      message: 'Alt+Shift+Space 唤起；生成后粘贴正文，不自动发送',
                      child: Icon(Icons.keyboard_outlined, size: 18),
                    ),
                  ],
                ),
              if (_fillMode && widget.fillController!.status.isNotEmpty) ...[
                Text(widget.fillController!.status),
                const SizedBox(height: SpbSpacing.sm),
              ],
              if (_fillMode &&
                  widget.fillController!.reply != null &&
                  !widget.fillController!.inserted) ...[
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 160),
                  child: SingleChildScrollView(
                    child: SelectableText(widget.fillController!.reply!),
                  ),
                ),
                TextButton.icon(
                  key: const ValueKey('overlay-copy-reply'),
                  onPressed: () => Clipboard.setData(
                    ClipboardData(text: widget.fillController!.reply!),
                  ),
                  icon: const Icon(Icons.copy),
                  label: const Text('复制回复'),
                ),
              ],
              // ## 输入框必须是第一屏的第一个元素
              //
              // 悬浮窗按内容贴合高度、上限 480（`kOverlayMaxWindowHeight`）。
              // 语音控件在 `off` 相位下只有一行工具条，但一旦出现状态行、连续
              // 听写的暂停/撤销/状态、改写差异，就很容易把输入框挤到折叠线
              // 以下——按下 Alt+Space 想打字，却要先滚动。故语音与改写一律
              // 排在输入框**之后**。
              Focus(
                onKeyEvent: _onKey,
                child: TextField(
                  key: const ValueKey('overlay-input'),
                  controller: _controller,
                  focusNode: _focusNode,
                  autofocus: widget.autofocus,
                  enabled: !_busy && !_fillBusy,
                  // 多行 + 限高：输入长内容时最多长到 4 行，之后内部滚动。
                  minLines: 1,
                  maxLines: 4,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  decoration: InputDecoration(
                    hintText: _hintText,
                    prefixIcon: const Icon(Icons.bolt_outlined),
                    suffixIcon: _buildSuffixIcon(),
                  ),
                ),
              ),
              // 附件紧跟输入框：它们是同一条草稿的两个部分，也贴着「添加文件」
              // 那个按钮，不再跨过整块语音控件。
              if (_attachments.isNotEmpty) _buildAttachmentList(scheme),
              // 语音与改写工具条：输入框之后的第二屏内容。改写差异放在最前，
              // 因为它描述的就是上面那个框里的字被改成了什么。
              if (widget.voiceActivation != null) ...[
                _buildEditPanel(),
                if (widget.voiceActivation!.phase != VoiceActivationPhase.off)
                  VoiceActivationControls(controller: widget.voiceActivation!),
                Wrap(
                  spacing: SpbSpacing.sm,
                  children: [
                    if (widget.onOpenHandsFree != null && !_fillMode)
                      TextButton.icon(
                        key: const ValueKey('overlay-open-hands-free'),
                        onPressed: _busy || _fillBusy ? null : _openHandsFree,
                        icon: const Icon(Icons.headset_mic_outlined, size: 18),
                        label: const Text('开始免手对话'),
                      ),
                    // 命令入口常驻（即使未开启监听）：快捷入口本来就不需要唤醒词，
                    // 语音命令也一样。`VoiceActivationControls` 在 `off` 相位下不
                    // 展示，若把按钮挤在它里，没开监听时就永远找不到入口。
                    TextButton.icon(
                      key: const ValueKey('overlay-voice-command'),
                      onPressed: _busy || _fillBusy || _continuousActive
                          ? null
                          : (_commandMode
                                ? () => _exitCommandMode()
                                : _startCommandMode),
                      icon: Icon(
                        _commandMode
                            ? Icons.close
                            : Icons.record_voice_over_outlined,
                        size: 18,
                      ),
                      label: Text(_commandMode ? '退出命令模式' : '语音命令'),
                    ),
                    // 连续听写：默认关闭，显式点「连续听写」才开麦；命令模式与
                    // 连续听写互斥（两个入口抢同一个采集设备）。
                    TextButton.icon(
                      key: const ValueKey('overlay-continuous-voice'),
                      onPressed: _busy || _fillBusy
                          ? null
                          : (_continuousActive
                                ? () => _stopContinuousMode()
                                : (_commandMode ? null : _startContinuousMode)),
                      icon: Icon(
                        _continuousActive
                            ? Icons.stop_circle_outlined
                            : Icons.mic,
                        size: 18,
                      ),
                      label: Text(_continuousActive ? '结束连续听写' : '连续听写'),
                    ),
                  ],
                ),
                if (_continuousActive) ...[
                  TextButton.icon(
                    key: const ValueKey('overlay-continuous-pause'),
                    onPressed: _toggleContinuousPause,
                    icon: const Icon(Icons.pause_circle_outline, size: 18),
                    label: Text(
                      _continuousSession.phase == ContinuousVoicePhase.paused ||
                              (widget.voiceActivation?.continuousIdle ?? false)
                          ? '继续'
                          : '暂停',
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('overlay-continuous-undo'),
                    onPressed: _continuousSession.hasUndo
                        ? _undoVoiceAppend
                        : null,
                    icon: const Icon(Icons.undo, size: 18),
                    label: const Text('撤销上一句'),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: SpbSpacing.xs,
                    ),
                    child: Text(
                      _continuousStatus(widget.voiceActivation),
                      key: const ValueKey('overlay-continuous-status'),
                    ),
                  ),
                ],
                const SizedBox(height: SpbSpacing.sm),
              ],
              const SizedBox(height: SpbSpacing.sm),
              // 提示独立成行（见 [_buildHintRow]）：它此前挤在 footer 的 `Row` 里
              // 与「取消/发送」抢宽度，且不封顶——长错误换行会把按钮行顶高，
              // 而悬浮窗高度是贴合内容的，于是窗口跟着跳一下。
              _buildHintRow(),
              if (fitContent)
                _buildFooter(scheme)
              else
                // 全屏页面：按钮行贴底。
                //
                // 此前这里是 `Expanded(child: footer)` —— 直接把 footer 的
                // Row 撑满剩余高度，而 Row 默认垂直居中，于是「取消/发送」
                // 浮在屏幕正中、上下各一大片空白（与悬浮窗的空白同一根因，
                // 只是这里没有窗口可缩）。
                Expanded(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: _buildFooter(scheme),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 免手布局：状态、草稿、反馈三块，字号放大，按钮只留必要兜底。
  ///
  /// 复用同一个 [_controller]、[_continuousSession] 与提交门控；这里只换呈现，
  /// 不额外复制语音状态机。
  Widget _buildSuffixIcon() {
    if (_busy || _fillBusy) {
      return const Padding(
        padding: EdgeInsets.all(SpbSpacing.md),
        child: SizedBox(
          width: SpbSpacing.lg,
          height: SpbSpacing.lg,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    return IconButton(
      key: const ValueKey('overlay-attach'),
      // 不支持拖拽的平台不提「拖入」（见 [_hintText]）。
      tooltip: widget.dragDrop.isSupported ? '添加文件（也可直接拖入）' : '添加文件',
      // 原条件 `_canSubmit || !_busy ? _pickFiles : null` 恒为真（`!_busy` 时
      // 必然成立），等价于「只在 busy 时禁用」——而 busy 时这个按钮已经被
      // 上方的 spinner 替代了。真正需要禁用的是「生成并填入」模式（附件不参与）
      // 与初始附件导入在途（再选一批会和它在途的读取抢同一份状态）。
      onPressed: _fillMode || _loadingInitialFiles ? null : _pickFiles,
      icon: const Icon(Icons.attach_file, size: SpbSpacing.lg),
    );
  }

  Widget _buildAttachmentList(ColorScheme scheme) {
    final collapsed = _attachmentsCollapsed;
    final visible = collapsed
        ? kOverlayMaxVisibleAttachments
        : _attachments.length;
    final hidden = _attachments.length - visible;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SpbSpacing.sm),
      child: Wrap(
        spacing: SpbSpacing.sm,
        runSpacing: SpbSpacing.xs,
        children: [
          // 索引必须用**真实**下标（折叠时也是）：移除靠 removeAt(i)。
          for (var i = 0; i < visible; i++)
            _AttachmentChip(
              key: ValueKey('overlay-attachment-$i'),
              name: _attachments[i].displayName,
              size: _attachments[i].displaySize,
              invalid: _attachments[i].tooLarge || _attachments[i].size < 0,
              onRemove: _busy
                  ? null
                  : () => setState(() => _attachments.removeAt(i)),
            ),
          if (hidden > 0)
            _AttachmentOverflowChip(
              key: const ValueKey('overlay-attachment-more'),
              label: '+$hidden',
              tooltip: '展开其余 $hidden 个附件',
              icon: Icons.expand_more,
              onPressed: () => setState(() => _attachmentsExpanded = true),
            )
          else if (_attachments.length > kOverlayMaxVisibleAttachments)
            _AttachmentOverflowChip(
              key: const ValueKey('overlay-attachment-more'),
              label: '收起',
              tooltip: '收起附件列表',
              icon: Icons.expand_less,
              onPressed: () => setState(() => _attachmentsExpanded = false),
            ),
        ],
      ),
    );
  }

  /// 普通页的提示行：独占一行，不再和「取消/发送」抢同一个 `Row`。
  ///
  /// ## 为什么提示需要更大的字号与展开入口
  ///
  /// 悬浮窗里提示是「为什么发不出去」的**唯一**出口：窗口只有一行高、没有
  /// 日志页可查。`HintLine` 默认的 `bodySmall`（12 px）+ 一行 ellipsis 在
  /// 640 宽的窗里会被挤成一小截，用户看不出是网络失败还是附件超限。
  ///
  /// 两行封顶而不是不限行：窗口高度贴合内容（见 [onContentHeight]），
  /// 不封顶的错误文本会把窗口撑得很高；两行以外的内容走「详情」。
  Widget _buildHintRow() {
    final hint = _hint;
    if (hint == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: HintLine(
              key: const ValueKey('overlay-hint'),
              hint: hint,
              maxLines: 2,
              textStyle: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          // 与免手页同一条阈值（40 字）：短错误不占位，长错误才给展开入口。
          if (hint.text.characters.length > 40)
            TextButton(
              key: const ValueKey('overlay-hint-detail'),
              onPressed: () => _showHintDetail(hint.text),
              child: const Text('详情'),
            ),
        ],
      ),
    );
  }

  Widget _buildFooter(ColorScheme scheme) {
    final textTheme = Theme.of(context).textTheme;

    return Row(
      children: [
        Expanded(child: _buildStatusLine(scheme, textTheme)),
        const SizedBox(width: SpbSpacing.sm),
        TextButton(
          key: const ValueKey('overlay-cancel'),
          onPressed: _busy ? null : _handleCancel,
          child: Text(_fillBusy ? '停止等待' : '取消'),
        ),
        const SizedBox(width: SpbSpacing.xs),
        FilledButton.icon(
          key: const ValueKey('overlay-submit'),
          onPressed: _canSubmit && !_hasOversizedAttachment
              ? _handleSubmit
              : null,
          // 与免手页同一图标：同一个动作在两种布局下不该长得不一样。
          // 「生成并填入」不是发送，换成生成图标。
          icon: Icon(_fillMode ? Icons.auto_fix_high : Icons.send, size: 18),
          label: Text(_fillMode ? '生成并填入' : '发送'),
        ),
      ],
    );
  }

  Widget _buildStatusLine(ColorScheme scheme, TextTheme textTheme) {
    // 提示不在这里渲染（见 [_buildHintRow]）：它需要独占一行和更大的字号，
    // 与「取消/发送」共处一个 `Row` 时只剩 ellipsis 那么宽。

    // 命令模式优先于其他「无状态可显示」的兵底文案：用户此时最需要知道
    // 「现在说的是命令，不是正文」以及能说什么。
    if (_commandMode) {
      return Text(
        '命令模式：说“打开设置”“返回”“重录”“取消”',
        style: SpbType.listMeta(textTheme)?.copyWith(color: scheme.primary),
      );
    }

    final progress = _uploadProgress;
    if (progress != null && progress.$2 > 0 && progress.$1 < progress.$2) {
      return Text(
        '正在上传附件 ${progress.$1}/${progress.$2}…',
        style: SpbType.listMeta(textTheme)?.copyWith(color: scheme.primary),
      );
    }

    if (_dragging) {
      return Text(
        '松开即可添加文件',
        style: SpbType.listMeta(textTheme)?.copyWith(color: scheme.primary),
      );
    }

    // 发送门控原因：按钮禁用时点它没有任何反应，用户看不到「为什么不能发」。
    //
    // 与免手页同一条判据（[_submitBlockedReason]）。提示行已经说明原因时
    // 不重复——两行同一件事只会把窗口撑高。
    if (_hint == null) {
      if (_submitBlockedReason(continuousStatusVisible: _continuousActive)
          case final reason?) {
        return Text(
          reason,
          key: const ValueKey('overlay-submit-gate'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: SpbType.listMeta(textTheme)
              ?.copyWith(color: scheme.onSurfaceVariant),
        );
      }
    }

    // 无状态可显示时的兜底文案。
    //
    // 关掉时返回空占位（而不是删掉这段）：状态行还承担上传进度与拖拽提示，
    // 整块不能省——只省这一条键盘提示。
    if (!widget.showKeyboardHints) return const SizedBox.shrink();

    return Text(
      // 只写「Esc 清空」：Esc 是**两段**语义（见类文档的键盘约定），
      // 「再按一次关闭」由清空后的提示说明，不在这里写第二句。
      'Enter 提交 · Shift+Enter 换行 · Esc 清空',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: SpbType.listMeta(textTheme)
          ?.copyWith(color: scheme.onSurfaceVariant),
    );
  }
}

/// 待提交的附件（UI 层形态：名称 + 大小 + 惰性读取器）。
///
/// ## 为什么不直接用 [DroppedFile]
///
/// [DroppedFile] 的 `length()` 是异步且可能抛（文件在拖入后被删除）。
/// UI 需要在**加入列表时**就把大小拿到（显示「12.3 MB」并做上限预检），
/// 而不是等到提交。故这里在加入时读一次大小，之后列表渲染是纯同步的。
class _PendingAttachment {
  const _PendingAttachment({required this.file, required this.size});

  final DroppedFile file;

  /// 已知字节数。-1 表示读取失败（文件已不可用）。
  final int size;

  String get displayName => file.name;

  String get displaySize {
    if (size < 0) return '大小未知';
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  bool get tooLarge => size > kOverlayMaxAttachmentBytes;
}

/// 附件 chip（名称 + 大小 + 移除）。
/// 附件区的展开/收起入口（折叠时显示 `+N`）。
///
/// 与 [_AttachmentChip] 同视觉语言（圆角、主色、48 dp 命中区），但不带移除叉：
/// 它是个开关，不是一个文件。
class _AttachmentOverflowChip extends StatelessWidget {
  const _AttachmentOverflowChip({
    super.key,
    required this.label,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String label;
  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = scheme.onSurfaceVariant;

    // tooltip 只服务鼠标；读屏靠 Semantics 的 label（移动端无悬停）。
    return Semantics(
      button: true,
      label: tooltip,
      excludeSemantics: true,
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: color.withValues(alpha: 0.06),
          shape: RoundedRectangleBorder(
            side: BorderSide(color: color.withValues(alpha: 0.3)),
            borderRadius: SpbRadius.inputAll,
          ),
          child: InkWell(
            onTap: onPressed,
            borderRadius: SpbRadius.inputAll,
            // 48 dp 命中区，与附件 chip 的 ✕ 对齐。
            child: SizedBox(
              height: SpbSpacing.xxxl,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.sm),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: SpbSpacing.md, color: color),
                    const SizedBox(width: SpbSpacing.xxs),
                    Text(label, style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 附件 chip（名称 + 大小 + 移除）。
class _AttachmentChip extends StatelessWidget {
  const _AttachmentChip({
    super.key,
    required this.name,
    required this.size,
    required this.onRemove,
    this.invalid = false,
  });

  final String name;
  final String size;
  final VoidCallback? onRemove;

  /// 超限或不可读：用错误色标出，提示用户移除。
  final bool invalid;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = invalid ? scheme.error : scheme.primary;

    return Container(
      // 竖向内边距交给移除按钮的 48 dp 命中区去撑（见下），否则 chip 会变成
      // 48 + 2×4 = 56 高。
      padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.sm),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        border: Border.all(color: color.withValues(alpha: 0.4)),
        borderRadius: SpbRadius.inputAll,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            invalid ? Icons.error_outline : Icons.insert_drive_file_outlined,
            size: SpbSpacing.md,
            color: color,
          ),
          const SizedBox(width: SpbSpacing.xs),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 180),
            child: Text(
              name,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const SizedBox(width: SpbSpacing.xs),
          Text(
            size,
            style: SpbType.listMeta(Theme.of(context).textTheme)
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          if (onRemove != null) ...[
            const SizedBox(width: SpbSpacing.xs),
            // ## 为什么必须包 Semantics（issue #24）
            //
            // 这个按钮**没有任何可见文本**（只是一个 ✕ 图标），屏幕阅读器
            // 在它上面只会念出「按钮」——用户不知道移除的是哪个附件。
            //
            // `label` 带上文件名：一个 chip 一个节点，逐个念出来才分得清。
            // 不能用 `tooltip` 代替：移动端没有悬停，提示永远不会出现。
            Semantics(
              button: true,
              label: '移除附件 $name',
              child: InkWell(
                onTap: onRemove,
                // ## 命中区 48 dp，可见图标仍只有 16 dp
                //
                // 直接给图标包 `InkWell` 会让触控目标就是那个 16 dp 的叉：
                // 移动端几乎点不中，也低于 WCAG 2.5.8 的 24×24 下限。
                // 图标尺寸不变、由外层撑出命中区，视觉上仍是小叉。
                child: SizedBox(
                  width: SpbSpacing.xxxl,
                  height: SpbSpacing.xxxl,
                  child: Center(
                    child: Icon(Icons.close, size: SpbSpacing.md, color: color),
                  ),
                ),
              ),
            ),
          ] else
            // 提交中按钮会消失；留同尺寸占位，否则 chip 会从 48 高缩回 24，
            // 整个附件区在「点发送」那一刻跳一下。
            const SizedBox(width: SpbSpacing.xxxl, height: SpbSpacing.xxxl),
        ],
      ),
    );
  }
}

/// 把内容自然高度上报给宿主（桌面悬浮窗据此把窗口贴合内容）。
///
/// ## 为什么用布局通知，而不是在每个 setState 处手动上报
///
/// 内容高度会因很多事变化：打字换行、加/删附件 chip、提示行出现或消失、
/// 上传进度行出现、系统字体/DPI 变化……手动上报必然漏一处，而漏掉的表现是
/// 「窗口比内容矮，底部按钮被裁掉」或「窗口比内容高，卡片里又出现空白」。
/// 尺寸通知是布局的**结果**，只认「实际变了」。
class _ContentHeightReporter extends StatefulWidget {
  const _ContentHeightReporter({required this.onHeight, required this.child});

  final ValueChanged<double> onHeight;
  final Widget child;

  @override
  State<_ContentHeightReporter> createState() => _ContentHeightReporterState();
}

class _ContentHeightReporterState extends State<_ContentHeightReporter> {
  final _childKey = GlobalKey();

  /// 上一次上报的高度。
  ///
  /// 去重是**必需**的，不是优化：窗口高度被改后本子树会重新布局，若此时
  /// 再上报一次同样的高度，就形成「上报 → 改窗口 → 再上报」的循环。
  double? _lastReported;

  @override
  void initState() {
    super.initState();
    // 首帧必须自己上报一次：[SizeChangedLayoutNotifier] **明确不在首次布局
    // 派发通知**（见其文档），只靠它的话窗口永远不会贴合内容。
    // 这里的回调在首帧布局/绘制完成后才执行，此时读 RenderBox 是安全的。
    WidgetsBinding.instance.addPostFrameCallback((_) => _report());
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        // 通知是在 `performLayout` **里面**派发的（布局中途），故不能在这里
        // 直接上报（上层会据此改窗口尺寸/走平台通道）：延后到本帧结束后。
        WidgetsBinding.instance.addPostFrameCallback((_) => _report());
        return false;
      },
      child: SizeChangedLayoutNotifier(
        child: KeyedSubtree(key: _childKey, child: widget.child),
      ),
    );
  }

  void _report() {
    if (!mounted) return;
    final renderObject = _childKey.currentContext?.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return;
    final height = renderObject.size.height;
    // 高度为 0（子树还没布局 / 被折叠）时不上报：那会把窗口缩到下限。
    if (height <= 0) return;
    final last = _lastReported;
    if (last != null && (last - height).abs() < 0.5) return;
    _lastReported = height;
    widget.onHeight(height);
  }
}
