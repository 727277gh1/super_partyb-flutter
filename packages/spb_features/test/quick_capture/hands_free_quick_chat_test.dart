import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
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
  bool failStart = false;

  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
    if (failStart) throw StateError('device unavailable');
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
  Completer<QuickCaptureEnqueueResult>? pending;
  bool Function()? checkEnqueue;

  /// 非空时直接抛出，用来覆盖「提交失败」分支（长错误、可重试错误）。
  SpbError? failure;

  Future<QuickCaptureEnqueueResult> call({
    required String input,
    required List<QuickCaptureAttachment> attachments,
    void Function(int done, int total)? onUploadProgress,
    SubmissionAttempt? attempt,
    bool Function()? canEnqueue,
  }) async {
    calls.add(input);
    checkEnqueue = canEnqueue;
    final failure = this.failure;
    if (failure != null) throw failure;
    return pending?.future ??
        Future.value(const QuickCaptureEnqueueResult(delivered: true));
  }
}

class _FakeScreenAwake implements ScreenAwake {
  bool enabled = false;
  int calls = 0;
  Completer<void>? enabling;
  final values = <bool>[];

  @override
  Future<void> setEnabled(bool value) async {
    calls++;
    values.add(value);
    if (value) await enabling?.future;
    enabled = value;
  }
}

class _FakeSystemTts implements SystemTts {
  final spoken = <String>[];
  int stops = 0;

  @override
  Future<void> speak(String text) async => spoken.add(text);

  @override
  Future<void> stop() async => stops++;
}

class _FakeVoiceReply extends QuickCaptureVoiceReply {
  _FakeVoiceReply(this.result, {this.announceProgress = true})
    : super(
        api: ChatApi(Dio()),
        userId: 'u',
        frames: const Stream.empty(),
        ensureConnected: () async {},
      );

  final QuickCaptureVoiceReplyResult result;
  final bool announceProgress;
  int runs = 0;
  bool disposed = false;
  Completer<QuickCaptureVoiceReplyResult>? pending;
  void Function(String)? progress;
  void Function(List<ReplyStep>)? steps;
  void Function(String)? replyText;
  int cancellations = 0;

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
    runs++;
    progress = onProgress;
    steps = onSteps;
    replyText = onReplyText;
    if (announceProgress) onProgress?.call('已提交，正在等待回复…');
    return pending?.future ?? Future.value(result);
  }

  @override
  void cancel() {
    cancellations++;
  }

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

class _Player extends MediaPlayback {
  final opened = <String>[];
  bool closed = false;
  @override
  bool playing = false;
  @override
  bool get buffering => false;
  @override
  bool completed = false;
  @override
  Duration position = Duration.zero;
  @override
  Duration get duration => const Duration(seconds: 10);
  @override
  double get rate => 1;
  @override
  String? get error => null;
  @override
  Future<void> open(String localPath) async {
    opened.add(localPath);
    playing = true;
    completed = false;
    position = Duration.zero;
  }

  @override
  Future<void> play() async {
    playing = true;
  }

  @override
  Future<void> pause() async {
    playing = false;
  }

  @override
  Future<void> stop() async {
    playing = false;
  }

  @override
  Future<void> seek(Duration value) async {
    position = value;
  }

  void finish() {
    playing = false;
    completed = true;
    notifyListeners();
  }

  @override
  Future<void> setRate(double rate) async {}
  @override
  Widget buildVideo() => const SizedBox.shrink();
  @override
  Future<void> close() async {
    closed = true;
    playing = false;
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
  VoiceDecisionAction? action;
  VoiceIntent intent = VoiceIntent.append;
  VoiceEvidence negated = VoiceEvidence.no;
  bool clarify = false;
  VoiceQuestionResolution? question;
  List<VoiceTextIssue> textIssues = const [];
  VoiceUiJudgment? uiJudgment;
  final requests = <VoiceDecisionRequest>[];
  int calls = 0;

  Future<VoiceDecisionResponse> call(VoiceDecisionRequest request) async {
    calls++;
    requests.add(request);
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
      action: action,
      question: question,
      textIssues: textIssues,
      uiJudgment: uiJudgment,
      decisionId: 'vd-hands-free',
      candidates: candidates,
      margin: 0.8 - (0.2 / others.length),
      concentration: 0.8,
      negatedOrConditional: negated,
      compoundOrAmbiguous: VoiceEvidence.no,
      requiresClarification: clarify,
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

AgentFileItem _audioFile() => AgentFileItem(
  id: 'reply-audio',
  createdAt: DateTime.utc(2026),
  relativePath: 'reports/tts/reply.wav',
  fileName: 'reply.wav',
  displayName: '回复语音',
  action: 'created',
  ufsFileId: 'ufs-audio',
  mimeType: 'audio/wav',
);

String draftText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
    .controller!
    .text;

IconData? statusIcon(WidgetTester tester) => tester
    .widget<Icon>(find.byKey(const ValueKey('hands-free-status-icon')))
    .icon;

TextButton captureToggle(WidgetTester tester) => tester.widget<TextButton>(
  find.byKey(const ValueKey('overlay-continuous-voice')),
);

void main() {
  late _FakeSource source;
  late VoiceActivationController voice;
  late _FakeSubmit submit;
  late _FakeDecide decide;

  Future<void> pumpFrames(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  /// 语音模式按「有没有音频交付」自动决定详情展开；历史/步骤明细在详情里，
  /// 需要时先按一次开关（已经展开就什么都不做）。
  Future<void> ensureDetails(WidgetTester tester) async {
    final toggle = find.byKey(const ValueKey('hands-free-details-toggle'));
    if (toggle.evaluate().isEmpty) return;
    final label = tester
        .widget<Text>(
          find.descendant(of: toggle, matching: find.byType(Text)).first,
        )
        .data;
    if (label != '查看对话详情') return; // 展开过渡 220ms，先等稳定再点
    await tester.pump(const Duration(milliseconds: 260));
    await tester.tap(toggle);
    await tester.pump(const Duration(milliseconds: 260));
  }

  /// 必须在 testWidgets 内创建：setUp 属于真实异步 zone，widget 测试的 fake
  /// async 等待那里的 Future 会永远挂起（采集启动不了）。
  void createVoice({
    Future<String> Function(VoiceRecording)? transcribe,
    VoiceTranscribeCancellable? transcribeCancellable,
  }) {
    source = _FakeSource();
    submit = _FakeSubmit();
    decide = _FakeDecide();
    voice = VoiceActivationController(
      source: source,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: transcribe ?? (_) async => '',
      transcribeCancellable: transcribeCancellable,
      onWake: () async {},
    );
    addTearDown(voice.dispose);
  }

  Widget build({
    String initialText = '',
    bool autoStartVoice = true,
    bool handsFree = true,
    SubmissionAttemptStore? store,
    bool ttsEnabled = false,
    bool voiceSendEnabled = false,
    ValueChanged<bool>? onTtsChanged,
    QuickCaptureVoiceReply Function()? replyFactory,
    VoidCallback? onClose,
    ScreenAwake? screenAwake,
    bool statusTtsEnabled = false,
    VoiceHandsFreeDeliveryMode? deliveryMode,
    ValueChanged<VoiceHandsFreeDeliveryMode>? onDeliveryModeChanged,
    SystemTts? systemTts,
    LoadAgentMedia? loadMedia,
    MediaPlaybackFactory? createPlayer,
    String Function()? account,
    HandsFreeWakeIntent? wakeIntent,
    VoiceDraftEdit? voiceEdit,
    HandsFreeTurnsLoader? loadTurns,
  }) {
    final home = handsFree
        ? AssistantPage(
            submit: submit.call,
            dragDrop: _NoDrop(),
            voiceActivation: voice,
            voiceDecide: decide.call,
            voiceEdit: voiceEdit,
            handsFreeWakeIntent: wakeIntent,
            initialText: initialText,
            autoStartVoice: autoStartVoice,
            submissionStore: store,
            submissionAccountId: account ?? () => 'u',
            handsFreeTtsEnabled: ttsEnabled,
            handsFreeStatusTtsEnabled: statusTtsEnabled,
            handsFreeDeliveryMode: deliveryMode,
            onHandsFreeDeliveryModeChanged: onDeliveryModeChanged,
            systemTts: systemTts,
            voiceSendSettings: VoiceSendSettings(enabled: voiceSendEnabled),
            onHandsFreeTtsChanged: onTtsChanged,
            createVoiceReply: replyFactory,
            loadTurns: loadTurns,
            screenAwake: screenAwake,
            loadVoiceReplyMedia: loadMedia,
            createVoiceReplyPlayer: createPlayer,
            onClose: onClose,
          )
        : OverlayQuickCapturePage(
            submit: submit.call,
            dragDrop: _NoDrop(),
            voiceActivation: voice,
            voiceDecide: decide.call,
            voiceEdit: voiceEdit,
            handsFreeWakeIntent: wakeIntent,
            initialText: initialText,
            autoStartVoice: autoStartVoice,
            submissionStore: store,
            submissionAccountId: account ?? () => 'u',
            handsFreeTtsEnabled: ttsEnabled,
            handsFreeStatusTtsEnabled: statusTtsEnabled,
            systemTts: systemTts,
            voiceSendSettings: VoiceSendSettings(enabled: voiceSendEnabled),
            onHandsFreeTtsChanged: onTtsChanged,
            createVoiceReply: replyFactory,
            loadTurns: loadTurns,
            screenAwake: screenAwake,
            loadVoiceReplyMedia: loadMedia,
            createVoiceReplyPlayer: createPlayer,
            onClose: onClose,
          );
    return MaterialApp(home: home);
  }

  Future<void> endCapture(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('hands-free-end-capture')));
    await tester.pumpAndSettle();
  }

  /// 用「已发生的回复」拼出 group 里的轮次——助手页的历史源就是它（§11.29）。
  HandsFreeTurnsLoader turnsOf(
    List<QuickCaptureVoiceReplyResult> results,
    List<String> inputs, {
    int Function()? count,
    String groupId = 'g1',
  }) => (requested) async {
    if (requested != groupId) return const [];
    final n = count?.call() ?? results.length;
    return [
      for (var i = 0; i < n && i < results.length; i++)
        HandsFreeTurn(
          turnId: results[i].turnId,
          input: i < inputs.length ? inputs[i] : '',
          reply: results[i].text,
          agentId: results[i].agentId,
        ),
    ];
  };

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

  for (final phase in [
    VoiceActivationPhase.recording,
    VoiceActivationPhase.transcribing,
    VoiceActivationPhase.review,
  ]) {
    for (final intent in [VoiceIntent.cancel, VoiceIntent.edit]) {
      testWidgets('留页再唤醒接管 $phase，$intent 仍交 Jev 且重复通知不重开麦', (tester) async {
        createVoice();
        final wake = HandsFreeWakeIntent();
        addTearDown(wake.dispose);
        final edits = <VoiceDraftEditRequest>[];
        await tester.pumpWidget(
          build(
            initialText: '明天下午三点开会',
            wakeIntent: wake,
            voiceEdit: (request) async {
              edits.add(request);
              return VoiceDraftEditResponse(
                sessionId: request.sessionId,
                utteranceId: request.utteranceId,
                baseRevision: request.baseRevision,
                resultText: '明天下午四点开会',
                changes: const [VoiceDraftChange(from: '三点', to: '四点')],
                warnings: const [],
                modelVersion: 'test',
                policyVersion: 'test',
              );
            },
          ),
        );
        await tester.pumpAndSettle();
        // 结束后保留原页面与草稿，再模拟唤醒录音已开始或本句已到达。
        final originalInput = tester
            .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
            .controller;
        await endCapture(tester);
        await voice.startVoiceCommand();
        final starts = source.starts;
        decide.intent = intent;
        final text = intent == VoiceIntent.cancel ? '取消' : '把三点改为四点';
        voice.phase = phase;
        if (phase == VoiceActivationPhase.review) {
          voice.transcript = text;
          voice.transcriptRevision++;
        }
        voice.notifyListeners();
        wake.request();
        wake.request();
        await tester.pump();
        await tester.pump();
        if (phase != VoiceActivationPhase.review) {
          if (phase == VoiceActivationPhase.recording) {
            voice.phase = VoiceActivationPhase.transcribing;
            voice.notifyListeners();
            await tester.pump();
          }
          _deliverTranscript(voice, text);
        }
        await tester.pumpAndSettle();
        expect(decide.calls, 1);
        expect(wake.pending, isFalse);
        expect(source.starts, starts);
        expect(find.byType(AssistantPage), findsOneWidget);
        expect(
          tester
              .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
              .controller,
          same(originalInput),
        );
        expect(
          draftText(tester),
          intent == VoiceIntent.cancel ? '明天下午三点开会' : '明天下午四点开会',
        );
        expect(edits, hasLength(intent == VoiceIntent.edit ? 1 : 0));
        expect(submit.calls, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      });
    }
  }

  testWidgets('暂停只提示点击继续；恢复失败说明原因并可重新开始', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '保留草稿'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('暂停'));
    await tester.pumpAndSettle();
    expect(source.stream, isNull);
    expect(find.textContaining('说“继续”'), findsNothing);
    expect(find.text('已暂停'), findsOneWidget);
    source.failStart = true;
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();
    expect(find.text('开始听'), findsOneWidget);
    expect(captureToggle(tester).onPressed, isNotNull);
    final status = tester.widget<Text>(
      find.byKey(const ValueKey('hands-free-status')),
    );
    expect(status.data, contains('麦克风'));
    expect(status.data, isNot(contains('正在听')));
    expect(draftText(tester), '保留草稿');
    source.failStart = false;
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await tester.pumpAndSettle();
    expect(voice.phase, VoiceActivationPhase.listening);
    await tester.tap(find.text('暂停'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();
    expect(voice.phase, VoiceActivationPhase.listening);
    expect(draftText(tester), '保留草稿');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('暂停后头像不再假装倾听，口令清单相位显示已暂停', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '保留草稿'));
    await pumpFrames(tester);
    expect(
      tester.widget<AssistantAvatar>(find.byType(AssistantAvatar)).mood,
      AssistantAvatarMood.listening,
    );
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await pumpFrames(tester);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('hands-free-status'))).data,
      '已暂停',
    );
    expect(
      tester.widget<AssistantAvatar>(find.byType(AssistantAvatar)).mood,
      AssistantAvatarMood.idle,
      reason: '暂停时麦克风已关，头像不能继续显示倾听态',
    );
    await tester.tap(find.byKey(const ValueKey('hands-free-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hands-free-show-commands')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('hands-free-command-help-phase')),
          )
          .data,
      '现在：已暂停',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  void recordUtterance() {
    for (var frame = 0; frame < 20; frame++) {
      final bytes = Uint8List(640);
      final pcm = ByteData.sublistView(bytes);
      for (var i = 0; i < 320; i++) {
        final t = (i + frame * 320) / 16000;
        pcm.setInt16(
          i * 2,
          (6000 * math.sin(2 * math.pi * 440 * t)).round(),
          Endian.little,
        );
      }
      source.stream!.add(bytes);
    }
    expect(voice.phase, VoiceActivationPhase.recording);
    unawaited(voice.finishRecording());
  }

  testWidgets('就绪单击、慢转写双击，重复通知不重复反馈；暂停和开麦失败只播固定状态', (tester) async {
    final transcription = Completer<String>();
    createVoice(transcribeCancellable: (_, _) => transcription.future);
    final tts = _FakeSystemTts();
    var sounds = 0;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemSound.play') sounds++;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      build(initialText: '私人草稿', statusTtsEnabled: true, systemTts: tts),
    );
    await tester.pumpAndSettle();
    expect(sounds, 1);
    expect(tts.spoken, isEmpty);
    voice.notifyListeners();
    await tester.pumpAndSettle();
    expect(sounds, 1);
    recordUtterance();
    await pumpFrames(tester);
    await tester.pump(const Duration(milliseconds: 200));
    expect(sounds, 3);
    transcription.complete('');
    await tester.pumpAndSettle();
    expect(tts.spoken, ['没听清，请再说一次']);
    await tester.tap(find.text('暂停'));
    await tester.pumpAndSettle();
    expect(tts.spoken.last, '听写已暂停');
    source.failStart = true;
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();
    expect(tts.spoken.last, '麦克风未开启，请检查设备');
    expect(
      tts.spoken.where((line) => line == '麦克风未开启，请检查设备'),
      hasLength(1),
      reason: '开麦失败可能同时从会话和控制器上报，只能提示一次',
    );
    expect(draftText(tester), '私人草稿');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('读屏可用时暂停与开麦失败也播报固定异常文案', (tester) async {
    createVoice();
    final announcements = <String>[];
    tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<Object?>(
      SystemChannels.accessibility,
      (message) async {
        if (message is Map && message['type'] == 'announce') {
          final data = message['data'];
          if (data is Map) announcements.add('${data['message']}');
        }
        return null;
      },
    );
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(supportsAnnounce: true);
    addTearDown(() {
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue();
      tester.binding.defaultBinaryMessenger
          .setMockDecodedMessageHandler<Object?>(
            SystemChannels.accessibility,
            null,
          );
    });
    await tester.pumpWidget(build(initialText: '保留草稿'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('暂停'));
    await tester.pumpAndSettle();
    expect(announcements, contains('听写已暂停'));
    source.failStart = true;
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();
    expect(announcements, contains('麦克风未开启，请检查设备'));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('转写中离开页面取消延迟提示音，迟到转写不再播报', (tester) async {
    final request = Completer<String>();
    createVoice(transcribeCancellable: (_, _) => request.future);
    final tts = _FakeSystemTts();
    final messenger = tester.binding.defaultBinaryMessenger;
    var sounds = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemSound.play') sounds++;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(build(statusTtsEnabled: true, systemTts: tts));
    await tester.pumpAndSettle();
    recordUtterance();
    await tester.pump();
    await tester.pump();
    expect(sounds, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    request.complete('');
    await tester.pump(const Duration(milliseconds: 300));
    expect(sounds, 2);
    expect(tts.spoken, isEmpty);
  });

  testWidgets('慢转写可取消本句并立即重说，迟到的发送不影响新一句', (tester) async {
    final requests = <Completer<String>>[];
    final signals = <CancelSignal>[];
    createVoice(
      transcribeCancellable: (_, signal) {
        signals.add(signal);
        final request = Completer<String>();
        requests.add(request);
        return request.future;
      },
    );
    await tester.binding.setSurfaceSize(const Size(375, 667));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(build(initialText: '保留草稿', voiceSendEnabled: true));
    await tester.pumpAndSettle();
    recordUtterance();
    await tester.pump();
    await tester.pump();
    final cancel = find.text('取消本句');
    expect(cancel, findsOneWidget);
    expect(find.text('处理中'), findsOneWidget);
    // 转写时真实设备仍有静音帧，不能让断流看门狗干扰慢请求。
    for (var i = 0; i < 4; i++) {
      source.stream!.add(Uint8List(640));
      await tester.pump(const Duration(seconds: 2));
    }
    expect(find.textContaining('已等 8 秒'), findsOneWidget);
    final send = find.byKey(const ValueKey('overlay-submit'));
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(signals.single.isCancelled, isTrue);
    expect(voice.phase, VoiceActivationPhase.listening);
    expect(voice.continuousMode, isTrue);
    expect(cancel, findsNothing);
    expect(draftText(tester), '保留草稿');
    expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
    recordUtterance();
    await tester.pumpAndSettle();
    requests.first.complete('发送');
    await tester.pumpAndSettle();
    expect(cancel, findsOneWidget);
    expect(find.textContaining('已等 8 秒'), findsNothing);
    expect(signals.last.isCancelled, isFalse);
    expect(decide.calls, 0);
    requests.last.complete('新一句');
    await tester.pumpAndSettle();
    expect(draftText(tester), '保留草稿\n新一句');
    expect(decide.calls, 1);
    expect(submit.calls, isEmpty);
    expect(source.starts, 1);
    expect(cancel, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('助手页按 Esc 取消等待中的转写，保留手动编辑的草稿并继续听', (tester) async {
    final request = Completer<String>();
    late CancelSignal signal;
    createVoice(
      transcribeCancellable: (_, cancel) {
        signal = cancel;
        return request.future;
      },
    );
    await tester.pumpWidget(build(initialText: '原稿'));
    await tester.pumpAndSettle();
    recordUtterance();
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('overlay-input')), '手动修改');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(signal.isCancelled, isTrue);
    expect(voice.phase, VoiceActivationPhase.listening);
    expect(find.text('取消本句'), findsNothing);
    request.complete('旧转写');
    await tester.pumpAndSettle();
    expect(draftText(tester), '手动修改');
    expect(decide.calls, 0);
    expect(submit.calls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('转写失败保稿且可用原录音显式重试，首句只交 Jev 一次', (tester) async {
    final uploads = <VoiceRecording>[];
    createVoice(
      transcribe: (recording) async {
        uploads.add(recording);
        if (uploads.length == 1) throw StateError('暂时断网');
        return '补充一句';
      },
    );
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(build(initialText: '原稿'));
    await tester.pumpAndSettle();
    // 实际投喂 PCM，失败音频由控制器保存，页面不伪造 canRetry。
    recordUtterance();
    await tester.pumpAndSettle();
    expect(voice.canRetry, isTrue);
    expect(draftText(tester), '原稿');
    expect(decide.calls, 0);
    expect(uploads, hasLength(1));
    expect(find.textContaining('转写失败'), findsWidgets);
    final retry = find.byKey(const ValueKey('hands-free-transcription-retry'));
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pump();
    expect(
      tester
          .widget<AssistantAvatar>(
            find.byKey(const ValueKey('hands-free-agent-avatar')),
          )
          .reaction
          ?.type,
      AssistantAvatarReactionType.retry,
      reason: '重试转写后头像给一次重试反应',
    );
    await tester.pumpAndSettle();
    expect(uploads, hasLength(2));
    expect(uploads.last.bytes, orderedEquals(uploads.first.bytes));
    expect(decide.calls, 1);
    expect(draftText(tester), contains('原稿'));
    expect(draftText(tester), contains('补充一句'));
    expect(voice.phase, VoiceActivationPhase.listening);
    expect(source.starts, 1);
    expect(submit.calls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('转写失败可以丢掉录音重说，而不是只重试同一段音频', (tester) async {
    final uploads = <VoiceRecording>[];
    createVoice(
      transcribe: (recording) async {
        uploads.add(recording);
        throw StateError('录音太轻，识别不出来');
      },
    );
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(build(initialText: '原稿'));
    await tester.pumpAndSettle();
    recordUtterance();
    await tester.pumpAndSettle();
    expect(voice.canRetry, isTrue);
    expect(
      find.byKey(const ValueKey('hands-free-rerecord-utterance')),
      findsOneWidget,
      reason: '录音本身有问题时，重发同一段音频只会重犯同样的错',
    );
    await tester.tap(
      find.byKey(const ValueKey('hands-free-rerecord-utterance')),
    );
    await tester.pump();
    expect(
      tester
          .widget<AssistantAvatar>(
            find.byKey(const ValueKey('hands-free-agent-avatar')),
          )
          .reaction
          ?.type,
      AssistantAvatarReactionType.rerecord,
      reason: '重说这一句后头像给一次重录反应',
    );
    await tester.pumpAndSettle();
    expect(uploads, hasLength(1), reason: '重说不是重发同一段音频');
    expect(voice.canRetry, isFalse, reason: '丢掉的录音不应再可重试');
    expect(draftText(tester), '原稿');
    expect(voice.phase, VoiceActivationPhase.listening);
    expect(
      find.textContaining('请再说一次'),
      findsWidgets,
      reason: '丢掉录音后要明确告诉用户接着说什么',
    );
    expect(find.text('请说'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('overlay-submit')))
          .onPressed,
      isNotNull,
    );
    expect(submit.calls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('处理本句时租约丢失回到开始听，不留假监听或旧动作', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '草稿'));
    await tester.pumpAndSettle();
    voice.phase = VoiceActivationPhase.transcribing;
    voice.notifyListeners();
    await tester.pump();
    await voice.pauseForManualRecording();
    await tester.pumpAndSettle();
    expect(find.text('开始听'), findsOneWidget);
    expect(find.textContaining('麦克风'), findsWidgets);
    expect(draftText(tester), '草稿');
    expect(decide.calls, 0);
    await voice.resumeAfterManualRecording();
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await tester.pumpAndSettle();
    expect(voice.continuousMode, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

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
    // 常规悬浮窗的语音命令入口不进入助手布局；附件入口与悬浮窗共用
    // （§6.125 §11.32：助手页也能发文件，且附件可见可移除）。
    expect(find.byKey(const ValueKey('overlay-attach')), findsOneWidget);
    expect(find.byKey(const ValueKey('overlay-voice-command')), findsNothing);
    expect(voice.continuousMode, isTrue, reason: '进入免手页应自动开始连续听写');
    expect(draftText(tester), '明天下午三点开会');

    // 页面卸载会异步停采集；先把设备关闭排空，避免看门狗计时器留到测试结束。
    await tester.pumpWidget(const SizedBox.shrink());
    await voice.stopContinuous();
    await tester.pumpAndSettle();
  });

  testWidgets('免手页默认折叠为语音坞，点输入才展开，发送后收回', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '', autoStartVoice: true));
    await pumpFrames(tester);

    expect(
      find.byKey(const ValueKey('hands-free-composer-expanded')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('hands-free-composer-title')),
      findsNothing,
    );
    final input = find.byKey(const ValueKey('overlay-input'));
    expect(tester.widget<TextField>(input).maxLines, 1);
    expect(
      tester.getSize(find.byKey(const ValueKey('hands-free-composer'))).height,
      lessThan(120),
      reason: '正常语音流程里底部只占一条紧凑语音坞，不应回到大输入框',
    );

    await tester.tap(input);
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('hands-free-composer-title')),
      findsOneWidget,
    );
    expect(tester.widget<TextField>(input).maxLines, greaterThan(1));
    expect(
      tester.widget<TextField>(input).focusNode!.hasFocus,
      isTrue,
      reason: '点开编辑后焦点不能丢，否则软键盘会闪退',
    );

    await tester.tap(
      find.byKey(const ValueKey('hands-free-composer-collapse')),
    );
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('hands-free-composer-title')),
      findsNothing,
    );
    expect(tester.widget<TextField>(input).maxLines, 1);

    await tester.enterText(input, '直接打字');
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('hands-free-composer-title')),
      findsOneWidget,
      reason: '直接打字也应展开编辑器，不能让光标困在单行条里',
    );
    await tester.tap(
      find.byKey(const ValueKey('hands-free-composer-collapse')),
    );
    await pumpFrames(tester);
    await tester.tap(input);
    await pumpFrames(tester);
    await tester.enterText(input, '发送后收回');
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('hands-free-composer-title')),
      findsNothing,
    );
    expect(submit.calls, ['发送后收回']);

    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('波形只在接收语音时激活，转写/关麦时静止', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '', autoStartVoice: true));
    await pumpFrames(tester);

    AssistantWaveform waveform() => tester.widget<AssistantWaveform>(
      find.byKey(const ValueKey('hands-free-waveform')),
    );
    expect(waveform().active, isTrue);
    expect(voice.inputLevel.value, 0);

    // 投喂真实 PCM 帧，控制器应把电平推给波形而不触发整页重建。
    for (var frame = 0; frame < 8; frame++) {
      final bytes = Uint8List(640);
      final pcm = ByteData.sublistView(bytes);
      for (var i = 0; i < 320; i++) {
        final t = (i + frame * 320) / 16000;
        pcm.setInt16(
          i * 2,
          (6000 * math.sin(2 * math.pi * 440 * t)).round(),
          Endian.little,
        );
      }
      source.stream!.add(bytes);
    }
    await pumpFrames(tester);
    expect(voice.inputLevel.value, greaterThan(0));
    expect(waveform().active, isTrue);

    voice
      ..phase = VoiceActivationPhase.transcribing
      ..notifyListeners();
    await pumpFrames(tester);
    expect(waveform().active, isFalse);
    expect(find.byKey(const ValueKey('hands-free-waveform')), findsOneWidget);

    voice
      ..phase = VoiceActivationPhase.off
      ..notifyListeners();
    await pumpFrames(tester);
    expect(waveform().active, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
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
    expect(find.text('已取消语音输入'), findsOneWidget);
    expect(find.byTooltip('已取消本次语音输入，草稿已保留'), findsOneWidget);
    expect(submit.calls, isEmpty, reason: '取消不是发送授权');
  });

  testWidgets('本次不播报只改这一轮，不改保存的偏好', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final player = _Player();
    final tts = <bool>[];
    final reply = _FakeVoiceReply(
      QuickCaptureVoiceReplyResult(text: '回复正文', audio: [_audioFile()]),
    );
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        ttsEnabled: true,
        store: SubmissionAttemptStore(requestIdFactory: () => 'once'),
        replyFactory: () => reply,
        loadMedia: (_, _) async => '/tmp/reply.wav',
        createPlayer: () => player,
        onTtsChanged: tts.add,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pumpAndSettle();
    expect(player.playing, isTrue, reason: '默认开启自动播报');
    expect(
      find.byKey(const ValueKey('hands-free-skip-tts-once')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('hands-free-skip-tts-once')));
    await tester.pumpAndSettle();
    expect(player.playing, isFalse, reason: '本次不播报要立刻停，已经开播也一样');
    expect(tts, isEmpty, reason: '“本次”不能改写保存的偏好');
    expect(find.textContaining('本次不自动播报'), findsWidgets);
    expect(
      find.byKey(const ValueKey('hands-free-skip-tts-once')),
      findsNothing,
      reason: '已经撤掉这一轮，按钮不该继续承诺还能撤',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('可以回看并切回之前的回复', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const replies = [
      QuickCaptureVoiceReplyResult(
        text: '第一条回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
        groupId: 'g1',
        turnId: 't1',
      ),
      QuickCaptureVoiceReplyResult(
        text: '第二条回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
        groupId: 'g1',
        turnId: 't2',
      ),
    ];
    var requests = 0;
    var served = 0;
    await tester.pumpWidget(
      build(
        initialText: '第一问',
        autoStartVoice: false,
        store: SubmissionAttemptStore(
          requestIdFactory: () => 'history-${requests++}',
        ),
        replyFactory: () => _FakeVoiceReply(replies[served++]),
        loadTurns: turnsOf(replies, const ['第一问', '第二问'], count: () => served),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pumpAndSettle();
    await ensureDetails(tester);
    await tester.pumpAndSettle();
    expect(find.text('第一条回复正文'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('hands-free-reply-history')),
      findsNothing,
      reason: 'group 里只有这一轮时没有可回看的内容',
    );
    await tester.enterText(find.byKey(const ValueKey('overlay-input')), '第二问');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pumpAndSettle();
    expect(find.text('第二条回复正文'), findsOneWidget);
    final history = find.byKey(const ValueKey('hands-free-reply-history'));
    expect(history, findsOneWidget);
    expect(find.text('更早的对话（1）'), findsOneWidget);
    await tester.tap(history);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hands-free-reply-history-0')));
    await tester.pumpAndSettle();
    expect(
      find.text('第一条回复正文'),
      findsOneWidget,
      reason: '选中更早的回复后正文要切过去，才能重播它',
    );
    expect(find.text('第二条回复正文'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('读屏可用时播报发送与回复到达，不支持时不硬播', (tester) async {
    createVoice();
    final announcements = <String>[];
    tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<Object?>(
      SystemChannels.accessibility,
      (message) async {
        if (message is Map && message['type'] == 'announce') {
          final data = message['data'];
          if (data is Map) announcements.add('${data['message']}');
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger
          .setMockDecodedMessageHandler<Object?>(
            SystemChannels.accessibility,
            null,
          ),
    );
    Future<void> pumpWith({required bool supportsAnnounce}) async {
      tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(supportsAnnounce: supportsAnnounce);
      final reply = _FakeVoiceReply(
        const QuickCaptureVoiceReplyResult(
          text: '回复正文',
          audio: [],
          ttsStatus: QuickCaptureTtsStatus.disabled,
        ),
      );
      await tester.pumpWidget(
        build(
          initialText: '问题',
          autoStartVoice: false,
          store: SubmissionAttemptStore(requestIdFactory: () => 'announce'),
          replyFactory: () => reply,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }

    // 平台不说话时不硬播：Android 的 announcement 会打断读屏队列。
    await pumpWith(supportsAnnounce: false);
    expect(announcements, isEmpty);
    await pumpWith(supportsAnnounce: true);
    expect(announcements, contains('已发送，正在等待回复'));
    expect(announcements, contains('回复已到达'));
    tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue();
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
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
    expect(find.text('完整回复'), findsOneWidget);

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

  testWidgets('文字模式展示当前操作与失败项，正文完成时折叠', (tester) async {
    createVoice();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(text: '答案', audio: []),
    )..pending = Completer();
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        store: SubmissionAttemptStore(requestIdFactory: () => 'progress'),
        replyFactory: () => reply,
      ),
    );
    await pumpFrames(tester);
    // 工具步骤明细属于文字模式（语音模式只留主状态与一行摘要，§11.46）。
    await tester.tap(find.byKey(const ValueKey('hands-free-mode-toggle')));
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    const read = (
      action: ReplyAction.read,
      state: ReplyActionState.completed,
      count: 3,
    );
    const failed = (
      action: ReplyAction.command,
      state: ReplyActionState.failed,
      count: 1,
    );
    reply.steps!([
      read,
      failed,
      (action: ReplyAction.search, state: ReplyActionState.running, count: 1),
    ]);
    reply.progress!(QuickCaptureReplyTask.thinkingStatus);
    await pumpFrames(tester);
    expect(find.text('正在搜索内容…'), findsOneWidget);
    reply.progress!(QuickCaptureReplyTask.pendingStatus);
    await pumpFrames(tester);
    expect(find.text(QuickCaptureReplyTask.pendingStatus), findsOneWidget);
    reply.progress!(QuickCaptureReplyTask.executingStatus);
    await pumpFrames(tester);
    expect(find.text('阅读文件 × 3 · 已完成'), findsOneWidget);
    expect(find.textContaining('5 次操作 · 1 次失败'), findsOneWidget);
    final toggle = find.byKey(const ValueKey('hands-free-activity-toggle'));
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await pumpFrames(tester);
    expect(find.text('搜索内容 · 进行中'), findsOneWidget);
    reply.steps!([
      read,
      failed,
      (action: ReplyAction.search, state: ReplyActionState.completed, count: 1),
    ]);
    reply.replyText!('答案');
    reply.progress!('正在等待语音回复…');
    await pumpFrames(tester);
    expect(find.text('执行命令 · 失败'), findsNothing);
    expect(find.text('正在等待语音回复…'), findsOneWidget);
    expect(find.byKey(const ValueKey('hands-free-reply-text')), findsOneWidget);
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await pumpFrames(tester);
    expect(find.text('执行命令 · 失败'), findsOneWidget);
    reply.pending!.complete(reply.result);
    await pumpFrames(tester);
    expect(find.textContaining('5 次操作'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('回复等待超时后收尾并恢复采集，不把用户锁在转圈里', (tester) async {
    createVoice();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(text: '', audio: []),
    )..pending = Completer();
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        store: SubmissionAttemptStore(requestIdFactory: () => 'timeout'),
        replyFactory: () => reply,
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('hands-free-thinking')),
      findsOneWidget,
      reason: '等待反馈长在对话流里助手那一侧，而不是页面底部一条进度条',
    );
    // 服务端不返回：看门狗到点必须收尾，免手用户没有别的自救途径。
    await tester.pump(const Duration(seconds: 91));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hands-free-thinking')), findsNothing);
    expect(find.textContaining('等待回复超时'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('hands-free-stop-waiting')),
      findsNothing,
      reason: '等待已经结束，不该继续提供“停止等待”',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('免手诊断只记类别，不记草稿与回复正文', (tester) async {
    createVoice();
    SpbLog.clearRecentLogs();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(
        text: '回复里的秘密内容-xyz',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    );
    await tester.pumpWidget(
      build(
        initialText: '草稿里的秘密内容-abc',
        autoStartVoice: false,
        ttsEnabled: true,
        store: SubmissionAttemptStore(requestIdFactory: () => 'diag'),
        replyFactory: () => reply,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pumpAndSettle();
    final messages = SpbLog.recentLogs.map((r) => r.message).toList();
    expect(messages, contains('免手 已投递'));
    expect(messages, contains('免手 等待回复'));
    expect(messages, contains('免手 回复完成'));
    final leaked = SpbLog.recentLogs.where(
      (r) =>
          r.message.contains('秘密内容') ||
          r.fields.values.any((value) => '$value'.contains('秘密内容')),
    );
    expect(leaked, isEmpty, reason: '诊断日志会被导出贴进 issue，不能带上草稿或回复正文');
    SpbLog.clearRecentLogs();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  Future<NavigatorState?> losePage(WidgetTester tester, String how) async {
    NavigatorState? navigator;
    if (how == '覆盖') {
      navigator = Navigator.of(tester.element(find.byType(AssistantPage)));
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(builder: (_) => const Scaffold(body: Text('其他页面'))),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    } else if (how == '关闭') {
      await tester.pumpWidget(const SizedBox.shrink());
    } else {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pump();
      }
    }
    await pumpFrames(tester);
    return navigator;
  }

  Future<void> returnPage(
    WidgetTester tester,
    String how,
    NavigatorState? navigator,
  ) async {
    if (how == '覆盖') {
      navigator!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    } else if (how == '后台') {
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pump();
      }
    }
    await pumpFrames(tester);
  }

  for (final how in ['后台', '覆盖', '关闭']) {
    testWidgets('$how 期间亮屏开启才完成，也应串行释放；返回按入口决定是否重开麦', (tester) async {
      createVoice();
      final enabling = Completer<void>();
      final screen = _FakeScreenAwake()..enabling = enabling;
      await tester.pumpWidget(build(initialText: '保留正文', screenAwake: screen));
      await pumpFrames(tester);
      expect(voice.continuousMode, isTrue);
      expect(screen.values, [true]);
      final starts = source.starts;
      if (how == '后台') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await pumpFrames(tester);
        expect(voice.continuousMode, isTrue, reason: '权限弹窗不收回采集');
        expect(screen.values, [true]);
      }
      final navigator = await losePage(tester, how);
      expect(voice.continuousMode, isFalse);
      enabling.complete();
      await pumpFrames(tester);
      expect(screen.values, [true, false]);
      expect(screen.enabled, isFalse);
      await returnPage(tester, how, navigator);
      if (how == '后台') {
        expect(voice.continuousMode, isTrue, reason: '助手页回前台自动恢复监听（§11.30）');
        expect(source.starts, starts + 1, reason: '后台收回采集后回前台重新开麦');
        expect(screen.enabled, isTrue, reason: '回到前台继续免手流程时重新保持亮屏');
      } else {
        expect(voice.continuousMode, isFalse);
        expect(source.starts, starts, reason: '覆盖/关闭后返回页面不能重新开麦');
      }
      if (how != '关闭') expect(draftText(tester), '保留正文');
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpFrames(tester);
      expect(screen.enabled, isFalse);
    });

    testWidgets('$how 后迟到的 TTS 成功及进度不能恢复播放器', (tester) async {
      createVoice();
      final pending = Completer<QuickCaptureVoiceReplyResult>();
      final reply = _FakeVoiceReply(
        const QuickCaptureVoiceReplyResult(text: '回复', audio: []),
      )..pending = pending;
      var players = 0;
      await tester.pumpWidget(
        build(
          initialText: '问题',
          autoStartVoice: false,
          ttsEnabled: true,
          store: SubmissionAttemptStore(requestIdFactory: () => 'late-reply'),
          replyFactory: () => reply,
          loadMedia: (_, _) async => '/tmp/reply.wav',
          createPlayer: () {
            players++;
            return _Player();
          },
        ),
      );
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await pumpFrames(tester);
      expect(reply.runs, 1);
      final navigator = await losePage(tester, how);
      expect(reply.disposed, isTrue);
      await returnPage(tester, how, navigator);
      reply.progress?.call('迟到的进度');
      reply.replyText?.call('迟到回复正文');
      pending.complete(
        QuickCaptureVoiceReplyResult(text: '迟到回复', audio: [_audioFile()]),
      );
      await pumpFrames(tester);
      expect(players, 0);
      expect(find.text('迟到的进度'), findsNothing);
      expect(find.text('迟到回复正文'), findsNothing);
      expect(find.text('迟到回复'), findsNothing);
      expect(
        find.byKey(const ValueKey('hands-free-voice-reply-player')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpFrames(tester);
      // 调试变量必须在用例体内复位：框架在 body 结束后先校验、再跑 tearDown。
      debugDefaultTargetPlatformOverride = null;
    });

    for (final delayed in [true, false]) {
      testWidgets('$how 时${delayed ? '下载尚未完成' : '正在播放'}，释放播放器且返回不自动出声', (
        tester,
      ) async {
        createVoice();
        await tester.binding.setSurfaceSize(const Size(1000, 1400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final download = Completer<String?>();
        final player = _Player();
        final reply = _FakeVoiceReply(
          QuickCaptureVoiceReplyResult(text: '回复', audio: [_audioFile()]),
        );
        await tester.pumpWidget(
          build(
            initialText: '问题',
            autoStartVoice: false,
            ttsEnabled: true,
            store: SubmissionAttemptStore(
              requestIdFactory: () => 'reply-media',
            ),
            replyFactory: () => reply,
            loadMedia: (_, _) async =>
                delayed ? download.future : '/tmp/reply.wav',
            createPlayer: () => player,
          ),
        );
        await pumpFrames(tester);
        await tester.tap(find.byKey(const ValueKey('overlay-submit')));
        await pumpFrames(tester);
        expect(
          find.byKey(const ValueKey('hands-free-voice-reply-player')),
          findsOneWidget,
        );
        expect(player.opened.length, delayed ? 0 : 1);
        if (how == '后台' && !delayed) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          await pumpFrames(tester);
          expect(player.playing, isTrue, reason: '免手宿主的 inactive 不撤回正在播放的回复');
        }
        final navigator = await losePage(tester, how);
        expect(player.closed, isTrue);
        expect(player.playing, isFalse);
        await returnPage(tester, how, navigator);
        if (delayed) download.complete('/tmp/reply.wav');
        await pumpFrames(tester);
        expect(player.opened.length, delayed ? 0 : 1);
        expect(player.playing, isFalse);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpFrames(tester);
      });
    }
  }

  testWidgets('助手页暂停或结束听写后，后台回前台不擅自重新开麦', (tester) async {
    for (final stop in ['暂停', '结束']) {
      createVoice();
      await tester.pumpWidget(build(initialText: '保留正文'));
      await pumpFrames(tester);
      expect(voice.continuousMode, isTrue);
      if (stop == '暂停') {
        await tester.tap(
          find.byKey(const ValueKey('overlay-continuous-voice')),
        );
        await pumpFrames(tester);
        expect(voice.continuousIdle, isTrue);
      } else {
        await endCapture(tester);
        await pumpFrames(tester);
        expect(voice.continuousMode, isFalse);
      }
      final starts = source.starts;
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pump();
      }
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pump();
      }
      await pumpFrames(tester);
      expect(voice.continuousMode, isFalse, reason: '$stop 听写后回前台不能替用户重新开麦');
      expect(source.starts, starts);
      expect(draftText(tester), '保留正文');
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpFrames(tester);
    }
  });

  testWidgets('上传期间后台再回前台，旧 canEnqueue 永久失效且迟到成功不播报/关页', (tester) async {
    createVoice();
    final pending = submit.pending = Completer<QuickCaptureEnqueueResult>();
    var replies = 0;
    var closed = false;
    await tester.pumpWidget(
      build(
        initialText: '待上传正文',
        autoStartVoice: false,
        ttsEnabled: true,
        store: SubmissionAttemptStore(requestIdFactory: () => 'upload'),
        replyFactory: () {
          replies++;
          return _FakeVoiceReply(
            const QuickCaptureVoiceReplyResult(text: '', audio: []),
          );
        },
        onClose: () => closed = true,
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    final check = submit.checkEnqueue!;
    expect(check(), isTrue);
    await losePage(tester, '后台');
    expect(check(), isFalse);
    await returnPage(tester, '后台', null);
    expect(check(), isFalse, reason: '旧提交不能在恢复后重新获得 enqueue 资格');
    pending.complete(const QuickCaptureEnqueueResult(delivered: true));
    await pumpFrames(tester);
    expect(replies, 0);
    expect(closed, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('切换账号时回收已取得的旧音频，迟到下载不能绑定新账号', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var account = 'u';
    final download = Completer<String?>();
    final player = _Player();
    final reply = _FakeVoiceReply(
      QuickCaptureVoiceReplyResult(text: '回复', audio: [_audioFile()]),
    );
    final store = SubmissionAttemptStore(
      requestIdFactory: () => 'account-reply',
    );
    Widget page() => build(
      initialText: '问题',
      autoStartVoice: false,
      ttsEnabled: true,
      store: store,
      replyFactory: () => reply,
      account: () => account,
      loadMedia: (_, _) => download.future,
      createPlayer: () => player,
    );
    await tester.pumpWidget(page());
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('hands-free-voice-reply-player')),
      findsOneWidget,
    );
    account = 'other';
    await tester.pumpWidget(page());
    await pumpFrames(tester);
    expect(reply.disposed, isTrue);
    expect(player.closed, isTrue);
    download.complete('/tmp/reply.wav');
    await pumpFrames(tester);
    expect(player.opened, isEmpty);
    expect(
      find.byKey(const ValueKey('hands-free-voice-reply-player')),
      findsNothing,
    );
    account = 'u';
    await tester.pumpWidget(page());
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('hands-free-voice-reply-player')),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  for (final entry in {
    QuickCaptureTtsStatus.disabled: '该群未开启语音回复',
    QuickCaptureTtsStatus.failed: '语音合成失败',
    QuickCaptureTtsStatus.partial: '仅部分语音可用',
    QuickCaptureTtsStatus.timedOut: '等待语音超时',
  }.entries) {
    testWidgets('${entry.key} 正文留页可读，不抢用户新草稿和附件失败警告', (tester) async {
      createVoice();
      await tester.binding.setSurfaceSize(const Size(1000, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final pending = Completer<QuickCaptureVoiceReplyResult>();
      final reply = _FakeVoiceReply(
        const QuickCaptureVoiceReplyResult(text: '', audio: []),
      )..pending = pending;
      submit.pending = Completer<QuickCaptureEnqueueResult>()
        ..complete(
          const QuickCaptureEnqueueResult(
            delivered: true,
            failedUploads: [
              QuickCaptureFailedUpload(filename: '失败附件.txt', reason: '暂不可用'),
            ],
          ),
        );
      var closed = false;
      await tester.pumpWidget(
        build(
          initialText: '问题',
          autoStartVoice: false,
          ttsEnabled: true,
          store: SubmissionAttemptStore(requestIdFactory: () => 'status'),
          replyFactory: () => reply,
          onClose: () => closed = true,
        ),
      );
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await pumpFrames(tester);
      reply.replyText?.call('同请求的完整正文');
      await pumpFrames(tester);
      expect(find.text('同请求的完整正文'), findsOneWidget, reason: '不能等音频完成才显示正文');
      await tester.enterText(
        find.byKey(const ValueKey('overlay-input')),
        '用户的新草稿',
      );
      pending.complete(
        QuickCaptureVoiceReplyResult(
          text: '同请求的完整正文',
          audio: entry.key == QuickCaptureTtsStatus.partial
              ? [_audioFile()]
              : [],
          ttsStatus: entry.key,
        ),
      );
      await pumpFrames(tester);
      expect(closed, isFalse);
      expect(draftText(tester), '用户的新草稿');
      expect(find.textContaining(entry.value), findsOneWidget);
      expect(find.textContaining('失败附件.txt'), findsWidgets);
      expect(submit.calls, ['问题']);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpFrames(tester);
      // 调试变量必须在用例体内复位：框架在 body 结束后先校验、再跑 tearDown。
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('自动播放关闭仍等待正文与音频、原页显示，开启开关不追认本次播放', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var players = 0;
    var closed = false;
    final reply = _FakeVoiceReply(
      QuickCaptureVoiceReplyResult(
        text: '静默回复正文',
        audio: [_audioFile()],
        ttsStatus: QuickCaptureTtsStatus.completed,
      ),
    );
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        store: SubmissionAttemptStore(requestIdFactory: () => 'silent'),
        replyFactory: () => reply,
        onClose: () => closed = true,
        loadMedia: (_, _) async => '/tmp/reply.wav',
        createPlayer: () {
          players++;
          return _Player();
        },
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(reply.runs, 1);
    expect(closed, isFalse);
    expect(find.text('静默回复正文'), findsOneWidget);
    expect(find.textContaining('本次不会自动播报'), findsOneWidget);
    expect(players, 0);
    await tester.pumpWidget(
      build(
        autoStartVoice: false,
        ttsEnabled: true,
        replyFactory: () => reply,
        loadMedia: (_, _) async => '/tmp/reply.wav',
        createPlayer: () {
          players++;
          return _Player();
        },
      ),
    );
    await pumpFrames(tester);
    expect(players, 0, reason: '开关只授权之后的新回复');
  });

  testWidgets('等待中关闭再开启自动播报，迟到音频只保存，正文仍更新', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pending = Completer<QuickCaptureVoiceReplyResult>();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(text: '', audio: []),
    )..pending = pending;
    var players = 0;
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        ttsEnabled: true,
        store: SubmissionAttemptStore(requestIdFactory: () => 'disable'),
        replyFactory: () => reply,
        loadMedia: (_, _) async => '/tmp/reply.wav',
        createPlayer: () {
          players++;
          return _Player();
        },
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    reply.replyText?.call('先到的正文');
    await pumpFrames(tester);
    for (final enabled in [false, true]) {
      await tester.pumpWidget(
        build(
          autoStartVoice: false,
          ttsEnabled: enabled,
          replyFactory: () => reply,
          loadMedia: (_, _) async => '/tmp/reply.wav',
          createPlayer: () {
            players++;
            return _Player();
          },
        ),
      );
      await pumpFrames(tester);
    }
    pending.complete(
      QuickCaptureVoiceReplyResult(
        text: '先到的正文',
        audio: [_audioFile()],
        ttsStatus: QuickCaptureTtsStatus.completed,
      ),
    );
    await pumpFrames(tester);
    expect(players, 0);
    expect(reply.disposed, isFalse, reason: '改偏好只撤销自动出声资格，仍收集可用结果');
    expect(find.text('先到的正文'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('hands-free-reply-audio-available')),
      findsOneWidget,
    );
  });

  for (final delayed in [false, true]) {
    testWidgets('关闭自动播报停止${delayed ? '在途下载' : '当前播放'}，保留已得到正文和音频', (
      tester,
    ) async {
      createVoice();
      await tester.binding.setSurfaceSize(const Size(1000, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final download = Completer<String?>();
      final player = _Player();
      final reply = _FakeVoiceReply(
        QuickCaptureVoiceReplyResult(
          text: '保留的正文',
          audio: [_audioFile()],
          ttsStatus: QuickCaptureTtsStatus.completed,
        ),
      );
      await tester.pumpWidget(
        build(
          initialText: '问题',
          autoStartVoice: false,
          ttsEnabled: true,
          store: SubmissionAttemptStore(requestIdFactory: () => 'playing'),
          replyFactory: () => reply,
          loadMedia: (_, _) async =>
              delayed ? download.future : '/tmp/reply.wav',
          createPlayer: () => player,
        ),
      );
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await pumpFrames(tester);
      expect(player.playing, !delayed);
      await tester.pumpWidget(
        build(
          autoStartVoice: false,
          ttsEnabled: false,
          replyFactory: () => reply,
          loadMedia: (_, _) async =>
              delayed ? download.future : '/tmp/reply.wav',
          createPlayer: () => player,
        ),
      );
      await pumpFrames(tester);
      if (delayed) download.complete('/tmp/reply.wav');
      await pumpFrames(tester);
      expect(player.closed, isTrue);
      expect(player.playing, isFalse);
      expect(find.textContaining('正在自动播报'), findsNothing);
      expect(player.opened.length, delayed ? 0 : 1);
      expect(find.text('保留的正文'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('hands-free-reply-audio-available')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('hands-free-voice-reply-player')),
        findsNothing,
      );
    });
  }

  testWidgets('停止等待只撤本地资格，保留正文，迟到回调不改稿或播放，换号清理已保留正文', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var account = 'u';
    var players = 0;
    final pending = Completer<QuickCaptureVoiceReplyResult>();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(text: '', audio: []),
    )..pending = pending;
    final store = SubmissionAttemptStore(requestIdFactory: () => 'stop');
    Widget page() => build(
      initialText: '问题',
      autoStartVoice: false,
      ttsEnabled: true,
      account: () => account,
      store: store,
      replyFactory: () => reply,
      loadMedia: (_, _) async => '/tmp/reply.wav',
      createPlayer: () {
        players++;
        return _Player();
      },
    );
    await tester.pumpWidget(page());
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    reply.replyText?.call('已取得正文');
    await pumpFrames(tester);
    await tester.enterText(
      find.byKey(const ValueKey('overlay-input')),
      '下一条草稿',
    );
    await tester.tap(find.byKey(const ValueKey('hands-free-stop-waiting')));
    await pumpFrames(tester);
    expect(
      tester
          .widget<AssistantAvatar>(
            find.byKey(const ValueKey('hands-free-agent-avatar')),
          )
          .reaction
          ?.type,
      AssistantAvatarReactionType.cancel,
      reason: '停止等待/说“算了”后头像应给一次短反应',
    );
    expect(reply.disposed, isTrue);
    expect(find.text('已取得正文'), findsOneWidget);
    expect(find.textContaining('已停止本地等待'), findsOneWidget);
    reply.replyText?.call('迟到正文');
    reply.progress?.call('迟到进度');
    pending.complete(
      QuickCaptureVoiceReplyResult(text: '迟到正文', audio: [_audioFile()]),
    );
    await pumpFrames(tester);
    expect(find.text('迟到正文'), findsNothing);
    expect(find.text('迟到进度'), findsNothing);
    expect(draftText(tester), '下一条草稿');
    expect(submit.calls, ['问题']);
    expect(players, 0);
    account = 'other';
    await tester.pumpWidget(page());
    await pumpFrames(tester);
    expect(find.text('已取得正文'), findsNothing);
  });

  testWidgets('新发送使旧等待的正文和音频回调失效', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final old = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(text: '', audio: []),
    )..pending = Completer<QuickCaptureVoiceReplyResult>();
    final next = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(
        text: '新回复',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    );
    var n = 0;
    await tester.pumpWidget(
      build(
        initialText: '旧问题',
        autoStartVoice: false,
        store: SubmissionAttemptStore(requestIdFactory: () => 'request-${n++}'),
        replyFactory: () => old.runs == 0 ? old : next,
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    await tester.enterText(find.byKey(const ValueKey('overlay-input')), '新问题');
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(old.disposed, isTrue);
    old.replyText?.call('旧回复');
    old.pending!.complete(
      const QuickCaptureVoiceReplyResult(text: '旧回复', audio: []),
    );
    await pumpFrames(tester);
    expect(find.text('新回复'), findsOneWidget);
    expect(find.text('旧回复'), findsNothing);
    expect(submit.calls, ['旧问题', '新问题']);
  });

  testWidgets('关闭自动播报仍可按钮/语音重复重播两段，从首段零位开始且不改稿、不请求 Jev', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final first = AgentFileItem(
      id: 'first',
      createdAt: DateTime.utc(2026),
      relativePath: 'reports/tts/t/speech_t_1.mp3',
      fileName: 'speech_t_1.mp3',
      displayName: '第一段',
      action: 'created',
      ufsFileId: 'f1',
      ttsKind: TtsStreamKind.reply,
    );
    final second = AgentFileItem(
      id: 'second',
      createdAt: DateTime.utc(2026),
      relativePath: 'reports/tts/t/speech_t_2.mp3',
      fileName: 'speech_t_2.mp3',
      displayName: '第二段',
      action: 'created',
      ufsFileId: 'f2',
      ttsKind: TtsStreamKind.reply,
    );
    final players = <_Player>[];
    final reply = _FakeVoiceReply(
      QuickCaptureVoiceReplyResult(
        text: '两段回复正文',
        audio: [first, second],
        ttsStatus: QuickCaptureTtsStatus.completed,
      ),
    );
    final wake = HandsFreeWakeIntent();
    addTearDown(wake.dispose);
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        wakeIntent: wake,
        store: SubmissionAttemptStore(requestIdFactory: () => 'replay'),
        replyFactory: () => reply,
        loadMedia: (f, _) async => f.fileName,
        createPlayer: () {
          final p = _Player();
          players.add(p);
          return p;
        },
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(players, isEmpty);
    await tester.enterText(
      find.byKey(const ValueKey('overlay-input')),
      '保留的新草稿',
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('hands-free-replay-reply')));
    await pumpFrames(tester);
    final player = players.single;
    expect(player.opened, ['speech_t_1.mp3']);
    player.finish();
    await pumpFrames(tester);
    expect(player.opened.last, 'speech_t_2.mp3');
    player.position = const Duration(seconds: 7);
    await tester.tap(find.byKey(const ValueKey('hands-free-replay-reply')));
    await pumpFrames(tester);
    expect(player.opened.last, 'speech_t_1.mp3');
    expect(player.position, Duration.zero);
    expect(draftText(tester), '保留的新草稿');
    // 宿主再唤醒不能清掉最近音频；接管已有转写，重播指令不交给 Jev。
    voice
      ..phase = VoiceActivationPhase.transcribing
      ..notifyListeners();
    wake.request();
    await pumpFrames(tester);
    await speak(tester, '重新播放刚刚的回复');
    expect(players.last.opened.last, 'speech_t_1.mp3');
    final count = players.length;
    players.last.finish();
    await pumpFrames(tester);
    expect(players.last.opened.last, 'speech_t_2.mp3');
    // 半双工在最后一段完成并恢复采集后才能听见下一条重播命令。
    players.last.finish();
    await pumpFrames(tester);
    await speak(tester, '再读一遍刚才的回答');
    expect(players.last.opened.last, 'speech_t_1.mp3');
    expect(players.length, greaterThan(count));
    expect(players.last.position, Duration.zero);
    expect(draftText(tester), '保留的新草稿');
    expect(decide.calls, 0);
    expect(reply.runs, 1);
    expect(submit.calls, ['问题']);
    expect(
      tester
          .widget<AssistantPage>(find.byType(AssistantPage))
          .handsFreeTtsEnabled,
      isFalse,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
    expect(players.every((p) => p.closed), isTrue);
  });

  testWidgets('没有音频时不渲染重播按钮；语音请求给出提示且不改稿', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 1500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(build(initialText: '原稿'));
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('hands-free-replay-reply')),
      findsNothing,
      reason: '没有可重播的语音时不该摆一个点了只会说「没有」的按钮',
    );
    await speak(tester, '再读一遍刚才的回答');
    expect(find.textContaining('当前没有可重播的回复语音'), findsOneWidget);
    expect(draftText(tester), '原稿');
    expect(decide.calls, 0);
    expect(submit.calls, isEmpty);
  });

  testWidgets('明确重播遇到音频不可用只展示失败，保留正文草稿，不重新合成或发送', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final player = _Player();
    final reply = _FakeVoiceReply(
      QuickCaptureVoiceReplyResult(
        text: '正文还在',
        audio: [_audioFile()],
        ttsStatus: QuickCaptureTtsStatus.completed,
      ),
    );
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        store: SubmissionAttemptStore(requestIdFactory: () => 'unavailable'),
        replyFactory: () => reply,
        loadMedia: (_, _) async => null,
        createPlayer: () => player,
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    await tester.enterText(find.byKey(const ValueKey('overlay-input')), '原稿');
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('hands-free-replay-reply')));
    await pumpFrames(tester);
    expect(find.textContaining('播放失败；回复已保留'), findsOneWidget);
    expect(find.text('开始听'), findsOneWidget);
    expect(captureToggle(tester).onPressed, isNotNull);
    expect(find.text('正文还在'), findsOneWidget);
    expect(draftText(tester), '原稿');
    expect(player.opened, isEmpty);
    expect(reply.runs, 1);
    expect(submit.calls, ['问题']);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('普通输入页里的重播短语按正文处理，不全局劫持', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(initialText: '原稿', autoStartVoice: false, handsFree: false),
    );
    await pumpFrames(tester);
    await speak(tester, '重新播放刚刚的回复');
    expect(draftText(tester), contains('重新播放刚刚的回复'));
    expect(find.byKey(const ValueKey('hands-free-replay-reply')), findsNothing);
    expect(submit.calls, isEmpty);
  });

  testWidgets('长期播报偏好只在设置页提供，助手页不显示开关和说明', (tester) async {
    createVoice();
    bool? saved;
    await tester.pumpWidget(
      build(autoStartVoice: false, onTtsChanged: (value) => saved = value),
    );
    await tester.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('hands-free-tts'));
    expect(toggle, findsNothing);
    expect(find.textContaining('发送后自动播报回复'), findsNothing);
    expect(saved, isNull);
  });

  testWidgets('在听时提交：等回复期间不关麦，只跑口令', (tester) async {
    createVoice();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(
        text: '回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    )..pending = Completer();
    await tester.pumpWidget(
      build(
        initialText: '问题',
        store: SubmissionAttemptStore(requestIdFactory: () => 'always-on'),
        replyFactory: () => reply,
      ),
    );
    await pumpFrames(tester);
    expect(voice.monitoringReply, isFalse);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    // 全程监听（§11.30）：提交不关麦，而是切成只跑离线口令的监听。
    expect(voice.monitoringReply, isTrue);
    expect(voice.continuousMode, isFalse, reason: '不是在听写，只在听口令');
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('hands-free-status'))).data,
      '正在思考',
    );
    expect(statusIcon(tester), Icons.mic, reason: '麦克风开着就不能挂 mic_off');
  });

  testWidgets('提交前已结束听写：本轮不替用户开麦', (tester) async {
    createVoice();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(
        text: '回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    )..pending = Completer();
    await tester.pumpWidget(
      build(
        initialText: '问题',
        store: SubmissionAttemptStore(requestIdFactory: () => 'no-mic'),
        replyFactory: () => reply,
      ),
    );
    await pumpFrames(tester);
    await endCapture(tester);
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(voice.monitoringReply, isFalse);
    expect(find.text('麦克风未开启'), findsOneWidget);
    expect(find.textContaining('只听口令'), findsNothing);
  });

  testWidgets('状态图标与色调随真实相位，错误不当正常态画', (tester) async {
    createVoice();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(
        text: '回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    )..pending = Completer();
    await tester.pumpWidget(
      build(
        initialText: '问题',
        store: SubmissionAttemptStore(requestIdFactory: () => 'icon'),
        replyFactory: () => reply,
      ),
    );
    await pumpFrames(tester);
    expect(statusIcon(tester), Icons.mic, reason: '进页就在听');
    voice
      ..phase = VoiceActivationPhase.error
      ..error = '麦克风被其他应用占用';
    voice.notifyListeners();
    await pumpFrames(tester);
    expect(find.text('麦克风被其他应用占用'), findsOneWidget);
    expect(statusIcon(tester), Icons.error_outline);
    final scheme = Theme.of(
      tester.element(find.byKey(const ValueKey('hands-free-status'))),
    ).colorScheme;
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('hands-free-status')))
          .style
          ?.color,
      scheme.error,
    );
    voice
      ..phase = VoiceActivationPhase.off
      ..error = null;
    voice.notifyListeners();
    await pumpFrames(tester);
    await endCapture(tester);
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(voice.monitoringReply, isFalse);
    expect(find.text('麦克风未开启'), findsOneWidget);
    expect(statusIcon(tester), Icons.mic_off, reason: '麦克风已暂停就不能挂声波图标');
    for (final phase in [
      QuickCaptureReplyTask.thinkingStatus,
      QuickCaptureReplyTask.executingStatus,
    ]) {
      reply.progress!(phase);
      await pumpFrames(tester);
      expect(find.text(phase), findsOneWidget);
      expect(tester.widget<Text>(find.text(phase)).maxLines, 1);
    }
  });

  testWidgets('回复正文用可读正文字号，状态变化有 liveRegion 播报', (tester) async {
    createVoice();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(
        text: '回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    );
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        store: SubmissionAttemptStore(requestIdFactory: () => 'font'),
        replyFactory: () => reply,
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    final body = tester.widget<AssistantMessageBubble>(
      find.byKey(const ValueKey('hands-free-reply-text')),
    );
    expect(
      body.textStyle?.fontSize,
      greaterThanOrEqualTo(16),
      reason: '免手场景下回复正文保持可读正文字号，不靠字号层级压过状态',
    );
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('hands-free-reply-text'))).dy,
      lessThan(
        tester.getTopLeft(find.byKey(const ValueKey('overlay-input'))).dy,
      ),
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.liveRegion == true,
      ),
      findsWidgets,
    );
  });

  testWidgets('语音追加保留用户光标，不甩到末尾', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(initialText: '第一句。第二句。', autoStartVoice: false),
    );
    await pumpFrames(tester);
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('overlay-input')),
    );
    final controller = field.controller!;
    await tester.tap(find.byKey(const ValueKey('overlay-input')));
    await pumpFrames(tester);
    expect(field.focusNode!.hasFocus, isTrue);
    // 用户正把光标停在句中手改，此时语音结果到达。
    controller.selection = const TextSelection.collapsed(offset: 4);
    await tester.pump();
    await speak(tester, '补充一句');
    expect(controller.text, '第一句。第二句。\n补充一句');
    expect(
      controller.selection.baseOffset,
      4,
      reason: '句中编辑时追加语音不能把光标甩到末尾，否则下一次输入会落错位置',
    );
  });

  testWidgets('长错误提示可以展开看完整内容', (tester) async {
    createVoice();
    submit.failure = const HttpError(
      503,
      '服务端暂时不可用，附件「季度复盘报告-最终版.pdf」上传失败，'
      '请稍后重试，或先移除附件再发送这句话。',
    );
    await tester.pumpWidget(build(initialText: '问题', autoStartVoice: false));
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('hands-free-feedback')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('hands-free-feedback-detail')),
      findsOneWidget,
      reason: '三行放不下的失败原因必须能展开，免手页不允许用户凑近看',
    );
    await tester.tap(find.byKey(const ValueKey('hands-free-feedback-detail')));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('feedback-detail-full')), findsOneWidget);
    expect(
      tester
          .widget<SelectableText>(
            find.byKey(const ValueKey('feedback-detail-full')),
          )
          .data,
      contains('季度复盘报告-最终版.pdf'),
    );
    await tester.tap(find.byKey(const ValueKey('feedback-detail-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('feedback-detail-dialog')), findsNothing);
  });

  testWidgets('桌面提示音用 alert，移动端系统不支持 alert 时退回 click', (tester) async {
    createVoice();
    final sounds = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemSound.play') sounds.add('${call.arguments}');
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    Future<void> flush() =>
        tester.runAsync(() => Future<void>.delayed(Duration.zero));
    Future<void> runWith(TargetPlatform platform) async {
      debugDefaultTargetPlatformOverride = platform;
      final reply = _FakeVoiceReply(
        const QuickCaptureVoiceReplyResult(
          text: '回复正文',
          audio: [],
          ttsStatus: QuickCaptureTtsStatus.disabled,
        ),
      )..pending = Completer();
      await tester.pumpWidget(
        build(
          initialText: '问题',
          autoStartVoice: false,
          store: SubmissionAttemptStore(requestIdFactory: () => 'sound'),
          replyFactory: () => reply,
        ),
      );
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await pumpFrames(tester);
      await flush();
      reply.pending!.complete(
        const QuickCaptureVoiceReplyResult(
          text: '回复正文',
          audio: [],
          ttsStatus: QuickCaptureTtsStatus.disabled,
        ),
      );
      await pumpFrames(tester);
      await flush();
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpFrames(tester);
      // 调试变量必须在用例体内复位：框架在 body 结束后先校验、再跑 tearDown。
      debugDefaultTargetPlatformOverride = null;
    }

    await runWith(TargetPlatform.android);
    expect(
      sounds,
      everyElement(endsWith('SystemSoundType.click')),
      reason: 'Android/iOS 会静默忽略 alert，退回 click 才有声音',
    );
    sounds.clear();
    await runWith(TargetPlatform.linux);
    expect(sounds, contains('SystemSoundType.click'));
    expect(
      sounds,
      contains('SystemSoundType.alert'),
      reason: '桌面支持 alert，回复到达要能听出与提交不同的提示',
    );
  });

  testWidgets('没有转写时不渲染空的「刚听到：」', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('hands-free-heard')), findsNothing);
    voice
      ..phase = VoiceActivationPhase.recording
      ..notifyListeners();
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('hands-free-heard')), findsNothing);
    _deliverTranscript(voice, '明天下午三点开会');
    await pumpFrames(tester);
    expect(find.text('刚听到：明天下午三点开会'), findsOneWidget);
  });

  testWidgets('提交与回复到达各给一次触觉与系统提示音', (tester) async {
    createVoice();
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        calls.add(call.method);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    // 测试环境里 mock 通道的回调在真实 zone 执行，必须让出一次才能真正收到
    // 页面在异步回调里发出的平台调用。
    Future<void> flush() =>
        tester.runAsync(() => Future<void>.delayed(Duration.zero));
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(
        text: '回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    )..pending = Completer();
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        store: SubmissionAttemptStore(requestIdFactory: () => 'cue'),
        replyFactory: () => reply,
      ),
    );
    await pumpFrames(tester);
    calls.clear();
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    await flush();
    expect(calls, contains('HapticFeedback.vibrate'), reason: '提交成功要有触觉');
    expect(calls, contains('SystemSound.play'), reason: '提交成功要有提示音');
    calls.clear();
    reply.pending!.complete(
      const QuickCaptureVoiceReplyResult(
        text: '回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    );
    await pumpFrames(tester);
    await flush();
    expect(calls, contains('HapticFeedback.vibrate'), reason: '回复到达要有触觉');
    expect(calls, contains('SystemSound.play'), reason: '回复到达要有提示音');
  });

  testWidgets('状态提示语音默认关闭：同样的事件一句都不播', (tester) async {
    createVoice();
    final tts = _FakeSystemTts();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(
        text: '回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    )..pending = Completer();
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        store: SubmissionAttemptStore(requestIdFactory: () => 'status-off'),
        replyFactory: () => reply,
        systemTts: tts,
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    reply.pending!.complete(
      const QuickCaptureVoiceReplyResult(
        text: '回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    );
    await pumpFrames(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
    expect(tts.spoken, isEmpty, reason: '默认关闭时不能自己出声');
    expect(tts.stops, 0);
  });

  testWidgets('开启状态提示语音后只念固定文案，不朗读回复正文', (tester) async {
    createVoice();
    final tts = _FakeSystemTts();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(
        text: '这是回复正文，不能被念出来',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    )..pending = Completer();
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        statusTtsEnabled: true,
        systemTts: tts,
        store: SubmissionAttemptStore(requestIdFactory: () => 'status-on'),
        replyFactory: () => reply,
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(tts.spoken, ['已发送，正在等待回复']);
    reply.pending!.complete(
      const QuickCaptureVoiceReplyResult(
        text: '这是回复正文，不能被念出来',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    );
    await pumpFrames(tester);
    expect(tts.spoken, ['已发送，正在等待回复', '回复已到达']);
    expect(
      tts.spoken.any((line) => line.contains('回复正文')),
      isFalse,
      reason: '回复正文走服务端 TTS 产物，系统 TTS 只念固定提示',
    );
    // 页面关闭立刻停掉还在播的提示。
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
    expect(tts.stops, greaterThan(0));
  });

  testWidgets('重输时念「没听清，请再说一次」；外放窗口内的转写不写进草稿', (tester) async {
    createVoice();
    final tts = _FakeSystemTts();
    decide.intent = VoiceIntent.unknown;
    await tester.pumpWidget(
      build(initialText: '明天开会', statusTtsEnabled: true, systemTts: tts),
    );
    await pumpFrames(tester);
    await speak(tester, '刚才那个');
    expect(tts.spoken, ['没听清，请再说一次']);
    expect(
      tester
          .widget<AssistantAvatar>(
            find.byKey(const ValueKey('hands-free-agent-avatar')),
          )
          .reaction
          ?.type,
      AssistantAvatarReactionType.needsRepeat,
      reason: '进入重输时头像给一次需要重说的反应',
    );
    expect(draftText(tester), '明天开会');
    // 提示语音外放窗口里采到的句子是我们自己念的提示，不能写进草稿。
    _deliverTranscript(voice, '没听清，请再说一次');
    await pumpFrames(tester);
    expect(draftText(tester), '明天开会');
  });

  testWidgets('自动播报回复时到达提示不叠一句；关闭偏好后立即停掉在播的提示', (tester) async {
    createVoice();
    final tts = _FakeSystemTts();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(
        text: '回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    )..pending = Completer();
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        ttsEnabled: true,
        statusTtsEnabled: true,
        systemTts: tts,
        store: SubmissionAttemptStore(requestIdFactory: () => 'status-mixed'),
        replyFactory: () => reply,
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(tts.spoken, ['已发送，正在等待回复']);
    reply.pending!.complete(
      const QuickCaptureVoiceReplyResult(
        text: '回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    );
    await pumpFrames(tester);
    expect(
      tts.spoken,
      isNot(contains('回复已到达')),
      reason: '自动播报的回复语音本身就是到达信号，不再叠一句提示',
    );
    // 偏好关掉后，还在播的提示语音立刻停止。
    final stops = tts.stops;
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        ttsEnabled: true,
        statusTtsEnabled: false,
        systemTts: tts,
      ),
    );
    await pumpFrames(tester);
    expect(tts.stops, greaterThan(stops));
  });

  for (final phrase in ['发送。', '确认！', '确认发送']) {
    for (final enabled in [false, true]) {
      testWidgets('免手转写「$phrase」在本地消费，语音发送=$enabled', (tester) async {
        createVoice();
        await tester.pumpWidget(
          build(
            initialText: '原草稿',
            store: SubmissionAttemptStore(),
            voiceSendEnabled: enabled,
          ),
        );
        await pumpFrames(tester);
        await speak(tester, phrase);
        expect(decide.calls, 0);
        expect(submit.calls, enabled ? ['原草稿'] : isEmpty);
        if (!enabled) expect(draftText(tester), '原草稿');
      });
    }
  }

  testWidgets('Jev 未命中后按 LLM 返回的发送动作提示确认', (tester) async {
    createVoice();
    decide
      ..intent = VoiceIntent.unknown
      ..clarify = true
      ..action = VoiceDecisionAction.send;
    await tester.pumpWidget(
      build(
        initialText: '周五见',
        voiceSendEnabled: true,
        store: SubmissionAttemptStore(),
      ),
    );
    await pumpFrames(tester);
    await speak(tester, '帮我把这段话发出去');
    expect(decide.calls, 1);
    expect(draftText(tester), '周五见');
    expect(submit.calls, isEmpty);
    await speak(tester, '确认');
    expect(decide.calls, 1);
    expect(submit.calls, ['周五见']);
  });

  testWidgets('Jev 识别自然语言发送后等待确认，只提交原草稿', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.send;
    await tester.pumpWidget(
      build(
        initialText: '明天开会',
        store: SubmissionAttemptStore(),
        voiceSendEnabled: true,
      ),
    );
    await pumpFrames(tester);
    await speak(tester, '帮我把这段话发出去');
    expect(decide.calls, 1);
    expect(submit.calls, isEmpty);
    expect(draftText(tester), '明天开会');
    expect(find.textContaining('请单独说“确认”'), findsWidgets);
    await speak(tester, '确认');
    expect(decide.calls, 1);
    expect(submit.calls, ['明天开会']);
  });

  for (final (intent, negated, text) in [
    (VoiceIntent.edit, VoiceEvidence.no, '把刚才那部分改一下然后发'),
    (VoiceIntent.unknown, VoiceEvidence.no, '刚才那个'),
    (VoiceIntent.undo, VoiceEvidence.yes, '如果撤销会怎样？'),
  ]) {
    testWidgets('免手页收到待澄清结果时保留原稿：$text', (tester) async {
      createVoice();
      decide
        ..intent = intent
        ..negated = negated
        ..clarify = true;
      await tester.pumpWidget(build(initialText: '明天开会'));
      await pumpFrames(tester);
      await speak(tester, text);
      expect(decide.calls, 1);
      expect(draftText(tester), '明天开会');
      expect(submit.calls, isEmpty);
    });
  }

  testWidgets('Jev 判为正文的问句可以包含发送字样', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.append;
    await tester.pumpWidget(build(initialText: '草稿'));
    await pumpFrames(tester);
    await speak(tester, '为什么发送失败？');
    expect(draftText(tester), '草稿\n为什么发送失败？');
    expect(submit.calls, isEmpty);
  });

  testWidgets('免手页 question 小改动自动提交并回显，不要求发送口令', (tester) async {
    createVoice();
    decide
      ..action = VoiceDecisionAction.question
      ..question = VoiceQuestionResolution(
        text: '明天下午三点开会吗？',
        changes: const [VoiceDraftChange(from: '开会', to: '开会吗？')],
        warnings: const [],
        autoSubmit: true,
        modelVersion: 'llm-test',
        policyVersion: 'voice-policy-v0',
      );
    await tester.pumpWidget(
      build(initialText: '明天下午三点开会', store: SubmissionAttemptStore()),
    );
    await pumpFrames(tester);
    await speak(tester, '三点开会吗');
    expect(decide.calls, 1);
    expect(decide.requests.single.resolveAction, isTrue);
    expect(decide.requests.single.allowQuestion, isTrue);
    expect(submit.calls, ['明天下午三点开会吗？']);
    expect(draftText(tester), isEmpty, reason: '自动提交成功后清空草稿');
  });

  testWidgets('免手页 question 大改动回显为草稿并展示提示，不自动提交', (tester) async {
    createVoice();
    decide
      ..action = VoiceDecisionAction.question
      ..question = VoiceQuestionResolution(
        text: '请问明天下午三点开会吗？',
        changes: const [VoiceDraftChange(from: '明天下午三点开会', to: '请问明天下午三点开会吗？')],
        warnings: const ['已补全问句'],
        autoSubmit: false,
        modelVersion: 'llm-test',
        policyVersion: 'voice-policy-v0',
      );
    await tester.pumpWidget(
      build(initialText: '明天下午三点开会', store: SubmissionAttemptStore()),
    );
    await pumpFrames(tester);
    await speak(tester, '三点开会');
    expect(decide.calls, 1);
    expect(submit.calls, isEmpty);
    expect(draftText(tester), '请问明天下午三点开会吗？');
    expect(find.text('已整合为问题并填入草稿，请确认后发送'), findsOneWidget);
    expect(find.text('提示：已补全问句'), findsOneWidget);
    expect(find.text('改写差异：明天下午三点开会 → 请问明天下午三点开会吗？'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('hands-free-composer-title')),
      findsOneWidget,
      reason: '需要用户确认的整合结果应展开浮动编辑器',
    );
  });

  testWidgets('免手页 question 无变更时把警告显示在提示里', (tester) async {
    createVoice();
    decide
      ..action = VoiceDecisionAction.question
      ..question = VoiceQuestionResolution(
        text: '明天下午三点开会',
        changes: const [],
        warnings: const ['没有可补充的上下文'],
        autoSubmit: false,
        modelVersion: 'llm-test',
        policyVersion: 'voice-policy-v0',
      );
    await tester.pumpWidget(build(initialText: '明天下午三点开会'));
    await pumpFrames(tester);
    await speak(tester, '三点开会');
    expect(submit.calls, isEmpty);
    expect(draftText(tester), '明天下午三点开会');
    expect(find.text('已整合为问题并填入草稿：没有可补充的上下文'), findsOneWidget);
  });

  testWidgets('回看历史先停止当前音频，明确重播播放所选条目', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 2000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var requests = 0;
    var served = 0;
    final players = <_Player>[];
    await tester.pumpWidget(
      build(
        initialText: '第一问',
        autoStartVoice: false,
        ttsEnabled: true,
        store: SubmissionAttemptStore(
          requestIdFactory: () => 'history-play-${requests++}',
        ),
        replyFactory: () {
          final n = ++served;
          return _FakeVoiceReply(
            QuickCaptureVoiceReplyResult(
              text: '回复$n',
              audio: [
                AgentFileItem(
                  id: 'history-audio-$n',
                  createdAt: DateTime.utc(2026),
                  relativePath: 'reports/tts/reply-$n.wav',
                  fileName: 'reply-$n.wav',
                  displayName: '回复语音$n',
                  action: 'created',
                  ufsFileId: 'history-ufs-$n',
                  mimeType: 'audio/wav',
                ),
              ],
              ttsStatus: QuickCaptureTtsStatus.completed,
              groupId: 'g1',
              turnId: 't$n',
            ),
          );
        },
        loadTurns: (groupId) async => groupId != 'g1'
            ? const []
            : [
                for (var i = 1; i <= served; i++)
                  HandsFreeTurn(
                    turnId: 't$i',
                    input: i == 1 ? '第一问' : '第二问',
                    reply: '回复$i',
                  ),
              ],
        loadMedia: (file, _) async => file.fileName,
        createPlayer: () {
          final player = _Player();
          players.add(player);
          return player;
        },
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    players.last.finish();
    await pumpFrames(tester);
    await tester.enterText(find.byKey(const ValueKey('overlay-input')), '第二问');
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    final current = players.last;
    expect(current.playing, isTrue);
    expect(current.opened, ['reply-2.wav']);
    await ensureDetails(tester);
    await tester.tap(find.byKey(const ValueKey('hands-free-reply-history')));
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('hands-free-reply-history-0')));
    await pumpFrames(tester);
    expect(find.text('回复1'), findsOneWidget);
    expect(current.playing, isFalse);
    await tester.tap(find.byKey(const ValueKey('hands-free-replay-reply')));
    await pumpFrames(tester);
    expect(players.last.opened, ['reply-1.wav']);
    expect(players.last.playing, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('同页切账号立即清空历史，切回原账号也不恢复旧条目', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 2000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var accountId = 'account-A';
    var requests = 0;
    var served = 0;
    final store = SubmissionAttemptStore(
      requestIdFactory: () => 'account-history-${requests++}',
    );
    QuickCaptureVoiceReply replyFactory() {
      final n = ++served;
      return _FakeVoiceReply(
        QuickCaptureVoiceReplyResult(
          text: 'A账号回复$n',
          audio: [],
          ttsStatus: QuickCaptureTtsStatus.disabled,
          groupId: 'g1',
          turnId: 't$n',
        ),
      );
    }

    Widget mount() => build(
      initialText: '第一问',
      autoStartVoice: false,
      store: store,
      account: () => accountId,
      replyFactory: replyFactory,
      loadTurns: (groupId) async => groupId != 'g1'
          ? const []
          : [
              for (var i = 1; i <= served; i++)
                HandsFreeTurn(
                  turnId: 't$i',
                  input: i == 1 ? '第一问' : '第二问',
                  reply: 'A账号回复$i',
                ),
            ],
    );
    await tester.pumpWidget(mount());
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    await tester.enterText(find.byKey(const ValueKey('overlay-input')), '第二问');
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    await ensureDetails(tester);
    expect(
      find.byKey(const ValueKey('hands-free-reply-history')),
      findsOneWidget,
    );
    for (final next in ['account-B', 'account-A']) {
      accountId = next;
      await tester.pumpWidget(mount());
      await pumpFrames(tester);
      await ensureDetails(tester);
      expect(
        find.byKey(const ValueKey('hands-free-reply-history')),
        findsNothing,
      );
      expect(find.textContaining('A账号回复'), findsNothing);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  for (final timeout in [true, false]) {
    testWidgets('等待中回看保留本轮任务与超时，结果${timeout ? '超时' : '到达'}不覆盖历史选择', (
      tester,
    ) async {
      createVoice();
      await tester.binding.setSurfaceSize(const Size(1000, 2000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var requests = 0;
      var served = 0;
      var groupTurns = 1;
      final waiting = _FakeVoiceReply(
        const QuickCaptureVoiceReplyResult(text: '', audio: []),
      )..pending = Completer<QuickCaptureVoiceReplyResult>();
      await tester.pumpWidget(
        build(
          initialText: '第一问',
          autoStartVoice: false,
          store: SubmissionAttemptStore(
            requestIdFactory: () => 'waiting-history-${requests++}',
          ),
          replyFactory: () => served++ == 0
              ? _FakeVoiceReply(
                  const QuickCaptureVoiceReplyResult(
                    text: '回复1',
                    audio: [],
                    groupId: 'g1',
                    turnId: 't1',
                  ),
                )
              : waiting,
          loadTurns: (groupId) async => groupId != 'g1'
              ? const []
              : [
                  for (var i = 1; i <= groupTurns; i++)
                    HandsFreeTurn(
                      turnId: 't$i',
                      input: i == 1 ? '第一问' : '第二问',
                      reply: '回复$i',
                    ),
                ],
        ),
      );
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await pumpFrames(tester);
      await tester.enterText(
        find.byKey(const ValueKey('overlay-input')),
        '第二问',
      );
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await pumpFrames(tester);
      await ensureDetails(tester);
      await tester.tap(find.byKey(const ValueKey('hands-free-reply-history')));
      await pumpFrames(tester);
      await tester.tap(
        find.byKey(const ValueKey('hands-free-reply-history-0')),
      );
      await pumpFrames(tester);
      expect(
        find.byKey(const ValueKey('hands-free-stop-waiting')),
        findsOneWidget,
      );
      expect(find.text('回复1'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('hands-free-replay-reply')),
            )
            .onPressed,
        isNull,
      );
      waiting.replyText?.call('本轮正文已到达');
      await pumpFrames(tester);
      expect(find.text('回复1'), findsOneWidget);
      if (timeout) {
        await tester.pump(const Duration(seconds: 91));
        await pumpFrames(tester);
        expect(waiting.disposed, isTrue);
        expect(find.textContaining('等不到回复语音'), findsOneWidget);
      }
      groupTurns = 2;
      waiting.pending!.complete(
        const QuickCaptureVoiceReplyResult(
          text: '回复2',
          audio: [],
          groupId: 'g1',
          turnId: 't2',
        ),
      );
      await pumpFrames(tester);
      expect(find.text('回复1'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('hands-free-stop-waiting')),
        findsNothing,
      );
      expect(find.text('正在回看'), findsOneWidget);
      await tester.tap(find.text('回到最新'));
      await pumpFrames(tester);
      expect(find.text(timeout ? '本轮正文已到达' : '回复2'), findsOneWidget);
      expect(find.text('回复1'), findsNothing);
      expect(waiting.runs, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpFrames(tester);
    });
  }

  testWidgets('回复语音存在时页面快照实体 id 符合服务端字符集', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final audio = AgentFileItem(
      id: 'reports/tts/turn-1/speech_turn-1_1.wav',
      createdAt: DateTime.utc(2026),
      relativePath: 'reports/tts/turn-1/speech_turn-1_1.wav',
      fileName: 'speech_turn-1_1.wav',
      displayName: '回复语音',
      action: 'created',
      ufsFileId: '4fa522bc-1111-2222-3333-444455556666',
      mimeType: 'audio/wav',
    );
    final reply = _FakeVoiceReply(
      QuickCaptureVoiceReplyResult(text: '回复正文', audio: [audio]),
    );
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        store: SubmissionAttemptStore(requestIdFactory: () => 'snapshot'),
        replyFactory: () => reply,
        loadMedia: (_, _) async => '/tmp/reply.wav',
        createPlayer: _Player.new,
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(find.text('回复正文'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await pumpFrames(tester);

    await speak(tester, '再说一句');

    final ui = decide.requests.last.ui!;
    final pattern = RegExp(r'^[A-Za-z0-9_.:-]{1,128}$');
    expect(pattern.hasMatch(ui.revision), isTrue, reason: ui.revision);
    expect(ui.entities['audio']!.map((e) => e.id), [
      'audio:4fa522bc-1111-2222-3333-444455556666',
    ]);
    for (final entities in ui.entities.values) {
      for (final entity in entities) {
        expect(pattern.hasMatch(entity.id), isTrue, reason: entity.id);
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('语音模式默认收起详情，文字模式展开对话与多行输入', (tester) async {
    createVoice();
    final players = <_Player>[];
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(
        text: '回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    )..pending = Completer();
    await tester.pumpWidget(
      build(
        initialText: '第一问',
        autoStartVoice: false,
        store: SubmissionAttemptStore(requestIdFactory: () => 'mode-1'),
        replyFactory: () => reply,
        loadMedia: (file, _) async => file.fileName,
        createPlayer: () {
          final p = _Player();
          players.add(p);
          return p;
        },
      ),
    );
    await pumpFrames(tester);
    // 语音模式：收缩的语音坞 + 主状态，不铺多行输入区。
    expect(find.byKey(const ValueKey('hands-free-composer')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('hands-free-composer-expanded')),
      findsNothing,
    );
    expect(find.text('查看对话详情'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hands-free-mode-toggle')));
    await pumpFrames(tester);
    // 文字模式：输入区默认展开、详情常驻，草稿一格不动。
    expect(
      find.byKey(const ValueKey('hands-free-composer-expanded')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('hands-free-details-toggle')),
      findsNothing,
    );
    expect(draftText(tester), '第一问');
    expect(submit.calls, isEmpty, reason: '换形态不能顺手提交');
    expect(source.stream, isNull, reason: '换形态不能顺手开麦');
    await tester.tap(find.byKey(const ValueKey('hands-free-mode-toggle')));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('hands-free-composer')), findsOneWidget);
    expect(draftText(tester), '第一问', reason: '切回语音模式草稿仍在');
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('语音模式有音频交付时正文收进详情，静音降级时正文自动可读', (tester) async {
    createVoice();
    final players = <_Player>[];
    var served = 0;
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        ttsEnabled: true,
        store: SubmissionAttemptStore(requestIdFactory: () => 'silent-1'),
        replyFactory: () {
          served++;
          return _FakeVoiceReply(
            served == 1
                ? QuickCaptureVoiceReplyResult(
                    text: '有音频的回复',
                    audio: [
                      AgentFileItem(
                        id: 'a1',
                        createdAt: DateTime.utc(2026),
                        relativePath: 'reports/tts/a1.wav',
                        fileName: 'a1.wav',
                        displayName: '回复语音',
                        action: 'created',
                        ufsFileId: 'u1',
                        mimeType: 'audio/wav',
                      ),
                    ],
                    ttsStatus: QuickCaptureTtsStatus.completed,
                  )
                : const QuickCaptureVoiceReplyResult(
                    text: '没有音频的回复',
                    audio: [],
                    ttsStatus: QuickCaptureTtsStatus.disabled,
                  ),
          );
        },
        loadMedia: (file, _) async => file.fileName,
        createPlayer: () {
          final p = _Player();
          players.add(p);
          return p;
        },
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    // 有音频：正文只在详情里，主区给两行预览。
    expect(players, isNotEmpty);
    expect(find.text('查看对话详情'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('hands-free-activity-toggle')),
      findsNothing,
      reason: '步骤明细也在详情里',
    );
    // 第二轮没有音频：正文就是唯一交付，必须自动可读。
    await tester.enterText(find.byKey(const ValueKey('overlay-input')), '再问');
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(find.text('收起详情'), findsOneWidget);
    expect(find.textContaining('没有音频的回复'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('可用口令按当前相位给出，不再常驻小字', (tester) async {
    createVoice();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(
        text: '回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
    )..pending = Completer();
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        store: SubmissionAttemptStore(requestIdFactory: () => 'help-1'),
        replyFactory: () => reply,
      ),
    );
    await pumpFrames(tester);
    expect(find.textContaining('只听口令'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('hands-free-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hands-free-show-commands')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('hands-free-command-help')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('hands-free-command-help-phase')),
          )
          .data,
      '现在：等回复',
    );
    expect(find.text('算了'), findsOneWidget);
    expect(find.textContaining('停止等待回复'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('交付形态从偏好开始，切换后回调给宿主保存', (tester) async {
    createVoice();
    final saved = <VoiceHandsFreeDeliveryMode>[];
    await tester.pumpWidget(
      build(
        initialText: '草稿',
        autoStartVoice: false,
        deliveryMode: VoiceHandsFreeDeliveryMode.text,
        onDeliveryModeChanged: saved.add,
      ),
    );
    await pumpFrames(tester);
    // 偏好是文字形态：进页就是展开的输入区与常驻对话流。
    expect(
      find.byKey(const ValueKey('hands-free-composer-expanded')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('hands-free-details-toggle')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('hands-free-mode-toggle')));
    await pumpFrames(tester);
    expect(saved, [VoiceHandsFreeDeliveryMode.voice]);
    expect(find.byKey(const ValueKey('hands-free-composer')), findsOneWidget);
    expect(draftText(tester), '草稿', reason: '换形态不能动草稿');
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('文字模式输入区可直接切回语音，使用说明可从更多打开', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        initialText: '保留草稿',
        autoStartVoice: false,
        deliveryMode: VoiceHandsFreeDeliveryMode.text,
      ),
    );
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('hands-free-composer-expanded')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('hands-free-composer-voice-mode')),
    );
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('hands-free-composer')), findsOneWidget);
    expect(draftText(tester), '保留草稿', reason: '输入区入口切形态也不动草稿');

    await tester.tap(find.byKey(const ValueKey('hands-free-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hands-free-voice-guide')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('hands-free-voice-guide')),
      findsOneWidget,
    );
    expect(find.text('切换不丢东西'), findsOneWidget);
    expect(find.textContaining('不会自动发送'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('hands-free-voice-guide-close')),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('语音模式采集开关在底部控制条，文字模式回到顶栏且不重复', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '草稿', autoStartVoice: false));
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('hands-free-voice-controls')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('overlay-continuous-voice')),
      findsOneWidget,
      reason: '语音模式只在底部控制条渲染一个开关',
    );
    await tester.tap(find.byKey(const ValueKey('hands-free-mode-toggle')));
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('hands-free-voice-controls')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('overlay-continuous-voice')),
      findsOneWidget,
      reason: '文字模式开关留在顶栏',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('详情自动展开后本轮不再自动收起（重播不抢走正文）', (tester) async {
    createVoice();
    final players = <_Player>[];
    final reply = _FakeVoiceReply(
      QuickCaptureVoiceReplyResult(
        text: '有音频的回复',
        audio: [_audioFile()],
        ttsStatus: QuickCaptureTtsStatus.completed,
      ),
    );
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        ttsEnabled: true,
        store: SubmissionAttemptStore(requestIdFactory: () => 'sticky-1'),
        replyFactory: () => reply,
        loadMedia: (file, _) async => file.fileName,
        createPlayer: () {
          final p = _Player();
          players.add(p);
          return p;
        },
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(find.text('查看对话详情'), findsOneWidget);
    // 播完：本轮不再有音频交付，正文自动可读。
    players.last.finish();
    await pumpFrames(tester);
    expect(find.text('收起详情'), findsOneWidget);
    // 用户点重播：正文不能因此又被收起（§11.50 本轮粘住）。
    await tester.tap(find.byKey(const ValueKey('hands-free-replay-reply')));
    await pumpFrames(tester);
    expect(find.text('收起详情'), findsOneWidget);
    expect(find.textContaining('有音频的回复'), findsWidgets);
    expect(find.text('查看对话详情'), findsNothing);
    // 显式收起仍然有效。
    await tester.tap(find.byKey(const ValueKey('hands-free-details-toggle')));
    await pumpFrames(tester);
    expect(find.text('查看对话详情'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('没有具体步骤时主状态不重复一行同义的「正在想…」', (tester) async {
    createVoice();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(
        text: '回复正文',
        audio: [],
        ttsStatus: QuickCaptureTtsStatus.disabled,
      ),
      announceProgress: false,
    )..pending = Completer();
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        store: SubmissionAttemptStore(requestIdFactory: () => 'dedup-1'),
        replyFactory: () => reply,
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(find.text('正在思考'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('hands-free-thinking')),
      findsNothing,
      reason: '没有步骤也没有服务端进度时不再补一行同义文字',
    );
    expect(find.text('正在想…'), findsNothing);
    // 有具体步骤时仍显示当前一步。
    reply.steps?.call([
      (action: ReplyAction.search, state: ReplyActionState.running, count: 1),
    ]);
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('hands-free-thinking')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });
  testWidgets('文字模式空态提供形态说明入口', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        initialText: '',
        autoStartVoice: true,
        deliveryMode: VoiceHandsFreeDeliveryMode.text,
      ),
    );
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('hands-free-empty-voice-guide')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('hands-free-empty-command-help')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('hands-free-empty-voice-guide')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('hands-free-voice-guide')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('hands-free-voice-guide-close')),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('开麦中头像显示连接态，不冒充思考', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '草稿', autoStartVoice: false));
    await pumpFrames(tester);
    voice.phase = VoiceActivationPhase.starting;
    voice.notifyListeners();
    await pumpFrames(tester);
    expect(
      tester.widget<AssistantAvatar>(find.byType(AssistantAvatar)).mood,
      AssistantAvatarMood.connecting,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('回复正文常驻复制入口并写入完整原文', (tester) async {
    createVoice();
    String? copied;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    const replyText = '第一行\n第二行 with **markdown**';
    await tester.pumpWidget(
      build(
        initialText: '问题',
        autoStartVoice: false,
        deliveryMode: VoiceHandsFreeDeliveryMode.text,
        store: SubmissionAttemptStore(requestIdFactory: () => 'copy-1'),
        replyFactory: () => _FakeVoiceReply(
          const QuickCaptureVoiceReplyResult(
            text: replyText,
            audio: [],
            ttsStatus: QuickCaptureTtsStatus.disabled,
          ),
        ),
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('hands-free-copy-reply')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hands-free-copy-reply')));
    await tester.pump();
    expect(copied, replyText, reason: '复制的是完整原文，不是渲染后的富文本');
    await tester.pump(SpbDuration.copyFeedback);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });
}
