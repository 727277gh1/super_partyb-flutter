import 'package:dio/dio.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'auth_interceptor.dart';

/// 用户孪生（twin）领域 API 客户端。
///
/// 端点全部来自 Go API 真实路由 `internal/server/twin_http.go` 的
/// `registerTwinRoutes`（挂载见 `router.go` 的 `/me` 组，带 `denyAPIKeys`）。
/// 契约见 `docs/api-contract.md` §5.2.4。
///
/// | 方法 | 路径 | 本类 |
/// |---|---|---|
/// | GET | `/me/twin/settings` | [getSettings] |
/// | PUT | `/me/twin/settings` | [setEnabled] |
/// | GET | `/me/twin/explorations?status=&limit=` | [listExplorations] |
/// | GET | `/me/twin/explorations/:id` | [getExploration] |
/// | POST | `/me/twin/explorations/:id/decision` | [decideExploration] |
/// | POST | `/me/twin/explorations/:id/watch` | [createWatch] |
/// | GET | `/me/twin/watch` | [listWatches] |
/// | DELETE | `/me/twin/watch/:id` | [archiveWatch] |
/// | GET | `/me/twin/profile/items?kind=&status=&limit=` | [listProfileItems] |
/// | DELETE | `/me/twin/profile/items/:id` | [archiveProfileItem] |
/// | GET | `/me/twin/profile/episodes?status=&limit=` | [listEpisodes] |
/// | DELETE | `/me/twin/profile/episodes/:id` | [archiveEpisode] |
/// | GET | `/me/twin/delegations?status=&limit=` | [listDelegations] |
/// | POST | `/me/twin/delegations` | [createDelegation] |
/// | DELETE | `/me/twin/delegations/:id` | [revokeDelegation] |
/// | GET | `/me/twin/audit?limit=` | [listAudit] |
/// | GET | `/me/autonomy/preferences?limit=` | [listAutonomyPreferences]（只读） |
///
/// ## 前缀是 `/me/twin/*`，不是 `/api/me/twin/*`
///
/// 与 `/me/preferences`（见 `chat_api.dart` 的同一段警告）同组：`/me` 是
/// `router.go` 里独立挂的用户级组。写成 `/api/me/twin/...` 会 404，而页面会把它
/// 降级成空列表，看起来像「还没探索过」。
///
/// ## 首版无 SSE
///
/// 服务端明确「不加 SSE，收件箱走 REST 轮询」，客户端进一步收窄为**拉取 + 手动
/// 刷新**：不做定时轮询（白烧配额），不接推送事件。
///
/// ## 不吞错误、不猜可用性
///
/// `available` / `send_enabled` 只在服务端（部署开关 + 自适应日限），本类原样
/// 下发。4xx 不抛 `DioException`（`createDio` 的 `validateStatus` 放行 4xx），
/// 故 [_unwrap] 显式查状态码，并把 body 里的 `error` 提到 [HttpError.message]
/// ——`message` 本身恒为 `HTTP 4xx`（见 `ChatHttp`）。
class TwinApi {
  TwinApi(this._dio);

  final Dio _dio;

  // ==================== 设置 ====================

  /// `GET /me/twin/settings` —— 探索开关与预算（含部署可用性 `available`）。
  Future<TwinSettings> getSettings() async {
    final res = await _get('/me/twin/settings');
    return TwinSettings.fromJson(_asMap(res));
  }

  /// `PUT /me/twin/settings` —— 拨动用户级探索开关，返回**回读后的生效值**。
  ///
  /// 服务端 `enabled=true` 而部署未开（`available=false`）时返回 503
  /// `孪生探索未启用`——调用方要保留原状态并显示错误，不做本地乐观写。
  Future<TwinSettings> setEnabled(bool enabled) async {
    final res = await _put('/me/twin/settings', body: {'enabled': enabled});
    return TwinSettings.fromJson(_asMap(res));
  }

  /// `PUT /me/twin/profile/settings` —— 拨动画像授权开关，返回回读后的生效值。
  ///
  /// 部署未开画像（`profile_available=false`）时服务端返回 503，调用方要保留
  /// 原状态并显示错误。
  Future<TwinSettings> setProfileEnabled(bool enabled) async {
    final res = await _put(
      '/me/twin/profile/settings',
      body: {'enabled': enabled},
    );
    return TwinSettings.fromJson(_asMap(res));
  }

  /// `PUT /me/twin/group-matching/settings` —— 拨动「匹配并推进我的普通群」开关。
  ///
  /// `available=false` 时服务端返回 503「孪生探索未启用」；缺 `enabled` 返 400。
  Future<TwinSettings> setMatchUserGroupsEnabled(bool enabled) async {
    final res = await _put(
      '/me/twin/group-matching/settings',
      body: {'enabled': enabled},
    );
    return TwinSettings.fromJson(_asMap(res));
  }

  // ==================== 探索收件箱 ====================

  /// `GET /me/twin/explorations?status=&limit=`
  ///
  /// `limit` 非正整数会被服务端判 400，故只传 > 0 的值。返回 `{items, available}`：
  /// `available` 是部署开关，客户端不得自行推断。
  Future<TwinExplorationPage> listExplorations({
    String status = '',
    int limit = 50,
  }) async {
    final res = await _get(
      '/me/twin/explorations',
      query: {
        if (status.isNotEmpty) 'status': status,
        if (limit > 0) 'limit': limit,
      },
    );
    final map = _asMap(res);
    return TwinExplorationPage(
      items: unwrapItems(map, TwinExploration.fromJson),
      available: map['available'] == true,
    );
  }

  /// `GET /me/twin/explorations/:id` —— 详情（含 `evidence[]` 与 `variants[]`）。
  Future<TwinExploration> getExploration(String id) async {
    final res = await _get('/me/twin/explorations/${Uri.encodeComponent(id)}');
    return TwinExploration.fromJson(_asMap(res));
  }

  /// `POST /me/twin/explorations/:id/decision`
  ///
  /// [decision] 取 [TwinDecision.continueTrial] / [TwinDecision.dismiss]。
  /// [targetGroupId] **只在 `continue` 且探索处于 `trial_ready` 时有意义**：服务端
  /// 会向该群入队一条 system 来源的交接消息（正文由服务端生成）。其余情况传空串，
  /// 不要硬塞一个群 id。
  Future<TwinDecisionResult> decideExploration(
    String id, {
    required String decision,
    String targetGroupId = '',
  }) async {
    final res = await _post(
      '/me/twin/explorations/${Uri.encodeComponent(id)}/decision',
      body: {
        'decision': decision,
        if (targetGroupId.isNotEmpty) 'target_group_id': targetGroupId,
      },
    );
    return TwinDecisionResult.fromJson(_asMap(res));
  }

  // ==================== 持续关注（watch） ====================

  /// `POST /me/twin/explorations/:id/watch`
  ///
  /// [targetGroupId] 必填（服务端校验归属 + active）。[cadenceSeconds] 服务端会夹到
  /// 60–86400（缺省 3600）；[expiresAt] 可省（缺省 30 天），传则须晚于当前时间。
  ///
  /// 同 topic 已有活跃 watch 时服务端回**既有项**并带 `existing=true`。
  Future<TwinWatch> createWatch(
    String explorationId, {
    required String targetGroupId,
    int? cadenceSeconds,
    DateTime? expiresAt,
  }) async {
    final res = await _post(
      '/me/twin/explorations/${Uri.encodeComponent(explorationId)}/watch',
      body: {
        'target_group_id': targetGroupId,
        if (cadenceSeconds != null) 'cadence_seconds': cadenceSeconds,
        if (expiresAt != null)
          'expires_at': expiresAt.toUtc().toIso8601String(),
      },
    );
    return TwinWatch.fromJson(_asMap(res));
  }

  /// `GET /me/twin/watch`
  Future<List<TwinWatch>> listWatches() async {
    final res = await _get('/me/twin/watch');
    return unwrapItems(_asMap(res), TwinWatch.fromJson);
  }

  /// `DELETE /me/twin/watch/:id` —— 归档（软删）。
  Future<void> archiveWatch(String id) async {
    await _delete('/me/twin/watch/${Uri.encodeComponent(id)}');
  }

  // ==================== 画像与经历 ====================

  /// `GET /me/twin/profile/items?kind=&status=&limit=`
  ///
  /// `status` 缺省 `active`（服务端缺省也是 active）；上限 200，超过被服务端夹取。
  Future<List<TwinProfileItem>> listProfileItems({
    String kind = '',
    String status = 'active',
    int limit = 100,
  }) async {
    final res = await _get(
      '/me/twin/profile/items',
      query: {
        if (kind.isNotEmpty) 'kind': kind,
        if (status.isNotEmpty) 'status': status,
        if (limit > 0) 'limit': limit,
      },
    );
    return unwrapItems(_asMap(res), TwinProfileItem.fromJson);
  }

  /// `DELETE /me/twin/profile/items/:id` —— 归档（幂等）。
  Future<void> archiveProfileItem(String id) async {
    await _delete('/me/twin/profile/items/${Uri.encodeComponent(id)}');
  }

  /// `GET /me/twin/profile/episodes?status=&limit=`
  Future<List<TwinEpisode>> listEpisodes({
    String status = 'active',
    int limit = 50,
  }) async {
    final res = await _get(
      '/me/twin/profile/episodes',
      query: {
        if (status.isNotEmpty) 'status': status,
        if (limit > 0) 'limit': limit,
      },
    );
    return unwrapItems(_asMap(res), TwinEpisode.fromJson);
  }

  /// `DELETE /me/twin/profile/episodes/:id` —— 归档（幂等）。
  Future<void> archiveEpisode(String id) async {
    await _delete('/me/twin/profile/episodes/${Uri.encodeComponent(id)}');
  }

  // ==================== 对外委托与审计 ====================

  /// `GET /me/twin/delegations?status=&limit=`
  ///
  /// 返回整页对象（含 `available` / `send_enabled` / `disclosure`），不是一个数组。
  Future<TwinDelegationPage> listDelegations({
    String status = 'active',
    int limit = 50,
  }) async {
    final res = await _get(
      '/me/twin/delegations',
      query: {
        if (status.isNotEmpty) 'status': status,
        if (limit > 0) 'limit': limit,
      },
    );
    return TwinDelegationPage.fromJson(_asMap(res));
  }

  /// `POST /me/twin/delegations`
  ///
  /// 服务端校验：`domain`/`action`/`channel` 是小写短标识（≤64、禁空白、拒绝
  /// `*`/`all`/`any`/`everything` 等通配）、`basis_ref` 1–200 字符、`expires_at`
  /// **必填且必须晚于当前时间**、`conditions` 最多 20 键。客户端先在 `spb_domain`
  /// 同口径校验，再发请求。
  Future<TwinDelegation> createDelegation({
    required String domain,
    required String action,
    required String channel,
    required DateTime expiresAt,
    required String basisRef,
    Map<String, dynamic>? conditions,
    String scopeGroupId = '',
  }) async {
    final res = await _post(
      '/me/twin/delegations',
      body: {
        'domain': domain,
        'action': action,
        'channel': channel,
        'expires_at': expiresAt.toUtc().toIso8601String(),
        'basis_ref': basisRef,
        if (conditions != null && conditions.isNotEmpty)
          'conditions': conditions,
        if (scopeGroupId.isNotEmpty) 'scope_group_id': scopeGroupId,
      },
    );
    return TwinDelegation.fromJson(_asMap(res));
  }

  /// `DELETE /me/twin/delegations/:id` —— 撤销（幂等，已撤销重放 200）。
  Future<TwinDelegation> revokeDelegation(String id) async {
    final res = await _delete(
      '/me/twin/delegations/${Uri.encodeComponent(id)}',
    );
    return TwinDelegation.fromJson(_asMap(res));
  }

  /// `GET /me/twin/audit?limit=`
  Future<List<TwinAuditEntry>> listAudit({int limit = 20}) async {
    final res = await _get(
      '/me/twin/audit',
      query: {if (limit > 0) 'limit': limit},
    );
    return unwrapItems(_asMap(res), TwinAuditEntry.fromJson);
  }

  // ==================== 软偏好（只读） ====================

  /// `GET /me/autonomy/preferences?limit=`
  ///
  /// 服务端把软偏好当**投影视图**（来源是对话反馈与使用信号），webapp 也只读
  /// 展示、不提供编辑入口；客户端同样只读。
  Future<AutonomyPreferencePage> listAutonomyPreferences({
    int limit = 50,
  }) async {
    final res = await _get(
      '/me/autonomy/preferences',
      query: {if (limit > 0) 'limit': limit},
    );
    return AutonomyPreferencePage.fromJson(_asMap(res));
  }

  // ==================== 传输层 ====================

  Future<Object?> _get(String path, {Map<String, dynamic>? query}) async {
    try {
      final res = await _dio.get<dynamic>(path, queryParameters: query);
      return _unwrap(res);
    } on DioException catch (e) {
      throw _toSpbError(e);
    }
  }

  Future<Object?> _post(String path, {Map<String, dynamic>? body}) async {
    try {
      final res = await _dio.post<dynamic>(path, data: body);
      return _unwrap(res);
    } on DioException catch (e) {
      throw _toSpbError(e);
    }
  }

  Future<Object?> _put(String path, {Map<String, dynamic>? body}) async {
    try {
      final res = await _dio.put<dynamic>(path, data: body);
      return _unwrap(res);
    } on DioException catch (e) {
      throw _toSpbError(e);
    }
  }

  Future<Object?> _delete(String path) async {
    try {
      final res = await _dio.delete<dynamic>(path);
      return _unwrap(res);
    } on DioException catch (e) {
      throw _toSpbError(e);
    }
  }

  /// 取响应体并**显式检查状态码**（`validateStatus` 放行 4xx，见 `http_client.dart`）。
  ///
  /// 不补判的话，`Future<void>` 的归档/删除会把「删别人的记录得到的 404」当成功：
  /// 页面把条目移走，服务端从未归档。
  Object? _unwrap(Response<dynamic> res) {
    final code = res.statusCode ?? 0;
    if (code >= 400) {
      final body = res.data;
      throw HttpError(
        code,
        _errorMessage(body) ?? 'HTTP $code',
        body: body is String ? body : null,
      );
    }
    return res.data;
  }

  String? _errorMessage(Object? data) {
    if (data is Map) {
      final err = data['error'];
      if (err is String && err.isNotEmpty) return err;
    }
    if (data == null) return null;
    final s = data is String ? data : data.toString();
    return s.length > 500 ? '${s.substring(0, 500)}…' : s;
  }

  SpbError _toSpbError(DioException e) {
    final inner = e.error;
    final mapped = inner is SpbError ? inner : mapDioError(e);
    // 5xx 走 `mapDioError` 时只能得到通用的 `HTTP 5xx`（它拿不到结构化 body）。
    // 孪生端点的业务拒绝恰好都在 5xx：503「孪生探索未启用」/「孪生委托未启用」——
    // 这两句是用户唯一能看懂的病因，故从 `body` 预览里把 `error` 提回来。
    // 4xx 不走这条（`_unwrap` 已从响应 Map 里取过）。
    if (mapped is HttpError && mapped.message == 'HTTP ${mapped.statusCode}') {
      final detail = _bodyError(mapped.body);
      if (detail != null) {
        return HttpError(
          mapped.statusCode,
          detail,
          body: mapped.body,
          cause: mapped.cause,
          stackTrace: mapped.stackTrace,
        );
      }
    }
    return mapped;
  }

  /// 从 `HttpError.body` 的字符串预览里取顶层 `error`。
  ///
  /// `body` 是 Dio 解析后 `Map.toString()` 或原始 JSON 串（见 `HttpError.errorCode`
  /// 的说明），两种形态都按宽松正则取。
  String? _bodyError(String? body) {
    if (body == null || body.isEmpty) return null;
    final json = RegExp(r'"error"\s*:\s*"((?:[^"\\]|\\.)*)"').firstMatch(body);
    final raw =
        json?.group(1) ??
        RegExp(r'(?:^|[{,\s])error:\s*(.+?)(?:,\s*[a-zA-Z_]+:|}\s*$)')
            .firstMatch(body)
            ?.group(1)
            ?.trim();
    if (raw == null || raw.isEmpty) return null;
    return raw;
  }

  static Map<String, dynamic> _asMap(Object? v) {
    if (v is Map<String, dynamic>) return v;
    if (v is Map) return Map<String, dynamic>.from(v);
    return const {};
  }
}
