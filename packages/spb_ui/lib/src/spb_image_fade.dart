import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

/// 图片首帧解码完成时的淡入。
///
/// ## 为什么需要它
///
/// `Image` 的解码是异步的：网络图与内存图都会先渲染一个空白（或占位）再
/// 「啪」地出现。`loadingBuilder` 只能盖住**加载进度**那一段——字节下载完、
/// 还在解码（`frame == null`）的瞬间，以及 `MemoryImage` 这种没有加载进度的
/// 场景，图片仍会硬切。淡入把「出现」这一下抹平。
///
/// ## 判据
///
/// - `wasSynchronouslyLoaded` 为真时**不淡入**：图已在 `imageCache` 里，滚回
///   视口时再淡一次只会让列表看起来在闪；
/// - 减少动效（`SpbMotion.duration` 归零）时原样返回 child；
/// - `opacity` 为 0 时 `alwaysIncludeSemantics: true`——与 `SpbFadeIn` 同一个
/// 坑：`RenderOpacity` 默认在 0 时把子树的语义摘掉。
class SpbImageFade {
  const SpbImageFade._();

  /// 直接传给 `Image.frameBuilder`（签名与框架一致）。
  static Widget frameBuilder(
    BuildContext context,
    Widget child,
    int? frame,
    bool wasSynchronouslyLoaded,
  ) {
    if (wasSynchronouslyLoaded) return child;
    final duration = SpbMotion.duration(context, SpbDuration.normal);
    if (duration == Duration.zero) return child;
    return AnimatedOpacity(
      opacity: frame == null ? 0 : 1,
      duration: duration,
      curve: SpbCurves.standard,
      alwaysIncludeSemantics: true,
      child: child,
    );
  }
}
