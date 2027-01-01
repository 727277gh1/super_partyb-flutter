import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_ui/spb_ui.dart';

import '../providers.dart';
import '../routing/route_paths.dart';
import 'mobile_navigation.dart';

/// 移动壳：把当前路由页面放进 [SpbMobileShell]（左缘手势抽屉）。
///
/// ## 为什么壳挂在 `ShellRoute` 上而不是各页
///
/// 抽屉必须**跨页面常驻**：用户在对话页、搜索页、设置页都要能滑出导航，而
/// 抽屉的开合状态与跟手动画不能因为换页重来。`ShellRoute` 把壳摆在路由页面
/// 外层，切页时壳不动、只有 `child` 换。
///
/// ## 为什么不用 `Scaffold.drawer`
///
/// 抽屉要长在每个页面的 `Scaffold` 上，而页面的 `Scaffold` 都在 `spb_features`
/// （与桌面共用）。那意味着要么给十来个页面加参数，要么套一层 `Scaffold`——
/// 套层后内层 AppBar 的 `Scaffold.of` 拿到的还是内层，汉堡按钮仍要各页自己
/// 加。自建壳只加一个 `SpbDrawerButton`（在列表页 leading），其余页面保持
/// 返回键不变（原生语义：根页是汉堡、推入页是返回）。
///
/// ## 左缘手势只在壳根上生效
///
/// 壳内导航栈能返回时（`/search`、`/chat/:id` 等推入页），左缘是平台的返回
/// 手势（iOS 边缘返回）；那时再拿它开抽屉，用户滑一次会同时「开抽屉」和
/// 「退一页」。故把壳内栈深（[SpbShellStackObserver.canPop]）传下去，由
/// [SpbMobileShell] 决定左缘归谁。
class MobileShell extends ConsumerWidget {
  const MobileShell({
    required this.location,
    required this.childCanPop,
    required this.child,
    super.key,
  });

  /// 当前落点（含 query）：`/?view=work` 与 `/` 是不同目的地。
  final Uri location;

  /// 壳内导航栈是否能返回（见 [SpbShellStackObserver]）。
  ///
  /// 传取值函数而不是 bool：这个值在**内层 Navigator 构建时**才更新，而壳的
  /// build 早于它——传 bool 会永远慢一拍（刚推入的那一页仍被当成根页）。
  final bool Function() childCanPop;

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 待确认角标：与列表 AppBar 的同名动作共用一次查询（autoDispose，壳常驻
    // 期间保持存活；未登录时 provider 直接返回空页，不发请求）。
    final pending = ref.watch(pendingConfirmationsProvider);
    final badge = pending.hasValue
        ? spbPendingConfirmationsBadge(pending.requireValue)
        : null;
    final scanner = ref.watch(qrScannerProvider);
    return SpbMobileShell(
      destinations: spbSidebarDestinations(pendingBadge: badge),
      selectedId: mobileNavSelectionFor(location),
      childCanPop: childCanPop,
      // 「扫一扫」是**动作**不是目的地：放在抽屉底部固定区，不参与目的地表、
      // 选中高亮与键盘顺序；没有相机能力的设备（桌面端 / NoopQrScanner）整块
      // 不渲染。设置页与登录页的入口保留（那里是发现性与登录后确认的语境）。
      footer: scanner.isSupported
          ? _DrawerScanAction(onTap: () => _scanQr(context, ref))
          : null,
      onSelected: (id) {
        final destination = mobileNavDestinationById(id);
        if (destination == null) return;
        // 已经在这一项上就不要再导航一次：那会重建页面、丢掉列表的滚动位置。
        if (destination.id == mobileNavSelectionFor(location)) return;
        // 整屏功能页（设置 / 工作台 / 个人助手）用 `push`，其余用 `go`：理由见
        // [SpbTopLevelDestination.push]——`go` 到不在 `/` 之下的路由会让栈只剩
        // 这一页，页面既没有返回键也没有汉堡，用户卡死。
        if (destination.push) {
          context.push(destination.route);
        } else {
          context.go(destination.route);
        }
      },
      child: child,
    );
  }

  /// 抽屉底部「扫一扫」：收起抽屉 → 开相机 → 按结果提示或进确认页。
  ///
  /// 解释与文案复用 [scanQrLoginCode] / [qrScanOutcomeMessage]（与登录页、
  /// 设置页同一份）。确认页用 `push`：从任意壳内页扫完，确认/拒绝后
  /// `maybePop()` 回到原来那一页，而不是把来源页换掉。
  Future<void> _scanQr(BuildContext context, WidgetRef ref) async {
    final scanner = ref.read(qrScannerProvider);
    final outcome = await scanQrLoginCode(() => scanner.scan(context));
    if (!context.mounted) return;
    switch (outcome) {
      case QrScanCancelled():
        return;
      case QrScanCameraFailed() || QrScanForeignCode():
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(qrScanOutcomeMessage(outcome))));
      case QrScanScene(:final scene):
        await context.push<void>(SpbRoutes.qrLoginFor(scene));
    }
  }
}

/// 移动抽屉底部的「扫一扫」动作行。
///
/// 外观对齐侧栏目的地行（同样的图标/字号/48 触控区），但**不是**目的地：
/// 不传选中态、不进 `spbTopLevelDestinations`；点按先关抽屉再执行动作。
class _DrawerScanAction extends StatelessWidget {
  const _DrawerScanAction({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final foreground = SpbPlatformStyle.of(context).chromeLabel(scheme);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        SpbSpacing.sm,
        0,
        SpbSpacing.sm,
        SpbSpacing.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Divider(
            height: SpbSpacing.lg,
            thickness: 1,
            indent: SpbSpacing.md,
            endIndent: SpbSpacing.md,
            color: SpbLine.hairline(scheme),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Semantics(
              button: true,
              label: '扫一扫登录其他设备',
              child: SpbPressable(
                key: const ValueKey('mobile-drawer-scan-qr'),
                onTap: () {
                  SpbDrawerScope.maybeOf(context)?.closeDrawer();
                  onTap();
                },
                borderRadius: SpbRadius.cardAll,
                backgroundColor: Colors.transparent,
                padding: const EdgeInsets.symmetric(
                  horizontal: SpbSpacing.md,
                  vertical: SpbSpacing.xs,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.qr_code_scanner,
                      size: SpbIconSize.list,
                      color: foreground,
                    ),
                    const SizedBox(width: SpbSpacing.md),
                    Expanded(
                      child: Text(
                        '扫一扫',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SpbType.label(theme.textTheme)?.copyWith(
                          color: foreground,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
