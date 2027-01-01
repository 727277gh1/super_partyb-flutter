import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_desktop/providers.dart';
import 'package:spb_desktop/router.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

import 'support/desktop_harness.dart';

class _Auth extends AuthStateNotifier {
  @override
  AuthState build() => AuthState.unauthenticated;
  void authenticate() {
    state = const AuthState(status: AuthStatus.authenticated);
  }

  void leave() {
    state = AuthState.unauthenticated;
  }
}

class _Audio implements PcmAudioSource {
  int starts = 0;
  bool disposed = false;
  StreamController<Uint8List>? _stream;
  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
    _stream = StreamController<Uint8List>();
    return _stream!.stream;
  }

  @override
  Future<void> stop() async {
    unawaited(_stream?.close());
    _stream = null;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await stop();
  }
}

class _CancellingSpeech extends SpeechApi {
  _CancellingSpeech() : super(Dio());
  CancelToken? token;
  Duration? budget;
  @override
  Future<SpeechTranscription> transcribe({
    required List<int> audio,
    required String filename,
    required String contentType,
    CancelToken? cancelToken,
    Duration? totalBudget,
  }) async {
    token = cancelToken;
    budget = totalBudget;
    return const SpeechTranscription(text: '可取消转写');
  }
}

class _CancellingDecisionApi extends VoiceDecisionApi {
  _CancellingDecisionApi() : super(Dio());
  CancelToken? token;
  Duration? budget;
  @override
  Future<VoiceDecisionResponse> decide(
    VoiceDecisionRequest request, {
    CancelToken? cancelToken,
    Duration totalBudget = VoiceDecisionApi.defaultBudget,
  }) async {
    token = cancelToken;
    budget = totalBudget;
    throw const VoiceApiException(VoiceErrorCategory.canceled);
  }
}

class _CancellingEditApi extends VoiceDraftEditApi {
  _CancellingEditApi() : super(Dio());
  CancelToken? token;
  Duration? budget;
  @override
  Future<VoiceDraftEditResponse> edit(
    VoiceDraftEditRequest request, {
    CancelToken? cancelToken,
    Duration totalBudget = VoiceDraftEditApi.defaultBudget,
  }) async {
    token = cancelToken;
    budget = totalBudget;
    throw const VoiceApiException(VoiceErrorCategory.canceled);
  }
}

class _Speech extends SpeechApi {
  _Speech() : super(Dio());
  VoiceRecording? received;
  @override
  Future<SpeechTranscription> transcribe({
    required List<int> audio,
    required String filename,
    required String contentType,
    CancelToken? cancelToken,
    Duration? totalBudget,
  }) async {
    received = VoiceRecording(
      bytes: Uint8List.fromList(audio),
      filename: filename,
      contentType: contentType,
    );
    return const SpeechTranscription(text: '后端转写');
  }
}

class _WakeCaps extends FakeDesktopCapabilities
    implements WindowDisplayTarget, TrayActionTarget {
  @override
  bool get trayAvailable => false;
  @override
  void registerTrayAction(String id, void Function() action) {}
  @override
  Future<void> popUpTrayContextMenu() async {}
  @override
  Future<void> setHideOnClose(bool value) async {}
  void Function(WindowRole)? show;
  @override
  set onShowWindow(void Function(WindowRole)? callback) => show = callback;
  @override
  set onHideWindow(void Function(WindowRole)? callback) {}
  @override
  Future<void> showWindow(WindowRole role) async {
    await super.showWindow(role);
    show?.call(role);
  }
}

class _OverlayWakeCaps extends _WakeCaps implements OverlayWindowController {
  @override
  bool isOverlayModeActive = false;
  bool? restoredMainWindow;

  @override
  Future<bool> enterOverlayMode(WindowSpec spec) async {
    isOverlayModeActive = true;
    return true;
  }

  @override
  Future<void> exitOverlayMode({bool showMainWindow = false}) async {
    if (!isOverlayModeActive) return;
    isOverlayModeActive = false;
    restoredMainWindow = showMainWindow;
  }

  @override
  Future<void> fitOverlayContentHeight(double contentHeight) async {}

  @override
  Future<void> revealOverlayMode() async {}
}

class _WakeDecision extends VoiceDecisionApi {
  _WakeDecision() : super(Dio());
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
  test('助手页交付形态按账号持久化，默认语音形态', () async {
    const user = 'delivery-mode-user';
    final db = AppDatabase(NativeDatabase.memory());
    final store = PreferencesStore(db);
    final container = ProviderContainer(
      overrides: [
        currentUserIdProvider.overrideWith((_) async => user),
        preferencesStoreProvider.overrideWithValue(store),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });

    final loaded = await container.read(voiceSendPreferencesProvider.future);
    expect(loaded.handsFreeDeliveryMode, VoiceHandsFreeDeliveryMode.voice);

    await container
        .read(voiceSendPreferencesProvider.notifier)
        .setHandsFreeDeliveryMode(VoiceHandsFreeDeliveryMode.text);

    container.invalidate(voiceSendPreferencesProvider);
    final reloaded = await container.read(voiceSendPreferencesProvider.future);
    expect(reloaded.handsFreeDeliveryMode, VoiceHandsFreeDeliveryMode.text);
    expect(
      await store.getString(voiceHandsFreeDeliveryPreferenceKey(user)),
      VoiceHandsFreeDeliveryMode.text.name,
    );
    expect(reloaded.handsFreeTtsEnabled, isFalse, reason: '换形态不能顺手改自动播报偏好');
  });

  test('旧版声纹过滤升级后默认手动，重新选择才保存语音确认', () async {
    const user = 'voice-settings-user';
    final db = AppDatabase(NativeDatabase.memory());
    final store = PreferencesStore(db);
    final container = ProviderContainer(
      overrides: [
        currentUserIdProvider.overrideWith((_) async => user),
        preferencesStoreProvider.overrideWithValue(store),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await store.setString(
      voiceSendModePreferenceKey(user),
      VoiceSendMode.strictConfirmation.name,
    );
    await store.setBool(voiceSendVoiceprintPreferenceKey(user), value: true);

    final loaded = await container.read(voiceSendPreferencesProvider.future);
    expect(loaded.mode, VoiceSendMode.off);
    expect(container.read(voiceSendSettingsProvider).enabled, isFalse);
    await container
        .read(voiceSendPreferencesProvider.notifier)
        .setMode(VoiceSendMode.strictConfirmation);

    container.invalidate(voiceSendPreferencesProvider);
    await container.read(voiceSendPreferencesProvider.future);
    expect(container.read(voiceSendSettingsProvider).enabled, isTrue);
    expect(
      await store.getBool(
        voiceSendVoiceprintPreferenceKey(user),
        defaultValue: false,
      ),
      isTrue,
    );
  });

  testWidgets('桌面快速输入可不录唤醒词直进免手，且不修改入口偏好', (tester) async {
    final audio = _Audio();
    final voice = VoiceActivationController(
      source: audio,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
    );
    addTearDown(voice.dispose);
    final caps = _OverlayWakeCaps();
    final harness = await pumpApp(
      tester,
      capabilities: caps,
      voiceActivation: voice,
    );
    await caps.showWindow(WindowRole.quickCapture);
    await tester.pumpAndSettle();
    expect(caps.isOverlayModeActive, isTrue);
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
    expect(caps.isOverlayModeActive, isFalse);
    expect(caps.restoredMainWindow, isTrue);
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
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('免手悬浮窗展开不重建助手、不丢草稿、不重复开麦', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final audio = _Audio();
    final voice = VoiceActivationController(
      source: audio,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
    );
    addTearDown(voice.dispose);
    final caps = _OverlayWakeCaps();
    final harness = await pumpApp(
      tester,
      capabilities: caps,
      voiceActivation: voice,
    );
    await harness.container
        .read(voiceSendPreferencesProvider.notifier)
        .setHandsFreeWakeEnabled(true);
    await caps.showWindow(WindowRole.quickCapture);
    await tester.pumpAndSettle();
    expect(caps.isOverlayModeActive, isTrue);
    expect(audio.starts, 1);
    final page = tester.state(find.byType(AssistantPage));
    final input = find.byKey(const ValueKey('overlay-input'));
    await tester.enterText(input, '保留这条草稿');
    await tester.tap(find.byKey(const ValueKey('hands-free-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hands-free-expand')));
    await tester.pumpAndSettle();
    expect(caps.isOverlayModeActive, isFalse);
    expect(caps.restoredMainWindow, isTrue);
    tester.view.physicalSize = const Size(1180, 800);
    await tester.pumpAndSettle();
    // 主窗展开后助手页在壳内：左侧常驻 224 侧栏 + 1 分隔线。
    expect(tester.getSize(find.byType(AssistantPage)), const Size(955, 800));
    expect(tester.state(find.byType(AssistantPage)), same(page));
    expect(tester.widget<TextField>(input).controller!.text, '保留这条草稿');
    expect(audio.starts, 1);
    expect(
      tester.widget<AssistantPage>(find.byType(AssistantPage)).onExpand,
      isNull,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('桌面生产免手路由再唤醒接管在途转写，同页保稿并继续交 Jev', (tester) async {
    final audio = _Audio();
    final voice = VoiceActivationController(
      source: audio,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
    );
    addTearDown(voice.dispose);
    final decision = _WakeDecision();
    final caps = _WakeCaps();
    final harness = await pumpApp(
      tester,
      capabilities: caps,
      voiceActivation: voice,
      voiceDecisionApi: decision,
    );
    await harness.container
        .read(voiceSendPreferencesProvider.notifier)
        .setHandsFreeWakeEnabled(true);
    await caps.showWindow(WindowRole.quickCapture);
    await tester.pumpAndSettle();
    expect(harness.router.state.uri.path, SpbRoutes.handsFree);
    expect(voice.continuousMode, isTrue);
    expect(audio.starts, 1);
    await tester.enterText(find.byKey(const ValueKey('overlay-input')), '原草稿');
    await tester.pumpAndSettle();
    final controller = tester
        .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
        .controller;
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await tester.pumpAndSettle();
    // 注入唤醒采集已收句的相位；真实采集流接管由 platform 套件验证。
    final starts = audio.starts;
    voice.phase = VoiceActivationPhase.transcribing;
    voice.notifyListeners();
    await caps.showWindow(WindowRole.quickCapture);
    await caps.showWindow(WindowRole.quickCapture);
    await tester.pump();
    await tester.pump();
    voice
      ..phase = VoiceActivationPhase.review
      ..transcript = '取消'
      ..transcriptRevision = voice.transcriptRevision + 1
      ..notifyListeners();
    await tester.pumpAndSettle();
    expect(decision.requests.map((r) => r.latestText), ['取消']);
    expect(controller!.text, '原草稿');
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
          .controller,
      same(controller),
    );
    expect(find.byType(AssistantPage), findsOneWidget);
    expect(audio.starts, starts);
    expect(voice.continuousMode, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
  test('桌面装配按登录用户隔离模板，复用 ASR 与悬浮窗，登出销毁采集', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final preferences = PreferencesStore(db);
    final speech = _Speech();
    final caps = FakeDesktopCapabilities();
    final devices = <_Audio>[];
    var user = 'user-a';
    final container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(_Auth.new),
        currentUserIdProvider.overrideWith((ref) async => user),
        preferencesStoreProvider.overrideWithValue(preferences),
        speechApiProvider.overrideWithValue(speech),
        desktopCapabilitiesProvider.overrideWithValue(caps),
        pcmAudioSourceProvider.overrideWithValue(() {
          final device = _Audio();
          devices.add(device);
          return device;
        }),
      ],
    );
    final subscription = container.listen(voiceActivationProvider, (_, _) {});
    try {
      final features = List.generate(30, (_) => [1.0, ...List.filled(12, 0.0)]);
      final templates = jsonEncode(
        List.generate(3, (_) => WakeWordTemplate(features).toJson()),
      );
      await preferences.setString('voice.wake_templates.v1.user-a', templates);
      expect(container.read(voiceActivationProvider), isNull);
      expect(devices, isEmpty);
      await container.read(currentUserIdProvider.future);
      final auth = container.read(authStateProvider.notifier) as _Auth;
      auth.authenticate();
      final first = container.read(voiceActivationProvider)!;
      await first.initialize();
      expect(first.templates, hasLength(3));
      expect(
        first.transcribeCancellable,
        isNotNull,
        reason: '生产装配必须注入可取消转写，停止才能中止在途请求',
      );
      expect(devices.single.starts, 0, reason: '登录与加载模板不应打开麦克风');
      await first.setEnabled(true);
      container.invalidate(currentUserIdProvider);
      await container.read(currentUserIdProvider.future);
      expect(
        container.read(voiceActivationProvider),
        same(first),
        reason: '同账号身份刷新不能销毁已开启的监听',
      );
      expect(first.enabled, isTrue);
      expect(devices.single.starts, 1);
      expect(devices.single.disposed, isFalse);
      await first.onWake();
      expect(caps.showWindowCalls.last, WindowRole.quickCapture);
      final text = await first.transcribe(
        VoiceRecording(
          bytes: Uint8List.fromList([1, 2, 3]),
          filename: 'voice.wav',
          contentType: 'audio/wav',
        ),
      );
      expect(text, '后端转写');
      expect(speech.received!.bytes, [1, 2, 3]);
      expect(speech.received!.contentType, 'audio/wav');
      auth.leave();
      expect(container.read(voiceActivationProvider), isNull);
      await Future<void>.delayed(Duration.zero);
      expect(devices.first.disposed, isTrue);
      user = 'user-b';
      container.invalidate(currentUserIdProvider);
      await container.read(currentUserIdProvider.future);
      auth.authenticate();
      final second = container.read(voiceActivationProvider)!;
      await second.initialize();
      expect(second.templates, isEmpty);
      expect(second.enabled, isFalse);
      expect(devices, hasLength(2));
    } finally {
      subscription.close();
      container.dispose();
      await Future<void>.delayed(Duration.zero);
      await db.close();
    }
  });

  test('切换账号和登出会停止旧媒体，并拒绝旧预览重新播放', () async {
    var user = 'user-a';
    final container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(_Auth.new),
        currentUserIdProvider.overrideWith((ref) async => user),
        voiceActivationProvider.overrideWithValue(null),
      ],
    );
    final subscription = container.listen(
      mediaPlaybackCoordinatorProvider,
      (_, _) {},
    );
    try {
      final auth = container.read(authStateProvider.notifier) as _Auth;
      auth.authenticate();
      await container.read(currentUserIdProvider.future);
      final first = container.read(mediaPlaybackCoordinatorProvider);
      var pauses = 0;
      await first.acquire(Object(), () async {
        pauses++;
      });
      user = 'user-b';
      container.invalidate(currentUserIdProvider);
      await container.read(currentUserIdProvider.future);
      final second = container.read(mediaPlaybackCoordinatorProvider);
      await Future<void>.delayed(Duration.zero);
      expect(second, isNot(same(first)));
      expect(pauses, 1);
      await expectLater(first.acquire(Object(), () async {}), throwsStateError);
      await second.acquire(Object(), () async {
        pauses++;
      });
      auth.leave();
      container.read(mediaPlaybackCoordinatorProvider);
      await Future<void>.delayed(Duration.zero);
      expect(pauses, 2);
      await expectLater(
        second.acquire(Object(), () async {}),
        throwsStateError,
      );
    } finally {
      subscription.close();
      container.dispose();
    }
  });

  test('语音改写与决策/转写共用同一个登录态 Dio', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final dio = container.read(dioProvider);
    final decision = container.read(voiceDecisionApiProvider);
    final edit = container.read(voiceDraftEditApiProvider);
    expect(decision, isA<VoiceDecisionApi>());
    expect(edit, isA<VoiceDraftEditApi>());
    expect(
      identical(dio, container.read(dioProvider)),
      isTrue,
      reason: '换网/切账号时两条语音链路必须一起漂移',
    );
  });

  test('转写/决策/改写注入都桥接取消并显式给出预算', () async {
    final recording = VoiceRecording(
      bytes: Uint8List.fromList([1, 2, 3]),
      filename: 'voice.wav',
      contentType: 'audio/wav',
    );
    final speech = _CancellingSpeech();
    final transcribe = cancellableVoiceTranscribe(speech);
    final signal = CancelSignal();
    final text = await transcribe(recording, signal);
    expect(text, '可取消转写');
    expect(speech.token!.isCancelled, isFalse);
    expect(
      speech.budget,
      SpeechApi.transcriptionBudget,
      reason: '预算必须是明确参数，不能沿用默认 90/120 秒',
    );

    // 停止前先取消：桥接必须把信号变成已取消的网络令牌。
    signal.cancel('用户停止');
    await transcribe(recording, signal);
    expect(speech.token!.isCancelled, isTrue);

    final decideSignal = CancelSignal()..cancel('离页');
    await expectLater(
      cancellableVoiceDecide(_CancellingDecisionApi())(
        const VoiceDecisionRequest(
          sessionId: 's1',
          utteranceId: 'u1',
          baseRevision: 0,
          draftText: '',
          latestText: '改成四点',
          allowedIntents: [VoiceIntent.append],
        ),
        decideSignal,
      ),
      throwsA(isA<VoiceApiException>()),
    );

    final editSignal = CancelSignal()..cancel('停止连续听写');
    final editApi = _CancellingEditApi();
    await expectLater(
      cancellableVoiceDraftEdit(editApi)(
        const VoiceDraftEditRequest(
          sessionId: 's1',
          utteranceId: 'e1',
          baseRevision: 0,
          originalText: '三点开会',
          instruction: '改成四点',
        ),
        editSignal,
      ),
      throwsA(isA<VoiceApiException>()),
    );
    expect(editApi.token!.isCancelled, isTrue);
    expect(editApi.budget, VoiceDraftEditApi.defaultBudget);
  });
}
