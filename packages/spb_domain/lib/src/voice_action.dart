/// 客户端本地“可见即可说”动作解析（纯 Dart）。
///
/// ## 为什么在本地解析
///
/// 页面上的按钮、语音分段、历史轮次和附件由客户端持有；常见动作与参数
/// 绑定（“播放第二段语音”“移除第二个附件”“回到最新”）不需要网络或 LLM。
/// 本地解析先处理确定性强的闭集与简单参数，复杂指代仍交给现有决策链路。
///
/// ## 为什么只匹配当前可用的动作
///
/// 与车机“可见即可说”同一原则：不可见/不可用的控件不响应语音。这样
/// “重录”“暂停”等词在对应控件未出现时仍按普通听写处理，不会误执行或
/// 把正常内容变成提示。
library;

import 'package:spb_models/spb_models.dart';

/// 可被语音控制的页面实体类别。
enum VoiceActionEntityType { audio, history, attachment }

/// 当前页面上的一个可见实体（语音段、历史轮次或附件）。
class VoiceActionEntity {
  const VoiceActionEntity({
    required this.id,
    required this.type,
    required this.ordinal,
    required this.label,
    this.aliases = const [],
    this.enabled = true,
  });

  /// 页面内稳定标识（音频用 `ufsFileId`/序号、历史用 turnId、附件用索引）。
  ///
  /// 必须满足服务端页面快照的 `^[A-Za-z0-9_.:-]{1,128}$` 字符集。
  final String id;
  final VoiceActionEntityType type;

  /// 当前展示顺序中的 1-based 序号。
  final int ordinal;
  final String label;
  final List<String> aliases;
  final bool enabled;
}

/// 客户端闭集动作。参数化动作的实体由 [VoiceActionCommand.entity] 携带。
enum VoiceUiAction {
  captureStart,
  capturePause,
  captureResume,
  captureStop,
  replyReplay,
  replyPlaySegment,
  replyStop,
  replySkip,
  replyMuteOnce,
  historyReturnLatest,
  historyExpand,
  historyCollapse,
  historySelect,
  editUndo,
  editRetry,
  transcriptionRetry,
  utteranceRerecord,
  draftUndo,
  attachmentRemove,
  attachmentExpand,
  attachmentCollapse,
}

/// 页面动作的 wire 名称（与服务端 `internal/voice/ui_action.go` 一致）。
String voiceUiActionWireName(VoiceUiAction action) => switch (action) {
  VoiceUiAction.captureStart => 'capture.start',
  VoiceUiAction.capturePause => 'capture.pause',
  VoiceUiAction.captureResume => 'capture.resume',
  VoiceUiAction.captureStop => 'capture.stop',
  VoiceUiAction.replyReplay => 'reply.replay',
  VoiceUiAction.replyPlaySegment => 'reply.play_segment',
  VoiceUiAction.replyStop => 'reply.stop',
  VoiceUiAction.replySkip => 'reply.skip',
  VoiceUiAction.replyMuteOnce => 'reply.mute_once',
  VoiceUiAction.historyReturnLatest => 'history.return_latest',
  VoiceUiAction.historyExpand => 'history.expand',
  VoiceUiAction.historyCollapse => 'history.collapse',
  VoiceUiAction.historySelect => 'history.select',
  VoiceUiAction.editUndo => 'edit.undo',
  VoiceUiAction.editRetry => 'edit.retry',
  VoiceUiAction.transcriptionRetry => 'transcription.retry',
  VoiceUiAction.utteranceRerecord => 'utterance.rerecord',
  VoiceUiAction.draftUndo => 'draft.undo',
  VoiceUiAction.attachmentRemove => 'attachment.remove',
  VoiceUiAction.attachmentExpand => 'attachment.expand',
  VoiceUiAction.attachmentCollapse => 'attachment.collapse',
};

VoiceUiAction? parseVoiceUiActionWireName(String value) {
  for (final action in VoiceUiAction.values) {
    if (voiceUiActionWireName(action) == value) return action;
  }
  return null;
}

/// 需要绑定实体的动作及其实体类别；无参动作返回 null。
VoiceActionEntityType? voiceUiActionEntityType(VoiceUiAction action) =>
    switch (action) {
      VoiceUiAction.replyPlaySegment => VoiceActionEntityType.audio,
      VoiceUiAction.historySelect => VoiceActionEntityType.history,
      VoiceUiAction.attachmentRemove => VoiceActionEntityType.attachment,
      _ => null,
    };

/// 不可逆/高代价动作在执行前要求用户确认（本地显式口令除外，远端推断动作必须确认）。
bool voiceUiActionNeedsConfirmation(VoiceUiAction action) =>
    action == VoiceUiAction.attachmentRemove;

String voiceUiEntityTypeWireName(VoiceActionEntityType type) => switch (type) {
  VoiceActionEntityType.audio => 'audio',
  VoiceActionEntityType.history => 'history',
  VoiceActionEntityType.attachment => 'attachment',
};

VoiceActionEntityType? parseVoiceUiEntityTypeWireName(String value) {
  for (final type in VoiceActionEntityType.values) {
    if (voiceUiEntityTypeWireName(type) == value) return type;
  }
  return null;
}

/// 无参动作的本地别名（规范化后整句精确匹配）。
const Map<VoiceUiAction, List<String>> voiceUiActionAliases = {
  VoiceUiAction.captureStart: ['开始听', '开始听写', '打开麦克风', '开始录音', '开始监听'],
  VoiceUiAction.capturePause: ['暂停听写', '暂停录音', '暂停监听'],
  VoiceUiAction.captureResume: ['继续听', '继续听写', '恢复听写', '继续监听'],
  VoiceUiAction.captureStop: ['结束听写', '停止听写', '结束采集', '停止采集', '停止录音', '关闭麦克风'],
  VoiceUiAction.replyReplay: [
    '重播回复',
    '重播',
    '重新播放',
    '再播一遍',
    '再读一遍',
    '播放语音',
    '播放回复',
  ],
  VoiceUiAction.replyStop: ['停止播放', '停止播报', '关闭播放', '停止语音'],
  VoiceUiAction.replySkip: ['跳过播放', '跳过剩余播放', '跳过剩余', '跳过语音'],
  VoiceUiAction.replyMuteOnce: ['本次不播报', '不要播报', '关闭播报', '静音播报'],
  VoiceUiAction.historyReturnLatest: ['回到最新', '返回最新', '看最新', '退出回看', '回到当前'],
  VoiceUiAction.historyExpand: ['展开更早的对话', '展开历史', '显示更早的对话', '打开更早的对话'],
  VoiceUiAction.historyCollapse: ['收起更早的对话', '收起历史', '折叠历史'],
  VoiceUiAction.editUndo: ['撤销改写', '放弃改写', '撤销修改', '取消改写'],
  VoiceUiAction.editRetry: ['重试改写', '重新改写', '再改写一次'],
  VoiceUiAction.transcriptionRetry: ['重试转写', '重新转写', '再转写一次'],
  VoiceUiAction.utteranceRerecord: ['重说这一句', '重录这一句', '重新说这一句'],
  VoiceUiAction.draftUndo: ['撤销上一句', '撤销语音追加', '撤销追加', '撤销刚才那句'],
  VoiceUiAction.attachmentExpand: ['展开附件', '展开更多附件', '显示全部附件'],
  VoiceUiAction.attachmentCollapse: ['收起附件', '折叠附件'],
};

/// 当前页面的可用动作与实体快照。页面状态变化时重建即可，无需通知模型。
class VoiceActionSnapshot {
  const VoiceActionSnapshot({
    this.available = const {},
    this.entities = const {},
  });

  final Set<VoiceUiAction> available;
  final Map<VoiceActionEntityType, List<VoiceActionEntity>> entities;

  bool get hasAny => available.isNotEmpty;

  List<VoiceActionEntity> entitiesOf(VoiceActionEntityType type) =>
      entities[type] ?? const [];
}

/// 把当前快照压缩成请求里的页面上下文；不发送完整控件树或历史全文。
extension VoiceActionSnapshotWire on VoiceActionSnapshot {
  VoiceUiContext toVoiceUiContext({
    required String revision,
    int maxAudio = 8,
    int maxHistory = 6,
    int maxAttachments = 8,
    int maxLabelScalars = maxVoiceUiLabelScalars,
  }) {
    final wireActions = <String>[];
    for (final action in VoiceUiAction.values) {
      if (available.contains(action)) {
        wireActions.add(voiceUiActionWireName(action));
      }
    }
    final wireEntities = <String, List<VoiceUiEntity>>{};
    for (final type in VoiceActionEntityType.values) {
      final limit = switch (type) {
        VoiceActionEntityType.audio => maxAudio,
        VoiceActionEntityType.history => maxHistory,
        VoiceActionEntityType.attachment => maxAttachments,
      };
      final source = entitiesOf(type).take(limit).toList(growable: false);
      if (source.isEmpty) continue;
      wireEntities[voiceUiEntityTypeWireName(type)] = [
        for (final entity in source)
          VoiceUiEntity(
            id: entity.id,
            ordinal: entity.ordinal,
            label: _sanitizeUiLabel(
              entity.label,
              entity.ordinal,
              maxLabelScalars,
            ),
            enabled: entity.enabled,
          ),
      ];
    }
    return VoiceUiContext(
      revision: revision,
      actions: wireActions,
      entities: wireEntities,
    );
  }
}

String _sanitizeUiLabel(String raw, int ordinal, int maxScalars) {
  final cleaned = raw.replaceAll(RegExp(r'[\r\n\t]+'), ' ').trim();
  final source = cleaned.isEmpty ? '第$ordinal项' : cleaned;
  final runes = source.runes.toList(growable: false);
  if (runes.length <= maxScalars) return source;
  if (maxScalars <= 1) {
    return String.fromCharCodes(runes.take(maxScalars));
  }
  return '${String.fromCharCodes(runes.take(maxScalars - 1))}…';
}

/// 已绑定参数的本地动作命令。
class VoiceActionCommand {
  const VoiceActionCommand(
    this.action, {
    this.entity,
    this.ordinal,
    this.name,
    this.requiresConfirmation = false,
  });

  final VoiceUiAction action;
  final VoiceActionEntity? entity;
  final int? ordinal;
  final String? name;

  /// 由远端推断出的危险动作需要用户再说一句确认；确认后构造的新命令为 false。
  final bool requiresConfirmation;
}

sealed class VoiceActionParseResult {
  const VoiceActionParseResult();
}

final class VoiceActionMatched extends VoiceActionParseResult {
  const VoiceActionMatched(this.command);
  final VoiceActionCommand command;
}

final class VoiceActionClarification extends VoiceActionParseResult {
  const VoiceActionClarification({
    required this.action,
    required this.entityType,
    required this.candidates,
    required this.message,
  });

  final VoiceUiAction action;
  final VoiceActionEntityType entityType;
  final List<VoiceActionEntity> candidates;
  final String message;
}

final class VoiceActionUnavailable extends VoiceActionParseResult {
  const VoiceActionUnavailable(this.action, this.message);
  final VoiceUiAction action;
  final String message;
}

final class VoiceActionNotMatched extends VoiceActionParseResult {
  const VoiceActionNotMatched();
}

final class VoiceActionCancelled extends VoiceActionParseResult {
  const VoiceActionCancelled();
}

/// 多候选/缺参数时保留的待选择上下文；下一句按序号或名称补全。
class VoiceActionPending {
  const VoiceActionPending({
    required this.action,
    required this.entityType,
    required this.candidates,
    required this.message,
    this.requiresConfirmation = false,
  });

  final VoiceUiAction action;
  final VoiceActionEntityType entityType;
  final List<VoiceActionEntity> candidates;
  final String message;

  /// 远端多候选选中后是否仍需确认（例如附件移除）。
  final bool requiresConfirmation;
}

/// 危险动作的待确认上下文；下一句说确认才真正执行，取消或其他话语放弃。
class VoiceActionConfirmationPending {
  const VoiceActionConfirmationPending({
    required this.command,
    required this.message,
  });

  final VoiceActionCommand command;
  final String message;
}

const List<List<String>> _quotePairs = [
  ['“', '”'],
  ['"', '"'],
  ['「', '」'],
  ['『', '』'],
  ['‘', '’'],
];

const String _punctuation = '。！？，、；：,.!?;:、·…—～~"\'“”‘’（）()【】[]《》 \t\n\r';

const List<String> _leadingFillers = ['请', '麻烦', '帮我', '帮忙', '请帮我'];
const List<String> _negationMarkers = ['不', '别', '没', '勿'];
const List<String> _compoundMarkers = [
  '然后',
  '并且',
  '同时',
  '接着',
  '顺便',
  '并打开',
  '并播放',
];
const List<String> _pendingCancelAliases = [
  '取消',
  '算了',
  '不用了',
  '不选了',
  '跳过',
  '不要了',
];
const List<String> _confirmationAcceptAliases = [
  '确认',
  '确定',
  '确认移除',
  '确定移除',
  '确认删除',
  '确定删除',
  '确认执行',
  '确定执行',
];

const Map<String, int> _chineseDigits = {
  '零': 0,
  '〇': 0,
  '一': 1,
  '二': 2,
  '两': 2,
  '三': 3,
  '四': 4,
  '五': 5,
  '六': 6,
  '七': 7,
  '八': 8,
  '九': 9,
};

String _normalizeVoiceText(String raw) {
  final buffer = StringBuffer();
  for (final rune in raw.runes) {
    final ch = String.fromCharCode(rune);
    if (_punctuation.contains(ch)) continue;
    buffer.write(ch);
  }
  var text = buffer.toString();
  var stripped = true;
  while (stripped && text.isNotEmpty) {
    stripped = false;
    for (final filler in _leadingFillers) {
      if (text.startsWith(filler) && text.length > filler.length) {
        text = text.substring(filler.length);
        stripped = true;
        break;
      }
    }
  }
  return text;
}

bool _wrappedInQuotes(String raw) {
  final trimmed = raw.trim();
  for (final pair in _quotePairs) {
    if (trimmed.length > pair[0].length + pair[1].length &&
        trimmed.startsWith(pair[0]) &&
        trimmed.endsWith(pair[1])) {
      return true;
    }
  }
  return false;
}

bool _isQuestion(String raw, String normalized) {
  final trimmed = raw.trim();
  return trimmed.endsWith('？') ||
      trimmed.endsWith('?') ||
      normalized.endsWith('吗') ||
      normalized.endsWith('呢');
}

/// 解析中文/阿拉伯数字序号；支持「二」「两」「十二」「二十三」「2」等。
int? parseVoiceOrdinal(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  if (RegExp(r'^\d+$').hasMatch(text)) {
    final value = int.tryParse(text);
    return value != null && value > 0 ? value : null;
  }
  var total = 0;
  var current = 0;
  var seen = false;
  for (final ch in text.split('')) {
    final digit = _chineseDigits[ch];
    if (digit != null) {
      current = digit;
      seen = true;
    } else if (ch == '十') {
      total += (current == 0 ? 1 : current) * 10;
      current = 0;
      seen = true;
    } else if (ch == '百') {
      total += (current == 0 ? 1 : current) * 100;
      current = 0;
      seen = true;
    } else {
      return null;
    }
  }
  if (!seen) return null;
  final value = total + current;
  return value > 0 ? value : null;
}

String _shortLabel(String label) {
  final trimmed = label.trim();
  if (trimmed.length <= 16) return trimmed;
  return '${trimmed.substring(0, 16)}…';
}

String _entityTypeName(VoiceActionEntityType type) => switch (type) {
  VoiceActionEntityType.audio => '语音',
  VoiceActionEntityType.history => '对话',
  VoiceActionEntityType.attachment => '附件',
};

String _entityUnit(VoiceActionEntityType type) => switch (type) {
  VoiceActionEntityType.audio => '段语音',
  VoiceActionEntityType.history => '条更早的对话',
  VoiceActionEntityType.attachment => '个可见附件',
};

String _unavailableMessage(VoiceUiAction action) => switch (action) {
  VoiceUiAction.captureStart => '当前无法开始听写',
  VoiceUiAction.capturePause => '当前没有在听写',
  VoiceUiAction.captureResume => '当前没有暂停的听写',
  VoiceUiAction.captureStop => '当前没有在听写',
  VoiceUiAction.replyReplay || VoiceUiAction.replyPlaySegment => '当前没有可播放的语音',
  VoiceUiAction.replyStop ||
  VoiceUiAction.replySkip ||
  VoiceUiAction.replyMuteOnce => '当前没有正在播放的回复语音',
  VoiceUiAction.historyReturnLatest => '当前不在回看历史',
  VoiceUiAction.historyExpand => '当前没有更早的对话可查看',
  VoiceUiAction.historyCollapse => '当前没有展开的对话历史',
  VoiceUiAction.historySelect => '当前没有可查看的历史对话',
  VoiceUiAction.editUndo => '当前没有可撤销的改写',
  VoiceUiAction.editRetry => '当前没有可重试的改写',
  VoiceUiAction.transcriptionRetry ||
  VoiceUiAction.utteranceRerecord => '当前没有可重试的转写',
  VoiceUiAction.draftUndo => '当前没有可撤销的语音追加',
  VoiceUiAction.attachmentRemove => '当前没有可移除的附件',
  VoiceUiAction.attachmentExpand => '当前没有更多附件',
  VoiceUiAction.attachmentCollapse => '当前没有展开的附件列表',
};

String _clarifyMessage(
  VoiceActionEntityType type,
  List<VoiceActionEntity> candidates,
) {
  final options = candidates
      .map((e) => '第 ${e.ordinal} 个「${_shortLabel(e.label)}」')
      .join('、');
  return '找到多个${_entityTypeName(type)}：$options，请说第几个或名称';
}

bool _matchesName(VoiceActionEntity entity, String normalizedQuery) {
  if (normalizedQuery.isEmpty) return false;
  for (final candidate in [entity.label, ...entity.aliases]) {
    final normalized = _normalizeVoiceText(candidate);
    if (normalized.isEmpty) continue;
    if (normalized == normalizedQuery) return true;
    if (normalizedQuery.length >= 2 && normalized.contains(normalizedQuery)) {
      return true;
    }
  }
  return false;
}

VoiceActionParseResult _resolveEntity({
  required VoiceUiAction action,
  required VoiceActionEntityType type,
  required VoiceActionSnapshot snapshot,
  int? ordinal,
  String? name,
}) {
  if (!snapshot.available.contains(action)) {
    return VoiceActionUnavailable(action, _unavailableMessage(action));
  }
  final entities = snapshot.entitiesOf(type);
  if (entities.isEmpty) {
    return VoiceActionUnavailable(action, _unavailableMessage(action));
  }
  VoiceActionEntity? entity;
  if (ordinal != null) {
    if (ordinal < 1 || ordinal > entities.length) {
      return VoiceActionUnavailable(
        action,
        '当前只有 ${entities.length} ${_entityUnit(type)}',
      );
    }
    entity = entities[ordinal - 1];
  } else if (name != null) {
    final normalized = _normalizeVoiceText(name);
    if (normalized.isEmpty) {
      return VoiceActionUnavailable(action, _unavailableMessage(action));
    }
    final matches = entities
        .where((e) => _matchesName(e, normalized))
        .toList(growable: false);
    if (matches.isEmpty) {
      return VoiceActionUnavailable(action, '当前没有找到「${name.trim()}」');
    }
    if (matches.length > 1) {
      return VoiceActionClarification(
        action: action,
        entityType: type,
        candidates: matches,
        message: _clarifyMessage(type, matches),
      );
    }
    entity = matches.single;
  } else {
    return VoiceActionUnavailable(action, _unavailableMessage(action));
  }
  if (!entity.enabled) {
    return VoiceActionUnavailable(action, '这个${_entityTypeName(type)}当前不可用');
  }
  return VoiceActionMatched(
    VoiceActionCommand(
      action,
      entity: entity,
      ordinal: ordinal ?? entity.ordinal,
      name: name,
    ),
  );
}

VoiceActionParseResult? _matchAudioAction(
  String normalized,
  VoiceActionSnapshot snapshot,
) {
  final last = RegExp(r'^播放最后(?:一)?(?:段|个|条)?(?:语音|音频|回复)?$')
      .hasMatch(normalized);
  if (last) {
    final entities = snapshot.entitiesOf(VoiceActionEntityType.audio);
    return _resolveEntity(
      action: VoiceUiAction.replyPlaySegment,
      type: VoiceActionEntityType.audio,
      snapshot: snapshot,
      ordinal: entities.isEmpty ? 1 : entities.length,
    );
  }

  final countdown = RegExp(r'^播放倒数第(.+?)(?:段|个|条|句)?(?:语音|音频|回复)?$')
      .firstMatch(normalized);
  if (countdown != null) {
    final value = parseVoiceOrdinal(countdown.group(1)!);
    if (value != null) {
      final entities = snapshot.entitiesOf(VoiceActionEntityType.audio);
      if (!snapshot.available.contains(VoiceUiAction.replyPlaySegment) ||
          entities.isEmpty) {
        return const VoiceActionUnavailable(
          VoiceUiAction.replyPlaySegment,
          '当前没有可播放的语音',
        );
      }
      final ordinal = entities.length - value + 1;
      if (ordinal < 1) {
        return VoiceActionUnavailable(
          VoiceUiAction.replyPlaySegment,
          '当前只有 ${entities.length} 段语音',
        );
      }
      return _resolveEntity(
        action: VoiceUiAction.replyPlaySegment,
        type: VoiceActionEntityType.audio,
        snapshot: snapshot,
        ordinal: ordinal,
      );
    }
  }

  final numbered = RegExp(r'^播放第(.+?)(?:段|个|条|句)?(?:语音|音频|回复)?$')
      .firstMatch(normalized);
  if (numbered != null) {
    final value = parseVoiceOrdinal(numbered.group(1)!);
    if (value != null) {
      return _resolveEntity(
        action: VoiceUiAction.replyPlaySegment,
        type: VoiceActionEntityType.audio,
        snapshot: snapshot,
        ordinal: value,
      );
    }
  }

  final named = RegExp(r'^播放(.+?)(?:语音|音频)$').firstMatch(normalized);
  if (named != null) {
    final name = named.group(1)!;
    if (name.isNotEmpty) {
      return _resolveEntity(
        action: VoiceUiAction.replyPlaySegment,
        type: VoiceActionEntityType.audio,
        snapshot: snapshot,
        name: name,
      );
    }
  }
  return null;
}

VoiceActionParseResult? _matchHistoryAction(
  String normalized,
  VoiceActionSnapshot snapshot,
) {
  final round = RegExp(r'^(?:查看|打开|看|回看|选择|切换到)第(.+?)轮(?:对话|历史|回复)?$')
      .firstMatch(normalized);
  if (round != null) {
    final value = parseVoiceOrdinal(round.group(1)!);
    if (value != null) {
      return _resolveEntity(
        action: VoiceUiAction.historySelect,
        type: VoiceActionEntityType.history,
        snapshot: snapshot,
        ordinal: value,
      );
    }
  }

  final item = RegExp(r'^(?:查看|打开|看|回看|选择|切换到)第(.+?)(?:条|个)(?:对话|历史|回复)$')
      .firstMatch(normalized);
  if (item != null) {
    final value = parseVoiceOrdinal(item.group(1)!);
    if (value != null) {
      return _resolveEntity(
        action: VoiceUiAction.historySelect,
        type: VoiceActionEntityType.history,
        snapshot: snapshot,
        ordinal: value,
      );
    }
  }

  final prefixed = RegExp(r'^(?:查看|打开|看|回看|选择|切换到)历史第(.+?)(?:条|个)?$')
      .firstMatch(normalized);
  if (prefixed != null) {
    final value = parseVoiceOrdinal(prefixed.group(1)!);
    if (value != null) {
      return _resolveEntity(
        action: VoiceUiAction.historySelect,
        type: VoiceActionEntityType.history,
        snapshot: snapshot,
        ordinal: value,
      );
    }
  }
  return null;
}

VoiceActionParseResult? _matchAttachmentAction(
  String normalized,
  VoiceActionSnapshot snapshot,
) {
  final numbered = RegExp(r'^(?:移除|删除|去掉)第(.+?)(?:个|份)?(?:附件|文件)$')
      .firstMatch(normalized);
  if (numbered != null) {
    final value = parseVoiceOrdinal(numbered.group(1)!);
    if (value != null) {
      return _resolveEntity(
        action: VoiceUiAction.attachmentRemove,
        type: VoiceActionEntityType.attachment,
        snapshot: snapshot,
        ordinal: value,
      );
    }
  }

  final namedAfter = RegExp(r'^(?:移除|删除|去掉)(?:附件|文件)(.+)$')
      .firstMatch(normalized);
  if (namedAfter != null) {
    return _resolveEntity(
      action: VoiceUiAction.attachmentRemove,
      type: VoiceActionEntityType.attachment,
      snapshot: snapshot,
      name: namedAfter.group(1)!,
    );
  }

  final namedBefore = RegExp(r'^(?:移除|删除|去掉)(.+?)(?:附件|文件)$')
      .firstMatch(normalized);
  if (namedBefore != null) {
    return _resolveEntity(
      action: VoiceUiAction.attachmentRemove,
      type: VoiceActionEntityType.attachment,
      snapshot: snapshot,
      name: namedBefore.group(1)!,
    );
  }
  return null;
}

/// 解析一句 ASR 文本为本地页面动作。
VoiceActionParseResult parseVoiceAction(
  String raw,
  VoiceActionSnapshot snapshot,
) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.length > 60) {
    return const VoiceActionNotMatched();
  }
  if (_wrappedInQuotes(trimmed)) return const VoiceActionNotMatched();
  final normalized = _normalizeVoiceText(trimmed);
  if (normalized.isEmpty || _isQuestion(trimmed, normalized)) {
    return const VoiceActionNotMatched();
  }

  // 先匹配显式别名（含「本次不播报」这类本身带「不」的安全动作），
  // 未在可用集合里的别名不拦截，保持现有听写/决策语义。
  for (final entry in voiceUiActionAliases.entries) {
    if (!entry.value.contains(normalized)) continue;
    if (!snapshot.available.contains(entry.key)) {
      return const VoiceActionNotMatched();
    }
    return VoiceActionMatched(VoiceActionCommand(entry.key));
  }

  for (final marker in _negationMarkers) {
    if (normalized.contains(marker)) return const VoiceActionNotMatched();
  }
  for (final marker in _compoundMarkers) {
    if (normalized.contains(marker)) return const VoiceActionNotMatched();
  }

  for (final matcher in [
    _matchAudioAction,
    _matchHistoryAction,
    _matchAttachmentAction,
  ]) {
    final result = matcher(normalized, snapshot);
    if (result != null) return result;
  }
  return const VoiceActionNotMatched();
}

/// 多候选待选择时，用下一句补全参数；支持序号、候选名称、取消或重说整句。
VoiceActionParseResult resolveVoiceActionClarification(
  VoiceActionPending pending,
  String raw,
  VoiceActionSnapshot snapshot,
) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.length > 60) {
    return const VoiceActionNotMatched();
  }
  if (_wrappedInQuotes(trimmed)) return const VoiceActionNotMatched();
  final normalized = _normalizeVoiceText(trimmed);
  if (normalized.isEmpty) return const VoiceActionNotMatched();
  if (_pendingCancelAliases.contains(normalized)) {
    return const VoiceActionCancelled();
  }
  if (_isQuestion(trimmed, normalized)) return const VoiceActionNotMatched();
  if (!snapshot.available.contains(pending.action)) {
    return VoiceActionUnavailable(
      pending.action,
      _unavailableMessage(pending.action),
    );
  }

  var token = normalized;
  for (final prefix in ['选择', '选', '要']) {
    if (token.startsWith(prefix) && token.length > prefix.length) {
      token = token.substring(prefix.length);
      break;
    }
  }
  if (token.startsWith('第')) token = token.substring(1);
  for (final suffix in ['个', '条', '段', '份', '项']) {
    if (token.endsWith(suffix) && token.length > suffix.length) {
      token = token.substring(0, token.length - suffix.length);
      break;
    }
  }
  final ordinal = parseVoiceOrdinal(token);
  if (ordinal != null) {
    VoiceActionEntity? chosen;
    for (final candidate in pending.candidates) {
      if (candidate.ordinal == ordinal) {
        chosen = candidate;
        break;
      }
    }
    chosen ??= ordinal >= 1 && ordinal <= pending.candidates.length
        ? pending.candidates[ordinal - 1]
        : null;
    if (chosen == null) {
      return VoiceActionUnavailable(pending.action, '请说候选里的序号或名称');
    }
    final fresh = snapshot
        .entitiesOf(pending.entityType)
        .where((e) => e.id == chosen!.id)
        .toList(growable: false);
    if (fresh.isEmpty) {
      return VoiceActionUnavailable(pending.action, '对象已变化，请重新说一次');
    }
    if (!fresh.single.enabled) {
      return VoiceActionUnavailable(pending.action, '这个对象当前不可用');
    }
    return VoiceActionMatched(
      VoiceActionCommand(
        pending.action,
        entity: fresh.single,
        ordinal: fresh.single.ordinal,
        requiresConfirmation: pending.requiresConfirmation,
      ),
    );
  }

  final matches = pending.candidates
      .where((e) => _matchesName(e, normalized))
      .toList(growable: false);
  if (matches.length == 1) {
    final fresh = snapshot
        .entitiesOf(pending.entityType)
        .where((e) => e.id == matches.single.id)
        .toList(growable: false);
    if (fresh.isEmpty) {
      return VoiceActionUnavailable(pending.action, '对象已变化，请重新说一次');
    }
    if (!fresh.single.enabled) {
      return VoiceActionUnavailable(pending.action, '这个对象当前不可用');
    }
    return VoiceActionMatched(
      VoiceActionCommand(
        pending.action,
        entity: fresh.single,
        ordinal: fresh.single.ordinal,
        requiresConfirmation: pending.requiresConfirmation,
      ),
    );
  }
  if (matches.length > 1) {
    return VoiceActionClarification(
      action: pending.action,
      entityType: pending.entityType,
      candidates: matches,
      message: pending.message,
    );
  }

  return parseVoiceAction(raw, snapshot);
}

/// 解析服务端返回的页面动作，并在新鲜快照中按实体 id 复核。
VoiceActionParseResult resolveVoiceUiAction(
  VoiceUiActionPayload payload,
  VoiceActionSnapshot snapshot,
) {
  final action = parseVoiceUiActionWireName(payload.action);
  if (action == null) return const VoiceActionNotMatched();
  if (!snapshot.available.contains(action)) {
    return VoiceActionUnavailable(action, _unavailableMessage(action));
  }
  final requiredType = voiceUiActionEntityType(action);
  final targetId = payload.targetId;
  if (requiredType != null) {
    final expectedType = voiceUiEntityTypeWireName(requiredType);
    if (payload.targetType != null && payload.targetType != expectedType) {
      return const VoiceActionNotMatched();
    }
    if (targetId == null || targetId.isEmpty) {
      return VoiceActionUnavailable(action, _unavailableMessage(action));
    }
    VoiceActionEntity? entity;
    for (final candidate in snapshot.entitiesOf(requiredType)) {
      if (candidate.id == targetId) {
        entity = candidate;
        break;
      }
    }
    if (entity == null) {
      return VoiceActionUnavailable(action, '对象已变化，请重新说一次');
    }
    if (!entity.enabled) {
      return VoiceActionUnavailable(
        action,
        '这个${_entityTypeName(requiredType)}当前不可用',
      );
    }
    return VoiceActionMatched(
      VoiceActionCommand(
        action,
        entity: entity,
        ordinal: entity.ordinal,
        requiresConfirmation: voiceUiActionNeedsConfirmation(action),
      ),
    );
  }
  if (targetId != null && targetId.isNotEmpty) {
    return VoiceActionUnavailable(action, _unavailableMessage(action));
  }
  return VoiceActionMatched(
    VoiceActionCommand(
      action,
      requiresConfirmation: voiceUiActionNeedsConfirmation(action),
    ),
  );
}

/// 把服务端返回的多候选澄清绑定到当前新鲜快照；候选不足两个视为页面已变化。
VoiceActionParseResult resolveVoiceUiClarification(
  VoiceUiClarificationPayload payload,
  VoiceActionSnapshot snapshot,
) {
  final action = parseVoiceUiActionWireName(payload.action);
  final requiredType = action == null ? null : voiceUiActionEntityType(action);
  if (action == null || requiredType == null) {
    return const VoiceActionNotMatched();
  }
  if (!snapshot.available.contains(action)) {
    return VoiceActionUnavailable(action, _unavailableMessage(action));
  }
  if (payload.targetType != voiceUiEntityTypeWireName(requiredType)) {
    return const VoiceActionNotMatched();
  }
  final wanted = payload.candidateIds.toSet();
  final candidates = snapshot
      .entitiesOf(requiredType)
      .where((entity) => entity.enabled && wanted.contains(entity.id))
      .toList(growable: false);
  if (candidates.length < 2) {
    return VoiceActionUnavailable(action, '对象已变化，请重新说一次');
  }
  return VoiceActionClarification(
    action: action,
    entityType: requiredType,
    candidates: candidates,
    message: _clarifyMessage(requiredType, candidates),
  );
}

/// 解析危险动作的确认回复：只接受明确的确认/取消短句，其他话语交给常规流程。
VoiceActionParseResult resolveVoiceActionConfirmation(
  VoiceActionConfirmationPending pending,
  String raw,
  VoiceActionSnapshot snapshot,
) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.length > 60) {
    return const VoiceActionNotMatched();
  }
  if (_wrappedInQuotes(trimmed)) return const VoiceActionNotMatched();
  final normalized = _normalizeVoiceText(trimmed);
  if (normalized.isEmpty) return const VoiceActionNotMatched();
  if (_pendingCancelAliases.contains(normalized)) {
    return const VoiceActionCancelled();
  }
  if (!_confirmationAcceptAliases.contains(normalized)) {
    return const VoiceActionNotMatched();
  }
  final command = pending.command;
  if (!snapshot.available.contains(command.action)) {
    return VoiceActionUnavailable(
      command.action,
      _unavailableMessage(command.action),
    );
  }
  final entity = command.entity;
  if (entity == null) {
    return VoiceActionMatched(VoiceActionCommand(command.action));
  }
  final type = voiceUiActionEntityType(command.action);
  if (type == null) return const VoiceActionNotMatched();
  final fresh = snapshot
      .entitiesOf(type)
      .where((item) => item.id == entity.id)
      .toList(growable: false);
  if (fresh.isEmpty || fresh.single.label != entity.label) {
    return VoiceActionUnavailable(command.action, '对象已变化，请重新说一次');
  }
  if (!fresh.single.enabled) {
    return VoiceActionUnavailable(
      command.action,
      '这个${_entityTypeName(type)}当前不可用',
    );
  }
  return VoiceActionMatched(
    VoiceActionCommand(
      command.action,
      entity: fresh.single,
      ordinal: fresh.single.ordinal,
    ),
  );
}
