import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_ui/spb_ui.dart';

/// 把组件放进最小可用的 MaterialApp 里。
Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('SpbCard', () {
    testWidgets('整卡点击交给 SpbPressable，顶层卡片分层不靠描边', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        _host(SpbCard(onTap: () => taps++, child: const Text('打开'))),
      );
      final scheme = Theme.of(tester.element(find.byType(SpbSurface).first))
          .colorScheme;
      expect(
        tester.widget<SpbSurface>(find.byType(SpbSurface).first).level,
        SpbSurfaceLevel.card,
      );
      final decoration =
          tester
                  .widget<DecoratedBox>(
                    find
                        .descendant(
                          of: find.byType(SpbSurface).first,
                          matching: find.byType(DecoratedBox),
                        )
                        .first,
                  )
                  .decoration
              as BoxDecoration;
      expect(decoration.border, isNull, reason: '顶层卡片不再用描边');
      expect(decoration.color, scheme.surfaceContainerLow);
      expect(
        decoration.boxShadow,
        isNotEmpty,
        reason: '「浮起」靠阴影与底色差，而不是 1px 边框',
      );
      expect(decoration.borderRadius, SpbRadius.cardAll);
      expect(decoration.borderRadius, SpbRadius.cardAll);
      expect(find.byType(SpbPressable), findsOneWidget);
      await tester.tap(find.text('打开'));
      expect(taps, 1);
    });

    testWidgets('分组没有外层点击，行独立响应并保留标题间距', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        _host(
          SpbSection(
            title: '分组',
            child: SpbCard.group(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SpbListRow(title: const Text('启用'), onTap: () => taps++),
                  SpbListRow(
                    title: const Text('禁用'),
                    enabled: false,
                    onTap: () => taps++,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      expect(find.byType(SpbPressable), findsNothing);
      expect(
        tester
            .widget<SpbSurface>(find.byType(SpbSurface).first)
            .semanticContainer,
        isFalse,
      );
      expect(
        tester.getTopLeft(find.byType(SpbCard)).dy -
            tester.getBottomLeft(find.text('分组')).dy,
        SpbSpacing.sm,
      );
      await tester.tap(find.text('启用'));
      expect(taps, 1);
      await tester.tap(find.text('禁用'));
      expect(taps, 1);
    });

    testWidgets('SpbCard.group 支持语义底色、外边距与形状覆盖', (tester) async {
      await tester.pumpWidget(
        _host(
          const SpbCard.group(
            color: Color(0xFF123456),
            margin: EdgeInsets.all(SpbSpacing.sm),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(SpbRadius.sm)),
            ),
            child: Text('语义卡'),
          ),
        ),
      );
      final surface = tester.widget<SpbSurface>(find.byType(SpbSurface).first);
      expect(surface.color, const Color(0xFF123456));
      expect(surface.margin, const EdgeInsets.all(SpbSpacing.sm));
      expect(
        surface.borderRadius,
        const BorderRadius.all(Radius.circular(SpbRadius.sm)),
      );
      expect(surface.semanticContainer, isFalse);
    });

    testWidgets('SpbListRow 透传 dense/selected/focusNode/contentPadding', (
      tester,
    ) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await tester.pumpWidget(
        _host(
          SpbListRow(
            title: const Text('行'),
            dense: true,
            selected: true,
            focusNode: node,
            minTileHeight: 0,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: SpbSpacing.sm,
            ),
            onTap: () {},
          ),
        ),
      );
      final tile = tester.widget<ListTile>(find.byType(SpbListRow));
      expect(tile.dense, isTrue);
      expect(tile.selected, isTrue);
      expect(tile.focusNode, same(node));
      expect(tile.minTileHeight, 0);
      expect(
        tile.contentPadding,
        const EdgeInsets.symmetric(horizontal: SpbSpacing.sm),
      );
    });
  });

  group('SpbGlassSurface', () {
    testWidgets('本机全量档：半透明底色 + 背景模糊 + 浮层双层阴影', (tester) async {
      await tester.pumpWidget(
        _host(
          const SpbGlassSurface(
            child: SizedBox(
              key: ValueKey('glass-child'),
              width: 40,
              height: 40,
            ),
          ),
        ),
      );
      final scheme = Theme.of(tester.element(find.byType(SpbGlassSurface)))
          .colorScheme;
      expect(find.byType(BackdropFilter), findsOneWidget);
      final material = tester.widget<Material>(
        find.descendant(
          of: find.byType(SpbGlassSurface),
          matching: find.byType(Material),
        ),
      );
      expect(material.color!.a, closeTo(0.88, 0.001), reason: '半透明才能透出下层内容');
      expect(material.color!.withValues(alpha: 1), scheme.surfaceContainerHigh);
      final decoration =
          tester
                  .widget<DecoratedBox>(
                    find.descendant(
                      of: find.byType(SpbGlassSurface),
                      matching: find.byType(DecoratedBox),
                    ),
                  )
                  .decoration
              as BoxDecoration;
      expect(
        decoration.boxShadow,
        SpbElevation.high(scheme),
        reason: '玻璃浮层与 SpbSurface.overlay 共用同一套阴影令牌',
      );
    });

    testWidgets('远端降档：不付模糊，回退不透明表面', (tester) async {
      await tester.pumpWidget(
        _host(
          const SpbMotionTierScope(
            tier: SpbMotionTier.reduced,
            child: SpbGlassSurface(child: SizedBox(width: 40, height: 40)),
          ),
        ),
      );
      expect(find.byType(BackdropFilter), findsNothing);
      final material = tester.widget<Material>(
        find.descendant(
          of: find.byType(SpbGlassSurface),
          matching: find.byType(Material),
        ),
      );
      expect(material.color!.a, 1.0);
    });

    testWidgets('减少动效：即使全量档也不启用模糊', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: SpbGlassSurface(child: SizedBox(width: 40, height: 40)),
          ),
        ),
      );
      expect(find.byType(BackdropFilter), findsNothing);
      final material = tester.widget<Material>(
        find.descendant(
          of: find.byType(SpbGlassSurface),
          matching: find.byType(Material),
        ),
      );
      expect(material.color!.a, 1.0);
    });
  });

  group('SpbPressable', () {
    testWidgets('点击和长按回调正常，禁用时不响应', (tester) async {
      var taps = 0;
      var longPresses = 0;
      await tester.pumpWidget(
        _host(
          SpbPressable(
            onTap: () => taps++,
            onLongPress: () => longPresses++,
            child: const Text('pressable'),
          ),
        ),
      );
      await tester.tap(find.text('pressable'));
      await tester.longPress(find.text('pressable'));
      expect(taps, 1);
      expect(longPresses, 1);

      await tester.pumpWidget(
        _host(
          const SpbPressable(
            enabled: false,
            onTap: null,
            child: Text('disabled'),
          ),
        ),
      );
      await tester.tap(find.text('disabled'));
      expect(taps, 1);
    });

    testWidgets('hover 显示中性淡底，退出恢复；焦点显示双层可见环', (tester) async {
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.light(),
          home: Scaffold(
            body: Center(
              child: SpbPressable(
                focusNode: focusNode,
                onTap: () {},
                backgroundColor: Colors.transparent,
                child: const SizedBox(width: 80, height: 40),
              ),
            ),
          ),
        ),
      );
      final pressable = find.byType(SpbPressable);
      final context = tester.element(pressable);
      final scheme = Theme.of(context).colorScheme;
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(pressable));
      await mouse.moveTo(tester.getCenter(pressable));
      await tester.pump();
      final animated = tester.widget<AnimatedContainer>(
        find.byType(AnimatedContainer),
      );
      expect(animated.decoration, isA<BoxDecoration>());
      expect(
        (animated.decoration! as BoxDecoration).color,
        // 中性叠色（对应 webapp `--accent`）：不是品牌色 primary。
        scheme.onSurface.withValues(alpha: 0.08),
      );
      await mouse.moveTo(const Offset(0, 0));
      await tester.pump();
      expect(
        (tester
                    .widget<AnimatedContainer>(find.byType(AnimatedContainer))
                    .decoration!
                as BoxDecoration)
            .color,
        Colors.transparent,
      );

      focusNode.requestFocus();
      await tester.pump();
      expect(find.byType(SpbFocusRing), findsOneWidget);
      final ring = tester.widget<SpbFocusRing>(find.byType(SpbFocusRing));
      expect(ring.focused, isTrue);
      final decorations = tester.widgetList<DecoratedBox>(
        find.descendant(
          of: find.byType(SpbFocusRing),
          matching: find.byType(DecoratedBox),
        ),
      );
      expect(decorations, hasLength(3));
      final ringColors = decorations.take(2).map((box) {
        final decoration = box.decoration as BoxDecoration;
        return decoration.border!.top.color;
      });
      expect(ringColors, [scheme.surface, scheme.primary]);
      expect(tester.takeException(), isNull);
    });
  });

  group('SpbSkeleton', () {
    testWidgets('保留调用方尺寸，且减少动效时使用静态占位', (tester) async {
      await tester.pumpWidget(
        _host(
          const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: SpbSkeleton(width: 160, height: 48),
          ),
        ),
      );

      expect(tester.getSize(find.byType(SpbSkeleton)), const Size(160, 48));
      expect(
        find.descendant(
          of: find.byType(SpbSkeleton),
          matching: find.byType(AnimatedBuilder),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(SpbSkeleton),
          matching: find.byType(ExcludeSemantics),
        ),
        findsOneWidget,
      );
    });

    testWidgets('正常动效使用主题表面颜色过渡', (tester) async {
      await tester.pumpWidget(_host(const SpbSkeleton(width: 160, height: 48)));
      await tester.pump();

      expect(
        find.descendant(
          of: find.byType(SpbSkeleton),
          matching: find.byType(AnimatedBuilder),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('SpbSkeletonList', () {
    testWidgets('保留行高并整块排除语义', (tester) async {
      await tester.pumpWidget(
        _host(
          const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: SpbSkeletonList(itemCount: 3, itemHeight: 64),
          ),
        ),
      );

      expect(find.byType(SpbSkeleton), findsNWidgets(6));
      expect(
        tester.getSize(find.byKey(const ValueKey('spb-skeleton-row-0'))).height,
        64,
      );
      expect(
        find.descendant(
          of: find.byType(SpbSkeletonList),
          matching: find.byType(ExcludeSemantics),
        ),
        findsWidgets,
      );
    });

    testWidgets('嵌在已有滚动视图（无界高度）里不报 viewport 断言', (tester) async {
      await tester.pumpWidget(
        _host(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: ListView(
              children: const [SpbSkeletonList(itemCount: 2, itemHeight: 64)],
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.byType(SpbSkeleton), findsNWidgets(4));
    });
  });

  group('SpbSpinner', () {
    testWidgets('正常动效渲染转圈，默认 16×16', (tester) async {
      await tester.pumpWidget(_host(const SpbSpinner()));
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(Icon), findsNothing);
      expect(tester.getSize(find.byType(SpbSpinner)), const Size(16, 16));
    });

    testWidgets('减少动效时换成静态图标，不再转圈', (tester) async {
      await tester.pumpWidget(
        _host(
          const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: SpbSpinner(),
          ),
        ),
      );
      // 减少动效下没有任何动画调度，`pumpAndSettle` 必须能收敛。
      await tester.pumpAndSettle();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(Icon), findsOneWidget);
      expect(tester.getSize(find.byType(SpbSpinner)), const Size(16, 16));
      expect(tester.takeException(), isNull);
    });

    testWidgets('尺寸与颜色可覆盖，静态图标跟随同一颜色', (tester) async {
      const color = Color(0xFF112233);
      await tester.pumpWidget(
        _host(
          const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: SpbSpinner(size: 24, color: color),
          ),
        ),
      );

      expect(tester.getSize(find.byType(SpbSpinner)), const Size(24, 24));
      final icon = tester.widget<Icon>(find.byType(Icon));
      expect(icon.color, color);
      expect(icon.size, 24);
    });
  });

  group('SpbStatusPill / SpbCountBadge', () {
    Color? pillColor(WidgetTester tester) {
      final container = tester.widget<Container>(
        find.descendant(
          of: find.byType(SpbStatusPill),
          matching: find.byType(Container),
        ),
      );
      final decoration = container.decoration! as BoxDecoration;
      return decoration.color;
    }

    testWidgets('语气映射到颜色：positive 走状态色，neutral 走中性色', (tester) async {
      for (final (tone, expected) in [
        (SpbPillTone.positive, SpbStatusColors.light.successContainer),
        (SpbPillTone.warning, SpbStatusColors.light.warningContainer),
        (SpbPillTone.emphasized, SpbTheme.light().colorScheme.primaryContainer),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: SpbTheme.light(),
            home: Scaffold(
              body: SpbStatusPill(label: '进行中', tone: tone),
            ),
          ),
        );
        expect(pillColor(tester), expected, reason: '$tone');
      }
    });

    testWidgets('主题未注入状态色时回退到同亮度的一套（不抛）', (tester) async {
      await tester.pumpWidget(
        _host(const SpbStatusPill(label: '完成', tone: SpbPillTone.positive)),
      );
      expect(tester.takeException(), isNull);
      expect(pillColor(tester), SpbStatusColors.light.successContainer);
    });

    testWidgets('带图标时图标与文字同色，且尺寸走 inline 令牌', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.light(),
          home: const Scaffold(
            body: SpbStatusPill(
              label: '已完成',
              tone: SpbPillTone.positive,
              icon: Icons.check,
            ),
          ),
        ),
      );
      final icon = tester.widget<Icon>(find.byType(Icon));
      expect(icon.size, SpbIconSize.inline);
      expect(icon.color, SpbStatusColors.light.onSuccessContainer);
    });

    testWidgets('semanticsLabel 接管语义（不重复朗读内部文本）', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _host(
          const SpbStatusPill(
            label: 'waiting_upstream_retry',
            semanticsLabel: '等待上游重试',
          ),
        ),
      );
      expect(find.bySemanticsLabel('等待上游重试'), findsOneWidget);
      expect(find.bySemanticsLabel('waiting_upstream_retry'), findsNothing);
      handle.dispose();
    });

    testWidgets('SpbCountBadge 有最小宽度，单数字也成圆形', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.light(),
          home: const Scaffold(
            body: Center(child: SpbCountBadge(label: '3')),
          ),
        ),
      );
      expect(
        tester.getSize(find.byType(SpbCountBadge)).width,
        greaterThanOrEqualTo(SpbSpacing.lg),
      );
      final text = tester.widget<Text>(find.text('3'));
      expect(text.textAlign, TextAlign.center);
    });
  });

  group('ErrorBanner', () {
    testWidgets('移动端重试按钮至少 48dp，浅深主题均可点击', (tester) async {
      var retries = 0;
      for (final theme in [SpbTheme.light(), SpbTheme.dark()]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Center(
                child: ErrorBanner(message: '下载失败', onRetry: () => retries++),
              ),
            ),
          ),
        );
        final retry = find.byType(TextButton);
        expect(tester.getSize(retry).shortestSide, greaterThanOrEqualTo(48));
        await tester.tap(retry);
      }
      expect(retries, 2);
    });
    testWidgets('渲染文案，且调用方传入的 key 落在最外层容器上', (tester) async {
      await tester.pumpWidget(
        _host(
          const ErrorBanner(
            key: ValueKey('probe-error'),
            message: '会话已失效，请重新登录',
          ),
        ),
      );

      expect(find.text('会话已失效，请重新登录'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('probe-error')),
        findsOneWidget,
        reason: '页面用 key 断言「本页是否在报错」，key 必须由调用方控制',
      );
    });

    testWidgets('底色用 errorContainer（而非硬编码红色）', (tester) async {
      await tester.pumpWidget(_host(const ErrorBanner(message: 'x')));

      final scheme = Theme.of(tester.element(find.byType(ErrorBanner)))
          .colorScheme;
      final container = tester.widget<Container>(
        find.descendant(
          of: find.byType(ErrorBanner),
          matching: find.byType(Container),
        ),
      );
      final decoration = container.decoration! as BoxDecoration;

      expect(
        decoration.color,
        scheme.errorContainer,
        reason: '颜色必须走主题令牌，否则换主题时提示条不会跟着变',
      );
    });

    testWidgets('长文案不溢出（Expanded + 可换行）', (tester) async {
      final long = '失败原因：' * 40;
      await tester.pumpWidget(_host(ErrorBanner(message: long)));

      expect(tester.takeException(), isNull);
      expect(find.text(long), findsOneWidget);
    });

    testWidgets('onRetry 为 null 时不渲染按钮', (tester) async {
      await tester.pumpWidget(_host(const ErrorBanner(message: 'x')));

      expect(
        find.byType(TextButton),
        findsNothing,
        reason: '不可重试的错误渲染一个按了没用的按钮比不渲染更糟',
      );
    });

    testWidgets('注入 onRetry 时渲染按钮且点击回调生效', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        _host(ErrorBanner(message: '本轮执行失败', onRetry: () => taps++)),
      );

      expect(find.text('重试'), findsOneWidget);
      await tester.tap(find.byType(TextButton));
      await tester.pump();

      expect(taps, 1);
    });

    testWidgets('retryLabel 可自定义（对话页用「重发」）', (tester) async {
      await tester.pumpWidget(
        _host(ErrorBanner(message: 'x', onRetry: () {}, retryLabel: '重发')),
      );

      expect(find.text('重发'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
    });

    testWidgets('带按钮时长文案不溢出', (tester) async {
      final long = '失败原因：' * 40;
      await tester.pumpWidget(
        _host(ErrorBanner(message: long, onRetry: () {})),
      );

      expect(tester.takeException(), isNull);
    });

    testWidgets('category 作为分类徽标渲染在正文之上，与正文分开', (tester) async {
      // 徽标回答「哪一类失败」（来自服务端 code），正文永远是 message；
      // 两者混在一起就会变成客户端在造句。
      await tester.pumpWidget(
        _host(
          const ErrorBanner(
            message: '执行被内存上限 1024 MB 打断（OOM），本轮未完成',
            category: '内存不足',
          ),
        ),
      );

      expect(find.text('内存不足'), findsOneWidget);
      expect(find.text('执行被内存上限 1024 MB 打断（OOM），本轮未完成'), findsOneWidget);
    });

    testWidgets('category 为 null 时不渲染徽标（历史事件 / 未知 code）', (tester) async {
      await tester.pumpWidget(_host(const ErrorBanner(message: 'x')));

      expect(find.text('执行失败'), findsNothing);
      expect(find.byType(Text), findsOneWidget);
    });

    testWidgets('detail 默认折叠，点「技术详情」后展开（可选中复制）', (tester) async {
      // `detail` 是执行器原样给的诊断串（含英文 / 路径），默认展示会把
      // 它当成用户要读的正文；折叠后只在排障时展开。
      await tester.pumpWidget(
        _host(
          const ErrorBanner(
            message: '模型服务限流，稍后重试',
            detail: 'transport: upstream 429',
          ),
        ),
      );

      expect(find.text('技术详情'), findsOneWidget);
      expect(find.text('transport: upstream 429'), findsNothing);

      await tester.tap(find.text('技术详情'));
      await tester.pump();

      expect(find.text('transport: upstream 429'), findsOneWidget);
      expect(find.text('收起技术详情'), findsOneWidget);
    });

    testWidgets('detail 为 null / 空串时不渲染折叠入口', (tester) async {
      for (final detail in [null, '', '   ']) {
        await tester.pumpWidget(
          _host(ErrorBanner(message: 'x', detail: detail)),
        );

        expect(find.text('技术详情'), findsNothing, reason: '$detail');
      }
    });
  });

  group('HintLine', () {
    testWidgets('三种等级各自渲染对应图标', (tester) async {
      final cases = <HintKind, IconData>{
        HintKind.info: Icons.info_outline,
        HintKind.warn: Icons.warning_amber_outlined,
        HintKind.error: Icons.error_outline,
      };

      for (final entry in cases.entries) {
        await tester.pumpWidget(_host(HintLine(hint: Hint('提示文本', entry.key))));
        expect(find.text('提示文本'), findsOneWidget);
        expect(
          find.byIcon(entry.value),
          findsOneWidget,
          reason: '${entry.key} 应对应 ${entry.value}',
        );
      }
    });

    testWidgets('长文案单行省略（不换行、不溢出）', (tester) async {
      final long = '很长的提示' * 100;
      await tester.pumpWidget(_host(HintLine(hint: Hint(long, HintKind.warn))));

      expect(tester.takeException(), isNull);
      final text = tester.widget<Text>(find.text(long));
      expect(text.overflow, TextOverflow.ellipsis);
      expect(text.maxLines, isNull, reason: '靠 overflow+Expanded 单行省略');
    });

    testWidgets('maxLines 可封顶（高度贴合内容的宿主需要）', (tester) async {
      final long = '很长的提示' * 100;
      await tester.pumpWidget(
        _host(HintLine(hint: Hint(long, HintKind.error), maxLines: 2)),
      );

      expect(tester.takeException(), isNull);
      expect(tester.widget<Text>(find.text(long)).maxLines, 2);
    });

    testWidgets('整行是一个 liveRegion 语义节点（异步错误要被播报）', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _host(const HintLine(hint: Hint('提交失败：网络不可用', HintKind.error))),
      );

      final node = tester.getSemantics(find.bySemanticsLabel('提交失败：网络不可用'));
      expect(
        node.flagsCollection.isLiveRegion,
        isTrue,
        reason: '提示是异步结果，不播报的话视障用户只会发现「点了发送没反应」',
      );
      handle.dispose();
    });
  });

  group('SectionTitle', () {
    testWidgets('不传 style 时用主题的 titleSmall', (tester) async {
      await tester.pumpWidget(_host(const SectionTitle('同步目录')));

      final context = tester.element(find.byType(SectionTitle));
      final text = tester.widget<Text>(find.text('同步目录'));
      expect(text.style, Theme.of(context).textTheme.titleSmall);
    });

    testWidgets('highlight: true 时用 labelLarge + 主色（设置页那种标题）', (tester) async {
      await tester.pumpWidget(_host(const SectionTitle('账号', highlight: true)));

      final context = tester.element(find.byType(SectionTitle));
      final theme = Theme.of(context);
      final text = tester.widget<Text>(find.text('账号'));

      expect(
        text.style!.fontSize,
        theme.textTheme.labelLarge!.fontSize,
        reason: '上提前设置页用 labelLarge，合并时不能丢掉这个差异',
      );
      expect(
        text.style!.color,
        theme.colorScheme.primary,
        reason: '设置页标题必须带主色，否则与卡片内容分不出层次',
      );
    });

    testWidgets('默认无色（工作详情页那种标题）', (tester) async {
      await tester.pumpWidget(_host(const SectionTitle('步骤')));

      final context = tester.element(find.byType(SectionTitle));
      final text = tester.widget<Text>(find.text('步骤'));
      expect(text.style, Theme.of(context).textTheme.titleSmall);
      expect(
        text.style!.color,
        isNot(Theme.of(context).colorScheme.primary),
        reason: '默认变体不该染主色（详情页会与状态色打架）',
      );
    });

    testWidgets('底部留 SpbSpacing.sm 间距（标题与内容不贴死）', (tester) async {
      await tester.pumpWidget(_host(const SectionTitle('步骤')));

      final padding = tester.widget<Padding>(
        find.descendant(
          of: find.byType(SectionTitle),
          matching: find.byType(Padding),
        ),
      );
      expect(padding.padding, const EdgeInsets.only(bottom: SpbSpacing.sm));
    });
  });

  group('EmptyState', () {
    testWidgets('渲染文案', (tester) async {
      await tester.pumpWidget(_host(const EmptyState(message: '还没有对话')));

      expect(find.text('还没有对话'), findsOneWidget);
    });

    testWidgets('icon 为 null 时不渲染图标（对话页的空提示刻意不带图标）', (tester) async {
      // ## 这个断言防的是什么
      //
      // 对话页的空提示出现在输入框正上方，加图标会让「引导输入」看起来像
      // 「页面出错」。若组件给 icon 一个非空默认值，那个页面就会悄悄多出一个
      // 图标——而它的测试只断言文案，抓不到。
      await tester.pumpWidget(_host(const EmptyState(message: '还没有对话')));

      expect(
        find.descendant(
          of: find.byType(EmptyState),
          matching: find.byType(Icon),
        ),
        findsNothing,
      );
    });

    testWidgets('icon 非空时渲染图标', (tester) async {
      await tester.pumpWidget(
        _host(
          const EmptyState(message: '还没有对话', icon: Icons.chat_bubble_outline),
        ),
      );

      expect(find.byIcon(Icons.chat_bubble_outline), findsOneWidget);
    });

    testWidgets('图标画在品牌渐变圆球里（空状态插画位）', (tester) async {
      await tester.pumpWidget(
        _host(const EmptyState(message: 'x', icon: Icons.inbox)),
      );

      expect(
        find.byType(SpbGradientOrb),
        findsOneWidget,
        reason: '空状态不再是一个裸灰色图标',
      );
      final scheme = Theme.of(tester.element(find.byType(EmptyState)))
          .colorScheme;
      final icon = tester.widget<Icon>(find.byIcon(Icons.inbox));
      expect(
        icon.color,
        scheme.onPrimary,
        reason: '图标画在渐变球上，要用 onPrimary 才读得清',
      );
    });

    testWidgets('长文案居中换行（不溢出）', (tester) async {
      const long = '这是一段相当长的空状态提示文案，需要换行显示而不能溢出屏幕边界';
      await tester.pumpWidget(_host(const EmptyState(message: long)));

      final text = tester.widget<Text>(find.text(long));
      expect(text.textAlign, TextAlign.center);
      expect(tester.takeException(), isNull);
    });

    testWidgets('不传 action 时不渲染任何按钮（既有 golden 逐像素不变）', (tester) async {
      await tester.pumpWidget(
        _host(const EmptyState(message: '还没有对话', icon: Icons.inbox)),
      );

      expect(
        find.descendant(
          of: find.byType(EmptyState),
          matching: find.byType(ButtonStyleButton),
        ),
        findsNothing,
      );
    });

    testWidgets('传 action 时渲染在文案下方，点击触发回调', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        _host(
          EmptyState(
            message: '还没有对话',
            icon: Icons.inbox,
            action: FilledButton.tonal(
              onPressed: () => taps++,
              child: const Text('新建对话'),
            ),
          ),
        ),
      );

      expect(find.text('新建对话'), findsOneWidget);
      expect(
        tester.getRect(find.text('新建对话')).top,
        greaterThan(tester.getRect(find.text('还没有对话')).bottom),
        reason: 'CTA 必须在文案下方',
      );

      await tester.tap(find.text('新建对话'));
      expect(taps, 1);
    });
  });

  group('SpbLetterAvatar', () {
    test('空名/全空白回退 ?，否则取 trim 后的首字符', () {
      expect(SpbLetterAvatar.initialOf(''), '?');
      expect(SpbLetterAvatar.initialOf('   '), '?');
      expect(SpbLetterAvatar.initialOf('项目 A'), '项');
      expect(SpbLetterAvatar.initialOf('  party'), 'p');
    });

    test('同名取到同一个桶（结果只依赖名称，不依赖运行期哈希种子）', () {
      expect(
        SpbLetterAvatar.stableBucket('项目 A', 3),
        SpbLetterAvatar.stableBucket('项目 A', 3),
      );
      // 同一名字在所有主题/所有端上必须同色，故不得返回负数或越界。
      for (final name in ['', 'a', '项目 A', '很长很长的对话标题名称']) {
        final bucket = SpbLetterAvatar.stableBucket(name, 3);
        expect(bucket, inInclusiveRange(0, 2));
      }
    });

    testWidgets('显示名称首字符，且颜色只取 scheme 容器角色（不新增硬编码色值）', (tester) async {
      await tester.pumpWidget(_host(const SpbLetterAvatar(name: '项目 A')));

      expect(find.text('项'), findsOneWidget);

      final scheme = Theme.of(tester.element(find.byType(SpbLetterAvatar)))
          .colorScheme;
      final container = tester.widget<Container>(
        find.descendant(
          of: find.byType(SpbLetterAvatar),
          matching: find.byType(Container),
        ),
      );
      final background = (container.decoration! as BoxDecoration).color;
      final letter = tester.widget<Text>(find.text('项'));
      final palette = <Color, Color>{
        scheme.primaryContainer: scheme.onPrimaryContainer,
        scheme.secondaryContainer: scheme.onSecondaryContainer,
        scheme.tertiaryContainer: scheme.onTertiaryContainer,
      };
      expect(
        palette.containsKey(background),
        isTrue,
        reason: '头像底色必须是三组容器角色之一，不得是硬编码色值',
      );
      expect(
        letter.style?.color,
        palette[background],
        reason: '前景必须用同一容器角色对应的 on*Container',
      );
      expect((container.decoration! as BoxDecoration).shape, BoxShape.circle);
    });

    testWidgets('语义标签是名称本身（不朗读内部字符）', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_host(const SpbLetterAvatar(name: '项目 A')));

      expect(find.bySemanticsLabel('项目 A'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('大字号下不溢出（FittedBox 兜底）', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(3)),
            child: Scaffold(body: SpbLetterAvatar(name: '项目 A')),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('项'), findsOneWidget);
    });
  });

  group('SpbHaptics', () {
    tearDown(() => SpbHaptics.debugSink = null);

    /// 按指定平台主题起一个按钮，点一下就把 [fire] 传的 context 交给触感入口。
    Future<void> fire(
      WidgetTester tester, {
      required TargetPlatform platform,
      required void Function(BuildContext context) action,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(platform),
          home: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => action(context),
                child: const Text('fire'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('fire'));
    }

    testWidgets('桌面主题：三种触感一律不触发（桌面端没有震动马达）', (tester) async {
      final fired = <SpbHapticKind>[];
      SpbHaptics.debugSink = fired.add;

      for (final platform in [
        TargetPlatform.linux,
        TargetPlatform.windows,
        TargetPlatform.macOS,
      ]) {
        await fire(
          tester,
          platform: platform,
          action: (context) {
            SpbHaptics.selectionClick(context);
            SpbHaptics.lightImpact(context);
            SpbHaptics.mediumImpact(context);
          },
        );
      }

      expect(fired, isEmpty, reason: '桌面端调用点不用各自判平台，入口直接静默');
    });

    testWidgets('移动主题：三种触感各触发一次且类型正确', (tester) async {
      final fired = <SpbHapticKind>[];
      SpbHaptics.debugSink = fired.add;

      await fire(
        tester,
        platform: TargetPlatform.android,
        action: (context) {
          SpbHaptics.selectionClick(context);
          SpbHaptics.lightImpact(context);
          SpbHaptics.mediumImpact(context);
        },
      );

      expect(fired, [
        SpbHapticKind.selectionClick,
        SpbHapticKind.lightImpact,
        SpbHapticKind.mediumImpact,
      ]);
    });
  });

  /// 「技术详情」折叠按钮的触控目标（#129）。
  ///
  /// ## 修复前的实测
  ///
  /// `minimumSize: Size(0, SpbSpacing.lg)` + `padding: EdgeInsets.zero` +
  /// `tapTargetSize: shrinkWrap` 三者叠加后，真实命中区只有 56×21dp（1.0 字号）。
  /// 同一个 Banner 里的「重试」按钮早就按端分档了，这个折叠按钮漏了。
  ///
  /// ## 为什么量的是 `TextButton` 自己的尺寸
  ///
  /// 命中区必须落在**接收点击的组件**上。外面套一个大盒子看着够大，但盒子
  /// 不参与 hit testing，点上去什么也不会发生——这类「假达标」只有 `tapAt`
  /// 能抓出来，所以下面还有一条边缘点击用例。
  group('触控目标（#129）', () {
    const detail = 'transport: upstream 429';

    Future<Size> detailButtonSize(WidgetTester tester, ThemeData theme) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: const Scaffold(
            body: Center(
              child: ErrorBanner(message: '本轮失败', detail: detail),
            ),
          ),
        ),
      );
      // `MaterialApp` 用 `AnimatedTheme` 过渡主题：pump 一次拿到的还是上一个
      // 主题的值（连续切换移动/桌面时会把两档测成同一档）。
      await tester.pumpAndSettle();
      return tester.getSize(find.widgetWithText(TextButton, '技术详情'));
    }

    testWidgets('技术详情按钮移动端命中区 ≥48dp，桌面端保持紧凑', (tester) async {
      final mobile = await detailButtonSize(tester, SpbTheme.light());
      expect(mobile.width, greaterThanOrEqualTo(48));
      expect(mobile.height, greaterThanOrEqualTo(48));

      final desktop = await detailButtonSize(
        tester,
        SpbTheme.lightFor(TargetPlatform.linux),
      );
      expect(desktop.height, lessThan(48), reason: '桌面端鼠标操作，保持紧凑（与「重试」按钮同一分支）');
    });

    testWidgets('命中区上缘（文字之外）点击也能展开技术详情', (tester) async {
      await detailButtonSize(tester, SpbTheme.light());
      final rect = tester.getRect(find.widgetWithText(TextButton, '技术详情'));

      await tester.tapAt(Offset(rect.center.dx, rect.top + 2));
      await tester.pump();

      expect(find.text(detail), findsOneWidget, reason: '扩展出来的命中区必须真的能点');
      expect(find.text('收起技术详情'), findsOneWidget);
    });
  });

  group('ErrorState', () {
    testWidgets('渲染消息与重试按钮', (tester) async {
      var retried = 0;
      await tester.pumpWidget(
        _host(ErrorState(message: '加载失败', onRetry: () => retried++)),
      );

      expect(find.text('加载失败'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);

      await tester.tap(find.text('重试'));
      expect(retried, 1);
    });

    testWidgets('onRetry 为 null 时不渲染按钮（不可重试的错误不该给按钮）', (tester) async {
      // 有些错误不可重试（参数非法、权限不足）。渲染一个按了也没用的「重试」
      // 比不渲染更糟——用户会反复点它。
      await tester.pumpWidget(_host(const ErrorState(message: '权限不足')));

      expect(find.text('权限不足'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(ErrorState),
          matching: find.byType(FilledButton),
        ),
        findsNothing,
      );
    });

    testWidgets('图标用 error 色（与 EmptyState 的弱化色区分开）', (tester) async {
      await tester.pumpWidget(_host(const ErrorState(message: 'x')));

      final scheme = Theme.of(tester.element(find.byType(ErrorState)))
          .colorScheme;
      final icon = tester.widget<Icon>(find.byIcon(Icons.error_outline));
      expect(icon.color, scheme.error);
    });

    testWidgets('retryLabel 可定制', (tester) async {
      await tester.pumpWidget(
        _host(ErrorState(message: 'x', onRetry: () {}, retryLabel: '重新加载')),
      );

      expect(find.text('重新加载'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
    });

    testWidgets('与 ErrorBanner 的差别：整页居中而非内联卡片', (tester) async {
      // 两者都是「错误」，但排版必须不同——Banner 是嵌在别的布局里的一块
      // 底色，State 是占据整页的居中块。混用会让「局部错误」把整页顶掉。
      await tester.pumpWidget(_host(const ErrorState(message: 'x')));

      expect(
        find.descendant(
          of: find.byType(ErrorState),
          matching: find.byType(Center),
        ),
        findsAtLeastNWidgets(1),
      );
      expect(
        find.descendant(
          of: find.byType(ErrorState),
          matching: find.byType(ErrorBanner),
        ),
        findsNothing,
      );
    });
  });

  /// 整页状态面的约束矩阵（#126）。
  ///
  /// ## 为什么必须用 2.0 倍字号 + 320dp
  ///
  /// 决定**不** clamp 系统字号，320dp 又是当前最小的常见手机宽度。
  /// 修复前实测：`ErrorState` 在这些条件下溢出 191dp、`EmptyState` 溢出 127dp，
  /// 而当时的测试全绿——因为没有任何一条用例同时设过窄屏与大字号。
  group('状态面的约束与滚动（#126）', () {
    /// 一百来字的真实错误文案（`SpbError.message` 的典型长度，含 URL）。
    const longMessage =
        '连接服务器失败（https://dever.example.com/pba/chat/groups）：'
        'connection timed out after 12s。请检查网络后重试；'
        '如果仍然失败，请联系管理员并提供上面这行完整提示，以便定位是网络、'
        '网关还是服务端的问题。';

    /// 以指定逻辑尺寸 + 系统字号渲染。尺寸与字号都按真实宿主的方式注入
    /// （`platformDispatcher` → `MaterialApp` 派生 `MediaQuery`）。
    Future<void> pumpSized(
      WidgetTester tester,
      Widget child, {
      Size size = const Size(320, 640),
      double textScale = 2.0,
    }) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      tester.binding.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(
        tester.binding.platformDispatcher.clearTextScaleFactorTestValue,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.light(),
          home: Scaffold(body: child),
        ),
      );
    }

    testWidgets('ErrorState 320×640 @2.0：长文案不溢出，可滚到重试按钮并点击', (tester) async {
      var retried = 0;
      await pumpSized(
        tester,
        ErrorState(
          key: const ValueKey('probe-error-state'),
          message: longMessage,
          onRetry: () => retried++,
          retryKey: const ValueKey('probe-retry'),
        ),
      );

      // 溢出在测试里是硬失败：有 RenderFlex overflow 就会在这里抛。
      expect(tester.takeException(), isNull);
      expect(find.text(longMessage), findsOneWidget);

      // 只断言「不抛异常」不够：按钮必须真的可达、可点。
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('probe-retry')),
        120,
      );
      await tester.tap(find.byKey(const ValueKey('probe-retry')));
      expect(retried, 1);
    });

    testWidgets('EmptyState 320×640 @2.0：长文案不溢出，原文完整可见', (tester) async {
      await pumpSized(
        tester,
        const EmptyState(message: longMessage, icon: Icons.chat_bubble_outline),
      );

      expect(tester.takeException(), isNull);
      final text = tester.widget<Text>(find.text(longMessage));
      expect(text.maxLines, isNull, reason: '空态文案不截断');
    });

    testWidgets('320×640 @1.0：长文案与短文案都不溢出（字号不是唯一变量）', (tester) async {
      for (final message in [longMessage, '还没有对话']) {
        await pumpSized(
          tester,
          EmptyState(message: message, icon: Icons.inbox),
          textScale: 1.0,
        );
        expect(tester.takeException(), isNull, reason: message);
      }
    });

    testWidgets('375×812 与桌面 720×600 不回归', (tester) async {
      await pumpSized(
        tester,
        const ErrorState(message: longMessage, retryLabel: '重试'),
        size: const Size(375, 812),
      );
      expect(tester.takeException(), isNull);

      await pumpSized(
        tester,
        const EmptyState(message: longMessage),
        size: const Size(720, 600),
        textScale: 1.0,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('有界高度下短文案仍垂直居中', (tester) async {
      await pumpSized(
        tester,
        const EmptyState(message: '还没有对话'),
        textScale: 1.0,
      );

      final center = tester.getCenter(find.text('还没有对话'));
      expect(center.dy, closeTo(320, 1), reason: '短内容应居中而不是贴顶');
    });

    testWidgets('嵌在 ListView 里（无界高度）不产生无限尺寸异常，按内容自然布局', (tester) async {
      // GroupListPage 就是这样用的：空列表也要能下拉刷新。
      await pumpSized(
        tester,
        ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            EmptyState(message: '还没有对话', icon: Icons.chat_bubble_outline),
          ],
        ),
        textScale: 1.0,
      );

      expect(tester.takeException(), isNull);
      final size = tester.getSize(find.byType(EmptyState));
      expect(
        size.height,
        lessThan(320),
        reason: '无界高度下不应拿 minHeight = infinity 去撑满',
      );
    });
  });

  group('HighlightedText', () {
    /// 取渲染后的富文本 spans。
    List<TextSpan> spansOf(WidgetTester tester) {
      final rich = tester.widget<Text>(find.byType(Text));
      return (rich.textSpan! as TextSpan).children!.cast<TextSpan>();
    }

    /// 高亮样式（测试用它区分「命中」与「普通」span）。
    ///
    /// 必须显式传：`highlightStyle` 为 null 时组件退化为 `style`，此时
    /// 「高亮」在渲染上不可见——组件的行为是对的，但断言无从区分。
    const highlight = TextStyle(backgroundColor: Color(0xFF00FF00));

    testWidgets('高亮全部命中处（不止第一处）', (tester) async {
      await tester.pumpWidget(
        _host(
          const HighlightedText(
            text: 'todo 与 TODO',
            query: 'todo',
            highlightStyle: highlight,
          ),
        ),
      );

      final spans = spansOf(tester);
      final highlighted = spans.where((s) => s.style?.backgroundColor != null);
      expect(highlighted, hasLength(2));
      expect(highlighted.map((s) => s.text), ['todo', 'TODO']);
    });

    testWidgets('保留原文大小写（不高亮成小写）', (tester) async {
      await tester.pumpWidget(
        _host(
          const HighlightedText(
            text: 'ERROR',
            query: 'error',
            highlightStyle: highlight,
          ),
        ),
      );

      final highlighted = spansOf(tester)
          .where((s) => s.style?.backgroundColor != null);
      expect(highlighted.single.text, 'ERROR');
    });

    testWidgets('查询词为空 → 退化为普通 Text（不高亮、无 RichText）', (tester) async {
      await tester.pumpWidget(
        _host(const HighlightedText(text: '普通文本', query: '')),
      );

      final rich = tester.widget<Text>(find.byType(Text));
      expect(rich.textSpan, isNull, reason: '空查询不该构造 spans');
      expect(find.text('普通文本'), findsOneWidget);
    });

    testWidgets('文本为空 → 退化为普通 Text', (tester) async {
      await tester.pumpWidget(
        _host(const HighlightedText(text: '', query: 'x')),
      );

      expect(tester.widget<Text>(find.byType(Text)).textSpan, isNull);
    });

    testWidgets('无命中 → 单个未高亮 span，文本完整', (tester) async {
      await tester.pumpWidget(
        _host(const HighlightedText(text: 'hello', query: 'zzz')),
      );

      final spans = spansOf(tester);
      expect(spans, hasLength(1));
      expect(spans.single.text, 'hello');
      expect(spans.single.style?.backgroundColor, isNull);
    });

    testWidgets('含正则元字符的查询不抛异常（字面量匹配）', (tester) async {
      await tester.pumpWidget(
        _host(
          const HighlightedText(
            text: 'a ( b',
            query: '(',
            highlightStyle: highlight,
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      final highlighted = spansOf(tester)
          .where((s) => s.style?.backgroundColor != null);
      expect(highlighted.single.text, '(');
    });

    testWidgets('toLowerCase 长度不变（切片下标可直接互用的前提）', (tester) async {
      // `HighlightedText` 用小写匹配的结果去切**原文**片段（保留原大小写），
      // 这依赖 Dart 的 `toLowerCase` 用简单大小写映射、长度不变。
      // 若某次 Dart 升级改成完整映射（如 `İ` → `i̇`），这里会失败并指向该假设。
      for (final s in ['İstanbul', 'ẞ', '中文ABC']) {
        expect(s.toLowerCase().length, s.length, reason: '前提：长度不变');
      }
    });

    testWidgets('非 ASCII 大小写字符也保留原文', (tester) async {
      await tester.pumpWidget(
        _host(
          const HighlightedText(
            text: 'İstanbul 之行',
            query: 'stanbul',
            highlightStyle: highlight,
          ),
        ),
      );

      final joined = spansOf(tester).map((s) => s.text).join();
      expect(joined, 'İstanbul 之行', reason: '切片不能错位或丢字');
      final highlighted = spansOf(tester)
          .where((s) => s.style?.backgroundColor != null);
      expect(highlighted.single.text, 'stanbul');
    });

    testWidgets('命中在开头与结尾时文本完整无丢字', (tester) async {
      await tester.pumpWidget(
        _host(const HighlightedText(text: 'ab cd ab', query: 'ab')),
      );

      final joined = spansOf(tester).map((s) => s.text).join();
      expect(joined, 'ab cd ab');
    });
  });

  group('SpbLogo', () {
    test('品牌主色等于色彩真源的 primary', () {
      // logo 底色不再是旧蓝 #1a5cd7，而是 webapp 的 `--primary`。真源改色时
      // 这里会红，提示重跑 tools/gen_brand_assets.py 换掉 48 个图标。
      expect(SpbLogo.brandPrimary, SpbWebappPalette.light.primary);
    });

    testWidgets('按传入尺寸渲染，且资源路径带包前缀', (tester) async {
      await tester.pumpWidget(_host(const SpbLogo(size: 48)));

      final image = tester.widget<Image>(
        find.descendant(of: find.byType(SpbLogo), matching: find.byType(Image)),
      );
      expect(image.width, 48);
      expect(image.height, 48);
      expect(
        (image.image as AssetImage).assetName,
        'packages/spb_ui/assets/brand/logo.png',
        reason: '包内资源必须带 packages/<pkg>/ 前缀，否则运行时找不到',
      );
    });

    testWidgets('装饰性：不进入语义树（旁边已有标题文案）', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_host(const SpbLogo(size: 48)));

      expect(
        find.descendant(
          of: find.byType(SpbLogo),
          matching: find.bySemanticsLabel(RegExp('.')),
        ),
        findsNothing,
        reason: '纯装饰标志不该被屏幕阅读器念出来',
      );
      handle.dispose();
    });

    testWidgets('大图用 md 圆角、小图用 sm 圆角', (tester) async {
      await tester.pumpWidget(_host(const SpbLogo(size: 64)));
      final big = tester.widget<ClipRRect>(find.byType(ClipRRect).first);
      expect(big.borderRadius, SpbRadius.cardAll);

      await tester.pumpWidget(_host(const SpbLogo(size: 16)));
      final small = tester.widget<ClipRRect>(find.byType(ClipRRect).first);
      expect(
        small.borderRadius,
        const BorderRadius.all(Radius.circular(SpbRadius.sm)),
      );
    });
  });

  group('SpbContentFrame', () {
    /// 在给定画布宽度下量出内容实际宽度。
    Future<double> contentWidth(WidgetTester tester, double viewport) async {
      tester.view.physicalSize = Size(viewport, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(
          SpbContentFrame(
            child: Container(key: const ValueKey('frame-child'), height: 10),
          ),
        ),
      );
      return tester.getSize(find.byKey(const ValueKey('frame-child'))).width;
    }

    testWidgets('紧凑 / 中档原样返回：一个像素都不改', (tester) async {
      expect(await contentWidth(tester, SpbBreakpoints.compact - 1), 719);
      expect(await contentWidth(tester, SpbBreakpoints.compact), 720);
      expect(await contentWidth(tester, SpbBreakpoints.expanded - 1), 1399);
    });

    testWidgets('展开档把内容收进 840 并水平居中', (tester) async {
      final width = await contentWidth(tester, 1600);
      expect(width, SpbContentFrame.readingMaxWidth);
      final left = tester.getTopLeft(find.byKey(const ValueKey('frame-child')));
      expect(left.dx, (1600 - SpbContentFrame.readingMaxWidth) / 2);
    });

    testWidgets('maxWidth 可覆盖，且窄于它时不放大', (tester) async {
      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(
          SpbContentFrame(
            maxWidth: 600,
            child: Container(key: const ValueKey('frame-child'), height: 10),
          ),
        ),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('frame-child'))).width,
        600,
      );
    });
  });

  group('SpbSurface 表面层级', () {
    BoxDecoration decorationOf(WidgetTester tester) =>
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: find.byType(SpbSurface),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;

    testWidgets('card：底色 + 阴影、无描边', (tester) async {
      await tester.pumpWidget(
        _host(const SpbSurface(child: SizedBox(width: 10, height: 10))),
      );
      final scheme = Theme.of(tester.element(find.byType(SpbSurface)))
          .colorScheme;
      final decoration = decorationOf(tester);
      expect(decoration.color, scheme.surfaceContainerLow);
      expect(decoration.boxShadow, isNotEmpty);
      expect(decoration.border, isNull);
    });

    testWidgets('nested：描边、无阴影（嵌套层不能再用阴影）', (tester) async {
      await tester.pumpWidget(
        _host(
          const SpbSurface(
            level: SpbSurfaceLevel.nested,
            child: SizedBox(width: 10, height: 10),
          ),
        ),
      );
      final scheme = Theme.of(tester.element(find.byType(SpbSurface)))
          .colorScheme;
      final decoration = decorationOf(tester);
      // 装饰性描边走 SpbLine.hairline（0.5 alpha，§6.121）：不透明是亮边。
      final line = SpbLine.hairline(scheme);
      expect(decoration.color, scheme.surfaceContainer);
      expect(decoration.boxShadow, isEmpty);
      expect(decoration.border, Border.fromBorderSide(BorderSide(color: line)));
    });

    testWidgets('overlay：高一层底色 + 高阴影', (tester) async {
      await tester.pumpWidget(
        _host(
          const SpbSurface(
            level: SpbSurfaceLevel.overlay,
            child: SizedBox(width: 10, height: 10),
          ),
        ),
      );
      final scheme = Theme.of(tester.element(find.byType(SpbSurface)))
          .colorScheme;
      final decoration = decorationOf(tester);
      expect(decoration.color, scheme.surfaceContainerHigh);
      expect(decoration.boxShadow, isNotEmpty);
      expect(decoration.border, isNull);
    });

    testWidgets('可点卡片桌面端悬停抬升一层（low → mid）', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.linux),
          home: Scaffold(
            body: Center(
              child: SpbSurface(
                onTap: () {},
                child: const SizedBox(width: 120, height: 60),
              ),
            ),
          ),
        ),
      );
      final scheme = Theme.of(tester.element(find.byType(SpbSurface)))
          .colorScheme;
      final pressable = find.byType(SpbSurface);

      expect(
        decorationOf(tester).boxShadow,
        SpbElevation.low(scheme),
        reason: '静止态是卡片档（low）',
      );

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(pressable));
      await mouse.moveTo(tester.getCenter(pressable));
      await tester.pumpAndSettle();
      expect(
        decorationOf(tester).boxShadow,
        SpbElevation.mid(scheme),
        reason: '悬停抬升一层：卡片从页面上浮起，而不是只换底色',
      );

      await mouse.moveTo(const Offset(0, 0));
      await tester.pumpAndSettle();
      expect(decorationOf(tester).boxShadow, SpbElevation.low(scheme));
      await mouse.removePointer();
    });

    testWidgets('不可点卡片与移动端不抬升（不白付一次阴影过渡）', (tester) async {
      // 不可点：没有 MouseRegion，悬停无从发生。
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.linux),
          home: const Scaffold(
            body: Center(
              child: SpbSurface(child: SizedBox(width: 120, height: 60)),
            ),
          ),
        ),
      );
      expect(
        find.descendant(
          of: find.byType(SpbSurface),
          matching: find.byType(MouseRegion),
        ),
        findsNothing,
        reason: '不可点卡片没有悬停态，不该多包一层 MouseRegion',
      );

      // 移动端：可点也不抬升（没有鼠标悬停这一态）。
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.android),
          home: Scaffold(
            body: Center(
              child: SpbSurface(
                onTap: () {},
                child: const SizedBox(width: 120, height: 60),
              ),
            ),
          ),
        ),
      );
      final scheme = Theme.of(tester.element(find.byType(SpbSurface)))
          .colorScheme;
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(
        location: tester.getCenter(find.byType(SpbSurface)),
      );
      await mouse.moveTo(tester.getCenter(find.byType(SpbSurface)));
      await tester.pumpAndSettle();
      expect(decorationOf(tester).boxShadow, SpbElevation.low(scheme));
      await mouse.removePointer();
    });

    testWidgets('SpbElevation 双层阴影：接触 + 环境，深色 alpha 更高', (tester) async {
      final light = SpbTheme.light().colorScheme;
      final dark = SpbTheme.dark().colorScheme;
      final lowLight = SpbElevation.low(light);
      final lowDark = SpbElevation.low(dark);

      expect(lowLight, hasLength(2), reason: '接触阴影 + 环境阴影两层');
      expect(
        lowLight.last.blurRadius,
        greaterThan(lowLight.first.blurRadius),
        reason: '环境阴影比接触阴影扩散得更远',
      );
      expect(
        lowLight.last.offset.dy,
        greaterThan(lowLight.first.offset.dy),
        reason: '环境阴影落得更低',
      );
      for (var i = 0; i < lowLight.length; i++) {
        expect(
          lowDark[i].color.a,
          greaterThan(lowLight[i].color.a),
          reason: '深色底上同值阴影几乎不可见（黑叠黑）',
        );
      }
      expect(
        SpbElevation.high(light).last.blurRadius,
        greaterThan(lowLight.last.blurRadius),
        reason: '浮层比卡片扩散更远',
      );
    });
  });

  group('spbOverlayAnimationStyle', () {
    testWidgets('默认：时长收到 fast、曲线 standard', (tester) async {
      late AnimationStyle style;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              style = spbOverlayAnimationStyle(context);
              return const SizedBox();
            },
          ),
        ),
      );
      expect(
        style.duration,
        SpbDuration.fast,
        reason: '框架默认 300ms 是 fast 的两倍（弹菜单会「拖」）',
      );
      expect(style.reverseDuration, SpbDuration.fast);
      expect(style.curve, SpbCurves.standard, reason: '框架默认 Curves.linear');
    });

    testWidgets('减少动效：noAnimation（归零，不是缩短）', (tester) async {
      late AnimationStyle style;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Builder(
              builder: (context) {
                style = spbOverlayAnimationStyle(context);
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      expect(style, AnimationStyle.noAnimation);
    });
  });

  group('spbSheetAnimationStyle', () {
    testWidgets('默认：时长收到 fast、曲线 standard', (tester) async {
      late AnimationStyle style;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              style = spbSheetAnimationStyle(context);
              return const SizedBox();
            },
          ),
        ),
      );
      expect(
        style.duration,
        SpbDuration.fast,
        reason: '框架默认进入 250ms / 退出 200ms，比本仓节奏慢',
      );
      expect(style.reverseDuration, SpbDuration.fast);
      expect(style.curve, SpbCurves.standard);
    });

    testWidgets('减少动效：noAnimation（归零，不是缩短）', (tester) async {
      late AnimationStyle style;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Builder(
              builder: (context) {
                style = spbSheetAnimationStyle(context);
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      expect(style, AnimationStyle.noAnimation);
    });
  });

  group('动效组件', () {
    testWidgets('SpbEntranceFade 首项原样返回（不包动画）', (tester) async {
      await tester.pumpWidget(
        _host(const SpbEntranceFade(index: 0, child: Text('首项'))),
      );
      expect(find.byType(TweenAnimationBuilder<double>), findsNothing);
      expect(find.text('首项'), findsOneWidget);
    });

    testWidgets('SpbEntranceFade 后续项淡入并在令牌时长内收敛', (tester) async {
      await tester.pumpWidget(
        _host(const SpbEntranceFade(index: 3, child: Text('第三项'))),
      );
      expect(find.byType(TweenAnimationBuilder<double>), findsOneWidget);

      await tester.pump();
      final opacity = tester.widget<Opacity>(find.byType(Opacity).first);
      expect(opacity.opacity, lessThan(1.0), reason: '第一帧还在淡入中（错峰区间起点）');

      await tester.pumpAndSettle();
      expect(tester.widget<Opacity>(find.byType(Opacity).first).opacity, 1.0);
    });

    testWidgets('SpbEntranceFade 减少动效 → 原样返回 child', (tester) async {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: _host(const SpbEntranceFade(index: 3, child: Text('静态'))),
        ),
      );
      expect(find.byType(TweenAnimationBuilder<double>), findsNothing);
      expect(find.text('静态'), findsOneWidget);
    });

    testWidgets('SpbShimmer 降档时不创建 controller（pumpAndSettle 能收敛）', (
      tester,
    ) async {
      final phases = <double>[];
      await tester.pumpWidget(
        SpbMotionTierScope(
          tier: SpbMotionTier.reduced,
          child: _host(
            SpbShimmer(
              builder: (context, t) {
                phases.add(t);
                return const SizedBox(width: 10, height: 10);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(phases, isNotEmpty);
      expect(phases.every((t) => t == 0), isTrue, reason: '降档时直接给 t=0，不调度任何帧');
    });

    testWidgets('SpbShimmer 全量档位下往复脉动', (tester) async {
      await tester.pumpWidget(
        _host(
          SpbShimmer(
            builder: (context, t) =>
                SizedBox(key: ValueKey('shimmer-$t'), width: 10, height: 10),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(SpbDuration.pulse ~/ 4);
      // 四分之一周期后相位应离开 0（往复插值到中间）。
      final keys = tester
          .widgetList<SizedBox>(find.byType(SizedBox))
          .map((w) => w.key)
          .whereType<ValueKey<String>>()
          .where((k) => k.value.startsWith('shimmer-'))
          .map((k) => k.value)
          .toList();
      expect(keys, isNotEmpty);
      expect(keys.first, isNot('shimmer-0.0'));
    });

    testWidgets('桌面端 hover 加一圈淡 primary 边，移动端不加', (tester) async {
      Future<BoxDecoration> hoverDecoration(TargetPlatform platform) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: SpbTheme.lightFor(platform),
            home: Scaffold(
              body: SpbPressable(onTap: () {}, child: const Text('悬停')),
            ),
          ),
        );
        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await gesture.addPointer(location: tester.getCenter(find.text('悬停')));
        await tester.pumpAndSettle();
        final decoration =
            tester
                    .widget<AnimatedContainer>(
                      find.descendant(
                        of: find.byType(SpbPressable),
                        matching: find.byType(AnimatedContainer),
                      ),
                    )
                    .decoration
                as BoxDecoration;
        await gesture.removePointer();
        return decoration;
      }

      final desktop = await hoverDecoration(TargetPlatform.linux);
      expect(
        desktop.border,
        isNotNull,
        reason: '桌面端悬停要有一圈淡 primary 边（回答「鼠标在哪个可点块上」）',
      );

      final mobile = await hoverDecoration(TargetPlatform.android);
      expect(mobile.border, isNull, reason: '移动端没有悬停，不该白算一个 Border');
    });

    testWidgets('桌面端 hover 抬升一层阴影，按下落回平面', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.linux),
          home: Scaffold(
            body: Center(
              child: SpbPressable(onTap: () {}, child: const Text('抬升')),
            ),
          ),
        ),
      );
      final pressable = find.byType(SpbPressable);
      BoxDecoration decoration() =>
          tester
                  .widget<AnimatedContainer>(
                    find.descendant(
                      of: pressable,
                      matching: find.byType(AnimatedContainer),
                    ),
                  )
                  .decoration!
              as BoxDecoration;

      expect(
        decoration().boxShadow,
        isNull,
        reason: '静止态不画阴影（叠在 SpbSurface 的卡片阴影上会变两层投影）',
      );

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(pressable));
      await mouse.moveTo(tester.getCenter(pressable));
      await tester.pumpAndSettle();
      final scheme = Theme.of(tester.element(pressable)).colorScheme;
      expect(
        decoration().boxShadow,
        SpbElevation.low(scheme),
        reason: '悬停时抬升一层（回答「鼠标在哪个可点块上」，且是抬升不是换色）',
      );

      final press = await tester.startGesture(tester.getCenter(pressable));
      await tester.pump();
      expect(decoration().boxShadow, isNull, reason: '按下时落回平面（已经按到底）');
      await press.up();
      await mouse.removePointer();
    });

    testWidgets('移动端 hover 不抬升阴影（没有鼠标悬停，不白算 saveLayer）', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.android),
          home: Scaffold(
            body: Center(
              child: SpbPressable(onTap: () {}, child: const Text('抬升')),
            ),
          ),
        ),
      );
      final pressable = find.byType(SpbPressable);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(pressable));
      await mouse.moveTo(tester.getCenter(pressable));
      await tester.pumpAndSettle();
      final decoration =
          tester
                  .widget<AnimatedContainer>(
                    find.descendant(
                      of: pressable,
                      matching: find.byType(AnimatedContainer),
                    ),
                  )
                  .decoration!
              as BoxDecoration;
      expect(decoration.boxShadow, isNull, reason: '移动端不付阴影的绘制成本');
      await mouse.removePointer();
    });

    testWidgets('SpbPressable 按下时弹簧缩小且不抢 tap', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        _host(SpbPressable(onTap: () => taps++, child: const Text('按我'))),
      );

      final gesture = await tester.startGesture(
        tester.getCenter(find.text('按我')),
      );
      // 弹簧从当前值（1.0）起步，推一帧才看出缩小（不是一帧到位）。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        tester
            .widget<ScaleTransition>(
              find.descendant(
                of: find.byType(SpbSpringScale),
                matching: find.byType(ScaleTransition),
              ),
            )
            .scale
            .value,
        lessThan(1.0),
        reason: '按下态应有轻微缩小（弹簧驱动、合成层，不触发布局）',
      );

      await gesture.up();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ScaleTransition>(
              find.descendant(
                of: find.byType(SpbSpringScale),
                matching: find.byType(ScaleTransition),
              ),
            )
            .scale
            .value,
        closeTo(1.0, 1e-6),
      );
      expect(taps, 1, reason: '按下态用 Listener 驱动，不能抢掉 InkWell 的 tap');
    });
  });

  group('SpbSpringScale', () {
    double scaleOf(WidgetTester tester) => tester
        .widget<ScaleTransition>(
          find.descendant(
            of: find.byType(SpbSpringScale),
            matching: find.byType(ScaleTransition),
          ),
        )
        .scale
        .value;

    Future<ValueNotifier<double>> pumpSpring(
      WidgetTester tester, {
      double initial = 1,
      bool disableAnimations = false,
    }) async {
      final target = ValueNotifier<double>(initial);
      addTearDown(target.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: Scaffold(
              body: Center(
                child: ValueListenableBuilder<double>(
                  valueListenable: target,
                  builder: (_, value, _) => SpbSpringScale(
                    scale: value,
                    child: const SizedBox(width: 40, height: 40),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      return target;
    }

    testWidgets('目标变化按弹簧逐帧推进（不是一帧到位）', (tester) async {
      final target = await pumpSpring(tester);
      target.value = 0.5;
      await tester.pump();
      expect(scaleOf(tester), closeTo(1.0, 1e-6), reason: '首帧从当前值起步');
      await tester.pump(const Duration(milliseconds: 50));
      final mid = scaleOf(tester);
      expect(mid, lessThan(1.0));
      expect(mid, greaterThan(0.5), reason: '弹簧中间帧不应一步到位');
      await tester.pumpAndSettle();
      expect(scaleOf(tester), closeTo(0.5, 1e-3));
    });

    testWidgets('飞行中改目标：从当前值与速度续走（不跳回起点）', (tester) async {
      final target = await pumpSpring(tester);
      target.value = 0.5;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      final before = scaleOf(tester);
      expect(before, lessThan(1.0));

      // 中途改成 1.0：当前值必须连续（不能先弹回 1.0 再重开）。
      target.value = 1.0;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      final after = scaleOf(tester);
      expect(
        (after - before).abs(),
        lessThan(0.05),
        reason: '换目标时当前值不跳变（AnimatedScale 会先停一下）',
      );
      expect(after, lessThan(0.95), reason: '不应直接跳到目标 1.0');

      await tester.pumpAndSettle();
      expect(scaleOf(tester), closeTo(1.0, 1e-3));
    });

    testWidgets('减少动效：直接跳目标值，不启动仿真', (tester) async {
      final target = await pumpSpring(tester, disableAnimations: true);
      target.value = 0.5;
      await tester.pump();
      expect(scaleOf(tester), 0.5, reason: '减少动效时一帧到位');
      await tester.pumpAndSettle();
      expect(scaleOf(tester), 0.5);
    });
  });

  group('SpbFadeIn', () {
    testWidgets('块级内容切换淡入到 1，动画期间语义仍在', (tester) async {
      await tester.pumpWidget(_host(const SpbFadeIn(child: Text('内容'))));
      await tester.pump();
      final first = tester.widget<Opacity>(find.byType(Opacity));
      expect(first.opacity, lessThan(1.0), reason: '首帧必须从 0 起淡入');
      expect(
        first.alwaysIncludeSemantics,
        isTrue,
        reason: 'opacity 为 0 时不能把语义摘掉（读屏会在淡入期间读不到内容）',
      );

      await tester.pumpAndSettle();
      expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, 1.0);
    });

    testWidgets('减少动效时原样返回 child（不建 Opacity 层）', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: Scaffold(body: SpbFadeIn(child: Text('内容'))),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(Opacity), findsNothing);
      expect(find.text('内容'), findsOneWidget);
    });
  });

  group('SpbImageFade', () {
    testWidgets('同步加载不淡入；未就绪 opacity 0；就绪后 1', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        _host(
          Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox();
            },
          ),
        ),
      );
      const child = Text('图');

      expect(
        SpbImageFade.frameBuilder(ctx, child, 0, true),
        same(child),
        reason: '已在 imageCache 里的图不该再淡一次（滚回来会闪）',
      );

      final pending = SpbImageFade.frameBuilder(ctx, child, null, false);
      expect(pending, isA<AnimatedOpacity>());
      expect((pending as AnimatedOpacity).opacity, 0);

      final ready = SpbImageFade.frameBuilder(ctx, child, 0, false);
      expect((ready as AnimatedOpacity).opacity, 1);
    });

    testWidgets('减少动效时原样返回 child', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Builder(
              builder: (context) {
                ctx = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      const child = Text('图');
      expect(
        SpbImageFade.frameBuilder(ctx, child, null, false),
        same(child),
        reason: '减少动效时不做一帧 opacity 0',
      );
    });
  });

  group('SpbSpringPop', () {
    Future<ValueNotifier<String>> pumpPop(
      WidgetTester tester, {
      bool disableAnimations = false,
    }) async {
      final trigger = ValueNotifier<String>('1');
      addTearDown(trigger.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: Scaffold(
              body: Center(
                child: ValueListenableBuilder<String>(
                  valueListenable: trigger,
                  builder: (_, value, _) =>
                      SpbSpringPop(trigger: value, child: const Text('3')),
                ),
              ),
            ),
          ),
        ),
      );
      return trigger;
    }

    double scaleOf(WidgetTester tester) => tester
        .widget<ScaleTransition>(
          find.descendant(
            of: find.byType(SpbSpringPop),
            matching: find.byType(ScaleTransition),
          ),
        )
        .scale
        .value;

    testWidgets('首次挂载不播（首屏不弹）', (tester) async {
      await pumpPop(tester);
      expect(scaleOf(tester), 1.0);
    });

    testWidgets('trigger 变化：从 from 起跳，带回弹，settle 后归位', (tester) async {
      final trigger = await pumpPop(tester);
      trigger.value = '4';
      await tester.pump();
      expect(scaleOf(tester), 0.85, reason: '触发即从 from 起跳');
      await tester.pump(const Duration(milliseconds: 180));
      expect(scaleOf(tester), greaterThan(1.0), reason: 'bouncy 档带轻微过冲');
      await tester.pumpAndSettle();
      expect(scaleOf(tester), closeTo(1.0, 1e-3));
    });

    testWidgets('减少动效：不包 ScaleTransition，触发也不弹', (tester) async {
      final trigger = await pumpPop(tester, disableAnimations: true);
      trigger.value = '4';
      await tester.pump();
      expect(
        find.descendant(
          of: find.byType(SpbSpringPop),
          matching: find.byType(ScaleTransition),
        ),
        findsNothing,
      );
      expect(find.text('3'), findsOneWidget);
    });

    testWidgets('SpbCountBadge 用文案作为触发：计数变化才弹', (tester) async {
      final label = ValueNotifier<String>('3');
      addTearDown(label.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: ValueListenableBuilder<String>(
                valueListenable: label,
                builder: (_, value, _) => SpbCountBadge(label: value),
              ),
            ),
          ),
        ),
      );
      expect(
        tester.widget<SpbSpringPop>(find.byType(SpbSpringPop)).trigger,
        '3',
      );
      label.value = '4';
      await tester.pump();
      expect(
        tester.widget<SpbSpringPop>(find.byType(SpbSpringPop)).trigger,
        '4',
      );
      expect(find.text('4'), findsOneWidget);
      await tester.pumpAndSettle();
    });
  });

  group('SpbSharedAxisSwitch', () {
    Future<ValueNotifier<int>> pumpSwitch(
      WidgetTester tester, {
      SpbMotionTier tier = SpbMotionTier.full,
      bool disableAnimations = false,
    }) async {
      final index = ValueNotifier<int>(0);
      addTearDown(index.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: SpbMotionTierScope(
              tier: tier,
              child: Scaffold(
                body: ValueListenableBuilder<int>(
                  valueListenable: index,
                  builder: (_, value, _) => SpbSharedAxisSwitch(
                    index: value,
                    child: const Text('内容'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      return index;
    }

    double opacityOf(WidgetTester tester) => tester
        .widget<FadeTransition>(
          find.descendant(
            of: find.byType(SpbSharedAxisSwitch),
            matching: find.byType(FadeTransition),
          ),
        )
        .opacity
        .value;

    Offset offsetOf(WidgetTester tester) => tester
        .widget<SlideTransition>(
          find.descendant(
            of: find.byType(SpbSharedAxisSwitch),
            matching: find.byType(SlideTransition),
          ),
        )
        .position
        .value;

    testWidgets('首次挂载不播动画（首屏不闪）', (tester) async {
      await pumpSwitch(tester);
      expect(opacityOf(tester), 1.0);
      expect(offsetOf(tester), Offset.zero);
    });

    testWidgets('index 变化：新内容淡入 + 横向滑入，settle 后归位', (tester) async {
      final index = await pumpSwitch(tester);
      index.value = 1;
      await tester.pump();
      expect(opacityOf(tester), lessThan(1.0));
      expect(offsetOf(tester).dx, greaterThan(0));
      expect(offsetOf(tester).dy, 0);

      await tester.pump(const Duration(milliseconds: 75));
      expect(opacityOf(tester), greaterThan(0.0));
      expect(opacityOf(tester), lessThan(1.0));

      await tester.pumpAndSettle();
      expect(opacityOf(tester), 1.0);
      expect(offsetOf(tester), Offset.zero);
      expect(find.text('内容'), findsOneWidget);
    });

    testWidgets('远端降档：只淡入，不做横向位移', (tester) async {
      final index = await pumpSwitch(tester, tier: SpbMotionTier.reduced);
      index.value = 1;
      await tester.pump();
      expect(opacityOf(tester), lessThan(1.0));
      expect(
        find.descendant(
          of: find.byType(SpbSharedAxisSwitch),
          matching: find.byType(SlideTransition),
        ),
        findsNothing,
      );
      await tester.pumpAndSettle();
      expect(opacityOf(tester), 1.0);
    });

    testWidgets('减少动效：不包任何过渡层（一帧到位）', (tester) async {
      final index = await pumpSwitch(tester, disableAnimations: true);
      index.value = 1;
      await tester.pump();
      expect(
        find.descendant(
          of: find.byType(SpbSharedAxisSwitch),
          matching: find.byType(FadeTransition),
        ),
        findsNothing,
      );
      expect(find.text('内容'), findsOneWidget);
    });
  });

  group('SpbTypingDots', () {
    Future<void> pumpDots(
      WidgetTester tester, {
      SpbMotionTier tier = SpbMotionTier.full,
      bool disableAnimations = false,
    }) => tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: disableAnimations),
          child: SpbMotionTierScope(
            tier: tier,
            child: const Scaffold(body: Center(child: SpbTypingDots())),
          ),
        ),
      ),
    );

    List<Color> dotColors(WidgetTester tester) => tester
        .widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(SpbTypingDots),
            matching: find.byType(DecoratedBox),
          ),
        )
        .map((d) => (d.decoration as BoxDecoration).color!)
        .toList();

    testWidgets('满档时三点脉动（颜色随时间变化）', (tester) async {
      await pumpDots(tester);
      await tester.pump();
      expect(dotColors(tester), hasLength(3));

      final before = dotColors(tester);
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        dotColors(tester),
        isNot(before),
        reason: '满档且未减少动效时三点必须脉动（「还在生成」的状态指示）',
      );
    });

    testWidgets('降档 / 减少动效时停掉循环，pumpAndSettle 能收敛', (tester) async {
      // 若能 settle 就说明没有常驻帧——常驻动画是降档时唯一要停的一类。
      await pumpDots(tester, tier: SpbMotionTier.reduced);
      await tester.pumpAndSettle();
      expect(dotColors(tester), hasLength(3));

      await pumpDots(tester, disableAnimations: true);
      await tester.pumpAndSettle();
      expect(dotColors(tester), hasLength(3), reason: '减少动效时仍要显示三个点');
    });
  });
}
