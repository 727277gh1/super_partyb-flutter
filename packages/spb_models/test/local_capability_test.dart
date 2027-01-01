import 'dart:convert';
import 'dart:io';

import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

/// 本地能力指令/回执的**契约形状**测试。
///
/// 这批模型的意义不在解析本身，而在「未知标识必须解析失败」：设备侧把
/// 服务端下发的 `capability` 当闭集用，一旦列表被悄悄扩成「解析成功即为
/// 可执行」，任何字符串都能变成动作。因此未知标识的断言比正常解析更重要。
void main() {
  group('Go API 协议 fixture', () {
    test('设备领取与技能查询响应字段可由同一手写 DTO 解析', () {
      final fixture = jsonDecode(
        File('fixtures/local-capability-call-contract.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final claimed = LocalCapabilityDeviceCall.fromJson(
        Map<String, dynamic>.from(fixture['device_claimed'] as Map),
      );
      final command = claimed.toCommand(trustedUserId: 'u-contract');
      expect(claimed.state, LocalCapabilityCallState.claimed);
      expect(claimed.deviceId, 'lcd_0123456789abcdef0123456789abcdef');
      expect(command?.turnId, 't-contract');
      expect(command?.args['url'], 'https://example.com/docs');

      final result = LocalCapabilityDeviceCall.fromJson(
        Map<String, dynamic>.from(fixture['open_result'] as Map),
      );
      expect(result.state, LocalCapabilityCallState.done);
      expect(result.result?.status, LocalCapabilityStatus.done);
      expect(result.result?.detail, '已派发系统打开请求');
    });
  });

  group('能力标识闭集', () {
    test('三个已开放能力可双向解析', () {
      for (final capability in LocalCapability.values) {
        expect(LocalCapability.fromWire(capability.wire), capability);
      }
      expect(LocalCapability.systemOpenUrl.wire, 'system.open_url');
      expect(LocalCapability.appOpenSettings.wire, 'app.open_settings');
      expect(LocalCapability.appOpenSearch.wire, 'app.open_search');
    });

    test('未登记标识解析为 null，不做模糊匹配', () {
      for (final unknown in [
        'system.open_url ',
        'SYSTEM.OPEN_URL',
        'system.open_file',
        'shell',
        'system.open_url\n',
        42,
        null,
      ]) {
        expect(LocalCapability.fromWire(unknown), isNull, reason: '$unknown');
      }
    });

    test('首批闭集不含任意程序启动或文件操作', () {
      final wires = LocalCapability.values.map((c) => c.wire).toList();
      expect(wires, hasLength(3));
      for (final forbidden in ['shell', 'exec', 'open_app', 'read_file']) {
        expect(wires.where((w) => w.contains(forbidden)), isEmpty);
      }
    });
  });

  group('指令解析', () {
    test('完整字段', () {
      final command = LocalCapabilityCommand.tryParse(<String, Object?>{
        'id': 'cmd_1',
        'capability': 'system.open_url',
        'user_id': 'u1',
        'device_id': 'd1',
        'turn_id': 't1',
        'args': <String, Object?>{'url': 'https://example.com'},
        'created_at': '2026-03-01T10:00:00Z',
        'expires_at': '2026-03-01T10:05:00Z',
      })!;

      expect(command.id, 'cmd_1');
      expect(command.capability, LocalCapability.systemOpenUrl);
      expect(command.userId, 'u1');
      expect(command.deviceId, 'd1');
      expect(command.turnId, 't1');
      expect(command.args['url'], 'https://example.com');
      expect(command.expiresAt?.isUtc, isFalse, reason: '统一转本地时区');
    });

    test('缺 id / user_id / 未知能力 → 拒绝而不是抛异常', () {
      expect(
        LocalCapabilityCommand.tryParse(<String, Object?>{
          'capability': 'system.open_url',
          'user_id': 'u1',
        }),
        isNull,
      );
      expect(
        LocalCapabilityCommand.tryParse(<String, Object?>{
          'id': 'c1',
          'capability': 'system.open_url',
        }),
        isNull,
      );
      expect(
        LocalCapabilityCommand.tryParse(<String, Object?>{
          'id': 'c1',
          'capability': 'system.open_shell',
          'user_id': 'u1',
        }),
        isNull,
      );
      expect(LocalCapabilityCommand.tryParse('not a map'), isNull);
      expect(LocalCapabilityCommand.tryParse(null), isNull);
    });

    test('缺少设备/turn/期限、日期非法或 args 类型错误均拒绝', () {
      const base = <String, Object?>{
        'id': 'c1',
        'capability': 'app.open_settings',
        'user_id': 'u1',
        'device_id': 'd1',
        'turn_id': 't1',
        'expires_at': '2099-01-01T00:00:00Z',
      };
      expect(LocalCapabilityCommand.tryParse(base), isNotNull);
      expect(
        LocalCapabilityCommand.tryParse(<String, Object?>{
          ...base,
          'device_id': null,
        }),
        isNull,
      );
      expect(
        LocalCapabilityCommand.tryParse(<String, Object?>{
          ...base,
          'turn_id': '',
        }),
        isNull,
      );
      expect(
        LocalCapabilityCommand.tryParse(<String, Object?>{
          ...base,
          'expires_at': 'not-a-date',
        }),
        isNull,
      );
      expect(
        LocalCapabilityCommand.tryParse(<String, Object?>{
          ...base,
          'args': 'url=https://example.com',
        }),
        isNull,
      );
      expect(
        LocalCapabilityCommand.tryParse(<String, Object?>{
          ...base,
          'args': <Object, Object?>{1: 'bad-key'},
        }),
        isNull,
      );
    });
  });

  group('回执', () {
    test('序列化为 snake_case，unknown 不是终态', () {
      const done = LocalCapabilityResult(
        commandId: 'c1',
        status: LocalCapabilityStatus.done,
        detail: '已发起打开链接请求',
      );
      expect(done.toJson(), <String, Object?>{
        'command_id': 'c1',
        'status': 'done',
        'detail': '已发起打开链接请求',
      });
      expect(done.isTerminal, isTrue);

      const unknown = LocalCapabilityResult(
        commandId: 'c1',
        status: LocalCapabilityStatus.unknown,
      );
      expect(unknown.isTerminal, isFalse, reason: 'unknown 不能当成功回执');
      expect(unknown.toJson().containsKey('detail'), isFalse);
    });

    test('五态互不重复', () {
      final wires = LocalCapabilityStatus.values.map((s) => s.wire).toSet();
      expect(wires, {'done', 'failed', 'rejected', 'expired', 'unknown'});
    });
  });

  group('commandIdOf', () {
    test('从合法载荷取标识', () {
      expect(LocalCapabilityCommand.commandIdOf(const {'id': 'c1'}), 'c1');
    });

    test('标识存在但其余字段全坏时仍能取到（供回执拒绝）', () {
      expect(
        LocalCapabilityCommand.commandIdOf(const {
          'id': 'c1',
          'capability': 'shell.run_command',
        }),
        'c1',
      );
    });

    test('没有标识 / 非字符串 / 空串 → null（不伪造回执）', () {
      expect(
        LocalCapabilityCommand.commandIdOf(const <String, Object?>{}),
        isNull,
      );
      expect(LocalCapabilityCommand.commandIdOf(const {'id': 1}), isNull);
      expect(LocalCapabilityCommand.commandIdOf(const {'id': ''}), isNull);
      expect(LocalCapabilityCommand.commandIdOf('c1'), isNull);
      expect(LocalCapabilityCommand.commandIdOf(null), isNull);
    });
  });
}
