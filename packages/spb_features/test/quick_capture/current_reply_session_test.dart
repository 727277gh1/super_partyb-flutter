import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/src/quick_capture/current_reply_session.dart';

class _Reply extends QuickCaptureVoiceReply {
  _Reply()
    : super(
        api: ChatApi(Dio()),
        userId: 'u',
        frames: const Stream.empty(),
        ensureConnected: () async {},
      );

  final result = Completer<QuickCaptureVoiceReplyResult>();
  void Function(String)? text;
  void Function(List<ReplyStep>)? steps;
  void Function(List<AgentFileItem>)? audio;
  void Function(List<AgentFileItem>)? narration;
  bool disposed = false;
  int runs = 0;

  @override
  Future<QuickCaptureVoiceReplyResult> run({
    required String input,
    required String clientRequestId,
    void Function(String)? onProgress,
    void Function(List<ReplyStep>)? onSteps,
    void Function(String)? onReplyText,
    void Function(String)? onReplyDelta,
    void Function(List<AgentFileItem>)? onNarration,
    void Function(List<AgentFileItem>)? onAudio,
  }) {
    runs++;
    text = onReplyText;
    steps = onSteps;
    audio = onAudio;
    narration = onNarration;
    return result.future;
  }

  @override
  void dispose() => disposed = true;
}

AgentFileItem _audio(String id) => AgentFileItem(
  id: id,
  createdAt: DateTime.utc(2026),
  relativePath: '$id.mp3',
  fileName: '$id.mp3',
  displayName: '回复分段',
  action: 'created',
  ttsKind: TtsStreamKind.reply,
);

QuickCaptureVoiceReplyResult _result({List<AgentFileItem> audio = const []}) =>
    QuickCaptureVoiceReplyResult(
      text: '完整回复',
      audio: audio,
      ttsStatus: QuickCaptureTtsStatus.completed,
      groupId: 'g',
      turnId: 't',
      agentId: 'a',
      groupTitle: '对话',
    );

void main() {
  late CurrentReplySession session;
  late List<CurrentReplyEvent> events;

  Future<void> start(_Reply reply, {bool autoPlay = true}) => session.start(
    createReply: () => reply,
    input: '问题',
    requestId: 'request',
    accountId: 'u',
    autoPlay: autoPlay,
    playbackAvailable: () => true,
    isCurrent: () => true,
    onEvent: events.add,
  );

  setUp(() {
    session = CurrentReplySession(logEnabled: false);
    events = [];
  });
  tearDown(() => session.dispose());

  for (final failed in [false, true]) {
    testWidgets('旧任务迟到${failed ? '失败' : '成功'}和音频回调不能覆盖新回复', (tester) async {
      final old = _Reply();
      final previous = start(old);
      const step = (
        action: ReplyAction.web,
        state: ReplyActionState.running,
        count: 1,
      );
      old.steps!([step]);
      expect(session.steps, [step]);
      old.text!('旧正文');
      session.stopWaiting();
      expect(old.disposed, isTrue);
      final next = _Reply();
      final current = start(next);
      events.clear();
      old.audio!([_audio('old')]);
      old.text!('迟到正文');
      old.steps!([step]);
      expect(session.steps, isEmpty);
      if (failed) {
        old.result.completeError(StateError('old failure'));
      } else {
        old.result.complete(_result());
      }
      await previous;
      expect(session.loading, isTrue);
      expect(session.text, isEmpty);
      expect(session.playbackAudio, isEmpty);
      expect(session.hint, isNull);
      expect(events, isEmpty);
      next.result.complete(_result());
      await current;
      expect(session.text, '完整回复');
      expect(session.turnId, 't');
      expect(next.runs, 1);
    });
  }

  testWidgets('保留已交付前缀，去重音频且忽略迟到思考播报', (tester) async {
    final reply = _Reply();
    final pending = start(reply);
    reply.narration!([_audio('n')]);
    reply.audio!([_audio('1')]);
    reply.audio!([_audio('1'), _audio('2')]);
    reply.narration!([_audio('late-n')]);
    reply.result.complete(_result(audio: [_audio('1')]));
    await pending;
    expect(session.audio.map((file) => file.id), ['1', '2']);
    expect(session.playbackAudio.map((file) => file.id), ['n', '1', '2']);
    expect(() => session.audio.clear(), throwsUnsupportedError);
    session.replay(replaceNarration: true);
    expect(session.playbackAudio.map((file) => file.id), ['1', '2']);
    expect(session.manualPlay, isTrue);
    expect(events, contains(CurrentReplyEvent.completed));
  });

  testWidgets('静音正文完整时可收尾，后续语音完成不丢正文与身份', (tester) async {
    final reply = _Reply();
    final pending = start(reply, autoPlay: false);
    reply.text!('先到正文');
    expect(session.textComplete, isTrue);
    expect(session.loading, isTrue);
    expect(events, contains(CurrentReplyEvent.settle));
    reply.result.complete(_result(audio: [_audio('1')]));
    await pending;
    expect(session.text, '完整回复');
    expect(session.agentId, 'a');
    expect(session.groupId, 'g');
    expect(session.groupTitle, '对话');
    expect(session.hint, contains('不会自动播报'));
    expect(reply.runs, 1, reason: '静音或等待完成都不能再次提交');
  });

  testWidgets('步骤快照只在真的变化时发 steps 事件', (tester) async {
    final reply = _Reply();
    final pending = start(reply);
    const step = (
      action: ReplyAction.web,
      state: ReplyActionState.running,
      count: 1,
    );
    reply.steps!([step]);
    expect(events.where((e) => e == CurrentReplyEvent.steps), hasLength(1));
    reply.steps!([step]);
    expect(
      events.where((e) => e == CurrentReplyEvent.steps),
      hasLength(1),
      reason: '相同快照不能反复触发提示',
    );
    reply.steps!([
      (action: ReplyAction.web, state: ReplyActionState.completed, count: 1),
    ]);
    expect(events.where((e) => e == CurrentReplyEvent.steps), hasLength(2));
    reply.result.complete(_result());
    await pending;
  });

  testWidgets('超时取消任务并保留正文，迟到完成不能复活等待', (tester) async {
    final reply = _Reply();
    final pending = start(reply);
    reply.text!('已取得正文');
    await tester.pump(const Duration(seconds: 91));
    expect(reply.disposed, isTrue);
    expect(session.loading, isFalse);
    expect(session.text, '已取得正文');
    expect(session.hint, contains('回复正文已保留'));
    expect(events.last, CurrentReplyEvent.settle);
    reply.result.complete(_result());
    await pending;
    expect(session.text, '已取得正文');
    expect(session.turnId, isEmpty);
  });

  testWidgets('清空回收任务和定时器，旧超时不能干扰下一轮', (tester) async {
    final old = _Reply();
    final previous = start(old);
    session.clear();
    expect(old.disposed, isTrue);
    expect(session.accountId, isNull);
    expect(session.input, isEmpty);
    final next = _Reply();
    final current = start(next);
    next.audio!([_audio('1')]);
    events.clear();
    await tester.pump(const Duration(seconds: 91));
    expect(session.loading, isTrue, reason: '已有正文音频前缀时不由首段看门狗打断');
    expect(events, isEmpty);
    old.result.complete(_result());
    next.result.complete(_result(audio: [_audio('1')]));
    await Future.wait([previous, current]);
    expect(session.audio.single.id, '1');
  });

  testWidgets('页面资格撤回，正文、音频和最终结果全部丢弃', (tester) async {
    var active = true;
    final reply = _Reply();
    final pending = session.start(
      createReply: () => reply,
      input: '问题',
      requestId: 'r',
      accountId: 'u',
      autoPlay: true,
      playbackAvailable: () => true,
      isCurrent: () => active,
      onEvent: events.add,
    );
    active = false;
    reply.text!('旧正文');
    reply.audio!([_audio('old')]);
    reply.result.complete(_result());
    await pending;
    expect(session.text, isEmpty);
    expect(session.audio, isEmpty);
    expect(events, isEmpty);
    session.clear();
  });
}
