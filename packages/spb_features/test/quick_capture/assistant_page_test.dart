import 'dart:async';
import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:dio/dio.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

/// 免手页作为**助手页**的形态用例（§6.125 §11.21）。
///
/// 守五件事：
/// 1. 身份（agent 名 + 对话标题）只来自服务端判定的轮次，提交前不猜落点；
/// 2. 监听状态用麦克风族图标（idle / 听 / 暂停 三个形状可辨）；
/// 3. 回复正文按 Markdown 渲染（不再是一坨字面 `**`）；
/// 4. 一问一答构成对话流（用户那句在右、助手在左）；
// 5. 播报状态用扬声器图标表达（不可用 / 静音 / 可播 三态，且禁用侧不可点）。

class _Source implements PcmAudioSource {
  StreamController<Uint8List>? stream;
  @override
  Future<Stream<Uint8List>> start() async {
    final controller = StreamController<Uint8List>(
      sync: true,
      onCancel: () async {},
    );
    stream = controller;
    return controller.stream;
  }

  @override
  Future<void> stop() async {
    final previous = stream;
    stream = null;
    unawaited(previous?.close());
  }

  @override
  Future<void> dispose() => stop();
}

class _Player extends MediaPlayback {
  final opened = <String>[];
  @override
  bool playing = false;
  @override
  bool completed = false;
  @override
  bool get buffering => false;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => const Duration(seconds: 5);
  @override
  double get rate => 1;
  @override
  String? get error => null;
  @override
  Future<void> open(String path) async {
    opened.add(path);
    playing = true;
  }

  @override
  Future<void> play() async => playing = true;
  @override
  Future<void> pause() async => playing = false;
  @override
  Future<void> stop() async => playing = false;
  @override
  Future<void> seek(Duration value) async {}
  @override
  Future<void> setRate(double value) async {}
  @override
  Widget buildVideo() => const SizedBox.shrink();
  @override
  Future<void> close() async => playing = false;
}

class _Drop implements DragDropCapability {
  _Drop({this.supported = false});
  final bool supported;
  void Function(List<DroppedFile> files)? captured;
  void Function(bool hovering)? capturedHover;

  @override
  bool get isSupported => supported;

  @override
  Widget buildDropZone({
    required Widget child,
    required void Function(List<DroppedFile>) onFiles,
    void Function(bool)? onHoverChanged,
  }) {
    captured = onFiles;
    capturedHover = onHoverChanged;
    return child;
  }
}

class _Submit {
  String? input;
  final calls = <({String input, List<String> names})>[];

  Future<QuickCaptureEnqueueResult> call({
    required String input,
    required List<QuickCaptureAttachment> attachments,
    void Function(int done, int total)? onUploadProgress,
    SubmissionAttempt? attempt,
    bool Function()? canEnqueue,
  }) async {
    this.input = input;
    calls.add((
      input: input,
      names: attachments.map((a) => a.filename).toList(),
    ));
    return const QuickCaptureEnqueueResult(delivered: true);
  }
}

class _Reply extends QuickCaptureVoiceReply {
  _Reply(this.result, {this.narration = const [], this.hold})
    : super(
        api: ChatApi(Dio()),
        userId: 'u',
        frames: const Stream.empty(),
        ensureConnected: () async {},
      );
  final QuickCaptureVoiceReplyResult result;

  /// 模拟「思考旁白先到、正式回复语音还没到」：只能走 onNarration。
  final List<AgentFileItem> narration;

  /// 挂住本轮，让页面停在「正在播旁白」的状态里可断言。
  final Completer<QuickCaptureVoiceReplyResult>? hold;

  @override
  Future<QuickCaptureVoiceReplyResult> run({
    required String input,
    required String clientRequestId,
    void Function(String)? onProgress,
    void Function(List<ReplyStep>)? onSteps,
    void Function(String)? onReplyText,
    void Function(String)? onReplyDelta,
    void Function(List<AgentFileItem> prefix)? onNarration,
    void Function(List<AgentFileItem> prefix)? onAudio,
  }) async {
    if (narration.isNotEmpty) {
      onNarration?.call(narration);
      onProgress?.call('正在等待语音回复…');
    }
    if (hold != null) return hold!.future;
    return result;
  }
}

AgentFileItem _narrationAudio(String id) => AgentFileItem(
  id: id,
  createdAt: DateTime.utc(2026),
  relativePath: 'reports/tts/narration_$id.wav',
  fileName: 'narration_$id.wav',
  displayName: '思考播报',
  action: 'created',
  ufsFileId: id,
  mimeType: 'audio/wav',
  ttsKind: TtsStreamKind.narration,
);

AgentFileItem _audio(String id) => AgentFileItem(
  id: id,
  createdAt: DateTime.utc(2026),
  relativePath: 'reports/tts/$id.wav',
  fileName: '$id.wav',
  displayName: '回复语音',
  action: 'created',
  ufsFileId: id,
  mimeType: 'audio/wav',
);

IconData? _statusIcon(WidgetTester tester) => tester
    .widget<Icon>(find.byKey(const ValueKey('hands-free-status-icon')))
    .icon;

/// 扬声器图标当前显示的字形（`IconButton.icon` 外面还包一层 `Icon`）。
IconData? _ttsGlyph(WidgetTester tester) =>
    (tester
                .widget<IconButton>(
                  find.byKey(const ValueKey('hands-free-replay-reply')),
                )
                .icon
            as Icon)
        .icon;

int _reqSeq = 0;

void main() {
  late _Source source;
  late VoiceActivationController voice;
  late _Submit submit;

  void createVoice() {
    source = _Source();
    submit = _Submit();
    voice = VoiceActivationController(
      source: source,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
    );
    addTearDown(voice.dispose);
  }

  Widget build({
    required QuickCaptureVoiceReplyResult result,
    String initialText = '明天下午三点开会',
    bool autoStartVoice = false,
    bool ttsEnabled = false,
    String? Function(String agentId)? agentNameOf,
    LoadAgentMedia? loadMedia,
    MediaPlaybackFactory? createPlayer,
    List<AgentFileItem> narration = const [],
    Completer<QuickCaptureVoiceReplyResult>? hold,
    HandsFreeTurnsLoader? loadTurns,
    HandsFreeAgentLoader? loadAgent,
    DragDropCapability? dragDrop,
    List<DroppedFile> initialFiles = const [],
    TargetPlatform? platform,
  }) => MaterialApp(
    theme: platform == null ? null : ThemeData(platform: platform),
    home: MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: AssistantPage(
        submit: submit.call,
        dragDrop: dragDrop ?? _Drop(),
        voiceActivation: voice,
        autoStartVoice: autoStartVoice,
        initialText: initialText,
        initialFiles: initialFiles,
        submissionAccountId: () => 'u',
        submissionStore: SubmissionAttemptStore(
          // 每轮一个新幂等键：同一键会被事务表当成「已受理」，第二轮不会
          // 再产生回复轮次，历史回看也就无从展开。
          requestIdFactory: () => 'req-assistant-${_reqSeq++}',
        ),
        handsFreeTtsEnabled: ttsEnabled,
        createVoiceReply: () =>
            _Reply(result, narration: narration, hold: hold),
        loadTurns: loadTurns,
        agentNameOf: agentNameOf,
        loadAgent: loadAgent,
        loadVoiceReplyMedia: loadMedia,
        createVoiceReplyPlayer: createPlayer,
      ),
    ),
  );

  // 语音采集与投递都跨多帧；`pumpAndSettle` 会被无限动画（进度条）卡住。
  Future<void> pumpFrames(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 12));
    }
  }

  Future<void> send(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
  }

  const knownResult = QuickCaptureVoiceReplyResult(
    text: '好的，已记入**季度复盘**。\n- 时间：15:00\n- 地点：会议室',
    audio: [],
    ttsStatus: QuickCaptureTtsStatus.disabled,
    groupId: 'g1',
    groupTitle: '季度复盘',
    agentId: 'a1',
  );

  testWidgets('提交前不展示猜测的落点：身份是中性「助手」', (tester) async {
    createVoice();
    await tester.pumpWidget(build(result: knownResult));
    await pumpFrames(tester);

    expect(find.text('助手'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('hands-free-group-title')),
      findsNothing,
      reason: '无归属入口在提交前没有 group，不能拿上次落点冒充当前对话',
    );
  });

  testWidgets('回复轮次绑定后顶栏显示 agent 名与对话标题', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        result: knownResult,
        agentNameOf: (id) => id == 'a1' ? '小 P' : null,
      ),
    );
    await pumpFrames(tester);
    await send(tester);

    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('hands-free-agent-name')))
          .data,
      '小 P',
      reason: '顶栏标题用 agent 名；对话流里助手行也显示同一身份',
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('hands-free-group-title')))
          .data,
      '季度复盘',
    );
    // 对话流里助手那一行也带同一个身份（一问一答能看出是谁答的）。
    expect(
      find.byKey(const ValueKey('hands-free-utterance')),
      findsOneWidget,
      reason: '用户那句要在流里可见',
    );
  });

  testWidgets('名称表缺失时显示对话标题，不显示裸 agent id', (tester) async {
    createVoice();
    await tester.pumpWidget(build(result: knownResult));
    await pumpFrames(tester);
    await send(tester);

    expect(find.text('a1'), findsNothing);
    expect(find.text('季度复盘'), findsWidgets);
  });

  testWidgets('发送与回复到达分别触发头像短反应', (tester) async {
    createVoice();
    final hold = Completer<QuickCaptureVoiceReplyResult>();
    await tester.pumpWidget(build(result: knownResult, hold: hold));
    await pumpFrames(tester);
    await send(tester);
    expect(
      tester
          .widget<AssistantAvatar>(
            find.byKey(const ValueKey('hands-free-agent-avatar')),
          )
          .reaction
          ?.type,
      AssistantAvatarReactionType.send,
      reason: '发送成功先给一次发送反应',
    );
    hold.complete(knownResult);
    await pumpFrames(tester);
    expect(
      tester
          .widget<AssistantAvatar>(
            find.byKey(const ValueKey('hands-free-agent-avatar')),
          )
          .reaction
          ?.type,
      AssistantAvatarReactionType.replyArrived,
      reason: '首段回复到达后换成到达反应',
    );
  });

  testWidgets('点击助手信息展示当前助手只读配置，不渲染凭据或提示词', (tester) async {
    createVoice();
    Agent? requested;
    await tester.pumpWidget(
      build(
        result: knownResult,
        agentNameOf: (id) => id == 'a1' ? '小 P' : null,
        loadAgent: (id) async {
          requested = Agent(
            id: id,
            name: '小 P',
            groupName: '复盘组',
            description: '负责整理会议纪要',
            contentMd: 'SECRET_PROMPT_SHOULD_NOT_RENDER',
            skills: const ['会议纪要', '检索'],
            tags: const ['复盘'],
            status: 'active',
            providerType: 'pigo',
            providerConfig: const {
              'api_key_ref': 'SECRET_REF_SHOULD_NOT_RENDER',
            },
            env: const {'API_KEY': 'SECRET_ENV_SHOULD_NOT_RENDER'},
            defaultModelId: 'deepseek-v4.1-flash',
            modelTier: 'large',
            ttsProfileId: 'calm',
          );
          return requested;
        },
      ),
    );
    await pumpFrames(tester);
    await send(tester);
    expect(
      tester
          .widget<AssistantAvatar>(
            find.byKey(const ValueKey('hands-free-agent-avatar')),
          )
          .reaction
          ?.type,
      AssistantAvatarReactionType.replyArrived,
      reason: '回复到达后头像应给一次短反应',
    );

    // 语音模式大头像只做状态展示：点它不再弹配置（§11.50）。
    await tester.tap(find.byKey(const ValueKey('hands-free-agent-avatar')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hands-free-agent-sheet')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('hands-free-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hands-free-agent-info')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('hands-free-agent-sheet')),
      findsOneWidget,
    );
    expect(requested?.id, 'a1');
    expect(find.text('小 P'), findsWidgets);
    expect(find.text('负责整理会议纪要'), findsOneWidget);
    expect(find.text('pigo'), findsOneWidget);
    expect(find.text('large · deepseek-v4.1-flash'), findsOneWidget);
    expect(find.text('会议纪要'), findsOneWidget);
    expect(find.text('复盘'), findsOneWidget);
    expect(find.textContaining('SECRET_'), findsNothing);
    expect(find.textContaining('只读信息'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('hands-free-agent-sheet-close')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hands-free-agent-sheet')), findsNothing);
  });

  testWidgets('头像触控目标不小于 48dp', (tester) async {
    createVoice();
    await tester.pumpWidget(build(result: knownResult));
    await pumpFrames(tester);
    final size = tester.getSize(
      find.byKey(const ValueKey('hands-free-agent-avatar')),
    );
    expect(size.width, greaterThanOrEqualTo(48));
    expect(size.height, greaterThanOrEqualTo(48));
  });

  testWidgets('提交前没有绑定助手时，助手信息弹层说明自动路由而不伪造配置', (tester) async {
    createVoice();
    var loads = 0;
    await tester.pumpWidget(
      build(
        result: knownResult,
        loadAgent: (id) async {
          loads++;
          return null;
        },
      ),
    );
    await pumpFrames(tester);

    await tester.tap(find.byKey(const ValueKey('hands-free-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hands-free-agent-info')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('hands-free-agent-sheet-auto')),
      findsOneWidget,
    );
    expect(find.text('自动路由'), findsOneWidget);
    expect(find.textContaining('尚未确定执行助手'), findsOneWidget);
    expect(loads, 0, reason: '提交前没有 agent_id，不能拿上次落点冒充当前助手');

    await tester.tap(
      find.byKey(const ValueKey('hands-free-agent-sheet-close')),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('同一助手的正文块不重复顶栏身份，播报图标仍在', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        result: const QuickCaptureVoiceReplyResult(
          text: '正文',
          audio: [],
          ttsStatus: QuickCaptureTtsStatus.disabled,
          groupTitle: '季度复盘',
          agentId: 'a1',
        ),
        initialText: '问一句',
        autoStartVoice: false,
        agentNameOf: (id) => id == 'a1' ? '小 P' : null,
      ),
    );
    await pumpFrames(tester);
    await send(tester);

    // 顶栏是唯一一处身份；助手块不再挂第二份头像 + 名字。
    expect(find.text('小 P'), findsOneWidget);
    expect(find.byKey(const ValueKey('hands-free-agent-name')), findsOneWidget);
    // 身份行省掉后播报图标不能跟着消失：它落在正文右下，且说明为何没声音。
    expect(
      find.byKey(const ValueKey('hands-free-replay-reply')),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.volume_off), findsOneWidget);
  });

  testWidgets('换 agent 的历史轮次才在流里标注身份', (tester) async {
    createVoice();
    const turns = [
      HandsFreeTurn(turnId: 't1', input: '第一问', reply: '第一轮回复', agentId: 'a1'),
      HandsFreeTurn(turnId: 't2', input: '第二问', reply: '第二轮回复', agentId: 'a2'),
    ];
    await tester.pumpWidget(
      build(
        result: const QuickCaptureVoiceReplyResult(
          text: '第一轮回复',
          audio: [],
          ttsStatus: QuickCaptureTtsStatus.disabled,
          groupId: 'g1',
          groupTitle: '季度复盘',
          agentId: 'a1',
          turnId: 't1',
        ),
        initialText: '第一问',
        autoStartVoice: false,
        agentNameOf: (id) => id == 'a1' ? '小 P' : '小 Q',
        loadTurns: (_) async => turns,
      ),
    );
    await pumpFrames(tester);
    await send(tester);
    await tester.enterText(find.byKey(const ValueKey('overlay-input')), '第二问');
    await pumpFrames(tester);
    await tester.pumpWidget(
      build(
        result: const QuickCaptureVoiceReplyResult(
          text: '第二轮回复',
          audio: [],
          ttsStatus: QuickCaptureTtsStatus.disabled,
          groupId: 'g1',
          groupTitle: '周会准备',
          agentId: 'a2',
          turnId: 't2',
        ),
        initialText: '第二问',
        autoStartVoice: false,
        agentNameOf: (id) => id == 'a1' ? '小 P' : '小 Q',
        loadTurns: (_) async => turns,
      ),
    );
    await pumpFrames(tester);
    await send(tester);

    // 顶栏跟当前轮（小 Q）；小 Q 的正文块不重复名字。
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('hands-free-agent-name')))
          .data,
      '小 Q',
    );
    expect(find.text('小 Q'), findsOneWidget);

    // 展开后，小 P 的那一轮在流里自己标注身份（否则会被当成小 Q 答的）。
    await tester.tap(find.byKey(const ValueKey('hands-free-reply-history')));
    await pumpFrames(tester);
    expect(find.text('小 P'), findsOneWidget);
  });

  testWidgets('展开回看时更早的轮次按时间顺序进入同一条对话流', (tester) async {
    createVoice();
    var served = 0;
    const results = [
      QuickCaptureVoiceReplyResult(
        text: '第一轮回复',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
        groupId: 'g1',
        groupTitle: '季度复盘',
        agentId: 'a1',
        turnId: 't1',
      ),
      QuickCaptureVoiceReplyResult(
        text: '第二轮回复',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
        groupId: 'g1',
        groupTitle: '季度复盘',
        agentId: 'a1',
        turnId: 't2',
      ),
    ];
    const turns = [
      HandsFreeTurn(turnId: 't1', input: '第一问', reply: '第一轮回复', agentId: 'a1'),
      HandsFreeTurn(turnId: 't2', input: '第二问', reply: '第二轮回复', agentId: 'a1'),
    ];
    var question = '第一问';
    await tester.pumpWidget(
      build(
        result: results[0],
        initialText: question,
        autoStartVoice: false,
        agentNameOf: (id) => '小 P',
        loadTurns: (_) async => turns,
      ),
    );
    await pumpFrames(tester);
    await send(tester);
    question = '第二问';
    await tester.enterText(
      find.byKey(const ValueKey('overlay-input')),
      question,
    );
    await pumpFrames(tester);
    await tester.pumpWidget(
      build(
        result: results[++served],
        initialText: question,
        autoStartVoice: false,
        agentNameOf: (id) => '小 P',
        loadTurns: (_) async => turns,
      ),
    );
    await pumpFrames(tester);
    await send(tester);

    // 折叠态：流里只有当前一轮。
    expect(find.text('第一轮回复'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('hands-free-reply-history')));
    await pumpFrames(tester);
    expect(find.text('第一轮回复'), findsOneWidget);

    // 顺序：旧的在上、新的在下，且都在草稿框之上（与滚动方向一致）。
    final olderTop = tester
        .getTopLeft(find.byKey(const ValueKey('hands-free-reply-history-0')))
        .dy;
    final liveTop = tester
        .getTopLeft(find.byKey(const ValueKey('hands-free-reply-text')))
        .dy;
    final draftTop = tester
        .getTopLeft(find.byKey(const ValueKey('overlay-input')))
        .dy;
    expect(olderTop, lessThan(liveTop));
    expect(liveTop, lessThan(draftTop));
    // 预览行不解析 Markdown，也不带播报图标（播报控制只属于当前/选中那一轮）。
    expect(
      find.byKey(const ValueKey('hands-free-utterance')),
      findsNWidgets(2),
      reason: '每一轮的用户那句都在流里可见',
    );
  });

  testWidgets('监听状态用麦克风族图标：未开始 / 正在听 / 暂停', (tester) async {
    createVoice();
    await tester.pumpWidget(build(result: knownResult));
    await pumpFrames(tester);

    expect(_statusIcon(tester), Icons.mic_none);

    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await pumpFrames(tester);
    expect(_statusIcon(tester), Icons.mic);
    expect(source.stream, isNotNull, reason: '图标说「在听」时麦克风必须真的开着');

    expect(find.text('暂停'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await pumpFrames(tester);
    expect(_statusIcon(tester), Icons.mic_off);
    expect(find.text('继续'), findsOneWidget);
  });

  testWidgets('空白首屏只有听写引导，更多菜单不打断采集，结束后保留草稿', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(result: knownResult, initialText: '', autoStartVoice: true),
    );
    await pumpFrames(tester);
    expect(find.text('说完停一下，先核对草稿'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    expect(find.byIcon(Icons.mic), findsOneWidget);
    await tester.enterText(find.byType(TextField), '保留这句');
    await pumpFrames(tester);
    expect(find.text('说完停一下，先核对草稿'), findsNothing);
    final recording = source.stream;
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(recording, isNotNull);
    expect(source.stream, same(recording));
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hands-free-end-capture')));
    await tester.pumpAndSettle();
    expect(source.stream, isNull);
    expect(find.text('开始听'), findsOneWidget);
    expect(find.text('保留这句'), findsOneWidget);
  });

  testWidgets('回复正文按 Markdown 渲染，不出现字面星号', (tester) async {
    createVoice();
    await tester.pumpWidget(build(result: knownResult));
    await pumpFrames(tester);
    await send(tester);

    expect(find.byKey(const ValueKey('hands-free-reply-text')), findsOneWidget);
    expect(find.byType(AssistantMessageBubble), findsOneWidget);
    expect(
      find.textContaining('**季度复盘**'),
      findsNothing,
      reason: 'Markdown 必须被解析，字面 `**` 出现在页面上就是没渲染',
    );
    expect(find.textContaining('季度复盘。'), findsWidgets);
  });

  testWidgets('收起态预览去掉 Markdown 标记，不把字面星号丢给用户', (tester) async {
    createVoice();
    await tester.pumpWidget(build(result: knownResult));
    await pumpFrames(tester);
    await send(tester);
    // 没有音频时详情自动展开（正文是唯一交付）；收起后主区才走 3 行预览。
    await tester.tap(find.byKey(const ValueKey('hands-free-details-toggle')));
    await pumpFrames(tester);

    expect(
      find.byType(AssistantMessageBubble),
      findsNothing,
      reason: '预览不做 Markdown 渲染，只去标记（每次重建都解析不值）',
    );
    expect(
      find.textContaining('**'),
      findsNothing,
      reason: '展开态解析、收起态露字面星号是同一句话两种样子',
    );
    expect(find.textContaining('- 时间'), findsNothing, reason: '列表符要去掉');
    expect(find.textContaining('季度复盘。'), findsWidgets);
    expect(find.textContaining('时间：15:00'), findsOneWidget);
  });

  testWidgets('播报状态用扬声器图标表达：不可用时禁用', (tester) async {
    createVoice();
    await tester.pumpWidget(build(result: knownResult));
    await pumpFrames(tester);
    await send(tester);

    final button = tester.widget<IconButton>(
      find.byKey(const ValueKey('hands-free-replay-reply')),
    );
    expect((button.icon as Icon).icon, Icons.volume_off);
    expect(button.onPressed, isNull, reason: '该群没开语音回复：图标要表达「没有」，不是给一个点了报错的按钮');
  });

  testWidgets('有语音但本轮不自动播报时图标切成静音，且仍可点', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        result: QuickCaptureVoiceReplyResult(
          text: '已记录',
          audio: [_audio('reply-1')],
          ttsStatus: QuickCaptureTtsStatus.completed,
          agentId: 'a1',
          groupTitle: '季度复盘',
        ),
      ),
    );
    await pumpFrames(tester);
    await send(tester);

    final button = tester.widget<IconButton>(
      find.byKey(const ValueKey('hands-free-replay-reply')),
    );
    expect(_ttsGlyph(tester), Icons.volume_mute);
    expect(button.onPressed, isNotNull, reason: '本轮不自动播报不等于没有语音：仍要能手动播这一条');
  });

  testWidgets('自动播报打开且语音在播时图标表示正在播', (tester) async {
    createVoice();
    final player = _Player();
    await tester.pumpWidget(
      build(
        ttsEnabled: true,
        result: QuickCaptureVoiceReplyResult(
          text: '已记录',
          audio: [_audio('reply-1')],
          ttsStatus: QuickCaptureTtsStatus.completed,
        ),
        loadMedia: (file, _) async => file.fileName,
        createPlayer: () => player,
      ),
    );
    await pumpFrames(tester);
    await send(tester);
    await pumpFrames(tester);

    expect(player.opened, ['reply-1.wav']);
    expect(_ttsGlyph(tester), Icons.volume_up);
  });

  testWidgets('思考旁白在播、回复语音未到时图标可辨且不可点', (tester) async {
    createVoice();
    final player = _Player();
    final hold = Completer<QuickCaptureVoiceReplyResult>();
    await tester.pumpWidget(
      build(
        ttsEnabled: true,
        result: const QuickCaptureVoiceReplyResult(
          text: '答案正文',
          audio: [],
          ttsStatus: QuickCaptureTtsStatus.completed,
        ),
        narration: [_narrationAudio('1')],
        hold: hold,
        loadMedia: (file, _) async => file.fileName,
        createPlayer: () => player,
      ),
    );
    await pumpFrames(tester);
    await send(tester);
    await pumpFrames(tester);

    // 播的是思考旁白：字形与「回复语音在播」不同（volume_up），且读屏说明
    // 它是什么——否则用户以为答案已经开始，却半天听不到正文。
    expect(player.opened, ['narration_1.wav']);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(_ttsGlyph(tester), Icons.record_voice_over);
    final button = tester.widget<IconButton>(
      find.byKey(const ValueKey('hands-free-replay-reply')),
    );
    expect(
      button.onPressed,
      isNull,
      reason: '旁白阶段点「重播」会把队列换成还没到的正式回复（空队列），等于掐掉正在播的声音',
    );
    expect(button.tooltip, '正在播放思考旁白，正式回复随后开始');
    expect(
      tester
          .widget<AssistantAvatar>(
            find.byKey(const ValueKey('hands-free-agent-avatar')),
          )
          .presence
          ?.stage,
      AssistantPresenceStage.preparingSpeech,
      reason: '旁白播放属于准备语音，不应被画成正式播报',
    );

    // 正式回复语音一到就切回「正在播回复语音」，不再需要二次判断。
    hold.complete(
      const QuickCaptureVoiceReplyResult(
        text: '答案正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.completed,
      ),
    );
    await pumpFrames(tester);
  });

  testWidgets('助手页附件可见可移除，并随消息一起提交', (tester) async {
    createVoice();
    final dragDrop = _Drop(supported: true);
    await tester.pumpWidget(
      build(result: knownResult, dragDrop: dragDrop, autoStartVoice: false),
    );
    await pumpFrames(tester);

    dragDrop.captured!([
      DroppedFile.fromBytes(name: 'report.pdf', bytes: const [1, 2, 3]),
      DroppedFile.fromBytes(name: '图.png', bytes: const [4, 5]),
    ]);
    await pumpFrames(tester);

    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.text('图.png'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('hands-free-attachments')),
      findsOneWidget,
      reason: '附件属于下一句，要跟随固定输入区可见',
    );

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('overlay-attachment-0')),
        matching: find.byIcon(Icons.close),
      ),
    );
    await pumpFrames(tester);
    expect(find.text('report.pdf'), findsNothing);
    expect(find.text('图.png'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('overlay-input')), '看看图');
    await pumpFrames(tester);
    await send(tester);

    expect(submit.calls, hasLength(1));
    expect(submit.calls.single.input, '看看图');
    expect(submit.calls.single.names, ['图.png'], reason: '已移除的附件不能静默跟着提交');
  });

  testWidgets('超限附件在助手页可见且能移除，不再卡在无法移除的禁用态', (tester) async {
    createVoice();
    final dir = Directory.systemTemp.createTempSync('assistant-oversized');
    addTearDown(() => dir.deleteSync(recursive: true));
    final big = File('${dir.path}/big.bin')..createSync();
    big
        .openSync(mode: FileMode.write)
        .truncateSync(kOverlayMaxAttachmentBytes + 1);
    final dragDrop = _Drop(supported: true);
    await tester.pumpWidget(
      build(result: knownResult, dragDrop: dragDrop, autoStartVoice: false),
    );
    await pumpFrames(tester);
    await tester.runAsync(() async {
      dragDrop.captured!([DroppedFile.fromXFile(XFile(big.path))]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await pumpFrames(tester);

    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('overlay-submit')))
          .onPressed,
      isNull,
      reason: '超限附件不能提交',
    );
    expect(
      find.textContaining('先移除再发送'),
      findsOneWidget,
      reason: '禁用原因要指向可执行的移除动作',
    );
    expect(
      find.byKey(const ValueKey('overlay-attachment-0')),
      findsOneWidget,
      reason: '超限附件必须强制展开，用户要看得见并移除它',
    );

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('overlay-attachment-0')),
        matching: find.byIcon(Icons.close),
      ),
    );
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('overlay-attachment-0')), findsNothing);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('overlay-submit')))
          .onPressed,
      isNotNull,
      reason: '移除超限附件后应恢复可发送',
    );
  });

  testWidgets('桌面端进入助手页即聚焦输入框，Enter 提交且 Shift+Enter 不提交', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        result: knownResult,
        autoStartVoice: true,
        platform: TargetPlatform.linux,
      ),
    );
    await pumpFrames(tester);

    final input = find.byKey(const ValueKey('overlay-input'));
    expect(
      tester.widget<TextField>(input).focusNode!.hasFocus,
      isTrue,
      reason: '桌面端没有软键盘，进入助手页应可直接打字',
    );

    await tester.enterText(input, '桌面端输入');
    await pumpFrames(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await pumpFrames(tester);
    expect(submit.calls, isEmpty, reason: 'Shift+Enter 是换行');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpFrames(tester);
    expect(submit.calls, hasLength(1));
    expect(submit.calls.single.input, '桌面端输入');
  });
  testWidgets('回复语音失败进入错误态，未开启语音不误报', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        result: const QuickCaptureVoiceReplyResult(
          text: '已记录',
          audio: [],
          ttsStatus: QuickCaptureTtsStatus.failed,
        ),
      ),
    );
    await pumpFrames(tester);
    await send(tester);
    expect(
      tester
          .widget<AssistantAvatar>(
            find.byKey(const ValueKey('hands-free-agent-avatar')),
          )
          .presence
          ?.stage,
      AssistantPresenceStage.error,
    );
  });

  testWidgets('回复完成显示 turnCompleted，语音关闭不算错误', (tester) async {
    createVoice();
    await tester.pumpWidget(build(result: knownResult));
    await pumpFrames(tester);
    await send(tester);
    final avatar = tester.widget<AssistantAvatar>(
      find.byKey(const ValueKey('hands-free-agent-avatar')),
    );
    expect(avatar.presence?.stage, AssistantPresenceStage.idle);
    expect(avatar.presence?.modifiers.turnCompleted, isTrue);
  });

  testWidgets('部分语音可用写入 partialTts 修饰位', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        result: QuickCaptureVoiceReplyResult(
          text: '已记录',
          audio: [_audio('partial-1')],
          ttsStatus: QuickCaptureTtsStatus.partial,
        ),
      ),
    );
    await pumpFrames(tester);
    await send(tester);
    final avatar = tester.widget<AssistantAvatar>(
      find.byKey(const ValueKey('hands-free-agent-avatar')),
    );
    expect(avatar.presence?.stage, AssistantPresenceStage.idle);
    expect(avatar.presence?.modifiers.partialTts, isTrue);
    expect(avatar.presence?.modifiers.turnCompleted, isTrue);
  });
}
