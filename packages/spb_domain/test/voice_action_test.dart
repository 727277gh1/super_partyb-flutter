import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';
import 'package:spb_domain/spb_domain.dart';

VoiceActionEntity _audio(int n) => VoiceActionEntity(
  id: 'audio-$n',
  type: VoiceActionEntityType.audio,
  ordinal: n,
  label: '第$n段',
);

VoiceActionEntity _history(int n) => VoiceActionEntity(
  id: 'turn-$n',
  type: VoiceActionEntityType.history,
  ordinal: n,
  label: '第$n轮',
);

VoiceActionEntity _attachment(int n, String name) => VoiceActionEntity(
  id: 'att:${n - 1}',
  type: VoiceActionEntityType.attachment,
  ordinal: n,
  label: name,
  aliases: [name],
);

VoiceActionSnapshot _snapshot({
  Set<VoiceUiAction> available = const {
    VoiceUiAction.replyPlaySegment,
    VoiceUiAction.replyReplay,
    VoiceUiAction.historySelect,
    VoiceUiAction.attachmentRemove,
    VoiceUiAction.editUndo,
    VoiceUiAction.capturePause,
  },
  List<VoiceActionEntity> audio = const [],
  List<VoiceActionEntity> history = const [],
  List<VoiceActionEntity> attachments = const [],
}) => VoiceActionSnapshot(
  available: available,
  entities: {
    VoiceActionEntityType.audio: audio,
    VoiceActionEntityType.history: history,
    VoiceActionEntityType.attachment: attachments,
  },
);

void main() {
  group('序号解析', () {
    test('阿拉伯数字与中文数字', () {
      expect(parseVoiceOrdinal('2'), 2);
      expect(parseVoiceOrdinal('二'), 2);
      expect(parseVoiceOrdinal('两'), 2);
      expect(parseVoiceOrdinal('十'), 10);
      expect(parseVoiceOrdinal('十一'), 11);
      expect(parseVoiceOrdinal('二十三'), 23);
      expect(parseVoiceOrdinal('一百零二'), 102);
      expect(parseVoiceOrdinal('0'), isNull);
      expect(parseVoiceOrdinal('零'), isNull);
      expect(parseVoiceOrdinal('abc'), isNull);
    });
  });

  group('无参动作别名', () {
    test('可用时精确匹配，不可用时不拦截', () {
      final snapshot = _snapshot(
        available: {VoiceUiAction.capturePause, VoiceUiAction.editUndo},
      );
      final pause = parseVoiceAction('请帮我暂停监听。', snapshot);
      expect(pause, isA<VoiceActionMatched>());
      expect(
        (pause as VoiceActionMatched).command.action,
        VoiceUiAction.capturePause,
      );
      final undo = parseVoiceAction('放弃改写', snapshot);
      expect(
        (undo as VoiceActionMatched).command.action,
        VoiceUiAction.editUndo,
      );
      // 「重录」在转写可重试时才可用；未出现时保留给现有决策流程。
      expect(parseVoiceAction('重录', snapshot), isA<VoiceActionNotMatched>());
    });

    test('疑问、否定、引用、复合句不触发动作', () {
      final snapshot = _snapshot(
        available: {VoiceUiAction.replyPlaySegment, VoiceUiAction.editUndo},
        audio: [_audio(1), _audio(2)],
      );
      for (final text in [
        '播放第二段语音吗？',
        '不要播放第二段语音',
        '别播放第二段语音',
        '“播放第二段语音”',
        '播放第二段语音然后打开文件',
        '撤销改写吗',
      ]) {
        expect(
          parseVoiceAction(text, snapshot),
          isA<VoiceActionNotMatched>(),
          reason: '「$text」不应执行动作',
        );
      }
    });
  });

  group('语音分段参数', () {
    test('播放第 N 段 / 最后一段 / 倒数第 N 段 / 按名称', () {
      final snapshot = _snapshot(
        available: {VoiceUiAction.replyPlaySegment},
        audio: [
          _audio(1),
          _audio(2),
          const VoiceActionEntity(
            id: 'audio-3',
            type: VoiceActionEntityType.audio,
            ordinal: 3,
            label: '项目总结',
            aliases: ['项目总结语音'],
          ),
        ],
      );
      final second = parseVoiceAction('播放第二段语音', snapshot);
      expect(second, isA<VoiceActionMatched>());
      expect((second as VoiceActionMatched).command.entity?.id, 'audio-2');
      expect(second.command.ordinal, 2);

      final last = parseVoiceAction('播放最后一段', snapshot);
      expect((last as VoiceActionMatched).command.entity?.id, 'audio-3');

      final countdown = parseVoiceAction('播放倒数第二段语音', snapshot);
      expect((countdown as VoiceActionMatched).command.entity?.id, 'audio-2');

      final named = parseVoiceAction('播放项目总结语音', snapshot);
      expect((named as VoiceActionMatched).command.entity?.id, 'audio-3');

      final outOfRange = parseVoiceAction('播放第五段语音', snapshot);
      expect(outOfRange, isA<VoiceActionUnavailable>());
      expect(
        (outOfRange as VoiceActionUnavailable).message,
        contains('当前只有 3 段语音'),
      );
    });

    test('没有音频或动作不可用时给出明确提示', () {
      final snapshot = _snapshot(available: {VoiceUiAction.replyPlaySegment});
      final result = parseVoiceAction('播放第二段语音', snapshot);
      expect(result, isA<VoiceActionUnavailable>());
      expect((result as VoiceActionUnavailable).message, '当前没有可播放的语音');
    });
  });

  group('页面动作 wire 与远程复核', () {
    test('所有动作与实体类型都有稳定 wire 名称', () {
      final actionWires = VoiceUiAction.values
          .map(voiceUiActionWireName)
          .toList();
      expect(actionWires.toSet().length, VoiceUiAction.values.length);
      for (final action in VoiceUiAction.values) {
        expect(
          parseVoiceUiActionWireName(voiceUiActionWireName(action)),
          action,
        );
      }
      for (final type in VoiceActionEntityType.values) {
        expect(
          parseVoiceUiEntityTypeWireName(voiceUiEntityTypeWireName(type)),
          type,
        );
      }
      expect(
        voiceUiActionEntityType(VoiceUiAction.attachmentRemove),
        VoiceActionEntityType.attachment,
      );
      expect(voiceUiActionEntityType(VoiceUiAction.replyReplay), isNull);
    });

    test('页面快照只发送动作和可见实体，且截断长 label', () {
      final snapshot = _snapshot(
        available: {VoiceUiAction.attachmentRemove, VoiceUiAction.replyReplay},
        attachments: [_attachment(1, 'a' * 120), _attachment(2, 'b.txt')],
      );
      final ui = snapshot.toVoiceUiContext(revision: 'ui_1');
      expect(ui.revision, 'ui_1');
      expect(ui.actions, ['reply.replay', 'attachment.remove']);
      expect(ui.entities.keys, ['attachment']);
      final entity = ui.entities['attachment']!.first;
      expect(entity.label.runes.length, lessThanOrEqualTo(80));
      expect(entity.id, 'att:0');
      expect(entity.enabled, isTrue);
    });

    test('服务端动作只按新鲜快照的实体 id 执行，过期或禁用不误执行', () {
      final snapshot = _snapshot(
        available: {VoiceUiAction.attachmentRemove, VoiceUiAction.replyReplay},
        attachments: [
          _attachment(1, 'a.txt'),
          _attachment(2, 'report.pdf'),
          const VoiceActionEntity(
            id: 'att:2',
            type: VoiceActionEntityType.attachment,
            ordinal: 3,
            label: 'disabled.pdf',
            aliases: ['disabled.pdf'],
            enabled: false,
          ),
        ],
      );
      final matched = resolveVoiceUiAction(
        const VoiceUiActionPayload(
          action: 'attachment.remove',
          targetId: 'att:1',
          targetType: 'attachment',
        ),
        snapshot,
      );
      expect(matched, isA<VoiceActionMatched>());
      expect((matched as VoiceActionMatched).command.entity?.ordinal, 2);
      expect(matched.command.requiresConfirmation, isTrue);

      final parameterless = resolveVoiceUiAction(
        const VoiceUiActionPayload(action: 'reply.replay'),
        snapshot,
      );
      expect(
        (parameterless as VoiceActionMatched).command.action,
        VoiceUiAction.replyReplay,
      );
      expect(parameterless.command.requiresConfirmation, isFalse);

      for (final payload in [
        const VoiceUiActionPayload(
          action: 'attachment.remove',
          targetId: 'att:99',
          targetType: 'attachment',
        ),
        const VoiceUiActionPayload(
          action: 'attachment.remove',
          targetId: 'att:2',
          targetType: 'attachment',
        ),
        const VoiceUiActionPayload(action: 'reply.replay', targetId: 'x'),
      ]) {
        expect(
          resolveVoiceUiAction(payload, snapshot),
          isA<VoiceActionUnavailable>(),
          reason: payload.action,
        );
      }
    });
  });

  group('历史与附件参数', () {
    test('查看第 N 轮 / 历史第 N 条', () {
      final snapshot = _snapshot(
        available: {VoiceUiAction.historySelect},
        history: [_history(1), _history(2)],
      );
      final round = parseVoiceAction('查看第2轮对话', snapshot);
      expect((round as VoiceActionMatched).command.entity?.id, 'turn-2');
      final item = parseVoiceAction('打开第1条历史', snapshot);
      expect((item as VoiceActionMatched).command.entity?.id, 'turn-1');
      final prefixed = parseVoiceAction('查看历史第2条', snapshot);
      expect((prefixed as VoiceActionMatched).command.entity?.id, 'turn-2');
      expect(
        (parseVoiceAction(
          '查看第3轮对话',
          snapshot,
        ) as VoiceActionUnavailable).message,
        contains('当前只有 2 条更早的对话'),
      );
    });

    test('附件按序号与名称绑定，多个匹配进入澄清', () {
      final snapshot = _snapshot(
        available: {VoiceUiAction.attachmentRemove},
        attachments: [
          _attachment(1, '项目需求.pdf'),
          _attachment(2, '项目报价.xlsx'),
          _attachment(3, '项目报价-修订版.xlsx'),
        ],
      );
      final second = parseVoiceAction('移除第二个附件', snapshot);
      expect((second as VoiceActionMatched).command.entity?.ordinal, 2);
      final named = parseVoiceAction('删除附件项目需求', snapshot);
      expect((named as VoiceActionMatched).command.entity?.ordinal, 1);
      final ambiguous = parseVoiceAction('移除项目报价附件', snapshot);
      expect(ambiguous, isA<VoiceActionClarification>());
      final clarification = ambiguous as VoiceActionClarification;
      expect(clarification.candidates.map((e) => e.ordinal), [2, 3]);
      expect(clarification.message, contains('第 2 个'));
      expect(clarification.message, contains('第 3 个'));
    });

    test('多候选澄清按原序号、候选位置、名称或取消补全', () {
      final snapshot = _snapshot(
        available: {VoiceUiAction.attachmentRemove},
        attachments: [
          _attachment(1, 'a.txt'),
          _attachment(2, 'report.pdf'),
          _attachment(3, 'b.txt'),
          _attachment(4, 'report-2024.pdf'),
        ],
      );
      final ambiguous =
          parseVoiceAction('移除report附件', snapshot) as VoiceActionClarification;
      final pending = VoiceActionPending(
        action: ambiguous.action,
        entityType: ambiguous.entityType,
        candidates: ambiguous.candidates,
        message: ambiguous.message,
      );
      final byOrdinal = resolveVoiceActionClarification(
        pending,
        '第2个',
        snapshot,
      );
      expect((byOrdinal as VoiceActionMatched).command.entity?.ordinal, 2);

      final byPosition = resolveVoiceActionClarification(
        pending,
        '第一个',
        snapshot,
      );
      expect((byPosition as VoiceActionMatched).command.entity?.ordinal, 2);

      final byName = resolveVoiceActionClarification(
        pending,
        'report-2024',
        snapshot,
      );
      expect((byName as VoiceActionMatched).command.entity?.ordinal, 4);

      expect(
        resolveVoiceActionClarification(pending, '算了', snapshot),
        isA<VoiceActionCancelled>(),
      );
      expect(
        resolveVoiceActionClarification(pending, '今天天气不错', snapshot),
        isA<VoiceActionNotMatched>(),
      );
    });
  });
  group('危险动作确认与远端候选澄清', () {
    test('远端附件移除确认前不执行，确认时按 id 复核新鲜快照', () {
      final snapshot = _snapshot(
        available: {VoiceUiAction.attachmentRemove},
        attachments: [_attachment(1, 'a.txt'), _attachment(2, 'b.txt')],
      );
      final remote = resolveVoiceUiAction(
        const VoiceUiActionPayload(
          action: 'attachment.remove',
          targetId: 'att:1',
          targetType: 'attachment',
        ),
        snapshot,
      ) as VoiceActionMatched;
      expect(remote.command.requiresConfirmation, isTrue);
      final pending = VoiceActionConfirmationPending(
        command: remote.command,
        message: '确认移除附件「b.txt」吗？',
      );
      expect(
        resolveVoiceActionConfirmation(pending, '取消', snapshot),
        isA<VoiceActionCancelled>(),
      );
      expect(
        resolveVoiceActionConfirmation(pending, '今天天气不错', snapshot),
        isA<VoiceActionNotMatched>(),
      );
      final confirmed = resolveVoiceActionConfirmation(
        pending,
        '确认',
        snapshot,
      ) as VoiceActionMatched;
      expect(confirmed.command.entity?.id, 'att:1');
      expect(confirmed.command.requiresConfirmation, isFalse);

      final fresh = _snapshot(
        available: {VoiceUiAction.attachmentRemove},
        attachments: [_attachment(1, 'a.txt')],
      );
      expect(
        resolveVoiceActionConfirmation(pending, '确认', fresh),
        isA<VoiceActionUnavailable>(),
      );
    });

    test('远端多候选澄清绑定新鲜快照，选中后保留确认要求', () {
      final snapshot = _snapshot(
        available: {VoiceUiAction.attachmentRemove},
        attachments: [
          _attachment(1, 'a.txt'),
          _attachment(2, 'b.txt'),
          _attachment(3, 'c.txt'),
        ],
      );
      const payload = VoiceUiClarificationPayload(
        action: 'attachment.remove',
        targetType: 'attachment',
        candidateIds: ['att:1', 'att:2'],
      );
      final clarification = resolveVoiceUiClarification(
        payload,
        snapshot,
      ) as VoiceActionClarification;
      expect(clarification.candidates.map((e) => e.id), ['att:1', 'att:2']);
      expect(clarification.message, contains('找到多个附件'));

      final pending = VoiceActionPending(
        action: clarification.action,
        entityType: clarification.entityType,
        candidates: clarification.candidates,
        message: clarification.message,
        requiresConfirmation: true,
      );
      final chosen = resolveVoiceActionClarification(
        pending,
        '第三个',
        snapshot,
      ) as VoiceActionMatched;
      expect(chosen.command.entity?.id, 'att:2');
      expect(chosen.command.requiresConfirmation, isTrue);

      final stale = _snapshot(
        available: {VoiceUiAction.attachmentRemove},
        attachments: [_attachment(1, 'a.txt')],
      );
      expect(
        resolveVoiceUiClarification(payload, stale),
        isA<VoiceActionUnavailable>(),
      );
    });
  });
}
