/// 无法识别后的语音重输上下文（§6.124 §7，客户端切片 V4）。
///
/// ## 边界
///
/// - 只保存**一个**待恢复问题：绑定原句 ID、草稿版本与暂存文本，供后续重说
///   以新句子 ID 独立识别；不把两次转写拼成正文，也不重复执行。
/// - 不解构 HTTP、不调用模型、不写草稿：草稿只在明确动作被接受后才提交
///   （见 `ContinuousVoiceSession.commitStaged`）。
/// - 有未解决问题时发送资格为 false（由页面的提交门控统一读取），任何确认、
///   高分或重说成功都不顺带授权发送。
/// - 有界内存：原文按标量截断，不写诊断日志，不承诺进程退出后可恢复。
library;

import 'package:spb_models/spb_models.dart';

/// 为什么需要用户重说。
enum VoiceReentryReason {
  /// 有转写，但意图为 `unknown`。
  unknown,

  /// 响应要求澄清（否定/条件、复合或歧义）。
  clarification,

  /// 当前切片还没接通的会改动草稿的动作（修改/撤销/重录/发送）。
  unsupported,

  /// 已识别为重录，正在等用户重说要替换的内容。
  rerecordPending,

  /// 决策服务失败（超时、未配置、非法输出、取消）。
  serviceFailure,
}

/// 一个待恢复的语音问题（同一时间最多一个）。
class VoiceReentryProblem {
  const VoiceReentryProblem({
    required this.problemId,
    required this.utteranceId,
    required this.baseRevision,
    required this.originalText,
    required this.reason,
    this.intent,
    this.failure,
    this.attempts = 1,
  });

  /// 客户端本地 ID（仅用于状态与诊断，不是服务端凭证）。
  final String problemId;

  /// 触发问题的原句 ID；重说使用新的句子 ID，只共享本问题。
  final String utteranceId;

  /// 原句对应的草稿版本；草稿被改后本上下文不再可信。
  final int baseRevision;

  /// 原句暂存文字（有界，仅供展示与重述参考，绝不写入正文）。
  final String originalText;

  final VoiceReentryReason reason;

  /// 原句的模型分类；`unknown` 或未接通的动作都只是上下文，不是可执行指令。
  final VoiceIntent? intent;

  /// 决策失败的固定类别（`timeout`/`not_configured`/...）；null 表示拿到了响应。
  final String? failure;

  /// 第几次尝试（含本次失败）；仅用于提示，不参与任何授权判断。
  final int attempts;
}

/// 有界的重输上下文：一个待恢复问题，成功或跳过后清空。
class VoiceReentrySession {
  VoiceReentrySession({this.maxOriginalCharacters = 2000});

  /// 原文最多保留的标量数（超长只截断展示与重述参考，不截断判定请求）。
  final int maxOriginalCharacters;

  VoiceReentryProblem? _problem;
  int _seq = 0;
  int _epoch = 0;

  /// 当前待恢复问题；null 表示没有未完成的识别失败。
  VoiceReentryProblem? get problem => _problem;

  bool get hasUnresolved => _problem != null;

  /// 恢复轮次：每次开始/接受/跳过/清空成功都递增。
  ///
  /// 发送授权绑定它，因此跳过或重说之后，发放给旧轮次的授权立即失效。
  int get epoch => _epoch;

  /// 已失败的尝试次数（0 表示当前没有未完成问题）。
  int get attempts => _problem?.attempts ?? 0;

  /// 记录（或替换）当前唯一的重输问题；旧问题不跨账号/会话继续阻塞。
  VoiceReentryProblem begin({
    required String utteranceId,
    required int baseRevision,
    required String originalText,
    required VoiceReentryReason reason,
    VoiceIntent? intent,
    String? failure,
  }) {
    final problem = VoiceReentryProblem(
      problemId: 'vr${++_seq}',
      utteranceId: utteranceId,
      baseRevision: baseRevision,
      originalText: _bounded(originalText.trim()),
      reason: reason,
      intent: intent,
      failure: failure,
      attempts: (_problem?.attempts ?? 0) + 1,
    );
    _problem = problem;
    _epoch++;
    return problem;
  }

  /// 重说被接受（已作为明确动作落地）：结束本次重输。
  bool accept() {
    if (_problem == null) return false;
    _problem = null;
    _epoch++;
    return true;
  }

  /// 用户明确跳过：只放弃当前问题，不动草稿、不撤销已生效操作、不授权发送。
  bool skip() {
    if (_problem == null) return false;
    _problem = null;
    _epoch++;
    return true;
  }

  /// 结束会话或上下文失效：清空未完成问题（不触碰草稿）。
  void clear() {
    if (_problem == null) return;
    _problem = null;
    _epoch++;
  }

  String _bounded(String text) {
    if (maxOriginalCharacters <= 0) return '';
    final runes = text.runes;
    if (runes.length <= maxOriginalCharacters) return text;
    return String.fromCharCodes(runes.take(maxOriginalCharacters));
  }
}
