import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

/// 连续语音决策在两轮交互下的页面用例（§6.124 §7）。
///
/// 守的是五条：
/// 1. 明确的追加直接写回草稿，不再逐句要求点击采纳/丢弃；
/// 2. `unknown` 保持原稿、提示重新说一次，并真的恢复接收下一句；
/// 3. 重说成功只追加一次，原句绝不混入正文；
/// 4. 决策服务失败不假称「没听懂」，原稿也不变；
/// 5. 未完成重输时按钮与 Enter 都不能提交。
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
  final requests = <VoiceDecisionRequest>[];
  Object? error;
  VoiceIntent intent = VoiceIntent.append;
  bool requiresClarification = false;
  VoiceEvidence negated = VoiceEvidence.no;
  VoiceEvidence compound = VoiceEvidence.no;
  int calls = 0;
  CancelSignal? lastSignal;

  /// 非空时挂起决策，用于验证「离页/停止时取消在途请求」。
  Completer<VoiceDecisionResponse>? hold;

  Future<VoiceDecisionResponse> callCancellable(
    VoiceDecisionRequest request,
    CancelSignal signal,
  ) {
    lastSignal = signal;
    return call(request);
  }

  Future<VoiceDecisionResponse> call(VoiceDecisionRequest request) async {
    calls++;
    requests.add(request);
    final held = hold;
    if (held != null) return held.future;
    final failure = error;
    if (failure != null) throw failure;
    return _response(request);
  }

  VoiceDecisionResponse _response(VoiceDecisionRequest request) {
    final scores = <VoiceIntent, double>{
      for (final intent in VoiceIntent.values) intent: 0.0,
    };
    scores[intent] = 0.8;
    final others = VoiceIntent.values.where((i) => i != intent);
    for (final i in others) {
      scores[i] = 0.2 / others.length;
    }
    final candidates = [
      for (final i in VoiceIntent.values)
        VoiceIntentCandidate(intent: i, score: scores[i]!),
    ];
    final sorted = scores.values.toList()..sort((a, b) => b.compareTo(a));
    return VoiceDecisionResponse(
      sessionId: request.sessionId,
      utteranceId: request.utteranceId,
      baseRevision: request.baseRevision,
      decisionId: 'vd-test',
      candidates: candidates,
      margin: sorted[0] - sorted[1],
      concentration: 0.8,
      negatedOrConditional: negated,
      compoundOrAmbiguous: compound,
      requiresClarification: requiresClarification,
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

Future<void> _pumpPending(WidgetTester tester) async {
  for (var frame = 0; frame < 4; frame++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

void main() {
  late _FakeSource source;
  late VoiceActivationController voice;
  late _FakeSubmit submit;
  late _FakeDecide decide;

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
    bool cancellable = false,
    String Function()? account,
  }) => MaterialApp(
    home: OverlayQuickCapturePage(
      submit: submit.call,
      dragDrop: _NoDrop(),
      voiceActivation: voice,
      voiceDecide: decide.call,
      voiceDecideCancellable: cancellable ? decide.callCancellable : null,
      submissionAccountId: account,
      initialText: initialText,
    ),
  );

  Future<void> stopVoice(WidgetTester tester) async {
    unawaited(voice.stop());
    await tester.pump();
    await tester.pump();
  }

  Future<void> startContinuous(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await tester.pump();
    await tester.pump();
  }

  /// 说完一句：进入转写 → 回填结果 → 决策落地。
  Future<void> speak(WidgetTester tester, String text) async {
    voice
      ..phase = VoiceActivationPhase.transcribing
      ..notifyListeners();
    await tester.pump();
    await tester.pump();
    _deliverTranscript(voice, text);
    await tester.pump();
    await tester.pump();
    await _pumpPending(tester);
  }

  bool submitEnabled(WidgetTester tester) =>
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('overlay-submit')))
          .onPressed !=
      null;

  testWidgets('纯语气词不进入决策也不写入草稿', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '嗯。');
    expect(decide.calls, 0, reason: '纯语气词不应发给决策服务');
    expect(draftText(tester), '');
    await speak(tester, '三点开会');
    expect(decide.calls, 1);
    expect(draftText(tester), '三点开会');
    await stopVoice(tester);
  });

  testWidgets('重复说同一句不重复追加草稿', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '三点开会');
    expect(draftText(tester), '三点开会');
    await speak(tester, '三点开会');
    expect(draftText(tester), '三点开会');
    expect(find.text('与上一句重复，未重复追加'), findsOneWidget);
    await stopVoice(tester);
  });

  for (final intent in [
    VoiceIntent.append,
    VoiceIntent.undo,
    VoiceIntent.rerecord,
    VoiceIntent.cancel,
    VoiceIntent.unknown,
  ]) {
    testWidgets('手改后旧 ${intent.name} 决策不得作用于新暂存句或清除新 busy', (tester) async {
      createVoice();
      await tester.pumpWidget(build(initialText: '原稿', cancellable: true));
      await startContinuous(tester);
      final old = decide.hold = Completer<VoiceDecisionResponse>();
      await speak(tester, '旧动作');
      final oldRequest = decide.requests.single;
      final oldSignal = decide.lastSignal!;
      decide.intent = intent;
      final oldResponse = decide._response(oldRequest);
      await tester.enterText(
        find.byKey(const ValueKey('overlay-input')),
        '手改新稿',
      );
      await tester.pumpAndSettle();
      expect(oldSignal.isCancelled, isTrue);
      final current = decide.hold = Completer<VoiceDecisionResponse>();
      await speak(tester, '新的一句');
      expect(decide.requests, hasLength(2));

      old.complete(oldResponse);
      await _pumpPending(tester);
      expect(draftText(tester), '手改新稿');
      expect(voice.continuousMode, isTrue, reason: '旧取消不能关闭新会话');
      expect(voice.transcript, '新的一句');
      expect(find.text('正在理解这句话…'), findsOneWidget);
      expect(find.text('没听懂这句，请重新说一次'), findsNothing);
      expect(submitEnabled(tester), isFalse);
      decide.intent = VoiceIntent.append;
      current.complete(decide._response(decide.requests.last));
      await tester.pumpAndSettle();
      expect(draftText(tester), '手改新稿\n新的一句');
      expect(submitEnabled(tester), isTrue);
      expect(submit.calls, isEmpty);
      await stopVoice(tester);
    });
  }

  for (final category in [
    VoiceErrorCategory.canceled,
    VoiceErrorCategory.timeout,
  ]) {
    testWidgets('停止重开后旧决策 ${category.name} 失败/finally 不消费新转写', (tester) async {
      createVoice();
      await tester.pumpWidget(build(initialText: '原稿', cancellable: true));
      await startContinuous(tester);
      final old = decide.hold = Completer<VoiceDecisionResponse>();
      await speak(tester, '旧的一句');
      await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
      await tester.pumpAndSettle();
      await startContinuous(tester);
      final current = decide.hold = Completer<VoiceDecisionResponse>();
      await speak(tester, '新的一句');
      old.completeError(VoiceApiException(category));
      await _pumpPending(tester);
      expect(voice.transcript, '新的一句');
      expect(find.text('正在理解这句话…'), findsOneWidget);
      expect(find.textContaining('语音请求已取消'), findsNothing);
      expect(find.textContaining('语音理解超时'), findsNothing);
      current.complete(decide._response(decide.requests.last));
      await tester.pumpAndSettle();
      expect(draftText(tester), '原稿\n新的一句');
      expect(submitEnabled(tester), isTrue);
      await stopVoice(tester);
    });
  }

  for (final field in ['session', 'utterance', 'revision']) {
    testWidgets('决策回显 $field 不匹配时不得执行动作', (tester) async {
      createVoice();
      decide.intent = VoiceIntent.cancel;
      await tester.pumpWidget(build(initialText: '原稿'));
      await startContinuous(tester);
      final held = decide.hold = Completer<VoiceDecisionResponse>();
      await speak(tester, '取消');
      final request = decide.requests.single;
      held.complete(
        decide._response(
          VoiceDecisionRequest(
            sessionId: field == 'session' ? 'other' : request.sessionId,
            utteranceId: field == 'utterance' ? 'other' : request.utteranceId,
            baseRevision: request.baseRevision + (field == 'revision' ? 1 : 0),
            draftText: request.draftText,
            latestText: request.latestText,
            allowedIntents: request.allowedIntents,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(draftText(tester), '原稿');
      expect(voice.continuousMode, isTrue);
      expect(find.textContaining('结果异常'), findsWidgets);
      expect(submit.calls, isEmpty);
      await stopVoice(tester);
    });
  }

  testWidgets('两句普通口述按顺序追加，不出现候选选择', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);

    await speak(tester, '第一句');
    expect(draftText(tester), '第一句');
    expect(find.text('采纳'), findsNothing, reason: '明确追加不再要求点击候选');
    expect(
      find.byKey(const ValueKey('overlay-voice-candidates')),
      findsNothing,
    );
    expect(voice.transcript, isNull, reason: '结果必须被消费，不能重复追加');
    expect(voice.phase, VoiceActivationPhase.listening, reason: '落地后继续听');

    await speak(tester, '第二句');
    expect(draftText(tester), '第一句\n第二句');
    expect(decide.calls, 2, reason: '每句只请求一次决策');
    await stopVoice(tester);
  });

  testWidgets('unknown 保持原稿、提示重说并恢复监听', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.unknown;
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    await speak(tester, '改成四点');

    expect(draftText(tester), '三点开会', reason: '未识别的句子不能混入正文');
    expect(find.text('没听懂这句，请重新说一次'), findsOneWidget);
    expect(find.text('采纳'), findsNothing);
    expect(
      voice.phase,
      VoiceActivationPhase.listening,
      reason: '等待重输时不能宣告停止采集',
    );
    expect(voice.continuousMode, isTrue);
    expect(submitEnabled(tester), isFalse, reason: '未完成重输时不能提交');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(submit.calls, isEmpty, reason: 'Enter 不能绕过未完成的识别失败');
    await stopVoice(tester);
  });

  testWidgets('重说成功只追加一次，原句不混入正文', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.unknown;
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    await speak(tester, '改成四点');
    expect(find.text('没听懂这句，请重新说一次'), findsOneWidget);

    decide.intent = VoiceIntent.append;
    await speak(tester, '四点开会');

    expect(draftText(tester), '三点开会\n四点开会');
    expect(draftText(tester), isNot(contains('改成四点')));
    expect(find.text('没听懂这句，请重新说一次'), findsNothing, reason: '重说成功后结束重输');
    expect(decide.calls, 2);
    await stopVoice(tester);
  });

  testWidgets('决策服务失败如实提示，不假称没听懂', (tester) async {
    createVoice();
    decide.error = const VoiceApiException(VoiceErrorCategory.timeout);
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    await speak(tester, '改成四点');

    expect(draftText(tester), '三点开会');
    expect(find.text('没听懂这句，请重新说一次'), findsNothing, reason: '服务故障不是用户表达不清');
    expect(find.textContaining('草稿未变'), findsWidgets);
    expect(submitEnabled(tester), isFalse);
    expect(submit.calls, isEmpty);
    await stopVoice(tester);
  });

  testWidgets('否定的/条件句不执行追加，要求完整重说', (tester) async {
    createVoice();
    decide.negated = VoiceEvidence.yes;
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    await speak(tester, '如果下雨就加一句');

    expect(draftText(tester), '三点开会', reason: '否定/条件句不得当成追加');
    expect(find.textContaining('完整说一次'), findsOneWidget);
    await stopVoice(tester);
  });

  testWidgets('迟到的重复转写不会重复追加', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '第一句');
    expect(draftText(tester), '第一句');
    expect(decide.calls, 1);

    // 没有在途 token 的重复结果（例如上一次响应已消费后的再次广播）。
    _deliverTranscript(voice, '第一句');
    await tester.pump();
    await tester.pump();

    expect(draftText(tester), '第一句', reason: '同一句不能追加两遍');
    expect(decide.calls, 1, reason: '重复结果不能再发起决策');
    await stopVoice(tester);
  });

  testWidgets('明确跳过只清除当前问题：草稿不变、不再请求决策', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.unknown;
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    await speak(tester, '改成四点');
    expect(decide.calls, 1);
    expect(submitEnabled(tester), isFalse);

    await speak(tester, '跳过这句');

    expect(draftText(tester), '三点开会', reason: '跳过不删已生效正文');
    expect(draftText(tester), isNot(contains('跳过这句')));
    expect(find.text('没听懂这句，请重新说一次'), findsNothing, reason: '问题已关闭');
    expect(find.text('已跳过这句，草稿未变'), findsOneWidget);
    expect(decide.calls, 1, reason: '控制短语不进入决策');
    expect(submitEnabled(tester), isTrue);
    await stopVoice(tester);
  });

  testWidgets('疑问/否定的跳过表达不误执行，按普通听写处理', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.unknown;
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    await speak(tester, '改成四点');

    decide.intent = VoiceIntent.append;
    await speak(tester, '跳过这句吗？');
    expect(decide.calls, 2, reason: '疑问句不是下令');
    expect(draftText(tester), '三点开会\n跳过这句吗？');
    expect(find.text('已跳过这句，草稿未变'), findsNothing);
    await stopVoice(tester);
  });

  testWidgets('语音撤销：只回退最近一次语音追加，不阻塞后续提交', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    decide.intent = VoiceIntent.append;
    await speak(tester, '记得带电脑');
    expect(draftText(tester), '三点开会\n记得带电脑');

    decide.intent = VoiceIntent.undo;
    await speak(tester, '撤销');

    expect(draftText(tester), '三点开会');
    expect(find.text('已撤销上一句语音追加'), findsWidgets);
    expect(submitEnabled(tester), isTrue);
    await stopVoice(tester);
  });

  testWidgets('故障类别文案互不混同：未配置不诱导重说，超时可重说，取消只说明', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);

    // 503 未配置：重说也没用，不能提示「请重新说一次」，也不能卡住提交。
    decide.error = const VoiceApiException(VoiceErrorCategory.notConfigured);
    await speak(tester, '改成四点');
    expect(draftText(tester), '三点开会');
    expect(find.textContaining('未配置'), findsWidgets);
    expect(find.textContaining('重新说'), findsNothing, reason: '未配置不得诱导反复重说');
    expect(find.textContaining('没听懂'), findsNothing);
    expect(submitEnabled(tester), isTrue, reason: '配置类失败不该锁住提交');

    // 超时：值得再说一次，如实说明超时，不混成 unknown。
    decide.error = const VoiceApiException(VoiceErrorCategory.timeout);
    await speak(tester, '改成四点');
    expect(draftText(tester), '三点开会');
    expect(find.textContaining('超时'), findsWidgets);
    expect(find.textContaining('没听懂'), findsNothing, reason: '失败≠听不懂');
    expect(submitEnabled(tester), isFalse, reason: '值得重说时保留恢复上下文');

    // 取消（离页/宿主取消）：只说明已取消，不制造待重输问题。
    decide.error = const VoiceApiException(VoiceErrorCategory.canceled);
    await speak(tester, '改成四点');
    expect(find.textContaining('已取消'), findsWidgets);
    expect(find.textContaining('没听懂'), findsNothing);
    expect(submitEnabled(tester), isTrue);

    // 断网（非 VoiceApi 异常）：如实报失败，草稿不变。
    decide.error = const NetworkError('连接中断');
    await speak(tester, '改成四点');
    expect(draftText(tester), '三点开会');
    expect(find.textContaining('失败'), findsWidgets);
    expect(find.textContaining('没听懂'), findsNothing);
    await stopVoice(tester);
  });

  testWidgets('手动改稿让未完成的重输上下文失效并解除提交门控', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.unknown;
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    await speak(tester, '改成四点');
    expect(submitEnabled(tester), isFalse);

    await tester.enterText(
      find.byKey(const ValueKey('overlay-input')),
      '三点开会（用户自己改好了）',
    );
    await tester.pump();

    expect(draftText(tester), '三点开会（用户自己改好了）');
    expect(find.text('没听懂这句，请重新说一次'), findsNothing);
    expect(find.textContaining('已手动修改草稿'), findsOneWidget);
    expect(submitEnabled(tester), isTrue, reason: '旧上下文已失效，不得继续卡住');
    await stopVoice(tester);
  });

  testWidgets('停止连续听写不把未解决输入当作跳过：重开后仍可重说', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.unknown;
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    await speak(tester, '改成四点');
    expect(submitEnabled(tester), isFalse);

    // 用户只是关麦：问题不能被当成「已跳过」。
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await tester.pumpAndSettle();
    expect(submitEnabled(tester), isFalse, reason: '关麦不等于跳过');
    expect(find.textContaining('还没处理完'), findsOneWidget);

    // 重新开麦后可以明确跳过，才解除门控。
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await tester.pumpAndSettle();
    decide.intent = VoiceIntent.append;
    await speak(tester, '跳过这句');
    expect(submitEnabled(tester), isTrue);
    expect(draftText(tester), '三点开会', reason: '跳过不改草稿');
    await stopVoice(tester);
  });

  testWidgets('离页时取消在途决策，迟到的结果不落地', (tester) async {
    createVoice();
    await tester.pumpWidget(build(cancellable: true));
    await startContinuous(tester);
    decide.hold = Completer<VoiceDecisionResponse>();
    voice
      ..phase = VoiceActivationPhase.transcribing
      ..notifyListeners();
    await tester.pump();
    await tester.pump();
    _deliverTranscript(voice, '记得带电脑');
    await tester.pump();
    await tester.pump();
    expect(decide.calls, 1);
    final signal = decide.lastSignal;
    expect(signal, isNotNull);

    // 离页：取消在途请求。
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(signal!.isCancelled, isTrue, reason: '离页必须中止在途请求');
    expect(signal.reason, contains('关闭'));

    // 迟到结果回来：草稿没有任何变化。
    decide.hold!.complete(decide._response(decide.requests.single));
    await tester.pumpAndSettle();
    expect(decide.calls, 1);
    unawaited(voice.stop());
  });

  testWidgets('切账号丢弃上一账号未完成的恢复上下文', (tester) async {
    createVoice();
    var account = 'user-a';
    decide.intent = VoiceIntent.unknown;
    await tester.pumpWidget(build(initialText: '三点开会', account: () => account));
    await startContinuous(tester);
    await speak(tester, '改成四点');
    expect(submitEnabled(tester), isFalse, reason: 'A 账号的未完成输入还在');

    account = 'user-b';
    decide.intent = VoiceIntent.append;
    await speak(tester, '第二句');

    expect(draftText(tester), '三点开会', reason: '上一账号的未完成输入不跨账号执行');
    expect(find.textContaining('账号已切换'), findsWidgets);
    expect(decide.calls, 1, reason: '切账号那一刻的这一句按作废处理，不跨账号送模型');
    expect(submitEnabled(tester), isTrue, reason: '新账号不带上一账号的门控');

    // 切账号会停采集且不自动重开麦；用户重新开麦后同一账号内句子恢复正常。
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await tester.pumpAndSettle();
    await speak(tester, '第三句');
    expect(draftText(tester), '三点开会\n第三句');
    expect(decide.calls, 2);
    await stopVoice(tester);
  });
}
