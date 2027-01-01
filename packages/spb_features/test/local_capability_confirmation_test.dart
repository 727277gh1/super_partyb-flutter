import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';

void main() {
  final now = DateTime.utc(2026, 12, 1, 12);

  LocalCapabilityDeviceCall call({DateTime? expiresAt}) =>
      LocalCapabilityDeviceCall(
        id: 'call-1',
        deviceId: 'device-1',
        groupId: 'group-1',
        turnId: 'turn-trigger-9',
        capabilityWire: LocalCapability.systemOpenUrl.wire,
        args: const {'url': 'https://example.com/path?search=hello'},
        state: LocalCapabilityCallState.claimed,
        leaseId: 'lease-1',
        leaseExpiresAt: now.add(const Duration(seconds: 45)),
        createdAt: now,
        expiresAt: expiresAt ?? now.add(const Duration(minutes: 2)),
      );

  testWidgets('确认界面展示能力、完整目标与触发 turn，确认只触发回调', (tester) async {
    var accepted = 0;
    var rejected = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalCapabilityConfirmationDialog(
            call: call(),
            now: now,
            onAccept: () => accepted++,
            onReject: () => rejected++,
          ),
        ),
      ),
    );

    expect(find.text('打开 HTTPS 链接'), findsOneWidget);
    expect(find.text('https://example.com/path?search=hello'), findsOneWidget);
    expect(find.text('触发 turn：turn-trigger-9'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('local-capability-accept')));
    expect(accepted, 1);
    expect(rejected, 0);
  });

  testWidgets('拒绝操作只触发拒绝回调', (tester) async {
    var rejected = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalCapabilityConfirmationDialog(
            call: call(),
            now: now,
            onAccept: () {},
            onReject: () => rejected++,
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('local-capability-reject')));
    expect(rejected, 1);
  });

  testWidgets('过期调用明确标记且不能确认执行', (tester) async {
    var accepted = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalCapabilityConfirmationDialog(
            call: call(expiresAt: now.subtract(const Duration(seconds: 1))),
            now: now,
            onAccept: () => accepted++,
            onReject: () {},
          ),
        ),
      ),
    );
    expect(find.text('请求已过期'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('local-capability-accept')),
          )
          .onPressed,
      isNull,
    );
    expect(accepted, 0);
  });
}
