import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';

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
    expect(voice.speakerReferenceStale, isTrue);
    expect(voice.speakerReferenceWarning, contains('旧版采集处理'));
    expect(voice.diagnosticSnapshot().report, contains('注册声纹：旧版未记录采集版本'));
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
    expect(c.speakerReferenceStale, isFalse);
    expect(c.enrollmentCheck, isNotNull);
    expect(c.enrollmentCheck!.low, isFalse);
    expect(c.enrollmentCheck!.naturalToWake, closeTo(1.0, 1e-9));
    expect(c.speakerReferenceWarning, isNull);
    final savedProfile = jsonDecode(saved) as Map;
    expect(
      savedProfile.keys,
      unorderedEquals([
        'version',
        'model',
        'reference',
        'wake',
        'preferSpeaker',
        'capture',
        'check',
      ]),
    );
    final capture = savedProfile['capture'] as Map;
    expect(capture['version'], speakerCaptureVersion);
    expect(capture['at'], isA<String>());
    expect(capture['input'], isNull);
    expect(capture['aec'], isNull);
    final check = savedProfile['check'] as Map;
    expect(check['naturalToWake'], closeTo(1.0, 1e-9));
    expect(c.diagnosticSnapshot().report, contains('注册自检：自然句↔唤醒'));
    await c.setPreferSpeaker(true);
    final toggled = jsonDecode(saved) as Map;
    expect(toggled['capture'], isA<Map<String, dynamic>>());
    expect(toggled['check'], isA<Map<String, dynamic>>());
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
    expect(c.diagnosticSnapshot().lastSpeakerMatch, isNull);
  });

  test('诊断记录最近一次声纹分数、阈值与失败原因，重复事件合并计数', () async {
    final device = f.FakePcmSource();
    final reference = List.generate(192, (i) => i == 0 ? 1.0 : 0.0);
    final other = List.generate(192, (i) => i == 1 ? 1.0 : 0.0);
    var vector = reference;
    var fail = false;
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
      transcribe: (_) async => '正文',
      onWake: () async {},
      speakerExtractor: (_) async {
        if (fail) throw const FormatException();
        return vector;
      },
    );
    addTearDown(voice.dispose);
    await voice.initialize();
    await voice.startContinuousListening(onLocalCommand: (_) => true);
    Future<void> speak() async {
      device.feed([...f.phrase(), ...f.silence(100)]);
      await f.flush();
    }

    await speak();
    var snapshot = voice.diagnosticSnapshot();
    expect(snapshot.speakerReferenceStale, isTrue);
    expect(snapshot.report, contains('注册声纹：旧版未记录采集版本'));
    expect(snapshot.lastSpeakerMatch!.matched, isTrue);
    expect(snapshot.lastSpeakerMatch!.similarity, closeTo(1.0, 1e-6));
    expect(snapshot.lastSpeakerMatch!.threshold, isIn([0.45, 0.60, 0.72]));
    expect(snapshot.report, contains('最近一次声纹：相似度 1.000 ≥ 阈值'));
    expect(snapshot.events, anyElement(contains('听写声纹：相似度 1.000')));
    expect(snapshot.report, isNot(contains('reference')));
    voice.acknowledgeTranscript(voice.transcriptRevision);

    vector = other;
    await speak();
    snapshot = voice.diagnosticSnapshot();
    expect(snapshot.lastSpeakerMatch!.matched, isFalse);
    expect(snapshot.report, contains('最近一次声纹：相似度 0.000 < 阈值'));
    expect(snapshot.events, anyElement(contains('听写声纹：相似度 0.000')));
    expect(voice.speakerNotice, isNotNull);

    fail = true;
    await speak();
    snapshot = voice.diagnosticSnapshot();
    expect(snapshot.lastSpeakerMatch!.failure, '声纹提取失败');
    expect(snapshot.report, contains('最近一次声纹：未匹配（声纹提取失败）'));
    expect(snapshot.report, isNot(contains('FormatException')));

    // 连续重复的同一事件只保留一条并计数。
    voice.resetNoiseEstimate();
    voice.resetNoiseEstimate();
    expect(
      voice.diagnosticSnapshot().events.last,
      contains('用户重置噪声估计（连续 2 次）'),
    );
    expect(voice.diagnosticSnapshot().events.length, lessThanOrEqualTo(16));
    await voice.stop();
  });

  test('注册自检发现自然句与唤醒不一致时提示重录，但仍保存可用参考', () async {
    final device = f.FakePcmSource();
    String saved = '';
    var calls = 0;
    final wake = List.generate(192, (i) => i == 0 ? 1.0 : 0.0);
    final natural = List.generate(192, (i) => i == 1 ? 1.0 : 0.0);
    final voice = VoiceActivationController(
      source: device,
      loadTemplates: () async => null,
      saveTemplates: (v) async {
        saved = v;
      },
      transcribe: (_) async => '',
      onWake: () async {},
      speakerExtractor: (_) async {
        calls++;
        return calls <= 3 ? wake : natural;
      },
    );
    addTearDown(voice.dispose);
    Future<void> record(int phrases) async {
      await voice.enroll();
      device.feed([
        for (var i = 0; i < phrases; i++) ...f.phrase(),
        ...f.silence(26),
      ]);
      await f.flush();
      expect(voice.phase, VoiceActivationPhase.off);
    }

    for (var i = 0; i < 3; i++) {
      await record(1);
    }
    expect(voice.naturalSample, isTrue);
    await record(2);
    expect(voice.hasSpeaker, isTrue);
    expect(voice.enrollmentCheck!.low, isTrue);
    expect(voice.enrollmentCheck!.naturalToWake, closeTo(0.0, 1e-9));
    expect(voice.speakerReferenceWarning, contains('一致性偏低'));
    final snapshot = voice.diagnosticSnapshot();
    expect(snapshot.enrollmentCheck!.low, isTrue);
    expect(snapshot.report, contains('注册自检：'));
    expect(snapshot.report, contains('偏低，建议重录'));
    expect(snapshot.events, anyElement(contains('注册自检：')));
    final profile = jsonDecode(saved) as Map;
    expect((profile['check'] as Map)['naturalToWake'], closeTo(0.0, 1e-9));
  });

  test('采集版本不一致的旧参考仍可读取但提示重新注册', () async {
    final reference = List.generate(192, (i) => i == 0 ? 1.0 : 0.0);
    final voice = VoiceActivationController(
      source: f.FakePcmSource(),
      loadTemplates: () async => jsonEncode({
        'version': 2,
        'model': 'campplus-cn-v1',
        'reference': reference,
        'wake': jsonDecode(f.templatesJson()),
        'preferSpeaker': true,
        'capture': {
          'version': speakerCaptureVersion + 1,
          'at': '2026-01-02T03:04:05.000Z',
          'input': 'Wired headset',
          'aec': 'reported',
        },
      }),
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
      speakerExtractor: (_) async => reference,
    );
    addTearDown(voice.dispose);
    await voice.initialize();
    expect(voice.preferSpeaker, isTrue);
    expect(voice.speakerReferenceStale, isTrue);
    expect(voice.speakerReferenceWarning, contains('旧版采集处理'));
    expect(voice.enrollmentCapture!.inputDevice, 'Wired headset');
    expect(voice.enrollmentCapture!.aecStatus, AecStatus.reported);
    final report = voice.diagnosticSnapshot().report;
    expect(report, contains('注册声纹：采集版本 v2'));
    expect(report, contains('建议重新注册'));
    expect(report, contains('注册采集：输入设备=Wired headset'));
  });

  test('注册声纹与校验共用首尾静音裁剪', () async {
    final device = f.FakePcmSource();
    final lengths = <int>[];
    final voice = VoiceActivationController(
      source: device,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
      speakerExtractor: (pcm) async {
        lengths.add(pcm.length);
        return List.generate(192, (i) => i == 0 ? 1.0 : 0.0);
      },
    );
    addTearDown(voice.dispose);
    Future<void> record(List<Uint8List> frames) async {
      await voice.enroll();
      device.feed([...frames, ...f.silence(26)]);
      await f.flush();
      expect(voice.phase, VoiceActivationPhase.off);
    }

    final quiet = f.gain(f.phrase().sublist(0, 2), 0.03);
    final body = f.phrase();
    for (var i = 0; i < 3; i++) {
      await record([...quiet, ...body]);
    }
    expect(voice.naturalSample, isTrue);
    await record([...quiet, ...body, ...body]);
    expect(lengths.take(3), everyElement(51 * 640));
    expect(lengths.last, 101 * 640);
  });
}
