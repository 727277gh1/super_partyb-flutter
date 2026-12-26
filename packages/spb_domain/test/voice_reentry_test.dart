import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

/// 本句暂存与无法识别后的重输（§6.124 §7）。
///
/// 守的是四条：
/// 1. 暂存不写草稿、不递增版本，明确追加才落地且只落地一次；
/// 2. 迟到/重复响应与草稿被改都不能写入正文；
/// 3. unknown 后草稿保持原样，重说成功只应用新句子一次；
/// 4. 重输上下文有界、可清空，不跨会话残留。

VoiceUtteranceToken _speak(ContinuousVoiceSession voice) {
  final token = voice.beginUtterance();
  expect(token, isNotNull, reason: '监听态才能开始一句');
  return token!;
}

void main() {
  group('本句暂存', () {
    test('暂存不改草稿与版本，明确追加才写入一次', () {
      final voice = ContinuousVoiceSession()..start();
      final token = _speak(voice);

      final staged = voice.stageTranscript(token, '  明天下午三点开会  ');
      expect(staged, VoiceStageOutcome.staged);
      expect(voice.text, isEmpty, reason: '决策落地前不能写正文');
      expect(voice.revision, 0, reason: '暂存不递增版本');
      expect(voice.phase, ContinuousVoicePhase.processing);
      expect(voice.staged!.text, '明天下午三点开会', reason: '暂存保留去掉首尾空白的本句');

      expect(
        voice.commitStaged(expectedUtteranceId: token.utteranceId),
        VoiceCommitOutcome.applied,
      );
      expect(voice.text, '明天下午三点开会');
      expect(voice.revision, 1);
      expect(voice.phase, ContinuousVoicePhase.listening);
      expect(voice.hasUndo, isTrue, reason: '追加仍可撤销');
      expect(voice.staged, isNull);
    });

    test('同一 token 重复暂存只消费一次', () {
      final voice = ContinuousVoiceSession()..start();
      final token = _speak(voice);

      expect(voice.stageTranscript(token, '第一句'), VoiceStageOutcome.staged);
      expect(
        voice.stageTranscript(token, '第一句'),
        VoiceStageOutcome.duplicate,
        reason: '重复转写不能覆盖或叠加暂存',
      );
      expect(voice.text, isEmpty);
    });

    test('重复提交只应用一次，迟到响应不覆盖更新的暂存句', () {
      final voice = ContinuousVoiceSession()..start();
      final first = _speak(voice);
      expect(voice.stageTranscript(first, '旧句'), VoiceStageOutcome.staged);
      voice.releaseStaged();

      final second = _speak(voice);
      expect(voice.stageTranscript(second, '新句'), VoiceStageOutcome.staged);

      expect(
        voice.commitStaged(expectedUtteranceId: first.utteranceId),
        VoiceCommitOutcome.stale,
        reason: '旧响应不得覆盖新暂存',
      );
      expect(voice.staged!.utteranceId, second.utteranceId);

      expect(
        voice.commitStaged(expectedUtteranceId: second.utteranceId),
        VoiceCommitOutcome.applied,
      );
      expect(voice.text, '新句');
      expect(
        voice.commitStaged(expectedUtteranceId: second.utteranceId),
        VoiceCommitOutcome.noStaged,
        reason: '同一响应只消费一次',
      );
      expect(voice.text, '新句', reason: '重复响应不能重复追加');
    });

    test('暂存后草稿被手动改：提交过期，保留用户自己改的版本', () {
      final voice = ContinuousVoiceSession()..start();
      final token = _speak(voice);
      expect(voice.stageTranscript(token, '四点开会'), VoiceStageOutcome.staged);

      voice.setText('手动改成了五点');
      expect(voice.revision, 1);

      expect(
        voice.commitStaged(expectedUtteranceId: token.utteranceId),
        VoiceCommitOutcome.stale,
      );
      expect(voice.text, '手动改成了五点');
      expect(voice.staged, isNull);
      expect(voice.phase, ContinuousVoicePhase.listening);
    });

    test('空转写不暂存，回到监听并提示重说', () {
      final voice = ContinuousVoiceSession()..start();
      final token = _speak(voice);

      expect(voice.stageTranscript(token, '   '), VoiceStageOutcome.empty);
      expect(voice.text, isEmpty);
      expect(voice.staged, isNull);
      expect(voice.phase, ContinuousVoicePhase.listening);
      expect(voice.message, contains('没有听清'));
    });

    test('停止会话清空暂存，但不改草稿', () {
      final voice = ContinuousVoiceSession(initialText: '三点开会')..start();
      final token = _speak(voice);
      expect(voice.stageTranscript(token, '改成四点'), VoiceStageOutcome.staged);

      voice.stop();
      expect(voice.staged, isNull);
      expect(voice.text, '三点开会');
      expect(voice.phase, ContinuousVoicePhase.off);
    });
  });

  group('无法识别后的重输', () {
    test('unknown 后草稿不变；重说成功只应用新句子一次', () {
      final voice = ContinuousVoiceSession(initialText: '三点开会')..start();
      final first = _speak(voice);
      expect(voice.stageTranscript(first, '改成四点'), VoiceStageOutcome.staged);

      final before = voice.text;
      voice.releaseStaged();
      expect(voice.text, before, reason: '未识别的句子不能混入正文');
      expect(voice.staged, isNull);
      expect(voice.phase, ContinuousVoicePhase.listening, reason: '恢复接收重说');

      final reentry = VoiceReentrySession();
      final problem = reentry.begin(
        utteranceId: first.utteranceId,
        baseRevision: first.baseRevision,
        originalText: '改成四点',
        reason: VoiceReentryReason.unknown,
        intent: VoiceIntent.unknown,
      );
      expect(problem.problemId, 'vr1');
      expect(problem.attempts, 1);
      expect(reentry.hasUnresolved, isTrue);

      final second = _speak(voice);
      expect(voice.stageTranscript(second, '四点开会'), VoiceStageOutcome.staged);
      expect(
        voice.commitStaged(expectedUtteranceId: second.utteranceId),
        VoiceCommitOutcome.applied,
      );
      expect(voice.text, '三点开会\n四点开会');
      expect(voice.text, isNot(contains('改成四点')), reason: '原句绝不进正文');
      expect(reentry.accept(), isTrue);
      expect(reentry.hasUnresolved, isFalse);
    });

    test('连续两次 unknown 保留当前问题，不自动跳过', () {
      final reentry = VoiceReentrySession();
      reentry.begin(
        utteranceId: 'u1',
        baseRevision: 0,
        originalText: '嗯嗯那个',
        reason: VoiceReentryReason.unknown,
      );
      final second = reentry.begin(
        utteranceId: 'u2',
        baseRevision: 0,
        originalText: '还是没听懂',
        reason: VoiceReentryReason.unknown,
      );
      expect(reentry.hasUnresolved, isTrue, reason: '失败不能隐式跳过');
      expect(second.attempts, 2);
      expect(reentry.problem!.utteranceId, 'u2', reason: '只保留最新一个问题');
    });

    test('原文有界：超长只截断上下文，不写入正文', () {
      final reentry = VoiceReentrySession(maxOriginalCharacters: 5);
      final problem = reentry.begin(
        utteranceId: 'u1',
        baseRevision: 0,
        originalText: '一二三四五六七',
        reason: VoiceReentryReason.serviceFailure,
        failure: 'timeout',
      );
      expect(problem.originalText, '一二三四五');
      expect(problem.failure, 'timeout');
    });

    test('明确跳过只关闭当前问题：不删正文、不撤销已生效操作', () {
      final voice = ContinuousVoiceSession(initialText: '三点开会')..start();
      final token = _speak(voice);
      voice.stageTranscript(token, '改成四点');
      voice.releaseStaged();
      final reentry = VoiceReentrySession();
      reentry.begin(
        utteranceId: token.utteranceId,
        baseRevision: token.baseRevision,
        originalText: '改成四点',
        reason: VoiceReentryReason.unknown,
      );
      expect(reentry.hasUnresolved, isTrue);

      expect(reentry.skip(), isTrue);
      expect(reentry.hasUnresolved, isFalse);
      expect(reentry.problem, isNull);
      expect(voice.text, '三点开会', reason: '跳过不删、不改正文');
      expect(voice.revision, 0, reason: '跳过不是草稿操作');
    });

    test('重录待说明与失败重说：上下文可替换、不累积', () {
      final reentry = VoiceReentrySession();
      reentry.begin(
        utteranceId: 'u1',
        baseRevision: 0,
        originalText: '记得带电脑',
        reason: VoiceReentryReason.rerecordPending,
        intent: VoiceIntent.rerecord,
      );
      expect(reentry.problem!.reason, VoiceReentryReason.rerecordPending);
      expect(reentry.problem!.originalText, '记得带电脑');

      // 改写失败后重说成功：同一个问题被替换并以新句子结束。
      final failed = reentry.begin(
        utteranceId: 'u2',
        baseRevision: 0,
        originalText: '改成四点',
        reason: VoiceReentryReason.serviceFailure,
        failure: 'timeout',
      );
      expect(failed.attempts, 2, reason: '只保留一个当前问题');
      expect(reentry.accept(), isTrue);
      expect(reentry.hasUnresolved, isFalse);
    });

    test('恢复轮次只在实际变化时递增（供发送授权绑定）', () {
      final reentry = VoiceReentrySession();
      expect(reentry.epoch, 0);
      expect(reentry.accept(), isFalse, reason: '没有问题时不递增');
      expect(reentry.skip(), isFalse);
      reentry.clear();
      expect(reentry.epoch, 0);

      reentry.begin(
        utteranceId: 'u1',
        baseRevision: 0,
        originalText: '改成四点',
        reason: VoiceReentryReason.unknown,
      );
      expect(reentry.epoch, 1);
      expect(reentry.skip(), isTrue);
      expect(reentry.epoch, 2);
      // 重复 clear 不改变轮次：否则空闲清理会无故作废刚刚发放的授权。
      reentry.clear();
      expect(reentry.epoch, 2);
    });

    test('清空上下文不触碰草稿', () {
      final voice = ContinuousVoiceSession(initialText: '三点开会')..start();
      final reentry = VoiceReentrySession();
      reentry.begin(
        utteranceId: 'u1',
        baseRevision: 0,
        originalText: '改成四点',
        reason: VoiceReentryReason.unknown,
      );
      reentry.clear();
      expect(reentry.hasUnresolved, isFalse);
      expect(voice.text, '三点开会');
    });
  });
}
