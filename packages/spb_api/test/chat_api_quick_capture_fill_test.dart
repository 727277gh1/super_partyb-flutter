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

  test('免手朗读随本次投递申请开启目标群 TTS', () async {
    adapter.onPost(
      '/me/quick-capture/enqueue',
      (server) => server.reply(202, {'accepted': true}),
      data: {'input': '读给我听', 'enable_group_tts': true},
    );
    await api.enqueueQuickCapture(input: '读给我听', enableGroupTts: true);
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
