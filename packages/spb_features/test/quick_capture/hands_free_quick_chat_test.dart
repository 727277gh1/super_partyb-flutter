import 'dart:async';

import 'package:dio/dio.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

/// 免手快速对话页（§6.125）的页面用例。
///
/// 守两条：
/// 1. 进入免手页后自动开麦，不需要先点“连续听写”；
/// 2. Jev 明确返回 `cancel` 时真的结束本次语音交互并保留草稿，不落回重说。
class _FakeSource implements PcmAudioSource {
  StreamController<Uint8List>? stream;
  int starts = 0;

  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
    stream = StreamController<Uint8List>(sync: true, onCancel: () async {});
    return stream!.stream;
  }

  @override
  Future<void> stop() async {
    stream = null;
  }

  @override
  Future<void> dispose() => stop();
}

class _FakeSubmit {
  final calls = <String>[];

  Future<QuickCaptureEnqueueResult> call({
    required String input,
    required List<QuickCaptureAttachment> attachments,
    void Function(int done, int total)? onUploadProgress,
    SubmissionAttempt? attempt,
    bool Function()? canEnqueue,
  }) async {
    calls.add(input);
    return const QuickCaptureEnqueueResult(delivered: true);
  }
}

class _FakeScreenAwake implements ScreenAwake {
  bool enabled = false;
  int calls = 0;

  @override
  Future<void> setEnabled(bool value) async {
    calls++;
    enabled = value;
  }
}

class _FakeVoiceReply extends QuickCaptureVoiceReply {
  _FakeVoiceReply(this.result)
    : super(
        api: ChatApi(Dio()),
        userId: 'u',
        frames: const Stream.empty(),
        ensureConnected: () async {},
      );

  final QuickCaptureVoiceReplyResult result;
  int runs = 0;
  bool disposed = false;

  @override
  Future<QuickCaptureVoiceReplyResult> run({
    required String input,
    required String clientRequestId,
    void Function(String)? onProgress,
  }) async {
    runs++;
    onProgress?.call('已提交，正在等待回复…');
    return result;
  }

  @override
  void cancel() {}

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

class _NoDrop implements DragDropCapability {
  @override
  bool get isSupported => false;

  @override
  Widget buildDropZone({
    required Widget child,
    required void Function(List<DroppedFile> files) onFiles,
    void Function(bool hovering)? onHoverChanged,
  }) => child;
}

class _FakeDecide {
  VoiceIntent intent = VoiceIntent.append;
  int calls = 0;

  Future<VoiceDecisionResponse> call(VoiceDecisionRequest request) async {
    calls++;
    final others = VoiceIntent.values.where((i) => i != intent);
    final scores = <VoiceIntent, double>{
      for (final i in others) i: 0.2 / others.length,
    };
    scores[intent] = 0.8;
    final candidates = [
      for (final i in VoiceIntent.values)
        VoiceIntentCandidate(intent: i, score: scores[i]!),
    ];
    return VoiceDecisionResponse(
      sessionId: request.sessionId,
      utteranceId: request.utteranceId,
      baseRevision: request.baseRevision,
      decisionId: 'vd-hands-free',
      candidates: candidates,
      margin: 0.8 - (0.2 / others.length),
      concentration: 0.8,
      negatedOrConditional: VoiceEvidence.no,
      compoundOrAmbiguous: VoiceEvidence.no,
      requiresClarification: false,
      modelVersion: 'jev-test',
      policyVersion: 'voice-policy-v0',
    );
  }
}

void _deliverTranscript(VoiceActivationController voice, String text) {
  voice
    ..phase = VoiceActivationPhase.review
    ..transcript = text
    ..transcriptRevision = voice.transcriptRevision + 1
    ..notifyListeners();
}

String draftText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
    .controller!
    .text;

void main() {
  late _FakeSource source;
  late VoiceActivationController voice;
  late _FakeSubmit submit;
  late _FakeDecide decide;

  /// 必须在 testWidgets 内创建：setUp 属于真实异步 zone，widget 测试的 fake
  /// async 等待那里的 Future 会永远挂起（采集启动不了）。
  void createVoice() {
    source = _FakeSource();
    submit = _FakeSubmit();
    decide = _FakeDecide();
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
    String initialText = '',
    bool autoStartVoice = true,
    SubmissionAttemptStore? store,
    bool ttsEnabled = false,
    ValueChanged<bool>? onTtsChanged,
    QuickCaptureVoiceReply Function()? replyFactory,
    VoidCallback? onClose,
    ScreenAwake? screenAwake,
  }) => MaterialApp(
    home: OverlayQuickCapturePage(
      submit: submit.call,
      dragDrop: _NoDrop(),
      voiceActivation: voice,
      voiceDecide: decide.call,
      initialText: initialText,
      handsFree: true,
      autoStartVoice: autoStartVoice,
      submissionStore: store,
      submissionAccountId: () => 'u',
      handsFreeTtsEnabled: ttsEnabled,
      onHandsFreeTtsChanged: onTtsChanged,
      createVoiceReply: replyFactory,
      screenAwake: screenAwake,
      onClose: onClose,
    ),
  );

  Future<void> speak(WidgetTester tester, String text) async {
    voice
      ..phase = VoiceActivationPhase.transcribing
      ..notifyListeners();
    await tester.pump();
    _deliverTranscript(voice, text);
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
  }

  testWidgets('免手页只展示大字状态、草稿与兜底按钮，并在首帧后自动开麦', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '明天下午三点开会'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('hands-free-status')), findsOneWidget);
    expect(find.byKey(const ValueKey('overlay-input')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('overlay-continuous-voice')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('overlay-submit')), findsOneWidget);
    // 常规悬浮窗的附件与键盘提示不进入免手布局。
    expect(find.byKey(const ValueKey('overlay-attach')), findsNothing);
    expect(find.byKey(const ValueKey('overlay-voice-command')), findsNothing);
    expect(voice.continuousMode, isTrue, reason: '进入免手页应自动开始连续听写');
    expect(draftText(tester), '明天下午三点开会');

    // 页面卸载会异步停采集；先把设备关闭排空，避免看门狗计时器留到测试结束。
    await tester.pumpWidget(const SizedBox.shrink());
    await voice.stopContinuous();
    await tester.pumpAndSettle();
  });

  testWidgets('唤醒录音已在采集中时进入免手页：并入本句而不是报无法开始', (tester) async {
    createVoice();
    // 模拟唤醒路径：控制器已在 recorder 相位录音，页面随后才挂载。
    await voice.startVoiceCommand();
    expect(voice.phase, VoiceActivationPhase.recording);
    expect(source.starts, 1);

    await tester.pumpWidget(build(autoStartVoice: true));
    await tester.pumpAndSettle();

    expect(voice.continuousMode, isTrue);
    expect(voice.phase, VoiceActivationPhase.recording);
    expect(source.starts, 1, reason: '不得关麦重开，否则丢掉唤醒后已说的话');
    expect(find.textContaining('无法开始连续听写'), findsNothing);
    expect(find.byKey(const ValueKey('hands-free-status')), findsOneWidget);
  });

  testWidgets('结果先到、页面后挂载：并入 review 结果并按连续会话处理', (tester) async {
    createVoice();
    // 模拟唤醒路径的极端时序：ASR 已回到 review，页面还没挂载。
    voice
      ..phase = VoiceActivationPhase.review
      ..transcript = '明天下午三点开会'
      ..transcriptRevision = 1
      ..notifyListeners();

    await tester.pumpWidget(build(autoStartVoice: true));
    await tester.pumpAndSettle();

    expect(voice.continuousMode, isTrue);
    expect(decide.calls, 1, reason: '预到的结果也要走决策，不能被丢掉');
    expect(voice.transcript, isNull, reason: '结果必须被消费，否则同一句会反复出现');
    expect(find.textContaining('无法开始连续听写'), findsNothing);
  });

  testWidgets('Jev 返回 cancel 时结束语音交互并保留草稿', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '三点开会', autoStartVoice: false));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await tester.pump();
    await tester.pump();
    expect(voice.continuousMode, isTrue);

    decide.intent = VoiceIntent.cancel;
    await speak(tester, '取消');

    expect(draftText(tester), '三点开会', reason: '取消不得改动或清空草稿');
    expect(voice.continuousMode, isFalse, reason: '明确取消应关闭连续会话');
    expect(find.textContaining('已取消本次语音输入'), findsOneWidget);
    expect(submit.calls, isEmpty, reason: '取消不是发送授权');
  });

  testWidgets('开启自动播报后发送不关页，等待同一请求的回复语音', (tester) async {
    createVoice();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(text: '完整回复', audio: []),
    );
    var closed = false;
    await tester.pumpWidget(
      build(
        initialText: '明天下午三点开会',
        autoStartVoice: false,
        store: SubmissionAttemptStore(requestIdFactory: () => 'req-tts'),
        ttsEnabled: true,
        replyFactory: () => reply,
        onClose: () => closed = true,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pumpAndSettle();

    expect(submit.calls, ['明天下午三点开会']);
    expect(reply.runs, 1);
    expect(closed, isFalse, reason: '等待语音期间不能把页面关掉');
    expect(find.textContaining('没有可播放的语音回复'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(reply.disposed, isTrue);
  });

  testWidgets('免手页活跃时保持亮屏，后台释放，关闭后收回', (tester) async {
    createVoice();
    final screen = _FakeScreenAwake();
    await tester.pumpWidget(build(autoStartVoice: false, screenAwake: screen));
    await tester.pumpAndSettle();
    expect(screen.enabled, isTrue, reason: '免手页打开后应阻止系统自动熄屏');

    // Flutter 要求生命周期按 resumed → inactive → hidden → paused 迁移；
    // 不能从 paused 直接跳回 resumed，否则 AppLifecycleListener 会断言失败。
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    expect(screen.enabled, isFalse, reason: '进入后台必须释放常亮，避免后台耗电');

    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    expect(screen.enabled, isTrue, reason: '回前台继续免手流程时重新保持亮屏');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(screen.enabled, isFalse, reason: '页面关闭后不能把常亮留给其他页面');
  });

  testWidgets('免手页可切换“发送后自动播报回复”', (tester) async {
    createVoice();
    bool? saved;
    await tester.pumpWidget(
      build(autoStartVoice: false, onTtsChanged: (value) => saved = value),
    );
    await tester.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('hands-free-tts'));
    expect(toggle, findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(saved, isTrue);
  });
}
