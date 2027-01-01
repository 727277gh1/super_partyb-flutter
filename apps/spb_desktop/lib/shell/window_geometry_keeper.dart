import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:spb_core/spb_core.dart';
import 'package:window_manager/window_manager.dart';

import 'window_geometry.dart';

/// 主窗口几何的**恢复与落盘**（`PlatformDesktopCapabilities` 的协作类）。
///
/// 从 `bootstrap.dart` 抽出的原因：几何读写是一块**与其余桌面能力无关**的
/// 独立状态机（存储句柄 + 防抖计时器 + 工作区查询），只有「悬浮形态不记几何」
/// 这一条判据需要外部告知，故以回调注入。
class MainWindowGeometryKeeper {
  MainWindowGeometryKeeper({required this.isOverlayModeActive});

  /// 悬浮输入窗是主窗口临时变身，其几何不属于用户摆好的主窗口。
  final bool Function() isOverlayModeActive;

  // ---------------------------------------------------------------------------
  // 主窗口几何恢复
  // ---------------------------------------------------------------------------

  /// 窗口几何存储（首次用到时按应用数据目录打开；打开失败则为 null）。
  MainWindowGeometryStore? _store;

  /// 延迟写入窗口几何的计时器（拖动/缩放会连发大量事件）。
  Timer? _saveTimer;

  Future<MainWindowGeometry?> load() async {
    try {
      final store = _store ??= await MainWindowGeometryStore.open();
      return await store.load();
    } on Object catch (e) {
      // 拿不到应用数据目录（权限/环境异常）：按「没有保存过」处理。
      SpbLog.debug('打开窗口几何存储失败（忽略）', {'error': '$e'});
      return null;
    }
  }

  /// 各显示器的工作区（已排除任务栏）。
  ///
  /// 取不到（无 DISPLAY / 平台未实现）时返回空表：`restoreMainWindowGeometry`
  /// 会丢弃保存的位置、只恢复尺寸（尺寸也只夹下界）。
  Future<List<Rect>> workAreas() async {
    try {
      final displays = await screenRetriever.getAllDisplays();
      return [
        for (final display in displays)
          Rect.fromLTWH(
            (display.visiblePosition ?? Offset.zero).dx,
            (display.visiblePosition ?? Offset.zero).dy,
            (display.visibleSize ?? display.size).width,
            (display.visibleSize ?? display.size).height,
          ),
      ];
    } on Object catch (e) {
      SpbLog.debug('获取显示器工作区失败（位置不恢复）', {'error': '$e'});
      return const [];
    }
  }

  /// 窗口尺寸/位置变化后延迟落盘。
  ///
  /// ## 为什么延迟
  ///
  /// 拖动窗口与拉伸边框会**连续**派发 resize/move 事件（每帧一条）。每次都
  /// 读 bounds + 写文件，既拖慢拖动也把磁盘当日志写。延迟 400ms 后只写最后
  /// 一次——用户停手就落盘，中途过程不写。
  ///
  /// ## 为什么悬浮模式不记
  ///
  /// 悬浮输入窗是**主窗口临时变身**（尺寸/位置都被改写），那套几何属于
  /// 「悬浮形态」而不是用户摆好的主窗口。记进去会让下次启动的主窗口变成
  /// 420×640 的小窗。
  void scheduleSave() {
    if (isOverlayModeActive()) return;
    _saveTimer?.cancel();
    // 时长守卫豁免：防抖等待（功能性），不是动效时长。
    _saveTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(save());
    });
  }

  Future<void> save() async {
    if (isOverlayModeActive()) return;
    try {
      final bounds = await windowManager.getBounds();
      final store = _store ??= await MainWindowGeometryStore.open();
      await store.save(
        MainWindowGeometry(
          x: bounds.left,
          y: bounds.top,
          width: bounds.width,
          height: bounds.height,
        ),
      );
    } on Object catch (e) {
      SpbLog.debug('保存窗口几何失败（忽略）', {'error': '$e'});
    }
  }
}
