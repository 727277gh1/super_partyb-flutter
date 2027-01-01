import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

import 'voice_activation_test.dart' as f;

void main() {
  test('回复口令只对命中项筛声纹，拒绝异声、错误和迟到结果，始终不转写', () async {
    final device = f.FakePcmSource();
    final reference = List.generate(
      speakerEmbeddingDim,
      (i) => i == 0 ? 1.0 : 0.0,
    );
    final other = List.generate(speakerEmbeddingDim, (i) => i == 1 ? 1.0 : 0.0);
    var command = false;
    var checks = 0, hits = 0, uploads = 0;
    Future<List<double>> Function() extract = () async => other;
    final voice = VoiceActivationController(
      source: device,
      loadTemplates: () async => jsonEncode({
        'version': 2,
        'model': 'eres2net-base-cn-v1',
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
          List.generate(
            speakerEmbeddingDim,
            (i) => i == (same ? 0 : 1) ? 1.0 : 0.0,
          ),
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
    pending.complete(
      List.generate(speakerEmbeddingDim, (i) => i == 0 ? 1.0 : 0.0),
    );
    await f.flush();
    expect(uploads, 1, reason: '已停止的验证不可上传录音');
    await c.clearTemplates();
    expect(c.hasSpeaker, isFalse);
    expect(saved, '[]');
    expect(c.diagnosticSnapshot().lastSpeakerMatch, isNull);
  });

  test('诊断记录最近一次声纹分数、阈值与失败原因，重复事件合并计数', () async {
    final device = f.FakePcmSource();
    final reference = List.generate(
      speakerEmbeddingDim,
      (i) => i == 0 ? 1.0 : 0.0,
    );
    final other = List.generate(speakerEmbeddingDim, (i) => i == 1 ? 1.0 : 0.0);
    var vector = reference;
    var fail = false;
    final voice = VoiceActivationController(
      source: device,
      loadTemplates: () async => jsonEncode({
        'version': 2,
        'model': 'eres2net-base-cn-v1',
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
    expect(snapshot.lastSpeakerMatch!.threshold, isIn([0.20, 0.30, 0.40]));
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
    final wake = List.generate(speakerEmbeddingDim, (i) => i == 0 ? 1.0 : 0.0);
    final natural = List.generate(
      speakerEmbeddingDim,
      (i) => i == 1 ? 1.0 : 0.0,
    );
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
    final reference = List.generate(
      speakerEmbeddingDim,
      (i) => i == 0 ? 1.0 : 0.0,
    );
    final voice = VoiceActivationController(
      source: f.FakePcmSource(),
      loadTemplates: () async => jsonEncode({
        'version': 2,
        'model': 'eres2net-base-cn-v1',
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
        return List.generate(speakerEmbeddingDim, (i) => i == 0 ? 1.0 : 0.0);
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

  test('播报结束后 600 ms 内起句按回声尾丢弃，过窗后正常收句', () async {
    final device = f.FakePcmSource();
    var now = DateTime.utc(2026, 1, 1, 12);
    var hits = 0, uploads = 0;
    final voice = VoiceActivationController(
      source: device,
      loadTemplates: () async => f.templatesJson(),
      saveTemplates: (_) async {},
      transcribe: (_) async {
        uploads++;
        return '正文';
      },
      onWake: () async {},
      recognizeLocalCommand: (_) async => LocalVoiceCommand.cancelWait,
      now: () => now,
    );
    addTearDown(voice.dispose);
    await voice.initialize();
    await voice.startContinuousListening(
      onLocalCommand: (_) {
        hits++;
        return true;
      },
    );
    voice.noteReplyPlaybackEnded();
    now = now.add(const Duration(milliseconds: 300));
    device.feed([...f.phrase(), ...f.silence(100)]);
    await f.flush();
    expect(hits, 0, reason: '回声尾里的句子不能当口令');
    expect(uploads, 0, reason: '也不能送去 ASR');
    expect(voice.error, contains('刚结束播报'));
    now = now.add(const Duration(milliseconds: 600));
    device.feed([...f.phrase(), ...f.silence(100)]);
    await f.flush();
    expect(hits, 1, reason: '超过 600 ms 后恢复正常收句');
    expect(uploads, 0);
    await voice.stop();
  });

  test('播报期口令能量闸：弱信号不跑口令识别与声纹，正常音量仍可用', () async {
    final device = f.FakePcmSource();
    final reference = List.generate(
      speakerEmbeddingDim,
      (i) => i == 0 ? 1.0 : 0.0,
    );
    var probes = 0, checks = 0, ignored = 0;
    final voice = VoiceActivationController(
      source: device,
      loadTemplates: () async => jsonEncode({
        'version': 2,
        'model': 'eres2net-base-cn-v1',
        'reference': reference,
        'wake': jsonDecode(f.templatesJson()),
        'preferSpeaker': true,
      }),
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
      recognizeLocalCommand: (_) async {
        probes++;
        return LocalVoiceCommand.stopPlayback;
      },
      speakerExtractor: (_) async {
        checks++;
        return reference;
      },
    );
    addTearDown(voice.dispose);
    await voice.initialize();
    await voice.monitorDuringReply(
      onLocalCommand: (_) => true,
      onIgnoredUtterance: () => ignored++,
    );
    // 数字静音把底噪估计压到地板后，0.0007 RMS 的弱周期信号能过逐帧 VAD，
    // 但过不了头部能量闸（约 0.001）。
    device.feed(f.silence(40));
    device.feed([
      ...f.gain(f.phrase().sublist(0, 5), 0.0046),
      ...f.silence(70),
    ]);
    await f.flush();
    expect(probes, 0, reason: '能量不足就不跑本地口令');
    expect(checks, 0, reason: '也不跑 CAM++');
    expect(ignored, 1);
    device.feed([...f.phrase(), ...f.silence(100)]);
    await f.flush();
    expect(probes, 1);
    expect(checks, 1);
    await voice.stop();
  });

  test('短窗声纹只接受不拒绝：证据不足提示说长一点而不是判为他人', () async {
    final device = f.FakePcmSource();
    final reference = List.generate(
      speakerEmbeddingDim,
      (i) => i == 0 ? 1.0 : 0.0,
    );
    final other = List.generate(speakerEmbeddingDim, (i) => i == 1 ? 1.0 : 0.0);
    var uploads = 0;
    final voice = VoiceActivationController(
      source: device,
      loadTemplates: () async => jsonEncode({
        'version': 2,
        'model': 'eres2net-base-cn-v1',
        'reference': reference,
        'wake': jsonDecode(f.templatesJson()),
        'preferSpeaker': true,
      }),
      saveTemplates: (_) async {},
      transcribe: (_) async {
        uploads++;
        return '正文';
      },
      onWake: () async {},
      speakerExtractor: (_) async => other,
    );
    addTearDown(voice.dispose);
    await voice.initialize();
    await voice.startContinuousListening(onLocalCommand: (_) => true);
    // 0.5 秒有声：短窗单边判决下低分只能记证据不足。
    device.feed([...f.phrase().sublist(0, 25), ...f.silence(100)]);
    await f.flush();
    expect(uploads, 0);
    expect(voice.speakerNotice, startsWith('语音太短，未能确认是本人'));
    expect(voice.diagnosticSnapshot().lastSpeakerMatch!.insufficient, isTrue);
    // 满 1 秒后同样低分就是拒绝，文案回到「未能确认是本人」。
    device.feed([...f.phrase(), ...f.silence(100)]);
    await f.flush();
    expect(uploads, 0);
    expect(voice.speakerNotice, '未能确认是本人，本句未上传或发送；请再说一次');
    expect(voice.diagnosticSnapshot().lastSpeakerMatch!.insufficient, isFalse);
    await voice.stop();
  });

  test('换模型后的旧档案：唤醒模板保留，旧声纹参考不沿用并提示重注册', () async {
    final voice = VoiceActivationController(
      source: f.FakePcmSource(),
      loadTemplates: () async => jsonEncode({
        'version': 2,
        'model': 'campplus-cn-v1',
        'reference': List.generate(192, (i) => i == 0 ? 1.0 : 0.0),
        'wake': jsonDecode(f.templatesJson()),
        'preferSpeaker': true,
      }),
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
      speakerExtractor: (_) async =>
          List.generate(speakerEmbeddingDim, (i) => i == 0 ? 1.0 : 0.0),
    );
    addTearDown(voice.dispose);
    await voice.initialize();
    expect(voice.error, isNull, reason: '旧模型档案不能变成「无法读取唤醒模板」');
    expect(voice.templates.length, 3, reason: '唤醒模板与模型无关，继续可用');
    expect(voice.hasSpeaker, isFalse, reason: '旧模型参考不能拿去比新模型特征');
    expect(voice.preferSpeaker, isFalse);
    expect(voice.speakerModelChanged, isTrue);
    expect(voice.speakerReferenceWarning, contains('声纹模型已更新'));
    expect(
      voice.diagnosticSnapshot().report,
      contains('声纹模型：已更新（$speakerModelId）'),
    );
    // 重新注册后写入当前模型 id，提示消失。
    String? saved;
    final reEnroll = VoiceActivationController(
      source: f.FakePcmSource(),
      loadTemplates: () async => saved,
      saveTemplates: (v) async => saved = v,
      transcribe: (_) async => '',
      onWake: () async {},
      speakerExtractor: (_) async =>
          List.generate(speakerEmbeddingDim, (i) => i == 0 ? 1.0 : 0.0),
    );
    addTearDown(reEnroll.dispose);
    final device = reEnroll.source as f.FakePcmSource;
    await reEnroll.initialize();
    Future<void> record([int phrases = 1]) async {
      await reEnroll.enroll();
      device.feed([
        for (var i = 0; i < phrases; i++) ...f.phrase(),
        ...f.silence(26),
      ]);
      await f.flush();
      expect(reEnroll.phase, VoiceActivationPhase.off);
    }

    for (var i = 0; i < 3; i++) {
      await record();
    }
    await record(2);
    final profile = jsonDecode(saved!) as Map;
    expect(profile['model'], speakerModelId);
    expect(profile['model'], 'eres2net-base-cn-v1');
    expect((profile['reference'] as List).length, speakerEmbeddingDim);
  });
}
