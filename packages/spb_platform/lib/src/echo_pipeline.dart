/// 采集侧回声消除接线：把 16 kHz PCM16 字节流按 10 ms 帧喂给 [EchoCanceller]。
///
/// 见 `docs/design-decisions/desktop-aec.md` §6.127。这里只管**采集侧**的接线与
/// 分帧：参考信号（正在播放的 PCM）由调用方以 [EchoReferenceSource] 提供，来源
/// 本身（WASAPI loopback / 播放链路直采）尚未落地，见该文档「尚未接的部分」。
///
/// ## 为什么按 10 ms 重切帧
///
/// APM 的帧单位是 10 ms（16 kHz → 160 样本），而采集插件给的是任意大小的字节块
/// （唤醒链路按 20 ms 消费）。这里在字节层缓冲重切，下游看到的仍是 16 kHz PCM16
/// 字节流，长度可能变（变成 10 ms 的整数倍），消费方本来就要自己缓冲。
library;

import 'dart:async';
import 'dart:typed_data';

import 'echo_canceller.dart';

/// 参考信号来源：**正在播放**的 PCM（16 kHz 单声道，10 ms 帧）。
///
/// 必须是实际提交给 DAC 的音频，不是「已入队」的音频——否则 AEC3 收敛不了
/// （见 §6.127 引用的物理实测）。当前没有生产实现。
abstract interface class EchoReferenceSource {
  Stream<Int16List> get farEnd;
}

/// 把 [input] 按 10 ms 帧过一遍 [canceller]，输出处理后的 PCM16 字节流。
///
/// - [farEnd]：参考信号流；null 表示没有参考信号（AEC 只做透传/降噪类处理）。
/// - [delayMs]：render→capture 的估计延迟，传给 [EchoCanceller.capture]。
///
/// 帧长由 `canceller.frameSamples` 决定；`farEnd` 里长度不符的帧被丢弃（记数，
/// 不抛——参考信号错帧长不该把采集流打断）。
Stream<Uint8List> echoCancelledPcmStream(
  Stream<Uint8List> input, {
  required EchoCanceller canceller,
  Stream<Int16List>? farEnd,
  int delayMs = 0,
}) {
  final frameSamples = canceller.frameSamples;
  final frameBytes = frameSamples * 2;
  late final StreamController<Uint8List> controller;
  StreamSubscription<Uint8List>? inputSub;
  StreamSubscription<Int16List>? farSub;
  var pending = Uint8List(0);
  final frame = Int16List(frameSamples);
  final out = Int16List(frameSamples);

  void handle(Uint8List bytes) {
    if (bytes.isEmpty) return;
    final merged = Uint8List(pending.length + bytes.length)
      ..setAll(0, pending)
      ..setAll(pending.length, bytes);
    var offset = 0;
    while (merged.length - offset >= frameBytes) {
      final view = ByteData.sublistView(merged, offset, offset + frameBytes);
      for (var i = 0; i < frameSamples; i++) {
        frame[i] = view.getInt16(i * 2, Endian.little);
      }
      canceller.capture(frame, out, delayMs: delayMs);
      final processed = Uint8List(frameBytes);
      final outView = ByteData.sublistView(processed);
      for (var i = 0; i < frameSamples; i++) {
        outView.setInt16(i * 2, out[i], Endian.little);
      }
      controller.add(processed);
      offset += frameBytes;
    }
    pending = offset == 0 ? merged : Uint8List.sublistView(merged, offset);
  }

  controller = StreamController<Uint8List>(
    onListen: () {
      farSub = farEnd?.listen((reference) {
        if (reference.length != frameSamples) return;
        canceller.reverse(reference);
      }, onError: (Object _) {});
      inputSub = input.listen(
        handle,
        onError: controller.addError,
        onDone: () {
          // 尾巴不足一帧的字节直接丢弃：APM 只处理整帧，补零会让 AEC 把静音
          // 当成语音尾部。
          pending = Uint8List(0);
          controller.close();
        },
      );
    },
    onCancel: () async {
      await farSub?.cancel();
      await inputSub?.cancel();
    },
  );
  return controller.stream;
}
