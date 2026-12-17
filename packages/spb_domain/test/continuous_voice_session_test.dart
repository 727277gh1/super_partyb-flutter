import 'package:spb_domain/spb_domain.dart';
import 'package:test/test.dart';

/// 连续语音会话的纯 Dart 用例。
///
/// 守的是三条不变量：
/// 1. 一轮转写只追加一次，且多轮按顺序拼接；
/// 2. 迟到的结果不能覆盖用户已改过的新版本；
/// 3. 撤销历史与字符总量有界，且撤销只回退语音追加。
void main() {
  group('多轮追加', () {
    test('假 ASR 两轮顺序追加并各消费一次', () {
      final session = ContinuousVoiceSession()..start();
      final first = session.beginUtterance()!;
      expect(
        session.applyTranscript(first, '第一句'),
        VoiceTranscriptOutcome.applied,
      );
      expect(session.text, '第一句');
      expect(session.phase, ContinuousVoicePhase.listening);
      // 同一 token 再回填：不能重复追加。
      expect(
        session.applyTranscript(first, '第一句'),
        VoiceTranscriptOutcome.duplicate,
      );
      expect(session.text, '第一句');

      final second = session.beginUtterance()!;
      expect(second.baseRevision, session.revision);
      expect(
        session.applyTranscript(second, '第二句'),
        VoiceTranscriptOutcome.applied,
      );
      expect(session.text, '第一句\n第二句');

      // 第三轮在已有换行结尾时不再多加一个。
      final third = session.beginUtterance()!;
      session.setText('${session.text}\n');
      expect(
        session.applyTranscript(third, '第三句'),
        VoiceTranscriptOutcome.stale,
        reason: '用户改过草稿后，旧的 baseRevision 已失效',
      );
      final retried = session.beginUtterance()!;
      expect(
        session.applyTranscript(retried, '第三句'),
        VoiceTranscriptOutcome.applied,
      );
      expect(session.text, '第一句\n第二句\n第三句');
    });

    test('重复检测只比较最后一行，忽略前后空白', () {
      final session = ContinuousVoiceSession(initialText: '第一句\n第二句')..start();
      expect(session.isDuplicateOfLastLine('第二句'), isTrue);
      expect(session.isDuplicateOfLastLine(' 第二句 '), isTrue);
      expect(session.isDuplicateOfLastLine('第一句'), isFalse);
      expect(session.isDuplicateOfLastLine('  '), isFalse);
      expect(session.isDuplicateOfLastLine('新句'), isFalse);
    });

    test('没有在途 token 时不能追加', () {
      final session = ContinuousVoiceSession(initialText: '已有内容')..start();
      final token = session.beginUtterance()!;
      expect(session.pendingToken, token);
      expect(session.isProcessing, isTrue);
      expect(session.canListen, isFalse);
      // 伪造一个不同 id 的结果。
      expect(
        session.applyTranscript(
          const VoiceUtteranceToken(utteranceId: 'u99', baseRevision: 0),
          '伪造',
        ),
        VoiceTranscriptOutcome.duplicate,
      );
      expect(session.text, '已有内容');
    });

    test('转写为空视为过期，并回到监听', () {
      final session = ContinuousVoiceSession()..start();
      final token = session.beginUtterance()!;
      expect(
        session.applyTranscript(token, '   '),
        VoiceTranscriptOutcome.stale,
      );
      expect(session.text, '');
      expect(session.phase, ContinuousVoicePhase.listening);
      expect(session.message, contains('没有听清'));
    });
  });

  group('版本失效', () {
    test('等待转写时打字，旧结果被丢弃', () {
      final session = ContinuousVoiceSession(initialText: '三点')..start();
      final token = session.beginUtterance()!;
      session.setText('四点');
      expect(
        session.applyTranscript(token, '改成四点'),
        VoiceTranscriptOutcome.stale,
      );
      expect(session.text, '四点');
      expect(session.revision, 1);
      expect(session.message, contains('已丢弃'));
    });

    test('处理中禁止撤销，避免掩盖在途结果', () {
      final session = ContinuousVoiceSession()..start();
      final first = session.beginUtterance()!;
      session.applyTranscript(first, '一句');
      final second = session.beginUtterance()!;
      expect(session.undo(), isFalse);
      expect(
        session.applyTranscript(second, '二句'),
        VoiceTranscriptOutcome.applied,
      );
      expect(session.undo(), isTrue);
      expect(session.text, '一句');
    });

    test('撤销后再回填旧 token 不会恢复旧快照', () {
      final session = ContinuousVoiceSession()..start();
      final first = session.beginUtterance()!;
      session.applyTranscript(first, '旧的');
      final second = session.beginUtterance()!;
      session.applyTranscript(second, '新的');
      session.undo();
      expect(
        session.applyTranscript(first, '旧的'),
        VoiceTranscriptOutcome.duplicate,
      );
      expect(session.text, '旧的');
    });
  });

  group('撤销历史有界', () {
    test('最多保留 10 个版本，超出后最早的不可撤销', () {
      final session = ContinuousVoiceSession(maxUndoEntries: 10)..start();
      for (var i = 0; i < 12; i++) {
        final token = session.beginUtterance()!;
        session.applyTranscript(token, '第$i句');
      }
      expect(session.undoDepth, 10);
      for (var i = 0; i < 10; i++) {
        expect(session.undo(), isTrue);
      }
      expect(session.hasUndo, isFalse);
      // 10 次撤销回退到第 2 句之后的状态（前两条已被挤出历史）。
      expect(session.text, '第0句\n第1句');
    });

    test('字符预算先到也会淘汰最早版本', () {
      final session = ContinuousVoiceSession(
        maxUndoEntries: 10,
        maxHistoryCharacters: 200,
      )..start();
      final long = '长' * 60;
      for (var i = 0; i < 5; i++) {
        final token = session.beginUtterance()!;
        session.applyTranscript(token, '$long$i');
      }
      expect(session.historyCharacters, lessThanOrEqualTo(200));
      expect(session.undoDepth, lessThan(5));
      expect(session.text, isNotEmpty);
    });

    test('用户编辑不计入撤销历史，只递增版本', () {
      final session = ContinuousVoiceSession()..start();
      session.setText('自己打的');
      expect(session.revision, 1);
      expect(session.hasUndo, isFalse);
    });
  });

  group('相位与提示', () {
    test('默认关闭，显式 start 才进入监听', () {
      final session = ContinuousVoiceSession();
      expect(session.phase, ContinuousVoicePhase.off);
      expect(session.canListen, isFalse);
      session.start();
      expect(session.canListen, isTrue);
    });

    test('暂停/继续不丢草稿，空闲暂停只从监听态生效', () {
      final session = ContinuousVoiceSession()..start();
      session.pause();
      expect(session.phase, ContinuousVoicePhase.paused);
      expect(session.message, contains('草稿已保留'));
      session.resume();
      expect(session.canListen, isTrue);
      session.pauseForIdle();
      expect(session.phase, ContinuousVoicePhase.paused);
      expect(session.message, contains('长时间没有说话'));
      session.resume();
      final token = session.beginUtterance()!;
      expect(
        session.applyTranscript(token, '恢复后的内容'),
        VoiceTranscriptOutcome.applied,
      );
      expect(session.text, '恢复后的内容');
    });

    test('失败保留草稿并回到可重试的监听态', () {
      final session = ContinuousVoiceSession()..start();
      final token = session.beginUtterance()!;
      session.fail('转写失败，请检查网络后重试');
      expect(session.phase, ContinuousVoicePhase.listening);
      expect(session.message, contains('转写失败'));
      expect(session.pendingToken, isNull);
      expect(
        session.applyTranscript(token, '迟到的结果'),
        VoiceTranscriptOutcome.duplicate,
      );
      expect(session.text, isEmpty);
    });

    test('低能量只提示，不改变追加结果', () {
      final session = ContinuousVoiceSession()..start();
      final token = session.beginUtterance()!;
      expect(
        session.applyTranscript(
          token,
          '轻声内容',
          quality: const VoiceCaptureQuality(
            durationMs: 800,
            zeroRatio: 0.1,
            clippedRatio: 0,
            meanRms: 0.004,
          ),
        ),
        VoiceTranscriptOutcome.applied,
      );
      expect(session.text, '轻声内容');
      expect(session.lastQuality?.lowEnergy, isTrue);
      expect(session.message, contains('声音偏小'));
    });

    test('几乎静音的录音只提示，不拒绝草稿', () {
      final session = ContinuousVoiceSession()..start();
      final token = session.beginUtterance()!;
      expect(
        session.applyTranscript(
          token,
          '内容',
          quality: const VoiceCaptureQuality(
            durationMs: 600,
            zeroRatio: 0.95,
            clippedRatio: 0,
            meanRms: 0,
          ),
        ),
        VoiceTranscriptOutcome.applied,
      );
      expect(session.message, contains('几乎静音'));
    });
  });
}
