import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';

void main() {
  testWidgets('逐项授权开关读取、保存并允许撤销', (tester) async {
    var grants = <LocalCapability>{};
    final writes = <(LocalCapability, bool)>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalCapabilitySettingsCard(
            load: () async => grants,
            save: (capability, enabled) async {
              writes.add((capability, enabled));
              grants = {...grants};
              if (enabled) {
                grants.add(capability);
              } else {
                grants.remove(capability);
              }
              return grants;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final key = ValueKey(
      'local-capability-grant-${LocalCapability.systemOpenUrl.wire}',
    );
    expect(tester.widget<SwitchListTile>(find.byKey(key)).value, isFalse);
    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(find.byKey(key)).value, isTrue);
    expect(writes, [(LocalCapability.systemOpenUrl, true)]);

    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(find.byKey(key)).value, isFalse);
    expect(writes.last, (LocalCapability.systemOpenUrl, false));
  });
}
