import 'dart:async';
import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

class _SlowFile implements DroppedFile {
  final size = Completer<int>();
  @override
  String get name => 'slow.txt';
  @override
  String? get path => null;
  @override
  Future<int> length() => size.future;
  @override
  Future<List<int>> readBytes() async => [1];
}

/// 记录调用参数的假 submit。
///
/// ## 为什么记录 attachments 的**文件名**而不是完整对象
///
/// 本页的职责是「把 DroppedFile 读成字节并交给上层」。测试要固定的是
/// 「哪些文件被带上了」这个可观测结果，而不是字节内容（那是 use case 的
/// 测试范围）。记录文件名让断言不受读取实现变化的影响。
class _FakeSubmit {
  final calls = <({String input, List<String> names})>[];

  /// 按调用序号取回完整 attachments（断言 path/bytes 用）。
  final _captured = <List<QuickCaptureAttachment>>[];

  List<QuickCaptureAttachment> attachmentsOf(int callIndex) =>
      _captured[callIndex];

  QuickCaptureEnqueueResult result = const QuickCaptureEnqueueResult(
    delivered: true,
  );

  Future<QuickCaptureEnqueueResult> call({
    required String input,
    required List<QuickCaptureAttachment> attachments,
    void Function(int done, int total)? onUploadProgress,
    SubmissionAttempt? attempt,
    bool Function()? canEnqueue,
  }) async {
    calls.add((
      input: input,
      names: attachments.map((a) => a.filename).toList(),
    ));
    _captured.add(List.of(attachments));
    onUploadProgress?.call(attachments.length, attachments.length);
    return result;
  }
}

/// 记录拖拽回调的假能力（避免依赖 desktop_drop 的平台通道）。
class _FakeDragDrop implements DragDropCapability {
  _FakeDragDrop({this.supported = true});

  final bool supported;
  void Function(List<DroppedFile> files)? captured;
  void Function(bool hovering)? capturedHover;

  @override
  bool get isSupported => supported;

  @override
  Widget buildDropZone({
    required Widget child,
    required void Function(List<DroppedFile> files) onFiles,
    void Function(bool hovering)? onHoverChanged,
  }) {
    captured = onFiles;
    capturedHover = onHoverChanged;
    return child;
  }
}

Widget _host(Widget child) => MaterialApp(home: child);

/// 不开麦的音频源：本组测试只关心布局顺序，不碰采集。
class _SilentAudio implements PcmAudioSource {
  @override
  Future<Stream<Uint8List>> start() async => const Stream.empty();
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
}

DroppedFile _file(String name, [List<int>? bytes]) =>
    DroppedFile.fromBytes(name: name, bytes: bytes ?? const [1, 2, 3]);

/// 造一个**有磁盘路径**的 DroppedFile（模拟拖拽/文件选择）。
///
/// 用 XFile 而不是 fromBytes：只有 XFile 才有 path，而本组测试要固定的正是
/// 「有路径时走流式（不预读字节）」这个行为。
DroppedFile _pathFile(String path) =>
    DroppedFile.fromXFile(XFile(path, name: path.split('/').last));

void main() {
  late _FakeSubmit submit;
  late _FakeDragDrop dragDrop;

  setUp(() {
    submit = _FakeSubmit();
    dragDrop = _FakeDragDrop();
  });

  Widget build({
    VoidCallback? onClose,
    ValueChanged<double>? onContentHeight,
  }) => _host(
    OverlayQuickCapturePage(
      submit: submit.call,
      dragDrop: dragDrop,
      onClose: onClose,
      onContentHeight: onContentHeight,
    ),
  );

  group('附件来源', () {
    testWidgets('并发拖入文件时，最后一个大小读完前按钮与 Enter 都不能发送', (tester) async {
      await tester.pumpWidget(build());
      await tester.enterText(find.byKey(const Key('overlay-input')), '消息');
      final slow = _SlowFile();
      dragDrop.captured!([slow]);
      dragDrop.captured!([_file('fast.txt')]);
      await tester.pumpAndSettle();
      final send = find.byKey(const Key('overlay-submit'));
      expect(tester.widget<FilledButton>(send).onPressed, isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(submit.calls, isEmpty);
      slow.size.complete(1);
      await tester.pumpAndSettle();
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(
        submit.calls.single.names,
        unorderedEquals(['slow.txt', 'fast.txt']),
      );
    });

    testWidgets('清空草稿后迟到的大小读取不能带回附件或解除下一批的等待', (tester) async {
      await tester.pumpWidget(build());
      final old = _SlowFile();
      final current = _SlowFile();
      dragDrop.captured!([old]);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('overlay-cancel')));
      await tester.enterText(find.byKey(const Key('overlay-input')), '新稿');
      dragDrop.captured!([current]);
      old.size.complete(1);
      await tester.pumpAndSettle();
      expect(find.text('slow.txt'), findsNothing);
      final send = find.byKey(const Key('overlay-submit'));
      expect(tester.widget<FilledButton>(send).onPressed, isNull);
      current.size.complete(1);
      await tester.pumpAndSettle();
      expect(find.text('slow.txt'), findsOneWidget);
      expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
    });
    testWidgets('有磁盘路径的附件 → 带 path 交给上层（不预读字节）', (tester) async {
      // 必须是**真实存在**的文件：_addFiles 会读 length()，读不到会标记
      // size=-1 并禁用提交（那是「文件已不可用」的正常路径，不是本测试要验的）。
      final dir = Directory.systemTemp.createTempSync('overlay-test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final real = File('${dir.path}/report.pdf')
        ..writeAsBytesSync(List.filled(64, 7));

      await tester.pumpWidget(build());

      // ⚠️ 必须用 runAsync：_addFiles 里的 f.length() 是**真实文件 I/O**，
      // 而 testWidgets 默认跑在 fake async 里（时钟由测试驱动），真实 I/O 的
      // Future 不会推进，pumpAndSettle 会一直等到超时。
      await tester.runAsync(() async {
        dragDrop.captured!([_pathFile(real.path)]);
        // 让 length() 的 Future 完成。
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();

      expect(
        find.text('report.pdf'),
        findsOneWidget,
        reason: '附件应出现在列表里（说明 length() 读取成功）',
      );

      await tester.enterText(find.byKey(const Key('overlay-input')), 'hi');
      await tester.tap(find.byKey(const Key('overlay-submit')));
      await tester.pumpAndSettle();

      expect(submit.calls, hasLength(1));
      final att = submit.attachmentsOf(0).single;
      expect(att.path, real.path, reason: '有路径时必须带 path，否则上传层无法流式读取');
      expect(att.bytes, isNull, reason: '有路径时不该预读字节（50 MiB 会在内存里存两份）');
    });

    testWidgets('无路径的附件（剪贴板）→ 回退到带 bytes', (tester) async {
      await tester.pumpWidget(build());
      dragDrop.captured!([
        _file('pasted.png', const [9, 9, 9]),
      ]);
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('overlay-input')), 'hi');
      await tester.tap(find.byKey(const Key('overlay-submit')));
      await tester.pumpAndSettle();

      final att = submit.attachmentsOf(0).single;
      expect(att.path, isNull);
      expect(att.bytes, const [9, 9, 9]);
    });
  });

  group('附件折叠', () {
    testWidgets('不超过阈值时全部直接显示，不给 +N', (tester) async {
      await tester.pumpWidget(build());
      dragDrop.captured!([
        for (var i = 1; i <= kOverlayMaxVisibleAttachments; i++)
          _file('f$i.txt'),
      ]);
      await tester.pumpAndSettle();

      expect(
        find.byKey(
          const ValueKey(
            'overlay-attachment-${kOverlayMaxVisibleAttachments - 1}',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('overlay-attachment-more')),
        findsNothing,
        reason: '刚好看得下就不该多一个开关占位',
      );
    });

    testWidgets('超过阈值折叠成 +N，再加附件内容高度不再变', (tester) async {
      final heights = <double>[];
      await tester.pumpWidget(build(onContentHeight: heights.add));
      dragDrop.captured!([
        for (var i = 1; i <= kOverlayMaxVisibleAttachments + 1; i++)
          _file('f$i.txt'),
      ]);
      await tester.pumpAndSettle();

      expect(
        find.byKey(
          const ValueKey('overlay-attachment-$kOverlayMaxVisibleAttachments'),
        ),
        findsNothing,
        reason: '超出阈值的 chip 不该直接渲染',
      );
      expect(find.text('+1'), findsOneWidget);
      expect(heights, isNotEmpty, reason: '前置条件：内容高度确实上报过');
      final folded = heights.last;

      // 再加两个：折叠后的内容高度必须不变，否则窗口会一段一段长高。
      dragDrop.captured!([_file('f8.txt'), _file('f9.txt')]);
      await tester.pumpAndSettle();
      expect(find.text('+3'), findsOneWidget);
      expect(heights.last, folded, reason: '折叠后附件数变多不该再撑高内容（窗口贴合内容）');
    });

    testWidgets('点 +N 展开全部，再点收起', (tester) async {
      final heights = <double>[];
      await tester.pumpWidget(build(onContentHeight: heights.add));
      dragDrop.captured!([
        for (var i = 1; i <= kOverlayMaxVisibleAttachments + 2; i++)
          _file('f$i.txt'),
      ]);
      await tester.pumpAndSettle();
      final folded = heights.last;

      await tester.tap(find.byKey(const ValueKey('overlay-attachment-more')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const ValueKey(
            'overlay-attachment-${kOverlayMaxVisibleAttachments + 1}',
          ),
        ),
        findsOneWidget,
        reason: '展开后最后一个附件也要能单独移除',
      );
      expect(find.text('收起'), findsOneWidget);
      expect(
        heights.last,
        greaterThan(folded),
        reason: '展开就是用户主动要看到全部（窗口可以长高），反向证明高度度量真的跟着 chip 走',
      );

      await tester.tap(find.byKey(const ValueKey('overlay-attachment-more')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const ValueKey('overlay-attachment-$kOverlayMaxVisibleAttachments'),
        ),
        findsNothing,
      );
      expect(find.text('+2'), findsOneWidget);
    });

    testWidgets('超限附件藏在折叠里会强制展开，不能把原因也藏掉', (tester) async {
      final dir = Directory.systemTemp.createTempSync('overlay-fold');
      addTearDown(() => dir.deleteSync(recursive: true));
      // 稀疏文件：只改长度不占盘，避免在测试里真的写 50 MiB。
      final big = File('${dir.path}/big.bin')..createSync();
      big
          .openSync(mode: FileMode.write)
          .truncateSync(kOverlayMaxAttachmentBytes + 1);

      await tester.pumpWidget(build());
      // 超限附件放到折叠区之后的位置（第 4 个）。
      await tester.runAsync(() async {
        dragDrop.captured!([
          for (var i = 1; i <= kOverlayMaxVisibleAttachments; i++)
            _file('f$i.txt'),
          _pathFile(big.path),
        ]);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();

      expect(
        find.byKey(
          const ValueKey('overlay-attachment-$kOverlayMaxVisibleAttachments'),
        ),
        findsOneWidget,
        reason: '有超限附件时必须展开：禁用的发送按钮需要用户看得见原因',
      );
      expect(find.text('+1'), findsNothing);
    });
  });

  group('提交', () {
    testWidgets('输入文本 + Enter → 提交并带上文本', (tester) async {
      await tester.pumpWidget(build());

      await tester.enterText(find.byKey(const ValueKey('overlay-input')), '你好');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      // 单行 Enter 由 Focus.onKeyEvent 处理，receiveAction 不一定触发，
      // 故再走一次按钮（两条路径都要能用）。
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await tester.pumpAndSettle();

      expect(submit.calls, hasLength(1));
      expect(submit.calls.single.input, '你好');
    });

    testWidgets('空输入且无附件 → 发送按钮禁用', (tester) async {
      await tester.pumpWidget(build());

      final btn = tester.widget<FilledButton>(
        find.byKey(const ValueKey('overlay-submit')),
      );
      expect(btn.onPressed, isNull, reason: '空输入不该可提交');
    });

    testWidgets('只有附件（无文本）→ 可提交', (tester) async {
      await tester.pumpWidget(build());

      dragDrop.captured!([_file('shot.png')]);
      await tester.pumpAndSettle();

      final btn = tester.widget<FilledButton>(
        find.byKey(const ValueKey('overlay-submit')),
      );
      expect(btn.onPressed, isNotNull, reason: '有附件时应可提交');

      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await tester.pumpAndSettle();

      expect(submit.calls.single.names, ['shot.png']);
      expect(submit.calls.single.input, '');
    });
  });

  group('附件', () {
    testWidgets('拖入文件 → 出现在附件列表', (tester) async {
      await tester.pumpWidget(build());

      dragDrop.captured!([_file('报告.pdf'), _file('图.png')]);
      await tester.pumpAndSettle();

      expect(find.text('报告.pdf'), findsOneWidget);
      expect(find.text('图.png'), findsOneWidget);
    });

    testWidgets('点移除 → 附件从列表消失', (tester) async {
      await tester.pumpWidget(build());

      dragDrop.captured!([_file('a.txt')]);
      await tester.pumpAndSettle();
      expect(find.text('a.txt'), findsOneWidget);

      // chip 上的关闭按钮。
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();

      expect(find.text('a.txt'), findsNothing);
    });

    testWidgets('提交成功后清空输入与附件', (tester) async {
      await tester.pumpWidget(build());

      dragDrop.captured!([_file('a.txt')]);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('overlay-input')), 'x');
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await tester.pumpAndSettle();

      expect(find.text('a.txt'), findsNothing, reason: '成功提交后应清空附件');
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('overlay-input')),
      );
      expect(field.controller!.text, isEmpty);
    });
  });

  group('失败语义', () {
    testWidgets('投递失败 → 保留输入与附件（用户要重试）', (tester) async {
      submit.result = const QuickCaptureEnqueueResult(
        delivered: false,
        error: NetworkError('断网了'),
      );
      await tester.pumpWidget(build());

      dragDrop.captured!([_file('a.txt')]);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('overlay-input')),
        '重要的话',
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await tester.pumpAndSettle();

      expect(find.text('a.txt'), findsOneWidget, reason: '失败时不该清空附件');
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('overlay-input')),
      );
      expect(field.controller!.text, '重要的话', reason: '失败时不该清空输入');
      expect(find.textContaining('断网了'), findsOneWidget);
    });

    testWidgets('部分附件失败但已投递 → 不关窗，提示哪些失败', (tester) async {
      var closed = false;
      submit.result = const QuickCaptureEnqueueResult(
        delivered: true,
        failedUploads: [
          QuickCaptureFailedUpload(filename: 'big.zip', reason: '太大'),
        ],
      );
      await tester.pumpWidget(build(onClose: () => closed = true));

      await tester.enterText(find.byKey(const ValueKey('overlay-input')), 'x');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await tester.pumpAndSettle();

      expect(closed, isFalse, reason: '有附件失败时不该自动关窗（用户看不到提示）');
      expect(find.textContaining('big.zip'), findsOneWidget);
    });

    testWidgets('全部成功 → 自动关窗', (tester) async {
      var closed = false;
      await tester.pumpWidget(build(onClose: () => closed = true));

      await tester.enterText(find.byKey(const ValueKey('overlay-input')), 'x');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await tester.pumpAndSettle();

      expect(closed, isTrue);
    });
  });

  group('键盘约定', () {
    testWidgets('Esc 先清空，再按一次才关窗', (tester) async {
      var closed = false;
      await tester.pumpWidget(build(onClose: () => closed = true));

      await tester.enterText(
        find.byKey(const ValueKey('overlay-input')),
        'abc',
      );
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('overlay-input')),
      );
      expect(field.controller!.text, isEmpty, reason: '第一次 Esc 应清空');
      expect(closed, isFalse, reason: '第一次 Esc 不该关窗');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(closed, isTrue, reason: '已空时第二次 Esc 应关窗');
    });
  });

  group('提示与发送门控', () {
    /// 让一次提交失败并留下提示。
    Future<void> failWith(WidgetTester tester, String message) async {
      submit.result = QuickCaptureEnqueueResult(
        delivered: false,
        error: NetworkError(message),
      );
      await tester.pumpWidget(build());
      await tester.enterText(find.byKey(const Key('overlay-input')), 'hi');
      // `发送` 的 onPressed 是构建时算的（见上方同名注释）。
      await tester.pump();
      await tester.tap(find.byKey(const Key('overlay-submit')));
      await tester.pumpAndSettle();
    }

    testWidgets('失败提示独占一行，排在按钮行上方', (tester) async {
      await failWith(tester, '网络不可用');

      final hint = find.byKey(const ValueKey('overlay-hint'));
      expect(hint, findsOneWidget);
      expect(
        tester.getRect(hint).bottom,
        lessThanOrEqualTo(
          tester.getRect(find.byKey(const ValueKey('overlay-submit'))).top,
        ),
        reason: '提示挤在按钮同一行时只剩 ellipsis 那么宽，看不清原因',
      );
    });

    testWidgets('长错误给「详情」入口，点开是完整提示', (tester) async {
      const long = '服务端暂时不可用，附件「季度复盘报告-最终版.pdf」上传失败，请稍后重试或先移除附件再发送这句话。';
      await failWith(tester, long);

      expect(
        find.byKey(const ValueKey('overlay-hint-detail')),
        findsOneWidget,
        reason: '两行放不下的原因必须能展开，悬浮窗不允许「凑近点看」',
      );
      await tester.tap(find.byKey(const ValueKey('overlay-hint-detail')));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<SelectableText>(
              find.byKey(const ValueKey('feedback-detail-full')),
            )
            .data,
        contains('季度复盘报告-最终版.pdf'),
      );
    });

    testWidgets('短提示不给「详情」（不占位）', (tester) async {
      await failWith(tester, '网络不可用');
      expect(find.byKey(const ValueKey('overlay-hint-detail')), findsNothing);
    });

    testWidgets('附件不可读 → 状态行说明为什么发不出去', (tester) async {
      await tester.pumpWidget(build());
      // 读不到大小 → size = -1 → 计入 _hasOversizedAttachment。
      await tester.runAsync(() async {
        dragDrop.captured!([_pathFile('/definitely/missing/report.pdf')]);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('overlay-submit-gate')),
        findsOneWidget,
        reason: '按钮禁用时点它没反应，不给原因用户只能猜',
      );
      expect(find.textContaining('附件超出大小限制'), findsOneWidget);
    });

    testWidgets('Esc 清空后提示「再按一次关闭」', (tester) async {
      var closed = false;
      await tester.pumpWidget(build(onClose: () => closed = true));
      await tester.enterText(find.byKey(const Key('overlay-input')), 'abc');
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(closed, isFalse);
      expect(
        find.textContaining('再按一次 Esc'),
        findsOneWidget,
        reason: 'Esc 是两段语义；不说清楚，用户会以为按了一次没反应',
      );
    });
  });

  group('触控下限（48 dp）', () {
    testWidgets('全屏页面的发送按钮不小于 48 dp', (tester) async {
      await tester.pumpWidget(build());
      await tester.pumpAndSettle();

      expect(
        tester.getSize(find.byKey(const ValueKey('overlay-submit'))).height,
        greaterThanOrEqualTo(48),
      );
    });

    testWidgets('贴合高度布局（桌面悬浮窗）套同一份下限', (tester) async {
      await tester.pumpWidget(
        _host(
          OverlayQuickCapturePage(
            submit: submit.call,
            dragDrop: dragDrop,
            onContentHeight: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.getSize(find.byKey(const ValueKey('overlay-submit'))).height,
        greaterThanOrEqualTo(48),
      );
    });

    testWidgets('附件移除按钮的命中区不小于 48 dp（可见图标仍是 16）', (tester) async {
      await tester.pumpWidget(build());
      dragDrop.captured!([_file('report.pdf')]);
      await tester.pumpAndSettle();

      final hit = tester.getSize(
        find
            .ancestor(
              of: find.byIcon(Icons.close),
              matching: find.byType(SizedBox),
            )
            .first,
      );
      expect(hit.width, greaterThanOrEqualTo(48));
      expect(hit.height, greaterThanOrEqualTo(48));
    });
  });

  group('输入框在首位', () {
    VoiceActivationController silentVoice() => VoiceActivationController(
      source: _SilentAudio(),
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
    );

    testWidgets('语音工具条排在输入框下方', (tester) async {
      // 悬浮窗按内容贴合高度、上限 480（`kOverlayMaxWindowHeight`）。语音控件
      // 一旦展开（状态行 + 工具条 + 连续听写的暂停/撤销/状态）就能把输入框
      // 顶到折叠线以下：按 Alt+Space 想打字，却要先滚动。
      final voice = silentVoice();
      addTearDown(voice.dispose);
      await tester.pumpWidget(
        _host(
          OverlayQuickCapturePage(
            submit: submit.call,
            dragDrop: dragDrop,
            voiceActivation: voice,
            onOpenHandsFree: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final input = tester.getRect(find.byKey(const Key('overlay-input')));
      for (final key in const [
        'overlay-open-hands-free',
        'overlay-voice-command',
        'overlay-continuous-voice',
      ]) {
        expect(
          tester.getRect(find.byKey(ValueKey(key))).top,
          greaterThanOrEqualTo(input.bottom),
          reason: '$key 必须排在输入框之后',
        );
      }
    });

    testWidgets('附件 chip 紧跟输入框（不跨过语音控件）', (tester) async {
      final voice = silentVoice();
      addTearDown(voice.dispose);
      await tester.pumpWidget(
        _host(
          OverlayQuickCapturePage(
            submit: submit.call,
            dragDrop: dragDrop,
            voiceActivation: voice,
            onOpenHandsFree: () {},
          ),
        ),
      );
      dragDrop.captured!([_file('report.pdf')]);
      await tester.pumpAndSettle();

      final input = tester.getRect(find.byKey(const Key('overlay-input')));
      final chip = tester.getRect(find.text('report.pdf'));
      expect(chip.top, greaterThanOrEqualTo(input.bottom));
      expect(
        chip.bottom,
        lessThanOrEqualTo(
          tester.getRect(find.byKey(const Key('overlay-voice-command'))).top,
        ),
        reason: '附件是同一条草稿的一部分，要贴着输入框',
      );
    });
  });

  group('移动端降级', () {
    testWidgets('不支持拖拽时仍能正常输入与提交', (tester) async {
      dragDrop = _FakeDragDrop(supported: false);
      await tester.pumpWidget(build());

      await tester.enterText(find.byKey(const ValueKey('overlay-input')), 'hi');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await tester.pumpAndSettle();

      expect(submit.calls.single.input, 'hi');
    });

    testWidgets('不支持拖拽时不提「拖入」（手机上写着可拖入会误导）', (tester) async {
      // 移动端走这条路：没有拖拽，但有系统文件选择器。提示文案必须跟着能力走
      // ——写着「可拖入文件」而实际拖不动，用户会去试拖、发现没反应，然后
      // 不知道该点哪里。
      dragDrop = _FakeDragDrop(supported: false);
      await tester.pumpWidget(build());

      expect(find.textContaining('拖入'), findsNothing);
      expect(find.text('说点什么…'), findsOneWidget);

      // 但附件入口必须仍在（它走文件选择器，与拖拽是两条独立路径）。
      expect(find.byKey(const ValueKey('overlay-attach')), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('overlay-attach')))
            .tooltip,
        '添加文件',
      );
    });

    testWidgets('支持拖拽时保留「可拖入文件」提示（桌面端）', (tester) async {
      // 反向断言：不能为了移动端把桌面端的提示也一起删掉。
      dragDrop = _FakeDragDrop(supported: true);
      await tester.pumpWidget(build());

      expect(find.text('说点什么…（可拖入文件）'), findsOneWidget);
    });

    testWidgets('显式传入 hintText 时优先于平台推导', (tester) async {
      dragDrop = _FakeDragDrop(supported: true);
      await tester.pumpWidget(
        _host(
          OverlayQuickCapturePage(
            submit: submit.call,
            dragDrop: dragDrop,
            hintText: '自定义提示',
          ),
        ),
      );

      expect(find.text('自定义提示'), findsOneWidget);
      expect(find.textContaining('可拖入文件'), findsNothing);
    });
  });

  /// 内容高度上报（桌面悬浮窗据此把窗口贴合内容）。
  ///
  /// ## 这组用例防的是什么
  ///
  /// 悬浮窗高度曾写死 360（按「附件 chip + 四行输入」的最坏情况算），而默认
  /// 状态只有一行输入——多出来的 200 多像素就是用户看到的「快捷对话窗口
  /// 里一大片空白」（2026-11 报障）。修复的前一半是**页面把内容自然高度
  /// 报上来**，后一半（桌面端改窗口高度）由 `apps/spb_desktop` 的接线与
  /// `spb_platform` 的 `fitOverlayWindowHeight` 覆盖。
  group('内容高度上报（悬浮窗贴合窗口）', () {
    Widget buildReporting(List<double> heights) => _host(
      OverlayQuickCapturePage(
        submit: submit.call,
        dragDrop: dragDrop,
        onContentHeight: heights.add,
      ),
    );

    testWidgets('首帧就上报，且报的是**内容**高度而不是视口高度', (tester) async {
      final heights = <double>[];
      await tester.pumpWidget(buildReporting(heights));
      await tester.pumpAndSettle();

      expect(
        heights,
        isNotEmpty,
        reason: 'SizeChangedLayoutNotifier 不在首次布局派发通知，首帧必须自己上报一次',
      );
      // 默认测试视口 800×600。报的必须是内容高度（约 130）：若报了视口高度，
      // 桌面端就会把窗口「贴合」回它本来的高度，永远缩不回去。
      expect(heights.last, lessThan(400), reason: '上报的必须是内容自然高度；报视口高度等于没修');
      expect(heights.last, greaterThan(0));
    });

    testWidgets('加附件后内容变高 → 上报高度跟着变大（窗口才能长高）', (tester) async {
      final heights = <double>[];
      await tester.pumpWidget(buildReporting(heights));
      await tester.pumpAndSettle();
      final empty = heights.last;

      dragDrop.captured!([_file('report.pdf')]);
      await tester.pumpAndSettle();

      expect(
        heights.last,
        greaterThan(empty),
        reason: '附件 chip 多了一行，内容高度必须变大（否则 chip 会被窗口裁掉）',
      );
    });

    testWidgets('窗口比内容矮时不溢出（内容可滚动，不报 flex 异常）', (tester) async {
      // 悬浮窗在贴合完成前的那一两帧里可能比内容矮（进入时按最小值出现）。
      // 此时布局必须仍然合法：滚动视图给无界高度，故不能用 Expanded/Spacer。
      tester.view.physicalSize = const Size(600, 100);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final heights = <double>[];
      await tester.pumpWidget(buildReporting(heights));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // 矮窗口里仍应报出**真实**内容高度（而不是被窗口高度钳住的 100）
      // ——否则窗口永远长不高。
      expect(heights.last, greaterThan(100));
    });
  });

  group('离开与提示文案（移动端：没有物理键盘）', () {
    /// 有 `showKeyboardHints` 的宿主（桌面端接线形态）。
    Widget buildWithHints({VoidCallback? onClose}) => _host(
      OverlayQuickCapturePage(
        submit: submit.call,
        dragDrop: dragDrop,
        onClose: onClose,
        showKeyboardHints: true,
      ),
    );

    /// 提交永不返回的宿主（用来把页面卡在 `_busy`）。
    Widget buildPending({VoidCallback? onClose}) => _host(
      OverlayQuickCapturePage(
        submit: ({
          required input,
          required attachments,
          onUploadProgress,
          SubmissionAttempt? attempt,
          bool Function()? canEnqueue,
        }) => Completer<QuickCaptureEnqueueResult>().future,
        dragDrop: dragDrop,
        onClose: onClose,
      ),
    );

    testWidgets('状态行默认不显示「Enter 提交 · Shift+Enter 换行 · Esc 清空」', (tester) async {
      // 手机上没有这些键：写出来只会让用户去找 Esc 键。
      await tester.pumpWidget(build());
      await tester.pumpAndSettle();

      expect(find.textContaining('Shift+Enter'), findsNothing);
      expect(find.textContaining('Esc 清空'), findsNothing);
    });

    testWidgets('showKeyboardHints: true → 显示快捷键说明（桌面端）', (tester) async {
      await tester.pumpWidget(buildWithHints());
      await tester.pumpAndSettle();

      expect(find.textContaining('Shift+Enter'), findsOneWidget);
    });

    testWidgets('状态行的提示/进度仍然显示（只是那条键盘提示被省掉）', (tester) async {
      // 关掉的必须只是「无状态时的兜底文案」：错误提示与上传进度都靠这一行。
      submit.result = const QuickCaptureEnqueueResult(
        delivered: false,
        error: NetworkError('网络不可用'),
      );
      await tester.pumpWidget(build());
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('overlay-input')), 'hi');
      // 必须先 pump 一帧：`发送` 的 onPressed 是**构建时**算的
      // （`_canSubmit` 依赖 text），不 pump 就还是 null，tap 等于点了个死按钮。
      await tester.pump();
      await tester.tap(find.byKey(const Key('overlay-submit')));
      await tester.pumpAndSettle();

      expect(find.textContaining('网络不可用'), findsOneWidget);
    });

    testWidgets('系统返回 + 有草稿 → 弹框确认；「丢弃」后关窗', (tester) async {
      var closed = 0;
      await tester.pumpWidget(build(onClose: () => closed++));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('overlay-input')), '刚打了一半');

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('overlay-discard-dialog')),
        findsOneWidget,
        reason: '静默丢弃 = 用户「白打一遍」，必须让他确认',
      );
      expect(closed, 0, reason: '确认之前不能关窗');

      await tester.tap(find.byKey(const ValueKey('overlay-discard-confirm')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('overlay-discard-dialog')),
        findsNothing,
      );
      expect(closed, 1);
    });

    testWidgets('系统返回 + 有草稿 → 「继续编辑」留在页面且草稿还在', (tester) async {
      var closed = 0;
      await tester.pumpWidget(build(onClose: () => closed++));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('overlay-input')), '刚打了一半');

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('overlay-discard-cancel')));
      await tester.pumpAndSettle();

      expect(closed, 0);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('overlay-input')))
            .controller
            ?.text,
        '刚打了一半',
      );
    });

    testWidgets('系统返回 + 无草稿 → 不弹框，直接关窗', (tester) async {
      var closed = 0;
      await tester.pumpWidget(build(onClose: () => closed++));
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('overlay-discard-dialog')),
        findsNothing,
      );
      expect(closed, 1, reason: '没什么可丢的，弹框只会多一次点击');
    });

    testWidgets('提交中按返回 → 不弹框、不关窗，给出「正在发送」提示', (tester) async {
      var closed = 0;
      await tester.pumpWidget(buildPending(onClose: () => closed++));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('overlay-input')), 'hi');
      // 同上：不 pump 一帧，`发送` 仍是禁用态，页面进不了 `_busy`。
      await tester.pump();
      await tester.tap(find.byKey(const Key('overlay-submit')));
      await tester.pump();

      await tester.binding.handlePopRoute();
      await tester.pump();

      expect(closed, 0, reason: '请求已发出，关页面不会撤销它');
      expect(
        find.byKey(const ValueKey('overlay-discard-dialog')),
        findsNothing,
      );
      expect(
        find.textContaining('正在发送'),
        findsOneWidget,
        reason: '「按了返回没反应」是最难排查的表现，必须给可见反馈',
      );
    });
  });

  group('全屏页面布局（未接线 onContentHeight）', () {
    testWidgets('按钮行贴底，不再浮在剩余空间正中', (tester) async {
      // 移动端（以及主窗口内的调试入口）走这条路：卡片铺满视口。此前
      // `Expanded(child: footer)` 把 Row 撑满剩余高度、Row 默认垂直居中，
      // 于是「取消/发送」落在屏幕中部，上下各一大片空白。
      await tester.pumpWidget(build());
      await tester.pumpAndSettle();

      final button = tester.getRect(
        find.byKey(const ValueKey('overlay-submit')),
      );
      // 测试视口 800×600，底部内边距 12 → 按钮中心必须落在下半屏底部区域。
      expect(
        button.center.dy,
        greaterThan(500),
        reason: '按钮行必须贴底（浮在中间是这次要修掉的观感问题）',
      );
    });
  });
}
