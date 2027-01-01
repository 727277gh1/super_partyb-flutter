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
// 端点真源见 `spb_api` 的 [HabitApi] 类文档。
//
// 两个 app 都需要这组 provider（桌面端与移动端都支持习惯），但**各自复制**
// 而非共享：`apps/*` 之间不互相依赖（只依赖 `packages/*`），且两端的错误翻译
// 文案（snackbar）本来就不同。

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

/// UFS API 客户端（独立 baseUrl，与 PartyB API 不同服务）。
final ufsApiProvider = Provider<UfsApi>((ref) {
  return UfsApi(ref.watch(ufsDioProvider));
});

// ==================== Agent 目录与会话切换 ====================

/// Agent API 客户端。
///
/// 单独一个 provider（而非复用 `chatApiProvider`）：`/api/agents` 与
/// `/chat/*` 是两套命名空间，分开便于将来按需替换/禁用。
final agentsApiProvider = Provider<AgentsApi>((ref) {
  return AgentsApi(ref.watch(dioProvider));
});

// ==================== 小程序工作台（miniapp BFF）====================
//
// 两端共用同一组端点（`/chat/miniapp/*` 是 PartyB API 的投影层，见
// `internal/server/miniapp.go`），故装配与移动端同构——实现细节与理由见
// 移动端 `providers.dart` 的同名 provider。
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
