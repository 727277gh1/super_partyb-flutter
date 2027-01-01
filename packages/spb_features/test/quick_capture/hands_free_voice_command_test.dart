import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_platform/spb_platform.dart';

import '../support/hands_free_voice_harness.dart';

void main() {
  testWidgets('等待回复中说“不播了”只撤本轮自动播报，不再自动出声', (tester) async {
    final j = HandsFreeVoiceJourney(
      tester,
      recognize: (_) async => LocalVoiceCommand.replyMuteOnce,
    )..statusTts = true;
    await j.mount();
    await j.send();
    final stream = j.startPhrase();
    for (var i = 0; i < 60; i++) {
      stream.add(Uint8List(640));
    }
    await j.pump();
    expect(j.uploads, 0, reason: '等待期只听口令，不上传音频');
    expect(j.spoken, contains('本轮不播报'));
    await j.respond();
    expect(j.players, isEmpty, reason: '本轮已撤自动播报，不能又自动出声');
    await j.close();
  });

  testWidgets('等待回复中说“算了”停止本地等待并继续听', (tester) async {
    final j = HandsFreeVoiceJourney(
      tester,
      recognize: (_) async => LocalVoiceCommand.cancelWait,
    )..autoPlay = false;
    await j.mount();
    await j.send();
    final stream = j.startPhrase();
    for (var i = 0; i < 60; i++) {
      stream.add(Uint8List(640));
    }
    await j.pump();
    expect(j.uploads, 0);
    expect(j.reply.runs, 1, reason: '已发出的消息不撤回');
    expect(j.voice.continuousMode, isTrue, reason: '停止等待后接着听');
    expect(find.textContaining('已停止本地等待'), findsOneWidget);
    await j.close();
  });

  testWidgets('等待回复中说普通句子只回提示，不进草稿也不上传', (tester) async {
    final j = HandsFreeVoiceJourney(tester, transcript: '这句不该进草稿')
      ..autoPlay = false;
    await j.mount();
    await j.send();
    final stream = j.startPhrase();
    for (var i = 0; i < 60; i++) {
      stream.add(Uint8List(640));
    }
    await j.pump();
    expect(j.uploads, 0, reason: '等待期不跑 ASR：否则只能等 TTS 回采进草稿');
    expect(j.draft, isEmpty);
    expect(
      find.text('正在等回复，这句没有收；可以说“算了”或“不播了”'),
      findsOneWidget,
      reason: '不提示就会被当成“在排队”',
    );
    await j.close();
  });

  testWidgets('思考期无旁白时 8 秒后念一句固定提示，只念一次', (tester) async {
    final j = HandsFreeVoiceJourney(tester)..statusTts = true;
    await j.mount();
    await j.send();
    expect(j.spoken, isNot(contains('还在处理，请稍等')));
    await tester.pump(const Duration(seconds: 8));
    expect(j.spoken, contains('还在处理，请稍等'));
    await tester.pump(const Duration(seconds: 10));
    expect(
      j.spoken.where((line) => line == '还在处理，请稍等'),
      hasLength(1),
      reason: '同一轮静默只补一句，不能变成计时器播报',
    );
    await j.close();
  });

  testWidgets('正文到达后不再补「还在处理」', (tester) async {
    final j = HandsFreeVoiceJourney(tester)..statusTts = true;
    await j.mount();
    await j.send();
    j.reply.deliverText!('回复正文');
    await j.pump();
    await tester.pump(const Duration(seconds: 8));
    expect(j.spoken, isNot(contains('还在处理，请稍等')));
    await j.close();
  });

  testWidgets('工具步骤开始按动作念固定短句，不念工具名或参数', (tester) async {
    final j = HandsFreeVoiceJourney(tester)..statusTts = true;
    await j.mount();
    await j.send();
    final before = j.spoken.length;
    j.reply.deliverSteps!([
      (action: ReplyAction.read, state: ReplyActionState.running, count: 1),
    ]);
    await j.pump();
    expect(j.spoken.sublist(before), ['正在查看文件']);
    await j.close();
  });

  testWidgets('同一轮工具步骤变化按 8 秒限频，最多 3 句', (tester) async {
    final j = HandsFreeVoiceJourney(tester)..statusTts = true;
    await j.mount();
    await j.send();
    final before = j.spoken.length;
    j.reply.deliverSteps!([
      (action: ReplyAction.read, state: ReplyActionState.running, count: 1),
    ]);
    await j.pump();
    j.reply.deliverSteps!([
      (action: ReplyAction.read, state: ReplyActionState.completed, count: 1),
      (action: ReplyAction.web, state: ReplyActionState.running, count: 1),
    ]);
    await j.pump();
    expect(j.spoken.sublist(before), ['正在查看文件'], reason: '间隔不足 8 秒不重复提示');
    await tester.pump(const Duration(seconds: 8));
    j.reply.deliverSteps!([
      (action: ReplyAction.read, state: ReplyActionState.completed, count: 1),
      (action: ReplyAction.web, state: ReplyActionState.completed, count: 1),
      (action: ReplyAction.command, state: ReplyActionState.running, count: 1),
    ]);
    await j.pump();
    expect(j.spoken.sublist(before), ['正在查看文件', '正在执行命令']);
    await tester.pump(const Duration(seconds: 8));
    j.reply.deliverSteps!([
      (action: ReplyAction.read, state: ReplyActionState.completed, count: 1),
      (action: ReplyAction.web, state: ReplyActionState.completed, count: 1),
      (
        action: ReplyAction.command,
        state: ReplyActionState.completed,
        count: 1,
      ),
      (action: ReplyAction.edit, state: ReplyActionState.running, count: 1),
    ]);
    await j.pump();
    expect(j.spoken.sublist(before), ['正在查看文件', '正在执行命令', '正在修改文件']);
    await tester.pump(const Duration(seconds: 8));
    j.reply.deliverSteps!([
      (action: ReplyAction.read, state: ReplyActionState.completed, count: 1),
      (action: ReplyAction.web, state: ReplyActionState.completed, count: 1),
      (
        action: ReplyAction.command,
        state: ReplyActionState.completed,
        count: 1,
      ),
      (action: ReplyAction.edit, state: ReplyActionState.completed, count: 1),
      (action: ReplyAction.write, state: ReplyActionState.running, count: 1),
    ]);
    await j.pump();
    expect(j.spoken.sublist(before), [
      '正在查看文件',
      '正在执行命令',
      '正在修改文件',
    ], reason: '一轮最多 3 句，不能变成工具名播报');
    await j.close();
  });

  testWidgets('工具步骤失败只念一次错误提示', (tester) async {
    final j = HandsFreeVoiceJourney(tester)..statusTts = true;
    await j.mount();
    await j.send();
    final before = j.spoken.length;
    j.reply.deliverSteps!([
      (action: ReplyAction.command, state: ReplyActionState.failed, count: 1),
    ]);
    await j.pump();
    expect(j.spoken.sublist(before), ['有一步没成功，仍在继续']);
    j.reply.deliverSteps!([
      (action: ReplyAction.command, state: ReplyActionState.failed, count: 2),
      (action: ReplyAction.read, state: ReplyActionState.failed, count: 1),
    ]);
    await j.pump();
    expect(j.spoken.sublist(before), ['有一步没成功，仍在继续']);
    await j.close();
  });

  testWidgets('等待回复连续忽略语音只强提示一次，冷却后恢复', (tester) async {
    final sounds = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemSound.play') sounds.add('${call.arguments}');
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final j = HandsFreeVoiceJourney(tester)..autoPlay = false;
    await j.mount();
    await j.send();
    Future<void> ignoredPhrase() async {
      final stream = j.startPhrase();
      for (var i = 0; i < 70; i++) {
        stream.add(Uint8List(640));
      }
      await j.pump();
    }

    final baseline = sounds.length;
    await ignoredPhrase();
    expect(find.text('正在等回复，这句没有收；可以说“算了”或“不播了”'), findsOneWidget);
    expect(sounds, hasLength(baseline + 1));
    await ignoredPhrase();
    expect(sounds, hasLength(baseline + 1), reason: '冷却期内重复忽略不能反复强提示');
    await tester.pump(const Duration(seconds: 3));
    await ignoredPhrase();
    expect(sounds, hasLength(baseline + 2), reason: '冷却结束后仍可再次提示');
    await j.close();
  });

  for (final failure in ['下载', '播放器']) {
    testWidgets('$failure 失败显示可执行恢复入口且不循环开麦', (tester) async {
      final j = HandsFreeVoiceJourney(tester);
      await j.mount();
      await j.send();
      if (failure == '下载') j.downloadFails = true;
      await j.respond();
      if (failure == '播放器') {
        j.players.last.fail();
        await j.pump();
      }
      final starts = j.source.starts;
      expect(j.source.active, isFalse);
      final toggle = tester.widget<TextButton>(
        find.byKey(const ValueKey('overlay-continuous-voice')),
      );
      expect(find.text('开始听'), findsOneWidget);
      expect(toggle.onPressed, isNotNull);
      await j.pump();
      expect(j.source.starts, starts);
      j.source.failStart = false;
      await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
      await j.pump();
      expect(j.source.active, isTrue);
      expect(j.enqueues, 1);
      await j.close();
    });
  }

  // §11.47：进度、口令清单与交付形态的语音口令。
  testWidgets('「做到哪了」空闲时说没在处理，等待期念当前一步的固定短句', (tester) async {
    final j = HandsFreeVoiceJourney(
      tester,
      recognize: (_) async => LocalVoiceCommand.progress,
    )..statusTts = true;
    await j.mount();
    final draft = j.draft;
    await j.sayCommand();
    expect(j.spoken, contains('现在没有在处理'));
    expect(j.draft, draft, reason: '口令不能进草稿');
    expect(j.uploads, 0);

    await j.send();
    j.reply.deliverSteps!([
      (action: ReplyAction.web, state: ReplyActionState.running, count: 1),
    ]);
    await j.pump();
    final before = j.spoken.length;
    final afterSend = j.draft;
    await j.sayCommand();
    expect(j.spoken.sublist(before), ['正在搜索网络资料']);
    expect(j.draft, afterSend);
    expect(j.uploads, 0, reason: '等待期只听口令，不上传音频');
    await j.close();
  });

  testWidgets('「我能做什么」打开口令清单并出声确认', (tester) async {
    final j = HandsFreeVoiceJourney(
      tester,
      recognize: (_) async => LocalVoiceCommand.help,
    )..statusTts = true;
    await j.mount();
    final draft = j.draft;
    await j.sayCommand();
    expect(
      find.byKey(const ValueKey('hands-free-command-help')),
      findsOneWidget,
    );
    expect(j.spoken, contains('口令清单已打开'));
    expect(j.draft, draft);
    // 清单里按当前相位列出新口令，用户不必猜。
    expect(find.text('做到哪了'), findsOneWidget);
    expect(find.text('文字模式'), findsOneWidget);
    await j.close();
  });

  for (final (command, mode, cue) in [
    (LocalVoiceCommand.modeText, VoiceHandsFreeDeliveryMode.text, '已切到文字模式'),
    (LocalVoiceCommand.modeVoice, VoiceHandsFreeDeliveryMode.voice, '已切到语音模式'),
  ]) {
    testWidgets('「${command.name}」换交付形态并出声确认', (tester) async {
      final j = HandsFreeVoiceJourney(tester, recognize: (_) async => command)
        ..statusTts = true;
      await j.mount();
      if (mode == VoiceHandsFreeDeliveryMode.voice) {
        // 默认就是语音模式：先说「文字模式」切过去，再切回来。
        j.modeChanges.clear();
      }
      final draft = j.draft;
      await j.sayCommand();
      expect(j.draft, draft, reason: '口令不能进草稿');
      expect(j.uploads, 0);
      expect(
        j.spoken.last,
        mode == VoiceHandsFreeDeliveryMode.voice ? '现在就是语音模式' : cue,
      );
      expect(
        j.modeChanges,
        mode == VoiceHandsFreeDeliveryMode.voice ? isEmpty : [mode],
      );
      await j.close();
    });
  }

  testWidgets('换交付形态口令不改变麦克风与自动播报', (tester) async {
    final j = HandsFreeVoiceJourney(
      tester,
      recognize: (_) async => LocalVoiceCommand.modeText,
    );
    await j.mount();
    await j.sayCommand();
    expect(j.modeChanges, [VoiceHandsFreeDeliveryMode.text]);
    expect(j.source.active, isTrue, reason: '切形态不能顺手关麦或开麦');
    expect(j.voice.monitoringReply, isFalse);
    expect(j.autoPlay, isTrue);
    expect(
      find.byKey(const ValueKey('hands-free-composer-expanded')),
      findsOneWidget,
    );
    await j.close();
  });
}
