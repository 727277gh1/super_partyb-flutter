import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';

/// 原生层保管目标窗口和输入控件；Dart 只持有一次捕获的编号。
class ExternalTextTarget {
  const ExternalTextTarget(this.id);
  final int id;
}

class ExternalTextInput {
  const ExternalTextInput();
  static const channel = MethodChannel('com.atjog.spb/external_text_input');

  Future<ExternalTextTarget?> capture() async {
    try {
      final id = await channel.invokeMethod<int>('capture');
      return id == null ? null : ExternalTextTarget(id);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<bool> _invoke(String method, ExternalTextTarget target) async {
    try {
      return await channel.invokeMethod<bool>(method, {'target': target.id}) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 注入前后均校验焦点；失败时不向其他窗口发送按键。
  Future<bool> insert(
    ExternalTextTarget target,
    String text, {
    required Future<void> Function() hideOverlay,
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent() || !await _invoke('canPaste', target) || !isCurrent()) {
      return false;
    }
    await hideOverlay();
    if (!isCurrent() || !await _invoke('activate', target)) return false;
    // 等窗口管理器完成激活；不靠延迟判断成功，随后仍由原生核对控件焦点。
    await Future<void>.delayed(const Duration(milliseconds: 180));
    if (!isCurrent() || !await _invoke('validate', target) || !isCurrent()) {
      return false;
    }
    await Clipboard.setData(ClipboardData(text: text));
    if (!isCurrent()) return false;
    return _invoke('paste', target);
  }
}

/// 可选能力，不扩大移动端 DesktopCapabilities 的实现负担。
abstract interface class ExternalTextInputHost {
  ExternalTextInput get externalTextInput;
  ExternalTextTarget? get quickCaptureTarget;
  ValueNotifier<bool> get quickCaptureFillMode;
  Future<void> hideForTextInsertion();
  Future<void> restoreAfterTextInsertionFailure();
}

/// 生命周期独立于悬浮页面；离开页面会停止自动填充，在途网络响应不能再触发按键。
class QuickCaptureFillController extends ChangeNotifier {
  QuickCaptureFillController({
    required this.task,
    required this.input,
    required this.target,
    required this.hideOverlay,
    required this.restoreOverlay,
  });

  final QuickCaptureReplyTask task;
  final ExternalTextInput input;
  final ExternalTextTarget? Function() target;
  final Future<void> Function() hideOverlay;
  final Future<void> Function() restoreOverlay;
  bool busy = false;
  bool inserted = false;
  String status = '';
  String? reply;
  bool _disposed = false;
  int _epoch = 0;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> generate(String instruction) async {
    if (_disposed || busy || reply != null) return;
    final captured = target();
    final epoch = ++_epoch;
    busy = true;
    inserted = false;
    reply = null;
    status = '正在提交…';
    _notify();
    var hidden = false;
    try {
      final text = await task.run(
        instruction,
        onProgress: (message) {
          if (_disposed || epoch != _epoch) return;
          status = message;
          _notify();
        },
      );
      if (_disposed || epoch != _epoch) return;
      reply = text;
      status = '回复已生成，正在填入…';
      _notify();
      var didInsert = false;
      if (captured != null) {
        didInsert = await input.insert(
          captured,
          text,
          isCurrent: () => !_disposed && epoch == _epoch,
          hideOverlay: () async {
            if (_disposed || epoch != _epoch) return;
            await hideOverlay();
            hidden = true;
          },
        );
      }
      if (_disposed || epoch != _epoch) return;
      inserted = didInsert;
      status = inserted ? '已向原输入框发送粘贴' : '回复已生成，无法确认原输入位置；请复制后粘贴';
      if (!inserted && hidden) await restoreOverlay();
    } on SpbError catch (error) {
      if (!_disposed && epoch == _epoch) status = error.message;
    } catch (_) {
      // 原生失败保留已生成正文，用页面状态反馈，不输出用户指令或回复内容。
      if (!_disposed && epoch == _epoch) {
        status = reply == null ? '生成失败，请重试' : '自动填入失败，请复制回复';
        if (reply != null && hidden) await restoreOverlay();
      }
    } finally {
      if (!_disposed && epoch == _epoch) {
        busy = false;
        _notify();
      }
    }
  }

  void cancel() {
    if (_disposed) return;
    _epoch++;
    task.cancel();
    busy = false;
    status = '已停止等待和自动填入；服务端任务仍可在主窗口查看';
    _notify();
  }

  void reset() {
    cancel();
    task.reset();
    reply = null;
    inserted = false;
    status = '';
    _notify();
  }

  @override
  void dispose() {
    _epoch++;
    _disposed = true;
    task.dispose();
    super.dispose();
  }
}
