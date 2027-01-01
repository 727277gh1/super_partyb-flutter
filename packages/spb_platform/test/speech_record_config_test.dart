import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';
import 'package:spb_platform/src/speech_record_config.dart';

void main() {
  group('SpeechNoiseSuppress', () {
    test('默认关闭，不受平台与入口影响', () {
      expect(SpeechNoiseSuppress.off, SpeechNoiseSuppress.build);
    });

    test('speechRecordConfig 不请求 NS，其余采集参数不变', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final config = speechRecordConfig(encoder: AudioEncoder.pcm16bits);
      // 所有平台与入口都不请求 NS。
      expect(config.noiseSuppress, isFalse);
      expect(config.autoGain, isFalse);
      expect(config.sampleRate, 16000);
      expect(config.numChannels, 1);
    });
  });
}
