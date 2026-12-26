import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

/// 授权与参数校验：**对话内容能到达本机的唯一入口**。
///
/// 这批用例的重点不是「合法链接能过」，而是「看起来像链接的坏东西过不去」。
/// 每条拒绝规则都对应一个真实攻击形态，注释里写清对应关系，避免以后有人
/// 因为「用户抱怨打不开某个链接」而把它删掉。
void main() {
  const all = LocalCapabilityGrants(<LocalCapability>{
    LocalCapability.systemOpenUrl,
    LocalCapability.appOpenSettings,
    LocalCapability.appOpenSearch,
  });

  LocalCapabilityCommand urlCommand(Object? url) => LocalCapabilityCommand(
    id: 'c1',
    capability: LocalCapability.systemOpenUrl,
    userId: 'u1',
    args: <String, Object?>{'url': url},
  );

  LocalCapabilityAction? actionOf(
    LocalCapabilityPolicy policy,
    LocalCapabilityCommand command,
  ) {
    final plan = policy.plan(command);
    return plan is LocalCapabilityPlanReady ? plan.action : null;
  }

  String? reasonOf(
    LocalCapabilityPolicy policy,
    LocalCapabilityCommand command,
  ) {
    final plan = policy.plan(command);
    return plan is LocalCapabilityPlanRejected ? plan.reason : null;
  }

  group('授权集合', () {
    test('默认空授权：任何能力都不执行', () {
      const policy = LocalCapabilityPolicy();
      for (final capability in LocalCapability.values) {
        expect(
          reasonOf(
            policy,
            LocalCapabilityCommand(
              id: 'c1',
              capability: capability,
              userId: 'u1',
              args: const <String, Object?>{'url': 'https://example.com'},
            ),
          ),
          contains('未授权'),
          reason: capability.wire,
        );
      }
    });

    test('只授权导航时，打开链接仍被拒', () {
      const policy = LocalCapabilityPolicy(
        grants: LocalCapabilityGrants(<LocalCapability>{
          LocalCapability.appOpenSettings,
        }),
      );
      expect(
        reasonOf(policy, urlCommand('https://example.com')),
        contains('未授权'),
      );
      expect(
        actionOf(
          policy,
          const LocalCapabilityCommand(
            id: 'c2',
            capability: LocalCapability.appOpenSettings,
            userId: 'u1',
          ),
        ),
        isA<OpenSettingsPage>(),
      );
    });
  });

  group('https 链接', () {
    test('合法 https 链接（含查询串与端口）可执行', () {
      const policy = LocalCapabilityPolicy(grants: all);
      for (final url in [
        'https://example.com',
        'https://example.com/a/b?x=1&y=2#frag',
        'https://example.com:8443/path',
        'https://sub.example.com/%E4%B8%AD%E6%96%87',
      ]) {
        final action = actionOf(policy, urlCommand(url));
        expect(action, isA<OpenExternalUrl>(), reason: url);
        expect((action! as OpenExternalUrl).url.toString(), url);
      }
    });

    test('非 https 一律拒绝（file/javascript/data/intent）', () {
      const policy = LocalCapabilityPolicy(grants: all);
      for (final url in [
        'http://example.com',
        'file:///etc/passwd',
        'javascript:alert(1)',
        'data:text/html,<script>alert(1)</script>',
        'intent://scan/#Intent;scheme=zxing;end',
        'ftp://example.com',
        'chrome://settings',
      ]) {
        expect(
          reasonOf(policy, urlCommand(url)),
          '只允许打开 https 链接',
          reason: url,
        );
      }
    });

    test('含账号信息、空白、控制字符、超长一律拒绝', () {
      const policy = LocalCapabilityPolicy(grants: all);
      expect(
        reasonOf(policy, urlCommand('https://good.example.com@evil.com/')),
        contains('账号信息'),
      );
      expect(
        reasonOf(policy, urlCommand('https://example.com/a b')),
        contains('空白或控制字符'),
      );
      expect(
        reasonOf(policy, urlCommand('https://example.com/\u0000')),
        contains('空白或控制字符'),
      );
      expect(
        reasonOf(
          policy,
          urlCommand('https://example.com/a\r\nSet-Cookie: x=1'),
        ),
        contains('空白或控制字符'),
      );
      final long = 'https://example.com/${'a' * 2100}';
      expect(reasonOf(policy, urlCommand(long)), contains('过长'));
    });

    test('缺 host / 非字符串 / 空串一律拒绝', () {
      const policy = LocalCapabilityPolicy(grants: all);
      expect(reasonOf(policy, urlCommand('https://')), contains('格式不合法'));
      expect(reasonOf(policy, urlCommand('example.com')), contains('格式不合法'));
      expect(reasonOf(policy, urlCommand(<String, Object?>{})), contains('缺少'));
      expect(reasonOf(policy, urlCommand(null)), contains('缺少'));
    });

    test('大写 HTTPS 也算 https（scheme 不区分大小写）', () {
      const policy = LocalCapabilityPolicy(grants: all);
      expect(
        actionOf(policy, urlCommand('HTTPS://example.com')),
        isA<OpenExternalUrl>(),
      );
    });
  });

  group('应用内导航', () {
    test('打开设置页拒绝多余参数', () {
      const policy = LocalCapabilityPolicy(grants: all);
      final plan = policy.plan(
        const LocalCapabilityCommand(
          id: 'c1',
          capability: LocalCapability.appOpenSettings,
          userId: 'u1',
          args: <String, Object?>{'url': 'https://ignored.example.com'},
        ),
      );
      expect(plan, isA<LocalCapabilityPlanRejected>());
      expect((plan as LocalCapabilityPlanRejected).reason, contains('未知参数'));
    });

    test('设置动作拒绝未知参数', () {
      const policy = LocalCapabilityPolicy(grants: all);
      final plan = policy.plan(
        const LocalCapabilityCommand(
          id: 'c1',
          capability: LocalCapability.appOpenSettings,
          userId: 'u1',
          args: <String, Object?>{'unexpected': true},
        ),
      );
      expect(plan, isA<LocalCapabilityPlanRejected>());
      expect((plan as LocalCapabilityPlanRejected).reason, contains('未知参数'));
    });

    test('搜索词去空白、限长、拒控制字符', () {
      const policy = LocalCapabilityPolicy(grants: all);
      OpenSearchPage search(Object? query) =>
          actionOf(
                policy,
                LocalCapabilityCommand(
                  id: 'c1',
                  capability: LocalCapability.appOpenSearch,
                  userId: 'u1',
                  args: <String, Object?>{'query': query},
                ),
              )!
              as OpenSearchPage;

      expect(search('  项目进度  ').query, '项目进度');
      expect(search(null).query, '');
      expect(
        reasonOf(
          policy,
          LocalCapabilityCommand(
            id: 'c1',
            capability: LocalCapability.appOpenSearch,
            userId: 'u1',
            args: <String, Object?>{'query': 'a' * 201},
          ),
        ),
        contains('过长'),
      );
      expect(
        reasonOf(
          policy,
          const LocalCapabilityCommand(
            id: 'c1',
            capability: LocalCapability.appOpenSearch,
            userId: 'u1',
            args: <String, Object?>{'query': 'a\u0007b'},
          ),
        ),
        contains('控制字符'),
      );
      expect(
        reasonOf(
          policy,
          const LocalCapabilityCommand(
            id: 'c1',
            capability: LocalCapability.appOpenSearch,
            userId: 'u1',
            args: <String, Object?>{'query': 42},
          ),
        ),
        contains('格式不合法'),
      );
    });
  });
}
