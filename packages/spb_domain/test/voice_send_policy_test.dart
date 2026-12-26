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
  bool reentry = false,
  bool unknownAttempt = false,
  int epoch = 0,
  String session = 's1',
  String account = 'user-a',
  int attachmentVersion = 0,
}) => VoiceSendContext(
  accountId: account,
  sessionId: session,
  draftText: draft,
  revision: revision,
  echoedRevision: echoed,
  attachmentVersion: attachmentVersion,
  foreground: foreground,
  processing: processing,
  hasPendingCandidate: pending,
  hasRerecordTarget: rerecord,
  unresolvedReentry: reentry,
  unknownAttempt: unknownAttempt,
  recoveryEpoch: epoch,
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

    test('句首句尾的标点与孤立语气词不影响确认', () {
      for (final raw in [
        '嗯发送',
        '啊，发送',
        '发送，',
        '发送啊',
        '额、确认发送。',
        '诶 发送 ！',
        '，发送，',
        '嗯，啊，发送……',
        '呃确认',
        '哦发出去',
      ]) {
        final match = matchStrictVoiceSend(raw);
        expect(match.matched, isTrue, reason: raw);
      }
    });

    test('清理只在句首句尾，不放松否定/条件/问句/正文判定', () {
      final cases = {
        '嗯不发送': VoiceSendTextViolation.negated,
        '啊，先别发送': VoiceSendTextViolation.negated,
        '嗯发送吗': VoiceSendTextViolation.question,
        '发送啊？': VoiceSendTextViolation.question,
        '嗯如果我说发送就发送': VoiceSendTextViolation.conditional,
        '嗯请帮我发送': VoiceSendTextViolation.extraBody,
        '发送然后关闭窗口': VoiceSendTextViolation.extraBody,
        '发送啊发送': VoiceSendTextViolation.extraBody,
      };
      for (final entry in cases.entries) {
        final match = matchStrictVoiceSend(entry.key);
        expect(match.matched, isFalse, reason: entry.key);
        expect(match.violations, contains(entry.value), reason: entry.key);
      }
    });

    test('只有语气词或只有标点不算确认', () {
      for (final raw in ['嗯', '啊，', '。', '……', '嗯，啊']) {
        final match = matchStrictVoiceSend(raw);
        expect(match.matched, isFalse, reason: raw);
      }
    });

    test('句中的语气词仍算额外正文（只剥句首句尾）', () {
      for (final raw in ['发嗯送', '发啊送', '确嗯认']) {
        final match = matchStrictVoiceSend(raw);
        expect(match.matched, isFalse, reason: raw);
        expect(
          match.violations,
          contains(VoiceSendTextViolation.extraBody),
          reason: raw,
        );
      }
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

  group('重输/未知事务与旧授权失效', () {
    test('未完成重输不能授权：即使整句是纯确认', () {
      final auth = authorizeVoiceSend(
        settings: _enabled,
        context: _context(reentry: true),
        rawTranscript: '发送',
      );
      expect(auth.allowed, isFalse);
      expect(auth.rejection, VoiceSendRejection.reentryUnresolved);
      expect(auth.match!.matched, isTrue, reason: '不是句子不合法，而是状态未就绪');
    });

    test('存在未知受理结果不能授权：只能按原键重试', () {
      final auth = authorizeVoiceSend(
        settings: _enabled,
        context: _context(unknownAttempt: true),
        rawTranscript: '发送',
      );
      expect(auth.allowed, isFalse);
      expect(auth.rejection, VoiceSendRejection.unknownSubmission);
    });

    test('跳过使旧授权失效：重输轮次变化后不能再用', () {
      final auth = authorizeVoiceSend(
        settings: _enabled,
        context: _context(),
        rawTranscript: '发送',
      );
      expect(auth.allowed, isTrue);
      expect(auth.validFor(_context()), isTrue, reason: '同一上下文仍可认领');

      final reentry = VoiceReentrySession();
      expect(reentry.epoch, 0);
      reentry.begin(
        utteranceId: 'u1',
        baseRevision: 0,
        originalText: '改成四点',
        reason: VoiceReentryReason.unknown,
      );
      expect(reentry.epoch, 1, reason: '重输轮次递增');
      expect(
        auth.validFor(_context(epoch: reentry.epoch)),
        isFalse,
        reason: '轮次变化后旧授权失效',
      );

      expect(reentry.skip(), isTrue);
      expect(reentry.epoch, 2);
      expect(auth.validFor(_context(epoch: reentry.epoch)), isFalse);
    });

    test('改稿使旧授权失效：正文/版本/会话任一变化都不再有效', () {
      final auth = authorizeVoiceSend(
        settings: _enabled,
        context: _context(),
        rawTranscript: '发送',
      );
      expect(auth.allowed, isTrue);
      expect(
        auth.validFor(_context(revision: 4, echoed: 4)),
        isFalse,
        reason: '版本变化（用户追加/撤销/改写）后旧确认不能复用',
      );
      expect(
        auth.validFor(_context(draft: '明天下午四点开会')),
        isFalse,
        reason: '正文变化后旧确认不能复用',
      );
      expect(auth.validFor(_context(session: 's2')), isFalse);
    });

    test('确认后切账号或更换附件必须重新授权', () {
      final auth = authorizeVoiceSend(
        settings: _enabled,
        context: _context(attachmentVersion: 2),
        rawTranscript: '确认发送',
      );
      expect(auth.validFor(_context(attachmentVersion: 2)), isTrue);
      expect(auth.validFor(_context(attachmentVersion: 3)), isFalse);
      expect(
        auth.validFor(_context(account: 'user-b', attachmentVersion: 2)),
        isFalse,
      );
    });

    test('授权记录所绑定的正文与版本', () {
      final auth = authorizeVoiceSend(
        settings: _enabled,
        context: _context(),
        rawTranscript: '发送',
      );
      expect(auth.draftText, '明天下午三点开会');
      expect(auth.revision, 3);
      expect(auth.sessionId, 's1');
      expect(auth.recoveryEpoch, 0);
      expect(
        const VoiceSendAuthorization(allowed: false).validFor(_context()),
        isFalse,
        reason: '未授权的凭据永不可用',
      );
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

  group('助手页交付形态偏好（§11.46）', () {
    test('默认语音形态；只有显式的 text 才用文字形态', () {
      expect(
        const VoiceSendPreferences().handsFreeDeliveryMode,
        VoiceHandsFreeDeliveryMode.voice,
      );
      expect(
        VoiceSendPreferences.fromStored().handsFreeDeliveryMode,
        VoiceHandsFreeDeliveryMode.voice,
      );
      expect(
        VoiceSendPreferences.fromStored(handsFreeDeliveryMode: 'text')
            .handsFreeDeliveryMode,
        VoiceHandsFreeDeliveryMode.text,
      );
    });

    test('读不出来的旧值退回语音形态，不抛异常也不改别的偏好', () {
      final prefs = VoiceSendPreferences.fromStored(
        mode: 'strictConfirmation',
        handsFreeTtsEnabled: true,
        handsFreeDeliveryMode: 'weird-value',
      );
      expect(prefs.handsFreeDeliveryMode, VoiceHandsFreeDeliveryMode.voice);
      expect(prefs.handsFreeTtsEnabled, isTrue);
      expect(prefs.mode, VoiceSendMode.strictConfirmation);
    });

    test('copyWith 只改交付形态，键按账号隔离', () {
      final prefs = const VoiceSendPreferences(handsFreeStatusTtsEnabled: true)
          .copyWith(handsFreeDeliveryMode: VoiceHandsFreeDeliveryMode.text);
      expect(prefs.handsFreeDeliveryMode, VoiceHandsFreeDeliveryMode.text);
      expect(prefs.handsFreeStatusTtsEnabled, isTrue);
      expect(
        voiceHandsFreeDeliveryPreferenceKey('user-a'),
        isNot(voiceHandsFreeDeliveryPreferenceKey('user-b')),
      );
    });
  });
}
