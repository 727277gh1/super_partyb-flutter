import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';

import 'api_providers.dart';
import 'storage_providers.dart';

/// 规则列表首拉（供 [HabitsPage.loadHabits] 注入）。
///
/// 用 FutureProvider 缓存首拉，刷新走 `ref.invalidate`。
final habitsProvider = FutureProvider<List<UserHabit>>((ref) async {
  return ref.watch(habitApiProvider).listHabits();
});

/// 执行历史首拉（跨规则，含无 pattern 的候选建议记录）。
final habitRunsProvider = FutureProvider<List<HabitRun>>((ref) async {
  return ref.watch(habitApiProvider).listAllRuns();
});

// ==================== 主题模式 ====================

/// 主题模式控制器。
///
/// ## 为什么 `build()` 里同步返回 system 再异步纠正
///
/// `Notifier.build()` 必须**同步**返回一个值，而偏好读的是数据库（异步）。
/// 故先返回 `ThemeMode.system`（与「从未设置过」的默认行为一致），随后
/// `unawaited(restore())` 把真实值补上。这与 [AuthStateNotifier] 用
/// `AuthState.unknown` 占位是同一手法。
///
/// 代价是启动瞬间可能用 system 渲染一帧再切到用户设的模式（如果用户设的是
/// 深色而系统是浅色，会闪一下）。可接受：读取是本机数据库的一次查询，
/// 通常在同一帧内完成；若要彻底消除，得把偏好读取提到 `runApp` 之前
/// ——那会让启动多一次 await，代价更大。
class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() {
    unawaited(restore());
    return ThemeMode.system;
  }

  /// 从偏好存储恢复。
  Future<void> restore() async {
    try {
      final prefs = ref.read(preferencesStoreProvider);
      final raw = await prefs.getString(SpbThemeMode.prefKey);
      state = SpbThemeMode.decode(raw);
    } catch (e) {
      // 读不到就保持 system：偏好是配置，不该让应用起不来。
      SpbLog.warn('恢复主题模式失败', {'error': e.toString()});
    }
  }

  /// 设置并持久化。
  ///
  /// 先改 `state` 再落盘：主题要即时生效，落盘失败也不该让界面停在上一个
  /// 模式（下次启动会回到旧值，用户能看出「没存住」并重试）。
  Future<void> setMode(ThemeMode mode) async {
    if (state == mode) return;
    state = mode;
    try {
      final prefs = ref.read(preferencesStoreProvider);
      await prefs.setString(SpbThemeMode.prefKey, SpbThemeMode.encode(mode));
    } catch (e) {
      SpbLog.warn('保存主题模式失败', {'error': e.toString()});
    }
  }
}

/// 当前主题模式。
final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

/// 读取主题模式（供设置页注入）。
final loadThemeModeProvider = Provider<LoadThemeMode>((ref) {
  return () async {
    final prefs = ref.read(preferencesStoreProvider);
    return SpbThemeMode.decode(await prefs.getString(SpbThemeMode.prefKey));
  };
});

/// 保存主题模式（供设置页注入）。
///
/// 走 `themeModeProvider` 而不是直接写库：这样设置页的改动会立刻反映到
/// `MaterialApp.router` 的 `themeMode` 上（两者读的是同一个 provider）。
final saveThemeModeProvider = Provider<SaveThemeMode>((ref) {
  return (mode) => ref.read(themeModeProvider.notifier).setMode(mode);
});

// ==================== 用户偏好 ====================

/// 读取用户偏好（供设置页注入）。
///
/// 失败**不吞**：设置页需要区分「读到空偏好」与「读不到」——后者应显示重试
/// 入口，而不是渲染一个看起来像「你的偏好是空的」的空表单（用户可能就此
/// 覆盖掉真实值）。
final loadUserPreferencesProvider = Provider<LoadUserPreferences>((ref) {
  final api = ref.watch(chatApiProvider);
  return api.getPreferences;
});

/// 保存用户偏好（供设置页注入）。
///
/// ## 空值参数是「不改」而非「清空」
///
/// 直接转发给 `ChatApi.updatePreferences`：它只把**非 null** 的键拼进 body
/// （服务端是部分更新语义）。清空某项要显式传空串。
///
/// ## 不做本地缓存
///
/// 返回的是服务端**回读的生效值**，页面直接用它替换本地状态。在本层再存一份
/// 只会制造第二个真源（另一台设备改了之后本层不知道）。
final saveUserPreferencesProvider = Provider<SaveUserPreferences>((ref) {
  final api = ref.watch(chatApiProvider);
  return api.updatePreferences;
});

/// 读取可选 agent 列表（供对话页的切换入口注入）。
///
/// ## 失败不吞成空列表
///
/// 空列表会让入口**隐藏**——与「真的没有 agent」表现相同。而入口自身已把
/// 「加载失败」处理为「隐藏 + 记日志」（见 `AgentSwitcher` 的类文档），故这里
/// 直接抛出即可，不必转成空列表（转了就丢失了「失败」这一信息）。
final loadAgentsProvider = Provider<LoadAgents>((ref) {
  final api = ref.watch(agentsApiProvider);
  return api.listAgents;
});

/// `agent_id` → 展示名（`GET /api/agents` 的 `name`）。
///
/// ## 为什么需要它
///
/// `GET /chat/groups` 的 `active_session` **只有** `agent_id`（Go `groupToDict`
/// 明确不写 `agent_name`），而对话列表卡片要显示用户认得的名字而不是内部
/// 标识。注册表在装配层（`AgentsApi`），故按既有约定
/// （`groupFileSummary` 同款）在这里算成同步查表函数注入页面。
///
/// 与 webapp `ChatMessageList` 的 `agentNames`（id → name）同做法。
///
/// ## 未加载完/失败时给空 Map
///
/// 与 `groupFileSummariesProvider` 同取向：一个展示细节不该阻断对话列表。
/// 空 Map 时页面回退显示 `agent_id`；加载完成后 provider 发新值、路由重建，
/// 名称自然替换掉 id。`GET /api/agents` 只返回 active agent（服务端
/// `ListAgents` 已过滤），故已归档 agent 永远查不到——页面的 id 兜底正是
/// 为这种情况准备的。
final agentNamesProvider = FutureProvider<Map<String, String>>((ref) async {
  final agents = await ref.watch(loadAgentsProvider)();
  return {for (final a in agents) a.id: a.name};
});

/// 设置页「默认 Agent」下拉的候选项。
///
/// ## 为什么要单独包一层 FutureProvider
///
/// [loadAgentsProvider] 是同步 `Provider<LoadAgents>`（返回 `Future`），而
/// `SettingsPage` 是 StatefulWidget、收的是**已解析**的
/// `List<PreferenceAgentOption>`——不能直接喂 `AsyncValue`。这里做两件事：
/// 把 Future 解析掉，并把 `Agent` 映射成卡片要求的最小类型
/// （`PreferenceAgentOption(id, name)`，理由见 `user_preferences_section.dart`
/// 的类文档：卡片不需要 provider / skills / status 这些字段）。
///
/// ## 调用点用 `.value ?? const []`，不因列表晚到而重建表单
///
/// 若改成把 `AsyncValue` 整体喂给页面（loading 时换成一个转圈占位），
/// `UserPreferencesSection` 的 `State` 会被销毁重建，**用户已填的草稿全部丢失**
/// ——这与设置页已确立的「草稿 vs 权威值」约定（改动不即时落盘、只有点保存
/// 才提交）直接冲突。
///
/// 用 `.value ?? const []` 则**整棵树形状不变**：agent 列表晚到时只是下拉的
/// `items` 多出几项，`State` 一直存活，草稿不受影响。代价是列表未就绪/加载
/// 失败时下拉只有「自动」一项（与「本端确实没接」表现相同）——不谎报失败，
/// 也不因一个可选下拉而阻塞整个表单。
///
/// ## 服务端只返回 active
///
/// `AgentsApi.listAgents` 走 `GET /api/agents`，服务端 `ListAgents` 已按
/// `filterActive` 过滤。已归档/已删除的 agent 不在列表里，故若用户曾把它设为
/// 默认值，卡片会用「（已失效）」那一项兜住（见 `_buildDefaultAgent`）。
final preferenceAgentOptionsProvider =
    FutureProvider<List<PreferenceAgentOption>>((ref) async {
      final agents = await ref.watch(loadAgentsProvider)();
      return [
        for (final a in agents) PreferenceAgentOption(id: a.id, name: a.name),
      ];
    });
