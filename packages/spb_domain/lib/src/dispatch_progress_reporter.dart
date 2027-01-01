import 'dart:async';

import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'dispatch_stage.dart';

/// 首 token 之前的分发进度（`dispatch_stage`，Transient）的**唯一所有者**。
///
/// ## 为什么单独一个类
///
/// 这段逻辑原先长在 [ChatStreamController] 里（6 个字段 + 6 个方法 + `_onFrame`
/// 里 120 行的特例分支），而它跟时间线归约**没有关系**：分发帧发生在建 turn、
/// 定 group **之前**（payload 里连 group/turn 都没有），既不进缓冲也不进归约。
/// 拆出来后控制器只剩「转发一帧 + 收进度流」两行。
///
/// ## 为什么不走归约
///
/// 归约的输入是「本轮事件序列」，把分发帧塞进去只会得到一条无主条目。故用独立
/// 的累积器 [DispatchStageTracker] 按 `request_id` 配对 start/end。
///
/// ## 为什么必须按 rid 设门（[begin] 登记的在飞集合）
///
/// SSE 是 user 级订阅：同一连接上会有别的设备、小程序 BFF、quick capture、
/// habit/schedule 续跑的分发帧。服务端已用 `dispatch.Attributable` 滤掉
/// 「没有 request_id」的帧，但它**无法知道**哪个 rid 是本端发的。不过这道门
/// 的后果就不是「少一条进度」，而是「进度条显示的是另一台设备正在做什么」。
///
/// 用 rid 而不是 group/turn：分发帧产生时 group 还没定（见
/// `DispatchStageFrame` 的类文档），而 rid 是本端生成的 UUID，天然唯一。
///
/// ## 生命周期
///
/// [begin] / [end] 绑在 [ChatStreamController.send] 的入口与 finally；
/// [reset] 用于断线（Transient 帧不回放，手里那份进度已不可续）；
/// [abandon] 用于切 group（进度与在飞 rid 都属于上一个对话）；
/// [dispose] 关流。
class DispatchProgressReporter {
  /// 进度流（增量）。
  ///
  /// 推送单个快照或 null（null = 没有在飞的分发 / 分发已收尾）。**只对本端在飞
  /// 的请求推送**（见 [begin]）；`root` 收尾帧到达或 [ChatStreamController.send]
  /// 返回时立刻推 null，把等待交回 `executionStatus` 那条链。
  ///
  /// 它不是权威状态：帧是 Transient（不落库、不回放），断线/切后台会丢；
  /// 故 UI 只能把它当「现在大概在做什么」，不能当判据（判断 turn 是否结束
  /// 仍看时间线）。
  Stream<DispatchStageProgress?> get stream => _controller.stream;

  /// 首帧分发进度快照（同步初值，同 `activitiesSnapshot`）。
  DispatchStageProgress? get snapshot => _progress;

  final _controller = StreamController<DispatchStageProgress?>.broadcast();
  final _tracker = DispatchStageTracker();

  /// 本端**在飞**的请求 id（= `send()` 生成的 rid）。
  final Set<String> _inFlightRequestIds = {};

  /// 已经记过「首个可归因帧」的 rid（每 rid 一次，上限 32）。
  final Set<String> _frameLoggedRequestIds = {};

  /// 异常帧（rid 不属于本端 / 缺 rid）已记的条数与上限。
  ///
  /// ## 为什么要限流
  ///
  /// 同一用户的其他设备 / 小程序 / habit 续跑的分发帧都会到本端连接上，正常情况
  /// 下**本来就该有**这类帧。按帧记会把这些变成日志噪声；按 rid 记一次则既能
  /// 回答「帧来了但没归因」，又不会淹没。
  int _anomalyLogCount = 0;
  final Set<String> _anomalyLoggedRids = {};

  /// 最近一次推给 UI 的分发进度（null = 无）。
  ///
  /// 与 [_controller] 并存是既有取向：快照给首屏/重建用，流给增量用
  /// （同 `activitiesSnapshot` / `activities`）。
  DispatchStageProgress? _progress;

  /// 登记一个「本端已发出、服务端正在分发」的请求。
  ///
  /// 在 `send` 的入口调用、出口撤销：分发的整个生命周期都在那次 POST 的往返
  /// 之内（`dispatch.Begin` 在 handler 里，`enqueue` 完成后才写响应），故这个
  /// 窗口天然覆盖「已发送 → 拿到 turnId」这一段。
  void begin(String requestId) {
    _inFlightRequestIds.add(requestId);
    // 同一 rid 重发（显式传 requestId 的重放/测试路径）：丢掉旧状态，
    // 否则旧会话里未收尾的段会与新会话的帧混配成一条假进度。
    _tracker.forget(requestId);
  }

  /// 撤销登记（请求已返回 / 已失败 / 已转 deferred）。
  ///
  /// ## 为什么失败也要撤销
  ///
  /// 请求失败（网络错误、4xx）时服务端可能已经发了几帧；若不撤销，那几帧
  /// 留在累积器里，下一次同 rid 的帧（不可能有）或淘汰之前，进度条会一直显示
  /// 一条早已结束的分发。故一律清掉——**没有 turn 就没有后续等待**。
  void end(String requestId) {
    _inFlightRequestIds.remove(requestId);
    _tracker.forget(requestId);
    if (_progress?.requestId == requestId) {
      _setProgress(null);
    }
  }

  /// 处理一条 `dispatch_stage` 事件（返回 true = 已被本通道消费）。
  ///
  /// ## 为什么由本类消费而不是让它走通用路径
  ///
  /// 1. 它**没有 turn / group**：帧在 `dispatch.Begin` 时就发出，那时 turn 还没
  ///    建、group 还没定（payload 只有 `request_id` / `name` / `phase` /
  ///    `*_ms`）。走通用路径会被收进事件缓冲，而归约器对它没有 case，只会白白
  ///    多出一次 O(n) 全量重算。
  /// 2. 它是 Transient（`broker.Publish(Event{Transient: true})`）：无有效
  ///    eventId、不落库、不回放。放进缓冲会让「缓冲内容 == 可回放内容」这条
  ///    不变式失真，裁剪时也会先挤掉真正的历史。
  ///
  /// ## 为什么在 group 过滤**之前**处理
  ///
  /// 帧的 `group_id` 恒为空（服务端没有可填的值）。放在过滤之后虽然也能穿透
  /// （过滤条件是「非空且不等」），但那是**碰巧**成立——一旦服务端将来把
  /// group 填上，过滤就会把「别的对话的分发帧」放进来或挡掉。这里用 rid 归因，
  /// 与 group 无关，故显式在过滤前处理并把这条依赖写下来。
  bool handleFrame(ChatEvent event) {
    final rid = event.dispatchRequestId;
    if (rid == null || rid.isEmpty) {
      // 帧的形状不对（契约破坏）：服务端 `wire.go` 的 StagePayload/RootPayload
      // 恒带 `request_id`，缺它说明是别人拼的帧。限流记，否则「进度条不出」
      // 与「帧没发」在日志里长得一样。
      _logAnomaly('dispatch 帧缺少 request_id（已丢弃）', event);
      return true;
    }
    if (!_inFlightRequestIds.contains(rid)) {
      // 帧到了，但不是本端发的那条：别的设备 / 小程序 BFF / habit 续跑的
      // 分发帧都会共用同一条 user 级订阅。这种情况本应安静丢弃，但它也是
      // 「我发了消息却没有进度条」的头号嫌疑（rid 生成时机 / 幂等键不一致
      // 会让本端帧也落进这一格），故按 rid 限流记一次。
      _logAnomaly('dispatch 帧的 request_id 不属于本端（已丢弃）', event);
      return true;
    }
    final applied = _tracker.applyEvent(event);
    if (applied) {
      // 首个可归因帧记 info（每 rid 一次，量级 = 每次发送 1 条）：
      // 客户端日志默认只从 info 起，debug 在 release 里根本不落，
      // 「帧到没到」必须能在默认级别看见。
      if (_frameLoggedRequestIds.length < 32 &&
          _frameLoggedRequestIds.add(rid)) {
        SpbLog.info('分发进度：收到首个可归因帧', {
          'request_id': rid,
          'name': event.dispatchStageName,
          'phase': event.dispatchStagePhase,
        });
      } else {
        SpbLog.debug('分发帧已归约', {
          'request_id': rid,
          'name': event.dispatchStageName,
          'phase': event.dispatchStagePhase,
        });
      }
      _publish(rid);
    } else {
      // tracker 拒绝（phase 不在闭集 / 段名未知等）：只在 debug 里留痕。
      SpbLog.debug('分发帧未被 tracker 接受', {
        'request_id': rid,
        'name': event.dispatchStageName,
        'phase': event.dispatchStagePhase,
      });
    }
    return true;
  }

  /// 丢弃全部分发进度（断线）。
  ///
  /// 只清累积器与推送值，**不动**在飞集合：那个集合的生命周期绑定 `send` 的
  /// finally，提前清掉会让在飞请求的后续帧被误判成「别人的」。
  void reset() {
    _tracker.clear();
    if (_progress != null) _setProgress(null);
  }

  /// 切对话：进度与在飞 rid 都属于上一个上下文，一并作废。
  void abandon() {
    _inFlightRequestIds.clear();
    reset();
  }

  Future<void> dispose() => _controller.close();

  /// 用累积器当前快照刷新推送值。
  ///
  /// root 收尾（`phase=end & name=dispatch`）意味着分发结束、turn 已建：
  /// 立刻收起进度条并把等待交回 `executionStatus`（队列/执行），而不是等
  /// `send` 返回——root 收尾帧可能比 HTTP 响应更早到。
  void _publish(String requestId) {
    final progress = _tracker.progressFor(requestId);
    if (progress == null || progress.rootFinished) {
      _tracker.forget(requestId);
      _setProgress(null);
      return;
    }
    _setProgress(progress);
  }

  void _setProgress(DispatchStageProgress? progress) {
    _progress = progress;
    if (!_controller.isClosed) _controller.add(progress);
  }

  /// 记录一条 dispatch 帧的异常（按 rid 去重，总量上限 8）。
  ///
  /// ## 为什么这类日志不能省
  ///
  /// `dispatch_stage` 是 Transient：不落库、服务端不打日志（§6.106）。所以
  /// 「进度条没出现」在服务端**查不到任何痕迹**——只能靠客户端这一格回答
  /// 「帧到没到、到了为什么被丢」。缺了它，排查只能在两头猜。
  void _logAnomaly(String message, ChatEvent event) {
    if (_anomalyLogCount >= 8) return;
    final rid = event.dispatchRequestId ?? '';
    // 空 rid 的异常用固定键去重（否则每次都会记一条）。
    final key = rid.isEmpty ? '<empty>' : rid;
    if (!_anomalyLoggedRids.add(key)) return;
    _anomalyLogCount++;
    SpbLog.warn(message, {
      'request_id': rid,
      'name': event.dispatchStageName,
      'phase': event.dispatchStagePhase,
      'in_flight': _inFlightRequestIds.length,
    });
  }
}
