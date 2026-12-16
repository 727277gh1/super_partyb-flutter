import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'auth_interceptor.dart' show unwrapItems;
import 'chat_http.dart';

class ChatGroupEndpoints {
  ChatGroupEndpoints(this._http);
  final ChatHttp _http;

  Future<VisualizationRevision> visualizationRevision(
    String groupId,
    String artifactId,
    int revision,
  ) async {
    final res = await _http.get(
      '/chat/groups/${Uri.encodeComponent(groupId)}/visualizations/${Uri.encodeComponent(artifactId)}/revisions/$revision',
    );
    return VisualizationRevision.fromJson(ChatHttp.asMap(res));
  }

  Future<VisualizationRecoveryPage> visualizationEvents(
    String groupId, {
    int after = 0,
    int? through,
  }) async {
    final res = await _http.get(
      '/chat/groups/${Uri.encodeComponent(groupId)}/visualization-events',
      query: {
        'after_global_seq': after,
        if (through != null) 'through_global_seq': through,
        'limit': 200,
      },
    );
    return VisualizationRecoveryPage.fromJson(ChatHttp.asMap(res));
  }

  // ==================== 分组 ====================

  /// `GET /chat/groups?status=&limit=&offset=`
  Future<List<ChatGroup>> listGroups({
    String? status,
    int limit = 50,
    int offset = 0,
  }) async {
    final res = await _http.get(
      '/chat/groups',
      query: {
        if (status != null && status.isNotEmpty) 'status': status,
        'limit': limit,
        'offset': offset,
      },
    );
    return unwrapItems(res, ChatGroup.fromJson);
  }

  /// `GET /chat/groups/:group_id`
  Future<ChatGroup> getGroup(String groupId) async {
    final res = await _http.get('/chat/groups/$groupId');
    return ChatGroup.fromJson(ChatHttp.asMap(res));
  }

  /// `POST /chat/groups`
  Future<ChatGroup> createGroup({
    required String title,
    String? agentId,
    Map<String, dynamic>? metadata,
  }) async {
    final res = await _http.post(
      '/chat/groups',
      body: {
        'title': title,
        if (agentId != null) 'agent_id': agentId,
        if (metadata != null) 'metadata': metadata,
      },
    );
    return ChatGroup.fromJson(ChatHttp.asMap(res));
  }

  /// `PATCH /chat/groups/:group_id`
  ///
  /// 只发送显式传入的字段（PATCH 语义：未传的字段不变）。
  Future<ChatGroup> patchGroup(
    String groupId, {
    String? title,
    String? status,
    String? goal,
    Map<String, dynamic>? metadata,
  }) async {
    final res = await _http.patch(
      '/chat/groups/$groupId',
      body: {
        if (title != null) 'title': title,
        if (status != null) 'status': status,
        if (goal != null) 'goal': goal,
        if (metadata != null) 'metadata': metadata,
      },
    );
    return ChatGroup.fromJson(ChatHttp.asMap(res));
  }

  /// `POST /chat/groups/:group_id/title/regenerate`
  ///
  /// 重置标题状态（Go `210db5f3`）：删除 metadata.title_generated 标记 +
  /// 标题回默认占位符「新会话」。下一轮 turn 成功完成后 Title Gate 自动
  /// 重新生成语义标题（ShouldRun：title_generated=false 且标题为占位符）。
  ///
  /// 用途：自动起的标题不满意时，用户主动让它重新起（而不是手动改名——
  /// 手动改名会打 title_generated 标记，gate 永不覆盖）。
  /// 广播 `group_updated`，权威标题由订阅方（`GroupUpdate.applyTo`）刷新。
  Future<void> regenerateTitle(String groupId) =>
      _http.post('/chat/groups/$groupId/title/regenerate');

  /// `DELETE /chat/groups/:group_id`
  Future<void> deleteGroup(String groupId) =>
      _http.delete('/chat/groups/$groupId');

  /// `POST /chat/groups/:group_id/archive`
  Future<void> archiveGroup(String groupId) =>
      _http.post('/chat/groups/$groupId/archive');

  /// `POST /chat/groups/:group_id/unarchive`
  Future<void> unarchiveGroup(String groupId) =>
      _http.post('/chat/groups/$groupId/unarchive');

  // ==================== 归档结项快照 ====================
  //
  // 端点见 Go `internal/server/archive_site.go` 与 `archive_snapshot_download.go`。
  //
  // ## 为什么列表摘要走 group DTO，而这里只做「动作 + 下载」
  //
  // 快照摘要已嵌在 `GET /chat/groups` 的每个 group 里（`archive_snapshot`），
  // 列表页不需要逐个请求（N+1）。这里只提供：
  //   - 下载正文（markdown / html）
  //   - 站点重新部署 / 公开（两个异步动作）
  //
  // ## 为什么不提供「查询快照列表」方法
  //
  // `GET .../archive-snapshots` 返回该 group 的**全部历史版本**，而客户端
  // 目前只展示最新版（已嵌在 group 里）。没有调用方的方法不提前写——
  // 写了就要跟着服务端演进维护，且容易被人误用成列表数据源（N+1）。

  /// `GET .../archive-snapshots/:snapshot_id/markdown`
  ///
  /// 下载快照全文 markdown（权威正文，含诊断字段与完整对话摘要）。
  ///
  /// ## 为什么返回字节而不是 String
  ///
  /// 服务端流式转发 UFS 内容并带 `Content-Disposition: attachment`。返回
  /// `String` 会强制客户端按 UTF-8 解码——markdown 确实是 UTF-8，但保持字节
  /// 让调用方自己决定（写文件、解码展示、或原样转存）。与
  /// [MiniappApi.downloadArtifact] 的取舍一致。
  ///
  /// ## 状态码语义
  ///
  /// - 409：快照正文未就绪（`status != ready`），或该快照没有 markdown 形态
  /// - 410：UFS 侧文件已删（快照行还在，正文没了）
  /// - 502：UFS 不可达
  ///
  /// 这些都经 `ChatHttp` 转成 [HttpError]，调用方按 `statusCode` 区分。
  Future<List<int>> downloadSnapshotMarkdown(
    String groupId,
    String snapshotId,
  ) => _downloadSnapshot(groupId, snapshotId, 'markdown');

  /// `GET .../archive-snapshots/:snapshot_id/html`
  ///
  /// 下载自包含 HTML（单文件、内联样式，离线可读）。语义同
  /// [downloadSnapshotMarkdown]。
  Future<List<int>> downloadSnapshotHtml(String groupId, String snapshotId) =>
      _downloadSnapshot(groupId, snapshotId, 'html');

  Future<List<int>> _downloadSnapshot(
    String groupId,
    String snapshotId,
    String format,
  ) async {
    final path = '/chat/groups/$groupId/archive-snapshots/$snapshotId/$format';
    return _http.download(path);
  }

  /// `POST .../archive-snapshots/:snapshot_id/site/redeploy`
  ///
  /// 重新触发站点渲染。用于：
  /// - UFS 重启后站点被重置为 failed，需要一次显式 redeploy 才能恢复；
  /// - 改了站点源想重新编译；
  /// - 首次发布超时（`render_status` 长期 pending）。
  ///
  /// ## 返回值的两种「非错误」状态
  ///
  /// 服务端可能返回 `site_status` 为 `pending`（渲染仍在进行）或 `none`
  /// （站点从未建成、已重置待 worker 重建）——都是 **202 语义**，不是失败。
  /// 调用方应据此刷新列表而不是报错。
  Future<ArchiveSnapshotSiteAction> redeploySnapshotSite(
    String groupId,
    String snapshotId,
  ) => _siteAction(groupId, snapshotId, 'redeploy');

  /// `POST .../archive-snapshots/:snapshot_id/site/publish`
  ///
  /// 把站点从 staging 切到 production（**公开可见**）。
  ///
  /// ## ⚠️ UI 必须二次确认
  ///
  /// 发布后任何人拿到 URL 就能读，而快照含对话摘要与工作区结构。这是不可逆的
  /// 对外动作（撤回只能重新 deploy 回 staging，URL 已可能被转发出去）。
  Future<ArchiveSnapshotSiteAction> publishSnapshotSite(
    String groupId,
    String snapshotId,
  ) => _siteAction(groupId, snapshotId, 'publish');

  Future<ArchiveSnapshotSiteAction> _siteAction(
    String groupId,
    String snapshotId,
    String action,
  ) async {
    final res = await _http.post(
      '/chat/groups/$groupId/archive-snapshots/$snapshotId/site/$action',
    );
    return ArchiveSnapshotSiteAction.fromJson(ChatHttp.asMap(res));
  }

  // ==================== 群级开关与目标 ====================
  //
  // 这一组全部是服务端注册的 **PUT 专用端点**（`chat_ext.go:83-89`），
  // 而不是 `PATCH /chat/groups/:id` 的 metadata 通道。
  //
  // ## 为什么不能用 PATCH 的 metadata 通道
  //
  // PATCH 是**整包替换**语义：只提交 `{metadata: {goal_gate: ...}}` 会把
  // `metadata.tts` / `metadata.follow_up_suggest` 等其它子系统写入的键一并
  // 清掉（webapp 的历史 bug）。专用端点服务端做 CAS 读-改-写，既保留其它键，
  // 也不与 goal gate worker / title gate / 另一台设备等并发写者互相覆盖。
  //
  // ## 为什么这些方法都返回 void
  //
  // 服务端只回 `{updated: true}` / `{enabled: ...}` / `{tts: ...}`，**没有**
  // group。若照 `ChatGroup.fromJson({updated: true})` 解析会得到字段全空的对象
  // （`id: ''`、`title: ''`），把它写回列表会让该条目变成空白行。故由调用方
  // 补一次 [getGroup] 取权威状态——与 `GroupManagementUseCase._reload` 同一约定。

  /// `PUT /chat/groups/:group_id/goal-gate` —— 「自动实现目标」开关与熔断上限。
  ///
  /// 两个字段共用一个 CAS 端点，**只提交显式传入的键**：
  /// - 只传 [maxAutoTurns] 时 `enabled` 保持不变（服务端 `toggleEnabled` 为 false，
  ///   不触发「开启需有目标」预检）。
  /// - 服务端要求两者**至少传一个**，都不传则 400。
  /// - [maxAutoTurns] 服务端会 clamp 到 `1..200`（越界夹取而非报错）。
  ///
  /// ## 开启时会校验非空目标
  ///
  /// `enabled: true` 而该 group 既没有结构化 goal 也没有旧 `group.goal` 列时，
  /// 服务端返回 **400 `{error: 'goal_required'}`**（开了也没法判定是否达成）。
  /// 调用方应提示「请先设置目标」而不是「保存失败」。
  Future<void> setGroupGoalGate(
    String groupId, {
    bool? enabled,
    int? maxAutoTurns,
  }) async {
    await _http.put(
      '/chat/groups/$groupId/goal-gate',
      body: {
        if (enabled != null) 'enabled': enabled,
        if (maxAutoTurns != null) 'max_auto_turns': maxAutoTurns,
      },
    );
  }

  // ⚠️ 群级 `PUT /chat/groups/:id/follow-up-suggest` 与
  // `PUT /chat/groups/:id/habit-suggest` 已随服务端重构移除（2026-11，
  // Go `452cc432` / `47e9950e`）：follow_up_suggest / habit_suggest 的准入
  // 迁到 `/me/preferences` 的个人运行时开关，group 级 metadata 键与建组播种
  // 一并下线。客户端的对应方法已删除——它们现在必然 404。个人开关见
  // `ChatApi.updatePreferences` 的 `followUpSuggest` / `habitSuggest`。

  /// `PUT /chat/groups/:group_id/tts` —— 语音回复及其子开关。
  ///
  /// 全部参数可空，**只提交显式传入的键**（服务端要求至少传一个，否则 400）：
  ///
  /// - [enabled]：总开关。`false` 时服务端**整块删除** `metadata.tts`；
  ///   **只传子开关时不动总开关**（否则「只改思考播报」会意外把语音回复整个关掉）。
  /// - [narrateThinking]：思考阶段播报。开启时服务端归一化写入
  ///   `narrate_thinking: true` + `narration_mode`；关闭时删两个键。
  /// - [narrationMode]：`filler`（默认）或 `summary`。仅传本参数时，服务端**只在
  ///   播报已开启时**才写入，避免留下 `narrate_thinking` 缺失但
  ///   `narration_mode` 存在的畸形配置。
  /// - [fileSummary]：文件产出播报。
  ///
  /// 服务端做浅合并，`provider_key` / `voice_id` 等本方法不管理的字段会被保留。
  Future<void> setGroupTts(
    String groupId, {
    bool? enabled,
    bool? narrateThinking,
    String? narrationMode,
    bool? fileSummary,
  }) async {
    await _http.put(
      '/chat/groups/$groupId/tts',
      body: {
        if (enabled != null) 'enabled': enabled,
        if (narrateThinking != null) 'narrate_thinking': narrateThinking,
        if (narrationMode != null) 'narration_mode': narrationMode,
        if (fileSummary != null) 'file_summary': fileSummary,
      },
    );
  }

  /// 设置 group 的目标文本（走**结构化 goal 表**，迁移 0022）。
  ///
  /// ## 为什么不用 `PUT /chat/groups/:group_id/goal`
  ///
  /// 那个端点（`chat_ext.go:112`）写的是 `chat_groups.goal` **旧列**——迁移 0022
  /// 之后该列已不再被写入（「goal 变更 = 新建 `chat_goals` 行」）。保留它只是为
  /// 兼容存量数据（`goalGateEffectiveGoal` 会回退读旧列）。本方法对齐 webapp，
  /// 走结构化表，使 goal 变更后**任务列表与进度**也跟着走同一份数据。
  ///
  /// ## 语义：goal 变更 = 重新创建 goal
  ///
  /// 旧 active goal 由服务端归档，其历史与任务全部保留。故：
  ///
  /// 1. 先读当前 goal（`GET .../goals/current`，无 goal 时服务端回 `goal: null`）；
  /// 2. **文本与当前 goal 相同时直接返回，不建新行**——否则双击保存（或调用方
  ///    没禁用按钮）就会留下一串内容相同的 goal 版本，而「重新创建」语义下这
  ///    不可逆（旧行只能归档）；
  /// 3. 文本非空 → `POST .../goals` 新建；
  /// 4. 文本为空且存在 current → `PATCH /chat/goals/:id` 置 `status=archived`。
  ///    **不建新行**，否则会留下一堆空目标。
  ///
  /// 返回 void，由调用方补一次 [getGroup] 取权威状态（同本节的其它写方法）。
  Future<void> setGroupGoal(String groupId, String goalText) async {
    final text = goalText.trim();
    final current = await _currentGoal(groupId);
    if (current != null && current.goalText.trim() == text) return;
    if (text.isNotEmpty) {
      await _http.post(
        '/chat/groups/$groupId/goals',
        body: {'goal_text': text, 'tasks_source': 'manual'},
      );
    } else if (current != null) {
      await _http.patch(
        '/chat/goals/${current.id}',
        body: {'status': 'archived'},
      );
    }
  }

  /// 读 `GET /chat/groups/:group_id/goals/current` 的当前 goal。
  ///
  /// 只取 [setGroupGoal] 需要的两个字段（id 与文本），不建完整 DTO：服务端还回
  /// `tasks` / `progress`，而本轮客户端不消费它们（Goal/Task 全量管理不在范围内）。
  /// 无 goal 时服务端回 `{goal: null}`，此处归一成 `null`。
  Future<({String id, String goalText})?> _currentGoal(String groupId) async {
    final res = await _http.get('/chat/groups/$groupId/goals/current');
    final goal = ChatHttp.asMap(res)['goal'];
    if (goal is! Map) return null;
    final m = Map<String, dynamic>.from(goal);
    final id = (m['id'] as String?) ?? '';
    if (id.isEmpty) return null;
    return (id: id, goalText: (m['goal_text'] as String?) ?? '');
  }

  // ==================== 时间线 ====================

  /// `GET /chat/groups/:group_id/timeline`
  ///
  /// 游标分页：首次不带 [beforeGlobalSeq]，后续传上一页的 `nextCursor`。
  ///
  /// 服务端同时兼容旧游标 `before_time` + `before_seq`，但客户端**只用新游标**
  /// （`before_global_seq`）——两套混用会导致分页错乱（见 `chat.go` 注释）。
  Future<CursorPage<ChatEvent>> groupTimeline(
    String groupId, {
    int limit = 200,
    String? beforeGlobalSeq,
  }) async {
    final res = await _http.get(
      '/chat/groups/$groupId/timeline',
      query: {
        'limit': limit,
        if (beforeGlobalSeq != null && beforeGlobalSeq.isNotEmpty)
          'before_global_seq': beforeGlobalSeq,
      },
    );
    return CursorPage<ChatEvent>.fromJson(
      ChatHttp.asMap(res),
      ChatEvent.fromJson,
    );
  }

  /// `GET /chat/groups/:group_id/usage-summary` —— group 级 token 消耗合计。
  ///
  /// ## 语义：**账单**，不是上下文水位
  ///
  /// 数据源是 `token_usage` 业务事件的 `SUM(json_extract(payload_json, ...))`
  /// （见 Go `internal/server/chat_usage.go`）：多轮工具调用时每轮 input 都是
  /// 「重发全上下文」的量，故按计费口径逐帧累加——这是「这个对话总共烧了
  /// 多少」，与 `context_update` 的「当前窗口占多少」是**两个不同的量**，
  /// 不可合并成同一个「已用 / 窗口」。
  ///
  /// ## 为什么不自己把事件加起来
  ///
  /// `token_usage` 不在渲染白名单里（观测数据不挤占对话事件），且客户端时间线
  /// 缓冲**有上限并按整轮裁剪**——从缓冲求和会越用越少。SSE 事件只在本端点
  /// 已给出基线之后做**本地增量**（见 `GroupUsageSummary.incrementedByEvent`）。
  ///
  /// ## 失败处理
  ///
  /// 调用方（`ChatStreamController`）不重试、不报错：用量是非关键展示，拉取
  /// 失败静默降级为「不显示」，避免为一块只读读数制造噪声（同 webapp
  /// `loadUsageSummary` 的 `catch {}`）。
  Future<GroupUsageSummary> groupUsageSummary(String groupId) async {
    final res = await _http.get('/chat/groups/$groupId/usage-summary');
    return GroupUsageSummary.fromJson(ChatHttp.asMap(res));
  }
}
