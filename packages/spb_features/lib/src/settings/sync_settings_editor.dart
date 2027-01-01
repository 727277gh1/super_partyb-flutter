import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';

/// 生命周期与设置页一致。切标签、滚出视口都不能丢掉编辑中的内容。
class SyncSettingsEditor extends ChangeNotifier {
  SyncSettingsEditor({
    required this.loadSettings,
    required this.saveSettings,
    required this.loadGroups,
    required this.scanGroups,
    required this.pickDirectory,
    required this.onError,
    required this.onSaveFailed,
  });

  final Future<SyncSettings> Function() loadSettings;
  final Future<void> Function(SyncSettings) saveSettings;
  final Future<List<ChatGroup>> Function() loadGroups;
  final Future<List<LocalGroupStats>> Function() scanGroups;
  final Future<String?> Function() pickDirectory;
  final ValueChanged<String?> onError;
  final VoidCallback onSaveFailed;

  // 清空输入框是合法的中间态，保留最后一次有效的字节数。
  final maxSizeController = TextEditingController();
  SyncSettings? _draft;
  SyncSettings? _saved;
  SyncSettings? get draft => _draft;
  bool get dirty => _draft != _saved;
  bool _loading = false;
  bool get loading => _loading;
  bool _saving = false;
  bool get saving => _saving;
  bool _savedHint = false;
  bool get savedHint => _savedHint && !dirty;
  bool _disposed = false;

  List<ChatGroup>? _groups;
  List<ChatGroup>? get groups => _groups;
  bool _loadingGroups = false;
  bool get loadingGroups => _loadingGroups;
  String? _groupsError;
  String? get groupsError => _groupsError;

  LocalSyncStats? _stats;
  LocalSyncStats? get stats => _stats;
  bool _loadingStats = false;
  bool get loadingStats => _loadingStats;
  int _scanGeneration = 0;

  Future<void> load() async {
    if (_loading || _draft != null || _disposed) return;
    _loading = true;
    onError(null);
    notifyListeners();
    try {
      final settings = await loadSettings();
      if (_disposed) return;
      _saved = settings;
      _restoreSaved();
      unawaited(_loadStats());
      if (!settings.scope.allGroups) unawaited(ensureGroups());
    } catch (e) {
      if (!_disposed) onError('读取设置失败：$e');
    } finally {
      _loading = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _restoreSaved() {
    _draft = _saved;
    maxSizeController.text = '${_saved!.filter.maxFileSize ~/ (1024 * 1024)}';
  }

  void discard() {
    if (_saving || !dirty) return;
    final rootChanged = _draft?.localRoot != _saved?.localRoot;
    _restoreSaved();
    if (rootChanged) unawaited(_loadStats());
    notifyListeners();
  }

  /// 只提交点击时的快照。保存期间若有新改动，仍需拦截离开操作。
  Future<bool> save() async {
    final snapshot = _draft;
    if (snapshot == null || _saving || _disposed) return false;
    _saving = true;
    _savedHint = false;
    onError(null);
    notifyListeners();
    try {
      await saveSettings(snapshot);
      if (_disposed) return false;
      _saved = snapshot;
      _savedHint = true;
      unawaited(_loadStats());
      return !dirty;
    } catch (e) {
      if (!_disposed) {
        onError('保存失败：$e');
        onSaveFailed();
      }
      return false;
    } finally {
      _saving = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _edit(SyncSettings next) {
    _draft = next;
    _savedHint = false;
    notifyListeners();
  }

  Future<void> chooseDirectory() async {
    try {
      final picked = await pickDirectory();
      if (_disposed || picked == null) return;
      // 选择器返回时合并到最新草稿，旧目录仍在途的统计也随之失效。
      _scanGeneration++;
      _stats = null;
      _loadingStats = false;
      _edit(_draft!.copyWith(localRoot: picked));
    } catch (e) {
      if (!_disposed) onError('无法打开目录选择器：$e');
    }
  }

  void setScopeAll(bool all) {
    final draft = _draft!;
    _edit(draft.copyWith(scope: draft.scope.copyWith(allGroups: all)));
    if (!all) unawaited(ensureGroups());
  }

  void toggleGroup(String groupId, bool selected) {
    final draft = _draft!;
    final ids = List<String>.of(draft.scope.groupIds);
    if (selected) {
      ids.add(groupId);
    } else {
      ids.remove(groupId);
    }
    _edit(draft.copyWith(scope: draft.scope.copyWith(groupIds: ids)));
  }

  void setIncludeMedia(bool value) {
    final draft = _draft!;
    _edit(draft.copyWith(filter: draft.filter.copyWith(includeMedia: value)));
  }

  void setMaxSizeFromField(String raw) {
    final mb = int.tryParse(raw.trim());
    if (mb == null || mb < 0) return;
    final draft = _draft!;
    _edit(
      draft.copyWith(
        filter: draft.filter.copyWith(maxFileSize: mb * 1024 * 1024),
      ),
    );
  }

  void setSinceDays(int? days) =>
      _edit(_draft!.copyWith(sinceDays: days, clearSinceDays: days == null));

  void setAutoGroupOpen(bool value) =>
      _edit(_draft!.copyWith(auto: _draft!.auto.copyWith(onGroupOpen: value)));
  void setAutoOnLaunch(bool value) =>
      _edit(_draft!.copyWith(auto: _draft!.auto.copyWith(onLaunch: value)));
  void setAutoInterval(int? minutes) {
    if (minutes == null) return;
    _edit(
      _draft!.copyWith(auto: _draft!.auto.copyWith(intervalMinutes: minutes)),
    );
  }

  Future<void> ensureGroups() async {
    if (_loadingGroups || _groups != null || _disposed) return;
    _loadingGroups = true;
    _groupsError = null;
    notifyListeners();
    try {
      final result = await loadGroups();
      if (!_disposed) _groups = result;
    } catch (e) {
      if (!_disposed) _groupsError = '读取对话列表失败：$e';
    } finally {
      _loadingGroups = false;
      if (!_disposed) notifyListeners();
    }
  }

  void afterPrune(PruneOutcome outcome) {
    if (outcome.hasFailures) {
      final first = outcome.failed.entries.first;
      onError(
        '清理完成：删除 ${outcome.deleted} 个，'
        '${outcome.failed.length} 个失败（${first.key}：${first.value}）',
      );
    } else {
      _savedHint = true;
    }
    unawaited(_loadStats());
  }

  Future<void> _loadStats() async {
    final generation = ++_scanGeneration;
    // 扫描回调读取已保存目录，不能把结果展示在尚未保存的新目录下。
    if (_saved?.localRoot != _draft?.localRoot || !_draft!.hasLocalRoot) {
      _stats = null;
      _loadingStats = false;
      notifyListeners();
      return;
    }
    _loadingStats = true;
    notifyListeners();
    try {
      final entries = await scanGroups();
      if (_disposed || generation != _scanGeneration) return;
      _stats = LocalSyncStats(
        groupCount: entries.length,
        fileCount: entries.fold(0, (s, g) => s + g.fileCount),
        totalBytes: entries.fold(0, (s, g) => s + g.totalBytes),
      );
    } catch (e) {
      if (_disposed || generation != _scanGeneration) return;
      SpbLog.warn('统计本地同步目录失败', {'error': e.toString()});
      _stats = LocalSyncStats.empty;
    } finally {
      if (!_disposed && generation == _scanGeneration) {
        _loadingStats = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    maxSizeController.dispose();
    super.dispose();
  }
}
