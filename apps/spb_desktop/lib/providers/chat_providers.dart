import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';

import 'api_providers.dart';
import 'auth_providers.dart';
import 'identity_providers.dart';
import 'network_providers.dart';
import 'session_state_providers.dart';
import 'storage_providers.dart';

/// 轮次详情加载用例（issue #19）。
///
/// ## 为什么是「用例」provider 而不是在页面里直接拼两次请求
///
/// 上游 `GET /chat/turns/:id` 不返回 events（`super_partyb#56`），故要
/// `getTurn` + `groupTimeline` 过滤两趟——这个组合是**领域规则**（含分页停止
/// 条件与排序），不是渲染细节。放在 `spb_domain` 的 `LoadTurnDetailUseCase`
/// 里可脱离 Flutter 单测；两端只负责把它接到 provider 上。
///
/// ## 为什么不用 `Provider.family`
///
/// 它无参（groupId / turnId 由调用处传入），family 的键会无谓地把用例按
/// group 复制多份——而用例本身无可变状态（`ChatApi` 已由 [dioProvider] 共享）。
final loadTurnDetailProvider = Provider<LoadTurnDetailUseCase>((ref) {
  return LoadTurnDetailUseCase(ref.watch(chatApiProvider));
});

// ==================== 对话管理（改名 / 归档 / 删除）====================

/// 对话管理用例。
final groupManagementUseCaseProvider = Provider<GroupManagementUseCase>((ref) {
  return GroupManagementUseCase(ref.watch(chatApiProvider));
});

/// 群设置（目标 + 三个 CAS 开关）的写用例。
///
/// 每个写操作都是「调专用 PUT 端点 → 回读 group」两步，两个 app 共用本 provider
/// 保证语义一致（详见 `GroupSettingsUseCase` 类文档）。
final groupSettingsUseCaseProvider = Provider<GroupSettingsUseCase>((ref) {
  return GroupSettingsUseCase(ref.watch(chatApiProvider));
});

/// 自动续跑排程（auto-schedules）的读用例。
///
/// 两个 app 共用本 provider 保证语义一致：先取 `activeSession.agentId` 再列出，
/// 并**本地按 group 过滤**（服务端 handler 忽略 `:group_id`，只按 agent 查），
/// 停用后**回读列表**。详见 `AutoSchedulesUseCase` 类文档。
final autoSchedulesUseCaseProvider = Provider<AutoSchedulesUseCase>((ref) {
  return AutoSchedulesUseCase(ref.watch(chatApiProvider));
});

/// 对话管理动作的执行入口（供 `GroupListPage.onGroupAction` 注入）。
///
/// ## 为什么在这里把异常翻译成 [GroupActionRejected]
///
/// `SpbError.message` 是**给开发者看的**（`HttpError` 的消息就是 `"HTTP 403"`），
/// 直接显示给用户等于没说。翻译需要判断错误类型并给出可操作的提示——这属于
/// 「本端如何呈现」的决策，放在 app 装配层，而不是 domain（domain 只负责
/// 「哪个错误算业务拒绝」）。
///
/// 页面仍会接住漏网的 `SpbError`（如翻译函数自己出问题），故这是纵深防御而非
/// 唯一防线。
final groupActionProvider = Provider<GroupActionHandler>((ref) {
  final useCase = ref.watch(groupManagementUseCaseProvider);
  return (group, action) async {
    try {
      return await useCase.execute(group, action);
    } on SpbError catch (e) {
      SpbLog.warn('对话管理动作失败', {
        'groupId': group.id,
        'action': action.runtimeType.toString(),
        'error': e.toString(),
      });
      return GroupActionRejected(_describeGroupActionError(e));
    }
  };
});

/// 把 [SpbError] 翻译成用户能看懂的一句话。
String _describeGroupActionError(SpbError error) {
  // 401 由 AuthInterceptor 归一化成 AuthError（见 spb_api）。
  if (error is AuthError && error.isUnauthorized) {
    return '登录已过期，请重新登录';
  }
  if (error is AuthError && error.isForbidden) {
    return '没有权限修改这个对话';
  }
  if (error is HttpError) {
    if (error.isForbidden) return '没有权限修改这个对话';
    if (error.isRateLimited) return '操作太频繁，请稍后再试';
    if (error.isServerError) return '服务端暂时不可用，请稍后重试';
    if (error.isConflict) return '该对话正在被修改，请刷新后重试';
  }
  if (error is NetworkError) return '网络连接失败，请检查网络后重试';
  if (error is ParseError) return '服务端返回了无法识别的数据';
  return error.message;
}

/// 离线写队列（issue #30）。
///
/// ## ⚠️ 不能是 autoDispose
///
/// 队列持有重试计时器，而 `chatStreamControllerProvider` 是
/// `autoDispose.family`（离开对话页即释放）。若队列随页面一起释放，用户
/// 「断网发一条 → 退出对话 → 网络恢复」后消息永远不会被重试。
///
/// ## 加载时机
///
/// 首次读取时 `load` 一次（从库里恢复上次会话未发完的条目）。若用户切换账号，
/// [OutboxQueue.userId] 与当前 userId 不一致，会重新 load 并丢弃旧队列的内存
/// 视图（存储层按 userId 过滤，互不干扰）。
final outboxQueueProvider = Provider<OutboxQueue>((ref) {
  final queue = OutboxQueue(
    store: ref.watch(outboxStoreProvider),
    // 投递实现：`request_id` = `entry.id`，故重试天然幂等（服务端按
    // `(user_id, request_id)` 去重，见 `chat/enqueue.go`）。
    //
    // ⚠️ 这里**不能**复用 `chatStreamControllerProvider` 的 `send`——那条路径
    // 会在失败时再次入队，形成环。队列只调 `ChatApi`，不做任何排队决策。
    send: (entry) => ref
        .read(chatApiProvider)
        .sendMessage(
          entry.userId,
          input: entry.input,
          groupId: entry.groupId,
          agentId: entry.agentId,
          routingMode: entry.routingMode,
          requestId: entry.id,
        ),
  );
  ref.onDispose(queue.dispose);
  // 启动时恢复上次未发完的条目。
  //
  // ## 为什么必须 `.future` 而不是 `.valueOrNull`
  //
  // `currentUserIdProvider` 是 `FutureProvider`，首次读取**必然 pending**
  // （没有 `valueOrNull` 那种「同步就能拿到」的情况）——用它会在冷启动时
  // 永远拿不到 id，队列永不恢复。故这里 await 真实 id。
  //
  // `ref.listen(..., fireImmediately: true)` 覆盖「进程启动时已登录」与
  // 「运行中登录/切换账号」两种情况：后者若换了 id，队列会重新 load（存储层
  // 按 userId 过滤，旧账号的条目留在库里不丢）。
  ref.listen(currentUserIdProvider.future, (_, next) {
    unawaited(
      next
          .then((id) async {
            if (id.isEmpty || queue.userId == id) return;
            await queue.load(id);
          })
          .catchError((Object _) {
            // 用户尚未登录（读 id 失败）：没什么可加载的，等下次登录再试。
          }),
    );
  }, fireImmediately: true);
  return queue;
});

/// 搜索消息内容（供 [SearchPage] 注入）。
///
/// ## 为什么在这里解析 userId
///
/// `ChatApi.search` 需要 userId，而页面不该知道「我是谁」是怎么来的（见
/// `SearchChat` 的说明）。在这里 `await currentUserIdProvider.future` 拿到
/// 真实 id 再发请求——**不做空串兜底**：`/users//chat/search` 会得到一个
/// 语义不明的 404，而报错信息完全指不出原因是「userId 没解析出来」
/// （与 issue #2 同源的陷阱）。
final searchChatProvider = Provider<SearchChat>((ref) {
  return (String query, {int? limit}) async {
    final userId = await ref.read(currentUserIdProvider.future);
    return ref.read(chatApiProvider).search(userId, query: query, limit: limit);
  };
});

/// 「立即发送」：把服务端缓冲区里 pending 的消息立即合并提交。
///
/// 返回 [FlushResult]：服务端在「有多条 pending 且未指定冲突策略」时返回
/// **HTTP 200** 加 `confirmation_required`（**什么都没提交**），必须让调用方
/// 拿到这个状态才能继续走「选策略 → 重试」。
///
/// ## 为什么不再把「待确认」抛成错误
///
/// 原实现 `throw ValidationError`，而注入点签名是 `Future<void>`——**用户永远
/// 走不到提交成功那条路**（功能性死锁）：服务端说「请选策略」，客户端把这句话
/// 当失败上报，没有任何入口能选策略，于是每次点「立即发送」都失败。
///
/// 现在策略选择由 `MessageComposer` / `PendingMessagesBar` 的
/// `runFlushFlow` 完成（弹窗选项按服务端返回的 `options` 动态渲染）。
///
/// 唯一的例外：`!committed` 且 `!needsConfirmation`（既无 turn_id 也无待确认）
/// 确实是异常响应，仍抛 [ValidationError]——否则调用方会以为提交成功了。
/// ## 为什么是 `family`（而不是在闭包里收 groupId）
///
/// `FlushPending` 是无参的（页面不知道 groupId，与 `onSend` 同一约定），
/// 故 groupId 在**装配层**（router）通过 family 参数绑定。
final flushMessagesProvider = Provider.family<FlushPending, String>((
  ref,
  groupId,
) {
  return () async {
    final userId = await ref.read(currentUserIdProvider.future);
    final result = await ref
        .read(chatApiProvider)
        .flushMessages(userId, groupId: groupId);
    if (!result.needsConfirmation && !result.committed) {
      throw const ValidationError('没有可立即发送的待处理消息');
    }
    return result;
  };
});

/// 按指定冲突策略提交（`flushMessagesDetailed` 的装配）。
///
/// `message_ids` 透传服务端在待确认响应里回的那批 id（`result.message_ids`
/// 未被 [FlushResult] 建模，但重试时可不带——服务端会重新枚举当前 pending，
/// 而这段时间内待处理集合并未变化）。
final flushWithStrategyProvider = Provider.family<FlushWithStrategy, String>((
  ref,
  groupId,
) {
  return (String strategy) async {
    final userId = await ref.read(currentUserIdProvider.future);
    return ref
        .read(chatApiProvider)
        .flushMessagesDetailed(
          userId,
          groupId: groupId,
          conflictStrategy: strategy,
        );
  };
});

// ==================== 跨 group 待确认收件箱 ====================
//
// `GET /chat/confirmations` 身份来自网关注入的 `X-User-ID`（不需客户端传
// userId）。用 FutureProvider 缓存首拉结果，并提供一个刷新入口。

/// 列表可见期间复用快照；离开后释放，下次进入重新拉取。
///
/// 返回 [ConfirmationsPage]（条目 + 服务端权威 `total`）而不只是条目：
/// 概览页 hero 靠 `total` 给出确定数字，否则只能拿「满页」推测「至少 N 项」。
final pendingConfirmationsProvider =
    FutureProvider.autoDispose<ConfirmationsPage>((ref) async {
      ref.watch(sessionRevisionProvider);
      if (ref.watch(
        authStateProvider.select((state) => state.isUnauthenticated),
      )) {
        return const ConfirmationsPage(items: []);
      }
      return ref
          .watch(chatApiProvider)
          .listConfirmationsPage(
            status: 'pending',
            limit: ChatApi.kConfirmationsRequestLimit,
          );
    });

/// 工作概览的权威计数（`GET /me/overview`）。
///
/// 返回 null 的情形：旧服务端没有该端点（404）、未登录。此时概览页退回
/// 「已加载窗口内合成」的旧路径——满页只能写「至少 N」，且没有「数据截至」。
/// 加载中/失败同样给 null（`AsyncValue` 的 value），不把失败当成 0。
final meOverviewProvider = FutureProvider.autoDispose<MeOverview?>((ref) async {
  ref.watch(sessionRevisionProvider);
  if (ref.watch(authStateProvider.select((state) => state.isUnauthenticated))) {
    return null;
  }
  return ref.watch(overviewApiProvider).meOverview();
});

// ==================== 对话流 ====================

/// 对话流控制器（按 userId 参数化）。
///
/// ## 为什么是 `family` 而不是内部取 userId（issue #2）
///
/// 原先在 provider 内部读 `currentUserIdProvider` 的 `.value` 并以空串兜底——
/// `currentUserIdProvider`
/// `.value` 为 null，于是空串兜底生效，构造出 `userId == ''` 的控制器，
/// SSE 连到 `/users//chat/stream`。
///
/// 用 `family` 把 userId 变成**必填的 String 参数**后，「userId 未就绪」在类型上
/// 无法表达——调用方必须先 `await` 到真实 id 才能拿到 provider（见 router.dart）。
///
/// ## 为什么必须 autoDispose + onDispose
///
/// 它持有一条**长连接 SSE**。若用常驻 Provider，用户离开对话页后连接仍开着：
/// 桌面端表现为后台持续收事件（无谓唤醒），移动端表现为持续耗电与流量。
/// 故页面退出即释放。
///
/// `onDispose` 里必须调 `dispose()`：它负责取消帧订阅并关闭三个
/// StreamController。漏掉会留下悬挂订阅（Riverpod 只会丢弃 Provider 实例，
/// 不会替你清理它内部持有的资源）。
///
/// ⚠️ 不传 `ref.watch(sseClientProvider)` 的 `autoDispose` 参数：SSE 客户端是
/// **跨对话共享**的单例，切 group 不重连，见 [sseClientProvider]。
final chatStreamControllerProvider = Provider.autoDispose
    .family<ChatStreamController, String>((ref, userId) {
      final controller = ChatStreamController(
        sse: ref.watch(sseClientProvider),
        api: ref.watch(chatApiProvider),
        userId: userId,
        timelineCache: ref.watch(timelineCacheStoreProvider),
        outbox: ref.watch(outboxQueueProvider),
      );
      ref.onDispose(controller.dispose);
      return controller;
    });

/// group 变更通知流（对话列表实时增量更新的数据源）。
///
/// ## 为什么需要它（而不是让页面自己订阅 controller）
///
/// 对话列表页当前**没有任何 SSE 连接**：连接是由对话页调
/// `ChatStreamController.start()` 建立的。只给页面加一个 `listen` 会「看起来
/// 做完了，但事件永远不来」——列表页必须自己确保连接在。
///
/// ## 为什么不直接复用对话页的聚焦模式
///
/// 列表页挂载时对话页往往并不存在（用户在首页）。本 provider 用
/// [ChatStreamController.ensureConnected]：已有连接（对话页建的聚焦模式）就
/// 不动它，否则以**全局模式**建连。全局模式不回填任何 group 的时间线，故不会
/// 白拉一页历史。
///
/// ## autoDispose
///
/// 与 [chatStreamControllerProvider] 同取向：它间接持有长连接，页面退出即释放。
/// （移动端尤其重要：常驻连接会持续耗电与流量。）
///
/// ## userId 未就绪时返回空流
///
/// 空流不是错误状态，而是一个**占位**：`ref.watch(currentUserIdProvider)` 在
/// `/api/auth/me` 返回后会重建本 provider，那时才返回真正的流。故不需要在这里
/// 写重试逻辑（也**不得**用空串兜底去建连——那会连到
/// `/users//chat/stream`，即 issue #2 那个静默故障）。
/// 返回 [ChatStreamController.groupUpdates]（逐条通知，**不是** AsyncValue）。
///
/// ## 为什么不是 StreamProvider
///
/// 两个原因：
///
/// 1. `StreamProvider` 的 `AsyncValue` 只保留**最后一条**事件，而
///    [GroupUpdate] 是逐条通知——created 后 deleted 与反过来结果不同，
///    只留最后一条会丢事件。（其 `.stream` 逐条转发访问器在 riverpod 3.x
///    已废弃移除。）
/// 2. 页面注入点的类型就是 `Stream<GroupUpdate>?`（便于单测直接塞一条假流），
///    这里返回裸流可以原样传递，不必再拆一层 AsyncValue。
///
/// ## 订阅时机是安全的（不会丢事件）
///
/// `ensureConnected()` 是异步的（要发 HTTP），而本 provider 与页面的
/// `listen` 注册发生在**同一帧内**、中间没有 await 点。故事件到达时
/// 订阅一定已经在了——broadcast 流「无监听者即丢弃」的特性不会咬到这里。
///
/// 若 userId 尚未就绪则返回空流：`/api/auth/me` 返回后 `ref.watch` 会让本
/// provider 与页面一起重建，那时才接上真正的流（页面的 `didUpdateWidget`
/// 会重订阅）。
final groupUpdatesProvider = Provider.autoDispose<Stream<GroupUpdate>>((ref) {
  final userId = ref.watch(currentUserIdProvider).value;
  if (userId == null || userId.isEmpty) {
    return const Stream<GroupUpdate>.empty();
  }

  final controller = ref.watch(chatStreamControllerProvider(userId));
  // 不 await：provider body 必须同步返回。ensureConnected 幂等——已有连接
  // （对话页建的聚焦模式）时是空操作，故不会抢走对话页的聚焦目标。
  unawaited(controller.ensureConnected());
  return controller.groupUpdates;
});

/// 待办失效通知流（`todo.changed`）：设置页「待确认同步项」区块据此即时重拉。
///
/// ## 为什么必须 `ensureConnected()`
///
/// 设置页**从不建连**（SSE 连接由对话页 `start()` 或列表页
/// [groupUpdatesProvider] 建立）。只加一个 `listen` 会「看起来接完了，但事件
/// 永远不来」——与 [groupUpdatesProvider] 同一个坑，故走同一套写法：
/// `ensureConnected()` 幂等（已有聚焦模式的连接就复用），否则以全局模式建连
/// （不回填任何 group 的时间线）。
///
/// ## userId 未就绪时返回空流
///
/// 空流是占位而不是错误：`/api/auth/me` 返回后 `ref.watch` 会让本 provider 与
/// 页面一起重建，那时才接上真流（区块的 `didUpdateWidget` 会重订阅）。
/// **不得**用空串兜底建连（会连到 `/users//chat/stream`，见 issue #2）。
///
/// ## 为什么是裸流而不是 StreamProvider
///
/// 与 [groupUpdatesProvider] 同因：它是**逐条通知**（一次扫描可能连发 N 条
/// `op=created`，只留最后一条会丢合并窗口的意义），而 `StreamProvider` 的
/// `AsyncValue` 只保留最后一条。页面注入点也就是 `Stream<TodoChange>?`。
///
/// ## autoDispose
///
/// 与 [chatStreamControllerProvider] 同取向：它间接持有长连接，设置页退出即释放
/// （移动端尤其重要：常驻连接会持续耗电与流量）。
final todoChangesProvider = Provider.autoDispose<Stream<TodoChange>>((ref) {
  final userId = ref.watch(currentUserIdProvider).value;
  if (userId == null || userId.isEmpty) {
    return const Stream<TodoChange>.empty();
  }

  final controller = ref.watch(chatStreamControllerProvider(userId));
  // 不 await：provider body 必须同步返回。ensureConnected 幂等。
  unawaited(controller.ensureConnected());
  return controller.todoChanges;
});
