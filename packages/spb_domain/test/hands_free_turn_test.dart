import 'package:dio/dio.dart';
import 'package:test/test.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';

UserMessageItem user(
  String turnId,
  String text, {
  UserMessageInputSource inputSource = UserMessageInputSource.user,
}) => UserMessageItem(
  id: 'u-$turnId-${text.hashCode}',
  createdAt: DateTime.utc(2026, 1, 1),
  text: text,
  turnId: turnId,
  inputSource: inputSource,
);

AssistantMessageItem reply(String turnId, String text, {String? agentId}) =>
    AssistantMessageItem(
      id: 'a-$turnId-${text.hashCode}',
      createdAt: DateTime.utc(2026, 1, 1),
      text: text,
      turnId: turnId,
      agentId: agentId,
    );

void main() {
  test('一轮 = 一个 turnId：用户那句与回答配对成一条', () {
    final turns = handsFreeTurnsOf([
      user('t1', '帮我记一下'),
      reply('t1', '已记入季度复盘'),
    ]);
    expect(turns, hasLength(1));
    expect(turns.single.turnId, 't1');
    expect(turns.single.input, '帮我记一下');
    expect(turns.single.reply, '已记入季度复盘');
  });

  test('同一轮被 fanout 给多个 agent 时拼成一段正文', () {
    final turns = handsFreeTurnsOf([
      user('t1', '查一下'),
      reply('t1', '第一条', agentId: 'a1'),
      reply('t1', '第二条', agentId: 'a2'),
    ]);
    expect(turns, hasLength(1));
    expect(turns.single.reply, '第一条\n\n第二条');
    expect(turns.single.agentId, 'a1', reason: '身份取第一段非空，不猜');
  });

  test('纯思考/工具/无 turnId 的项不算一轮', () {
    final turns = handsFreeTurnsOf([
      ThoughtItem(
        id: 'th1',
        createdAt: DateTime.utc(2026),
        text: '想一想',
        turnId: 't1',
      ),
      ToolCallItem(
        id: 'tc1',
        createdAt: DateTime.utc(2026),
        name: 'search',
        turnId: 't1',
      ),
      UserMessageItem(id: 'u0', createdAt: DateTime.utc(2026), text: '没有轮次的项'),
    ]);
    expect(turns, isEmpty);
  });

  test('只有助手主动发言的轮也保留（用户侧为空）', () {
    final turns = handsFreeTurnsOf([reply('t9', '定时任务结果')]);
    expect(turns.single.input, isEmpty);
    expect(turns.single.reply, '定时任务结果');
  });

  test('孪生/系统/排程输入不当作用户提问（只保留助手回复）', () {
    final turns = handsFreeTurnsOf([
      user('t1', '孪生探索', inputSource: UserMessageInputSource.twin),
      reply('t1', '探索结果'),
      user('t2', '系统交接', inputSource: UserMessageInputSource.system),
      reply('t2', '交接回复'),
      user('t3', '定时任务', inputSource: UserMessageInputSource.schedule),
      reply('t3', '任务结果'),
    ]);

    expect(turns, hasLength(3));
    expect(turns.map((t) => t.input), ['', '', '']);
    expect(turns.map((t) => t.reply), ['探索结果', '交接回复', '任务结果']);
  });

  test('只取最后 limit 轮，顺序与时间线一致（旧在前）', () {
    final turns = handsFreeTurnsOf([
      for (var i = 1; i <= 8; i++) ...[
        user('t$i', '问题$i'),
        reply('t$i', '回答$i'),
      ],
    ], limit: 3);
    expect(turns.map((t) => t.turnId), ['t6', 't7', 't8']);
  });

  test('空 groupId 不发请求', () async {
    final loader = HandsFreeTurnLoader(api: ChatApi(Dio()));
    expect(await loader.call(''), isEmpty);
  });
}
