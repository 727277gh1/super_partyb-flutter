import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

void main() {
  group('NoopEchoCanceller', () {
    test('capture 原样拷贝，reverse 不改动输入', () {
      const canceller = NoopEchoCanceller();
      final frame = Int16List.fromList(
        List.generate(kEchoFrameSamples, (i) => (i * 37 % 20000) - 10000),
      );
      final out = Int16List(kEchoFrameSamples);
      canceller.reverse(frame);
      canceller.capture(frame, out, delayMs: 80);
      expect(out, frame);
    });

    test('帧长不对抛 ArgumentError', () {
      const canceller = NoopEchoCanceller();
      expect(
        () => canceller.reverse(Int16List(kEchoFrameSamples - 1)),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => canceller.capture(
          Int16List(kEchoFrameSamples),
          Int16List(kEchoFrameSamples + 1),
          delayMs: 0,
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('空实现不支持参考信号自抓（返回 false，stop 是空操作）', () {
      const canceller = NoopEchoCanceller();
      expect(canceller.startReferenceCapture(), isFalse);
      canceller.stopReferenceCapture();
    });

    test('空实现没有延迟实测值（返回 null）', () {
      expect(const NoopEchoCanceller().delayEstimate(), isNull);
    });

    test('delayMs 超出 0..1000 抛 ArgumentError', () {
      const canceller = NoopEchoCanceller();
      final frame = Int16List(kEchoFrameSamples);
      final out = Int16List(kEchoFrameSamples);
      expect(
        () => canceller.capture(frame, out, delayMs: -1),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => canceller.capture(frame, out, delayMs: kEchoMaxDelayMs + 1),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('openDesktopEchoCanceller', () {
    test('非 Windows 返回 null（降级路径）', () {
      if (Platform.isWindows) return;
      expect(openDesktopEchoCanceller(), isNull);
    });

    test('Windows 上 DLL 缺失也不抛，返回 null', () {
      if (!Platform.isWindows) return;
      expect(
        openDesktopEchoCanceller(libraryPath: 'spb_aec_facade_missing.dll'),
        isNull,
      );
    });
  });

  test('帧长与采集流一致：16 kHz / 10 ms = 160 样本', () {
    expect(kEchoSampleRateHz, 16000);
    expect(kEchoFrameSamples, 160);
    expect(const NoopEchoCanceller().frameSamples, kEchoFrameSamples);
  });

  test('不支持的采样率在碰原生库之前就抛 ArgumentError', () {
    // 校验先于 DynamicLibrary.open，所以非 Windows 也能验证（不会报找不到库）。
    expect(
      () => WebRtcApmEchoCanceller.open(sampleRateHz: 44100),
      throwsA(isA<ArgumentError>()),
    );
  });

  group('诊断报告里的 AEC 运行时状态', () {
    test('启用且有 loopback 参考：写明版本与参考来源', () {
      const diagnostics = VoiceActivationDiagnostics(
        echoRuntime: EchoRuntimeState(
          available: true,
          version: 159000,
          referenceSelfCapture: true,
        ),
      );
      expect(
        diagnostics.report,
        contains(
          '桌面端回声消除：WebRTC APM 已启用（facade 159000）；参考信号：WASAPI loopback 自抓',
        ),
      );
    });

    test('启用但没抓到参考：明说等于透传并给出原因，不假装在工作', () {
      const diagnostics = VoiceActivationDiagnostics(
        echoRuntime: EchoRuntimeState(
          available: true,
          version: 159000,
          referenceErrorCode: kEchoRefErrNoEndpoint,
        ),
      );
      expect(
        diagnostics.report,
        contains('参考信号：未抓到（无参考，等于透传；原因：没有默认播放端点（无声卡））'),
      );
    });

    test('原因码各有文案，不认识的码原样带出', () {
      expect(echoReferenceErrorLabel(kEchoRefErrFormat), contains('混音格式不支持'));
      expect(echoReferenceErrorLabel(kEchoRefErrCom), 'COM 初始化失败');
      expect(echoReferenceErrorLabel(kEchoRefErrUnsupported), '仅 Windows 支持自抓');
      expect(echoReferenceErrorLabel(99), '未知原因（99）');
      // 每个 facade 定义的码都得有非「未知」文案。
      for (var code = 0; code <= kEchoRefErrStart; code++) {
        expect(echoReferenceErrorLabel(code), isNot(contains('未知')));
      }
    });

    test('RuntimeState 把失败原因码带出来（自抓没起来时）', () {
      final source = RecordPcmAudioSource(canceller: _FakeCanceller());
      addTearDown(source.dispose);
      final state = source.readEchoRuntimeState();
      expect(state.referenceSelfCapture, isFalse);
      expect(state.referenceErrorCode, kEchoRefErrNoEndpoint);
    });

    test('实现不可用：写明采集直通、退回两道闸', () {
      const diagnostics = VoiceActivationDiagnostics(
        echoRuntime: EchoRuntimeState(available: false),
      );
      expect(diagnostics.report, contains('桌面端回声消除：不可用（采集直通，退回时间闸与能量闸）'));
    });

    test('采集源不报告运行状态时不出该行（不写占位）', () {
      const diagnostics = VoiceActivationDiagnostics();
      expect(diagnostics.report, isNot(contains('桌面端回声消除')));
    });

    test('桌面 AEC 启用时系统 AEC 标签不再说「未请求」', () {
      // 面板里的 lastAecStatus 由 controller 决定；这里钉住枚举文案本身。
      expect(AecStatus.desktopApm.label, contains('桌面端 WebRTC APM'));
    });
  });

  group('诊断报告里的实测延迟', () {
    test('有实测值时写进报告（毫秒 + 置信度）', () {
      const diagnostics = VoiceActivationDiagnostics(
        echoDelayEstimate: EchoDelayEstimate(delayMs: 80, confidence: 0.9),
      );
      expect(diagnostics.report, contains('实测播报→采集延迟：80 ms（互相关置信度 0.90）'));
    });

    test('没有实测值时不出现该行（不写「未知」占位）', () {
      const diagnostics = VoiceActivationDiagnostics();
      expect(diagnostics.report, isNot(contains('实测播报→采集延迟')));
    });
  });

  group('运行时状态接线', () {
    test('RecordPcmAudioSource 报告实现版本与参考信号状态', () {
      final source = RecordPcmAudioSource(canceller: _FakeCanceller());
      addTearDown(source.dispose);
      final state = source.readEchoRuntimeState();
      expect(state.available, isTrue);
      expect(state.version, 159000);
      expect(state.referenceSelfCapture, isFalse);
      expect(source.readEchoDelayEstimate()?.delayMs, 80);
    });

    test('拿不到实现时报告不可用（采集直通）', () async {
      final source = RecordPcmAudioSource(canceller: _NullCanceller());
      addTearDown(source.dispose);
      expect(source.readEchoRuntimeState().available, isFalse);
      expect(source.readEchoDelayEstimate(), isNull);
    });

    test('Windows 上默认构造即拿到真实现（版本号非零）', () async {
      if (!Platform.isWindows) return;
      // build-windows 的 Dart FFI smoke 把产物目录放进 PATH，能加载到 facade。
      final source = RecordPcmAudioSource();
      addTearDown(source.dispose);
      final state = source.readEchoRuntimeState();
      expect(
        state.available,
        isTrue,
        reason: 'Windows 上应加载到 spb_aec_facade.dll',
      );
      expect(state.version, greaterThan(0));
    });

    test('controller.diagnosticSnapshot 把状态与延迟带进诊断报告', () async {
      final controller = VoiceActivationController(
        source: _ReportingSource(),
        loadTemplates: () async => null,
        saveTemplates: (value) async {},
        transcribe: (recording) async => '',
        onWake: () async {},
      );
      addTearDown(controller.dispose);

      final snapshot = controller.diagnosticSnapshot();
      expect(snapshot.echoRuntime?.available, isTrue);
      expect(snapshot.echoDelayEstimate?.delayMs, 80);
      expect(
        snapshot.report,
        contains('桌面端回声消除：WebRTC APM 已启用（facade 159000）'),
      );
      expect(snapshot.report, contains('实测播报→采集延迟：80 ms'));
    });
  });

  test('ApmFlags.speechInput 只开 AEC（不含 HPF，见 §6.127）', () {
    expect(ApmFlags.speechInput & ApmFlags.aec, ApmFlags.aec);
    expect(ApmFlags.speechInput & ApmFlags.highPassFilter, 0);
  });
}

class _FakeCanceller implements EchoCanceller {
  @override
  int get frameSamples => kEchoFrameSamples;

  @override
  int get version => 159000;

  @override
  void reverse(Int16List frame) {}

  @override
  void capture(Int16List frame, Int16List output, {required int delayMs}) =>
      output.setAll(0, frame);

  @override
  bool startReferenceCapture() => false;

  @override
  void stopReferenceCapture() {}

  @override
  int get referenceErrorCode => kEchoRefErrNoEndpoint;

  @override
  EchoDelayEstimate? delayEstimate() =>
      const EchoDelayEstimate(delayMs: 80, confidence: 0.9);

  @override
  void reset() {}

  @override
  void dispose() {}
}

/// 「实现不可用」：RecordPcmAudioSource 拿不到 canceller 时的等价形态。
class _NullCanceller implements EchoCanceller {
  @override
  int get frameSamples => kEchoFrameSamples;

  @override
  int get version => 0;

  @override
  void reverse(Int16List frame) {}

  @override
  void capture(Int16List frame, Int16List output, {required int delayMs}) =>
      output.setAll(0, frame);

  @override
  bool startReferenceCapture() => false;

  @override
  void stopReferenceCapture() {}

  @override
  int get referenceErrorCode => kEchoRefErrUnsupported;

  @override
  EchoDelayEstimate? delayEstimate() => null;

  @override
  void reset() {}

  @override
  void dispose() {}
}

/// 只实现诊断上报的假采集源（不真开设备）。
class _ReportingSource
    implements PcmAudioSource, EchoRuntimeReporter, EchoDelayReporter {
  @override
  Future<Stream<Uint8List>> start() async => const Stream.empty();

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}

  @override
  EchoRuntimeState readEchoRuntimeState() => const EchoRuntimeState(
    available: true,
    version: 159000,
    referenceSelfCapture: true,
  );

  @override
  EchoDelayEstimate? readEchoDelayEstimate() =>
      const EchoDelayEstimate(delayMs: 80, confidence: 0.9);
}
