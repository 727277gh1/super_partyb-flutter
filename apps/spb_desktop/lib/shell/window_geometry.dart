import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:spb_core/spb_core.dart';

/// 主窗口几何（逻辑像素，屏幕坐标系）。
@immutable
class MainWindowGeometry {
  const MainWindowGeometry({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final double x;
  final double y;
  final double width;
  final double height;

  Map<String, Object?> toJson() => {
    'x': x,
    'y': y,
    'width': width,
    'height': height,
  };

  /// 从 JSON 解析；任何字段缺失 / 非数字 / 非有限值 / 非正尺寸都返回 null。
  ///
  /// 宽容而不是抛异常：这是旁路偏好，一个坏文件不该让应用起不来（与
  /// `PreferencesStore.getBool` 同一条取向）。
  static MainWindowGeometry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    double? read(String key) {
      final value = raw[key];
      if (value is! num) return null;
      final asDouble = value.toDouble();
      return asDouble.isFinite ? asDouble : null;
    }

    final x = read('x');
    final y = read('y');
    final width = read('width');
    final height = read('height');
    if (x == null || y == null || width == null || height == null) return null;
    if (width <= 0 || height <= 0) return null;
    return MainWindowGeometry(x: x, y: y, width: width, height: height);
  }
}

/// 校验后的窗口几何：尺寸总是有值，位置可能被丢弃。
@immutable
class RestoredMainWindowGeometry {
  const RestoredMainWindowGeometry({
    required this.width,
    required this.height,
    this.position,
  });

  final double width;
  final double height;

  /// null = 不恢复位置（调用方应居中）。
  final Offset? position;
}

/// 标题栏高度：判断「窗口是否还抓得住」时只看这一条。
///
/// 只要标题栏有一部分在工作区内，用户就能把它拖回来；反之窗口主体在屏外
/// 但标题栏完全不可见时，用户**没有任何办法**移动它（这是「窗口不见了」的
/// 典型成因：上一次接在副屏，这次副屏没插）。
const double kWindowTitleBarHeight = 40;

/// 标题栏至少要露出这么多宽度才算「抓得住」。
const double kMinVisibleTitleBarWidth = 120;

/// 校验并算出要恢复的窗口几何。
///
/// ## 为什么位置必须按显示器校验
///
/// 保存的位置是**屏幕坐标**，而显示器配置会变：拔掉副屏、改分辨率、改缩放、
/// 换投影。直接 `setPosition(saved)` 的结果就是窗口开在屏幕外——用户看到
/// 「应用启动了但窗口不见了」，且没有任何入口能把它找回来（托盘只能显示窗口，
/// 位置还是屏外）。
///
/// 规则：
/// 1. 尺寸先夹进 `[minWidth/minHeight, 最大工作区]`——小屏上不能按大屏尺寸开；
/// 2. 位置只有在**标题栏与某个工作区有足够重叠**时才恢复，并夹回该工作区；
/// 3. 否则丢弃位置（返回 null），由调用方居中。
///
/// [workAreas] 为空（拿不到显示器信息，如无 DISPLAY 的容器）时：尺寸只夹下界，
/// 位置丢弃——宁可居中也不要赌一个可能屏外的坐标。
RestoredMainWindowGeometry restoreMainWindowGeometry({
  required MainWindowGeometry? saved,
  required List<Rect> workAreas,
  required double minWidth,
  required double minHeight,
  required double fallbackWidth,
  required double fallbackHeight,
}) {
  if (saved == null) {
    return RestoredMainWindowGeometry(
      width: fallbackWidth,
      height: fallbackHeight,
    );
  }

  // 上界取「最大工作区」：多屏时允许窗口和上次一样大，单屏时不超过可用区。
  double? maxAreaWidth;
  double? maxAreaHeight;
  for (final area in workAreas) {
    if (area.width <= 0 || area.height <= 0) continue;
    maxAreaWidth = math.max(maxAreaWidth ?? 0, area.width);
    maxAreaHeight = math.max(maxAreaHeight ?? 0, area.height);
  }
  final width = _clampSize(
    saved.width,
    minWidth,
    maxAreaWidth ?? double.infinity,
  );
  final height = _clampSize(
    saved.height,
    minHeight,
    maxAreaHeight ?? double.infinity,
  );

  final position = _validatedPosition(
    x: saved.x,
    y: saved.y,
    width: width,
    workAreas: workAreas,
  );
  return RestoredMainWindowGeometry(
    width: width,
    height: height,
    position: position,
  );
}

double _clampSize(double value, double min, double max) {
  // min 优先：若工作区比最小尺寸还小（极小屏），取 min——窗口大于屏幕总比
  // 布局被压到溢出好（前者可以拖动，后者内容直接坏掉）。
  if (max < min) return min;
  return value.clamp(min, max);
}

Offset? _validatedPosition({
  required double x,
  required double y,
  required double width,
  required List<Rect> workAreas,
}) {
  final titleBar = Rect.fromLTWH(x, y, width, kWindowTitleBarHeight);
  for (final area in workAreas) {
    if (area.width <= 0 || area.height <= 0) continue;
    final overlap = titleBar.intersect(area);
    final visibleWidth = overlap.width.isFinite ? overlap.width : 0.0;
    final visibleHeight = overlap.height.isFinite ? overlap.height : 0.0;
    if (visibleWidth < kMinVisibleTitleBarWidth) continue;
    if (visibleHeight < kWindowTitleBarHeight / 2) continue;
    // 夹回该工作区：标题栏完整落在工作区内（可拖拽），窗口其余部分允许溢出
    // （用户上次可能就是让窗口下缘超出屏幕的，那不影响操作）。
    final maxX = math.max(area.left, area.right - width);
    final maxY = math.max(area.top, area.bottom - kWindowTitleBarHeight);
    return Offset(x.clamp(area.left, maxX), y.clamp(area.top, maxY));
  }
  return null;
}

/// 主窗口几何的落盘存储。
///
/// ## 为什么是独立小文件而不是 `PreferencesStore`
///
/// 几何要在 `bootstrapDesktop`（`runApp` 之前、数据库还没打开）里读出来，
/// 而 `PreferencesStore` 依赖 drift 数据库。为一个四元组提前开库不划算，也
/// 会把「窗口能不能恢复」绑到数据库可用性上。
///
/// 读写失败一律降级（返回 null / 静默丢弃）：这是旁路偏好，不是数据。
class MainWindowGeometryStore {
  MainWindowGeometryStore(this._file);

  final File _file;

  /// 应用数据目录下的 `window_geometry.json`。
  static Future<MainWindowGeometryStore> open() async {
    final dir = await getApplicationSupportDirectory();
    return MainWindowGeometryStore(
      File(p.join(dir.path, 'window_geometry.json')),
    );
  }

  Future<MainWindowGeometry?> load() async {
    try {
      if (!await _file.exists()) return null;
      final raw = await _file.readAsString();
      return MainWindowGeometry.fromJson(jsonDecode(raw));
    } on Object catch (e) {
      SpbLog.debug('读取窗口几何失败（忽略）', {'error': '$e'});
      return null;
    }
  }

  Future<void> save(MainWindowGeometry geometry) async {
    try {
      await _file.parent.create(recursive: true);
      await _file.writeAsString(jsonEncode(geometry.toJson()));
    } on Object catch (e) {
      SpbLog.debug('写入窗口几何失败（忽略）', {'error': '$e'});
    }
  }
}
