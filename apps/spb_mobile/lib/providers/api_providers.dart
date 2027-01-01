import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_api/spb_api.dart';

import 'network_providers.dart';

/// Chat API 客户端。
final chatApiProvider = Provider<ChatApi>((ref) {
  return ChatApi(ref.watch(dioProvider));
});

/// 语音转写 API 与普通业务请求共用登录态与 endpoint 健康检查。
final speechApiProvider = Provider<SpeechApi>((ref) {
  return SpeechApi(ref.watch(dioProvider));
});

/// 连续语音决策（Jev）客户端：与转写共用登录态 Dio 与 endpoint 健康检查，
/// 不另建连接池（否则换网/切账号时两条链路会各自漂移）。
final voiceDecisionApiProvider = Provider<VoiceDecisionApi>((ref) {
  return VoiceDecisionApi(ref.watch(dioProvider));
});

/// 草稿改写客户端：与决策/转写共用同一登录态 Dio。
final voiceDraftEditApiProvider = Provider<VoiceDraftEditApi>((ref) {
  return VoiceDraftEditApi(ref.watch(dioProvider));
});

/// 工作概览 API 客户端（`GET /me/overview`，与 [chatApiProvider] 共用 Dio）。
///
/// 单独一个 provider：`/me/overview` 是用户级聚合端点，与对话语义无关
/// （同 `NoticesApi` 的取舍）。
final overviewApiProvider = Provider<OverviewApi>((ref) {
  return OverviewApi(ref.watch(dioProvider));
});

/// 目标 / 任务 API 客户端（与 [chatApiProvider] 共用同一个 [dioProvider]）。
///
/// 单独一个 provider 而不是塞进 [chatApiProvider]：`GoalApi` 的 12 个端点
/// 属于「目标管理」这个可独立关闭的子系统（与 `HabitApi` 同一取舍）。
final goalApiProvider = Provider<GoalApi>((ref) {
  return GoalApi(ref.watch(dioProvider));
});

// ==================== 习惯（habit）====================
//
// 与桌面端逐字同构（两端共享同一组端点，见 `spb_api` 的 [HabitApi]）。
// **不抽到共享包**：`apps/*` 之间不互相依赖（只依赖 `packages/*`），且习惯
// 页面在两端的导航语义不同（移动端 `context.push` 会带底部标签栏）。

/// 习惯 API 客户端（与 [chatApiProvider] 共用同一个 [dioProvider]）。
final habitApiProvider = Provider<HabitApi>((ref) {
  return HabitApi(ref.watch(dioProvider));
});

// ==================== 记忆（memory）====================
//
// 与另一端逐字同构（同一组端点，见 `spb_api` 的 [MemoryApi]）。
// 两端各自持有 provider 而不共享：`apps/*` 之间不互相依赖（只依赖 `packages/*`）。

/// 用户记忆 API 客户端（与 [chatApiProvider] 共用同一个 [dioProvider]）。
final memoryApiProvider = Provider<MemoryApi>((ref) {
  return MemoryApi(ref.watch(dioProvider));
});

// ==================== 用户孪生（twin）====================
//
// 与另一端逐字同构（同一组端点，见 `spb_api` 的 [TwinApi] 与 api-contract
// §5.2.4）。两端各自持有 provider 而不共享：`apps/*` 之间不互相依赖。

/// 用户孪生 API 客户端（与 [chatApiProvider] 共用同一个 [dioProvider]）。
final twinApiProvider = Provider<TwinApi>((ref) {
  return TwinApi(ref.watch(dioProvider));
});

// ==================== 交付物同步 ====================
//
// 移动端同样具备同步能力（把交付物拉到手机存储），但**没有目录选择器**：
// Android/iOS 的应用沙箱目录由系统分配，用户不选路径。故：
// - 目录固定为应用支持目录下的 `deliverables/`；
// - 同步页的「选择目录」按钮会被隐藏（页面读 `pickDirectory` 返回 null
//   即视为「无目录选择能力」，UI 上仍可用）。
//
// 设置页（含同步范围/媒体开关）在移动端的接入属后续任务；本轮先把 provider
// 与同步页接线补齐，使两端行为一致。

/// UFS API 客户端。
final ufsApiProvider = Provider<UfsApi>((ref) {
  return UfsApi(ref.watch(ufsDioProvider));
});

// ==================== 小程序工作台（miniapp BFF）====================
//
// 与桌面端不同：**只有移动端**接这组端点（它是为小程序/移动端做的投影层）。
//
// 页面全部依赖注入（见 `miniapp.dart` 的说明），故这里只做「把 MiniappApi
// 的方法绑成页面要的回调」，不含业务规则。

/// 小程序 BFF 客户端。
///
/// 与 [chatApiProvider] 共用同一个 [dioProvider]（同一 baseUrl + 同一认证
/// 拦截器），只是端点前缀不同（`/chat/miniapp/*` 也在 PartyB API 下）。
final miniappApiProvider = Provider<MiniappApi>((ref) {
  return MiniappApi(ref.watch(dioProvider));
});

// ==================== Agent 目录与会话切换 ====================

/// Agent API 客户端。
///
/// 单独一个 provider（而非复用 `chatApiProvider`）：`/api/agents` 与
/// `/chat/*` 是两套命名空间，分开便于将来按需替换/禁用。
final agentsApiProvider = Provider<AgentsApi>((ref) {
  return AgentsApi(ref.watch(dioProvider));
});
