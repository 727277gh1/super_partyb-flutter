import 'package:spb_domain/spb_domain.dart';
import 'package:test/test.dart';

VoiceSendContext _context({
  int revision = 3,
  int echoed = 3,
  String draft = '明天下午三点开会',
  bool foreground = true,
  bool processing = false,
  bool pending = false,
  bool rerecord = false,
}) => VoiceSendContext(
  accountId: 'user-a',
  sessionId: 's1',
  draftText: draft,
  revision: revision,
  echoedRevision: echoed,
  attachmentVersion: 0,
  foreground: foreground,
  processing: processing,
  hasPendingCandidate: pending,
  hasRerecordTarget: rerecord,
);

const _enabled = VoiceSendSettings(enabled: true);
const _voiceprintEnabled = VoiceSendSettings(
  enabled: true,
  voiceprintFilterEnabled: true,
);

void main() {
  group('严格发送闭集', () {
    for (final phrase in strictVoiceSendPhrases) {
      test('$phrase 命中（含句末标点）', () {
        for (final raw in ['$phrase。', '$phrase！', '$phrase.']) {
          final match = matchStrictVoiceSend(raw);
          expect(match.matched, isTrue, reason: raw);
          expect(match.phrase, phrase);
        }
      });
    }

    test('否定/条件/疑问/引用/额外正文均拒绝', () {
      final cases = {
        '不发送': VoiceSendTextViolation.negated,
        '不要发送。': VoiceSendTextViolation.negated,
        '如果我说发送就发送': VoiceSendTextViolation.conditional,
        '发送？': VoiceSendTextViolation.question,
        '发送吗': VoiceSendTextViolation.question,
        '把“发送”翻译一下': VoiceSendTextViolation.quoted,
        '请帮我发送': VoiceSendTextViolation.extraBody,
        '发送然后关闭窗口': VoiceSendTextViolation.extraBody,
        '发送发送': VoiceSendTextViolation.extraBody,
      };
      for (final entry in cases.entries) {
        final match = matchStrictVoiceSend(entry.key);
        expect(match.matched, isFalse, reason: entry.key);
        expect(match.violations, contains(entry.value), reason: entry.key);
      }
    });

    test('空句不算确认', () {
      final match = matchStrictVoiceSend('   ');
      expect(match.matched, isFalse);
      expect(match.violations, contains(VoiceSendTextViolation.empty));
    });
  });

  group('授权绑定', () {
    test('显式开启 + 当前版本回显才允许', () {
      final auth = authorizeVoiceSend(
        settings: _enabled,
        context: _context(),
        rawTranscript: '发送',
      );
      expect(auth.allowed, isTrue);
      expect(auth.match!.phrase, '发送');
    });

    test('未启用默认关闭', () {
      final auth = authorizeVoiceSend(
        settings: const VoiceSendSettings(),
        context: _context(),
        rawTranscript: '发送',
      );
      expect(auth.allowed, isFalse);
      expect(auth.rejection, VoiceSendRejection.disabled);
    });

    test('空草稿不发送', () {
      final auth = authorizeVoiceSend(
        settings: _enabled,
        context: _context(draft: '  '),
        rawTranscript: '发送',
      );
      expect(auth.rejection, VoiceSendRejection.emptyDraft);
    });

    test('过期版本/未回显拒绝', () {
      expect(
        authorizeVoiceSend(
          settings: _enabled,
          context: _context(revision: 4),
          rawTranscript: '发送',
        ).rejection,
        VoiceSendRejection.notEchoed,
      );
      expect(
        authorizeVoiceSend(
          settings: _enabled,
          context: _context(echoed: 2),
          rawTranscript: '发送',
        ).rejection,
        VoiceSendRejection.notEchoed,
      );
    });

    test('未解决候选/重录目标/处理中/后台均拒绝', () {
      expect(
        authorizeVoiceSend(
          settings: _enabled,
          context: _context(pending: true),
          rawTranscript: '发送',
        ).rejection,
        VoiceSendRejection.pendingCandidate,
      );
      expect(
        authorizeVoiceSend(
          settings: _enabled,
          context: _context(rerecord: true),
          rawTranscript: '发送',
        ).rejection,
        VoiceSendRejection.rerecordTarget,
      );
      expect(
        authorizeVoiceSend(
          settings: _enabled,
          context: _context(processing: true),
          rawTranscript: '发送',
        ).rejection,
        VoiceSendRejection.processing,
      );
      expect(
        authorizeVoiceSend(
          settings: _enabled,
          context: _context(foreground: false),
          rawTranscript: '发送',
        ).rejection,
        VoiceSendRejection.notForeground,
      );
    });

    test('声纹过滤开启：未知/不匹配都拒绝，不伪造本人', () {
      for (final evidence in [
        VoiceprintEvidence.unknown,
        VoiceprintEvidence.notRequested,
        VoiceprintEvidence.mismatched,
      ]) {
        final auth = authorizeVoiceSend(
          settings: _voiceprintEnabled,
          context: _context(),
          rawTranscript: '发送',
          voiceprint: evidence,
        );
        expect(auth.allowed, isFalse, reason: evidence.name);
        expect(
          auth.rejection,
          evidence == VoiceprintEvidence.mismatched
              ? VoiceSendRejection.voiceprintMismatch
              : VoiceSendRejection.voiceprintUnknown,
        );
      }
      expect(
        authorizeVoiceSend(
          settings: _voiceprintEnabled,
          context: _context(),
          rawTranscript: '发送',
          voiceprint: VoiceprintEvidence.matched,
        ).allowed,
        isTrue,
      );
    });

    test('重复授权：版本变化后旧确认失效', () {
      final first = authorizeVoiceSend(
        settings: _enabled,
        context: _context(revision: 3),
        rawTranscript: '发送',
      );
      expect(first.allowed, isTrue);
      // 发送本身会递增草稿/事务版本；再拿同一句确认不能授权第二次。
      final second = authorizeVoiceSend(
        settings: _enabled,
        context: _context(revision: 4, echoed: 3),
        rawTranscript: '发送',
      );
      expect(second.allowed, isFalse);
      expect(second.rejection, VoiceSendRejection.notEchoed);
    });
  });

  group('自然语言 shadow 门控', () {
    test('默认无校准：只 shadow，不执行', () {
      const gate = NaturalLanguageSendGate();
      expect(gate.canEnforce, isFalse);
      final shadow = gate.evaluate('就按这个发出去吧');
      expect(shadow.wouldSend, isTrue);
      expect(shadow.enforced, isFalse);
      expect(shadow.reason, contains('Jev'));
    });

    test('只有 Jev 校准或只有本地规则都不能 enforce', () {
      for (final calibration in [
        const VoiceSendCalibrationEvidence(jevCalibrationCandidate: true),
        const VoiceSendCalibrationEvidence(reviewedLocalRules: true),
      ]) {
        final gate = NaturalLanguageSendGate(
          calibration: calibration,
          enforceEnabled: true,
        );
        expect(gate.canEnforce, isFalse);
        expect(gate.evaluate('发出去吧').enforced, isFalse);
      }
    });

    test('两项证据齐全但开关未开仍只 shadow', () {
      const gate = NaturalLanguageSendGate(
        calibration: VoiceSendCalibrationEvidence(
          jevCalibrationCandidate: true,
          reviewedLocalRules: true,
        ),
      );
      expect(gate.canEnforce, isFalse);
      final shadow = gate.evaluate('发出去吧');
      expect(shadow.enforced, isFalse);
      expect(shadow.reason, contains('开关'));
    });

    test('shadow 不把严格确认误算成自然语言发送', () {
      const gate = NaturalLanguageSendGate();
      expect(gate.evaluate('发送').wouldSend, isFalse);
      expect(gate.evaluate('不发送').wouldSend, isFalse);
    });
  });
}
