import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';
import 'package:spb_ui/spb_ui.dart';

import '../chat/agent_media_preview.dart';
import '../settings/voice_activation_settings.dart';
import 'assistant_presence.dart';
import 'assistant_view.dart';
import 'capture_attachments.dart';
import 'capture_submission.dart';
import 'continuous_capture_session.dart';
import 'current_reply_session.dart';
import 'voice_command.dart';
import 'voice_draft_edit_panel.dart';

export 'capture_attachments.dart'
    show kOverlayMaxAttachmentBytes, kOverlayMaxVisibleAttachments;
export 'capture_submission.dart' show OverlaySubmit;

part 'voice_cue_delivery.dart';
part 'overlay_quick_capture_page.dart';
part 'assistant_page.dart';
part 'assistant_sheets.dart';

/// 连续语音决策回调（真实端点 `POST /api/voice/decisions`）。
///
/// null 表示宿主没有接入决策端点：连续听写退化为 V1 的直接追加，候选与
/// 发送资格都不生效（旧宿主/旧测试保持原行为）。
typedef VoiceDecide = Future<VoiceDecisionResponse> Function(
  VoiceDecisionRequest request,
);

/// 草稿改写回调（真实端点 `POST /api/voice/draft-edits`）。
/// null 表示宿主未接入改写：采纳 edit 候选只解决候选，不改写草稿。
typedef VoiceDraftEdit = Future<VoiceDraftEditResponse> Function(
  VoiceDraftEditRequest request,
);

/// 可取消版决策回调：装配层把 [CancelSignal] 桥到真实 HTTP 取消令牌。
///
/// 页面在离页/停止连续听写/切账号/手动改稿时取消在途请求；只有接上它，
/// 「取消」才真的中止网络请求，而不只是把迟到的结果丢掉。
typedef VoiceDecideCancellable = Future<VoiceDecisionResponse> Function(
  VoiceDecisionRequest request,
  CancelSignal signal,
);

/// 可取消版改写回调（同 [VoiceDecideCancellable] 的契约）。
typedef VoiceDraftEditCancellable = Future<VoiceDraftEditResponse> Function(
  VoiceDraftEditRequest request,
  CancelSignal signal,
);

/// 读取某个 group 最近的几轮对话（旧 → 新）。
typedef HandsFreeTurnsLoader = Future<List<HandsFreeTurn>> Function(
  String groupId,
);

/// 读取当前助手的安全配置（只读；不展示 provider_config / env / 提示词）。
typedef HandsFreeAgentLoader = Future<Agent?> Function(String agentId);

abstract class QuickCaptureHost extends StatefulWidget {
  const QuickCaptureHost({
    super.key,
    required this.submit,
    this.dragDrop = const NoopDragDropCapability(),
    this.onContentHeight,
    this.onClose,
    this.hintText,
    this.autofocus = true,
    this.showKeyboardHints = false,
    this.autoStartVoice = false,
    this.initialText = '',
    this.initialFiles = const [],
    this.initialError,
    this.voiceActivation,
    this.voiceDecide,
    this.voiceEdit,
    this.voiceDecideCancellable,
    this.voiceEditCancellable,
    this.commandIntent,
    this.handsFreeWakeIntent,
    this.onOpenSettings,
    this.onOpenHandsFree,
    this.settingsDiscardsDraft = true,
    this.fillController,
    this.fillMode,
    this.submissionStore,
    this.submissionAccountId,
    this.submissionSessionId,
    this.submissionActive,
    this.voiceSendSettings,
    this.voiceprintEvidence,
    this.handsFreeTtsEnabled = false,
    this.onHandsFreeTtsChanged,
    this.handsFreeStatusTtsEnabled = false,
    this.onHandsFreeStatusTtsChanged,
    this.handsFreeDeliveryMode,
    this.onHandsFreeDeliveryModeChanged,
    this.systemTts,
    this.createVoiceReply,
    this.loadTurns,
    this.loadVoiceReplyMedia,
    this.createVoiceReplyPlayer,
    this.screenAwake,
    this.agentNameOf,
  });

  /// 桌面端可选的“生成并填入”能力；移动端不装配。
  final QuickCaptureFillController? fillController;
  final ValueNotifier<bool>? fillMode;
  final VoiceActivationController? voiceActivation;

  /// 连续语音决策回调；null 时连续听写按 V1 直接追加。
  final VoiceDecide? voiceDecide;

  /// 草稿改写回调；null 时 edit 候选只解决候选、不改写。
  final VoiceDraftEdit? voiceEdit;

  /// 可取消版决策/改写回调（可选）。提供时优先使用；未提供时行为与旧版一致。
  final VoiceDecideCancellable? voiceDecideCancellable;
  final VoiceDraftEditCancellable? voiceEditCancellable;

  /// 宿主投递「请开始一条语音命令」的通道（快捷方式 / 桌面小组件用）。
  ///
  /// ## 为什么快捷入口必须经过本页
  ///
  /// 命令模式是**页面**的状态：哪一帧显示什么提示、结束后草稿怎么办、哪条
  /// 转写算命令。若宿主直接调控制器开麦，录的是「命令」而界面按听写渲染，
  /// 用户说的一句「打开设置」会被当成正文追加（既没执行，也是伪造内容）。
  /// 故快捷入口只投递意图，由本页统一开麦、渲染与收尾。
  final VoiceCommandIntent? commandIntent;

  /// 唤醒词命中后可消费的连续输入接管请求；只由免手宿主注入。
  final HandsFreeWakeIntent? handsFreeWakeIntent;

  /// 打开设置页。null 表示本宿主没有设置页可达（如临时分享 engine）。
  ///
  /// ## 为什么导航回调由宿主注入，而不是页面自己 `context.go('/settings')`
  ///
  /// 两端到设置页的方式不同（桌面端单窗口替换路由并把窗口从悬浮形态还原；
  /// 移动端在栈上压一层），而这层差别属于装配层。`spb_features` 不依赖
  /// `GoRouter` 也不认路由常量，页面只表达意图「用户要去设置」。
  final Future<void> Function()? onOpenSettings;

  /// 直接切到免手路由，不修改唤醒落点。旧页的草稿保护由本页负责。
  final VoidCallback? onOpenHandsFree;

  /// 打开设置是否会让本页（以及其中的草稿）消失。
  ///
  /// ## 为什么默认是 `true`（会丢）
  ///
  /// 默认值必须是**安全**的那一侧：宿主忘了声明时，页面会先弹「丢弃这次的
  /// 输入？」确认框，用户至少有机会取消；反过来（默认 `false`）在单窗口
  /// 宿主上就会静默吞掉刚打的字，而那正是本页最不可接受的失败。
  ///
  /// 移动端压栈打开设置、本页仍在栈上，故显式传 `false`。
  final bool settingsDiscardsDraft;

  final String initialText;
  final List<DroppedFile> initialFiles;
  final String? initialError;

  /// 提交实现。生产传 `QuickCaptureEnqueueUseCase.submit` 的适配闭包。
  final OverlaySubmit submit;

  /// app 级事务表：跨页面重建保留固定请求键与受理状态。
  final SubmissionAttemptStore? submissionStore;

  /// 当前账号（同步读取）；变化后不得发出旧账号的 enqueue。
  final String Function()? submissionAccountId;

  /// 采集会话 id；仅记录在事务中，跨页面重建不换键。
  final String Function()? submissionSessionId;

  /// 宿主是否在前台；false 时尚未发出的 enqueue 必须再等一次。
  final bool Function()? submissionActive;

  /// 显式启用语音发送确认；null/未启用时「发送」只是正文。
  final VoiceSendSettings? voiceSendSettings;

  /// 声纹过滤证据；未接入时返回未知，绝不伪造 matched。
  final VoiceprintEvidence Function()? voiceprintEvidence;

  /// 免手页发送后是否自动播放该群回复的 TTS 语音。
  final bool handsFreeTtsEnabled;

  /// 切换自动播报偏好；null 表示宿主不提供持久化入口。
  final ValueChanged<bool>? onHandsFreeTtsChanged;

  /// 助手页状态提示是否用**系统 TTS**念出来（默认关闭）。
  ///
  /// 只播报发送、回复、重说及输入异常等固定状态文案，不朗读回复正文、
  /// 草稿、错误详情或任何服务端文本；与 [handsFreeTtsEnabled]（服务端合成
  /// 的回复语音，占媒体租约）是两条独立通道（§6.125 §11.41）。
  final bool handsFreeStatusTtsEnabled;

  /// 助手页上次使用的交付形态（语音/文字，§11.46）；null 表示偏好还没加载。
  /// 只影响展示，不改变语音会话、发送资格、自动播报或麦克风状态。
  final VoiceHandsFreeDeliveryMode? handsFreeDeliveryMode;

  /// 用户切换交付形态时回调；宿主负责按账号持久化。
  final ValueChanged<VoiceHandsFreeDeliveryMode>?
  onHandsFreeDeliveryModeChanged;

  /// 切换状态提示语音偏好；null 表示宿主不提供持久化入口。
  final ValueChanged<bool>? onHandsFreeStatusTtsChanged;

  /// 系统 TTS 能力；null 表示宿主未接入，提示只走触觉/提示音/读屏。
  final SystemTts? systemTts;

  /// 每次自动播报创建一个等待器；null 表示宿主没有接入回复语音。
  final QuickCaptureVoiceReply Function()? createVoiceReply;

  /// 读取某个 group 最近的几轮（助手页的「更早的对话」）。
  ///
  /// ## 为什么历史要读 group 而不是页面自己存
  ///
  /// 助手页没有自己的会话：内容是 group 的 turn，页面只是它的视图（§11.29）。
  /// 页面自己攒一份回复列表，等于维护第二份会漂移的真相——切账号、换设备、
  /// 从别的入口发同一句话，看到的历史都对不上。
  ///
  /// null 表示宿主没有接入历史源：助手页不显示历史入口（旧实现是页面自建的
  /// 6 条内存环，已在 §11.29 移除）。
  final HandsFreeTurnsLoader? loadTurns;

  /// 播放 TTS 文件所需的鉴权下载与播放器工厂。
  final LoadAgentMedia? loadVoiceReplyMedia;
  final MediaPlaybackFactory? createVoiceReplyPlayer;

  /// 免手页活跃期间的屏幕常亮；null 表示宿主不提供该能力。
  final ScreenAwake? screenAwake;

  /// `agent_id` → 展示名（服务端 group 列表不带 agent 名，名称表在装配层）。
  ///
  /// ## 为什么是注入而不是页面自己查
  ///
  /// 名称表是装配层的缓存（`agentNamesProvider`），`spb_features` 不依赖 DI
  /// 容器（§6.3）。未注入时助手页显示「助手」而不显示裸 id：把 `ag_xxx`
  /// 摆到用户面前比不显示名字更糟。
  ///
  /// ## 为什么只在轮次绑定后才有值
  ///
  /// 无归属入口在提交前没有 group（§6.7），agent 由服务端分类链判定；
  /// 本页只展示**已确定**的身份，不拿「上次落点」冒充当前对话。
  final String? Function(String agentId)? agentNameOf;

  /// 拖拽能力（移动端注入 [NoopDragDropCapability]）。
  ///
  /// 本页用 `isSupported` 决定**提示文案**：不支持的平台不说「可拖入文件」。
  /// 这不是纯文案问题——手机上写着「可拖入文件」而实际上没有拖拽，用户会
  /// 试着拖、发现没反应，然后不知道该点哪里。附件功能本身两条路径都可用
  /// （拖拽 / 文件选择按钮），所以只是提示需要跟着能力走。
  final DragDropCapability dragDrop;

  /// 关闭窗口的回调（Esc 空输入、提交成功后）。
  final VoidCallback? onClose;

  /// 输入框提示语。null 表示按平台能力自动选（支持拖拽时提到拖入）。
  final String? hintText;

  /// 是否自动聚焦。悬浮窗应自动聚焦（唤起即可打字）。
  final bool autofocus;

  /// 进入页面后自动开启连续听写；仅在助手页（[AssistantPage]）且已注入语音控制器时生效。
  ///
  /// 唤醒进入免手页时使用；用户显式从普通入口打开时保持关闭，避免未经
  /// 同意就占用麦克风。
  final bool autoStartVoice;

  /// 状态行是否显示物理键盘的快捷键说明（默认**不显示**）。
  ///
  /// ## 为什么默认关，且必须由接线方显式打开
  ///
  /// 这段文案是「Enter 提交 · Shift+Enter 换行 · Esc 清空」——手机上**没有
  /// 这些键**，写出来只会让用户去找 Esc。而「有没有键盘」不是平台能力能问出来
  /// 的（`HardwareKeyboard` 只在按键事件里可见，没有「是否接了外接键盘」这种
  /// 查询），故按宿主显式注入：桌面悬浮窗传 true，全屏页（移动端）不传。
  ///
  /// 与 [onContentHeight] 同一类**有意差异**（`tools/check_wiring_parity.sh`
  /// 不覆盖本页）：它们都是「同一个页面被两种宿主复用」时的差异点。
  final bool showKeyboardHints;

  /// 内容自然高度变化回调（逻辑像素）。
  ///
  /// ## 为什么有这个回调（桌面悬浮窗贴合窗口高度）
  ///
  /// 悬浮窗的高度不能再按最坏情况（附件 chip + 四行输入）写死——那会在
  /// 默认状态（一行输入）下留出一大片空白（2026-11 报障「快捷对话窗口
  /// 为什么有一大片空白」）。内容高度只有页面自己知道，故在布局后上报，
  /// 宿主（桌面端）据此把窗口高度贴合到内容高度
  /// （见 `OverlayWindowController.fitOverlayContentHeight`）。
  ///
  /// ## 隐含的布局约定（不要把回调和布局拆开）
  ///
  /// 本回调**非空**意味着宿主会贴合窗口，页面随之切换到「卡片高度 = 内容
  /// 高度」的布局（内容超出上限时滚动，不引入 `Expanded`/`Spacer`）；
  /// **为空**则按全屏页面布局（卡片铺满视口、按钮行贴底）。两端接线差异
  /// 由此而来：桌面端传、移动端不传——移动端没有窗口尺寸可贴合，这是
  /// **有意差异**（`tools/check_wiring_parity.sh` 不覆盖本页）。
  final ValueChanged<double>? onContentHeight;
}

/// 两个无归属入口页面（快速输入窗 / 个人助手）共用的状态机。
///
/// ## 为什么是共享基类而不是两个 State 各自实现
///
/// 提交管线、连续听写会话、语音决策与重输门控、回复流与 TTS 播放、播报监听
/// 与半双工续听——这些在两页是**同一套状态机**。拆页的判据是「呈现不同」，
/// 不是「逻辑复制两份」：复制之后同一个发送门控迟早会在两页漂移成两套行为
/// （§6.125 §11.16 的教训）。
///
/// 两页各自实现的两件事：[handsFree]（决定若干分支的形态）与
/// [_buildContent]（页面外壳与滚动容器）。
///
/// ## 已经拆出去的部分
///
/// 声音交付（固定提示、语音动作确认、思考/工具期限频进展、系统 TTS 外放
/// 窗口）在 `_VoiceCueDelivery`（`voice_cue_delivery.dart`）：它只回答「该不该
/// 出声、念哪句固定短句」，通过一组抽象接口读本类状态（§6.125 §11.48）。
///
/// ## 还没拆干净的部分
///
/// 附件、生成并填入、窗口贴合高度、键盘快捷键提示仍属于本类——它们是
/// 快速输入窗的能力，但被共用字段（`_attachments`、`_fillBusy` 等）牵着。
/// 挪走它们要连带改提交与门控的取值路径，留作下一步。
abstract class _QuickCaptureCore<T extends QuickCaptureHost> extends State<T>
    with WidgetsBindingObserver, _VoiceCueDelivery<T> {
  /// 本页是否为个人助手页（免手形态）。
  @override
  bool get handsFree;

  /// 页面外壳：Scaffold + 贴合高度 / 全屏两种布局 + 页面自己的卡片。
  Widget _buildContent(BuildContext context);

  final _controller = TextEditingController();
  final _focusNode = FocusNode();

  final _attachments = CaptureAttachments();
  bool get _hasOversizedAttachment => _attachments.hasInvalid;

  final _submission = CaptureSubmission();
  bool get _busy => _submission.busy;
  (int, int)? get _uploadProgress => _submission.progress;
  bool _dragging = false;

  /// 一次性提示（提交结果）。null 表示无提示。
  ///
  /// 用内联提示而非 SnackBar：本窗口很矮，SnackBar 会盖住输入框，且它带自动
  /// 消失计时（widget test 里需要 pumpAndSettle 等待，容易引入时序脆弱性）。
  Hint? _hint;

  /// 本地可见动作等待用户从多个候选里选一个（下一句补全）。
  VoiceActionPending? _pendingVoiceAction;

  /// 危险页面动作等待用户明确确认（下一句说确认才执行）。
  VoiceActionConfirmationPending? _pendingVoiceConfirmation;

  /// 最近一次语音动作的解析来源与结果，供界面区分「本地命中/远端命中」。
  String? _localVoiceParseNotice;

  /// 是否处于**一次性**语音命令模式。
  ///
  /// ## 为什么必须有这个开关（而不是看文本里有没有「打开设置」）
  ///
  /// 唤醒词默认是听写：用户说「打开设置并把标题改成…」时，这句话是正文。
  /// 若把命令识别放在听写路径上，任何包含命令词的句子都会被当成命令，那是
  /// 不可接受的误判（且不可撤销）。所以命令只在用户**显式**进入本模式后才被
  /// 识别，且只处理一条：执行完成即退出（见 `_dispatchVoiceCommand`）。
  bool _commandMode = false;

  /// 命令模式的采集是否**已经真的开始过**（离开 `off` 至少一次）。
  ///
  /// ## 为什么要单独记这个（不能只看 `phase == off`）
  ///
  /// `_startCommandMode` 里开麦是异步的，`off` 是它的起点；只按 `off` 判断
  /// 「采集结束了」会在开麦前的帧上误退模式。反过来，录音自然结束（无语音、
  /// 太短、切后台、设备中断）时相位也是 `off`，不退出的话界面会一直宣称
  /// 「正在听…」，而麦克风早已关闭——用户对着空气说话，这是最坏的失败。
  /// 故用「见过 active 相位」作为已开始的证据，再按 `off` 判结束。
  bool _commandArmed = false;

  late final ContinuousCaptureSession _capture;
  ContinuousVoiceSession get _continuousSession => _capture.draft;
  VoiceDecisionSession get _decisionSession => _capture.edits.decisions;
  VoiceDraftEditSession get _editSession => _capture.edits;
  VoiceDecisionFlow get _decisions => _capture.decisions;
  VoiceDraftEditController get _draftEditor => _capture.editor;

  bool get _editBusy => _draftEditor.isBusy;

  /// 免手页自动播报：偏好、等待器与已取到的语音分段。
  /// 免手页自动播报：偏好、等待器与已取到的语音分段。
  @override
  bool get _ttsEnabled => widget.handsFreeTtsEnabled;
  @override
  late final _currentReply = CurrentReplySession(logEnabled: handsFree);
  ReplyPlaybackController get _replyPlayback => _currentReply.playback;
  @override
  ReplyPlaybackStage get _handsFreeStage => _replyPlayback.stage;
  int get _handsFreeRound => _replyPlayback.round;
  bool get _roundMonitoring => _replyPlayback.monitoring;
  int get _handsFreeLeaseRevision => _replyPlayback.leaseRevision;
  String? _handsFreeNotice;

  bool get _listeningPaused => _capture.listeningPaused;

  bool get _handsFreeManaged =>
      handsFree && _handsFreeStage != ReplyPlaybackStage.idle;

  void _invalidateHandsFree() {
    _replyPlayback.invalidate();
    _handsFreeNotice = null;
    _stopReplyCueWindow();
  }

  @override
  bool _replyRoundCurrent(int round, String account, int activity) =>
      mounted &&
      _pageActive &&
      round == _handsFreeRound &&
      activity == _pageActivityEpoch &&
      account == (widget.submissionAccountId?.call() ?? '');

  Future<bool> _prepareReplyPlayback(
    int round,
    String account,
    int activity,
  ) async {
    if (!_replyRoundCurrent(round, account, activity)) return false;
    // 回复音频要出声了：先把状态提示语音停掉，不让两个通道抢音频焦点。
    _stopStatusTts();
    if (!_roundMonitoring) {
      // 本轮没有命令监听（用户提前暂停过，或监听没开起来）：不替用户开麦。
      setState(() {
        _replyPlayback.play();
        _handsFreeNotice = null;
      });
      return true;
    }
    final voice = widget.voiceActivation;
    try {
      if (voice != null && !voice.loaded) {
        await voice.initialize();
        if (!_replyRoundCurrent(round, account, activity)) return false;
      }
      if (voice?.muteDuringPlayback == true) {
        // 先确认关麦再出声。重播和切段会重复调用，已有的悬挂租约不重复关闭。
        if (voice!.monitoringReply || !voice.replySuspended) {
          await voice.suspendForReply();
        }
      } else {
        await voice?.monitorDuringReply(
          onLocalCommand: _consumeLocalCommand,
          onIgnoredUtterance: _onReplyUtteranceIgnored,
        );
      }
    } catch (_) {
      // 监听启动/关麦失败不能宣称已边播边听；保留明确恢复入口。
      if (_replyRoundCurrent(round, account, activity)) {
        _pauseReplyLoop(
          voice?.muteDuringPlayback == true ? '无法确认麦克风已关闭，已取消播报' : '无法开启播报监听',
        );
      }
      return false;
    }
    if (!_replyRoundCurrent(round, account, activity)) return false;
    setState(() {
      _replyPlayback.play();
      _handsFreeNotice = null;
    });
    return true;
  }

  void _pauseReplyLoop(String message) {
    // 停播后 600 ms 内的收句按回声尾丢弃（§6.123）：先取状态再撤销本轮。
    final wasPlaying = _isReplyPlaying;
    _invalidateHandsFree();
    _stopStatusTts();
    _currentReply.stopPlayback();
    _onPresentationChanged();
    _capture.detach();
    unawaited(widget.voiceActivation?.stopReplyMonitoring());
    if (wasPlaying) widget.voiceActivation?.noteReplyPlaybackEnded();
    _setPlaybackHint(message);
    _handsFreeNotice = '麦克风未开启';
    unawaited(
      _voiceReplyPlayerControl.stop().catchError((Object _) {
        // 已撤销本轮续听；停止失败保留显式恢复入口，不能再自动开麦。
      }),
    );
    if (mounted) setState(() {});
  }

  /// 跳过剩余播放，然后按本轮提交时的监听意愿收尾。
  ///
  /// 只停音频、不撤销续听：`_settleReplyRound` 已经做了「停播放 → 核对账号/
  /// 页面/设备 → 按继续意愿恢复」，这里不重复那套资格检查。
  void _skipReplyPlayback() {
    if (!_handsFreeManaged) return;
    _logHandsFree('跳过播放');
    _stopStatusTts();
    _onHandsFreeAvatarReaction(AssistantAvatarReactionType.skip);
    setState(() => _setPlaybackHint('已跳过剩余播放'));
    unawaited(
      _settleReplyRound(
        _handsFreeRound,
        widget.submissionAccountId?.call() ?? '',
        _pageActivityEpoch,
      ),
    );
  }

  /// 「停止」口令与顶栏暂停监听同一条路：停播、关麦、留出口。
  ///
  /// 与「跳过」（[_skipReplyPlayback]）分开：跳过是「这段不用听了，接着听」，
  /// 停止是「别播了，也别听了」，后者是免手场景里唯一的语音隐私出口
  /// （§11.30）。
  void _stopReplyPlaybackAndListen() {
    if (!_handsFreeManaged) return;
    _logHandsFree('停止播报并暂停监听');
    _stopStatusTts();
    _onHandsFreeAvatarReaction(AssistantAvatarReactionType.stop);
    _capture.suppressListening();
    _pauseReplyLoop('已停止播报，暂停监听');
  }

  // 正文已到且本轮无需出声时，TTS 只负责补齐可重播的音频。
  // 正文已到且本轮无需出声时，TTS 只负责补齐可重播的音频。
  void _settleSilentReplyIfReady() {
    if (_handsFreeStage == ReplyPlaybackStage.waiting &&
        !_currentReply.autoPlay &&
        _currentReply.textComplete &&
        _currentReply.text.isNotEmpty) {
      unawaited(
        _settleReplyRound(
          _handsFreeRound,
          _currentReply.accountId!,
          _pageActivityEpoch,
        ),
      );
    }
  }

  Future<void> _settleReplyRound(
    int round,
    String account,
    int activity, {
    bool playbackCompleted = false,
  }) async {
    // 本轮开始收尾：静默提示窗口到此为止。
    _stopReplyCueWindow();
    // 只有真的在播报才开启回声尾闸；纯文字回复不屏蔽用户下一句。
    final wasPlaying = _isReplyPlaying;
    final result = await _replyPlayback.settle(
      round: round,
      isCurrent: () => _replyRoundCurrent(round, account, activity),
      stopPlayback: _voiceReplyPlayerControl.stop,
      onPlaybackStopped: () {
        if (wasPlaying) widget.voiceActivation?.noteReplyPlaybackEnded();
        setState(() {
          _currentReply.stopPlayback();
          _onPresentationChanged();
        });
      },
      stopMonitoring: () async {
        await widget.voiceActivation?.stopReplyMonitoring();
      },
      canResume: (lease) {
        final voice = widget.voiceActivation;
        return voice != null &&
            voice.canResumeAfterReply &&
            voice.leaseLossRevision == lease;
      },
      onResuming: () => _resumingRound = round,
      resume: () async =>
          await widget.voiceActivation?.resumeAfterReply(
            onLocalCommand: _consumeLocalCommand,
          ) ??
          false,
    );
    // Future 完成到页面消费之间也可能开启新轮次，旧结果不能改动新页面状态。
    final completed =
        result == ReplyPlaybackSettlement.resumed ||
        result == ReplyPlaybackSettlement.keptStopped;
    if (!_replyRoundCurrent(completed ? round + 1 : round, account, activity)) {
      return;
    }
    switch (result) {
      case ReplyPlaybackSettlement.discarded:
        return;
      case ReplyPlaybackSettlement.keptStopped:
        if (playbackCompleted) {
          _setPlaybackHint(null);
          _handsFreeNotice = '播放已完成，采集已停止';
        }
      case ReplyPlaybackSettlement.resumed:
        _handsFreeNotice = null;
        _continuousSession.resume();
        if (playbackCompleted) _setPlaybackHint(null);
      case ReplyPlaybackSettlement.deviceChanged:
        _pauseReplyLoop('设备或输入会话已变化');
      case ReplyPlaybackSettlement.resumeFailed:
        _pauseReplyLoop('无法恢复麦克风');
      case ReplyPlaybackSettlement.failed:
        _pauseReplyLoop('恢复监听失败');
    }
    _resumingRound = null;
    _onPresentationChanged();
    if (mounted) {
      setState(() {});
      _scheduleCaptureFeedback();
    }
  }

  void _replyPlaybackEnded(
    int round,
    String account,
    int activity,
    AgentMediaPlaybackEnd end,
  ) {
    if (!_replyRoundCurrent(round, account, activity)) return;
    // 播报真的停过：此后 600 ms 内的收句按回声尾丢弃。
    if (_isReplyPlaying) widget.voiceActivation?.noteReplyPlaybackEnded();
    if (end == AgentMediaPlaybackEnd.completed) {
      if (_selectedTurn == null && _currentReply.loading) return;
      unawaited(
        _settleReplyRound(round, account, activity, playbackCompleted: true),
      );
    } else {
      _pauseReplyLoop(
        end == AgentMediaPlaybackEnd.failed ? '播放失败；回复已保留' : '播放已暂停或设备被占用',
      );
    }
  }

  final _voiceReplyPlayerControl = AgentMediaPreviewController();
  String? _historyPlaybackHint;

  void _setPlaybackHint(String? message) {
    if (_selectedTurn == null) {
      _currentReply.setHint(message);
    } else {
      _historyPlaybackHint = message;
    }
  }

  /// 回复正文的滚动锚点（正文到达后滚到可见位置）。
  /// 回复正文的滚动锚点（正文到达后滚到可见位置）。
  final _replyAnchorKey = GlobalKey();

  /// 草稿的滚动锚点（语音追加后把草稿带回可见区，见 [_revealDraft]）。
  /// 草稿的滚动锚点（语音追加后把草稿带回可见区，见 [_revealDraft]）。
  final _draftAnchorKey = GlobalKey();

  /// 该 group 最近的几轮（历史来自 group 时间线，不在本页攒副本，§11.29）。
  List<HandsFreeTurn> _groupTurns = const [];

  /// 历史加载的代号：换轮/换账号后旧响应必须作废。
  int _turnsEpoch = 0;

  /// 本轮回复音频的**会话内**缓存（turnId → 分段）。
  ///
  /// 正文来自 group 时间线，音频不在时间线上：只有本次会话真的听过的那几轮
  /// 能重播，其余历史轮只显示正文。这不是第二份历史——历史仍只有 group 一个
  /// 真源，这里只记「这条语音文件在哪」（§11.29）。
  final _replyAudioByTurn = <String, List<AgentFileItem>>{};
  static const _replyAudioCacheLimit = 6;

  /// 正在回看的那一轮；null 表示看当前轮（§11.29 起历史轮没有音频）。
  HandsFreeTurn? _selectedTurn;
  bool _selectingReply = false;
  bool _historyExpanded = false;
  bool _readingEarlier = false;

  /// 助手身份：agent 名由宿主注入的名称表解析，未注入时只显示对话标题。
  /// 助手身份：agent 名由宿主注入的名称表解析，未注入时只显示对话标题。
  AssistantIdentity get _currentIdentity => AssistantIdentity(
    agentId: _currentReply.agentId,
    agentName: _currentReply.agentId.isEmpty
        ? ''
        : (widget.agentNameOf?.call(_currentReply.agentId) ?? ''),
    groupTitle: _currentReply.groupTitle,
  );

  /// 回看更早的轮次时，身份跟着那一轮走（group 标题仍是当前 group）。
  AssistantIdentity _identityOf(HandsFreeTurn turn) => AssistantIdentity(
    agentId: turn.agentId,
    agentName: turn.agentId.isEmpty
        ? ''
        : (widget.agentNameOf?.call(turn.agentId) ?? ''),
    groupTitle: _currentReply.groupTitle,
  );

  String get _displayedReplyText => _selectedTurn?.reply ?? _currentReply.text;

  /// 回看历史轮时的语音：只有本次会话听过的那几轮有（见 [_replyAudioByTurn]）。
  List<AgentFileItem> get _displayedReplyAudio {
    final turn = _selectedTurn;
    if (turn == null) return _currentReply.audio;
    return _replyAudioByTurn[turn.turnId] ?? const [];
  }

  int get _voiceActionEpoch => _capture.actionEpoch;

  /// 本页当前绑定的账号（首次事件时初始化）；变化即视为切账号/换会话。
  /// 本页当前绑定的账号（首次事件时初始化）；变化即视为切账号/换会话。
  String? _accountScope;

  // 播放收尾只在所属轮次内阻止重复开麦。
  int? _resumingRound;
  bool get _continuousStarting =>
      _capture.starting || _resumingRound == _handsFreeRound;

  int _pageActivityEpoch = 0;
  ModalRoute<dynamic>? _pageRoute;
  bool _routeCurrent = true;
  DialogRoute<bool>? _playbackCloseDialog;
  late bool _appForeground;

  // 本页的播放关闭确认不撤销播放资格；真正的新页面覆盖它时仍会失效。
  // 本页的播放关闭确认不撤销播放资格；真正的新页面覆盖它时仍会失效。
  bool get _inputRouteActive =>
      (_pageRoute?.isCurrent ?? true) ||
      (_playbackCloseDialog?.isCurrent ?? false);

  @override
  bool get _pageActive =>
      _appForeground &&
      _inputRouteActive &&
      (widget.submissionActive?.call() ?? true);

  /// 屏幕常亮的期望状态与实际已应用状态。
  ///
  /// 平台调用串行执行：页面可能在同一帧内被打开又进入后台，不能发出交错的
  /// enable/disable。只有最后一次期望状态生效，退出时保证最终为 false。
  bool _screenAwakeDesired = false;
  bool _screenAwakeApplied = false;
  Future<void> _screenAwakeTail = Future.value();

  String get _voiceSessionId => _capture.sessionId;

  bool get _decideBusy => _decisions.busy;
  bool _switchingToHandsFree = false;

  bool get _continuousActive => _capture.active;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appForeground =
        lifecycle != AppLifecycleState.hidden &&
        lifecycle != AppLifecycleState.paused &&
        lifecycle != AppLifecycleState.detached;
    _submission.addListener(_onSessionChanged);
    _attachments.addListener(_onSessionChanged);
    _currentReply.addListener(_onSessionChanged);
    _accountScope = widget.submissionAccountId?.call() ?? '';
    _controller.text = widget.initialText;
    _capture = ContinuousCaptureSession(
      initialText: widget.initialText,
      isActive: (voice) =>
          mounted && _pageActive && identical(widget.voiceActivation, voice),
      onChanged: _onSessionChanged,
      onWarning: (message) {
        _logHandsFree('开麦失败', {
          'hasError': widget.voiceActivation?.error != null,
        });
        _hint = Hint(message, HintKind.warn);
        if (widget.voiceActivation?.foreground == true) {
          _cueMicrophoneFailure();
        }
      },
      onReentry: (reason) {
        _logHandsFree('进入重输', {'reason': reason.name});
        _handsFreeCue(_HandsFreeCue.needsRepeat);
      },
    );
    if (widget.initialError != null) {
      _hint = Hint(widget.initialError!, HintKind.error);
    }
    _controller.addListener(_onTextChanged);
    widget.fillController?.reset();
    widget.fillController?.addListener(_onFillChanged);
    widget.fillMode?.addListener(_onFillChanged);
    widget.voiceActivation?.addListener(_onVoiceChanged);
    widget.commandIntent?.addListener(_onCommandIntent);
    widget.handsFreeWakeIntent?.addListener(_onVoiceChanged);
    if (handsFree) {
      // 首帧后再点亮：initState 内直接调平台通道会与首帧渲染互相等待。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncScreenAwake();
      });
    }
    if (handsFree && widget.autoStartVoice) {
      // 首帧后开麦：initState 内开麦会让首帧渲染与采集启动互相等待。
      //
      // 必须先注册自动开麦，再处理可能已经到达的转写：否则 `_onVoiceChanged`
      // 会把唤醒那一句按一次性命令追加，错开连续会话的决策与版本绑定。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_pageActive || _busy || _continuousActive) return;
        if (widget.voiceActivation == null) return;
        unawaited(_startContinuousMode());
      });
    }
    _onVoiceChanged();
    if ((widget.commandIntent?.pending ?? false)) {
      // 快捷入口可能比页面早到（冷启动、后台挂起后回前台）。放到首帧后执行：
      // `_startCommandMode` 会 setState，且在 initState 内开麦会让首帧渲染
      // 与采集启动互相等待。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onCommandIntent();
      });
    }
    if (widget.initialFiles.isNotEmpty) {
      unawaited(_addFiles(widget.initialFiles));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pageRoute = ModalRoute.of(context);
    // 保持对页面路由的依赖，覆盖/返回时重新核对资格。
    ModalRoute.isCurrentOf(context);
    final current = _inputRouteActive;
    if (_routeCurrent != current) {
      if (!current) _deactivateInputPage(deferCapture: true);
      _routeCurrent = current;
      _syncScreenAwake();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _appForeground = true;
      _syncScreenAwake();
      if (mounted) setState(() {});
      _resumeHandsFreeListening();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      if (_appForeground) {
        _appForeground = false;
        _deactivateInputPage();
      }
    }
    // inactive 不改变资格：权限弹窗不能误停；从后台经过 inactive 也不恢复。
  }

  /// 回前台恢复免手监听（§11.30）。
  ///
  /// 助手页在前台且用户没有主动暂停/结束听写时，麦克风默认保持开启；
  /// 后台收回采集后，回前台要重新开麦。页面被覆盖/关闭不经过这里，仍不
  /// 恢复旧采集；`_listeningPaused` 保留用户的暂停/结束选择。
  void _resumeHandsFreeListening() {
    if (!handsFree || !widget.autoStartVoice) return;
    if (!mounted || _listeningPaused || _busy || _fillBusy) return;
    if (_continuousActive || _continuousStarting) return;
    if (widget.voiceActivation == null) return;
    // 等本帧观察者把前台资格同步完，再开麦；避免在生命周期回调里直接
    // 触发平台通道与路由依赖变化。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageActive) return;
      if (_listeningPaused || _busy || _fillBusy) return;
      if (_continuousActive || _continuousStarting) return;
      if (widget.voiceActivation == null) return;
      unawaited(_startContinuousMode());
    });
  }

  /// 后台/路由覆盖永久收回本代发送和播放资格，返回不会恢复旧授权。
  /// 后台/路由覆盖永久收回本代发送和播放资格，返回不会恢复旧授权。
  void _deactivateInputPage({bool deferCapture = false}) {
    _resetCaptureFeedback();
    _resetHandsFreeCueState();
    _pageActivityEpoch++;
    widget.handsFreeWakeIntent?.clear();
    final ownsCapture =
        _continuousActive ||
        _continuousStarting ||
        _commandMode ||
        (widget.voiceActivation?.monitoringReply ?? false);
    _capture.reset('输入页已不可见');
    _commandMode = false;
    _commandArmed = false;
    if (ownsCapture) {
      final voice = widget.voiceActivation;
      void stopCapture() {
        voice?.discardTranscript();
        // 不调用带唤醒恢复的 stopContinuous：不可见页面不能重新申请麦克风。
        unawaited(voice?.stop() ?? Future<void>.value());
      }

      // 路由依赖变化发生在 build 中。资格同步失效，跨页面控制器的通知
      // 延到本次 build 后，避免标脏兄弟页面的 ListenableBuilder。
      if (deferCapture) {
        scheduleMicrotask(stopCapture);
      } else {
        stopCapture();
      }
    }
    _cancelVoiceReply();
    _requestScreenAwake(false);
    _stopStatusTts();
    if (mounted) setState(() {});
  }

  void _cancelVoiceReply() {
    _currentReply.clear();
    _handsFreeNotice = null;
    _historyExpanded = false;
    _readingEarlier = false;
    _selectedTurn = null;
    // 包含手动重播，离页也必须释放监听。
    unawaited(widget.voiceActivation?.stopReplyMonitoring());
    _historyPlaybackHint = null;
  }

  /// 免手页是否应保持亮屏：页面在前台且仍为当前路由。
  /// 免手页是否应保持亮屏：页面在前台且仍为当前路由。
  void _syncScreenAwake() => _requestScreenAwake(handsFree && _pageActive);

  /// 串行切换屏幕常亮；平台不支持或调用失败只影响体验，不能让页面崩溃。
  /// 串行切换屏幕常亮；平台不支持或调用失败只影响体验，不能让页面崩溃。
  void _requestScreenAwake(bool enabled) {
    final target = handsFree && enabled;
    // 上次平台调用失败时 `applied` 不会前进；允许 dispose/下一次生命周期
    // 再试一次。成功后的重复请求仍然短路，平台调用保持安静。
    if (_screenAwakeDesired == target && _screenAwakeApplied == target) return;
    _screenAwakeDesired = target;
    final screen = widget.screenAwake;
    if (screen == null) return;
    _screenAwakeTail = _screenAwakeTail.then((_) async {
      if (_screenAwakeApplied == _screenAwakeDesired) return;
      final next = _screenAwakeDesired;
      try {
        await screen.setEnabled(next);
        _screenAwakeApplied = next;
      } on Object catch (error) {
        SpbLog.warn('屏幕常亮切换失败', {'enabled': next, 'error': '$error'});
      }
    });
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    if (oldWidget.handsFreeTtsEnabled != widget.handsFreeTtsEnabled) {
      if (!_ttsEnabled) {
        _revokeAutoplayThisRound();
        _currentReply.refreshTtsHint();
      }
    }
    if (oldWidget.handsFreeStatusTtsEnabled !=
        widget.handsFreeStatusTtsEnabled) {
      if (!_statusTtsEnabled) _stopStatusTts();
    }
    super.didUpdateWidget(oldWidget);
    _syncAccountScope();
    if (_currentReply.accountId != null &&
        _currentReply.accountId != (widget.submissionAccountId?.call() ?? '')) {
      _cancelVoiceReply();
    }
    if (oldWidget.fillController != widget.fillController) {
      oldWidget.fillController?.removeListener(_onFillChanged);
      oldWidget.fillController?.cancel();
      widget.fillController?.addListener(_onFillChanged);
    }
    if (oldWidget.fillMode != widget.fillMode) {
      oldWidget.fillMode?.removeListener(_onFillChanged);
      widget.fillMode?.addListener(_onFillChanged);
    }
    if (oldWidget.voiceActivation != widget.voiceActivation) {
      _resetCaptureFeedback();
      _resetHandsFreeCueState();
      _stopStatusTts();
      oldWidget.voiceActivation?.removeListener(_onVoiceChanged);
      if (_continuousActive || _capture.starting) {
        _capture.reset('语音设备已更换', newSession: true);
        unawaited(oldWidget.voiceActivation?.stopContinuous());
      }
      widget.voiceActivation?.addListener(_onVoiceChanged);
      _onVoiceChanged();
    }
    if (oldWidget.handsFreeWakeIntent != widget.handsFreeWakeIntent) {
      oldWidget.handsFreeWakeIntent?.removeListener(_onVoiceChanged);
      oldWidget.handsFreeWakeIntent?.clear();
      widget.handsFreeWakeIntent?.addListener(_onVoiceChanged);
      _onVoiceChanged();
    }
    if (oldWidget.commandIntent != widget.commandIntent) {
      // 宿主换了通道（测试与重新装配）时把未消费的请求从旧通道上摘下来，
      // 否则旧通道会一直保留 pending，下一次挂载被误判成新请求。
      oldWidget.commandIntent?.removeListener(_onCommandIntent);
      widget.commandIntent?.addListener(_onCommandIntent);
    }
  }

  bool _fillClosed = false;
  bool get _fillMode =>
      widget.fillController != null && (widget.fillMode?.value ?? false);
  bool get _fillBusy => widget.fillController?.busy ?? false;

  void _onFillChanged() {
    if (!mounted) return;
    setState(() {});
    if (widget.fillController?.inserted == true && !_fillClosed) {
      _fillClosed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onClose?.call();
      });
    }
  }

  // 设备和草稿会话的通知可能乱序；帧末只根据最终状态反馈，不在 build 中发声。
  bool _captureFeedbackScheduled = false;
  _CaptureFeedback? _lastCaptureFeedback;
  Timer? _secondCaptureClick;

  @override
  VoiceActivationPhase? _lastVoicePhase;

  void _resetCaptureFeedback() {
    _lastCaptureFeedback = null;
    _secondCaptureClick?.cancel();
    _secondCaptureClick = null;
  }

  @override
  void _scheduleCaptureFeedback() {
    if (!handsFree || !mounted || _captureFeedbackScheduled) return;
    _captureFeedbackScheduled = true;
    final activity = _pageActivityEpoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _captureFeedbackScheduled = false;
      if (!mounted || activity != _pageActivityEpoch || !_pageActive) {
        return;
      }
      _syncCaptureFeedback();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _syncCaptureFeedback() {
    final voice = widget.voiceActivation;
    if (voice == null ||
        _handsFreeManaged ||
        _continuousStarting ||
        !_continuousActive ||
        !voice.continuousMode ||
        !voice.foreground) {
      _resetCaptureFeedback();
      return;
    }
    final next = switch (voice.phase) {
      VoiceActivationPhase.paused => _CaptureFeedback.paused,
      VoiceActivationPhase.error when voice.canRetry => _CaptureFeedback.retry,
      VoiceActivationPhase.transcribing => _CaptureFeedback.processing,
      VoiceActivationPhase.listening
          when _continuousSession.canListen &&
              !_decideBusy &&
              !_editBusy &&
              !_busy &&
              !_fillBusy &&
              !_decisions.hasUnresolved &&
              !_decisionSession.hasPending &&
              !_editSession.hasPending &&
              _editSession.retryInstruction == null &&
              !_attachments.loading =>
        _CaptureFeedback.ready,
      _ => null,
    };
    if (next == null) {
      if (_lastCaptureFeedback != null) {
        _secondCaptureClick?.cancel();
        _secondCaptureClick = null;
        _lastCaptureFeedback = null;
      }
      return;
    }
    if (next == _lastCaptureFeedback) return;
    // 提示语音尚在防回采窗口内，不要让就绪音催促用户提前开口。
    if (_statusTtsSpeaking &&
        (next == _CaptureFeedback.ready ||
            next == _CaptureFeedback.processing)) {
      return;
    }
    _resetCaptureFeedback();
    _lastCaptureFeedback = next;
    switch (next) {
      case _CaptureFeedback.ready:
        // 不在开麦时播报 TTS，避免用户立即接话落入外放抑制窗口。
        unawaited(HapticFeedback.lightImpact());
        unawaited(_playCueSound(urgent: false));
      case _CaptureFeedback.processing:
        unawaited(HapticFeedback.mediumImpact());
        unawaited(_playCueSound(urgent: false));
        final activity = _pageActivityEpoch;
        // 时长守卫豁免：双击判定窗口，不是动效（归零会吞掉第二次点击）。
        _secondCaptureClick = Timer(const Duration(milliseconds: 160), () {
          if (!mounted ||
              activity != _pageActivityEpoch ||
              !_pageActive ||
              !identical(voice, widget.voiceActivation) ||
              !voice.foreground ||
              !_continuousActive ||
              _handsFreeManaged ||
              voice.phase != VoiceActivationPhase.transcribing) {
            return;
          }
          unawaited(_playCueSound(urgent: false));
        });
      case _CaptureFeedback.paused:
        _handsFreeCue(_HandsFreeCue.paused);
      case _CaptureFeedback.retry:
        _handsFreeCue(_HandsFreeCue.transcriptionFailed);
    }
  }

  bool _voiceUpdateScheduled = false;

  void _onVoiceChanged() {
    // 转写可在同一帧内成功/失败；先绑定发起时的草稿版本，再合并 UI 通知。
    // 不能在 review 时补登记：那会把迟到或已消费的结果当成新句子。
    final current = widget.voiceActivation;
    final currentPhase = current?.phase;
    if (currentPhase == VoiceActivationPhase.starting ||
        currentPhase == VoiceActivationPhase.listening) {
      _microphoneFailureCued = false;
    }
    if (currentPhase == VoiceActivationPhase.listening &&
        _lastVoicePhase != VoiceActivationPhase.listening) {
      // 同一帧内 processing → listening 再进入下一句时，也必须重新提示一次。
      _lastCaptureFeedback = null;
      _secondCaptureClick?.cancel();
      _secondCaptureClick = null;
    } else if (currentPhase == VoiceActivationPhase.transcribing &&
        _lastVoicePhase != VoiceActivationPhase.transcribing &&
        _lastCaptureFeedback == _CaptureFeedback.processing) {
      _lastCaptureFeedback = null;
    }
    _lastVoicePhase = currentPhase;
    if (mounted &&
        _pageActive &&
        _continuousActive &&
        _continuousSession.canListen &&
        widget.voiceActivation?.phase == VoiceActivationPhase.transcribing) {
      _continuousSession.beginUtterance();
    }
    _scheduleCaptureFeedback();
    if (_voiceUpdateScheduled) return;
    _voiceUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _voiceUpdateScheduled = false;
      if (!mounted || !_pageActive) return;
      _consumeHandsFreeWake();
      final voice = widget.voiceActivation;
      if (_handsFreeManaged &&
          voice != null &&
          voice.leaseLossRevision != _handsFreeLeaseRevision) {
        // 租约丢失有系统中断、流错误、看门狗、其他录音/媒体抢占等多种原因，
        // 显示控制器记下的真实原因，不能一律说成「设备被占用」。
        _pauseReplyLoop(voice.leaseLossReason ?? '设备被占用');
        return;
      }
      final text = voice?.transcript;
      if (voice?.phase == VoiceActivationPhase.review && text == '') {
        // 新服务端 422/no_speech 与旧服务端空 text 都到这里。
        // 先结束待处理句，再消费结果恢复采集，草稿与重录目标保持原样。
        final pending = _continuousSession.pendingToken;
        if (pending != null) {
          _continuousSession.applyTranscript(pending, '');
        }
        voice!.acknowledgeTranscript(voice.transcriptRevision);
        if (!_statusTtsSpeaking && !_handsFreeManaged && _continuousActive) {
          _handsFreeCue(_HandsFreeCue.needsRepeat);
        }
        setState(() {
          _commandMode = false;
          _commandArmed = false;
          _hint = const Hint('没有听清这一句，请重说', HintKind.info);
        });
        return;
      }
      if (_continuousActive) {
        _onContinuousVoiceChanged(voice);
        return;
      }
      if (text != null && text.isNotEmpty && _commandMode) {
        // 命令模式只处理转写，不把命令词当正文追加。
        _dispatchVoiceCommand(voice!, text);
        return;
      }
      if (_commandMode && _commandCaptureEnded(voice)) {
        // 采集在拿到结果前就结束了：退出模式，并把控制器写下的原因显示出来。
        // 不退出去的话界面会一直宣称「正在听…」，而麦克风已经关了。
        _exitCommandMode(voice?.error ?? '语音命令已结束，请重新开始', HintKind.warn);
        return;
      }
      if (!_busy && !_fillBusy && text != null && text.isNotEmpty) {
        if (_statusTtsSpeaking) {
          // 提示语音外放窗口：不把喇叭自己的话追加进草稿。
          voice!.acknowledgeTranscript(voice.transcriptRevision);
          setState(() {});
          return;
        }
        if (handsFree && matchHandsFreePlaybackCommand(text)) {
          voice!.acknowledgeTranscript(voice.transcriptRevision);
          _replayVoiceReply();
          return;
        }
        if (handsFree && matchStrictVoiceSend(text).matched) {
          voice!.acknowledgeTranscript(voice.transcriptRevision);
          setState(
            () => _hint = const Hint('请在连续听写中确认发送，或点发送按钮', HintKind.info),
          );
          return;
        }
        if (isVoiceFillerOnly(text)) {
          voice!.acknowledgeTranscript(voice.transcriptRevision);
          setState(() {});
          return;
        }
        _appendVoiceText(text);
        voice!.acknowledgeTranscript(voice.transcriptRevision);
      }
      setState(() {});
    });
    // 唤醒可发生在没有动画的留页状态；显式请求一帧来消费意图。
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _consumeHandsFreeWake() {
    if (!handsFree || !(widget.handsFreeWakeIntent?.take() ?? false)) {
      return;
    }
    if (_busy || _fillBusy || _continuousStarting) return;
    if (_currentReply.accountId != null) _stopVoiceReplyWaiting(resume: false);
    if (_handsFreeManaged) {
      _invalidateHandsFree();
      _capture.detach();
    }
    if (_continuousActive &&
        !(widget.voiceActivation?.continuousMode ?? false)) {
      _capture.end('唤醒后重新接管连续输入');
    }
    if (!_continuousActive) {
      unawaited(_startContinuousMode());
    } else if (_continuousSession.phase == ContinuousVoicePhase.paused ||
        (widget.voiceActivation?.continuousIdle ?? false)) {
      unawaited(_toggleContinuousPause());
    }
  }

  /// 连续听写：把采集相位适配成 domain 事件，并回写草稿。
  ///
  /// 三个转换点：
  /// - 进入 `transcribing` → `beginUtterance()` 绑定当前草稿版本；
  /// - 转写到达 → `applyTranscript()`，只有基础版本未变才追加；
  /// - 空闲/租约丢失/外部停止 → `pauseForIdle()` / `stop()`。
  void _onContinuousVoiceChanged(VoiceActivationController? voice) {
    final session = _continuousSession;
    if (voice == null) return;
    if (_handsFreeManaged) return;
    if (_statusTtsSpeaking && (voice.transcript ?? '').isNotEmpty) {
      // 提示语音外放窗口：这段多半是我们自己念的提示，不能写进草稿。
      final token = session.pendingToken;
      if (token != null) session.discardUtterance(token);
      voice.acknowledgeTranscript(voice.transcriptRevision);
      setState(() {});
      return;
    }
    if (!_continuousStarting &&
        !voice.continuousMode &&
        (voice.phase == VoiceActivationPhase.off ||
            voice.phase == VoiceActivationPhase.error ||
            voice.phase == VoiceActivationPhase.paused)) {
      // 租约丢失/采集失败可能发生在处理一句话时；立即撤掉该句动作权限，
      // 回到显式「开始听」，不能留下虚假的监听态或不可继续的 processing。
      _capture.end('连续采集已结束');
      if (voice.foreground &&
          (voice.phase == VoiceActivationPhase.error ||
              voice.leaseLossReason != null)) {
        _cueMicrophoneFailure();
      }
      _hint = Hint(
        voice.error ?? voice.leaseLossReason ?? '连续听写已结束，草稿已保留',
        HintKind.warn,
      );
      setState(() {});
      return;
    }
    final text = voice.transcript;
    if (voice.phase == VoiceActivationPhase.transcribing && session.canListen) {
      session.beginUtterance();
      _localVoiceParseNotice = null;
    }
    if (text != null && text.isNotEmpty) {
      final token = session.pendingToken;
      if (token != null) {
        if (_pendingVoiceConfirmation != null || _pendingVoiceAction != null) {
          final pendingResult = _resolvePendingVoiceAction(text);
          if (pendingResult != null) {
            session.discardUtterance(token);
            voice.acknowledgeTranscript(voice.transcriptRevision);
            _handleLocalVoiceAction(pendingResult);
            setState(() {});
            return;
          }
        }
        if (handsFree && matchStrictVoiceSend(text).matched) {
          if (!_consumeLocalCommand(LocalVoiceCommand.send, sendPhrase: text)) {
            session.discardUtterance(token);
            voice.acknowledgeTranscript(voice.transcriptRevision);
            setState(
              () => _hint = const Hint('输入状态已变化，请重新确认发送', HintKind.warn),
            );
          }
          return;
        }
        // 本地没听清时，服务端完整转写也能执行同一条短口令。
        final command = switch (text.trim().replaceFirst(
          RegExp(r'[。！!.]+$'),
          '',
        )) {
          '暂停听写' => LocalVoiceCommand.pause,
          '重播回复' => LocalVoiceCommand.replay,
          '跳过这句' => LocalVoiceCommand.skip,
          '做到哪了' || '现在做到哪了' => LocalVoiceCommand.progress,
          '我能做什么' || '能做什么' => LocalVoiceCommand.help,
          '文字模式' || '换成文字' => LocalVoiceCommand.modeText,
          '通话模式' || '换成通话' => LocalVoiceCommand.modeVoice,
          _ => null,
        };
        if (command != null && _consumeLocalCommand(command)) return;
        if (handsFree &&
            !_decisions.hasRerecordTarget &&
            !_decisions.hasUnresolved &&
            !_editSession.hasPending &&
            matchHandsFreePlaybackCommand(text)) {
          session.discardUtterance(token);
          voice.acknowledgeTranscript(voice.transcriptRevision);
          _replayVoiceReply();
          return;
        }
        if (isVoiceFillerOnly(text)) {
          session.discardUtterance(token);
          voice.acknowledgeTranscript(voice.transcriptRevision);
          setState(() {});
          return;
        }
        final localAction = _parseLocalVoiceAction(text);
        if (localAction != null) {
          session.discardUtterance(token);
          voice.acknowledgeTranscript(voice.transcriptRevision);
          _handleLocalVoiceAction(localAction);
          setState(() {});
          return;
        }
        if (widget.voiceDecide == null) {
          // 没有决策回调：保持 V1 听写语义，转写直接追加。
          final outcome = session.applyTranscript(
            token,
            text,
            quality: voice.lastCaptureQuality,
          );
          voice.acknowledgeTranscript(voice.transcriptRevision);
          if (outcome == VoiceTranscriptOutcome.applied ||
              outcome == VoiceTranscriptOutcome.stale) {
            _syncDraftFromSession();
          }
          if (outcome == VoiceTranscriptOutcome.applied) {
            _maybeAutoSend(text);
          }
          if (session.message != null) {
            _hint = Hint(session.message!, HintKind.info);
          }
          setState(() {});
          return;
        }
        // 重输流程中的「跳过这句」：只在有未完成问题时生效，且只清除该问题。
        if (_decisions.hasUnresolved && matchVoiceReentryControl(text)) {
          session.discardUtterance(token);
          voice.acknowledgeTranscript(voice.transcriptRevision);
          _decisions.skip();
          setState(
            () => _hint = const Hint(
              '已跳过这句，草稿未变',
              HintKind.info,
              icon: Icons.skip_next,
              shortLabel: '已跳过',
            ),
          );
          return;
        }
        // 说了「重录」之后的下一句是替换文本：它不进正文，也不请求决策。
        if (_decisions.hasRerecordTarget) {
          session.discardUtterance(token);
          final replacement = _decisions.replaceIfPending(text)!;
          voice.acknowledgeTranscript(voice.transcriptRevision);
          if (replacement.applied) {
            _syncDraftFromSession();
            setState(
              () => _hint = Hint(
                '已用重录替换「${replacement.target}」',
                HintKind.info,
                icon: Icons.mic,
                shortLabel: '已重录替换',
              ),
            );
          } else {
            setState(
              () => _hint = Hint(
                replacement.reason ?? '草稿已变化，替换未执行；原稿保留',
                HintKind.warn,
              ),
            );
          }
          return;
        }
        // 有决策回调：先暂存本句，等本轮决策返回后处理。
        //
        // 这里**不** acknowledge：控制器停在复核相位，处理期间不会再收下一句
        // （那会因没有 token 而被丢掉）。决策落地后才消费结果、恢复采集。
        final staged = session.stageTranscript(
          token,
          text,
          quality: voice.lastCaptureQuality,
        );
        switch (staged) {
          case VoiceStageOutcome.staged:
            _startVoiceDecision();
            setState(() {});
            return;
          case VoiceStageOutcome.duplicate:
            return;
          case VoiceStageOutcome.empty:
          case VoiceStageOutcome.stale:
            voice.acknowledgeTranscript(voice.transcriptRevision);
            _hint = Hint(session.message ?? '这句没有写入草稿', HintKind.warn);
            setState(() {});
            return;
        }
      }
    }
    if (session.isProcessing &&
        voice.phase == VoiceActivationPhase.error &&
        !voice.canRetry) {
      session.fail(voice.error ?? '转写失败，请重试');
    }
    if (voice.speakerNotice != null &&
        voice.phase == VoiceActivationPhase.listening) {
      final pending = session.pendingToken;
      if (pending != null) session.discardUtterance(pending);
      _hint = Hint(voice.speakerNotice!, HintKind.warn);
    }
    if (voice.continuousIdle && !session.isProcessing) {
      session.pauseForIdle();
    } else if (!_continuousStarting &&
        !voice.continuousMode &&
        voice.phase == VoiceActivationPhase.off &&
        session.canListen) {
      _capture.detach();
      _hint = Hint(voice.error ?? '连续听写已结束，草稿已保留', HintKind.warn);
    }
    if (voice.leaseLossReason != null && session.isProcessing) {
      session.fail(voice.leaseLossReason!);
    }
    setState(() {});
  }

  /// 严格语音发送：整句闭集确认 + 领域资格，两者缺一不可。
  ///
  /// [draftText] 是「若授权成立将要发出的正文」，对已暂存的句子就是当前草稿
  /// （确认短语从未进入正文），V1 追加路径则是撤销掉该句之前的草稿。
  /// 模型判为 send 只是信号，绝不单独构成授权。
  VoiceSendAuthorization _authorizeStrictSend({
    required String rawTranscript,
    required String draftText,
  }) {
    final settings = widget.voiceSendSettings ?? const VoiceSendSettings();
    final context = VoiceSendContext(
      accountId: widget.submissionAccountId?.call() ?? '',
      sessionId: _voiceSessionId,
      draftText: draftText.trim(),
      revision: _continuousSession.revision,
      echoedRevision: _continuousSession.revision,
      attachmentVersion: _attachments.revision,
      foreground: _pageActive,
      // 这里**不**看 `ContinuousVoiceSession.isProcessing`：本次确认句自己就
      // 处于暂存/处理态，那是串行化的前提而不是「还有别的工作在跑」。
      // 其余在途工作（改写、附件、填列、提交）仍必须算作处理中。
      processing:
          _attachments.loading ||
          _editBusy ||
          _fillBusy ||
          _busy ||
          _editSession.hasPending ||
          _editSession.retryInstruction != null,
      hasPendingCandidate: _decisionSession.hasPending,
      hasRerecordTarget: _decisions.hasRerecordTarget,
      unresolvedReentry: _decisions.hasUnresolved,
      unknownAttempt: _hasUnknownAttempt,
      recoveryEpoch: _decisions.epoch,
    );
    return authorizeVoiceSend(
      settings: settings,
      context: context,
      rawTranscript: rawTranscript,
      voiceprint:
          widget.voiceprintEvidence?.call() ?? VoiceprintEvidence.unknown,
    );
  }

  /// 当前账号是否持有「受理结果未知」的事务（此时只能按原键原载荷重试）。
  /// 当前账号是否持有「受理结果未知」的事务（此时只能按原键原载荷重试）。
  bool get _hasUnknownAttempt {
    final store = widget.submissionStore;
    if (store == null) return false;
    final account = widget.submissionAccountId?.call() ?? '';
    return store.attemptFor(account)?.isUnknown ?? false;
  }

  /// V1（无决策回调）的严格发送：先追加、再撤销该句并只认领一次事务。
  ///
  /// 未授权时保留正文（便于用户手动删除/改写），不发送。
  void _maybeAutoSend(String rawTranscript) {
    final settings = widget.voiceSendSettings;
    if (settings == null || !settings.enabled) return;
    if (_fillMode) {
      // 「生成并填入」是生成，不是发送；语音确认不能把它转成 enqueue。
      return;
    }
    if (widget.submissionStore == null) {
      // 没有事务表就不能保证固定请求键；宁可不发，也不制造可重复的隐式发送。
      setState(() {
        _hint = const Hint('语音发送未接入提交事务，未自动发送', HintKind.warn);
      });
      return;
    }
    final session = _continuousSession;
    final before = session.lastOperation?.before ?? session.text;
    final authorization = _authorizeStrictSend(
      rawTranscript: rawTranscript,
      draftText: before,
    );
    if (!authorization.allowed) {
      setState(() {
        _hint = Hint(
          _autoSendRejectionText(authorization.rejection),
          HintKind.warn,
        );
      });
      return;
    }
    // 撤销确认短语；undo 会递增版本，提交事务必须绑定撤销后的当前版本。
    if (!session.undo()) return;
    _syncDraftFromSession();
    setState(() => _hint = null);
    // 本方法在控制器的监听回调里同步执行；提交要读写输入框与附件，
    // 放到下一帧再原子认领，避免在通知回调中重入页面状态。
    final revision = session.revision;
    final activity = _pageActivityEpoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          activity != _pageActivityEpoch ||
          _fillMode ||
          _hasUnknownAttempt ||
          authorization.accountId !=
              (widget.submissionAccountId?.call() ?? '') ||
          authorization.sessionId != _voiceSessionId ||
          authorization.recoveryEpoch != _decisions.epoch ||
          session.revision != revision ||
          _attachments.revision != authorization.attachmentVersion) {
        return;
      }
      unawaited(_claimAndSubmit(automatic: true));
    });
  }

  String _autoSendRejectionText(VoiceSendRejection? rejection) {
    switch (rejection) {
      case VoiceSendRejection.disabled:
        return '语音发送未启用，「发送」只作为正文保留';
      case VoiceSendRejection.emptyDraft:
        return '草稿为空，未自动发送';
      case VoiceSendRejection.revisionMismatch:
      case VoiceSendRejection.notEchoed:
        return '草稿版本已变化，确认未自动发送';
      case VoiceSendRejection.notForeground:
        return '应用不在前台，未自动发送';
      case VoiceSendRejection.processing:
        return '还有工作在处理中，未自动发送';
      case VoiceSendRejection.pendingCandidate:
        return '还有未解决的语音候选，先处理后才能发送';
      case VoiceSendRejection.rerecordTarget:
        return '正在等待重录，未自动发送';
      case VoiceSendRejection.reentryUnresolved:
        return '还有没听清的一句，先说「跳过这句」或把要做的动作说完整，才能发送';
      case VoiceSendRejection.voiceprintUnknown:
        return '声纹证据未知，已拒绝自动发送';
      case VoiceSendRejection.voiceprintMismatch:
        return '声纹不匹配，已拒绝自动发送';
      case VoiceSendRejection.unknownSubmission:
        return '上次发送结果未知，请先点重试（会复用同一请求键），不会用新一句另发一份';
      case VoiceSendRejection.notStrictMatch:
        return '这句话不是纯发送确认，未发送';
      case null:
        return '未自动发送';
    }
  }

  /// 把 domain 草稿回写到输入框（光标置于末尾）。
  ///
  /// 同步触发 [_onTextChanged]，后者会用同一文本调用 `setText`，因值相同而
  /// 不递增版本，不会打破版本关联。
  void _syncDraftFromSession() {
    final text = _continuousSession.text;
    if (_controller.text == text) return;
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _revealDraft();
  }

  /// 连续模式下的状态行文案：处理中绝不宣称「正在听」，未解决重输时如实要求重说。
  /// 连续模式下的状态行文案：处理中绝不宣称「正在听」，未解决重输时如实要求重说。
  String _continuousStatus(VoiceActivationController? voice) {
    final session = _continuousSession;
    if (_decideBusy) return '正在理解这句话…';
    if (voice?.phase == VoiceActivationPhase.error) {
      return voice?.error ?? '语音采集失败';
    }
    if (session.isProcessing ||
        voice?.phase == VoiceActivationPhase.transcribing ||
        voice?.phase == VoiceActivationPhase.review) {
      return '正在转写…';
    }
    // 重输提示常驻：这是免手流程里唯一告知用户「可以重新说」的位置。
    if (_decisions.hasUnresolved) return _reentryNotice;
    if (_decisionSession.hasPending) {
      return '有 ${_decisionSession.pendingCount} 条语音候选待处理';
    }
    if (session.phase == ContinuousVoicePhase.paused ||
        voice?.phase == VoiceActivationPhase.paused) {
      return '已暂停（草稿已保留）';
    }
    if (voice?.phase == VoiceActivationPhase.error) {
      return voice?.error ?? '语音采集失败';
    }
    final message = session.message;
    if (message != null && message.isNotEmpty) return message;
    if (voice?.phase == VoiceActivationPhase.recording) {
      return '正在听…（说完停顿即可）';
    }
    if (voice?.phase == VoiceActivationPhase.starting) return '正在打开麦克风…';
    return '正在听…';
  }

  /// 命令采集是否已**开始过**，或已**在没有结果的情况下结束**。
  ///
  /// 两个动作都是对 [_commandArmed] 的维护，故合并在一处，免得两个调用点
  /// 记住不同的顺序。`review` 不在此列：那是结果已到、等待分派的相位。
  bool _commandCaptureEnded(VoiceActivationController? voice) {
    final phase = voice?.phase;
    if (phase == VoiceActivationPhase.starting ||
        phase == VoiceActivationPhase.recording ||
        phase == VoiceActivationPhase.transcribing) {
      _commandArmed = true;
      return false;
    }
    // 还没开始过：`off` 只是开麦前的起点，不能当成结束。
    if (!_commandArmed) return false;
    // 转写失败但音频还在（`canRetry`）：保留模式，否则同时丢掉重试入口。
    if (phase == VoiceActivationPhase.error && (voice?.canRetry ?? false)) {
      return false;
    }
    // 其余都表示这一轮命令采集已经结束：
    // - `off`：没开监听时的正常收尾（无语音、太短、取消、切后台）；
    // - `listening`：用户本来就开着唤醒监听，命令录完会回到监听态；
    // - `error` / `paused`：麦克风失败或被他方占用。
    // 不退出的话界面会一直宣称「正在听语音命令…」，而采集早已不在。
    return phase == VoiceActivationPhase.off ||
        phase == VoiceActivationPhase.listening ||
        phase == VoiceActivationPhase.error ||
        phase == VoiceActivationPhase.paused;
  }

  /// 宿主投递了新意图（快捷方式、桌面小组件，或已打开页面再点一次）。
  /// 宿主投递了新意图（快捷方式、桌面小组件，或已打开页面再点一次）。
  void _onCommandIntent() {
    final intent = widget.commandIntent;
    if (intent == null || !intent.take()) return;
    if (!mounted) return;
    // 已在命令模式（例如刚录完一条又在录）时按「重录」处理：重新开麦，不叠状态。
    unawaited(_startCommandMode());
  }

  /// 进入命令模式并开麦录一条。
  ///
  /// ## 为什么必须先退出听写才能进入
  ///
  /// 采集会话是**唯一**的（见 `VoiceActivationController` 的设备互斥）：正在
  /// 录音或转写时再开一次只会被前置条件静默忽略，用户看到的是「按了没
  /// 反应」。故先给一条可见提示，而不是假装开了。
  Future<void> _startCommandMode() async {
    if (!_pageActive) return;
    final voice = widget.voiceActivation;
    if (voice == null) {
      setState(() => _hint = const Hint('当前入口不支持语音命令', HintKind.warn));
      return;
    }
    if (_busy || _fillBusy) {
      setState(
        () => _hint = const Hint(
          '正在发送，请稍候…',
          HintKind.info,
          icon: Icons.outbox,
          shortLabel: '正在发送',
        ),
      );
      return;
    }
    if (voice.busy) {
      setState(() => _hint = const Hint('正在录音或转写，请先结束本次输入', HintKind.warn));
      return;
    }

    setState(() {
      _commandMode = true;
      _commandArmed = false;
      _hint = null;
    });

    // 打字光标要收起来：命令模式下用户要说话，不是继续敲字；否则麦克风
    // 采集与键盘同时活跃，用户也不知道该用哪个。
    _focusNode.unfocus();

    await voice.startVoiceCommand();
    if (!mounted || !_commandMode) return;
    // 开麦是异步的，且失败时**不抛异常**（权限被拒 / 设备被占 / 已切后台 /
    // 有未结束的手动录音）。只能从相位看出来：没进入采集相位就退出去，否则
    // 用户会停留在一个没有麦克风的「命令模式」里，以为自己在说话。
    final started =
        voice.phase == VoiceActivationPhase.starting ||
        voice.phase == VoiceActivationPhase.recording;
    if (!started) {
      _exitCommandMode(voice.error ?? '无法开始语音命令录音，请检查麦克风权限后重试', HintKind.warn);
    }
  }

  /// 退出命令模式（不触碰草稿，也不执行命令）。
  ///
  /// [kind] 区分「用户主动取消」（信息）与「采集意外结束」（警告）：后者必须
  /// 让用户知道语音没被听到，前者原因用户自己清楚。
  void _exitCommandMode([String? message, HintKind kind = HintKind.info]) {
    final voice = widget.voiceActivation;
    if (voice?.phase == VoiceActivationPhase.recording ||
        voice?.canRetry == true) {
      voice!.cancelRecording();
    }
    if (!mounted) return;
    setState(() {
      _commandMode = false;
      _commandArmed = false;
      _hint = message == null ? null : Hint(message, kind);
    });
  }

  bool _consumeLocalCommand(
    LocalVoiceCommand command, {
    String sendPhrase = '发送',
  }) {
    if (!mounted ||
        !handsFree ||
        !_pageActive ||
        _busy ||
        _fillBusy ||
        _editBusy ||
        _decideBusy ||
        _accountScope != (widget.submissionAccountId?.call() ?? '')) {
      return false;
    }
    // 相位化口令面（§11.30）：回复轮次里麦克风不关，但只认停止类口令。
    // 其余录音一律丢掉——它们要么是外放的 TTS，要么是「下一句」而当前
    // 轮次还没结束，两者都不能进草稿。
    switch (_handsFreeStage) {
      case ReplyPlaybackStage.idle:
        break;
      case ReplyPlaybackStage.sending:
        // 请求已发出且不可撤销；摇头也没用，不要说成听懂了。
        return false;
      case ReplyPlaybackStage.waiting:
        switch (command) {
          case LocalVoiceCommand.cancelWait:
            _onHandsFreeAvatarReaction(AssistantAvatarReactionType.cancel);
            _stopVoiceReplyWaiting();
            _cueVoiceAction('已停止等待');
            return true;
          case LocalVoiceCommand.replyMuteOnce:
            if (!_currentReply.autoPlay) return false;
            _revokeAutoplayThisRound();
            _cueVoiceAction('本轮不播报', stopsReplyAudio: true);
            return true;
          case LocalVoiceCommand.progress:
            _cueVoiceAction(_replyProgressCue());
            return true;
          case LocalVoiceCommand.help:
            _onVoiceHelpRequested();
            return true;
          case LocalVoiceCommand.modeText:
          case LocalVoiceCommand.modeVoice:
            final voiceMode = command == LocalVoiceCommand.modeVoice;
            if (!_canSwitchDeliveryModeByVoice(voiceMode)) return false;
            _switchDeliveryModeByVoice(voiceMode);
            return true;
          default:
            return false;
        }
      case ReplyPlaybackStage.playing:
        switch (command) {
          case LocalVoiceCommand.skipPlayback:
            _skipReplyPlayback();
            _cueVoiceAction('已跳过剩余播放', stopsReplyAudio: true);
            return true;
          case LocalVoiceCommand.stopPlayback:
            _stopReplyPlaybackAndListen();
            _cueVoiceAction('已停止播报，麦克风已关闭', stopsReplyAudio: true);
            return true;
          case LocalVoiceCommand.replyMuteOnce:
            if (!_currentReply.autoPlay) return false;
            _revokeAutoplayThisRound();
            _cueVoiceAction('本轮不播报', stopsReplyAudio: true);
            return true;
          default:
            return false;
        }
    }
    final session = _continuousSession;
    final token = session.pendingToken;
    if (token == null || token.baseRevision != session.revision) return false;
    bool consume(VoidCallback action) {
      if (!session.discardUtterance(token)) return false;
      final voice = widget.voiceActivation!;
      if (voice.phase == VoiceActivationPhase.review) {
        voice.acknowledgeTranscript(voice.transcriptRevision);
      }
      action();
      return true;
    }

    switch (command) {
      case LocalVoiceCommand.send:
        if (_fillMode ||
            session.stageTranscript(token, sendPhrase) !=
                VoiceStageOutcome.staged) {
          return false;
        }
        unawaited(_applySend(session.staged!));
        return true;
      case LocalVoiceCommand.skip:
        if (!_decisions.hasUnresolved) return false;
        return consume(() {
          _skipUnresolvedUtterance();
          _cueVoiceAction('已跳过没听清的那句');
        });
      case LocalVoiceCommand.pause:
        if (_decisions.hasRerecordTarget || _editSession.hasPending) {
          return false;
        }
        // 暂停的听觉确认由采集反馈（`_HandsFreeCue.paused`）统一给。
        return consume(() => unawaited(_toggleContinuousPause()));
      case LocalVoiceCommand.replay:
        if (_decisions.hasUnresolved ||
            _decisions.hasRerecordTarget ||
            _editSession.hasPending ||
            _currentReply.loading ||
            _selectingReply ||
            _displayedReplyAudio.isEmpty ||
            widget.loadVoiceReplyMedia == null ||
            widget.createVoiceReplyPlayer == null) {
          return false;
        }
        return consume(() {
          _replayVoiceReply();
          _cueVoiceAction('正在重播回复');
        });
      case LocalVoiceCommand.progress:
        return consume(() => _cueVoiceAction(_replyProgressCue()));
      case LocalVoiceCommand.help:
        return consume(_onVoiceHelpRequested);
      case LocalVoiceCommand.modeText:
      case LocalVoiceCommand.modeVoice:
        final voiceMode = command == LocalVoiceCommand.modeVoice;
        if (!_canSwitchDeliveryModeByVoice(voiceMode)) return false;
        // 口令本身不能变成草稿正文：先丢弃这句再换形态。
        return consume(() => _switchDeliveryModeByVoice(voiceMode));
      case LocalVoiceCommand.skipPlayback ||
          LocalVoiceCommand.stopPlayback ||
          LocalVoiceCommand.cancelWait ||
          LocalVoiceCommand.replyMuteOnce:
        // 停止类口令只在回复轮次生效（上面已分流）。
        return false;
    }
  }

  /// 当前进度的一句固定短句（§11.47）。
  ///
  /// 只用闭集措辞：不念工具名、文件名、查询词或任何服务端动态文本。
  String _replyProgressCue() {
    if (!_currentReply.loading) return '现在没有在处理';
    final steps = _selectedTurn == null
        ? _currentReply.steps
        : const <ReplyStep>[];
    final running = assistantRunningStep(steps);
    if (running != null) return _replyActionCue(running.action);
    return '还在处理，请稍等';
  }

  /// 本页是否可以执行「文字模式 / 通话模式」（§11.47）。
  ///
  /// 只有助手页有两种交付形态；悬浮窗只有一种布局，口令不生效、仍按转写
  /// 处理（已经是目标形态时不空转）。
  bool _canSwitchDeliveryModeByVoice(bool voiceMode) => false;

  /// 「文字模式 / 通话模式」：换形态并出声确认（由助手页实现）。
  void _switchDeliveryModeByVoice(bool voiceMode) {}

  /// 「我能做什么」口令：打开口令清单并出声确认（由助手页实现）。
  void _onVoiceHelpRequested() {}

  bool get _canVoiceReplayAction =>
      handsFree &&
      _pageActive &&
      !_busy &&
      !_fillBusy &&
      !_selectingReply &&
      !_currentReply.loading &&
      (widget.submissionAccountId?.call() ?? '') == _currentReply.accountId &&
      _displayedReplyAudio.isNotEmpty &&
      widget.loadVoiceReplyMedia != null &&
      widget.createVoiceReplyPlayer != null;

  List<HandsFreeTurn> get _earlierVoiceTurns => _groupTurns
      .where((turn) => turn.turnId != _currentReply.turnId)
      .toList(growable: false);

  List<AgentFileItem> get _voiceAudioEntities {
    final files = _displayedReplyAudio;
    if (files.isEmpty) return const [];
    return mediaPlaybackQueue(files.first, files, orderedTts: true);
  }

  String get _voiceUiRevision => [
    _voiceActionEpoch,
    _attachments.revision,
    _continuousSession.revision,
    _currentReply.turnId,
    _currentReply.audio.length,
    _selectedTurn?.turnId ?? '',
    _historyExpanded ? 1 : 0,
    _editSession.lastChanges.length,
    _continuousSession.phase.name,
  ].join(':');

  VoiceActionSnapshot _voiceActionSnapshot() {
    final available = <VoiceUiAction>{};
    final entities = <VoiceActionEntityType, List<VoiceActionEntity>>{};
    final canOperate = _pageActive && !_busy && !_fillBusy && !_fillMode;

    final audioQueue = _voiceAudioEntities;
    final audio = <VoiceActionEntity>[];
    for (var i = 0; i < audioQueue.length; i++) {
      final file = audioQueue[i];
      audio.add(
        VoiceActionEntity(
          id: _voiceAudioEntityId(file, i + 1),
          type: VoiceActionEntityType.audio,
          ordinal: i + 1,
          label: file.displayName.isNotEmpty ? file.displayName : file.fileName,
          aliases: [
            if (file.fileName.isNotEmpty) file.fileName,
            if (file.displayName.isNotEmpty) file.displayName,
          ],
          enabled: !file.isDeleted && (file.ufsFileId ?? '').isNotEmpty,
        ),
      );
    }
    entities[VoiceActionEntityType.audio] = List.unmodifiable(audio);
    if (_canVoiceReplayAction) {
      available.add(VoiceUiAction.replyReplay);
      if (audio.isNotEmpty) available.add(VoiceUiAction.replyPlaySegment);
    }

    final earlier = _earlierVoiceTurns;
    final history = <VoiceActionEntity>[];
    for (var i = 0; i < earlier.length; i++) {
      final turn = earlier[i];
      final input = turn.input.trim();
      final reply = turn.reply.trim();
      history.add(
        VoiceActionEntity(
          id: _voiceUiSafeEntityId(turn.turnId, 'history:${i + 1}'),
          type: VoiceActionEntityType.history,
          ordinal: i + 1,
          label: input.isNotEmpty
              ? input
              : (reply.isNotEmpty ? reply : '第${i + 1}轮'),
        ),
      );
    }
    entities[VoiceActionEntityType.history] = List.unmodifiable(history);
    final canSelectHistory = !_selectingReply && !_busy && !_fillBusy;
    if (canSelectHistory && _selectedTurn != null) {
      available.add(VoiceUiAction.historyReturnLatest);
    }
    if (canSelectHistory && _selectedTurn == null && earlier.isNotEmpty) {
      available.add(
        _historyExpanded
            ? VoiceUiAction.historyCollapse
            : VoiceUiAction.historyExpand,
      );
      available.add(VoiceUiAction.historySelect);
    }

    final attachmentEntries = _attachments.entries();
    final visibleAttachments = _attachments.visibleCount;
    final attachments = <VoiceActionEntity>[];
    for (
      var i = 0;
      i < visibleAttachments && i < attachmentEntries.length;
      i++
    ) {
      final entry = attachmentEntries[i];
      attachments.add(
        VoiceActionEntity(
          id: 'att:${entry.key}',
          type: VoiceActionEntityType.attachment,
          ordinal: i + 1,
          label: entry.file.name,
          aliases: [entry.file.name],
        ),
      );
    }
    entities[VoiceActionEntityType.attachment] = List.unmodifiable(attachments);
    if (canOperate && !_attachments.loading) {
      if (attachments.isNotEmpty) {
        available.add(VoiceUiAction.attachmentRemove);
      }
      if (_attachments.hasHidden) {
        available.add(VoiceUiAction.attachmentExpand);
      }
      if (_attachments.expanded &&
          _attachments.count > kOverlayMaxVisibleAttachments) {
        available.add(VoiceUiAction.attachmentCollapse);
      }
    }

    final voice = widget.voiceActivation;
    if (canOperate) {
      if (_continuousActive && !_handsFreeManaged) {
        available.add(VoiceUiAction.captureStop);
        final paused =
            _continuousSession.phase == ContinuousVoicePhase.paused ||
            (voice?.continuousIdle ?? false);
        available.add(
          paused ? VoiceUiAction.captureResume : VoiceUiAction.capturePause,
        );
      } else if (!_continuousActive &&
          !_handsFreeManaged &&
          !_commandMode &&
          voice != null) {
        available.add(VoiceUiAction.captureStart);
      }
      if (!_editBusy &&
          (_editSession.lastChanges.isNotEmpty ||
              _editSession.retryInstruction != null)) {
        available.add(VoiceUiAction.editUndo);
      }
      if (!_editBusy && _editSession.retryInstruction != null) {
        available.add(VoiceUiAction.editRetry);
      }
      if (voice?.canRetry == true && !_handsFreeManaged) {
        available.add(VoiceUiAction.transcriptionRetry);
        available.add(VoiceUiAction.utteranceRerecord);
      }
      if (_continuousSession.hasUndo) {
        available.add(VoiceUiAction.draftUndo);
      }
      if (_handsFreeManaged) {
        available.add(VoiceUiAction.replyStop);
        available.add(VoiceUiAction.replySkip);
        if (_currentReply.autoPlay) {
          available.add(VoiceUiAction.replyMuteOnce);
        }
      }
    }

    return VoiceActionSnapshot(available: available, entities: entities);
  }

  VoiceActionParseResult? _resolvePendingVoiceAction(String text) {
    final snapshot = _voiceActionSnapshot();
    final confirmation = _pendingVoiceConfirmation;
    if (confirmation != null) {
      final result = resolveVoiceActionConfirmation(
        confirmation,
        text,
        snapshot,
      );
      _pendingVoiceConfirmation = null;
      if (result is! VoiceActionNotMatched) return result;
    }
    final pending = _pendingVoiceAction;
    if (pending != null) {
      final result = resolveVoiceActionClarification(pending, text, snapshot);
      if (result is VoiceActionNotMatched) {
        _pendingVoiceAction = null;
        return null;
      }
      return result;
    }
    return null;
  }

  VoiceActionParseResult? _parseLocalVoiceAction(String text) {
    final pendingResult = _resolvePendingVoiceAction(text);
    if (pendingResult != null) return pendingResult;
    final snapshot = _voiceActionSnapshot();
    final result = parseVoiceAction(text, snapshot);
    return result is VoiceActionNotMatched ? null : result;
  }

  void _handleLocalVoiceAction(
    VoiceActionParseResult result, {
    bool remote = false,
  }) {
    final source = remote ? '远端' : '本地';
    switch (result) {
      case VoiceActionMatched():
        _pendingVoiceAction = null;
        _pendingVoiceConfirmation = null;
        _localVoiceParseNotice =
            '$source识别：${_describeVoiceActionCommand(result.command)}';
        if (result.command.requiresConfirmation) {
          final pending = VoiceActionConfirmationPending(
            command: result.command,
            message: _voiceActionConfirmationMessage(result.command),
          );
          _pendingVoiceConfirmation = pending;
          _hint = Hint(pending.message, HintKind.warn);
          return;
        }
        _executeVoiceAction(result.command);
      case VoiceActionClarification():
        _pendingVoiceConfirmation = null;
        _pendingVoiceAction = VoiceActionPending(
          action: result.action,
          entityType: result.entityType,
          candidates: result.candidates,
          message: result.message,
        );
        _localVoiceParseNotice =
            '$source识别：${_voiceActionLabel(result.action)}（等待选择对象）';
        _hint = Hint(result.message, HintKind.info);
      case VoiceActionUnavailable():
        _pendingVoiceAction = null;
        _pendingVoiceConfirmation = null;
        _localVoiceParseNotice =
            '$source识别：${_voiceActionLabel(result.action)}（当前不可用）';
        _hint = Hint(result.message, HintKind.warn);
      case VoiceActionCancelled():
        _pendingVoiceAction = null;
        _pendingVoiceConfirmation = null;
        _localVoiceParseNotice = '$source识别：取消选择';
        _hint = const Hint('已取消选择', HintKind.info, icon: Icons.cancel_outlined);
      case VoiceActionNotMatched():
        break;
    }
  }

  String _voiceActionLabel(VoiceUiAction action) => switch (action) {
    VoiceUiAction.captureStart => '开始听写',
    VoiceUiAction.capturePause => '暂停听写',
    VoiceUiAction.captureResume => '继续听写',
    VoiceUiAction.captureStop => '结束听写',
    VoiceUiAction.replyReplay => '重播回复',
    VoiceUiAction.replyPlaySegment => '播放指定语音',
    VoiceUiAction.replyStop => '停止播放',
    VoiceUiAction.replySkip => '跳过剩余播放',
    VoiceUiAction.replyMuteOnce => '本轮不播报',
    VoiceUiAction.historyReturnLatest => '回到最新',
    VoiceUiAction.historyExpand => '展开更早的对话',
    VoiceUiAction.historyCollapse => '收起更早的对话',
    VoiceUiAction.historySelect => '查看历史对话',
    VoiceUiAction.editUndo => '撤销改写',
    VoiceUiAction.editRetry => '重试改写',
    VoiceUiAction.transcriptionRetry => '重试转写',
    VoiceUiAction.utteranceRerecord => '重说这一句',
    VoiceUiAction.draftUndo => '撤销上一句语音追加',
    VoiceUiAction.attachmentRemove => '移除附件',
    VoiceUiAction.attachmentExpand => '展开附件',
    VoiceUiAction.attachmentCollapse => '收起附件',
  };

  String _describeVoiceActionCommand(VoiceActionCommand command) {
    final action = _voiceActionLabel(command.action);
    final entity = command.entity;
    if (entity == null) return action;
    final cleaned = entity.label.replaceAll(RegExp(r'[\r\n\t]+'), ' ').trim();
    final short = cleaned.length <= 16
        ? cleaned
        : '${cleaned.substring(0, 16)}…';
    final ordinal = command.ordinal ?? entity.ordinal;
    final unit = switch (entity.type) {
      VoiceActionEntityType.audio => '段',
      VoiceActionEntityType.history => '条',
      VoiceActionEntityType.attachment => '个',
    };
    return '$action：第 $ordinal $unit${short.isEmpty ? '' : '「$short」'}';
  }

  String _voiceActionConfirmationMessage(VoiceActionCommand command) {
    final entity = command.entity;
    if (command.action == VoiceUiAction.attachmentRemove && entity != null) {
      return '确认移除附件「${entity.label}」吗？说“确认”或“取消”';
    }
    return '确认执行这个操作吗？说“确认”或“取消”';
  }

  void _executeVoiceAction(VoiceActionCommand command) {
    final entity = command.entity;
    // 语音（本地或远端）触发的动作必须出声确认：免手场景里用户不看屏，
    // 页面上的 Hint / 状态行只是冗余。未真正执行（目标缺失/已变化）不确认。
    String? cue;
    switch (command.action) {
      case VoiceUiAction.captureStart:
        unawaited(_startContinuousMode());
        cue = '已开始听写';
      case VoiceUiAction.capturePause:
      case VoiceUiAction.captureResume:
        // 暂停/继续的确认由采集反馈（`_HandsFreeCue.paused` 等）统一给。
        unawaited(_toggleContinuousPause());
      case VoiceUiAction.captureStop:
        unawaited(_stopContinuousMode());
        cue = '已结束听写';
      case VoiceUiAction.replyReplay:
        _replayVoiceReply();
        cue = '正在重播回复';
      case VoiceUiAction.replyPlaySegment:
        if (entity == null) return;
        _replayVoiceReply(startIndex: entity.ordinal - 1);
        cue = '正在播放这一段';
      case VoiceUiAction.replyStop:
        _stopReplyPlaybackAndListen();
        cue = '已停止播报，麦克风已关闭';
      case VoiceUiAction.replySkip:
        _skipReplyPlayback();
        cue = '已跳过剩余播放';
      case VoiceUiAction.replyMuteOnce:
        _revokeAutoplayThisRound();
        cue = '本轮不播报';
      case VoiceUiAction.historyReturnLatest:
        _hint = const Hint('已回到最新', HintKind.info, icon: Icons.south);
        unawaited(_selectTurnFromHistory(null));
        cue = '已回到最新';
      case VoiceUiAction.historyExpand:
        _historyExpanded = true;
        _hint = const Hint(
          '已展开更早的对话',
          HintKind.info,
          icon: Icons.expand_more,
          shortLabel: '已展开',
        );
        cue = '已展开更早的对话';
      case VoiceUiAction.historyCollapse:
        _historyExpanded = false;
        _hint = const Hint(
          '已收起更早的对话',
          HintKind.info,
          icon: Icons.expand_less,
          shortLabel: '已收起',
        );
        cue = '已收起更早的对话';
      case VoiceUiAction.historySelect:
        if (entity == null) return;
        HandsFreeTurn? turn;
        for (final item in _earlierVoiceTurns) {
          if (item.turnId == entity.id) {
            turn = item;
            break;
          }
        }
        if (turn == null) {
          _hint = const Hint('这条对话已变化，请重新说一次', HintKind.warn);
          return;
        }
        _hint = Hint(
          '正在查看第 ${entity.ordinal} 条历史对话',
          HintKind.info,
          icon: Icons.history_outlined,
          shortLabel: '正在查看历史',
        );
        unawaited(_selectTurnFromHistory(turn));
        cue = '正在查看这条历史对话';
      case VoiceUiAction.editUndo:
        _undoEdit();
        cue = '已撤销改写';
      case VoiceUiAction.editRetry:
        final instruction = _editSession.retryInstruction;
        if (instruction == null) return;
        unawaited(_runDraftEdit(instruction: instruction));
        cue = '正在重试改写';
      case VoiceUiAction.transcriptionRetry:
        _retryTranscriptionFromUi();
        cue = '正在重试转写';
      case VoiceUiAction.utteranceRerecord:
        _discardTranscription(
          _continuousSession.pendingToken,
          reaction: AssistantAvatarReactionType.rerecord,
        );
        cue = '请重新说这一句';
      case VoiceUiAction.draftUndo:
        _undoVoiceAppend();
        cue = '已撤销上一句';
      case VoiceUiAction.attachmentRemove:
        if (entity == null) return;
        final key = entity.id.startsWith('att:')
            ? int.tryParse(entity.id.substring(4))
            : null;
        final index = key == null ? -1 : _attachments.indexOfKey(key);
        final files = _attachments.snapshot();
        if (index < 0 ||
            index >= files.length ||
            files[index].name != entity.label) {
          _hint = const Hint('附件已变化，请重新说一次', HintKind.warn);
          return;
        }
        _attachments.removeAt(index);
        _hint = Hint(
          '已移除附件：${entity.label}',
          HintKind.info,
          icon: Icons.attach_file,
          shortLabel: '已移除附件',
        );
        cue = '已移除附件';
      case VoiceUiAction.attachmentExpand:
        _attachments.setExpanded(true);
        _hint = const Hint(
          '已展开全部附件',
          HintKind.info,
          icon: Icons.expand_more,
          shortLabel: '已展开附件',
        );
        cue = '已展开全部附件';
      case VoiceUiAction.attachmentCollapse:
        _attachments.setExpanded(false);
        _hint = const Hint(
          '已收起附件',
          HintKind.info,
          icon: Icons.expand_less,
          shortLabel: '已收起附件',
        );
        cue = '已收起附件';
    }
    if (cue != null) {
      _cueVoiceAction(
        cue,
        stopsReplyAudio:
            command.action == VoiceUiAction.replyMuteOnce ||
            command.action == VoiceUiAction.replySkip ||
            command.action == VoiceUiAction.replyStop,
      );
    }
  }

  /// 播报/等待期听到一段话但没命中口令（§11.30）。
  ///
  /// 播报期静默丢弃：那多半是喇叭自己，不该弹提示；等待期必须回一句，
  /// 否则用户会以为这句话进去了。
  void _onReplyUtteranceIgnored() {
    if (!mounted || !_pageActive) return;
    // 状态提示语音的外放：这是喇叭自己，不是用户说的，不弹提示。
    if (_statusTtsSpeaking) return;
    if (_handsFreeStage != ReplyPlaybackStage.waiting) return;
    // 用状态行而不是回复区的小字：免手页的回复区在等回复时可能整块隐藏，
    // 而“这句话没被收”必须被看到（否则用户会以为在排队）。
    const notice = '正在等回复，这句没有收；可以说“算了”或“不播了”';
    if (_handsFreeNotice != notice) {
      setState(() => _handsFreeNotice = notice);
    }
    if (_ignoredCueCooldown?.isActive ?? false) return;
    _ignoredCueCooldown = Timer(const Duration(seconds: 3), () {
      _ignoredCueCooldown = null;
    });
    _handsFreeCue(_HandsFreeCue.ignored);
  }

  /// 显式开启连续听写（默认关闭；不允许唤醒词或听写入口隐式开启）。
  Future<void> _startContinuousMode() async {
    if (!_pageActive) return;
    final voice = widget.voiceActivation;
    if (voice == null) {
      setState(() => _hint = const Hint('当前入口不支持语音输入', HintKind.warn));
      return;
    }
    if (_busy || _fillBusy) {
      setState(
        () => _hint = const Hint(
          '正在发送，请稍候…',
          HintKind.info,
          icon: Icons.outbox,
          shortLabel: '正在发送',
        ),
      );
      return;
    }
    if (_continuousActive) return;
    if (handsFree) {
      _stopStatusTts();
      _replyPlayback.begin(
        stage: ReplyPlaybackStage.idle,
        resumeListening: true,
        monitoring: _roundMonitoring,
        leaseRevision: voice.leaseLossRevision,
      );
      _handsFreeNotice = null;
      _currentReply.stopPlayback();
      // 重开监听清掉上一轮遗留的租约/播放提示，设备已恢复时不能继续显示旧原因。
      _currentReply.setHint(null);
      _historyPlaybackHint = null;
      _onPresentationChanged();
    }
    _logHandsFree('开始听写');
    if (_commandMode) _exitCommandMode();
    _focusNode.unfocus();
    _hint = null;
    _localVoiceParseNotice = null;
    await _capture.start(
      voice,
      stopPlayback: handsFree && _voiceReplyPlayerControl.attached
          ? _voiceReplyPlayerControl.stop
          : null,
      onLocalCommand: handsFree ? _consumeLocalCommand : null,
      onPlaybackFailure: () => _pauseReplyLoop('无法停止回复播放'),
    );
  }

  /// 暂停 / 恢复连续听写（暂停只关麦，草稿与撤销历史保留）。
  Future<void> _toggleContinuousPause() async {
    final voice = widget.voiceActivation;
    if (voice == null || !_continuousActive || !_pageActive) return;
    if (handsFree && _handsFreeManaged) {
      _capture.suppressListening();
      _pauseReplyLoop('已暂停监听');
      return;
    }
    if (handsFree && !voice.continuousMode) {
      _capture.detach();
      await _startContinuousMode();
      return;
    }
    if (handsFree) _stopStatusTts();
    await _capture.togglePause(voice);
  }

  Future<void> _stopContinuousMode() async {
    if (!_continuousActive) return;
    _pendingVoiceAction = null;
    _pendingVoiceConfirmation = null;
    _localVoiceParseNotice = null;
    final stopping = _capture.stop(
      widget.voiceActivation,
      handsFree: handsFree,
    );
    if (handsFree) {
      _invalidateHandsFree();
      _handsFreeNotice = '已结束采集';
      _currentReply.stopPlayback();
      _onPresentationChanged();
    }
    final unresolved = _decisions.hasUnresolved;
    _logHandsFree('结束听写', {'unresolved': unresolved});
    setState(
      () => _hint = Hint(
        unresolved ? '已结束连续听写；草稿已保留，上一句还没处理完（重新开麦后可重说或跳过）' : '已结束连续听写；草稿已保留',
        unresolved ? HintKind.warn : HintKind.info,
      ),
    );
    await Future.wait([
      stopping,
      if (handsFree) _voiceReplyPlayerControl.stop(),
    ]);
  }

  void _cancelInFlightVoice(String reason) => _capture.cancelActions(reason);

  _VoiceActionScope _captureVoiceAction() => _VoiceActionScope(
    epoch: _voiceActionEpoch,
    accountId: widget.submissionAccountId?.call() ?? '',
    sessionId: _voiceSessionId,
    baseRevision: _continuousSession.revision,
    attachmentVersion: _attachments.revision,
    draftText: _continuousSession.text,
    staged: _continuousSession.staged,
    voice: widget.voiceActivation,
    transcriptRevision: widget.voiceActivation?.transcriptRevision,
    transcript: widget.voiceActivation?.transcript,
  );

  bool _voiceScopeCurrent(_VoiceActionScope scope) {
    if (!mounted || !_pageActive || scope.epoch != _voiceActionEpoch) {
      return false;
    }
    // 账号 getter 可能先于 widget 重建发生变化，返回时也必须核对。
    if (_syncAccountScope()) return false;
    return scope.accountId == (widget.submissionAccountId?.call() ?? '') &&
        scope.sessionId == _voiceSessionId &&
        scope.baseRevision == _continuousSession.revision &&
        scope.draftText == _continuousSession.text &&
        identical(scope.staged, _continuousSession.staged) &&
        identical(scope.voice, widget.voiceActivation) &&
        scope.transcriptRevision ==
            widget.voiceActivation?.transcriptRevision &&
        scope.transcript == widget.voiceActivation?.transcript;
  }

  /// 只消费本次改写持有的暂存和转写；重试按钮没有待消费的新句子。
  /// 只消费本次改写持有的暂存和转写；重试按钮没有待消费的新句子。
  void _consumeEditTranscript(_VoiceActionScope scope) {
    if (scope.staged == null) return;
    _continuousSession.releaseStaged();
    scope.voice?.acknowledgeTranscript(scope.transcriptRevision!);
  }

  /// 切换账号/会话后清空语音恢复上下文并换新会话 ID。
  ///
  /// 上一账号的未完成问题、候选与改写要求一律不作数：既不能跨账号执行，
  /// 也不能让它们的 `baseRevision` 在新账号的草稿上生效。
  void _resetVoiceSession(String reason, {bool showHint = true}) {
    _resetCaptureFeedback();
    _resetHandsFreeCueState();
    _stopStatusTts();
    _pageActivityEpoch++;
    _pendingVoiceAction = null;
    _pendingVoiceConfirmation = null;
    _localVoiceParseNotice = null;
    _cancelVoiceReply();
    _capture.reset(reason, newSession: true);
    _groupTurns = const [];
    _replyAudioByTurn.clear();
    _turnsEpoch++;
    _historyExpanded = false;
    // 上一账号的转写不能落进新账号的草稿：先丢弃结果再停采集，否则控制器里
    // 残留的 transcript 会在「非连续模式」分支被当作正文追加。
    widget.voiceActivation?.discardTranscript();
    unawaited(widget.voiceActivation?.stopContinuous() ?? Future<void>.value());
    setState(() {
      if (showHint) _hint = Hint(reason, HintKind.warn);
    });
  }

  /// 账号是否已切换；切换时清空上一账号的语音恢复上下文。
  /// 账号是否已切换；切换时清空上一账号的语音恢复上下文。
  bool _syncAccountScope() {
    final account = widget.submissionAccountId?.call() ?? '';
    final previous = _accountScope;
    _accountScope = account;
    if (previous == null || previous == account) return false;
    // 首次身份从加载中变为已知时也清理旧语音，但保留剪贴板等入口错误。
    _resetVoiceSession('账号已切换，已丢弃上一账号未完成的语音', showHint: previous.isNotEmpty);
    return true;
  }

  /// 撤销上一句仍可撤销的语音追加。
  /// 撤销上一句仍可撤销的语音追加。
  void _undoVoiceAppend() {
    if (!_continuousSession.undo()) {
      setState(
        () => _hint = const Hint(
          '暂无可撤销的语音追加',
          HintKind.info,
          icon: Icons.undo,
          shortLabel: '无可撤销',
        ),
      );
      return;
    }
    _syncDraftFromSession();
    setState(
      () => _hint = const Hint(
        '已撤销上一句语音追加',
        HintKind.info,
        icon: Icons.undo,
        shortLabel: '已撤销',
      ),
    );
  }

  void _startVoiceDecision() {
    final decide = widget.voiceDecide;
    if (decide == null || _syncAccountScope()) return;
    final scope = _captureVoiceAction();
    final cancellable = widget.voiceDecideCancellable;
    final snapshot = _voiceActionSnapshot();
    final ui = handsFree && snapshot.available.isNotEmpty
        ? snapshot.toVoiceUiContext(revision: _voiceUiRevision)
        : null;
    unawaited(
      _decisions.run(
        sessionId: scope.sessionId,
        handsFree: handsFree,
        ui: ui,
        canEdit: () => widget.voiceEdit != null,
        isCurrent: () => _voiceScopeCurrent(scope),
        decide: (request, signal) => cancellable != null
            ? cancellable(request, signal)
            : decide(request),
        onResponse: (response) => _logHandsFree('决策', {
          'intent': response.topIntent.name,
          if (response.action != null) 'action': response.action!.name,
          'clarify': response.requiresClarification,
          'negated': response.negatedOrConditional.name,
          'compound': response.compoundOrAmbiguous.name,
        }),
        consume: (result) => _consumeDecision(result, scope),
        onFinished: _onSessionChanged,
      ),
    );
  }

  Future<void> _consumeDecision(
    VoiceDecisionResult result,
    _VoiceActionScope scope,
  ) async {
    // 发送和改写持有暂存句，必须由对应流程在授权或改写后消费转写。
    if (result is VoiceSendRequested) {
      return _applySend(
        result.utterance,
        attachmentVersion: scope.attachmentVersion,
      );
    }
    if (result is VoiceEditRequested) {
      await _runDraftEdit(instruction: result.instruction);
      return;
    }
    scope.voice?.acknowledgeTranscript(scope.transcriptRevision!);
    if (result is VoiceUiClarificationRequested) {
      final resolution = resolveVoiceUiClarification(
        result.payload,
        _voiceActionSnapshot(),
      );
      switch (resolution) {
        case VoiceActionClarification():
          _pendingVoiceConfirmation = null;
          _pendingVoiceAction = VoiceActionPending(
            action: resolution.action,
            entityType: resolution.entityType,
            candidates: resolution.candidates,
            message: resolution.message,
            requiresConfirmation: voiceUiActionNeedsConfirmation(
              resolution.action,
            ),
          );
          _localVoiceParseNotice =
              '远端识别：${_voiceActionLabel(resolution.action)}（等待选择对象）';
          _hint = Hint(resolution.message, HintKind.info);
        case VoiceActionMatched():
          _handleLocalVoiceAction(resolution, remote: true);
        case VoiceActionUnavailable():
          _pendingVoiceAction = null;
          _pendingVoiceConfirmation = null;
          _localVoiceParseNotice =
              '远端识别：${_voiceActionLabel(resolution.action)}（当前不可用）';
          _hint = Hint(resolution.message, HintKind.warn);
        case VoiceActionCancelled():
          _pendingVoiceAction = null;
          _pendingVoiceConfirmation = null;
          _localVoiceParseNotice = '远端识别：取消选择';
          _hint = const Hint(
            '已取消选择',
            HintKind.info,
            icon: Icons.cancel_outlined,
          );
        case VoiceActionNotMatched():
          _pendingVoiceAction = null;
          _pendingVoiceConfirmation = null;
          _localVoiceParseNotice = '远端识别：页面状态已变化';
          _hint = const Hint('页面状态已变化，请重新说一次', HintKind.warn);
      }
      return;
    }
    if (result is VoiceUiActionRequested) {
      final resolution = resolveVoiceUiAction(
        result.payload,
        _voiceActionSnapshot(),
      );
      if (resolution is VoiceActionNotMatched) {
        _pendingVoiceAction = null;
        _pendingVoiceConfirmation = null;
        _localVoiceParseNotice = '远端识别：页面状态已变化';
        _hint = const Hint('页面状态已变化，请重新说一次', HintKind.warn);
      } else {
        _handleLocalVoiceAction(resolution, remote: true);
      }
      return;
    }
    if (result is VoiceQuestionRequested) {
      final question = result.question;
      _logHandsFree('问题整合', {
        'auto_submit': question.autoSubmit,
        'changes': question.changes.length,
        'warnings': question.warnings.length,
      });
      _syncDraftFromSession();
      if (question.autoSubmit) {
        setState(() => _hint = null);
        await _claimAndSubmit(automatic: true);
        return;
      }
      final warnings = question.warnings;
      final showWarnings =
          _editSession.lastChanges.isEmpty && warnings.isNotEmpty;
      setState(() {
        _hint = Hint(
          showWarnings
              ? '已整合为问题并填入草稿：${warnings.join('；')}'
              : '已整合为问题并填入草稿，请确认后发送',
          showWarnings ? HintKind.warn : HintKind.info,
        );
      });
      _onHandsFreeDraftReview();
      return;
    }
    if (result is VoiceDecisionFailed) {
      final category = result.category;
      _logHandsFree('决策失败', {'category': category?.name ?? 'unknown'});
      final message = _failureMessage(category ?? VoiceErrorCategory.unknown);
      _hint = Hint(
        canRepeatVoiceRequest(category)
            ? '$message；草稿未变，可重新说一次'
            : '$message；草稿未变',
        HintKind.warn,
      );
      return;
    }
    final applied = result as VoiceDecisionApplied;
    switch (applied.effect) {
      case VoiceDecisionEffect.appended:
        _syncDraftFromSession();
        _hint = Hint(
          '已追加：${applied.detail}',
          HintKind.info,
          icon: Icons.playlist_add,
          shortLabel: '已追加',
        );
      case VoiceDecisionEffect.edited:
        _syncDraftFromSession();
        _hint = _editHint(changed: _editSession.lastChanges.isNotEmpty);
        if (_editSession.lastChanges.isNotEmpty) _onHandsFreeDraftReview();
      case VoiceDecisionEffect.duplicate:
        _hint = const Hint(
          '与上一句重复，未重复追加',
          HintKind.info,
          icon: Icons.copy_all,
          shortLabel: '与上一句重复',
        );
      case VoiceDecisionEffect.stale:
        _hint = Hint(applied.detail ?? '这句结果已过期，草稿未变', HintKind.warn);
      case VoiceDecisionEffect.noStaged:
        _hint = const Hint('这句语音已结束，未写入草稿', HintKind.warn);
      case VoiceDecisionEffect.undone:
        _syncDraftFromSession();
        _hint = const Hint(
          '已撤销上一句语音追加',
          HintKind.info,
          icon: Icons.undo,
          shortLabel: '已撤销',
        );
      case VoiceDecisionEffect.nothingToUndo:
        _hint = const Hint(
          '没有可撤销的语音追加',
          HintKind.info,
          icon: Icons.undo,
          shortLabel: '无可撤销',
        );
      case VoiceDecisionEffect.cancel:
        return _applyCancel();
      case VoiceDecisionEffect.promptSend:
        final hint = widget.voiceSendSettings?.enabled == true
            ? '要发送当前草稿，请单独说“确认”或点发送按钮'
            : '要发送当前草稿，请点发送按钮';
        _hint = Hint(hint, HintKind.info);
      case VoiceDecisionEffect.repeat:
        _hint = null;
      case VoiceDecisionEffect.noRerecordTarget:
        _hint = Hint(applied.detail ?? '没有可替换的语音追加', HintKind.warn);
    }
  }

  /// 严格发送：本地识别和远端意图共用整句匹配及领域资格。
  ///
  /// 确认句已暂存而从未进入正文；授权后在同一同步流程里释放暂存、消费控制器
  /// 结果、认领事务并提交。未授权时不追加、不发送，把本句留给重说/跳过。
  Future<void> _applySend(
    VoiceStagedUtterance utterance, {
    int? attachmentVersion,
  }) async {
    final session = _continuousSession;
    final voice = widget.voiceActivation;
    final settings = widget.voiceSendSettings;
    if (settings == null || !settings.enabled) {
      if (handsFree) {
        session.releaseStaged();
        voice?.acknowledgeTranscript(voice.transcriptRevision);
        setState(() => _hint = const Hint('当前为手动发送，请点发送按钮', HintKind.info));
        return;
      }
      // 未启用时「发送」没有特殊含义：与 V1 一致按普通听写保留为正文。
      session.commitStaged(expectedUtteranceId: utterance.utteranceId);
      voice?.acknowledgeTranscript(voice.transcriptRevision);
      _syncDraftFromSession();
      setState(() => _hint = const Hint('语音发送未启用，「发送」只作为正文保留', HintKind.warn));
      return;
    }
    if (widget.submissionStore == null) {
      session.releaseStaged();
      voice?.acknowledgeTranscript(voice.transcriptRevision);
      setState(() => _hint = const Hint('语音发送未接入提交事务，未自动发送', HintKind.warn));
      return;
    }
    final authorization = _authorizeStrictSend(
      rawTranscript: utterance.text,
      draftText: session.text,
    );
    // 无论拒绝与否，确认短语都不能进入草稿。
    session.releaseStaged();
    voice?.acknowledgeTranscript(voice.transcriptRevision);
    if (!authorization.allowed) {
      if (authorization.rejection == VoiceSendRejection.notStrictMatch) {
        // 模型说是发送、但整句不是纯确认：不轻信分数，要求用户重说或跳过。
        _decisions.beginReentry(
          utteranceId: utterance.utteranceId,
          baseRevision: utterance.baseRevision,
          originalText: utterance.text,
          reason: VoiceReentryReason.unsupported,
          intent: VoiceIntent.send,
        );
      }
      setState(
        () => _hint = Hint(
          _autoSendRejectionText(authorization.rejection),
          HintKind.warn,
        ),
      );
      return;
    }
    // 决策期间换过附件时仍消费本句，避免卡在复核相位，但必须重新确认。
    if ((attachmentVersion != null &&
            attachmentVersion != _attachments.revision) ||
        !authorization.validFor(
          VoiceSendContext(
            accountId: widget.submissionAccountId?.call() ?? '',
            sessionId: _voiceSessionId,
            draftText: session.text.trim(),
            revision: session.revision,
            echoedRevision: session.revision,
            attachmentVersion: _attachments.revision,
            recoveryEpoch: _decisions.epoch,
          ),
        )) {
      // 释放暂存会短暂进出相位；若这期间版本/轮次已变，旧授权就作废。
      setState(() => _hint = const Hint('草稿已变化，确认未生效；请重新说一次', HintKind.warn));
      return;
    }
    // 授权成立：草稿已是待发正文，确认句不在其中；请一次只走既有提交事务。
    _decisions.clearReentry();
    _syncDraftFromSession();
    setState(() => _hint = null);
    await _claimAndSubmit(automatic: true);
  }

  /// 取消本次交互时保留草稿，等待设备停止后再显示提示。
  Future<void> _applyCancel() async {
    final voice = widget.voiceActivation;
    _cancelInFlightVoice('取消本次语音输入');
    final epoch = _voiceActionEpoch;
    if (_continuousActive) {
      _capture.detach();
      await (voice?.stopContinuous() ?? Future<void>.value());
    }
    if (!mounted || epoch != _voiceActionEpoch || _syncAccountScope()) return;
    _onHandsFreeAvatarReaction(AssistantAvatarReactionType.cancel);
    setState(
      () => _hint = const Hint(
        '已取消本次语音输入，草稿已保留',
        HintKind.info,
        icon: Icons.cancel_outlined,
        shortLabel: '已取消语音输入',
      ),
    );
  }

  /// 固定失败文案（不拼接上游消息，避免把 provider 细节展示给用户）。
  String _failureMessage(VoiceErrorCategory category) => switch (category) {
    VoiceErrorCategory.notConfigured => '语音理解服务未配置，请联系管理员',
    VoiceErrorCategory.notAuthenticated => '登录已过期，请重新登录',
    VoiceErrorCategory.forbidden => '当前登录方式不支持语音理解',
    VoiceErrorCategory.rateLimited => '语音请求过于频繁，请稍后重试',
    VoiceErrorCategory.busy => '上一句还在处理，请稍候再说',
    VoiceErrorCategory.tooLarge => '这句话太长，请分句说',
    VoiceErrorCategory.invalidRequest => '语音请求不合法，请重试',
    VoiceErrorCategory.canceled => '语音请求已取消',
    VoiceErrorCategory.timeout => '语音理解超时',
    VoiceErrorCategory.upstream => '语音理解服务暂时不可用',
    VoiceErrorCategory.invalidOutput => '语音理解结果异常',
    VoiceErrorCategory.unknown => '语音理解失败',
  };

  /// 未完成重输时的产品文案（不暴露 `unknown` 等内部状态）。
  String get _reentryNotice {
    final problem = _decisions.problem;
    if (problem == null) return '';
    return switch (problem.reason) {
      VoiceReentryReason.unknown => '没听懂这句，请重新说一次',
      VoiceReentryReason.clarification => '这句还没听准，请把要做的动作完整说一次',
      VoiceReentryReason.unsupported => '这句要改动草稿或重录，目前还不能执行；请重新说一次或手动修改',
      VoiceReentryReason.rerecordPending =>
        '请重说要替换的内容：「${problem.originalText}」',
      VoiceReentryReason.serviceFailure => '语音理解服务刚才失败了，草稿未变；可重新说一次',
    };
  }

  /// 发起一次草稿改写；结果落地前 `_canSubmit` 保持禁用。
  ///
  /// 成功后结束未完成的重输（反之失败时把修改要求保留为可重输/可跳过的上下文），
  /// 且始终不触发发送。
  Future<bool> _runDraftEdit({required String instruction}) async {
    final edit = widget.voiceEdit;
    if (edit == null || _syncAccountScope()) return false;
    final scope = _captureVoiceAction();
    final cancellable = widget.voiceEditCancellable;
    final pending = _draftEditor.run(
      sessionId: _voiceSessionId,
      instruction: instruction,
      edit: (request, signal) =>
          cancellable != null ? cancellable(request, signal) : edit(request),
      isCurrent: () => _voiceScopeCurrent(scope),
    );
    setState(() {});
    final result = await pending;
    try {
      if (!_draftEditor.isCurrent(result) || !_voiceScopeCurrent(scope)) {
        return false;
      }
      if (result is VoiceDraftEditRejected) {
        _consumeEditTranscript(scope);
        setState(() => _hint = const Hint('改写要求为空或过长，未发起改写', HintKind.warn));
        return false;
      }
      if (result is VoiceDraftEditDiscarded) return false;
      if (result is VoiceDraftEditFailed) {
        _recordEditFailure(result, scope, instruction);
        return false;
      }
      final outcome = _editSession.apply(
        (result as VoiceDraftEditCompleted).response,
      );
      _consumeEditTranscript(scope);
      if (outcome == VoiceEditOutcome.applied) {
        _decisions.clearReentry();
        _syncDraftFromSession();
        setState(
          () => _hint = _editHint(changed: _editSession.lastChanges.isNotEmpty),
        );
        if (_editSession.lastChanges.isNotEmpty) _onHandsFreeDraftReview();
        return true;
      }
      // 版本已变化（用户手改/另一次改写先落地）：旧上下文立即失效，不再阻塞提交。
      _decisions.clearReentry();
      setState(() => _hint = const Hint('改写结果已过期，草稿未变；可重新说一次', HintKind.warn));
      return false;
    } finally {
      // 消费转写期间仍保持 busy；旧结果不能释放新请求的所有权。
      if (_draftEditor.finish(result) && mounted) setState(() {});
    }
  }

  void _recordEditFailure(
    VoiceDraftEditFailed result,
    _VoiceActionScope scope,
    String instruction,
  ) {
    _consumeEditTranscript(scope);
    final error = result.error;
    final category = error is VoiceApiException ? error.category : null;
    final failure = category?.name ?? 'unknown';
    _editSession.fail(failure);
    if (canRepeatVoiceRequest(category)) {
      // 修改要求仍未执行：保留为可重输/可跳过的上下文，避免旧稿被静默发送。
      _decisions.beginReentry(
        utteranceId: result.request.utteranceId,
        baseRevision: result.request.baseRevision,
        originalText: instruction,
        reason: VoiceReentryReason.serviceFailure,
        failure: failure,
      );
    } else {
      // 重试也没用（未配置/鉴权/取消）：撤掉待重试要求，别把用户卡在旧稿上。
      _editSession.invalidate(_failureMessage(category!));
      if (category == VoiceErrorCategory.canceled) _decisions.clearReentry();
    }
    setState(
      () => _hint = Hint(
        category == null ? '改写失败，草稿已保留，可重试' : _failureMessage(category),
        HintKind.warn,
      ),
    );
  }

  void _undoEdit() {
    final undone = _editSession.undoLastEdit();
    final discarded = _editSession.discardFailed();
    if (!undone && !discarded) {
      setState(
        () => _hint = const Hint(
          '没有可撤销的改写',
          HintKind.info,
          icon: Icons.undo,
          shortLabel: '无可撤销改写',
        ),
      );
      return;
    }
    // 改写失败留下的 serviceFailure 重输与失败要求是同一句：放弃改写时
    // 一并解除，不能要求用户再点一次「跳过这句」。
    if (_decisions.problem?.reason == VoiceReentryReason.serviceFailure) {
      _decisions.clearReentry();
    }
    _syncDraftFromSession();
    setState(
      () => _hint = Hint(
        undone && discarded
            ? '已撤销这次改写，并放弃未执行的改写要求'
            : undone
            ? '已撤销这次改写'
            : '已放弃未执行的改写，草稿未变',
        HintKind.info,
        icon: Icons.undo,
        shortLabel: undone ? '已撤销改写' : '已放弃改写',
      ),
    );
  }

  Widget _buildEditPanel({bool summarize = false}) {
    final retry = _editSession.retryInstruction;
    return VoiceDraftEditPanel(
      changes: _editSession.lastChanges,
      warnings: _editSession.lastWarnings,
      summarize: summarize,
      onUndo: _undoEdit,
      onRetry: retry == null
          ? null
          : () => unawaited(_runDraftEdit(instruction: retry)),
      retryEnabled: !_editBusy,
    );
  }

  /// 把一条**转写**结果分派到命令；不发起任何未列入闭集的动作。
  ///
  /// ## 为什么先 `acknowledgeTranscript`
  ///
  /// 转写结果是控制器的广播状态，任何监听者都可能触发重入（本页在 `build`
  /// 里也会调 `_onVoiceChanged`）。不先消费就会出现「一个命令执行两次」；
  /// 而重复执行在这里意味着重复跳页、重复弹确认框。
  void _dispatchVoiceCommand(VoiceActivationController voice, String text) {
    final result = matchVoiceCommand(text);

    final command = result.command;
    if (command == null) {
      // 没识别到命令时**不能装作成功**：把文本当草稿保留（用户还能改字再发），
      // 并说明为何没有动作。若直接丢弃，用户说了一句长话却发现输入框是空的。
      voice.acknowledgeTranscript(voice.transcriptRevision);
      _appendVoiceText(text);
      setState(() {
        _commandMode = false;
        _commandArmed = false;
        _hint = Hint(
          result.ambiguous ? '这条语音可能对应多个命令，已作为草稿保留' : '没有识别到可用命令，已作为草稿保留',
          HintKind.info,
        );
      });
      return;
    }

    // ## 为什么消费转写由每条命令自己负责
    //
    // 重录要在**同一条采集会话**里继续录，其余三条都结束会话。在入口统一
    // `acknowledgeTranscript` 会把重录也打成 `off`（那是"结束"信号），接着
    // 再开麦就成了「先回 off 再开」——页面会把中间那个 `off` 当成「录音自然
    // 结束」而退出模式。故重录走 `discardTranscript`：只丢结果、不结束会话。
    switch (command) {
      case VoiceCommand.openSettings:
        voice.acknowledgeTranscript(voice.transcriptRevision);
        unawaited(_openSettingsFromVoice());
      case VoiceCommand.goBack:
        voice.acknowledgeTranscript(voice.transcriptRevision);
        setState(() => _commandMode = false);
        // 复用系统返回键的同一套语义（有草稿时弹框确认）。
        unawaited(_handleSystemBack());
      case VoiceCommand.rerecord:
        voice.discardTranscript();
        _commandArmed = false;
        unawaited(_startCommandMode());
      case VoiceCommand.cancel:
        voice.acknowledgeTranscript(voice.transcriptRevision);
        _exitCommandMode('已取消语音命令');
    }
  }

  Future<void> _openHandsFree() async {
    final open = widget.onOpenHandsFree;
    bool canSwitch() =>
        mounted &&
        ModalRoute.of(context)?.isCurrent != false &&
        !_busy &&
        !_fillBusy &&
        !_fillMode;
    if (open == null || _switchingToHandsFree || !canSwitch()) return;
    _switchingToHandsFree = true;
    try {
      if ((_hasDraft || _hasPendingVoice) && !await _confirmDiscard()) return;
      if (!canSwitch()) return;
      if (_hasPendingVoice) {
        _cancelInFlightVoice('切换到免手对话');
        _commandMode = false;
        _commandArmed = false;
        _capture.detach();
        await widget.voiceActivation?.stop();
      }
      if (canSwitch()) open();
    } finally {
      _switchingToHandsFree = false;
    }
  }

  /// 命令模式下的「打开设置」。
  ///
  /// 草稿保护由本页负责（宿主看不到草稿）：当宿主声明「打开设置会离开本页」
  /// 时，有草稿先确认。这是本页与 `_handleSystemBack` 共用的那一个确认框。
  Future<void> _openSettingsFromVoice() async {
    setState(() => _commandMode = false);
    final open = widget.onOpenSettings;
    if (open == null) {
      setState(() => _hint = const Hint('当前入口没有可打开的设置页', HintKind.warn));
      return;
    }
    if (widget.settingsDiscardsDraft && (_hasDraft || _hasPendingVoice)) {
      final discard = await _confirmDiscard();
      if (!discard || !mounted) return;
    }
    if (!mounted) return;
    setState(() => _hint = null);
    await open();
  }

  /// 把转写文本追加到草稿（听写与「命令未命中」两个路径共用）。
  ///
  /// 提取成方法而不是两处各写一遍：分隔规则（空草稿不加换行、非空加一个）
  /// 若在两条路径上不一致，同一句话在不同入口会得到不同的拼接结果。
  void _appendVoiceText(String text) {
    final value = _controller.value;
    final previous = value.text;
    final separator = previous.isEmpty || previous.endsWith('\n') ? '' : '\n';
    final appended = '$previous$separator$text';
    // 用户可能正在句中手改（光标不在末尾）：此时把光标甩到末尾会打断编辑，
    // 下一次输入就落到错误的位置。只有选区结束点本来就在末尾（或未聚焦）时
    // 才跟着追加内容走；否则原样保留选区（在后面追加文本不影响前面的偏移）。
    final selection = value.selection;
    final keepCaret =
        _focusNode.hasFocus &&
        selection.isValid &&
        selection.end >= 0 &&
        selection.end < previous.length;
    _controller.value = TextEditingValue(
      text: appended,
      selection: keepCaret
          ? selection
          : TextSelection.collapsed(offset: appended.length),
    );
    _revealDraft();
  }

  @override
  void dispose() {
    _submission.dispose();
    _attachments.dispose();
    _currentReply.removeListener(_onSessionChanged);
    _resetCaptureFeedback();
    _resetHandsFreeCueState();
    WidgetsBinding.instance.removeObserver(this);
    // 先排队关闭常亮，再走原有清理；异步平台调用不阻塞 dispose。
    _pageActivityEpoch++;
    _requestScreenAwake(false);
    _stopStatusTts();
    // 页面临走时停掉连续会话：否则麦克风会在页面已不存在时继续采集。
    final ownsCapture = _continuousActive || _capture.starting || _commandMode;
    _capture.reset('输入页已关闭');
    if (ownsCapture) {
      unawaited(
        (_commandMode
                ? widget.voiceActivation?.stop()
                : widget.voiceActivation?.stopContinuous()) ??
            Future<void>.value(),
      );
    }
    // 页面临走时收回未消费的意图：否则下一次（听写）挂载会把它当成新请求。
    widget.handsFreeWakeIntent?.clear();
    widget.handsFreeWakeIntent?.removeListener(_onVoiceChanged);
    widget.commandIntent?.clear();
    widget.commandIntent?.removeListener(_onCommandIntent);
    widget.fillController?.removeListener(_onFillChanged);
    widget.fillMode?.removeListener(_onFillChanged);
    if (_fillBusy) widget.fillController?.cancel();
    _cancelVoiceReply();
    _currentReply.dispose();
    _voiceReplyPlayerControl.dispose();
    widget.voiceActivation?.removeListener(_onVoiceChanged);
    _controller
      ..removeListener(_onTextChanged)
      ..dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    // 用户手动编辑也算新版本：在途转写的 baseRevision 随即使旧结果失效。
    if (_continuousSession.text != _controller.text) {
      _pendingVoiceAction = null;
      _pendingVoiceConfirmation = null;
      _localVoiceParseNotice = null;
      final staged = _continuousSession.staged;
      final voice = widget.voiceActivation;
      final transcriptRevision = voice?.transcriptRevision;
      _cancelInFlightVoice('草稿已手动修改');
      _editSession.invalidate('草稿已手动修改');
      _decisionSession.clear();
      _continuousSession.setText(_controller.text);
      if (staged != null) {
        _continuousSession.releaseStaged();
        voice?.acknowledgeTranscript(transcriptRevision!);
      }
      // 以旧稿为基准的重输/重录上下文立即失效（§7.2「用户手改草稿」）：
      // 否则旧问题会一直卡住提交，而用户以为自己已经改好了。
      if (_decisions.hasUnresolved) {
        _decisions.clearReentry();
        _hint = const Hint('已手动修改草稿，未完成的那句语音已作废', HintKind.info);
      }
    }
    _onDraftChangedForPage();
    setState(() {});
  }

  /// 输入框提示语（未显式指定时按平台能力选）。
  ///
  /// 「可拖入文件」只在真的支持拖拽时才出现：手机上写着这句而实际没有
  /// 拖拽，用户会试着拖、发现没反应。
  ///
  /// 连续听写在跑时返回 null（不显示提示）：框里写着「说点什么…」而麦克风
  /// 正在听，两句话互相矛盾——用户会以为要手动输入才有效。免手页早已按这条
  /// 判据置空（见 `_buildHandsFreeCard` 里的 `hintText`），普通页此前没跟上。
  String? get _hintText {
    final explicit = widget.hintText;
    if (explicit != null) return explicit;
    if (_fillMode) return '描述要填入的内容…';
    if (_commandMode) {
      // 命令模式下的提示要跟着**控制器相位**走：只在录音/开麦时承诺
      // 「正在听」，转写时说明在等结果，失败时把控制器的原因显示出来。
      // 固定写「正在听语音命令…」会让用户在麦克风已关闭时继续说话。
      final voice = widget.voiceActivation;
      return switch (voice?.phase) {
        VoiceActivationPhase.recording ||
        VoiceActivationPhase.starting => '正在听语音命令…',
        VoiceActivationPhase.transcribing => '正在转写语音命令…',
        VoiceActivationPhase.error => voice?.error ?? '语音命令转写失败，可重试或取消',
        _ => '正在听语音命令…',
      };
    }
    // 连续听写：状态由 `overlay-continuous-status` 说明，输入框不再邀请打字。
    if (_continuousActive) return null;
    return widget.dragDrop.isSupported ? '说点什么…（可拖入文件）' : '说点什么…';
  }

  /// 是否有未提交的内容（文本或附件）。
  ///
  /// 「草稿」的判据同时用于两处：`Esc` 的两段语义（先清空再关窗）与系统返回键
  /// 的确认框。两处若各写一遍，迟早会出现「Esc 认为有草稿、返回键认为没有」
  /// 的不一致——表现就是其中一条路径静默丢掉用户刚打的东西。
  bool get _hasDraft =>
      _controller.text.trim().isNotEmpty ||
      _attachments.isNotEmpty ||
      _attachments.loading;

  bool get _hasPendingVoice {
    final voice = widget.voiceActivation;
    return _commandMode ||
        _continuousActive ||
        _decisionSession.hasPending ||
        _decisions.hasUnresolved ||
        _editSession.hasPending ||
        _editSession.retryInstruction != null ||
        voice?.phase == VoiceActivationPhase.recording ||
        voice?.phase == VoiceActivationPhase.transcribing ||
        voice?.canRetry == true ||
        voice?.transcript != null;
  }

  bool get _canSubmit =>
      _pageActive &&
      !_busy &&
      !_fillBusy &&
      (!_fillMode || widget.fillController?.reply == null) &&
      !_attachments.loading &&
      _hasDraft &&
      !(widget.voiceActivation?.busy ?? false) &&
      // 在途转写时提交会把还没回填的一句挡在外面；等它落地或失败。
      !_continuousSession.isProcessing &&
      // 决策在途时也不能提交：候选还没落地，提交等于跳过领域资格。
      !_decideBusy &&
      !_editBusy &&
      !_editSession.hasPending &&
      // 改写失败的可重试要求也算「正在修改」：先重试或撤销，不能在旧稿上发送。
      _editSession.retryInstruction == null &&
      // 未完成的重输/澄清与候选共用同一门控：按钮、Enter、语音都不能跳过。
      !_decisions.hasUnresolved &&
      // 有未解决语音候选时按钮/Enter 都不能绕过领域资格（V2 不自动发送）。
      _decisionSession.sendAllowed;

  /// 入口（按钮/Enter）的受控提交：先统一过门控，再认领事务。
  Future<void> _handleSubmit({bool automatic = false}) async {
    if (!_canSubmit) return;
    await _claimAndSubmit(automatic: automatic);
  }

  /// 按钮与 Enter 已经通过 [_canSubmit]，语音入口已完成严格确认。
  Future<void> _claimAndSubmit({required bool automatic}) async {
    if (_busy || !_pageActive || _attachments.loading) return;
    if (_fillMode) {
      if (_attachments.isNotEmpty) {
        setState(
          () => _hint = const Hint('生成并填入目前只支持文字，请先移除附件', HintKind.warn),
        );
        return;
      }
      setState(() => _hint = null);
      _fillClosed = false;
      await widget.fillController!.generate(_controller.text);
      return;
    }
    if (_hasOversizedAttachment) {
      setState(() {
        _hint = const Hint('有附件超过 50 MB 或已不可读，请先移除', HintKind.warn);
      });
      return;
    }

    await _submission.run(
      text: _controller.text,
      files: _attachments.snapshot(),
      automatic: automatic,
      enableGroupTts: handsFree && _ttsEnabled,
      store: widget.submissionStore,
      scope: () => (
        account: widget.submissionAccountId?.call() ?? '',
        session: widget.submissionSessionId?.call() ?? _voiceSessionId,
        revision: _continuousSession.revision,
        attachmentRevision: _attachments.revision,
        activity: _pageActivityEpoch,
        active: _pageActive,
      ),
      prepare: _prepareCaptureForSubmit,
      submit: widget.submit,
      onComplete: _onSubmitted,
    );
  }

  Future<void> _prepareCaptureForSubmit(bool Function() current) async {
    _hint = null;
    // 本轮是否回到听写：只看提交这一刻会话是否还开着。
    final listenDuringReply =
        handsFree &&
        !_listeningPaused &&
        _continuousActive &&
        _continuousSession.phase != ContinuousVoicePhase.paused &&
        !(widget.voiceActivation?.continuousIdle ?? false);
    // 本轮是否开命令监听：只要页面在前台、用户没让它闭嘴就开。
    final monitorRound = handsFree && _pageActive && !_listeningPaused;
    if (_continuousActive && !handsFree) {
      // 认领后立刻暂停下一句采集，避免提交事务与下一条语音互相改写草稿。
      unawaited(
        widget.voiceActivation?.pauseContinuous() ?? Future<void>.value(),
      );
    }

    _cancelVoiceReply();
    if (handsFree) {
      _replyPlayback.begin(
        stage: ReplyPlaybackStage.sending,
        resumeListening: listenDuringReply,
        monitoring: monitorRound,
        leaseRevision: widget.voiceActivation?.leaseLossRevision ?? 0,
      );
      _continuousSession.fail('发送中，采集已暂停');
      _continuousSession.pause();
    }
    if (handsFree && _roundMonitoring) {
      try {
        // 先确认关麦：没确认就不能投递，否则外放的 TTS 会被采进草稿。
        await widget.voiceActivation?.suspendForReply();
      } catch (_) {
        // 不输出原生设备错误。
        throw const PlatformError('无法暂停麦克风，草稿已保留；请检查设备后重试发送');
      }
      if (!current()) return;
      try {
        // 全程监听（§11.30）：关麦之后立刻切成只跑离线口令的监听，
        // 等待和播报期间的「算了」「跳过」「停止」都在这里生效。
        await widget.voiceActivation?.monitorDuringReply(
          onLocalCommand: _consumeLocalCommand,
          onIgnoredUtterance: _onReplyUtteranceIgnored,
        );
      } catch (_) {
        // 关麦已确认，开不了监听只意味着本轮没有语音控制，不能拦发送；
        // 页面的听写会话也随之中止，顶栏开关回到「开始听」而不是假装还在听。
        if (!current()) return;
        _replyPlayback.disableMonitoring();
        _capture.detach();
        _hint = const Hint('麦克风暂不可用，本轮只能用按钮停止或跳过', HintKind.info);
      }
    }
  }

  void _onSubmitted(CaptureSubmissionResult outcome) {
    final result = outcome.result;
    if (!result.delivered) {
      _logHandsFree('投递失败', {
        'status': result.status.name,
        'error': result.error?.runtimeType.toString() ?? 'none',
      });
      if (handsFree) {
        _invalidateHandsFree();
        _capture.detach();
      }
      final failure = switch ((result.status, outcome.thrownError)) {
        (SubmissionAcceptance.acceptanceUnknown, _) => const Hint(
          '受理结果未知，草稿已保留；重试会复用同一请求键',
          HintKind.warn,
        ),
        (_, final error?) => Hint('提交失败：${error.message}', HintKind.error),
        _ => Hint(result.error?.message ?? '提交失败', HintKind.error),
      };
      _hint = failure;
      if (handsFree && failure.kind == HintKind.error) {
        _onHandsFreeAvatarReaction(AssistantAvatarReactionType.error);
      }
      return;
    }
    _logHandsFree('已投递', {
      'attachments': outcome.fileCount,
      'failedUploads': result.failedUploads.length,
    });
    if (!outcome.canClear) {
      if (handsFree && _handsFreeStage == ReplyPlaybackStage.sending) {
        _pauseReplyLoop('消息已受理');
      }
      _hint = const Hint('消息已受理，但草稿已变化，未清空当前内容', HintKind.info);
      return;
    }
    if (_continuousActive && !handsFree) {
      _capture.detach();
      unawaited(widget.voiceActivation?.stopContinuous());
    }
    _controller.clear();
    _attachments.clear();
    _onHandsFreeSubmitted();
    _hint = result.hasFailedUploads
        ? Hint(
            '已发送，但 ${result.failedUploads.length} 个附件失败：'
            '${result.failedUploads.map((f) => f.filename).join('、')}',
            HintKind.warn,
          )
        : null;
    if (!outcome.canContinue) return;
    final requestId = outcome.requestId;
    if (handsFree && requestId != null && widget.createVoiceReply != null) {
      _handsFreeCue(_HandsFreeCue.sent);
      _startVoiceReply(input: outcome.input, requestId: requestId);
    } else if (handsFree) {
      _pauseReplyLoop('消息已受理');
    } else if (!result.hasFailedUploads &&
        !(widget.voiceActivation?.busy ?? false) &&
        widget.voiceActivation?.transcript == null) {
      // 部分附件失败时保留窗口，让用户看到失败项。
      unawaited(HapticFeedback.selectionClick());
      widget.onClose?.call();
    }
  }

  void _onSessionChanged() {
    _scheduleCaptureFeedback();
    if (mounted) setState(() {});
  }

  /// 派生呈现状态（如语音模式详情自动判据）需要同步的钩子；非助手页空实现。
  void _onPresentationChanged() {}

  /// 草稿文本变化后的页面钩子（免手页用它收起/展开浮动编辑器）。
  void _onDraftChangedForPage() {}

  /// 需要用户核对草稿时调用（go-api 问题整合、改写 diff 等）。
  void _onHandsFreeDraftReview() {}

  /// 提交成功并清空草稿后调用；免手页据此收起浮动编辑器。
  void _onHandsFreeSubmitted() {}

  /// 语音/页面动作真正生效后的短反应（免手页头像用；不做业务决策）。
  @override
  void _onHandsFreeAvatarReaction(AssistantAvatarReactionType type) {}

  /// 「停止等待」按钮与语音「算了」共用：先给反应，再撤本地资格。
  void _stopWaitingFromUi() {
    _onHandsFreeAvatarReaction(AssistantAvatarReactionType.cancel);
    _stopVoiceReplyWaiting();
  }

  void _startVoiceReply({required String input, required String requestId}) {
    _handsFreeNotice = null;
    _replyPlayback.wait();
    final factory = widget.createVoiceReply;
    if (factory == null || !_pageActive) return;
    final round = _handsFreeRound;
    final activity = _pageActivityEpoch;
    final account = widget.submissionAccountId?.call() ?? '';
    _selectedTurn = null;
    _startReplyCueWindow(round, account, activity);
    unawaited(
      _currentReply.start(
        createReply: factory,
        input: input,
        requestId: requestId,
        accountId: account,
        autoPlay: _ttsEnabled,
        playbackAvailable: () =>
            widget.loadVoiceReplyMedia != null &&
            widget.createVoiceReplyPlayer != null,
        isCurrent: () =>
            mounted &&
            _pageActive &&
            activity == _pageActivityEpoch &&
            account == (widget.submissionAccountId?.call() ?? ''),
        onEvent: (event) {
          switch (event) {
            case CurrentReplyEvent.firstText:
              // 正文已到：静默窗口结束，不再补「还在处理」。
              _replySilenceTimer?.cancel();
              _replySilenceTimer = null;
              _handsFreeCue(_HandsFreeCue.replyArrived);
              _revealReplyText();
              _handsFreeNotice = null;
            case CurrentReplyEvent.textChanged:
              _handsFreeNotice = null;
            case CurrentReplyEvent.completed:
              _rememberReplyAudio();
              unawaited(_loadGroupTurns());
            case CurrentReplyEvent.settle:
              unawaited(_settleReplyRound(round, account, activity));
            case CurrentReplyEvent.steps:
              _onReplySteps(round, account, activity);
          }
        },
      ),
    );
  }

  void _stopVoiceReplyWaiting({bool resume = true}) {
    setState(() {
      _currentReply.stopWaiting();
      _onPresentationChanged();
    });
    if (resume &&
        (_handsFreeStage == ReplyPlaybackStage.waiting ||
            _handsFreeStage == ReplyPlaybackStage.playing)) {
      unawaited(
        _settleReplyRound(
          _handsFreeRound,
          widget.submissionAccountId?.call() ?? '',
          _pageActivityEpoch,
        ),
      );
    }
  }

  void _replayVoiceReply({int? startIndex}) async {
    if (!handsFree ||
        !_pageActive ||
        _busy ||
        _fillBusy ||
        _selectingReply ||
        _currentReply.loading) {
      return;
    }
    final account = widget.submissionAccountId?.call() ?? '';
    if (account != _currentReply.accountId || _displayedReplyAudio.isEmpty) {
      setState(() => _setPlaybackHint('当前没有可重播的回复语音，不会重新生成或发送'));
      return;
    }
    if (widget.loadVoiceReplyMedia == null ||
        widget.createVoiceReplyPlayer == null) {
      setState(() => _setPlaybackHint('回复语音暂不可播放，正文仍可阅读'));
      return;
    }
    final alreadyPlaying = _currentReply.autoPlay || _currentReply.manualPlay;
    final replaceNarration =
        _selectedTurn == null &&
        _currentReply.playbackAudio.any(
          (file) => file.ttsKind == TtsStreamKind.narration,
        );
    final round = _replyPlayback.begin(
      stage: ReplyPlaybackStage.playing,
      // 重播可监听口令；结束后只恢复原先仍在进行的听写。
      resumeListening:
          _continuousActive &&
          _continuousSession.phase != ContinuousVoicePhase.paused,
      monitoring: !_listeningPaused,
      leaseRevision: widget.voiceActivation?.leaseLossRevision ?? 0,
    );
    final activity = _pageActivityEpoch;
    _continuousSession.pause();
    _handsFreeNotice = null;
    _stopStatusTts();
    try {
      await _voiceReplyPlayerControl.stop();
    } catch (_) {
      // 停止失败不能重播或续听；撤销本轮许可并显示显式恢复入口。
      if (_replyRoundCurrent(round, account, activity)) {
        _pauseReplyLoop('无法停止回复播放');
      }
      return;
    }
    if (!await _prepareReplyPlayback(round, account, activity)) return;
    setState(() {
      _currentReply.replay(replaceNarration: replaceNarration);
      _setPlaybackHint(null);
      _onPresentationChanged();
    });
    if (startIndex != null && startIndex > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_replyRoundCurrent(round, account, activity)) {
          unawaited(_voiceReplyPlayerControl.playIndex(startIndex));
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    } else if (alreadyPlaying && !replaceNarration) {
      // 首次挂载本来就从第 1 段打开；已有队列则显式回首段并 seek(0)。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_replyRoundCurrent(round, account, activity)) {
          _voiceReplyPlayerControl.replay();
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  /// 撤掉**这一轮**的自动出声，不改保存的偏好。
  ///
  /// 设置页的开关是持久偏好，而「现在这个环境不能出声」
  /// 多半是临时的（在会议室、旁边有人睡）。只让用户改开关，等于用一次性需求
  /// 改写长期配置，下次还得再改回来（§6.125 §11.18）。
  void _revokeAutoplayThisRound() {
    if (!_currentReply.autoPlay) return;
    _logHandsFree('本轮不播报');
    setState(() {
      _currentReply.mute();
      _onPresentationChanged();
    });
    if (_handsFreeStage == ReplyPlaybackStage.waiting) {
      _settleSilentReplyIfReady();
      return;
    }
    // 已经开播的要立刻停：用户的意思是「现在别出声」。
    unawaited(
      _voiceReplyPlayerControl.stop().catchError((Object _) {
        if (!mounted) return;
        setState(() => _currentReply.setHint('无法停止播放'));
      }),
    );
    if (_handsFreeStage == ReplyPlaybackStage.playing &&
        !_currentReply.manualPlay) {
      if (_currentReply.loading) {
        setState(() => _replyPlayback.wait());
        _settleSilentReplyIfReady();
        return;
      }
      unawaited(
        _settleReplyRound(
          _handsFreeRound,
          widget.submissionAccountId?.call() ?? '',
          _pageActivityEpoch,
        ),
      );
    }
  }

  /// 免手页回复区：正文与控制。
  ///
  /// 顺序按免手场景的优先级排：先正文（要大字号），再等待/提示，然后重播与
  /// 播放器，最后才是自动播报偏好。不要把设置项放在回答前面：它属于设置页，
  /// 也可以在这里临时调，但不应占据首个视觉位置（§6.125 §11.14）。
  void _handleCancel() {
    if (_fillBusy) {
      widget.fillController?.cancel();
      return;
    }
    if (_fillMode && widget.fillController?.reply != null) {
      widget.fillController?.reset();
      _controller.clear();
      return;
    }
    // 提交中不允许取消：请求已发出，关窗不会撤销它，反而让用户以为没提交。
    if (_busy) return;
    // 命令模式优先单步退出：Esc/取消 在命令模式下首先意味着「这条命令不执行」。
    // 不能让它一路走到下面的「清空草稿」——用户明明只是在试用语音命令，
    // 却把刚打的正文一起弄丢了。
    if (_commandMode) {
      _exitCommandMode('已取消语音命令');
      return;
    }
    final voice = widget.voiceActivation;
    if (handsFree &&
        _continuousActive &&
        (voice?.phase == VoiceActivationPhase.transcribing ||
            voice?.canRetry == true)) {
      _discardTranscription(_continuousSession.pendingToken);
      return;
    }
    if (voice?.phase == VoiceActivationPhase.recording ||
        voice?.canRetry == true) {
      voice!.cancelRecording();
      return;
    }
    if (voice?.phase == VoiceActivationPhase.transcribing) {
      unawaited(voice!.stop());
      return;
    }
    // 两段语义：有内容先清内容，空了才关窗（见类文档）。
    if (_hasDraft) {
      setState(() {
        _controller.clear();
        _attachments.clear();
        // 清空后留一句：Esc 是**两段**语义（见类文档的键盘约定），
        // 不说清楚的话，用户会以为「按了一次但窗没关也没反应」。
        _hint = const Hint('已清空。再按一次 Esc 或点「关闭」结束', HintKind.info);
      });
      return;
    }
    // 关窗出口只留一个：Esc 也要经过播放确认与草稿确认，否则键盘用户与
    // 点「关闭」的用户会看到两套不一样的保护（§6.125 §11.16）。
    unawaited(_handleSystemBack());
  }

  Future<void> _addFiles(List<DroppedFile> files) => _importFiles(() => files);

  Future<void> _importFiles(
    FutureOr<List<DroppedFile>> Function() source,
  ) async {
    if (_busy || _fillBusy) return;
    if (_fillMode) {
      setState(() => _hint = const Hint('生成并填入目前只支持文字', HintKind.warn));
      return;
    }
    final added = await _attachments.importFiles(source);
    if (!mounted || !added) return;
    setState(() => _hint = null);
    // 加入附件后保持焦点：用户下一步多半是打字。
    // 移动端自动开麦的助手页不抢焦点，否则软键盘会盖住语音界面（§6.125 §11.32）。
    if (!handsFree ||
        !widget.autoStartVoice ||
        SpbTheme.isDesktopTheme(Theme.of(context))) {
      _focusNode.requestFocus();
    }
  }

  Future<void> _pickFiles() async {
    // 走 `spb_platform` 的文件选择器（与拖拽互补：有些用户不习惯拖）。
    //
    // 两端都用它：`file_selector` 在 Android/iOS 上同样已实现，手机上「拍照/
    // 选图再问」比桌面更常见。只有**拖拽**是移动端没有的（注入 Noop 能力）。
    await _importFiles(pickFilesForOverlay);
  }

  Future<void> _pasteFromClipboard() async {
    if (_fillMode || _fillBusy) return;
    await _importFiles(readClipboardFiles);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _handleCancel();
      return KeyEventResult.handled;
    }

    // Ctrl+V：先尝试作为文件粘贴，失败则交给默认行为（文本粘贴）。
    if (event.logicalKey == LogicalKeyboardKey.keyV &&
        HardwareKeyboard.instance.isControlPressed) {
      _pasteFromClipboard();
      // 返回 ignored：不阻断文本粘贴（两者可能同时存在）。
      return KeyEventResult.ignored;
    }

    if (event.logicalKey != LogicalKeyboardKey.enter &&
        event.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }

    // Shift+Enter 换行（多行输入需要）。
    if (HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }

    _handleSubmit();
    return KeyEventResult.handled;
  }

  /// 系统返回（Android 返回键 / 预测性返回手势）的处理。
  ///
  /// ## 为什么需要它（2026-11）
  ///
  /// 桌面端的 `Esc` 是**两段语义**（有内容先清空、空了才关），所以误触不会
  /// 丢草稿。移动端此前没有等价保护：页面用 `push` 打开，系统返回直接弹出
  /// 路由，用户刚打的字**静默消失**——而且没有任何提示，看起来像「白打了」。
  ///
  /// 这里选择**弹框确认**（而不是照搬 Esc 的清空语义）：手机上的返回手势是
  /// 高频误触动作，「先清空、再按一次才关」会让用户以为第一次返回无效。
  /// 明确的「丢弃 / 继续编辑」二选一没有歧义。
  ///
  /// 空输入时不弹框（与「取消」按钮同一语义：没什么可丢的，直接走）。
  Future<void> _handleSystemBack() async {
    if (_fillBusy) {
      widget.fillController?.cancel();
      return;
    }
    // 提交中不允许离开：请求已发出，关页面不会撤销它，反而让用户以为没提交。
    // 与 `_handleCancel` 的判断一致，但这里要给出**可见**反馈——「按了返回
    // 没反应」是最难排查的一种表现。
    if (_busy) {
      setState(
        () => _hint = const Hint(
          '正在发送，请稍候…',
          HintKind.info,
          icon: Icons.outbox,
          shortLabel: '正在发送',
        ),
      );
      return;
    }

    // 播放中关窗先问一次：正在听的语音会被直接切断。此时麦克风本来就因播放
    // 而暂停，手上那句转写不是「正在采集的内容」，所以不再叠一个丢弃确认——
    // 两个弹框连着弹是最容易被骂的一种交互（§6.125 §11.16）。
    final playing = _isReplyPlaying;
    if (!_hasDraft && playing) {
      final stop = await _confirmStopPlayback();
      if (!stop || !mounted) return;
      _close();
      return;
    }
    if (_hasDraft || (_hasPendingVoice && !playing)) {
      final discard = await _confirmDiscard();
      if (!discard || !mounted) return;
    }
    _close();
  }

  /// 关窗：优先走宿主注入的关闭动作，没有时退回 `Navigator.pop`。
  ///
  /// ## 为什么不直接 `Navigator.pop`
  ///
  /// 移动端用 `context.push('/overlay')` 进入，`onClose` 是「回对话列表」；
  /// 桌面端则要**先退出悬浮窗形态**再导航——那条逻辑在装配层，本页看不见。
  /// 本页只负责「用户要关」，怎么关由宿主决定（与「取消」按钮同一出口）。
  void _close() {
    _commandMode = false;
    _commandArmed = false;
    if (_hasPendingVoice) {
      // 返回意味着丢弃本次语音；停止使在途 ASR 失效，不能离页后再回填。
      unawaited(widget.voiceActivation?.stop());
    }
    final onClose = widget.onClose;
    if (onClose != null) {
      onClose();
      return;
    }
    final navigator = Navigator.maybeOf(context);
    if (navigator != null && navigator.canPop()) navigator.pop();
  }

  /// 除当前这条之外的回复（最近的在最前）。
  /// 免手流程的诊断事件：只记**类别与固定码**，不记正文、草稿与回复内容。
  ///
  /// 这条链路有租约、决策、改写、TTS、续听、重输等大量分支，线上「说完没
  /// 反应」时无法复现就只能猜；写进 `SpbLog.recentLogs` 后可由「导出诊断日志」
  /// 带出（§6.125 §11.20）。
  void _logHandsFree(String event, [Map<String, Object?> fields = const {}]) {
    if (!handsFree) return;
    SpbLog.info('免手 $event', fields);
  }

  /// 记下这一轮的语音分段（有界）；回看历史时用来判断能否重播。
  void _rememberReplyAudio() {
    if (_currentReply.turnId.isEmpty || _currentReply.audio.isEmpty) return;
    _replyAudioByTurn.remove(_currentReply.turnId);
    _replyAudioByTurn[_currentReply.turnId] = _currentReply.audio;
    while (_replyAudioByTurn.length > _replyAudioCacheLimit) {
      _replyAudioByTurn.remove(_replyAudioByTurn.keys.first);
    }
  }

  /// 读取当前 group 最近的几轮（历史入口的内容源）。
  ///
  /// 拉取失败不报错也不清空已有列表：历史是**回看**用的附加信息，拿不到时
  /// 少一个入口，而不是给正在说话的用户弹一条与当下无关的错误（同
  /// `ChatStreamController` 对 usage-summary 的处理）。
  Future<void> _loadGroupTurns() async {
    final load = widget.loadTurns;
    final groupId = _currentReply.groupId;
    if (load == null || groupId.isEmpty) return;
    final epoch = ++_turnsEpoch;
    final activity = _pageActivityEpoch;
    final account = widget.submissionAccountId?.call() ?? '';
    try {
      final turns = await load(groupId);
      if (!mounted ||
          epoch != _turnsEpoch ||
          activity != _pageActivityEpoch ||
          account != (widget.submissionAccountId?.call() ?? '')) {
        return;
      }
      setState(() => _groupTurns = turns);
    } catch (_) {
      // 静默降级：历史拿不到就不显示入口。
    }
  }

  /// 回看不改在途回复的身份、加载态和看门狗；旧播放先收尾再切换正文。
  /// 回看不改在途回复的身份、加载态和看门狗；旧播放先收尾再切换正文。
  Future<void> _selectTurnFromHistory(HandsFreeTurn? turn) async {
    final account = widget.submissionAccountId?.call() ?? '';
    if (!_pageActive || _busy || _fillBusy || _selectingReply) {
      return;
    }
    final activity = _pageActivityEpoch;
    final playbackEpoch = _currentReply.selectHistory();
    final round = _handsFreeRound;
    setState(() {
      _selectingReply = true;
      _currentReply.stopPlayback();
      _onPresentationChanged();
    });
    try {
      if (_handsFreeManaged && !_currentReply.loading) {
        await _settleReplyRound(round, account, activity);
      } else {
        await _voiceReplyPlayerControl.stop();
      }
      if (!mounted ||
          !_pageActive ||
          activity != _pageActivityEpoch ||
          playbackEpoch != _currentReply.playbackEpoch ||
          account != (widget.submissionAccountId?.call() ?? '')) {
        return;
      }
      setState(() {
        _selectedTurn = turn;
        _onPresentationChanged();
        _historyPlaybackHint = turn != null && _displayedReplyAudio.isEmpty
            ? '这条没有语音'
            : null;
        if (_currentReply.loading &&
            _handsFreeStage == ReplyPlaybackStage.playing) {
          _replyPlayback.wait();
        }
        _historyExpanded = false;
        _readingEarlier = turn != null;
      });
      _settleSilentReplyIfReady();
    } catch (_) {
      // 停止失败以明确恢复入口反馈，撤销续听，避免误播历史或自动开麦。
      if (mounted && activity == _pageActivityEpoch) {
        _pauseReplyLoop('无法停止回复播放');
      }
    } finally {
      if (mounted) setState(() => _selectingReply = false);
    }
  }

  /// 取消转写与失败后重说都要释放本句。只取消采集会让领域会话还在等旧结果。
  void _discardTranscription(
    VoiceUtteranceToken? pending, {
    AssistantAvatarReactionType reaction = AssistantAvatarReactionType.cancel,
  }) {
    final voice = widget.voiceActivation;
    if (voice == null ||
        _busy ||
        _fillBusy ||
        !_pageActive ||
        _handsFreeManaged ||
        !identical(pending, _continuousSession.pendingToken) ||
        (voice.phase != VoiceActivationPhase.transcribing && !voice.canRetry)) {
      return;
    }
    if (handsFree) _stopStatusTts();
    if (pending != null) _continuousSession.discardUtterance(pending);
    final keepListening = voice.continuousMode;
    _logHandsFree('丢掉录音重说');
    _onHandsFreeAvatarReaction(reaction);
    voice.cancelRecording();
    setState(
      () => _hint = Hint(
        keepListening ? '已丢掉这段录音，请再说一次；草稿没有变化' : '已丢掉这段录音；采集已结束',
        HintKind.info,
      ),
    );
  }

  void _retryTranscriptionFromUi() {
    final voice = widget.voiceActivation;
    if (voice?.canRetry != true) return;
    if (handsFree) _stopStatusTts();
    _onHandsFreeAvatarReaction(AssistantAvatarReactionType.retry);
    setState(
      () => _hint = const Hint(
        '正在重试转写',
        HintKind.info,
        icon: Icons.refresh,
        shortLabel: '正在重试',
      ),
    );
    unawaited(voice!.retryTranscription());
  }

  Hint _editHint({required bool changed}) => Hint(
    changed ? '已改写草稿；可撤销或继续编辑' : '未产生改动，草稿不变',
    HintKind.info,
    icon: Icons.edit_note,
    shortLabel: changed ? '已改写' : '无改动',
  );

  /// 回复还在播放时关窗，先确认：关闭会直接切断正在听的语音。
  ///
  /// 只在真正处于播放阶段时问一次；播完、跳过播放或已经暂停都不打扰用户。
  @override
  bool get _isReplyPlaying =>
      handsFree &&
      _handsFreeManaged &&
      _handsFreeStage == ReplyPlaybackStage.playing &&
      (_currentReply.autoPlay || _currentReply.manualPlay);

  Future<bool> _confirmStopPlayback() async {
    if (_playbackCloseDialog != null) return false;
    final dialog = DialogRoute<bool>(
      context: context,
      builder: (dialogContext) {
        // 确认框被真正的新页面覆盖时，页面自身的 isCurrent 已经是 false，
        // 因此还要订阅确认框的路由变化，及时撤销播放和采集资格。
        if (!(ModalRoute.isCurrentOf(dialogContext) ?? true)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_inputRouteActive) {
              _routeCurrent = false;
              _deactivateInputPage(deferCapture: true);
            }
          });
        }
        return AlertDialog(
          key: const ValueKey('overlay-playback-close-dialog'),
          title: const Text('回复还在播放，要关闭吗？'),
          content: const Text('关闭会停止本次播放；正文已经保留，可回主窗口再听。'),
          actions: [
            TextButton(
              key: const ValueKey('overlay-playback-close-cancel'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('继续听'),
            ),
            FilledButton(
              key: const ValueKey('overlay-playback-close-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('关闭并停止播放'),
            ),
          ],
        );
      },
    );
    _playbackCloseDialog = dialog;
    try {
      // 点遮罩/返回键关掉对话框 = 不关闭，播放与本轮资格保持。
      return await Navigator.of(context, rootNavigator: true).push(dialog) ??
          false;
    } finally {
      if (identical(_playbackCloseDialog, dialog)) _playbackCloseDialog = null;
    }
  }

  /// 长错误的完整内容：省略号之外的部分只有这里能看到。
  /// 长错误的完整内容：省略号之外的部分只有这里能看到。
  void _showHintDetail(String text) {
    unawaited(
      showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          key: const ValueKey('feedback-detail-dialog'),
          title: const Text('完整提示'),
          content: SingleChildScrollView(
            child: SelectableText(
              text,
              key: const ValueKey('feedback-detail-full'),
            ),
          ),
          actions: [
            TextButton(
              key: const ValueKey('feedback-detail-close'),
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('知道了'),
            ),
          ],
        ),
      ),
    );
  }

  /// 丢掉草稿前的确认框。返回 true 表示用户确认丢弃。
  Future<bool> _confirmDiscard() => showSpbConfirmDialog(
    context,
    dialogKey: const ValueKey('overlay-discard-dialog'),
    title: '丢弃这次的输入？',
    message: _hasPendingVoice
        ? '已输入的文字、已添加的附件和本次语音都不会保留。'
        : '已输入的文字和已添加的附件都不会保留。',
    cancelLabel: '继续编辑',
    cancelKey: const ValueKey('overlay-discard-cancel'),
    confirmLabel: '丢弃',
    confirmKey: const ValueKey('overlay-discard-confirm'),
    destructive: true,
  );

  @override
  Widget build(BuildContext context) {
    if (!_busy && widget.voiceActivation?.transcript != null) _onVoiceChanged();
    final content = _buildContent(context);
    // 不支持拖拽的平台原样返回 child（不产生额外 widget 层级）。
    final dropZone = widget.dragDrop.buildDropZone(
      onFiles: _addFiles,
      onHoverChanged: (hovering) {
        if (!mounted || _dragging == hovering) return;
        setState(() => _dragging = hovering);
      },
      child: content,
    );

    return PopScope(
      // 恒为 false：要区分「有草稿 → 确认」与「空 → 直接走」，而 `canPop`
      // 只是一个布尔，表达不了这层判断。真正的放行在 [_handleSystemBack]
      // 里经 [_close]（走宿主出口，不是 `Navigator.pop`，故不会二次触发本回调）。
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        // didPop 恒为 false（canPop 恒为 false），保留判断只为穷尽语义。
        if (didPop) return;
        _handleSystemBack();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): _handleCancel,
        },
        child: dropZone,
      ),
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
  Theme _withTouchTargets(Widget child) =>
      Theme(data: _touchTargetTheme(Theme.of(context)), child: child);

  /// 卡片（背景 + 边框 + 内边距 + 内容）。
  ///
  /// [fitContent] 决定卡片是否随内容长高：
  /// - true（悬浮窗）：`mainAxisSize.min`，高度 = 内容高度；
  /// - false（全屏页面）：铺满视口，按钮行用 `Expanded` 贴底。
  /// 发送门控原因；可发送时为 null。两种布局共用。
  ///
  /// 发送按钮禁用时点它没有任何反应，用户看不到「为什么不能发」。
  /// 这里只给非显然的原因（草稿为空、正在发送由状态行自己说明）。
  /// [continuousStatusVisible] 为 true 时跳过「连续听写状态行已经在说」的
  /// 几条原因。普通页把 `overlay-continuous-status` 渲染在语音工具条里，
  /// 那几句与门控行逐字相同时，窗口里会出现两行一样的字（且把窗口撑高）。
  String? _submitBlockedReason({bool continuousStatusVisible = false}) {
    // 与按钮的 `onPressed` 条件对齐：按钮在 `_canSubmit && !_hasOversizedAttachment`
    // 时可用。只判 `_canSubmit` 会把「附件超限」当成可发送，下面那条原因
    // 就永远不可达（附件超限本身不在 `_canSubmit` 里）。
    if (_canSubmit && !_hasOversizedAttachment) return null;
    if (_busy || _fillBusy || !_pageActive) return null;
    if (_attachments.loading) return '正在导入附件…';
    final voice = widget.voiceActivation;
    if (voice != null && voice.busy) {
      return switch (voice.phase) {
        VoiceActivationPhase.recording => '正在录音，说完请停顿',
        VoiceActivationPhase.starting => '正在打开麦克风…',
        VoiceActivationPhase.enrolling => '正在录制唤醒词…',
        VoiceActivationPhase.transcribing => '正在转写上一句…',
        _ => '正在更新唤醒词…',
      };
    }
    // 下面四条与 [_continuousStatus] 的来源重合（见参数说明）。
    if (!continuousStatusVisible) {
      if (_continuousSession.isProcessing) return '上一句还在处理，稍后再发';
      if (_decideBusy) return '正在听懂这句话…';
      if (_decisions.hasUnresolved) return _reentryNotice;
      if (!_decisionSession.sendAllowed) {
        return '有 ${_decisionSession.pendingCount} 条语音候选待处理';
      }
    }
    if (_editBusy) return '正在修改草稿…';
    if (_editSession.retryInstruction != null) return '改写失败，先重试或放弃改写';
    if (_editSession.hasPending) return '有未应用的改写，先撤销或重试';
    if (_hasOversizedAttachment) return '附件超出大小限制，先移除再发送';
    // 空草稿的禁用原因不需要文案：页面本来就是空的。
    if (!_hasDraft) return null;
    return '当前不可发送，请稍候';
  }

  /// 跳过没听清的那一句：只清掉这道门控，草稿不变，继续听下一句。
  /// 跳过没听清的那一句：只清掉这道门控，草稿不变，继续听下一句。
  void _skipUnresolvedUtterance() {
    if (!_decisions.hasUnresolved) return;
    _logHandsFree('跳过没听清的一句');
    _onHandsFreeAvatarReaction(AssistantAvatarReactionType.skip);
    _decisions.skip();
    setState(
      () => _hint = const Hint(
        '已跳过没听清的那句，草稿未变；可以重新说一次',
        HintKind.info,
        icon: Icons.skip_next,
        shortLabel: '已跳过',
      ),
    );
  }

  /// 全屏助手页的输入框固定在底部；仅贴合高度的宿主需要滚动到草稿。
  void _revealDraft() {
    if (!handsFree || widget.onContentHeight == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final anchor = _draftAnchorKey.currentContext;
      if (!mounted || anchor == null) return;
      final box = anchor.findRenderObject();
      final viewport = Scrollable.maybeOf(anchor)?.context.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      if (viewport is! RenderBox || !viewport.hasSize) return;
      final top = box.localToGlobal(Offset.zero).dy;
      final bottom = top + box.size.height;
      final viewTop = viewport.localToGlobal(Offset.zero).dy;
      final viewBottom = viewTop + viewport.size.height;
      if (top >= viewTop && bottom <= viewBottom) return;
      unawaited(
        Scrollable.ensureVisible(
          anchor,
          duration: SpbMotion.duration(context),
          // 与 [_revealReplyText] 同一取值：alignment 非 0 时，超过一屏的内容
          // 会被算成「负的行长比例」，反而把开头滚到视口之上。
          alignment: 0.0,
        ),
      );
    });
  }

  /// 首段到达时定位到正文，除非用户已滚动或正在回看。
  void _revealReplyText() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final anchor = _replyAnchorKey.currentContext;
      if (!mounted ||
          anchor == null ||
          _readingEarlier ||
          _selectedTurn != null ||
          _historyExpanded) {
        return;
      }
      unawaited(
        Scrollable.ensureVisible(
          anchor,
          // 走 [_SpbMotion] 而不是写死 220 ms：系统要求减少动效时归零
          // （`motion.dart` 的约定，这类 API 接受零时长）。
          duration: SpbMotion.duration(context),
          // alignment 必须为 0：超过一屏的长回复在 5% 处会被算成「负的行长
          // 比例」，反而把正文开头滚到视口之上。
          alignment: 0.0,
        ),
      );
    });
  }
}

/// 服务端 `ValidateUIContext` 的实体 id 字符集（`uiIDPattern`）。
///
/// 页面快照里任何 id 不合规都会让整个 `/api/voice/decisions` 请求被 400
/// 拒绝；音频的 [AgentFileItem.id] 是归一化相对路径（含 `/`），不能直接
/// 作为实体 id 发给服务端。
final RegExp _voiceUiEntityIdPattern = RegExp(r'^[A-Za-z0-9_.:-]{1,128}$');

String _voiceUiSafeEntityId(String preferred, String fallback) =>
    _voiceUiEntityIdPattern.hasMatch(preferred) ? preferred : fallback;

/// 音频实体优先用稳定且符合字符集的 `ufsFileId`，缺失/不合规时退回序号。
String _voiceAudioEntityId(AgentFileItem file, int ordinal) {
  final ufsId = file.ufsFileId ?? '';
  if (ufsId.isNotEmpty) {
    final candidate = 'audio:$ufsId';
    if (_voiceUiEntityIdPattern.hasMatch(candidate)) return candidate;
  }
  return 'audio:$ordinal';
}

/// 一次异步语音动作的页面快照；取消信号不能替代结果归属校验。
class _VoiceActionScope {
  const _VoiceActionScope({
    required this.epoch,
    required this.accountId,
    required this.sessionId,
    required this.baseRevision,
    required this.attachmentVersion,
    required this.draftText,
    required this.staged,
    required this.voice,
    required this.transcriptRevision,
    required this.transcript,
  });

  final int epoch;
  final String accountId;
  final String sessionId;
  final int baseRevision;
  final int attachmentVersion;
  final String draftText;
  final VoiceStagedUtterance? staged;
  final VoiceActivationController? voice;
  final int? transcriptRevision;
  final String? transcript;
}

enum _CaptureFeedback { ready, processing, paused, retry }

/// 48 dp 触控下限：`Outlined`/`Filled`/`Text`/`Icon` 四类按钮统一。
///
/// 免手页与普通页、桌面悬浮窗与移动端全屏页套的是同一份：同一个按钮不该
/// 在两种布局下高度不同（§6.125 §2 的触控约束）。
const ButtonStyle _kTouchTarget = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(48, 48)),
);

/// 把 [_kTouchTarget] 应用到 [theme] 的四类按钮上（见 [_kTouchTarget]）。
ThemeData _touchTargetTheme(ThemeData theme) => theme.copyWith(
  outlinedButtonTheme: const OutlinedButtonThemeData(style: _kTouchTarget),
  filledButtonTheme: const FilledButtonThemeData(style: _kTouchTarget),
  textButtonTheme: const TextButtonThemeData(style: _kTouchTarget),
  iconButtonTheme: const IconButtonThemeData(style: _kTouchTarget),
);
