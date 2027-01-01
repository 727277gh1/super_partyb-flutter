import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_design/spb_design.dart';
import 'package:spb_features/src/chat/group_list_tile.dart';
import 'package:spb_models/spb_models.dart';

/// 会话列表卡片的表面语言（`docs/design-decisions/architecture.md` §6.121）。
///
/// 单独成文件而不是塞进 `group_list_page_test.dart`：那边是存量体积债务，
/// 新用例按守卫要求另起文件（`tools/check_test_file_size.sh`）。
void main() {
  ChatGroup group() => ChatGroup.fromJson(const {
    'id': 'g1',
    'user_id': 'usr_1',
    'title': '报错排查',
    'status': 'active',
    'created_at': '2024-03-05T08:00:00Z',
    'updated_at': '2024-03-05T08:09:10Z',
  });

  /// `theme.platform` 决定形态（`SpbTheme.isDesktopPlatform`）：android/iOS
  /// 是卡片，linux/windows/macOS 是行。
  Future<Material> pumpTile(WidgetTester tester, ThemeData theme) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: GroupListTile(group: group(), compact: false, onTap: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 取卡片自己的 `Material`（Scaffold 也有一层）。
    return tester.widget<Material>(
      find
          .descendant(
            of: find.byType(GroupListTile),
            matching: find.byType(Material),
          )
          .first,
    );
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('深色下卡片自己填底色、描边降到 0.5 alpha（$platform）', (tester) async {
      final theme = SpbTheme.darkFor(platform);
      final scheme = theme.colorScheme;
      final material = await pumpTile(tester, theme);

      // `Material(type: card, color: null)` 吃的是 `ThemeData.cardColor`
      // （= surface），不是 `CardTheme.color`：那会让卡片底与页面底同色，
      // 深色下只剩一圈 `--border`（#1E4651 / #060A0C = 1.94:1）在撑形状。
      expect(
        material.color,
        scheme.surfaceContainerLow,
        reason: '卡片必须自己填 surfaceContainerLow，不能落回 surface',
      );
      expect(material.color, isNot(scheme.surface));

      final shape = material.shape! as RoundedRectangleBorder;
      expect(
        shape.side.color,
        scheme.outlineVariant.withValues(alpha: 0.5),
        reason: '描边与 dividerTheme 同一处理：0.5 alpha，只负责分开相邻卡片',
      );
      expect(shape.side.color.a, lessThan(1));
    });

    testWidgets('浅色下同样是底色分层 + 0.5 alpha 描边（$platform）', (tester) async {
      final theme = SpbTheme.lightFor(platform);
      final scheme = theme.colorScheme;
      final material = await pumpTile(tester, theme);

      expect(material.color, scheme.surfaceContainerLow);
      final shape = material.shape! as RoundedRectangleBorder;
      expect(shape.side.color, scheme.outlineVariant.withValues(alpha: 0.5));
    });
  }

  testWidgets('桌面端行仍是「页面底色 + 底部分隔线」，不吃移动卡片的底色', (tester) async {
    final theme = SpbTheme.darkFor(TargetPlatform.linux);
    final scheme = theme.colorScheme;
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(body: GroupListTile(group: group(), compact: true)),
      ),
    );
    await tester.pumpAndSettle();
    final material = tester.widget<Material>(
      find
          .descendant(
            of: find.byType(GroupListTile),
            matching: find.byType(Material),
          )
          .first,
    );

    expect(material.color, scheme.surface);
    final shape = material.shape! as Border;
    expect(shape.top, BorderSide.none);
    expect(shape.bottom.color, scheme.outlineVariant.withValues(alpha: 0.5));
  });
}
