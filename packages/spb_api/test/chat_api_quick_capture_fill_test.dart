import 'package:test/test.dart';

import 'support/chat_api_harness.dart';

void main() {
  setUpHarness();

  test('生成填入复用 enqueue，只附加客户端幂等键，不指定归属或身份', () async {
    adapter.onPost(
      '/me/quick-capture/enqueue',
      (server) => server.reply(202, {'accepted': true}),
      data: {'input': '写一条通知', 'client_request_id': 'client-1'},
    );
    await api.enqueueQuickCapture(input: '写一条通知', clientRequestId: 'client-1');
  });

  test('既有无幂等键调用保持兼容', () async {
    adapter.onPost(
      '/me/quick-capture/enqueue',
      (server) => server.reply(202, {'accepted': true}),
      data: {'input': '普通输入'},
    );
    await api.enqueueQuickCapture(input: '普通输入');
  });
}
