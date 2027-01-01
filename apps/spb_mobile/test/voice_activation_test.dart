import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:spb_api/spb_api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_mobile/providers.dart';
import 'package:spb_mobile/router.dart';
import 'package:spb_platform/spb_platform.dart';
import 'package:spb_models/spb_models.dart';

import 'support/mobile_harness.dart';

class _Audio implements PcmAudioSource {
  StreamController<Uint8List>? stream;
  bool active = false;
  int starts = 0;

  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
    active = true;
    stream = StreamController<Uint8List>();
    return stream!.stream;
  }

  @override
  Future<void> stop() async {
    active = false;
    unawaited(stream?.close());
    stream = null;
  }

  @override
  Future<void> dispose() => stop();
}

class _Decision extends VoiceDecisionApi {
  _Decision() : super(Dio());
  final requests = <VoiceDecisionRequest>[];

  @override
  Future<VoiceDecisionResponse> decide(
    VoiceDecisionRequest request, {
    CancelToken? cancelToken,
    Duration totalBudget = VoiceDecisionApi.defaultBudget,
  }) async {
    requests.add(request);
    return VoiceDecisionResponse(
      sessionId: request.sessionId,
      utteranceId: request.utteranceId,
      baseRevision: request.baseRevision,
      decisionId: 'wake-cancel',
      candidates: [
        for (final intent in VoiceIntent.values)
          VoiceIntentCandidate(
            intent: intent,
            score: intent == VoiceIntent.cancel ? 0.9 : 0.1 / 6,
          ),
      ],
      margin: 0.9 - 0.1 / 6,
      concentration: 0.9,
      negatedOrConditional: VoiceEvidence.no,
      compoundOrAmbiguous: VoiceEvidence.no,
      requiresClarification: false,
      modelVersion: 'test',
      policyVersion: 'test',
    );
  }
}

void main() {
  late _Audio audio;
  late VoiceActivationController voice;

  void createVoice() {
    audio = _Audio();
    final features = List.generate(30, (_) => [1.0, ...List.filled(12, 0.0)]);
    voice = VoiceActivationController(
      source: audio,
      loadTemplates: () async => jsonEncode(
        List.generate(3, (_) => WakeWordTemplate(features).toJson()),
      ),
      saveTemplates: (_) async {},
      transcribe: (_) async => '移动端语音指令',
      onWake: () async {},
      foregroundOnly: true,
    );
  }

  tearDown(() {
    voice.dispose();
  });

  testWidgets('设置有前台语音入口，无桌面集成；默认不打开麦克风', (tester) async {
    createVoice();
    await voice.initialize();
    await pumpApp(
      tester,
      initialLocation: SpbRoutes.settings,
      voiceActivation: voice,
    );
    final settings = tester.widget<SettingsPage>(find.byType(SettingsPage));
    expect(settings.voiceActivation, same(voice));
    expect(settings.desktopInfo.visible, isFalse);
    expect(find.text('语音输入'), findsOneWidget);
    expect(find.byKey(const ValueKey('voice-foreground-help')), findsOneWidget);
    expect(find.text('桌面集成'), findsNothing);
    expect(audio.starts, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('快速输入可直进免手，切换确认保护草稿且不改落点', (tester) async {
    createVoice();
    final harness = await pumpApp(tester, voiceActivation: voice);
    unawaited(harness.router.push(SpbRoutes.overlay));
    await tester.pumpAndSettle();
    final enter = find.byKey(const ValueKey('overlay-open-hands-free'));
    final input = find.byKey(const ValueKey('overlay-input'));
    await tester.enterText(input, '未发送的草稿');
    await tester.tap(enter);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('overlay-discard-cancel')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, '未发送的草稿');
    expect(audio.starts, 0);

    await tester.tap(enter);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('overlay-discard-confirm')));
    await tester.pumpAndSettle();
    expect(
      harness.router.routerDelegate.currentConfiguration.last.matchedLocation,
      SpbRoutes.handsFree,
    );
    expect(audio.starts, 1);
    expect(enter, findsNothing);
    expect(
      tester
          .widget<VoiceActivationIndicator>(
            find.byType(VoiceActivationIndicator),
          )
          .showIndicator,
      isFalse,
    );
    expect(
      harness.container
          .read(voiceSendPreferencesProvider)
          .value!
          .handsFreeWakeEnabled,
      isFalse,
    );
    await tester.tap(find.byKey(const ValueKey('hands-free-close')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('overlay-discard-confirm')));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantPage), findsNothing);
    // 音频设备的串行队列还需要实际异步任务完成。
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(voice.continuousMode, isFalse);
    expect(audio.active, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('开启免手落点后唤醒打开 /hands-free；转写仍回填同一草稿', (tester) async {
    createVoice();
    final harness = await pumpApp(tester, voiceActivation: voice);
    await harness.container
        .read(voiceSendPreferencesProvider.notifier)
        .setHandsFreeWakeEnabled(true);
    harness.container.read(voiceWakeRequestProvider.notifier).request();
    await tester.pumpAndSettle();
    expect(
      harness.router.routerDelegate.currentConfiguration.last.matchedLocation,
      SpbRoutes.handsFree,
    );
    expect(find.byType(AssistantPage), findsOneWidget);
    expect(find.textContaining('请说'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('助手页从后台回前台自动恢复监听', (tester) async {
    createVoice();
    final harness = await pumpApp(tester, voiceActivation: voice);
    await harness.container
        .read(voiceSendPreferencesProvider.notifier)
        .setHandsFreeWakeEnabled(true);
    harness.container.read(voiceWakeRequestProvider.notifier).request();
    await tester.pumpAndSettle();
    expect(find.byType(AssistantPage), findsOneWidget);
    expect(voice.continuousMode, isTrue);
    expect(audio.active, isTrue);
    final starts = audio.starts;

    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(voice.continuousMode, isFalse);
    expect(audio.active, isFalse);

    for (final state in const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(voice.foreground, isTrue);
    expect(voice.continuousMode, isTrue);
    expect(audio.active, isTrue);
    expect(audio.starts, starts + 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  });

  testWidgets('已在免手页再次唤醒：不叠页不丢稿，已到的取消仍交 Jev', (tester) async {
    createVoice();
    final decision = _Decision();
    final harness = await pumpApp(
      tester,
      voiceActivation: voice,
      voiceDecisionApi: decision,
    );
    await harness.container
        .read(voiceSendPreferencesProvider.notifier)
        .setHandsFreeWakeEnabled(true);
    harness.container.read(voiceWakeRequestProvider.notifier).request();
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('overlay-input')), '已有草稿');
    await tester.pumpAndSettle();
    final controller = tester
        .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
        .controller;
    // 结束听写（§11.50：语音模式底部控制条）。
    await tester.tap(find.byKey(const ValueKey('hands-free-end-capture')));
    await tester.pumpAndSettle();
    // 注入唤醒结果已到达的相位；实际采集流接管在 platform 套件验证。
    final starts = audio.starts;
    voice
      ..phase = VoiceActivationPhase.review
      ..transcript = '取消'
      ..transcriptRevision = voice.transcriptRevision + 1
      ..notifyListeners();
    harness.container.read(voiceWakeRequestProvider.notifier).request();
    harness.container.read(voiceWakeRequestProvider.notifier).request();
    await tester.pumpAndSettle();
    expect(decision.requests.map((r) => r.latestText), ['取消']);
    expect(controller!.text, '已有草稿');
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
          .controller,
      same(controller),
    );
    expect(find.byType(AssistantPage), findsOneWidget);
    expect(audio.starts, starts);
    expect(voice.continuousMode, isFalse);
    expect(
      harness.router.routerDelegate.currentConfiguration.last.matchedLocation,
      SpbRoutes.handsFree,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('唤醒打开输入页，转写只回填草稿；重复唤醒不叠加页面', (tester) async {
    createVoice();
    final harness = await pumpApp(tester, voiceActivation: voice);
    harness.container.read(voiceWakeRequestProvider.notifier).request();
    await tester.pumpAndSettle();
    expect(
      harness.router.routerDelegate.currentConfiguration.last.matchedLocation,
      SpbRoutes.overlay,
    );
    expect(find.byType(OverlayQuickCapturePage), findsOneWidget);
    voice.transcript = '语音回填';
    voice.transcriptRevision++;
    voice.phase = VoiceActivationPhase.review;
    voice.notifyListeners();
    await tester.pumpAndSettle();
    final input = tester.widget<TextField>(
      find.byKey(const ValueKey('overlay-input')),
    );
    expect(input.controller!.text, '语音回填');
    expect(voice.transcript, isNull);
    harness.container.read(voiceWakeRequestProvider.notifier).request();
    await tester.pumpAndSettle();
    expect(input.controller!.text, '语音回填');
    harness.router.pop();
    await tester.pumpAndSettle();
    expect(
      harness.router.routerDelegate.currentConfiguration.last.matchedLocation,
      SpbRoutes.conversations,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('快捷入口请求打开输入页并直接录音，不要求唤醒词', (tester) async {
    createVoice();
    await voice.initialize();
    final harness = await pumpApp(tester, voiceActivation: voice);
    harness.container.read(voiceCommandRequestProvider.notifier).request();
    await tester.pumpAndSettle();
    expect(
      harness.router.routerDelegate.currentConfiguration.last.matchedLocation,
      SpbRoutes.overlay,
    );
    expect(find.byType(OverlayQuickCapturePage), findsOneWidget);
    expect(voice.phase, VoiceActivationPhase.recording);
    expect(audio.active, isTrue);
    // 页面**自己**进入命令模式：否则麦克风在录「命令」而界面按听写渲染，
    // 用户说「打开设置」会被当成正文追加（这是本用例最初的缺陷）。
    expect(find.text('退出命令模式'), findsOneWidget);
    // 已经在输入页再点一次：不叠页，也不重复开麦（当前正在录音）。
    final starts = audio.starts;
    harness.container.read(voiceCommandRequestProvider.notifier).request();
    await tester.pumpAndSettle();
    expect(find.byType(OverlayQuickCapturePage), findsOneWidget);
    expect(audio.starts, starts);
    // 命令真的被分派：说「返回」走页面自己的返回语义（无草稿直接关）。
    voice
      ..phase = VoiceActivationPhase.review
      ..transcript = '返回'
      ..transcriptRevision = voice.transcriptRevision + 1
      ..notifyListeners();
    await tester.pumpAndSettle();
    expect(find.byType(OverlayQuickCapturePage), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('后台收到快捷入口先挂起，回前台后再开麦', (tester) async {
    createVoice();
    await voice.initialize();
    await voice.setForeground(false);
    final harness = await pumpApp(tester, voiceActivation: voice);
    harness.container.read(voiceCommandRequestProvider.notifier).request();
    await tester.pumpAndSettle();
    expect(audio.starts, 0, reason: '不在前台时不能开麦');
    expect(find.byType(OverlayQuickCapturePage), findsNothing);
    for (final state in const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(
      harness.router.routerDelegate.currentConfiguration.last.matchedLocation,
      SpbRoutes.overlay,
    );
    expect(voice.phase, VoiceActivationPhase.recording);
    expect(audio.starts, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('返回键保护未完成的语音，确认丢弃后停止本次转写', (tester) async {
    createVoice();
    final harness = await pumpApp(tester, voiceActivation: voice);
    harness.container.read(voiceWakeRequestProvider.notifier).request();
    await tester.pumpAndSettle();
    voice.phase = VoiceActivationPhase.transcribing;
    voice.notifyListeners();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('overlay-discard-dialog')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('overlay-discard-cancel')));
    await tester.pumpAndSettle();
    expect(voice.phase, VoiceActivationPhase.transcribing);
    expect(find.byType(OverlayQuickCapturePage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('overlay-discard-confirm')));
    await tester.pumpAndSettle();
    expect(voice.phase, VoiceActivationPhase.off);
    expect(voice.enabled, isFalse);
    expect(find.byType(OverlayQuickCapturePage), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('权限弹窗失焦不打断监听，切后台释放设备，回前台不开麦克风', (tester) async {
    createVoice();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpApp(tester, voiceActivation: voice);
    await voice.setEnabled(true);
    await tester.pumpAndSettle();
    expect(audio.active, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(audio.active, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(audio.active, isFalse);
    expect(voice.foreground, isFalse);
    expect(voice.enabled, isFalse);
    for (final state in const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(voice.foreground, isTrue);
    expect(audio.starts, 1);
    expect(voice.enabled, isFalse);
    await voice.setEnabled(true);
    await tester.pumpAndSettle();
    expect(audio.starts, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(audio.active, isFalse, reason: '卸载应用根组件同样释放麦克风');
  });
}
