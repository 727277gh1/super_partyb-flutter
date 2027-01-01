import 'package:flutter/foundation.dart';

/// 按对话保存输入框草稿（仅内存，随页面会话存活）。
///
/// 页面之间共享同一个实例：对话页写入、列表页展示预览。以 group id 作键，
/// 避免切走再回来时丢掉还没发出去的文字。
class ChatDraftStore extends ChangeNotifier {
  ChatDraftStore();

  /// 默认共享实例；测试可自行 new 一个注入，避免跨用例污染。
  static final ChatDraftStore instance = ChatDraftStore();

  final Map<String, String> _drafts = <String, String>{};

  /// 读取某个对话的草稿；没有或已清空时返回 null。
  String? textOf(String groupId) {
    final text = _drafts[groupId];
    if (text == null || text.trim().isEmpty) return null;
    return text;
  }

  /// 写入草稿；空白文本等价于清除。
  void setText(String groupId, String text) {
    final current = _drafts[groupId];
    if (text.trim().isEmpty) {
      if (current == null) return;
      _drafts.remove(groupId);
      notifyListeners();
      return;
    }
    if (current == text) return;
    _drafts[groupId] = text;
    notifyListeners();
  }

  /// 清除某个对话的草稿。
  void clear(String groupId) {
    if (_drafts.remove(groupId) != null) notifyListeners();
  }

  /// 清空全部草稿（测试隔离用）。
  void clearAll() {
    if (_drafts.isEmpty) return;
    _drafts.clear();
    notifyListeners();
  }
}
