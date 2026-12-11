import 'dart:convert';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

import 'voice_activation_test.dart' as f;

void main() {
  test('统一注册：旧模板保留至自然句成功，过滤在上传之前，删除后不再保存声纹', () async {
    final device = f.FakePcmSource();
    final old = f.templatesJson();
    String saved = old;
    int writes = 0, uploads = 0, probes = 0;
    bool same = true;
    Completer<List<double>>? pending;
    VoiceActivationController create() => VoiceActivationController(
      source: device,
      loadTemplates: () async => saved,
      saveTemplates: (v) async {
        saved = v;
        writes++;
      },
      transcribe: (_) async {
        uploads++;
        return '正文';
      },
      onWake: () async {},
      recognizeLocalCommand: (_) async {
        probes++;
        return null;
      },
      speakerExtractor: (_) async =>
          pending?.future ??
          List.generate(192, (i) => i == (same ? 0 : 1) ? 1.0 : 0.0),
    );
    var c = create();
    addTearDown(() => c.dispose());
    Future<void> record(int phrases) async {
      await c.enroll();
      device.feed([
        for (var i = 0; i < phrases; i++) ...f.phrase(),
        ...f.silence(26),
      ]);
      await f.flush();
      expect(c.phase, VoiceActivationPhase.off);
    }

    await record(1);
    c.cancelRegistration();
    expect(saved, old);
    for (var i = 0; i < 3; i++) {
      await record(1);
    }
    expect(c.naturalSample, isTrue);
    expect(writes, 0);
    await record(2);
    expect(writes, 1);
    expect(c.hasSpeaker, isTrue);
    expect(c.preferSpeaker, isFalse);
    expect(
      (jsonDecode(saved) as Map).keys,
      unorderedEquals([
        'version',
        'model',
        'reference',
        'wake',
        'preferSpeaker',
      ]),
    );
    await c.setPreferSpeaker(true);
    c.dispose();
    await f.flush();
    c = create();
    await c.startContinuousListening(onLocalCommand: (_) => true);
    expect(c.preferSpeaker, isTrue);
    same = false;
    device.feed([...f.phrase(), ...f.silence(100)]);
    await f.flush();
    expect(c.speakerNotice, isNotNull);
    expect(probes, 0);
    expect(uploads, 0);
    expect(c.transcript, isNull);
    same = true;
    device.feed([...f.phrase(), ...f.silence(100)]);
    await f.flush();
    expect(uploads, 1);
    expect(c.transcript, '正文');
    expect(probes, 1);
    c.acknowledgeTranscript(c.transcriptRevision);
    pending = Completer<List<double>>();
    device.feed([...f.phrase(), ...f.silence(100)]);
    await f.flush();
    expect(c.phase, VoiceActivationPhase.transcribing);
    await c.stop();
    pending.complete(List.generate(192, (i) => i == 0 ? 1.0 : 0.0));
    await f.flush();
    expect(uploads, 1, reason: '已停止的验证不可上传录音');
    await c.clearTemplates();
    expect(c.hasSpeaker, isFalse);
    expect(saved, '[]');
  });
}
