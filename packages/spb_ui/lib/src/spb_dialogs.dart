import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// 平台自适应的确认对话框（取消 / 确认两选一）。
///
/// ## 为什么要有它
///
/// `showDialog` + `AlertDialog` 在 iOS / macOS 上仍然是 Material 弹层：圆角卡片
/// 从中心放大出现、按钮是 Material 的 `TextButton`。原生那边是
/// `CupertinoAlertDialog`：从中心弹入的系统弹窗、按钮在底部横向排开、破坏性
/// 动作标红。`AlertDialog.adaptive` 只换了外壳，按钮仍是 Material 的——按钮
/// 排布与语气才是用户一眼能认出「这不是 iOS」的地方，故这里连动作一起分叉。
///
/// ## 为什么只有「确认类」走这里
///
/// 含输入框、单选列表、文件树的对话框（重命名、选择 Agent、清理策略…）**不**
/// 适合 Cupertino 弹窗：`CupertinoAlertDialog` 的 `content` 是文本语义的窄栏，
/// 放 `TextField` / 长列表会挤成一团。那类对话框保留 Material 弹层，需要时
/// 再各自适配（`docs/design-decisions/platform-style.md` 的 P5 评审项）。
///
/// 返回 `true` 表示确认；点遮罩 / 系统返回 / 取消都返回 `false`（默认安全）。
Future<bool> showSpbConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  String cancelLabel = '取消',
  bool destructive = false,
  Key? dialogKey,
  Key? confirmKey,
  Key? cancelKey,
}) async {
  final platform = Theme.of(context).platform;
  final apple =
      platform == TargetPlatform.iOS || platform == TargetPlatform.macOS;
  final result = await showAdaptiveDialog<bool>(
    context: context,
    builder: (dialogContext) => apple
        ? CupertinoAlertDialog(
            key: dialogKey,
            title: Text(title),
            content: Text(message),
            actions: [
              CupertinoDialogAction(
                key: cancelKey,
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(cancelLabel),
              ),
              CupertinoDialogAction(
                key: confirmKey,
                isDefaultAction: true,
                isDestructiveAction: destructive,
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(confirmLabel),
              ),
            ],
          )
        : AlertDialog(
            key: dialogKey,
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                key: cancelKey,
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(cancelLabel),
              ),
              FilledButton(
                key: confirmKey,
                style: destructive
                    ? FilledButton.styleFrom(
                        backgroundColor: Theme.of(dialogContext)
                            .colorScheme
                            .error,
                      )
                    : null,
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(confirmLabel),
              ),
            ],
          ),
  );
  return result ?? false;
}
