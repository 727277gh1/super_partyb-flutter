import 'dart:async';

import 'package:flutter/material.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_ui/spb_ui.dart';
import 'package:spb_platform/spb_platform.dart';

/// 单个附件的上限（字节）。
///
/// ## 为什么客户端也要设一个上限
///
/// 服务端（mq-server）有自己的上限（默认 50 MiB，可配）。客户端设这个是
/// **体验**考虑而非安全：让用户立刻知道「这个文件太大了」，而不是上传到
/// 99% 才被 413 拒绝。故取值与服务端默认一致，但**不作为唯一防线**——
/// 服务端返回 413 时仍要正确处理。
///
/// 若服务端把上限调小，客户端这个值会偏大：用户仍会看到服务端的 413 提示，
/// 只是晚了一点。这个偏差是可接受的（反过来调大才会造成误导）。
const int kOverlayMaxAttachmentBytes = 50 * 1024 * 1024;

/// 附件区折叠前最多直接渲染几个 chip（其余收进 `+N`）。
///
/// 窗口高度贴合内容（`onContentHeight`），每多一排 chip 窗口就长高一截，
/// 看上去像「拖个文件窗就跳一下」。钉在 3 个：720 宽下刚好两排，再多也
/// 不再长高；超限或不可读的附件例外。
const int kOverlayMaxVisibleAttachments = 3;

/// 附件草稿中的一个带稳定标识的条目（供可见动作绑定，不随下标变化）。
class AttachmentEntry {
  const AttachmentEntry({required this.key, required this.file});
  final int key;
  final DroppedFile file;
}

/// 悬浮窗与助手页共用的附件草稿。文件选择、拖入、分享和粘贴都计入导入中。
class CaptureAttachments extends ChangeNotifier {
  final _items = <_PendingAttachment>[];
  int _generation = 0;
  int _pending = 0;
  int _nextAttachmentKey = 0;
  bool _expanded = false;
  int _revision = 0;

  bool get loading => _pending > 0;
  bool get isEmpty => _items.isEmpty;
  bool get isNotEmpty => _items.isNotEmpty;
  bool get hasInvalid => _items.any((a) => a.tooLarge || a.size < 0);
  int get revision => _revision;
  int get count => _items.length;
  bool get expanded => _expanded;

  /// 当前实际渲染的附件数（折叠时只露出前几个）。
  bool get _collapsed =>
      _items.length > kOverlayMaxVisibleAttachments &&
      !_expanded &&
      !hasInvalid;
  int get visibleCount =>
      _collapsed ? kOverlayMaxVisibleAttachments : _items.length;
  bool get hasHidden => _items.length > visibleCount;
  List<DroppedFile> snapshot() => [for (final item in _items) item.file];
  List<AttachmentEntry> entries() => [
    for (final item in _items) AttachmentEntry(key: item.key, file: item.file),
  ];
  int indexOfKey(int key) => _items.indexWhere((item) => item.key == key);

  /// 清空后晚到的文件不能回填，也不能解除新一批文件的发送门控。
  Future<bool> importFiles(
    FutureOr<List<DroppedFile>> Function() source,
  ) async {
    final generation = _generation;
    _pending++;
    notifyListeners();
    try {
      final files = await source();
      if (files.isEmpty || generation != _generation) return false;
      final added = <_PendingAttachment>[];
      for (final file in files) {
        var size = -1;
        try {
          size = await file.length();
        } on Object {
          // 不可读的文件仍要显示，允许用户主动移除。
          SpbLog.warn('读取附件大小失败');
        }
        if (generation != _generation) return false;
        added.add(
          _PendingAttachment(key: _nextAttachmentKey++, file: file, size: size),
        );
      }
      _items.addAll(added);
      _revision++;
      return true;
    } finally {
      if (generation == _generation) {
        _pending--;
        notifyListeners();
      }
    }
  }

  void removeAt(int index) {
    _items.removeAt(index);
    _revision++;
    notifyListeners();
  }

  void setExpanded(bool value) {
    _expanded = value;
    notifyListeners();
  }

  void clear() {
    _generation++;
    _pending = 0;
    _items.clear();
    _revision++;
    _expanded = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }
}

/// 两端共享的附件列表。超限或不可读时强制展开，保留移除入口。
class CaptureAttachmentList extends StatelessWidget {
  const CaptureAttachmentList({
    super.key,
    required this.attachments,
    required this.busy,
  });

  final CaptureAttachments attachments;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final items = attachments._items;
    final visible = attachments.visibleCount;
    final hidden = items.length - visible;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SpbSpacing.sm),
      child: Wrap(
        spacing: SpbSpacing.sm,
        runSpacing: SpbSpacing.xs,
        children: [
          // 索引必须用**真实**下标（折叠时也是）：移除靠 removeAt(i)。
          for (var i = 0; i < visible; i++)
            _AttachmentChip(
              key: ValueKey('overlay-attachment-$i'),
              name: items[i].displayName,
              size: items[i].displaySize,
              invalid: items[i].tooLarge || items[i].size < 0,
              onRemove: busy ? null : () => attachments.removeAt(i),
            ),
          if (hidden > 0)
            _AttachmentOverflowChip(
              key: const ValueKey('overlay-attachment-more'),
              label: '+$hidden',
              tooltip: '展开其余 $hidden 个附件',
              icon: Icons.expand_more,
              onPressed: () => attachments.setExpanded(true),
            )
          else if (items.length > kOverlayMaxVisibleAttachments)
            _AttachmentOverflowChip(
              key: const ValueKey('overlay-attachment-more'),
              label: '收起',
              tooltip: '收起附件列表',
              icon: Icons.expand_less,
              onPressed: () => attachments.setExpanded(false),
            ),
        ],
      ),
    );
  }
}

/// 待提交的附件（UI 层形态：名称 + 大小 + 惰性读取器）。
///
/// ## 为什么不直接用 [DroppedFile]
///
/// [DroppedFile] 的 `length()` 是异步且可能抛（文件在拖入后被删除）。
/// UI 需要在**加入列表时**就把大小拿到（显示「12.3 MB」并做上限预检），
/// 而不是等到提交。故这里在加入时读一次大小，之后列表渲染是纯同步的。
class _PendingAttachment {
  const _PendingAttachment({
    required this.key,
    required this.file,
    required this.size,
  });

  final int key;
  final DroppedFile file;

  /// 已知字节数。-1 表示读取失败（文件已不可用）。
  final int size;

  String get displayName => file.name;

  String get displaySize {
    if (size < 0) return '大小未知';
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  bool get tooLarge => size > kOverlayMaxAttachmentBytes;
}

/// 附件区的展开/收起入口（折叠时显示 `+N`）。
///
/// 与 [_AttachmentChip] 同视觉语言（圆角、主色、48 dp 命中区），但不带移除叉：
/// 它是个开关，不是一个文件。
class _AttachmentOverflowChip extends StatelessWidget {
  const _AttachmentOverflowChip({
    super.key,
    required this.label,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String label;
  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = scheme.onSurfaceVariant;

    // tooltip 只服务鼠标；读屏靠 Semantics 的 label（移动端无悬停）。
    return Semantics(
      button: true,
      label: tooltip,
      excludeSemantics: true,
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: color.withValues(alpha: 0.06),
          shape: RoundedRectangleBorder(
            side: BorderSide(color: color.withValues(alpha: 0.3)),
            borderRadius: SpbRadius.inputAll,
          ),
          child: SpbPressable(
            onTap: onPressed,
            borderRadius: SpbRadius.inputAll,
            hoverElevation: false,
            // 48 dp 命中区，与附件 chip 的 ✕ 对齐。
            child: SizedBox(
              height: SpbSpacing.xxxl,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.sm),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: SpbSpacing.md, color: color),
                    const SizedBox(width: SpbSpacing.xxs),
                    Text(label, style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 附件 chip（名称 + 大小 + 移除）。
class _AttachmentChip extends StatelessWidget {
  const _AttachmentChip({
    super.key,
    required this.name,
    required this.size,
    required this.onRemove,
    this.invalid = false,
  });

  final String name;
  final String size;
  final VoidCallback? onRemove;

  /// 超限或不可读：用错误色标出，提示用户移除。
  final bool invalid;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = invalid ? scheme.error : scheme.primary;

    return Container(
      // 竖向内边距交给移除按钮的 48 dp 命中区去撑（见下），否则 chip 会变成
      // 48 + 2×4 = 56 高。
      padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.sm),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        border: Border.all(color: color.withValues(alpha: 0.4)),
        borderRadius: SpbRadius.inputAll,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            invalid ? Icons.error_outline : Icons.insert_drive_file_outlined,
            size: SpbSpacing.md,
            color: color,
          ),
          const SizedBox(width: SpbSpacing.xs),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: Text(
                name,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ),
          const SizedBox(width: SpbSpacing.xs),
          Text(
            size,
            style: SpbType.listMeta(Theme.of(context).textTheme)
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          if (onRemove != null) ...[
            const SizedBox(width: SpbSpacing.xs),
            // ## 为什么必须包 Semantics（issue #24）
            //
            // 这个按钮**没有任何可见文本**（只是一个 ✕ 图标），屏幕阅读器
            // 在它上面只会念出「按钮」——用户不知道移除的是哪个附件。
            //
            // `label` 带上文件名：一个 chip 一个节点，逐个念出来才分得清。
            // 不能用 `tooltip` 代替：移动端没有悬停，提示永远不会出现。
            Semantics(
              button: true,
              label: '移除附件 $name',
              child: SpbPressable(
                onTap: onRemove,
                borderRadius: BorderRadius.circular(SpbRadius.pill),
                hoverBorder: false,
                hoverElevation: false,
                // ## 命中区 48 dp，可见图标仍只有 16 dp
                //
                // 直接给图标包 `InkWell` 会让触控目标就是那个 16 dp 的叉：
                // 移动端几乎点不中，也低于 WCAG 2.5.8 的 24×24 下限。
                // 图标尺寸不变、由外层撑出命中区，视觉上仍是小叉。
                child: SizedBox(
                  width: SpbSpacing.xxxl,
                  height: SpbSpacing.xxxl,
                  child: Center(
                    child: Icon(Icons.close, size: SpbSpacing.md, color: color),
                  ),
                ),
              ),
            ),
          ] else
            // 提交中按钮会消失；留同尺寸占位，否则 chip 会从 48 高缩回 24，
            // 整个附件区在「点发送」那一刻跳一下。
            const SizedBox(width: SpbSpacing.xxxl, height: SpbSpacing.xxxl),
        ],
      ),
    );
  }
}
