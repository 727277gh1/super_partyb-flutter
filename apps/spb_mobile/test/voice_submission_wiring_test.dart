import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_mobile/providers.dart';
import 'package:spb_platform/spb_platform.dart';

class _FakeSubmit {
  final calls = <({String account, String requestId})>[];
  QuickCaptureEnqueueResult result = const QuickCaptureEnqueueResult(
    delivered: false,
    error: NetworkError('连接中断'),
    acceptance: SubmissionAcceptance.acceptanceUnknown,
  );

  Future<QuickCaptureEnqueueResult> call({
    required String input,
    required List<QuickCaptureAttachment> attachments,
    void Function(int done, int total)? onUploadProgress,
    SubmissionAttempt? attempt,
    bool Function()? canEnqueue,
  }) async {
    calls.add((
      account: attempt?.accountId ?? '',
      requestId: attempt?.requestId ?? '',
    ));
    if (result.delivered) attempt?.markAccepted();
    return result;
  }
}

class _NoDrop implements DragDropCapability {
  @override
  bool get isSupported => false;

  @override
  Widget buildDropZone({
    required Widget child,
    required void Function(List<DroppedFile> files) onFiles,
    void Function(bool hovering)? onHoverChanged,
  }) => child;
}

void main() {
  testWidgets('页面重建/关闭重开/切账号后未决事务仍复用原键且不跨账号', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final store = container.read(submissionAttemptStoreProvider);
    final submit = _FakeSubmit();
    var account = 'user-a';

    Widget page() => MaterialApp(
      home: OverlayQuickCapturePage(
        submit: submit.call,
        dragDrop: _NoDrop(),
        initialText: '明天下午三点开会',
        submissionStore: store,
        submissionAccountId: () => account,
        submissionActive: () => true,
      ),
    );

    Future<void> submitOnce() async {
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(page());
    await submitOnce();
    final first = submit.calls.single.requestId;
    expect(first, isNotEmpty);

    // 关闭重开（销毁 State）：同一账号同一草稿仍复用原请求键。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page());
    await submitOnce();
    expect(submit.calls.last.requestId, first);
    expect(submit.calls.last.account, 'user-a');

    // 切到 B：B 用自己的事务，不携带 A 的键。
    account = 'user-b';
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page());
    await submitOnce();
    expect(submit.calls.last.account, 'user-b');
    expect(submit.calls.last.requestId, isNot(first));

    // 回到 A：原未知事务还在，恢复原键。
    account = 'user-a';
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page());
    await submitOnce();
    expect(submit.calls.last.account, 'user-a');
    expect(submit.calls.last.requestId, first);
  });
}
