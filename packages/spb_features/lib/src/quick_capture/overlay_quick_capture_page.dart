import 'dart:async';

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
import '../settings/voice_activation_card.dart';
import 'assistant_view.dart';
import 'voice_command.dart';

/// 全局悬浮输入窗（overlay quick capture）的提交回调。
///
/// ## 为什么参数是「文本 + 附件」而不是一个 Request 对象
///
/// 本页的全部职责就是收集这两样东西。用对象会让「谁负责把 `DroppedFile`
/// 读成字节」这个问题变得含糊——而那个决定有性能后果（大文件不能同步读）。
/// 这里明确：**本页负责读取字节**（它有进度 UI 可以反馈），回调只收结果。
///
/// ## 为什么没有 groupId / agentId
///
/// 这是无归属入口，用类型把「调用方不指定归属」钉死：本端点的整个意义就是
/// 「调用方不指定归属，由服务端分类链判定」。若回调签名里留一个 `groupId`
/// 参数，将来总会有人图省事传上「上次落点」——那就绕过了分类链，把消息
/// 塞进了一个未经判定的对话。
///
/// 服务端同样刻意不接受 `group_id`/`agent_id`/`user_id`（见
/// `chat_quick_capture.go` 文件头的安全性说明），故这里在客户端也把口子关掉。
typedef OverlaySubmit = Future<QuickCaptureEnqueueResult> Function({
  required String input,
  required List<QuickCaptureAttachment> attachments,
  void Function(int done, int total)? onUploadProgress,
  SubmissionAttempt? attempt,
  bool Function()? canEnqueue,
});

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

/// 单个附件的上限（字节）。
///
/// ## 为什么客户端也要设一个上限
///
/// 服务端（mq-server）有自己的上限（默认 50 MiB，可配）。客户端设这个是
/// **体验**考虑而非安全：让用户立刻知道「这个文件太大了」，而不是上传到
/// 99% 才被 413 拒绝。故取值与服务端默认一致，但**不作为唯一防线**——
/// 服务端返回 413 时仍要正确处理（见 [_OverlayQuickCapturePageState._submit]）。
///
/// 若服务端把上限调小，客户端这个值会偏大：用户仍会看到服务端的 413 提示，
/// 只是晚了一点。这个偏差是可接受的（反过来调大才会造成误导）。
const int kOverlayMaxAttachmentBytes = 50 * 1024 * 1024;

/// 附件区折叠前最多直接渲染几个 chip（其余收进 `+N`）。
///
/// 窗口高度贴合内容（[onContentHeight]），每多一排 chip 窗口就长高一截，
/// 看上去像「拖个文件窗就跳一下」。钉在 3 个：720 宽下刚好两排，再多也
/// 不再长高；超限或不可读的附件例外（见 `_attachmentsCollapsed`）。
const int kOverlayMaxVisibleAttachments = 3;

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
class OverlayQuickCapturePage extends StatefulWidget {
  const OverlayQuickCapturePage({
    super.key,
    required this.submit,
    required this.dragDrop,
    this.onContentHeight,
    this.onClose,
    this.hintText,
    this.autofocus = true,
    this.showKeyboardHints = false,
    this.handsFree = false,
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
    this.createVoiceReply,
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

  /// 每次自动播报创建一个等待器；null 表示宿主没有接入回复语音。
  final QuickCaptureVoiceReply Function()? createVoiceReply;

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

  /// 免手模式：只渲染大字状态、当前草稿和本轮反馈，隐藏常规控件细节。
  ///
  /// 布局差异只影响呈现，语音会话、决策、改写与提交仍走同一套状态机——
  /// 否则两套页面会各自漂移出不同的发送门控。
  final bool handsFree;

  /// 进入页面后自动开启连续听写；仅在 [handsFree] 且已注入语音控制器时生效。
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

  @override
  State<OverlayQuickCapturePage> createState() =>
      _OverlayQuickCapturePageState();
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

/// 一次异步语音动作的页面快照；取消信号不能替代结果归属校验。
class _VoiceActionScope {
  const _VoiceActionScope({
    required this.epoch,
    required this.accountId,
    required this.sessionId,
    required this.baseRevision,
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
  final String draftText;
  final VoiceStagedUtterance? staged;
  final VoiceActivationController? voice;
  final int? transcriptRevision;
  final String? transcript;
}

enum _HandsFreeStage { idle, sending, waiting, playing, resuming, paused }

/// 免手页状态行的语义色调。
///
/// 状态行的图标与颜色必须说真话：麦克风已暂停时不能挂声波图标，错误也不能
/// 画成正常态的主色（§6.125 §11.14）。
enum _HandsFreeTone { listening, busy, playing, paused, error, idle }

/// 免手页的非视觉提示事件。
///
/// 只分三级，不能用大量提示音：事件越多用户越分不清（§6.125 §11.14）。
enum _HandsFreeCue { sent, replyArrived, needsRepeat }

/// 一轮回复的存档，用于「之前的回复」列表（§6.125 §11.19）。
///
/// 只留本次会话内的有界条数：这是让用户回头再听一遍，不是消息历史。
class _HandsFreeReplyRecord {
  const _HandsFreeReplyRecord({
    required this.accountId,
    required this.requestId,
    required this.input,
    required this.text,
    required this.audio,
    required this.ttsStatus,
    this.groupTitle = '',
    this.agentId = '',
  });

  final String accountId;
  final String requestId;

  /// 触发这次回复的那句话（列表里说明「这条是在回答什么」）。
  final String input;
  final String text;
  final List<AgentFileItem> audio;
  final QuickCaptureTtsStatus? ttsStatus;

  /// 服务端判定的目标对话标题（展示用；未绑定到轮次时为空）。
  final String groupTitle;

  /// 回答这条消息的 agent id（展示用；名称由宿主注入的名称表解析）。
  final String agentId;
}

class _HandsFreeStatusVisual {
  const _HandsFreeStatusVisual(this.tone, this.icon);

  final _HandsFreeTone tone;
  final IconData icon;
}

class _OverlayQuickCapturePageState extends State<OverlayQuickCapturePage>
    with WidgetsBindingObserver {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();

  final _attachments = <_PendingAttachment>[];

  /// 附件区是否已展开（超过 [kOverlayMaxVisibleAttachments] 时才有意义）。
  bool _attachmentsExpanded = false;

  bool _busy = false;
  bool _dragging = false;
  bool _loadingInitialFiles = false;

  /// 一次性提示（提交结果）。null 表示无提示。
  ///
  /// 用内联提示而非 SnackBar：本窗口很矮，SnackBar 会盖住输入框，且它带自动
  /// 消失计时（widget test 里需要 pumpAndSettle 等待，容易引入时序脆弱性）。
  Hint? _hint;

  /// 上传进度（已完成数 / 总数）。null 表示当前不在上传阶段。
  (int, int)? _uploadProgress;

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

  /// 连续听写会话（默认关闭；只有用户点「连续听写」才启动）。
  ///
  /// 草稿版本、撤销和「哪一句算过期」只在 [ContinuousVoiceSession] 里判断，
  /// 页面只负责把平台采集相位适配成 domain 事件（`beginUtterance` 在进入
  /// 转写时调用）。
  late ContinuousVoiceSession _continuousSession;

  /// 决策候选会话：有界候选 + 发送资格（V2）。
  late VoiceDecisionSession _decisionSession;

  /// 改写/重录会话：快照、diff、撤销与重录目标。
  late VoiceDraftEditSession _editSession;

  /// 无法识别后的重输上下文（同一时间最多一个待恢复问题）。
  ///
  /// 本句转写先暂存在 [ContinuousVoiceSession]：明确追加才写草稿，其余情况保留
  /// 原稿、记录本上下文并恢复采集，等用户完整重说。
  late VoiceReentrySession _reentry;

  /// 已说「重录」后待用户重说的替换目标；null 表示没有待重录。
  ///
  /// 计划在开始时快照了草稿与版本，下一句只按该快照替换；草稿已变则作废，
  /// 绝不用旧快照覆盖用户后来的编辑。
  VoiceRerecordPlan? _rerecordPlan;

  bool _editBusy = false;
  int _editSeq = 0;

  /// 免手页自动播报：偏好、等待器与已取到的语音分段。
  late bool _ttsEnabled;
  QuickCaptureVoiceReply? _voiceReply;
  String? _voiceReplyAccountId;
  String _voiceReplyText = '';
  QuickCaptureTtsStatus? _voiceReplyTtsStatus;
  bool _voiceReplyAutoPlay = false;
  bool _voiceReplyManualPlay = false;
  _HandsFreeStage _handsFreeStage = _HandsFreeStage.idle;
  String? _handsFreeNotice;
  bool _handsFreeContinue = false;

  /// 用户显式撤销了「播完继续听」。
  ///
  /// 与 [_handsFreeContinue] 分开存：撤销后仍要能把已保留的语音重播出来，但
  /// 重播不应重新追认续听（§6.125 §11.14）。下一次提交、再唤醒或点「开始听」
  /// 会重新拿到续听许可。
  bool _handsFreeRevoked = false;
  int _handsFreeRound = 0;
  int _handsFreeLeaseRevision = 0;
  bool get _handsFreeManaged =>
      widget.handsFree &&
      _handsFreeStage != _HandsFreeStage.idle &&
      _handsFreeStage != _HandsFreeStage.paused;

  void _invalidateHandsFree() {
    _handsFreeRound++;
    _handsFreeNotice = null;
    _handsFreeContinue = false;
    _handsFreeStage = _HandsFreeStage.paused;
  }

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
    final voice = widget.voiceActivation;
    try {
      await voice?.monitorDuringReply();
    } catch (_) {
      // 监听启动失败不能宣称已边播边听；保留明确恢复入口。
      if (_replyRoundCurrent(round, account, activity)) {
        _pauseReplyLoop('无法开启播报监听');
      }
      return false;
    }
    if (!_replyRoundCurrent(round, account, activity)) return false;
    setState(() => _handsFreeStage = _HandsFreeStage.playing);
    return true;
  }

  void _pauseReplyLoop(String message) {
    _invalidateHandsFree();
    _continuousStarting = false;
    _voiceReplyAutoPlay = false;
    _voiceReplyManualPlay = false;
    _continuousSession.stop();
    unawaited(widget.voiceActivation?.stopReplyMonitoring());
    _voiceReplyHint = message;
    _handsFreeNotice = '采集已停止；详情见回复状态';
    unawaited(
      _voiceReplyPlayerControl.stop().catchError((Object _) {
        // 已撤销本轮续听；停止失败保留显式恢复入口，不能再自动开麦。
      }),
    );
    if (mounted) setState(() {});
  }

  /// 跳过剩余播放，并按原授权决定是否继续听。
  ///
  /// 只停音频、不撤销续听：`_settleReplyRound` 已经做了「停播放 → 核对账号/
  /// 页面/设备 → 按继续意愿恢复」，这里不重复那套资格检查。
  void _skipReplyPlayback() {
    if (!_handsFreeManaged) return;
    _logHandsFree('跳过播放');
    setState(() => _voiceReplyHint = '已跳过剩余播放');
    unawaited(
      _settleReplyRound(
        _handsFreeRound,
        widget.submissionAccountId?.call() ?? '',
        _pageActivityEpoch,
      ),
    );
  }

  /// 撤销「播完继续听」的意愿，但不打断当前播放。
  ///
  /// 与 [_pauseReplyLoop] 的区别：这一条只改续听许可，音频继续放到结尾，
  /// 结束时由 [_settleReplyRound] 保持采集关闭。
  void _revokeHandsFreeContinue() {
    if (!_handsFreeContinue && _handsFreeRevoked) return;
    _logHandsFree('撤销续听');
    setState(() {
      _handsFreeRevoked = true;
      _handsFreeContinue = false;
      _voiceReplyHint = '播放结束后不再自动继续听';
    });
  }

  // 正文已到且本轮无需出声时，TTS 只负责补齐可重播的音频。
  void _settleSilentReplyIfReady() {
    if (_handsFreeStage == _HandsFreeStage.waiting &&
        !_voiceReplyAutoPlay &&
        _voiceReplyTextComplete &&
        _voiceReplyText.isNotEmpty) {
      unawaited(
        _settleReplyRound(
          _handsFreeRound,
          _voiceReplyAccountId!,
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
    if (!_replyRoundCurrent(round, account, activity) ||
        _handsFreeStage == _HandsFreeStage.resuming) {
      return;
    }
    setState(() => _handsFreeStage = _HandsFreeStage.resuming);
    try {
      await _voiceReplyPlayerControl.stop();
      if (!_replyRoundCurrent(round, account, activity)) return;
      setState(() {
        _voiceReplyAutoPlay = false;
        _voiceReplyManualPlay = false;
      });
      final voice = widget.voiceActivation;
      if (!_handsFreeContinue) {
        await voice?.stopReplyMonitoring();
        if (!_replyRoundCurrent(round, account, activity)) return;
        _handsFreeRound++;
        if (playbackCompleted) {
          _voiceReplyHint = '回复播放完成，采集保持关闭';
          _handsFreeNotice = '播放已完成，采集已停止';
        }
        setState(() => _handsFreeStage = _HandsFreeStage.paused);
        return;
      }
      if (voice == null ||
          !voice.canResumeAfterReply ||
          voice.leaseLossRevision != _handsFreeLeaseRevision) {
        _pauseReplyLoop('设备或输入会话已变化');
        return;
      }
      _continuousStarting = true;
      final resumed = await voice.resumeAfterReply(
        onLocalCommand: _consumeLocalCommand,
      );
      if (!_replyRoundCurrent(round, account, activity)) return;
      if (!resumed) {
        _pauseReplyLoop('无法恢复麦克风');
        return;
      }
      _handsFreeNotice = null;
      _continuousSession.resume();
      if (playbackCompleted) _voiceReplyHint = '回复播放完成，已恢复监听';
      _continuousStarting = false;
      _handsFreeRound++; // 该回复的重复/迟到完成通知不再拥有开麦权限。
      setState(() => _handsFreeStage = _HandsFreeStage.idle);
    } catch (_) {
      // 停止/恢复失败不能循环重开设备。
      if (_replyRoundCurrent(round, account, activity)) {
        _pauseReplyLoop('恢复监听失败');
      }
    } finally {
      if (round == _handsFreeRound) _continuousStarting = false;
    }
  }

  void _replyPlaybackEnded(
    int round,
    String account,
    int activity,
    AgentMediaPlaybackEnd end,
  ) {
    if (!_replyRoundCurrent(round, account, activity)) return;
    if (end == AgentMediaPlaybackEnd.completed) {
      if (_selectedReply == null && _voiceReplyLoading) return;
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
  int _voiceReplyPlaybackEpoch = 0;
  List<AgentFileItem> _voiceReplyAudio = const [];
  List<AgentFileItem> _voiceReplyPlaybackAudio = const [];
  bool _voiceReplyTextComplete = false;

  /// 本轮 TTS 分段增量：首段挂载播放器后，晚到分段经此追加进播放队列。
  /// 播放器按 turnId 过滤，跨轮旧列表不会混入。
  final _voiceReplyAudioUpdates =
      StreamController<List<AgentFileItem>>.broadcast();
  bool _voiceReplyLoading = false;
  String? _voiceReplyHint;

  /// 回复正文的滚动锚点（正文到达后滚到可见位置）。
  final _replyAnchorKey = GlobalKey();

  /// 草稿的滚动锚点（语音追加后把草稿带回可见区，见 [_revealDraft]）。
  final _draftAnchorKey = GlobalKey();

  /// 本次会话内的回复存档（最近的在最后）与当前选中的请求。
  ///
  /// 有界：免手场景要的是「刚才那句再说一遍」，不是可翻阅的消息历史。
  final _replyHistory = <_HandsFreeReplyRecord>[];

  /// 等待回复正文的看门狗。
  ///
  /// 服务端不返回、代理吞包、连接挂起时，免手用户看不见转圈也点不到
  /// 「停止等待」——必须走到屏幕前才能自救。超时后如实收尾并恢复采集
  /// （§6.125 §11.20）。
  Timer? _replyWatchdog;
  static const _replyWaitTimeout = Duration(seconds: 90);
  static const _replyHistoryLimit = 6;
  String? _voiceReplyRequestId;
  _HandsFreeReplyRecord? _selectedReply;
  bool _selectingReply = false;
  bool _historyExpanded = false;

  /// 本轮回复的身份：由服务端判定的轮次解析，**不是**本地落点猜测。
  ///
  /// 提交前为空（无归属入口本来就没有 group，§6.7）；绑定到轮次后才有值，
  /// 助手页标题与头像由此渲染。切账号/换轮次时必须清空，否则会把上一轮
  /// （甚至上一账号）的 agent 名挂到新对话上。
  String _replyAgentId = '';
  String _replyGroupTitle = '';

  /// 当前这轮回复对应的问题（对话流里用户那一侧）。
  String _voiceReplyInput = '';

  /// 助手身份：agent 名由宿主注入的名称表解析，未注入时只显示对话标题。
  AssistantIdentity get _currentIdentity => AssistantIdentity(
    agentId: _replyAgentId,
    agentName: _replyAgentId.isEmpty
        ? ''
        : (widget.agentNameOf?.call(_replyAgentId) ?? ''),
    groupTitle: _replyGroupTitle,
  );

  /// 选中历史回复时，身份跟着那一条走。
  AssistantIdentity _identityOf(_HandsFreeReplyRecord record) =>
      AssistantIdentity(
        agentId: record.agentId,
        agentName: record.agentId.isEmpty
            ? ''
            : (widget.agentNameOf?.call(record.agentId) ?? ''),
        groupTitle: record.groupTitle,
      );

  String get _displayedReplyText => _selectedReply?.text ?? _voiceReplyText;
  List<AgentFileItem> get _displayedReplyAudio =>
      _selectedReply?.audio ?? _voiceReplyAudio;

  /// 在途决策/改写的取消信号；null 表示没有在途请求。
  CancelSignal? _decideSignal;
  CancelSignal? _editSignal;
  int _voiceActionEpoch = 0;

  /// 本页当前绑定的账号（首次事件时初始化）；变化即视为切账号/换会话。
  String? _accountScope;

  /// 正在等待控制器进入连续模式。
  ///
  /// 开麦期间控制器会先通知一次 `off/continuous=false`，页面不能把这当成
  /// 「外部结束了连续听写」而撤掉刚开启的会话；只有本页主动等待结束后，
  /// `!continuousMode && phase == off` 才表示会话真的被外部结束。
  bool _continuousStarting = false;

  int _pageActivityEpoch = 0;
  ModalRoute<dynamic>? _pageRoute;
  bool _routeCurrent = true;
  DialogRoute<bool>? _playbackCloseDialog;
  late bool _appForeground;

  // 本页的播放关闭确认不撤销播放资格；真正的新页面覆盖它时仍会失效。
  bool get _inputRouteActive =>
      (_pageRoute?.isCurrent ?? true) ||
      (_playbackCloseDialog?.isCurrent ?? false);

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

  /// 决策请求的会话关联 ID（每次重新开启连续输入更换；不是凭证）。
  late String _voiceSessionId;

  bool _decideBusy = false;
  bool _switchingToHandsFree = false;

  bool get _continuousActive =>
      _continuousSession.phase != ContinuousVoicePhase.off;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appForeground =
        lifecycle != AppLifecycleState.hidden &&
        lifecycle != AppLifecycleState.paused &&
        lifecycle != AppLifecycleState.detached;
    _ttsEnabled = widget.handsFreeTtsEnabled;
    _accountScope = widget.submissionAccountId?.call() ?? '';
    _controller.text = widget.initialText;
    _continuousSession = ContinuousVoiceSession(
      initialText: widget.initialText,
    );
    _decisionSession = VoiceDecisionSession(voice: _continuousSession);
    _editSession = VoiceDraftEditSession(
      voice: _continuousSession,
      decisions: _decisionSession,
    );
    _reentry = VoiceReentrySession();
    _voiceSessionId = 'vs${DateTime.now().microsecondsSinceEpoch}';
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
    if (widget.handsFree) {
      // 首帧后再点亮：initState 内直接调平台通道会与首帧渲染互相等待。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncScreenAwake();
      });
    }
    if (widget.handsFree && widget.autoStartVoice) {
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
      _loadingInitialFiles = true;
      _addFiles(widget.initialFiles).whenComplete(() {
        if (mounted) setState(() => _loadingInitialFiles = false);
      });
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

  /// 后台/路由覆盖永久收回本代发送和播放资格，返回不会恢复旧授权。
  void _deactivateInputPage({bool deferCapture = false}) {
    _pageActivityEpoch++;
    widget.handsFreeWakeIntent?.clear();
    _cancelInFlightVoice('输入页已不可见');
    final ownsCapture =
        _continuousActive ||
        _continuousStarting ||
        _commandMode ||
        (widget.voiceActivation?.monitoringReply ?? false);
    _continuousSession.stop();
    _decisionSession.clear();
    _reentry.clear();
    _rerecordPlan = null;
    _editSession.invalidate('输入页已不可见');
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
    if (mounted) setState(() {});
  }

  void _cancelVoiceReply() {
    _cancelReplyWatchdog();
    _invalidateHandsFree();
    _voiceReply?.dispose();
    _voiceReply = null;
    _voiceReplyAccountId = null;
    _voiceReplyLoading = false;
    _voiceReplyText = '';
    _selectedReply = null;
    _voiceReplyTtsStatus = null;
    _voiceReplyAutoPlay = false;
    _voiceReplyManualPlay = false;
    _voiceReplyPlaybackEpoch++;
    // 包含手动重播（此时可能没有连续听写会话），离页也必须释放监听。
    unawaited(widget.voiceActivation?.stopReplyMonitoring());
    _voiceReplyAudio = const [];
    _voiceReplyPlaybackAudio = const [];
    _voiceReplyTextComplete = false;
    _voiceReplyHint = null;
  }

  /// 免手页是否应保持亮屏：页面在前台且仍为当前路由。
  void _syncScreenAwake() =>
      _requestScreenAwake(widget.handsFree && _pageActive);

  /// 串行切换屏幕常亮；平台不支持或调用失败只影响体验，不能让页面崩溃。
  void _requestScreenAwake(bool enabled) {
    final target = widget.handsFree && enabled;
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
  void didUpdateWidget(covariant OverlayQuickCapturePage oldWidget) {
    if (oldWidget.handsFreeTtsEnabled != widget.handsFreeTtsEnabled) {
      _ttsEnabled = widget.handsFreeTtsEnabled;
      if (!_ttsEnabled) {
        _revokeAutoplayThisRound();
        if (_voiceReplyTtsStatus != null) {
          _voiceReplyHint = _ttsResultHint(_voiceReplyTtsStatus!);
        }
      }
    }
    super.didUpdateWidget(oldWidget);
    _syncAccountScope();
    if (_voiceReplyAccountId != null &&
        _voiceReplyAccountId != (widget.submissionAccountId?.call() ?? '')) {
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
      oldWidget.voiceActivation?.removeListener(_onVoiceChanged);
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

  bool _voiceUpdateScheduled = false;

  void _onVoiceChanged() {
    // 转写可在同一帧内成功/失败；先绑定发起时的草稿版本，再合并 UI 通知。
    // 不能在 review 时补登记：那会把迟到或已消费的结果当成新句子。
    if (mounted &&
        _pageActive &&
        _continuousActive &&
        _continuousSession.canListen &&
        widget.voiceActivation?.phase == VoiceActivationPhase.transcribing) {
      _continuousSession.beginUtterance();
    }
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
        _pauseReplyLoop('设备被占用');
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
        if (widget.handsFree && matchHandsFreePlaybackCommand(text)) {
          voice!.acknowledgeTranscript(voice.transcriptRevision);
          _replayVoiceReply();
          return;
        }
        if (widget.handsFree && matchStrictVoiceSend(text).matched) {
          voice!.acknowledgeTranscript(voice.transcriptRevision);
          setState(
            () => _hint = const Hint('请在连续听写中确认发送，或点发送按钮', HintKind.info),
          );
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
    if (!widget.handsFree || !(widget.handsFreeWakeIntent?.take() ?? false)) {
      return;
    }
    if (_busy || _fillBusy || _continuousStarting) return;
    if (_voiceReplyAccountId != null) _stopVoiceReplyWaiting(resume: false);
    if (_handsFreeManaged) {
      _invalidateHandsFree();
      _continuousSession.stop();
    }
    if (_continuousActive &&
        !(widget.voiceActivation?.continuousMode ?? false)) {
      _continuousSession.stop();
      _decisionSession.clear();
      _rerecordPlan = null;
      _editSession.invalidate('唤醒后重新接管连续输入');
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
    if (!_continuousStarting &&
        !voice.continuousMode &&
        (voice.phase == VoiceActivationPhase.off ||
            voice.phase == VoiceActivationPhase.error ||
            voice.phase == VoiceActivationPhase.paused)) {
      // 租约丢失/采集失败可能发生在处理一句话时；立即撤掉该句动作权限，
      // 回到显式「开始听」，不能留下虚假的监听态或不可继续的 processing。
      _cancelInFlightVoice('连续采集已结束');
      session.stop();
      _decisionSession.clear();
      _rerecordPlan = null;
      _editSession.invalidate('连续采集已结束');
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
    }
    if (text != null && text.isNotEmpty) {
      final token = session.pendingToken;
      if (token != null) {
        if (widget.handsFree && matchStrictVoiceSend(text).matched) {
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
          _ => null,
        };
        if (command != null && _consumeLocalCommand(command)) return;
        if (widget.handsFree &&
            _rerecordPlan == null &&
            !_reentry.hasUnresolved &&
            !_editSession.hasPending &&
            matchHandsFreePlaybackCommand(text)) {
          session.discardUtterance(token);
          voice.acknowledgeTranscript(voice.transcriptRevision);
          _replayVoiceReply();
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
        if (_reentry.hasUnresolved && matchVoiceReentryControl(text)) {
          session.discardUtterance(token);
          voice.acknowledgeTranscript(voice.transcriptRevision);
          _rerecordPlan = null;
          _reentry.skip();
          setState(() => _hint = const Hint('已跳过这句，草稿未变', HintKind.info));
          return;
        }
        // 说了「重录」之后的下一句是替换文本：它不进正文，也不请求决策。
        final rerecord = _rerecordPlan;
        if (rerecord != null) {
          _rerecordPlan = null;
          session.discardUtterance(token);
          voice.acknowledgeTranscript(voice.transcriptRevision);
          final replaced = _editSession.applyRerecord(rerecord, text);
          if (replaced) {
            _reentry.accept();
            _syncDraftFromSession();
            setState(
              () => _hint = Hint(
                '已用重录替换「${rerecord.replacementTarget}」',
                HintKind.info,
              ),
            );
          } else {
            _reentry.clear();
            setState(
              () => _hint = Hint(
                rerecord.reason ?? '草稿已变化，替换未执行；原稿保留',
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
            _startVoiceDecision(
              utteranceId: token.utteranceId,
              latestText: text.trim(),
            );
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
      session.stop();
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
      attachmentVersion: _attachments.length,
      foreground: _pageActive,
      // 这里**不**看 `ContinuousVoiceSession.isProcessing`：本次确认句自己就
      // 处于暂存/处理态，那是串行化的前提而不是「还有别的工作在跑」。
      // 其余在途工作（改写、附件、填列、提交）仍必须算作处理中。
      processing:
          _editBusy ||
          _fillBusy ||
          _busy ||
          _editSession.hasPending ||
          _editSession.retryInstruction != null,
      hasPendingCandidate: _decisionSession.hasPending,
      hasRerecordTarget: _rerecordPlan != null,
      unresolvedReentry: _reentry.hasUnresolved,
      unknownAttempt: _hasUnknownAttempt,
      recoveryEpoch: _reentry.epoch,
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
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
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
  String _continuousStatus(VoiceActivationController? voice) {
    final session = _continuousSession;
    if (_handsFreeManaged) {
      return switch (_handsFreeStage) {
        _HandsFreeStage.sending => '正在发送，麦克风已暂停',
        _HandsFreeStage.waiting =>
          _voiceReplyText.isEmpty ? '等待回复，麦克风已暂停' : '已收到回复，等待语音；麦克风已暂停',
        _HandsFreeStage.playing =>
          voice?.monitoringReply == true ? '正在播放回复，麦克风监听中' : '正在播放回复，麦克风未开启',
        _ => '正在恢复监听…',
      };
    }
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
    if (_reentry.hasUnresolved) return _reentryNotice;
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
      setState(() => _hint = const Hint('正在发送，请稍候…', HintKind.info));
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
        !widget.handsFree ||
        !_pageActive ||
        _handsFreeManaged ||
        _busy ||
        _fillBusy ||
        _editBusy ||
        _decideBusy ||
        _accountScope != (widget.submissionAccountId?.call() ?? '')) {
      return false;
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
        if (!_reentry.hasUnresolved) return false;
        return consume(() {
          _rerecordPlan = null;
          _skipUnresolvedUtterance();
        });
      case LocalVoiceCommand.pause:
        if (_rerecordPlan != null || _editSession.hasPending) return false;
        return consume(() => unawaited(_toggleContinuousPause()));
      case LocalVoiceCommand.replay:
        if (_reentry.hasUnresolved ||
            _rerecordPlan != null ||
            _editSession.hasPending ||
            _voiceReplyLoading ||
            _selectingReply ||
            _displayedReplyAudio.isEmpty ||
            widget.loadVoiceReplyMedia == null ||
            widget.createVoiceReplyPlayer == null) {
          return false;
        }
        return consume(_replayVoiceReply);
    }
  }

  /// 显式开启连续听写（默认关闭；不允许唤醒词或听写入口隐式开启）。
  Future<void> _startContinuousMode() async {
    if (!_pageActive) return;
    final activityEpoch = _pageActivityEpoch;
    final voice = widget.voiceActivation;
    if (voice == null) {
      setState(() => _hint = const Hint('当前入口不支持语音输入', HintKind.warn));
      return;
    }
    if (_busy || _fillBusy) {
      setState(() => _hint = const Hint('正在发送，请稍候…', HintKind.info));
      return;
    }
    if (_continuousActive) return;
    if (widget.handsFree) {
      _handsFreeRound++;
      _handsFreeContinue = true;
      _handsFreeRevoked = false;
      _handsFreeStage = _HandsFreeStage.idle;
      _handsFreeNotice = null;
      _handsFreeLeaseRevision = voice.leaseLossRevision;
      _voiceReplyAutoPlay = false;
      _voiceReplyManualPlay = false;
    }
    _logHandsFree('开始听写');
    _cancelInFlightVoice('开始新的连续听写');
    _voiceSessionId =
        'vs${DateTime.now().microsecondsSinceEpoch}-$_voiceActionEpoch';
    if (_commandMode) _exitCommandMode();
    final session = _continuousSession..start();
    // 唤醒极快时，转写结果可能先于页面挂载到达。这里先为它登记 utterance，
    // 后续 `_onVoiceChanged` 才能按连续会话决策/暂存；不能拖到通用监听里做，
    // 否则迟到的重复转写也会被当成本轮新输入再次追加。
    final pendingText = voice.transcript;
    if (session.canListen &&
        pendingText != null &&
        pendingText.isNotEmpty &&
        (voice.phase == VoiceActivationPhase.transcribing ||
            voice.phase == VoiceActivationPhase.review)) {
      session.beginUtterance();
    }
    _focusNode.unfocus();
    setState(() => _hint = null);
    _continuousStarting = true;
    try {
      if (widget.handsFree && _voiceReplyPlayerControl.attached) {
        await _voiceReplyPlayerControl.stop();
        if (!mounted || !_pageActive || activityEpoch != _pageActivityEpoch) {
          return;
        }
      }
      await voice.startContinuousListening(
        onLocalCommand: widget.handsFree ? _consumeLocalCommand : null,
      );
    } catch (_) {
      // 播放器无法确认停止时不得开麦，保留按钮供设备恢复后重试。
      _pauseReplyLoop('无法停止回复播放');
      return;
    } finally {
      _continuousStarting = false;
    }
    if (!mounted || !_pageActive) {
      // 页面在开麦期间被关掉或覆盖：此时 `_continuousActive` 还没来得及变 true，
      // 页面 dispose 的停止逻辑会提前返回。这里补一次停止，避免采集与看门狗
      // 在页面已经不存在后继续运行。
      if (voice.continuousMode) await voice.stop();
      return;
    }
    if (activityEpoch != _pageActivityEpoch) return;
    const started = {
      VoiceActivationPhase.starting,
      VoiceActivationPhase.listening,
      VoiceActivationPhase.recording,
      VoiceActivationPhase.transcribing,
      VoiceActivationPhase.review,
    };
    if (!voice.continuousMode || !started.contains(voice.phase)) {
      _logHandsFree('开麦失败', {'hasError': voice.error != null});
      session.stop();
      setState(
        () =>
            _hint = Hint(voice.error ?? '无法开始连续听写，请检查麦克风权限后重试', HintKind.warn),
      );
      return;
    }
    setState(() {});
  }

  /// 暂停 / 恢复连续听写（暂停只关麦，草稿与撤销历史保留）。
  Future<void> _toggleContinuousPause() async {
    final voice = widget.voiceActivation;
    if (voice == null || !_continuousActive || !_pageActive) return;
    if (widget.handsFree && _handsFreeManaged) {
      _pauseReplyLoop('已暂停自动续听');
      await voice.stop();
      return;
    }
    if (widget.handsFree && !voice.continuousMode) {
      _continuousSession.stop();
      await _startContinuousMode();
      return;
    }
    final paused =
        _continuousSession.phase == ContinuousVoicePhase.paused ||
        voice.continuousIdle;
    if (widget.handsFree) _handsFreeContinue = paused;
    if (paused) {
      _continuousStarting = true;
      _continuousSession.resume();
      setState(() {});
      try {
        await voice.resumeContinuous();
      } finally {
        _continuousStarting = false;
      }
      if (!mounted || !_pageActive) return;
      if (!voice.continuousMode ||
          voice.phase == VoiceActivationPhase.error ||
          voice.phase == VoiceActivationPhase.paused) {
        _continuousSession.stop();
        _hint = Hint(voice.error ?? '无法恢复采集', HintKind.warn);
      }
    } else {
      _cancelInFlightVoice('暂停连续听写');
      if (_continuousSession.isProcessing) {
        _continuousSession.fail('已暂停，未完成的语音动作已取消');
      }
      _continuousSession.pause();
      setState(() {});
      await voice.pauseContinuous();
    }
    if (mounted) setState(() {});
  }

  /// 结束连续听写：草稿保留，麦克风释放，在途请求取消。
  ///
  /// **不**把未完成的重输问题当作「已跳过」：用户只是关麦，不是放弃那句话。
  /// 问题继续阻止提交（按钮/Enter/语音都受门控），重新开麦后可重说、可
  /// 「跳过这句」，或直接手改草稿让旧上下文失效。
  Future<void> _stopContinuousMode({String? message}) async {
    if (!_continuousActive) return;
    if (widget.handsFree) {
      _invalidateHandsFree();
      _handsFreeNotice = '已结束采集';
      await _voiceReplyPlayerControl.stop();
      _voiceReplyAutoPlay = false;
      _voiceReplyManualPlay = false;
    }
    _cancelInFlightVoice('结束连续听写');
    _continuousSession.stop();
    _decisionSession.clear();
    _rerecordPlan = null;
    _editSession.invalidate('连续听写已结束');
    final unresolved = _reentry.hasUnresolved;
    _logHandsFree('结束听写', {'unresolved': unresolved});
    setState(
      () => _hint = Hint(
        message ??
            (unresolved
                ? '已结束连续听写；草稿已保留，上一句还没处理完（重新开麦后可重说或跳过）'
                : '已结束连续听写；草稿已保留'),
        unresolved ? HintKind.warn : HintKind.info,
      ),
    );
    if (widget.handsFree) {
      await widget.voiceActivation?.stop();
    } else {
      await widget.voiceActivation?.stopContinuous();
    }
  }

  /// 取消在途决策/改写请求（离页、停止、切账号、手动改稿、开始新会话）。
  ///
  /// 立即收回旧请求的写权限与 busy 所有权，再通知网络取消。
  /// 即使假接口或网络取消来不及，旧成功/失败/finally 也不能再影响新请求。
  void _cancelInFlightVoice(String reason) {
    _voiceActionEpoch++;
    _decideBusy = false;
    _editBusy = false;
    final decide = _decideSignal;
    _decideSignal = null;
    if (decide != null && !decide.isCancelled) decide.cancel(reason);
    final edit = _editSignal;
    _editSignal = null;
    if (edit != null && !edit.isCancelled) edit.cancel(reason);
  }

  _VoiceActionScope _captureVoiceAction() => _VoiceActionScope(
    epoch: _voiceActionEpoch,
    accountId: widget.submissionAccountId?.call() ?? '',
    sessionId: _voiceSessionId,
    baseRevision: _continuousSession.revision,
    draftText: _continuousSession.text,
    staged: _continuousSession.staged,
    voice: widget.voiceActivation,
    transcriptRevision: widget.voiceActivation?.transcriptRevision,
    transcript: widget.voiceActivation?.transcript,
  );

  bool _voiceActionCurrent(
    _VoiceActionScope scope,
    CancelSignal signal, {
    bool editing = false,
  }) {
    if (!mounted ||
        !_pageActive ||
        signal.isCancelled ||
        scope.epoch != _voiceActionEpoch ||
        !identical(editing ? _editSignal : _decideSignal, signal)) {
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
    _pageActivityEpoch++;
    _cancelVoiceReply();
    _cancelInFlightVoice(reason);
    _continuousSession.stop();
    _decisionSession.clear();
    _reentry.clear();
    _rerecordPlan = null;
    _editSession.invalidate(reason);
    _replyHistory.clear();
    _historyExpanded = false;
    _voiceReplyRequestId = null;
    _replyAgentId = '';
    _replyGroupTitle = '';
    _voiceReplyInput = '';
    _voiceSessionId = 'vs${DateTime.now().microsecondsSinceEpoch}';
    // 上一账号的转写不能落进新账号的草稿：先丢弃结果再停采集，否则控制器里
    // 残留的 transcript 会在「非连续模式」分支被当作正文追加。
    widget.voiceActivation?.discardTranscript();
    unawaited(widget.voiceActivation?.stopContinuous() ?? Future<void>.value());
    setState(() {
      if (showHint) _hint = Hint(reason, HintKind.warn);
    });
  }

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
  void _undoVoiceAppend() {
    if (!_continuousSession.undo()) {
      setState(() => _hint = const Hint('暂无可撤销的语音追加', HintKind.info));
      return;
    }
    _syncDraftFromSession();
    setState(() => _hint = const Hint('已撤销上一句语音追加', HintKind.info));
  }

  /// 发起一次语音决策（回调为 null 时不做任何事，保持 V1 直接追加）。
  ///
  /// 请求绑定暂存句及草稿快照；迟到结果不能重新绑定返回时的新正文。
  void _startVoiceDecision({
    required String utteranceId,
    required String latestText,
  }) {
    final decide = widget.voiceDecide;
    if (decide == null) return;
    if (_syncAccountScope()) return;
    final request = VoiceDecisionRequest(
      sessionId: _voiceSessionId,
      utteranceId: utteranceId,
      baseRevision: _continuousSession.revision,
      draftText: _continuousSession.text,
      latestText: latestText,
      resolveAction: widget.handsFree,
      allowedIntents: [
        for (final intent in VoiceIntent.values)
          if (!widget.handsFree || intent != VoiceIntent.unknown) intent,
      ],
    );
    final scope = _captureVoiceAction();
    final staged = scope.staged;
    if (staged == null ||
        staged.utteranceId != request.utteranceId ||
        staged.baseRevision != request.baseRevision ||
        staged.text != request.latestText) {
      return;
    }
    final signal = CancelSignal();
    _decideSignal = signal;
    setState(() => _decideBusy = true);
    unawaited(_runVoiceDecision(decide, request, scope, signal));
  }

  Future<void> _runVoiceDecision(
    VoiceDecide decide,
    VoiceDecisionRequest request,
    _VoiceActionScope scope,
    CancelSignal signal,
  ) async {
    try {
      final cancellable = widget.voiceDecideCancellable;
      final response = cancellable != null
          ? await cancellable(request, signal)
          : await decide(request);
      if (!_voiceActionCurrent(scope, signal)) return;
      await _applyDecision(request, response, scope, signal);
    } on Object catch (error) {
      if (!_voiceActionCurrent(scope, signal)) return;
      await _recordDecisionFailure(request, error);
    } finally {
      if (mounted && identical(_decideSignal, signal)) {
        _decideSignal = null;
        setState(() => _decideBusy = false);
      }
    }
  }

  /// 意图或证据不明确时保留草稿等待重说；明确的发送意图还需独立授权。
  Future<void> _applyDecision(
    VoiceDecisionRequest request,
    VoiceDecisionResponse response,
    _VoiceActionScope scope,
    CancelSignal signal,
  ) async {
    if (!_voiceActionCurrent(scope, signal)) return;
    if (response.sessionId != request.sessionId ||
        response.utteranceId != request.utteranceId ||
        response.baseRevision != request.baseRevision) {
      throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
    }
    _logHandsFree('决策', {
      'intent': response.topIntent.name,
      if (response.action != null) 'action': response.action!.name,
      'clarify': response.requiresClarification,
      'negated': response.negatedOrConditional.name,
      'compound': response.compoundOrAmbiguous.name,
    });
    final evidenceClear =
        !response.requiresClarification &&
        response.negatedOrConditional == VoiceEvidence.no &&
        response.compoundOrAmbiguous == VoiceEvidence.no;
    final action = response.action;
    if (action != null && !request.resolveAction) {
      throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
    }
    if (action == VoiceDecisionAction.clarify) {
      return _enterReentry(request, response);
    }
    final intent = action == null
        ? response.topIntent
        : parseVoiceIntent(action.name);
    if (action != null && !request.allowedIntents.contains(intent)) {
      throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
    }
    if (action != null || evidenceClear) {
      if (intent == VoiceIntent.append) {
        return _applyAppend(request, response);
      }
      if (intent == VoiceIntent.edit && widget.voiceEdit != null) {
        return _applyEdit(request);
      }
      if (intent == VoiceIntent.undo) {
        return _applyUndo(request);
      }
      if (intent == VoiceIntent.rerecord) {
        return _applyRerecord(request);
      }
      if (intent == VoiceIntent.send) {
        if (widget.handsFree &&
            !matchStrictVoiceSend(request.latestText).matched) {
          _continuousSession.releaseStaged();
          final voice = widget.voiceActivation;
          voice?.acknowledgeTranscript(voice.transcriptRevision);
          final hint = widget.voiceSendSettings?.enabled == true
              ? '要发送当前草稿，请单独说“确认”或点发送按钮'
              : '要发送当前草稿，请点发送按钮';
          setState(() => _hint = Hint(hint, HintKind.info));
          return;
        }
        return _applySend(_continuousSession.staged!);
      }
      // 用户明确要求取消：结束本次语音交互并保留草稿，不落回重说。
      if (intent == VoiceIntent.cancel) {
        return _applyCancel(request);
      }
    }
    await _enterReentry(request, response);
  }

  /// 严格发送：本地识别和远端意图共用整句匹配及领域资格。
  ///
  /// 确认句已暂存而从未进入正文；授权后在同一同步流程里释放暂存、消费控制器
  /// 结果、认领事务并提交。未授权时不追加、不发送，把本句留给重说/跳过。
  Future<void> _applySend(VoiceStagedUtterance utterance) async {
    final session = _continuousSession;
    final voice = widget.voiceActivation;
    final settings = widget.voiceSendSettings;
    if (settings == null || !settings.enabled) {
      if (widget.handsFree) {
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
        _beginReentry(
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
    if (!authorization.validFor(
      VoiceSendContext(
        accountId: widget.submissionAccountId?.call() ?? '',
        sessionId: _voiceSessionId,
        draftText: session.text.trim(),
        revision: session.revision,
        echoedRevision: session.revision,
        attachmentVersion: _attachments.length,
        recoveryEpoch: _reentry.epoch,
      ),
    )) {
      // 释放暂存会短暂进出相位；若这期间版本/轮次已变，旧授权就作废。
      setState(() => _hint = const Hint('草稿已变化，确认未生效；请重新说一次', HintKind.warn));
      return;
    }
    // 授权成立：草稿已是待发正文，确认句不在其中；请一次只走既有提交事务。
    _rerecordPlan = null;
    _reentry.accept();
    _syncDraftFromSession();
    setState(() => _hint = null);
    await _claimAndSubmit(automatic: true);
  }

  Future<void> _applyAppend(
    VoiceDecisionRequest request,
    VoiceDecisionResponse response,
  ) async {
    final session = _continuousSession;
    final voice = widget.voiceActivation;
    final outcome = session.commitStaged(
      expectedUtteranceId: response.utteranceId,
    );
    voice?.acknowledgeTranscript(voice.transcriptRevision);
    switch (outcome) {
      case VoiceCommitOutcome.applied:
        _reentry.accept();
        _syncDraftFromSession();
        setState(
          () => _hint = Hint('已追加：${request.latestText}', HintKind.info),
        );
      case VoiceCommitOutcome.stale:
        setState(
          () => _hint = Hint(session.message ?? '这句结果已过期，草稿未变', HintKind.warn),
        );
      case VoiceCommitOutcome.noStaged:
        setState(() => _hint = const Hint('这句语音已结束，未写入草稿', HintKind.warn));
    }
  }

  /// 修改指令：暂存文本只作为 instruction，`original_text` 是最后有效草稿。
  ///
  /// 改写完成前不消费控制器结果（否则改写与下一句会同时改同一个草稿），完成后
  /// 才恢复采集。失败保留原稿与可重试的修改要求，不自动发送。
  Future<void> _applyEdit(VoiceDecisionRequest request) async {
    final instruction = request.latestText;
    // 改写仍持有原暂存句；结果落地或失败时由改写请求自己消费，
    // 不能在 await 后按当时控制器的新 revision 消费下一句。
    await _runDraftEdit(instruction: instruction);
  }

  /// 取消：结束连续采集，保留当前草稿；确认句不进入正文。
  ///
  /// 只有整句证据干净（非否定/条件/复合句）才会走到这里，见 [_applyDecision]。
  /// 取消不是发送授权，也不撤销已有操作。
  Future<void> _applyCancel(VoiceDecisionRequest request) async {
    final session = _continuousSession;
    final voice = widget.voiceActivation;
    session.releaseStaged();
    voice?.acknowledgeTranscript(voice.transcriptRevision);
    _reentry.clear();
    _rerecordPlan = null;
    _cancelInFlightVoice('取消本次语音输入');
    final epoch = _voiceActionEpoch;
    if (_continuousActive) {
      session.stop();
      await (voice?.stopContinuous() ?? Future<void>.value());
    }
    if (!mounted || epoch != _voiceActionEpoch || _syncAccountScope()) return;
    setState(() => _hint = const Hint('已取消本次语音输入，草稿已保留', HintKind.info));
  }

  /// 撤销：只回退最近一次仍可撤销的语音操作；撤销不了就如实提示。
  Future<void> _applyUndo(VoiceDecisionRequest request) async {
    final session = _continuousSession;
    final voice = widget.voiceActivation;
    session.releaseStaged();
    final undone = session.undo();
    voice?.acknowledgeTranscript(voice.transcriptRevision);
    // 用户已经明确表达了撤销，不再把该句当作「未完成输入」阻塞提交。
    _reentry.clear();
    if (undone) _syncDraftFromSession();
    setState(
      () => _hint = Hint(undone ? '已撤销上一句语音追加' : '没有可撤销的语音追加', HintKind.info),
    );
  }

  /// 重录：先确定唯一替换目标，再让下一句按快照替换。
  ///
  /// 目标不明确时如实说明且不改稿；有明确目标才进入待重录，并保持提交门控。
  Future<void> _applyRerecord(VoiceDecisionRequest request) async {
    final session = _continuousSession;
    final voice = widget.voiceActivation;
    final plan = _editSession.planRerecord();
    session.releaseStaged();
    voice?.acknowledgeTranscript(voice.transcriptRevision);
    if (plan.requiresClarification) {
      _reentry.clear();
      setState(() => _hint = Hint(plan.reason ?? '没有可替换的语音追加', HintKind.warn));
      return;
    }
    _rerecordPlan = plan;
    _beginReentry(
      utteranceId: request.utteranceId,
      baseRevision: plan.baseRevision,
      originalText: plan.replacementTarget,
      reason: VoiceReentryReason.rerecordPending,
      intent: VoiceIntent.rerecord,
    );
    setState(() => _hint = null);
  }

  /// 无法识别/需要澄清/尚未接通的动作：草稿保持原样，恢复采集等完整重说。
  Future<void> _enterReentry(
    VoiceDecisionRequest request,
    VoiceDecisionResponse response,
  ) async {
    final session = _continuousSession;
    final voice = widget.voiceActivation;
    final text = session.staged?.text ?? request.latestText;
    _beginReentry(
      utteranceId: response.utteranceId,
      baseRevision: request.baseRevision,
      originalText: text,
      reason: _reentryReasonFor(response),
      intent: response.topIntent,
    );
    session.releaseStaged();
    voice?.acknowledgeTranscript(voice.transcriptRevision);
    setState(() => _hint = null);
  }

  /// 决策服务失败：保留本句为可重输上下文，并如实告知不是“听不懂”。
  Future<void> _recordDecisionFailure(
    VoiceDecisionRequest request,
    Object error,
  ) async {
    final session = _continuousSession;
    final voice = widget.voiceActivation;
    final text = session.staged?.text ?? request.latestText;
    final category = error is VoiceApiException ? error.category : null;
    _logHandsFree('决策失败', {'category': category?.name ?? 'unknown'});
    if (_respellHelps(category)) {
      // 只有「服务暂时不可用/结果异常」才值得让用户重复说一遍。
      _beginReentry(
        utteranceId: request.utteranceId,
        baseRevision: request.baseRevision,
        originalText: text,
        reason: VoiceReentryReason.serviceFailure,
        failure: category?.name ?? 'unknown',
      );
    } else if (category == VoiceErrorCategory.canceled) {
      // 用户/宿主取消：不是失败，也不要求重说。
      _reentry.clear();
    }
    session.releaseStaged();
    voice?.acknowledgeTranscript(voice.transcriptRevision);
    final message = category == null
        ? '语音理解失败；草稿未变，可重新说一次'
        : _failureMessage(category);
    setState(
      () => _hint = Hint(
        _respellHelps(category) ? '$message；草稿未变，可重新说一次' : '$message；草稿未变',
        HintKind.warn,
      ),
    );
  }

  /// 这次失败「再说一次」有没有意义。
  ///
  /// 未配置/鉴权/限流/请求不合法：重说一遍还是同样的结果，不能诱导用户反复
  /// 重说（那会让免手流程变成死循环）。这类失败只如实说明，草稿保持原样。
  bool _respellHelps(VoiceErrorCategory? category) => switch (category) {
    null => true,
    VoiceErrorCategory.timeout ||
    VoiceErrorCategory.upstream ||
    VoiceErrorCategory.busy ||
    VoiceErrorCategory.invalidOutput ||
    VoiceErrorCategory.unknown => true,
    _ => false,
  };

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

  VoiceReentryReason _reentryReasonFor(VoiceDecisionResponse response) {
    if (response.action == VoiceDecisionAction.clarify) {
      return VoiceReentryReason.clarification;
    }
    if (response.topIntent == VoiceIntent.unknown) {
      return VoiceReentryReason.unknown;
    }
    // 否定/条件/复合句与显式澄清同样是「没听准」，不能当成可执行的追加。
    if (response.requiresClarification ||
        response.negatedOrConditional != VoiceEvidence.no ||
        response.compoundOrAmbiguous != VoiceEvidence.no) {
      return VoiceReentryReason.clarification;
    }
    return VoiceReentryReason.unsupported;
  }

  /// 未完成重输时的产品文案（不暴露 `unknown` 等内部状态）。
  String get _reentryNotice {
    final problem = _reentry.problem;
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
    final data = _editSession.begin(
      sessionId: _voiceSessionId,
      utteranceId: 'e${++_editSeq}',
      instruction: instruction,
    );
    if (data == null) {
      _consumeEditTranscript(scope);
      setState(() => _hint = const Hint('改写要求为空或过长，未发起改写', HintKind.warn));
      return false;
    }
    setState(() => _editBusy = true);
    final signal = CancelSignal();
    _editSignal = signal;
    try {
      final request = VoiceDraftEditRequest(
        sessionId: data.sessionId,
        utteranceId: data.utteranceId,
        baseRevision: data.baseRevision,
        originalText: data.originalText,
        instruction: data.instruction,
      );
      final cancellable = widget.voiceEditCancellable;
      final response = cancellable != null
          ? await cancellable(request, signal)
          : await edit(request);
      if (!_voiceActionCurrent(scope, signal, editing: true)) return false;
      if (response.sessionId != request.sessionId ||
          response.utteranceId != request.utteranceId ||
          response.baseRevision != request.baseRevision) {
        throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
      }
      final outcome = _editSession.apply(response);
      _consumeEditTranscript(scope);
      if (outcome == VoiceEditOutcome.applied) {
        _reentry.accept();
        _syncDraftFromSession();
        setState(() => _hint = const Hint('已改写草稿；可撤销或继续编辑', HintKind.info));
        return true;
      }
      // 版本已变化（用户手改/另一次改写先落地）：旧上下文立即失效，不再阻塞提交。
      _reentry.clear();
      setState(() => _hint = const Hint('改写结果已过期，草稿未变；可重试', HintKind.warn));
      return false;
    } on Object catch (error) {
      if (!_voiceActionCurrent(scope, signal, editing: true)) return false;
      _consumeEditTranscript(scope);
      final category = error is VoiceApiException ? error.category : null;
      final failure = category?.name ?? 'unknown';
      _editSession.fail(failure);
      if (_respellHelps(category)) {
        // 修改要求仍未执行：保留为可重输/可跳过的上下文，避免旧稿被静默发送。
        _beginReentry(
          utteranceId: data.utteranceId,
          baseRevision: data.baseRevision,
          originalText: instruction,
          reason: VoiceReentryReason.serviceFailure,
          failure: failure,
        );
      } else {
        // 重试也没用（未配置/鉴权/取消）：撤掉待重试要求，别把用户卡在旧稿上。
        _editSession.invalidate(_failureMessage(category!));
        if (category == VoiceErrorCategory.canceled) _reentry.clear();
      }
      setState(
        () => _hint = Hint(
          category == null ? '改写失败，草稿已保留，可重试' : _failureMessage(category),
          HintKind.warn,
        ),
      );
      return false;
    } finally {
      if (mounted && identical(_editSignal, signal)) {
        _editSignal = null;
        setState(() => _editBusy = false);
      }
    }
  }

  void _undoEdit() {
    if (!_editSession.undoLastEdit()) {
      setState(() => _hint = const Hint('没有可撤销的改写', HintKind.info));
      return;
    }
    _syncDraftFromSession();
    setState(() => _hint = const Hint('已撤销这次改写', HintKind.info));
  }

  /// 改写结果面板：diff（辅助展示）、撤销与失败重试。
  Widget _buildEditPanel() {
    final changes = _editSession.lastChanges;
    final retry = _editSession.retryInstruction;
    if (changes.isEmpty && retry == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: SpbSpacing.xs),
      child: Column(
        key: const ValueKey('overlay-voice-edit-diff'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (changes.isNotEmpty)
            Text('改写差异：${changes.map((c) => '${c.from} → ${c.to}').join('；')}'),
          if (_editSession.lastWarnings.isNotEmpty)
            Text('提示：${_editSession.lastWarnings.join('；')}'),
          Wrap(
            spacing: SpbSpacing.xs,
            children: [
              if (changes.isNotEmpty)
                TextButton(
                  key: const ValueKey('overlay-voice-edit-undo'),
                  onPressed: _undoEdit,
                  child: const Text('撤销改写'),
                ),
              if (retry != null)
                TextButton(
                  key: const ValueKey('overlay-voice-edit-retry'),
                  onPressed: _editBusy
                      ? null
                      : () => unawaited(_runDraftEdit(instruction: retry)),
                  child: const Text('重试改写'),
                ),
            ],
          ),
        ],
      ),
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
        _continuousSession.stop();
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
    _cancelReplyWatchdog();
    unawaited(_voiceReplyAudioUpdates.close());
    WidgetsBinding.instance.removeObserver(this);
    // 先排队关闭常亮，再走原有清理；异步平台调用不阻塞 dispose。
    _pageActivityEpoch++;
    _requestScreenAwake(false);
    // 页面临走时停掉连续会话：否则麦克风会在页面已不存在时继续采集。
    _cancelInFlightVoice('输入页已关闭');
    if (_continuousActive || _commandMode) {
      _continuousSession.stop();
      _decisionSession.clear();
      _reentry.clear();
      _rerecordPlan = null;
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
      if (_reentry.hasUnresolved) {
        _reentry.clear();
        _rerecordPlan = null;
        _hint = const Hint('已手动修改草稿，未完成的那句语音已作废', HintKind.info);
      }
    }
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
      _controller.text.trim().isNotEmpty || _attachments.isNotEmpty;

  bool get _hasPendingVoice {
    final voice = widget.voiceActivation;
    return _commandMode ||
        _continuousActive ||
        _decisionSession.hasPending ||
        _reentry.hasUnresolved ||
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
      !_loadingInitialFiles &&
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
      !_reentry.hasUnresolved &&
      // 有未解决语音候选时按钮/Enter 都不能绕过领域资格（V2 不自动发送）。
      _decisionSession.sendAllowed;

  /// 是否有附件超限（超限时禁止提交并给出明确提示）。
  bool get _hasOversizedAttachment =>
      _attachments.any((a) => a.tooLarge || a.size < 0);

  /// 附件是否该折叠（只渲染前 [kOverlayMaxVisibleAttachments] 个 + `+N`）。
  ///
  /// 有超限/不可读的附件时**强制展开**：把「为什么发不出去」的那个附件藏在
  /// `+N` 后面，用户只会看到一个没有理由的禁用按钮。
  bool get _attachmentsCollapsed =>
      _attachments.length > kOverlayMaxVisibleAttachments &&
      !_attachmentsExpanded &&
      !_hasOversizedAttachment;

  /// 入口（按钮/Enter）的受控提交：先统一过门控，再认领事务。
  Future<void> _handleSubmit({bool automatic = false}) async {
    if (!_canSubmit) return;
    await _claimAndSubmit(automatic: automatic);
  }

  /// 认领事务并把正文/附件交给提交用例。
  ///
  /// 调用方必须已经验证过资格（按钮/Enter 走 [_canSubmit]，语音走
  /// `VoiceSendAuthorization`）；这里只负责「原子认领 → 冻结版本 → 停采集」，
  /// 因此确认句与提交事务不会在两次 await 之间被另一句语音改掉。
  Future<void> _claimAndSubmit({required bool automatic}) async {
    if (_busy || !_pageActive) return;
    final activityEpoch = _pageActivityEpoch;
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

    final text = _controller.text.trim();
    // 先快照再清空：提交是异步的（网络往返），若等它完成再清空，用户在等待
    // 期间会看到输入框里还留着刚发出去的内容，容易误以为没发出去而再按一次
    // Enter（重复投递）。
    final files = _attachments.map((a) => a.file).toList();

    // 原子认领必须发生在任何异步读文件/上传之前：双击、Enter 与语音抢跑时，
    // 事务表只会返回同一个 request_id，不会出现两个替代键。
    final accountId = widget.submissionAccountId?.call() ?? '';
    final store = widget.submissionStore;
    SubmissionAttempt? attempt;
    if (store != null) {
      attempt = store.claim(
        accountId: accountId,
        sessionId: widget.submissionSessionId?.call() ?? _voiceSessionId,
        revision: _continuousSession.revision,
        input: text,
        attachments: [
          for (final f in files)
            SubmissionAttachment(filename: f.name, path: f.path),
        ],
        requiresAllAttachments: automatic,
        enableGroupTts: widget.handsFree && _ttsEnabled,
      );
    }
    final requestId = attempt?.requestId;
    final retryUnknown = attempt?.isUnknown ?? false;
    final submissionRevision = _continuousSession.revision;
    final submittedText = retryUnknown ? attempt!.input : text;

    final continueAfterReply =
        widget.handsFree &&
        _continuousActive &&
        (_handsFreeContinue ||
            (_continuousSession.phase != ContinuousVoicePhase.paused &&
                !(widget.voiceActivation?.continuousIdle ?? false)));
    if (_continuousActive && !widget.handsFree) {
      // 认领后立刻暂停下一句采集，避免提交事务与下一条语音互相改写草稿。
      unawaited(
        widget.voiceActivation?.pauseContinuous() ?? Future<void>.value(),
      );
    }

    _cancelVoiceReply();
    if (widget.handsFree) {
      _handsFreeContinue = continueAfterReply;
      if (continueAfterReply) _handsFreeRevoked = false;
      _handsFreeStage = _HandsFreeStage.sending;
      _handsFreeLeaseRevision = widget.voiceActivation?.leaseLossRevision ?? 0;
      _continuousSession.fail('发送中，采集已暂停');
      _continuousSession.pause();
    }
    setState(() {
      _busy = true;
      _hint = null;
      _uploadProgress = null;
    });

    try {
      if (widget.handsFree) {
        try {
          await widget.voiceActivation?.suspendForReply();
        } catch (_) {
          // 未确认实际关麦就不能投递并进入回复播放；不输出原生设备错误。
          throw const PlatformError('无法暂停麦克风，草稿已保留；请检查设备后重试发送');
        }
      }
      // 附件直接带**路径**交给上传层（不在这里读字节）。
      //
      // ## 为什么不再预先 readBytes
      //
      // 早期实现把每个文件先读成字节再上传，于是 50 MiB 的附件在内存里存两份
      // （本层的 List<int> + 传输层的 multipart 缓冲），而上传发生在用户等待的
      // 同步路径上；多附件时还要同时持有全部字节。带路径后由 Dio 从磁盘流式
      // 读取，内存占用降到定长缓冲区。
      //
      // 剪贴板粘贴是唯一没有路径的来源（字节本就在内存里），回退到 bytes。
      // 受理未知时上传句柄已冻结，由原事务直接重试；不读取现稿的新附件。
      final attachments = <QuickCaptureAttachment>[];
      for (var i = 0; !retryUnknown && i < files.length; i++) {
        final f = files[i];
        final snapshot = attempt?.attachments[i];
        final path = f.path;
        if (path != null) {
          attachments.add(QuickCaptureAttachment(path: path, filename: f.name));
          continue;
        }
        try {
          final bytes = await f.readBytes();
          snapshot?.attachBytes(bytes);
          attachments.add(
            QuickCaptureAttachment(bytes: bytes, filename: f.name),
          );
        } on Object catch (e) {
          // 单个文件读失败不阻断整批：与 use case 的「部分失败不阻断」一致。
          // 这里不单独提示（use case 会汇总），只记日志。
          SpbLog.warn('读取附件失败', {'name': f.name, 'error': '$e'});
        }
      }

      // 紧邻 enqueue 复核账号、前台、会话与草稿版本；异步上传可能耗时很久。
      bool canEnqueue() {
        if (!mounted) return false;
        final nowAccount = widget.submissionAccountId?.call() ?? '';
        if (accountId.isNotEmpty && nowAccount != accountId) return false;
        if (_continuousSession.revision != submissionRevision) return false;
        return activityEpoch == _pageActivityEpoch && _pageActive;
      }

      final result = await widget.submit(
        input: submittedText,
        attachments: attachments,
        attempt: attempt,
        canEnqueue: canEnqueue,
        onUploadProgress: (done, total) {
          if (!mounted) return;
          setState(() => _uploadProgress = (done, total));
        },
      );

      if (!mounted) return;

      final stillSameVersion =
          attempt == null ||
          (_continuousSession.revision == attempt.revision &&
              (widget.submissionAccountId?.call() ?? '') == accountId);
      if (result.delivered) {
        // 成功：清空输入与附件；连续听写也结束（麦克风不应跟着草稿一起留着）。
        if (_continuousActive && !widget.handsFree) {
          _continuousSession.stop();
          unawaited(
            widget.voiceActivation?.stopContinuous() ?? Future<void>.value(),
          );
        }
        if (attempt != null && store != null && stillSameVersion) {
          store.clearAccepted(
            accountId: accountId,
            requestId: attempt.requestId,
            revision: attempt.revision,
          );
        }
        _logHandsFree('已投递', {
          'attachments': attachments.length,
          'failedUploads': result.failedUploads.length,
        });
        if (stillSameVersion) {
          _controller.clear();
          setState(() {
            _busy = false;
            _uploadProgress = null;
            _attachments.clear();
            // 部分附件失败时**不关窗**：让用户看到哪几个没发成功，
            // 否则消息发出去了但少带文件，用户完全无从察觉。
            _hint = result.hasFailedUploads
                ? Hint(
                    '已发送，但 ${result.failedUploads.length} 个附件失败：'
                    '${result.failedUploads.map((f) => f.filename).join('、')}',
                    HintKind.warn,
                  )
                : null;
          });
        } else {
          // 迟到的成功只属于旧版本：不清空用户正在编辑的新草稿。
          setState(() {
            _busy = false;
            _uploadProgress = null;
            _hint = const Hint('消息已受理，但草稿已变化，未清空当前内容', HintKind.info);
          });
          return;
        }
        if (activityEpoch != _pageActivityEpoch || !_pageActive) return;
        if (widget.handsFree &&
            requestId != null &&
            widget.createVoiceReply != null) {
          _handsFreeCue(_HandsFreeCue.sent);
          // 正文等待不依赖播报偏好；只观察同一已受理请求，不再次 enqueue。
          _startVoiceReply(input: submittedText, requestId: requestId);
          return;
        }
        if (widget.handsFree) {
          _pauseReplyLoop('消息已受理');
          return;
        }
        if (!result.hasFailedUploads &&
            !(widget.voiceActivation?.busy ?? false) &&
            widget.voiceActivation?.transcript == null) {
          // 提交成功立刻关窗：给一次触觉确认。移动端「点发送 → 页面消失」之间
          // 否则没有任何「已经发出去了」的反馈；桌面端关窗本身就是反馈，且
          // `HapticFeedback` 在桌面是空操作。
          unawaited(HapticFeedback.selectionClick());
          widget.onClose?.call();
        }
      } else {
        // 未投递/未知都**保留输入与附件**（用户多半想重试同一句话，清空会让他重打）。
        _logHandsFree('投递失败', {
          'status': result.status.name,
          'error': result.error?.runtimeType.toString() ?? 'none',
        });
        setState(() {
          _busy = false;
          _uploadProgress = null;
          if (widget.handsFree) {
            _invalidateHandsFree();
            _continuousSession.stop();
          }
          _hint = result.status == SubmissionAcceptance.acceptanceUnknown
              ? const Hint('受理结果未知，草稿已保留；重试会复用同一请求键', HintKind.warn)
              : Hint(result.error?.message ?? '提交失败', HintKind.error);
        });
      }
    } on SpbError catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _uploadProgress = null;
        if (widget.handsFree) {
          _invalidateHandsFree();
          _continuousSession.stop();
        }
        _hint = Hint('提交失败：${e.message}', HintKind.error);
      });
    }
  }

  void _startVoiceReply({required String input, required String requestId}) {
    _handsFreeNotice = null;
    _handsFreeStage = _HandsFreeStage.waiting;
    final round = _handsFreeRound;
    final factory = widget.createVoiceReply;
    if (factory == null || !_pageActive) return;
    final activityEpoch = _pageActivityEpoch;
    final account = widget.submissionAccountId?.call() ?? '';
    bool current(QuickCaptureVoiceReply reply) =>
        mounted &&
        activityEpoch == _pageActivityEpoch &&
        _pageActive &&
        account == (widget.submissionAccountId?.call() ?? '') &&
        identical(_voiceReply, reply);
    final previous = _voiceReply;
    previous?.dispose();
    final reply = factory();

    void armWatchdog() {
      _cancelReplyWatchdog();
      _replyWatchdog = Timer(_replyWaitTimeout, () {
        // 续听后仍需结束挂起的音频等待；只有原收音轮次可以操作麦克风。
        // 首段已开播时不打断播放；TTS 任务自带总超时，结果终会回来。
        if (current(reply) && _voiceReplyLoading && _voiceReplyAudio.isEmpty) {
          _timeoutVoiceReplyWaiting(round, account, activityEpoch);
        }
      });
    }

    setState(() {
      _voiceReply = reply;
      _voiceReplyAccountId = account;
      _voiceReplyText = '';
      _voiceReplyTextComplete = false;
      _voiceReplyPlaybackAudio = const [];
      _voiceReplyTtsStatus = null;
      _voiceReplyAutoPlay = _ttsEnabled;
      _voiceReplyManualPlay = false;
      _voiceReplyPlaybackEpoch++;
      _voiceReplyRequestId = requestId;
      _voiceReplyInput = input;
      // 新一轮还没绑定轮次：上一轮的身份不能跟着新问题一起显示。
      _replyAgentId = '';
      _replyGroupTitle = '';
      _selectedReply = null;
      _voiceReplyAudio = const [];
      _voiceReplyLoading = true;
      _voiceReplyHint = '已发送，等待回复正文…';
    });
    void updateText(String text, {required bool complete}) {
      if (!current(reply)) return;
      armWatchdog();
      final first = _voiceReplyText.isEmpty;
      setState(() {
        _voiceReplyText = text;
        _voiceReplyTextComplete = complete;
      });
      if (text.trim().isEmpty) return;
      _recordReply(
        accountId: account,
        requestId: requestId,
        input: input,
        text: text,
        audio: _voiceReplyAudio,
      );
      if (first) {
        _handsFreeCue(_HandsFreeCue.replyArrived);
        _revealReplyText();
      }
      if (complete) _settleSilentReplyIfReady();
    }

    void appendAudio(List<AgentFileItem> prefix, {bool narration = false}) {
      if (!current(reply) || prefix.isEmpty) return;
      // 正文语音已开始后，不再插入迟到的思考填充语。
      if (narration && _voiceReplyAudio.isNotEmpty) return;
      armWatchdog();
      final known = _voiceReplyPlaybackAudio.map((file) => file.id).toSet();
      final fresh = prefix.where((file) => known.add(file.id)).toList();
      setState(() {
        if (!narration) _voiceReplyAudio = prefix;
        _voiceReplyPlaybackAudio = [..._voiceReplyPlaybackAudio, ...fresh];
      });
      _voiceReplyAudioUpdates.add(_voiceReplyPlaybackAudio);
    }

    _logHandsFree('等待回复', {'audio': _voiceReplyAudio.length});
    unawaited(() async {
      armWatchdog();
      try {
        final result = await reply.run(
          input: input,
          clientRequestId: requestId,
          onReplyDelta: (text) => updateText(text, complete: false),
          onReplyText: (text) => updateText(text, complete: true),
          onNarration: (prefix) => appendAudio(prefix, narration: true),
          onAudio: appendAudio,
          onProgress: (status) {
            if (!current(reply)) return;
            armWatchdog();
            setState(() => _voiceReplyHint = status);
          },
        );
        if (!current(reply)) return;
        _cancelReplyWatchdog();
        final firstText = _voiceReplyText.isEmpty;
        // 超时/部分结果可能不带音频；已开播的前缀不能被清空。
        final keepPrefix = result.audio.length < _voiceReplyAudio.length;
        if (!keepPrefix && result.audio.isNotEmpty) appendAudio(result.audio);
        setState(() {
          _voiceReplyLoading = false;
          _voiceReplyTextComplete = true;
          _voiceReplyText = result.text;
          if (!keepPrefix) _voiceReplyAudio = result.audio;
          _voiceReplyTtsStatus = result.ttsStatus;
          _voiceReplyHint = _ttsResultHint(result.ttsStatus);
          // 身份只从服务端判定的轮次取：agent 名再经宿主名称表解析。
          if (result.agentId.isNotEmpty) _replyAgentId = result.agentId;
          if (result.groupTitle.isNotEmpty) {
            _replyGroupTitle = result.groupTitle;
          }
        });
        _voiceReplyAudioUpdates.add(_voiceReplyPlaybackAudio);
        _logHandsFree('回复完成', {
          'tts': result.ttsStatus.name,
          'audio': result.audio.length,
          'chars': result.text.length,
        });
        if (_voiceReplyText.trim().isNotEmpty) {
          _recordReply(
            accountId: account,
            requestId: requestId,
            input: input,
            text: _voiceReplyText,
            audio: _voiceReplyAudio,
            ttsStatus: result.ttsStatus,
          );
        }
        if (firstText && _voiceReplyText.trim().isNotEmpty) {
          _handsFreeCue(_HandsFreeCue.replyArrived);
          _revealReplyText();
        }
        if (!_voiceReplyAutoPlay ||
            _voiceReplyPlaybackAudio.isEmpty ||
            widget.loadVoiceReplyMedia == null ||
            widget.createVoiceReplyPlayer == null) {
          unawaited(_settleReplyRound(round, account, activityEpoch));
        }
      } on Object catch (error) {
        if (!current(reply)) return;
        _cancelReplyWatchdog();
        _logHandsFree('回复失败', {'error': error.runtimeType.toString()});
        setState(() {
          _voiceReplyLoading = false;
          _voiceReplyHint = _voiceReplyText.isEmpty
              ? '等待回复失败，可在主窗口查看；消息不会重新发送'
              : '语音回复暂不可用，已保留回复正文';
        });
        unawaited(_settleReplyRound(round, account, activityEpoch));
      }
    }());
  }

  String _ttsResultHint(QuickCaptureTtsStatus status) => switch (status) {
    QuickCaptureTtsStatus.completed =>
      _voiceReplyAudio.isEmpty
          ? '本轮没有生成语音，回复正文已保留'
          : _voiceReplyAutoPlay
          ? '语音回复已就绪，正在自动播报'
          : '语音回复已保留，本次不会自动播报',
    // 超时但前缀已开播时，不能说成「等待语音超时」与播放矛盾。
    QuickCaptureTtsStatus.timedOut when _voiceReplyAudio.isNotEmpty =>
      '已取得部分语音，后续分段可能缺失；回复正文已保留',
    QuickCaptureTtsStatus.partial => '仅部分语音可用，可能缺少分段；回复正文已保留',
    QuickCaptureTtsStatus.disabled => '该群未开启语音回复，可在此阅读正文',
    QuickCaptureTtsStatus.failed => '语音合成失败，可在此阅读正文',
    QuickCaptureTtsStatus.timedOut => '等待语音超时，可在此阅读正文',
    QuickCaptureTtsStatus.cancelled => '已停止本地等待，消息仍在服务端处理',
    QuickCaptureTtsStatus.unavailable => '没有可播放的语音回复，可在此阅读正文',
  };

  void _stopVoiceReplyWaiting({bool resume = true}) {
    _cancelReplyWatchdog();
    setState(() {
      _voiceReply?.dispose();
      _voiceReply = null; // 身份检查使已排队的进度/正文/音频回调永久失效。
      _voiceReplyLoading = false;
      _voiceReplyAutoPlay = false;
      _voiceReplyManualPlay = false;
      _voiceReplyHint = '已停止本地等待，消息仍在服务端处理；已取得的回复已保留';
    });
    if (resume && _handsFreeStage == _HandsFreeStage.waiting) {
      unawaited(
        _settleReplyRound(
          _handsFreeRound,
          widget.submissionAccountId?.call() ?? '',
          _pageActivityEpoch,
        ),
      );
    }
  }

  void _replayVoiceReply() async {
    if (!widget.handsFree ||
        !_pageActive ||
        _busy ||
        _fillBusy ||
        _selectingReply ||
        _voiceReplyLoading) {
      return;
    }
    final account = widget.submissionAccountId?.call() ?? '';
    if (account != (_selectedReply?.accountId ?? _voiceReplyAccountId) ||
        _displayedReplyAudio.isEmpty) {
      setState(() => _voiceReplyHint = '当前没有可重播的回复语音，不会重新生成或发送');
      return;
    }
    if (widget.loadVoiceReplyMedia == null ||
        widget.createVoiceReplyPlayer == null) {
      setState(() => _voiceReplyHint = '回复语音暂不可播放，正文仍可阅读');
      return;
    }
    final alreadyPlaying = _voiceReplyAutoPlay || _voiceReplyManualPlay;
    final replaceNarration =
        _selectedReply == null &&
        _voiceReplyPlaybackAudio.any(
          (file) => file.ttsKind == TtsStreamKind.narration,
        );
    final round = ++_handsFreeRound;
    final activity = _pageActivityEpoch;
    _handsFreeLeaseRevision = widget.voiceActivation?.leaseLossRevision ?? 0;
    if (_continuousActive &&
        _continuousSession.phase != ContinuousVoicePhase.paused) {
      _handsFreeContinue = !_handsFreeRevoked;
    }
    _continuousSession.pause();
    _handsFreeNotice = null;
    _handsFreeStage = _HandsFreeStage.playing;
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
      if (replaceNarration) {
        _voiceReplyPlaybackAudio = _voiceReplyAudio;
        _voiceReplyPlaybackEpoch++;
      }
      _voiceReplyManualPlay = true;
      _voiceReplyHint = '从第一段重播最近回复；不会重新发送或合成';
    });
    // 首次挂载本来就从第 1 段打开；已有队列则显式回首段并 seek(0)。
    if (alreadyPlaying && !replaceNarration) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_replyRoundCurrent(round, account, activity)) {
          _voiceReplyPlayerControl.replay();
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  void _setTtsEnabled(bool enabled) {
    setState(() => _ttsEnabled = enabled);
    // 再开启偏好只对下一次回复生效，不追认本次自动出声资格。
    widget.onHandsFreeTtsChanged?.call(enabled);
    if (!enabled) _revokeAutoplayThisRound();
  }

  /// 撤掉**这一轮**的自动出声，不改保存的偏好。
  ///
  /// 免手页的开关是持久偏好（设置页同一个开关），而「现在这个环境不能出声」
  /// 多半是临时的（在会议室、旁边有人睡）。只让用户改开关，等于用一次性需求
  /// 改写长期配置，下次还得再改回来（§6.125 §11.18）。
  void _revokeAutoplayThisRound() {
    if (!_voiceReplyAutoPlay) return;
    _logHandsFree('本轮不播报');
    setState(() {
      _voiceReplyAutoPlay = false;
      // 不能说成「正在自动播报」：`_ttsResultHint` 描述的是偏好开启时的行为。
      _voiceReplyHint = _voiceReplyAudio.isEmpty
          ? '本次不自动播报；正文会显示在这里'
          : '本次不自动播报；回复已保留';
    });
    if (_handsFreeStage == _HandsFreeStage.waiting) {
      _settleSilentReplyIfReady();
      return;
    }
    // 已经开播的要立刻停：用户的意思是「现在别出声」。
    unawaited(
      _voiceReplyPlayerControl.stop().catchError((Object _) {
        if (!mounted) return;
        setState(() => _voiceReplyHint = '无法停止播放');
      }),
    );
    if (!_voiceReplyLoading &&
        _handsFreeStage == _HandsFreeStage.playing &&
        !_voiceReplyManualPlay) {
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
  bool get _canReplayReply =>
      widget.handsFree &&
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
    if (widget.handsFree &&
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

  Future<void> _addFiles(List<DroppedFile> files) async {
    if (_busy || _fillBusy) return;
    if (_fillMode) {
      setState(() => _hint = const Hint('生成并填入目前只支持文字', HintKind.warn));
      return;
    }
    final added = <_PendingAttachment>[];
    for (final f in files) {
      var size = -1;
      try {
        size = await f.length();
      } on Object catch (e) {
        // 读不到大小（文件已删除/无权限）：仍加入列表并标记 -1，
        // 让用户在列表里看到它并自行移除，而不是静默丢弃。
        SpbLog.warn('读取附件大小失败', {'name': f.name, 'error': '$e'});
      }
      added.add(_PendingAttachment(file: f, size: size));
    }
    if (!mounted) return;
    setState(() {
      _attachments.addAll(added);
      _hint = null;
    });
    // 加入附件后保持焦点：用户下一步多半是打字。
    _focusNode.requestFocus();
  }

  Future<void> _pickFiles() async {
    // 走 `spb_platform` 的文件选择器（与拖拽互补：有些用户不习惯拖）。
    //
    // 两端都用它：`file_selector` 在 Android/iOS 上同样已实现，手机上「拍照/
    // 选图再问」比桌面更常见。只有**拖拽**是移动端没有的（注入 Noop 能力）。
    // `pickFilesForOverlay` 在平台不支持或用户取消时静默返回空。
    final files = await pickFilesForOverlay();
    if (files.isEmpty) return;
    await _addFiles(files);
  }

  Future<void> _pasteFromClipboard() async {
    if (_fillMode || _fillBusy) return;
    final files = await readClipboardFiles();
    if (files.isEmpty) return;
    await _addFiles(files);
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
      setState(() => _hint = const Hint('正在发送，请稍候…', HintKind.info));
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
  void _logHandsFree(String event, [Map<String, Object?> fields = const {}]) {
    if (!widget.handsFree) return;
    SpbLog.info('免手 $event', fields);
  }

  void _cancelReplyWatchdog() {
    _replyWatchdog?.cancel();
    _replyWatchdog = null;
  }

  /// 等不到回复正文：停掉本地等待，保留已取得的正文，并恢复采集。
  void _timeoutVoiceReplyWaiting(int round, String account, int activity) {
    _cancelReplyWatchdog();
    final hadText = _voiceReplyText.trim().isNotEmpty;
    setState(() {
      _voiceReply?.dispose();
      _voiceReply = null;
      _voiceReplyLoading = false;
      _voiceReplyAutoPlay = false;
      _voiceReplyManualPlay = false;
      _voiceReplyHint = hadText ? '等不到回复语音；回复正文已保留' : '等待回复超时；消息已发送，可在主窗口查看';
    });
    _logHandsFree('回复等待超时', {'hadText': hadText});
    unawaited(_settleReplyRound(round, account, activity));
  }

  /// 存档一轮回复（有界、按请求去重）。
  void _recordReply({
    required String accountId,
    required String requestId,
    required String input,
    required String text,
    required List<AgentFileItem> audio,
    QuickCaptureTtsStatus? ttsStatus,
  }) {
    final record = _HandsFreeReplyRecord(
      accountId: accountId,
      requestId: requestId,
      input: input,
      text: text,
      audio: audio,
      ttsStatus: ttsStatus,
      groupTitle: _replyGroupTitle,
      agentId: _replyAgentId,
    );
    _replyHistory.removeWhere((r) => r.requestId == requestId);
    _replyHistory.add(record);
    if (_selectedReply?.requestId == requestId &&
        _selectedReply?.accountId == accountId) {
      _selectedReply = record;
    }
    if (_replyHistory.length > _replyHistoryLimit) {
      _replyHistory.removeRange(0, _replyHistory.length - _replyHistoryLimit);
    }
  }

  /// 回看不改在途回复的身份、加载态和看门狗；旧播放先收尾再切换正文。
  Future<void> _selectReplyFromHistory(_HandsFreeReplyRecord record) async {
    final account = widget.submissionAccountId?.call() ?? '';
    if (!_pageActive ||
        _busy ||
        _fillBusy ||
        _selectingReply ||
        record.accountId != account) {
      return;
    }
    final activity = _pageActivityEpoch;
    final playbackEpoch = ++_voiceReplyPlaybackEpoch;
    final round = _handsFreeRound;
    setState(() {
      _selectingReply = true;
      _voiceReplyAutoPlay = false;
      _voiceReplyManualPlay = false;
    });
    try {
      if (_handsFreeManaged && !_voiceReplyLoading) {
        await _settleReplyRound(round, account, activity);
      } else {
        await _voiceReplyPlayerControl.stop();
      }
      if (!mounted ||
          !_pageActive ||
          activity != _pageActivityEpoch ||
          playbackEpoch != _voiceReplyPlaybackEpoch ||
          account != (widget.submissionAccountId?.call() ?? '')) {
        return;
      }
      setState(() {
        _selectedReply = record;
        if (!_voiceReplyLoading) {
          _voiceReplyHint = record.audio.isEmpty
              ? '已切到更早的一次回复；这条没有语音'
              : '已切到更早的一次回复；重播会播这条';
        }
        _historyExpanded = false;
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

  /// 无障碍播报：只在平台支持时发声（Android 的 announcement 已被官方标记
  /// 为干扰性行为，靠 `liveRegion` 承担；iOS/web 用这条通道）。
  ///
  /// 这是**读屏用户**的通道，不是「自己会说话」：真正不带读屏的语音播报需要
  /// 合成能力（服务端 TTS 或系统 TTS 插件），属新契约，见 §6.125 §11.19。
  void _announceStatus(String message) {
    final view = View.maybeOf(context);
    if (view == null || !MediaQuery.supportsAnnounceOf(context)) return;
    final direction = Directionality.maybeOf(context) ?? TextDirection.ltr;
    unawaited(SemanticsService.sendAnnouncement(view, message, direction));
  }

  /// 取消转写与失败后重说都要释放本句。只取消采集会让领域会话还在等旧结果。
  void _discardTranscription(VoiceUtteranceToken? pending) {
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
    if (pending != null) _continuousSession.discardUtterance(pending);
    final keepListening = voice.continuousMode;
    _logHandsFree('丢掉录音重说');
    voice.cancelRecording();
    setState(
      () => _hint = Hint(
        keepListening ? '已丢掉这段录音，请再说一次；草稿没有变化' : '已丢掉这段录音；采集已结束',
        HintKind.info,
      ),
    );
  }

  /// 回复还在播放时关窗，先确认：关闭会直接切断正在听的语音。
  ///
  /// 只在真正处于播放阶段时问一次；播完、跳过播放或已经暂停都不打扰用户。
  bool get _isReplyPlaying =>
      widget.handsFree &&
      _handsFreeManaged &&
      _handsFreeStage == _HandsFreeStage.playing &&
      (_voiceReplyAutoPlay || _voiceReplyManualPlay);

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
  Future<bool> _confirmDiscard() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const ValueKey('overlay-discard-dialog'),
        title: const Text('丢弃这次的输入？'),
        content: Text(
          _hasPendingVoice ? '已输入的文字、已添加的附件和本次语音都不会保留。' : '已输入的文字和已添加的附件都不会保留。',
        ),
        actions: [
          TextButton(
            key: const ValueKey('overlay-discard-cancel'),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('继续编辑'),
          ),
          FilledButton(
            key: const ValueKey('overlay-discard-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('丢弃'),
          ),
        ],
      ),
    );
    // 点遮罩/返回键关掉对话框 = 不丢弃（默认安全）。
    return confirmed ?? false;
  }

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
  Theme _withTouchTargets(Widget child) =>
      Theme(data: _touchTargetTheme(Theme.of(context)), child: child);

  /// 卡片（背景 + 边框 + 内边距 + 内容）。
  ///
  /// [fitContent] 决定卡片是否随内容长高：
  /// - true（悬浮窗）：`mainAxisSize.min`，高度 = 内容高度；
  /// - false（全屏页面）：铺满视口，按钮行用 `Expanded` 贴底。
  Widget _buildCard(ColorScheme scheme, {required bool fitContent}) {
    if (widget.handsFree) {
      return _buildHandsFreeCard(scheme, fitContent: fitContent);
    }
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
  String? _submitBlockedReason({bool continuousStatusVisible = false}) {
    // 与按钮的 `onPressed` 条件对齐：按钮在 `_canSubmit && !_hasOversizedAttachment`
    // 时可用。只判 `_canSubmit` 会把「附件超限」当成可发送，下面那条原因
    // 就永远不可达（附件超限本身不在 `_canSubmit` 里）。
    if (_canSubmit && !_hasOversizedAttachment) return null;
    if (_busy || _fillBusy || !_pageActive) return null;
    if (_loadingInitialFiles) return '正在导入附件…';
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
      if (_reentry.hasUnresolved) return _reentryNotice;
      if (!_decisionSession.sendAllowed) {
        return '有 ${_decisionSession.pendingCount} 条语音候选待处理';
      }
    }
    if (_editBusy) return '正在修改草稿…';
    if (_editSession.retryInstruction != null) return '改写失败，先重试或撤销改写';
    if (_editSession.hasPending) return '有未应用的改写，先撤销或重试';
    if (_hasOversizedAttachment) return '附件超出大小限制，先移除再发送';
    // 空草稿的禁用原因不需要文案：页面本来就是空的。
    if (!_hasDraft) return null;
    return '当前不可发送，请稍候';
  }

  /// 跳过没听清的那一句：只清掉这道门控，草稿不变，继续听下一句。
  void _skipUnresolvedUtterance() {
    if (!_reentry.hasUnresolved) return;
    _logHandsFree('跳过没听清的一句');
    _reentry.skip();
    setState(() => _hint = const Hint('已跳过没听清的那句，草稿未变；可以重新说一次', HintKind.info));
  }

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
  void _beginReentry({
    required String utteranceId,
    required int baseRevision,
    required String originalText,
    required VoiceReentryReason reason,
    VoiceIntent? intent,
    String? failure,
  }) {
    _reentry.begin(
      utteranceId: utteranceId,
      baseRevision: baseRevision,
      originalText: originalText,
      reason: reason,
      intent: intent,
      failure: failure,
    );
    _logHandsFree('进入重输', {'reason': reason.name});
    _handsFreeCue(_HandsFreeCue.needsRepeat);
  }

  /// 免手页的非视觉提示：不同事件给不同的触觉强度与系统提示音。
  ///
  /// 只区分「提交成功 / 需要重说 / 回复到达」三件事，不朗读内容；真正的状态
  /// 播报需要合成能力，仍是未实现能力（§6.125 §11.16）。桌面和不支持触觉的
  /// 平台自动退化为空操作，不能拿它替代状态文字。
  void _handsFreeCue(_HandsFreeCue cue) {
    if (!widget.handsFree || !_pageActive) return;
    switch (cue) {
      case _HandsFreeCue.sent:
        unawaited(HapticFeedback.mediumImpact());
        unawaited(_playCueSound(urgent: false));
        _announceStatus('已发送，正在等待回复');
      case _HandsFreeCue.replyArrived:
        unawaited(HapticFeedback.mediumImpact());
        unawaited(_playCueSound(urgent: true));
        _announceStatus('回复已到达');
      case _HandsFreeCue.needsRepeat:
        unawaited(HapticFeedback.heavyImpact());
        unawaited(_playCueSound(urgent: true));
        _announceStatus('没听清，请再说一次');
    }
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

  /// 把草稿带回可见区：语音追加后用户必须看得到自己刚说的话。
  ///
  /// 回复到达时 [_revealReplyText] 把滚动区带到回复正文，而回复在草稿之上
  /// （§6.125 §2 的「优先展示回复正文」）。长回复之下，用户继续口述时草稿
  /// 整段落在折叠线以下——说了半天屏幕没变化，看起来像麦克风没在工作。
  ///
  /// 只在草稿**不完整可见**时滚动：已经看得见还滚一次，会变成每说一句页面
  /// 自己抖一下。
  void _revealDraft() {
    if (!widget.handsFree) return;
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

  /// 回复正文首次到手：把滚动区带到正文。
  ///
  /// 回复区在滚动区底部，长草稿时正文在折叠线下面；免手用户不会自己发现
  /// 内容已经到达（§6.125 §11.14）。
  void _revealReplyText() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final anchor = _replyAnchorKey.currentContext;
      if (!mounted || anchor == null) return;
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

/// 每秒只更新等待行，避免反复构建回复正文或让读屏逐秒播报。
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
