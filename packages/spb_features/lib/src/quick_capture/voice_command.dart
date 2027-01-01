/// 语音命令的**客户端闭集**与文本匹配。
///
/// ## 为什么是闭集而不是「让模型决定做什么」
///
/// 语音命令直接改界面状态（跳页、返回、清草稿）。若把识别文本交给任意执行器
/// 或让模型自由生成动作，误识别就从「显示错了字」升级成「执行了没要求的
/// 操作」，而用户在说话时看不到执行结果，也无法撤销跳页。故此处只有**枚举 +
/// 别名表**：每一项都是写死的、可枚举的、有确定语义的动作。
///
/// 新增命令必须同时满足：语义唯一、可用一句话说清、执行前不需要额外参数。
/// 需要参数的命令（「打开那个对话」）不属于本机制——它要先解析指代，而指代
/// 解析失败时用户看到的是「什么都没发生」。
///
/// ## 为什么不用模糊匹配 / 编辑距离
///
/// 模糊匹配让「打开设置」与「设置是什么意思」之间没有清晰边界：阈值调宽会
/// 把普通听写误当命令执行，调窄则用户说十遍才命中一次。这里要求**规范化后
/// 精确相等**——宁可让用户重说一遍，也不要在没说清时执行。
///
/// ## 为什么匹配与执行分离
///
/// 本文件只做「文本 → 命令」的纯函数映射（无 Flutter、无路由、无副作用），
/// 于是它可以被无头单测穷举；执行由页面/宿主负责。若把两者写在一起，测试
/// 就得拉起整棵 widget 树才能验证「哪个词算命令」。
///
/// 文件里唯一的非纯函数部分是本文件末尾的 [VoiceCommandIntent]：它只是
/// 「有新请求了」的通知，不含识别与执行，也不依赖 Riverpod、路由或页面。
library;

import 'package:flutter/foundation.dart';

/// 首批支持的语音命令。
///
/// 顺序不代表优先级。**没有**发送、清空草稿、删除、登出、权限或账号变更：
/// 这些要么不可逆，要么必须有明确的界面对象（发送给谁、删哪一条），而语音
/// 识别在此之上加了一层不确定性。
enum VoiceCommand {
  /// 打开设置页（`/settings`）。
  ///
  /// 宿主决定怎么开（单窗口替换路由 / 移动端压栈），页面只负责确认草稿。
  openSettings,

  /// 返回上一页。
  ///
  /// 与「取消」不同：返回会离开本页，有草稿时由页面弹确认框（复用系统
  /// 返回键的同一套语义）。
  goBack,

  /// 重录一条命令：丢弃这次识别结果，重新开麦，**不动**已有草稿。
  rerecord,

  /// 取消本次语音命令：退出命令模式，不执行任何操作，也不清空草稿。
  cancel,
}

/// 每条命令的规范说法。键是 [VoiceCommand]，值是**规范化后**的别名。
///
/// ## 为什么要写多个别名
///
/// ASR 会稳定地输出「打开设置页」「去设置」这类同义说法，而用户不会背命令
/// 手册。别名是产品决定的一部分：只收**同一意图、无歧义**的说法，且不同
/// 命令的别名集合必须互不相交（交集由 [matchVoiceCommand] 判为歧义）。
const Map<VoiceCommand, List<String>> voiceCommandAliases = {
  VoiceCommand.openSettings: [
    '打开设置',
    '打开设置页',
    '打开设置页面',
    '打开设置窗口',
    '去设置',
    '打开偏好设置',
    '设置',
  ],
  VoiceCommand.goBack: ['返回', '后退', '返回上一页', '回到上一页', '返回到上一页'],
  VoiceCommand.rerecord: ['重录', '重新录', '重新录音', '重新录制', '重来'],
  VoiceCommand.cancel: ['取消', '取消命令', '算了', '不用了'],
};

/// 匹配时可忽略的开头客套语（反复剥离）。
///
/// 只剥离**开头**：句中出现的「请」是正文的一部分（「请把这句话翻译一下」
/// 里的「请」不能删，虽然它本来也不是命令）。
const List<String> _leadingFillers = ['请', '麻烦', '帮我', '帮忙', '请帮我'];

/// 归一化后仍可能是命令的最长字符数。
///
/// 仅用于**提前放弃**：命令别名最长 6 个字符（「打开设置页面」），再留出
/// 客套语与句末标点的余量。超长文本一定是听写内容，不必逐个别名比对——它
/// 也可能是一整段话，逐条比较纯属浪费。
const int _maxCommandLength = 16;

/// 句末/句中的标点。ASR 常自带「。」「？」或逗号。
bool _isPunctuation(String ch) {
  const punctuation = '。！？，、；：,.!?;:、·…—～~"\'“”‘’（）()【】[]《》 \t\n\r';
  return punctuation.contains(ch);
}

/// 归一化：去标点与空白、剥离开头客套语。
///
/// 不做 Unicode 全半角归一：命令别名全是中文汉字，ASR 不会把「设置」输出成
/// 全角变体；为不存在的场景引入 `characters` 依赖没有收益。
String normalizeVoiceText(String raw) {
  final buffer = StringBuffer();
  for (final rune in raw.runes) {
    final ch = String.fromCharCode(rune);
    if (_isPunctuation(ch)) continue;
    buffer.write(ch);
  }
  var text = buffer.toString();

  // 反复剥离，直到不再缩短（「请帮我打开设置」需要剥两次）。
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

/// 纯语气词/口头禅：ASR 噪声不应进入决策或草稿。
///
/// 只在整句规范化后精确命中时丢弃，避免把含实词的句子误删。
const Set<String> _voiceFillerTokens = {
  '嗯',
  '恩',
  '呃',
  '额',
  '哦',
  '唔',
  '啊',
  '哎',
  '唉',
  '诶',
  '欸',
  '嗯嗯',
  '啊啊',
  '呃呃',
  '嗯哼',
};

bool isVoiceFillerOnly(String raw) {
  final normalized = normalizeVoiceText(raw);
  if (normalized.isEmpty) return true;
  return _voiceFillerTokens.contains(normalized);
}

/// 一条识别文本的匹配结果。
///
/// ## 为什么用类而不是可空枚举
///
/// 页面需要区分三种情况并给出**不同**提示：命中（执行）、歧义（可能说错了，
/// 应重说）、未命中（不是命令）。用 `null` 表达后两者会让提示文案退化成
/// 一句含糊的「没听懂」，用户无法判断该重说还是该改用打字。
class VoiceCommandMatch {
  const VoiceCommandMatch._({
    required this.command,
    required this.normalized,
    this.ambiguous = false,
  });

  /// 命中的命令；null 表示未命中或歧义。
  final VoiceCommand? command;

  /// 归一化后的文本（诊断与测试用，不展示给用户）。
  final String normalized;

  /// 文本同时命中了两条以上**不同**命令的别名。
  final bool ambiguous;

  /// 是否有唯一命中。
  bool get matched => command != null;
}

/// 把一条识别文本映射到命令。
///
/// 规则：归一化 → 与各命令的别名做**精确**比较 → 唯一命中才返回命令。
/// 命中多条不同命令视为歧义（不执行），宁可不做也不猜。
VoiceCommandMatch matchVoiceCommand(String raw) {
  final normalized = normalizeVoiceText(raw);
  if (normalized.isEmpty || normalized.length > _maxCommandLength) {
    return VoiceCommandMatch._(command: null, normalized: normalized);
  }

  VoiceCommand? hit;
  for (final entry in voiceCommandAliases.entries) {
    if (!entry.value.contains(normalized)) continue;
    if (hit != null && hit != entry.key) {
      return VoiceCommandMatch._(
        command: null,
        normalized: normalized,
        ambiguous: true,
      );
    }
    hit = entry.key;
  }
  return VoiceCommandMatch._(command: hit, normalized: normalized);
}

/// 重输流程里的控制短语（**不属于**命令模式闭集）。
///
/// ## 为什么单独一套规则
///
/// 「跳过这句」只在**已经存在一个待恢复问题**时才有效（由页面判定），因此
/// 它不能搭 `voiceCommandAliases` 的车：那条闭集只用于用户显式进入的一次性
/// 命令模式，若归入其中，普通听写里的「跳过这句」也会被当成命令。
///
/// ## 为何仍要求整句精确相等
///
/// 免手时用户看不到结果，误执行「跳过」= 让已说出口的内容默默丢失。所以只
/// 收整句恰好是别名的情形，并额外排除：
/// - 疑问（句末问号、`吗`/`呢`结尾）：用户在问「可以跳过吗」，不是下令；
/// - 否定（`不`/`别`/`没`/`匆`）：那是拒绝跳过；
/// - 引用（整句被引号包住）：那是让别人说或读出来的内容；
/// - 额外正文：「跳过这句然后打开设置」是复合请求，不执行其中任何一项。
enum VoiceReentryControl {
  /// 明确跳过当前待恢复问题：不动草稿，也不授权发送。
  skip,
}

/// 每条控制短语的规范说法（**规范化后**的整句别名）。
const Map<VoiceReentryControl, List<String>> voiceReentryControlAliases = {
  VoiceReentryControl.skip: ['跳过这句', '跳过这段', '这句跳过', '跳过吧', '跳过'],
};

/// 否定/条件否定标记：出现任一即不当作控制短语。
const List<String> _negationMarkers = ['不', '别', '没', '勿'];

/// 疑问结尾：`跳过这句吗` 是在提问，不是下令。
const List<String> _questionSuffixes = ['吗', '呢'];

/// 整句引用包裹符号对。
const List<List<String>> _quotePairs = [
  ['“', '”'],
  ['"', '"'],
  ['「', '」'],
  ['『', '』'],
  ['‘', '’'],
];

/// 一条识别文本是否是在说「跳过这句」。
///
/// 返回 true 仅当整句恰好是控制短语别名，且不是疑问、否定或引用；调用方
/// 还需先确认当前确实存在待恢复问题（否则它只是普通听写）。
bool matchVoiceReentryControl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return false;
  for (final pair in _quotePairs) {
    if (trimmed.length > pair[0].length + pair[1].length &&
        trimmed.startsWith(pair[0]) &&
        trimmed.endsWith(pair[1])) {
      return false;
    }
  }
  if (trimmed.endsWith('？') || trimmed.endsWith('?')) return false;
  final normalized = normalizeVoiceText(trimmed);
  if (normalized.isEmpty || normalized.length > _maxCommandLength) {
    return false;
  }
  for (final suffix in _questionSuffixes) {
    if (normalized.endsWith(suffix)) return false;
  }
  for (final marker in _negationMarkers) {
    if (normalized.contains(marker)) return false;
  }
  return voiceReentryControlAliases.values
      .expand((aliases) => aliases)
      .any((alias) => alias == normalized);
}

/// 仅免手上下文启用的播放控制；不加入普通命令或服务端 VoiceIntent。
/// 保留疑问、引用、否定和组合句边界，仅允许整句闭集。
bool matchHandsFreePlaybackCommand(String raw) {
  var text = raw.trim();
  if (text.isEmpty || text.length > 40) return false;
  // 只去声明式句末标点，不移除问号、引号、句中标点或空白。
  text = text.replaceFirst(RegExp(r'[。！!.]+$'), '').trim();
  const aliases = {
    '重新播放刚刚的回复',
    '重新播放刚才的回复',
    '重新播放刚才的回答',
    '重播刚刚的回复',
    '重播刚才的回答',
    '再读一遍刚才的回答',
    '再读一遍刚刚的回复',
    '把刚才的回答再读一遍',
    '把刚刚的回复再播放一遍',
    '重播最近回复',
  };
  return aliases.contains(text);
}

/// 宿主 → 快速输入页的「请开始一条语音命令」请求。
///
/// ## 为什么要一个对象，而不是让宿主直接调控制器
///
/// 命令模式是**页面**的状态（哪一帧显示什么提示、退出后草稿怎么办）。若快捷
/// 入口绕开页面直接调 `VoiceActivationController.startVoiceCommand()`，麦克
/// 风在录「命令」，而页面仍按听写渲染——同一句话会被追加成草稿而不是被分派
/// （这正是移动端小组件入口曾经的行为）。把意图投给页面，页面成为唯一的
/// 状态负责人：它自己开麦、自己渲染模式、自己在结束时收尾。
///
/// ## 为什么是「取走」而不是计数器
///
/// 请求可能比页面早到（冷启动、后台挂起后回前台）：那时页面还不存在，
/// 计数器无从比较，只能靠「有未消费的请求」表达。页面挂载时 [take] 一次，
/// 就同时覆盖了「先请求后打开」和「已打开再请求」两种时序，不存在
/// 「页面挂载时把已有计数当成新请求」的误判（那会让一次听写唤醒误进命令模式）。
class VoiceCommandIntent extends ChangeNotifier {
  bool _pending = false;

  /// 是否有页面尚未取走的请求。
  bool get pending => _pending;

  /// 标记「接下来打开（或已打开的）输入页要直接录一条语音命令」。
  ///
  /// 只标脏不携带内容：命令永远是「下一条转写」，没有参数可传。
  void request() {
    if (_pending) return;
    _pending = true;
    notifyListeners();
  }

  /// 页面取走请求。没有请求时返回 false（调用方据此决定是否进入命令模式）。
  bool take() {
    if (!_pending) return false;
    // 不 notify：消费本身不应再触发监听器，否则会重入 [request] 的监听方。
    _pending = false;
    return true;
  }

  /// 放弃请求（页面关闭时调用，避免一个没人消费的请求在下一次挂载时生效）。
  void clear() {
    _pending = false;
  }
}

/// 宿主请求免手页接管当前唤醒录音/结果或重新开始连续输入。
/// 独立于一次性命令通道；重复通知合并，页面只消费一次。
class HandsFreeWakeIntent extends VoiceCommandIntent {}
