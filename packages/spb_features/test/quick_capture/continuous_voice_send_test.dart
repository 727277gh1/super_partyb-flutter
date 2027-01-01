import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

/// V3b：显式语音发送确认只复用既有提交事务；默认不开启时「发送」是正文。
///
/// 本组用例使用**非空 `voiceDecide`**（真实装配），守四条：
/// 1. 未解决重输/重录时，按钮、Enter 与「说发送」都不投递；
/// 2. 跳过后必须**另说一次**「发送」才发送，且只认领一次事务；
/// 3. 严格确认短语不进入正文；模型判 send 但整句不是纯确认时不授权；
/// 4. 默认关闭与自然语言 shadow 都不执行发送，一次性命令边界不变。
class _FakeSource implements PcmAudioSource {
  StreamController<Uint8List>? stream;

  @override
  Future<Stream<Uint8List>> start() async {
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
  final attempts = <SubmissionAttempt?>[];

  Future<QuickCaptureEnqueueResult> call({
    required String input,
    required List<QuickCaptureAttachment> attachments,
    void Function(int done, int total)? onUploadProgress,
    SubmissionAttempt? attempt,
    bool Function()? canEnqueue,
  }) async {
    calls.add(input);
    attempts.add(attempt);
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
  VoiceIntent intent = VoiceIntent.send;
  bool requiresClarification = false;
  int calls = 0;
  final requests = <VoiceDecisionRequest>[];
  Completer<VoiceDecisionResponse>? hold;
  CancelSignal? lastSignal;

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
    return response(request);
  }

  VoiceDecisionResponse response(VoiceDecisionRequest request) {
    final scores = <VoiceIntent, double>{
      for (final intent in VoiceIntent.values) intent: 0.0,
    };
    scores[intent] = 0.8;
    final others = VoiceIntent.values.where((intent) => intent != this.intent);
    for (final intent in others) {
      scores[intent] = 0.2 / others.length;
    }
    final sorted = scores.values.toList()..sort((a, b) => b.compareTo(a));
    return VoiceDecisionResponse(
      sessionId: request.sessionId,
      utteranceId: request.utteranceId,
      baseRevision: request.baseRevision,
      decisionId: 'vd-send-test',
      candidates: [
        for (final value in VoiceIntent.values)
          VoiceIntentCandidate(intent: value, score: scores[value]!),
      ],
      margin: sorted[0] - sorted[1],
      concentration: 0.8,
      negatedOrConditional: VoiceEvidence.no,
      compoundOrAmbiguous: requiresClarification
          ? VoiceEvidence.yes
          : VoiceEvidence.no,
      requiresClarification: requiresClarification,
      modelVersion: 'jev-send-test',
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

bool submitEnabled(WidgetTester tester) =>
    tester
        .widget<FilledButton>(find.byKey(const ValueKey('overlay-submit')))
        .onPressed !=
    null;

// 挂起网络时有持续进度动画，只推进有限帧，不等动画 settle 或触发空闲看门狗。
Future<void> _pumpPending(WidgetTester tester) async {
  for (var frame = 0; frame < 4; frame++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

void main() {
  late _FakeSource source;
  late VoiceActivationController voice;
  late _FakeSubmit submit;
  late SubmissionAttemptStore store;
  late _FakeDecide decide;

  void createVoice() {
    store = SubmissionAttemptStore();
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
    VoiceSendSettings? settings,
    VoiceprintEvidence Function()? voiceprint,
    bool withDecide = true,
    String initialText = '明天下午三点开会',
    String Function()? account,
    List<DroppedFile> initialFiles = const [],
  }) => MaterialApp(
    home: OverlayQuickCapturePage(
      submit: submit.call,
      dragDrop: _NoDrop(),
      voiceActivation: voice,
      voiceDecide: withDecide ? decide.call : null,
      voiceDecideCancellable: withDecide ? decide.callCancellable : null,
      submissionAccountId: account ?? () => 'user-a',
      submissionActive: () => true,
      submissionStore: store,
      voiceSendSettings: settings,
      voiceprintEvidence: voiceprint,
      initialText: initialText,
      initialFiles: initialFiles,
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

  Future<void> deliverUtterance(WidgetTester tester, String text) async {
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

  for (final restart in [false, true]) {
    testWidgets('旧发送确认在${restart ? '停止重开' : '手改正文'}后失效，新稿须新确认', (tester) async {
      createVoice();
      await tester.pumpWidget(
        build(settings: const VoiceSendSettings(enabled: true)),
      );
      await startContinuous(tester);
      final old = decide.hold = Completer<VoiceDecisionResponse>();
      await deliverUtterance(tester, '确认发送');
      final oldRequest = decide.requests.single;
      final oldSignal = decide.lastSignal!;
      expect(submit.calls, isEmpty);

      if (restart) {
        await tester.tap(
          find.byKey(const ValueKey('overlay-continuous-voice')),
        );
        await tester.pumpAndSettle();
        await startContinuous(tester);
      } else {
        await tester.enterText(
          find.byKey(const ValueKey('overlay-input')),
          '用户改成周四开会',
        );
        await tester.pumpAndSettle();
      }
      expect(oldSignal.isCancelled, isTrue);
      final expectedDraft = restart ? '明天下午三点开会' : '用户改成周四开会';
      final current = decide.hold = Completer<VoiceDecisionResponse>();
      await deliverUtterance(tester, '确认发送');
      expect(decide.requests, hasLength(2));
      final currentRequest = decide.requests.last;
      if (restart) {
        expect(currentRequest.sessionId, isNot(oldRequest.sessionId));
      }

      old.complete(decide.response(oldRequest));
      await _pumpPending(tester);
      expect(submit.calls, isEmpty, reason: '旧确认绝不能重新绑定新稿或新会话');
      expect(draftText(tester), expectedDraft);
      expect(voice.transcript, '确认发送', reason: '旧回调不能消费新确认');
      expect(find.text('正在理解这句话…'), findsOneWidget);
      expect(submitEnabled(tester), isFalse, reason: '旧 finally 不得清除新请求 busy');

      current.complete(decide.response(currentRequest));
      await tester.pumpAndSettle();
      expect(submit.calls, [expectedDraft]);
      expect(submit.attempts.single!.input, expectedDraft);
      expect(draftText(tester), isEmpty);
      await stopVoice(tester);
    });
  }

  testWidgets('账号 getter 先变化而无新语音事件时，迟到确认也不能跨账号提交', (tester) async {
    createVoice();
    var account = 'user-a';
    await tester.pumpWidget(
      build(
        settings: const VoiceSendSettings(enabled: true),
        account: () => account,
      ),
    );
    await startContinuous(tester);
    final old = decide.hold = Completer<VoiceDecisionResponse>();
    await deliverUtterance(tester, '发送');
    final oldRequest = decide.requests.single;
    final signal = decide.lastSignal!;
    account = 'user-b';
    old.complete(decide.response(oldRequest));
    await tester.pumpAndSettle();
    expect(signal.isCancelled, isTrue);
    expect(submit.calls, isEmpty);
    expect(voice.continuousMode, isFalse);
    expect(draftText(tester), '明天下午三点开会');

    decide.hold = null;
    await startContinuous(tester);
    await deliverUtterance(tester, '发送');
    expect(submit.calls, ['明天下午三点开会']);
    expect(submit.attempts.single!.accountId, 'user-b');
    await stopVoice(tester);
  });

  testWidgets('决策等待中移除附件，旧确认不发送，下一次确认可提交现稿', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        settings: const VoiceSendSettings(enabled: true),
        initialFiles: [
          DroppedFile.fromBytes(name: 'note.txt', bytes: [1]),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await startContinuous(tester);
    final held = decide.hold = Completer<VoiceDecisionResponse>();
    await deliverUtterance(tester, '确认发送');
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(find.text('note.txt'), findsNothing);
    held.complete(decide.response(decide.requests.single));
    await _pumpPending(tester);
    expect(submit.calls, isEmpty);
    expect(voice.transcript, isNull);
    expect(draftText(tester), '明天下午三点开会');
    expect(submitEnabled(tester), isTrue);
    decide.hold = null;
    await deliverUtterance(tester, '确认发送');
    expect(submit.calls, ['明天下午三点开会']);
    expect(submit.attempts.single!.attachments, isEmpty);
    await stopVoice(tester);
  });

  testWidgets('真实装配下严格「发送」只提交一次，确认句不进入正文', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(settings: const VoiceSendSettings(enabled: true)),
    );
    await startContinuous(tester);
    await deliverUtterance(tester, '发送');

    expect(submit.calls, ['明天下午三点开会']);
    expect(submit.attempts.single, isNotNull, reason: '必须认领 V3a 事务');
    expect(submit.calls, hasLength(1), reason: '确认不能重复提交');
    expect(decide.calls, 1);
    expect(draftText(tester), isEmpty, reason: '确认句从未写入正文');
    // 发送成功后连续听写结束，不会把下一句再送进同一事务。
    expect(voice.continuousMode, isFalse);
    await deliverUtterance(tester, '发送');
    expect(submit.calls, hasLength(1), reason: '同一确认不会二次提交');
    await stopVoice(tester);
  });

  testWidgets('unknown 后按钮/Enter/说发送都不投递，跳过后另说发送才发送', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.unknown;
    await tester.pumpWidget(
      build(
        settings: const VoiceSendSettings(enabled: true),
        initialText: '三点开会',
      ),
    );
    await startContinuous(tester);
    await deliverUtterance(tester, '改成四点');

    // 按钮与 Enter：都受未完成重输门控。
    expect(submitEnabled(tester), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    // 说「发送」：模型判 send，但未完成重输让授权失败，确认句也不进正文。
    decide.intent = VoiceIntent.send;
    await deliverUtterance(tester, '发送');
    expect(submit.calls, isEmpty, reason: '未完成重输时不能凭一句确认发送');
    expect(decide.calls, 2, reason: '「发送」仍交给决策，但不会因此授权');
    expect(draftText(tester), '三点开会', reason: '确认句不进入正文');

    // 明确跳过：只清当前问题，不授权发送。
    await deliverUtterance(tester, '跳过这句');
    expect(submitEnabled(tester), isTrue);
    expect(submit.calls, isEmpty, reason: '跳过不构成发送授权');

    // 另说一次「发送」。
    await deliverUtterance(tester, '发送');
    expect(submit.calls, ['三点开会']);
    expect(submit.calls, hasLength(1));
    await stopVoice(tester);
  });

  testWidgets('模型判 send 但整句不是纯确认：不发送、不写入正文', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(settings: const VoiceSendSettings(enabled: true)),
    );
    await startContinuous(tester);
    await deliverUtterance(tester, '就按这个发出去吧');

    expect(submit.calls, isEmpty);
    expect(draftText(tester), '明天下午三点开会');
    expect(find.textContaining('不是纯发送确认'), findsOneWidget);
    expect(submitEnabled(tester), isFalse, reason: '要求重说或跳过');
    // 自然语言只做 shadow，永不执行发送。
    final shadow = const NaturalLanguageSendGate().evaluate('就按这个发出去吧');
    expect(shadow.wouldSend, isTrue);
    expect(shadow.enforced, isFalse);
    await stopVoice(tester);
  });

  testWidgets('默认关闭：模型判为发送也只当正文，不投递', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '明天下午三点开会'));
    await startContinuous(tester);
    await deliverUtterance(tester, '发送');

    expect(submit.calls, isEmpty, reason: '默认不得隐式发送');
    expect(draftText(tester), '明天下午三点开会\n发送');
    await stopVoice(tester);
  });

  testWidgets('否定/条件的发送句子不投递', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.append;
    await tester.pumpWidget(
      build(settings: const VoiceSendSettings(enabled: true)),
    );
    await startContinuous(tester);
    await deliverUtterance(tester, '不发送');

    expect(submit.calls, isEmpty);
    expect(find.textContaining('明天下午三点开会'), findsWidgets);
    await stopVoice(tester);
  });

  testWidgets('声纹证据未知：开启过滤时拒绝自动发送且不伪造匹配', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        settings: const VoiceSendSettings(
          enabled: true,
          voiceprintFilterEnabled: true,
        ),
        voiceprint: () => VoiceprintEvidence.unknown,
      ),
    );
    await startContinuous(tester);
    await deliverUtterance(tester, '发送');

    expect(submit.calls, isEmpty);
    expect(find.textContaining('声纹证据未知'), findsOneWidget);
    await stopVoice(tester);
  });

  testWidgets('存在未知受理结果时不另开事务：只能按原键重试', (tester) async {
    createVoice();
    final pending = store.claim(
      accountId: 'user-a',
      sessionId: 's-old',
      revision: 0,
      input: '上一次的内容',
      attachments: const [],
    )..markUnknown();
    await tester.pumpWidget(
      build(settings: const VoiceSendSettings(enabled: true)),
    );
    await startContinuous(tester);
    await deliverUtterance(tester, '发送');

    expect(submit.calls, isEmpty, reason: '不能拿新一句覆盖冻结的旧载荷');
    expect(find.textContaining('上次发送结果未知'), findsOneWidget);
    expect(store.attemptFor('user-a')!.requestId, pending.requestId);
    await stopVoice(tester);
  });

  for (final switchAccount in [false, true]) {
    testWidgets('直接听写在下一帧认领发送，切换账号=$switchAccount', (tester) async {
      createVoice();
      var account = 'user-a';
      await tester.pumpWidget(
        build(
          withDecide: false,
          settings: const VoiceSendSettings(enabled: true),
          account: () => account,
        ),
      );
      await startContinuous(tester);
      voice
        ..phase = VoiceActivationPhase.transcribing
        ..notifyListeners();
      await tester.pump();
      _deliverTranscript(voice, '确认发送');
      await tester.pump();
      expect(voice.transcript, isNull);
      expect(draftText(tester), '明天下午三点开会');
      expect(store.attemptFor('user-a'), isNull);
      if (switchAccount) account = 'user-b';
      await _pumpPending(tester);
      if (switchAccount) {
        expect(submit.calls, isEmpty);
        expect(store.attemptFor('user-b'), isNull);
        expect(draftText(tester), '明天下午三点开会');
      } else {
        expect(submit.calls, ['明天下午三点开会']);
        expect(submit.attempts.single!.accountId, 'user-a');
      }
      await stopVoice(tester);
    });
  }

  testWidgets('未启用时严格确认按 V1 听写写正文（确认句只在授权时才不进正文）', (tester) async {
    createVoice();
    await tester.pumpWidget(build(withDecide: false));
    await startContinuous(tester);
    await deliverUtterance(tester, '发送');

    expect(submit.calls, isEmpty, reason: '没有显式开启就不发送');
    expect(draftText(tester), '明天下午三点开会\n发送');
    await stopVoice(tester);
  });

  testWidgets('旧一次性语音命令没有新增隐式发送', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        settings: const VoiceSendSettings(enabled: true),
        withDecide: false,
      ),
    );
    await startContinuous(tester);
    await deliverUtterance(tester, '打开设置');

    expect(submit.calls, isEmpty);
    expect(find.textContaining('打开设置'), findsWidgets);
    await stopVoice(tester);
  });
}
