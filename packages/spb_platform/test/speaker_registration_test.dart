import 'dart:convert';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

import 'voice_activation_test.dart' as f;

void main() {
  test('回复口令只对命中项筛声纹，拒绝异声、错误和迟到结果，始终不转写', () async {
    final device = f.FakePcmSource();
    final reference = List.generate(192, (i) => i == 0 ? 1.0 : 0.0);
    final other = List.generate(192, (i) => i == 1 ? 1.0 : 0.0);
    var command = false;
    var checks = 0, hits = 0, uploads = 0;
    Future<List<double>> Function() extract = () async => other;
    final voice = VoiceActivationController(
      source: device,
      loadTemplates: () async => jsonEncode({
        'version': 2,
        'model': 'campplus-cn-v1',
        'reference': reference,
        'wake': jsonDecode(f.templatesJson()),
        'preferSpeaker': true,
      }),
      saveTemplates: (_) async {},
      transcribe: (_) async {
        uploads++;
        return '';
      },
      onWake: () async {},
      recognizeLocalCommand: (_) async =>
          command ? LocalVoiceCommand.stopPlayback : null,
      speakerExtractor: (_) {
        checks++;
        return extract();
      },
    );
    addTearDown(voice.dispose);
    await voice.initialize();
    expect(voice.preferSpeaker, isTrue);
    await voice.monitorDuringReply(
      onLocalCommand: (_) {
        hits++;
        return true;
      },
    );
    Future<void> speak() async {
      device.feed([...f.phrase(), ...f.silence(100)]);
      await f.flush();
    }

    await speak();
    expect(checks, 0);
    command = true;
    await speak();
    expect(checks, 1);
    expect(hits, 0);
    extract = () async => throw const FormatException();
    await speak();
    expect(hits, 0);
    extract = () async => reference;
    await speak();
    expect(hits, 1);
    final pending = Completer<List<double>>();
    extract = () => pending.future;
    await speak();
    expect(checks, 4);
    expect(await voice.resumeAfterReply(), isTrue);
    pending.complete(reference);
    await f.flush();
    expect(hits, 1);
    expect(uploads, 0);
    expect(voice.continuousMode, isTrue);
    await voice.stop();
  });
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
