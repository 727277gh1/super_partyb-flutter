import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

/// 工单以 service-ops 为真源；仅在用户展开或打开工单通知时读取。
class SupportCasesPanel extends StatefulWidget {
  const SupportCasesPanel({super.key, required this.api, this.initialCaseRef});
  final SupportApi api;
  final String? initialCaseRef;
  @override
  State<SupportCasesPanel> createState() => _SupportCasesPanelState();
}

class _SupportCasesPanelState extends State<SupportCasesPanel> {
  final _body = TextEditingController();
  List<SupportCase> _cases = [];
  SupportCase? _detail;
  List<SupportCaseMessage> _messages = [];
  int _after = 0;
  bool _busy = false;
  bool _loaded = false;
  String? _error;
  final _drafts = <String, String>{};
  final _pendingWrites = <String, ({String fingerprint, String requestId})>{};

  @override
  void initState() {
    super.initState();
    if (widget.initialCaseRef != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _load(widget.initialCaseRef),
      );
    }
  }

  @override
  void didUpdateWidget(covariant SupportCasesPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialCaseRef != null &&
        widget.initialCaseRef != oldWidget.initialCaseRef) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _load(widget.initialCaseRef),
      );
    }
  }

  @override
  void dispose() {
    _body.dispose();
    super.dispose();
  }

  Future<void> _load([String? ref]) async {
    if (!mounted || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // 三个请求互不依赖（工单列表 / 当前工单详情 / 当前工单消息）：并发发出，
      // 否则串行 await 会把首屏拖成 3 个 RTT。
      final results = await Future.wait<Object?>([
        widget.api.list(),
        if (ref != null) widget.api.get(ref) else Future<Object?>.value(null),
        if (ref != null)
          widget.api.messages(ref)
        else
          Future<Object?>.value(null),
      ]);
      final cases = results[0] as List<SupportCase>;
      final detail = results[1] as SupportCase?;
      final page = results[2] as SupportCaseMessages?;
      if (!mounted) return;
      setState(() {
        _cases = cases;
        if (detail != null &&
            !cases.any((item) => item.caseRef == detail.caseRef)) {
          _cases = [detail, ...cases];
        }
        if (_detail?.caseRef != detail?.caseRef) {
          final previous = _detail?.caseRef;
          if (previous != null && _body.text.isNotEmpty) {
            _drafts[previous] = _body.text;
          }
          _body.text = _drafts.remove(detail?.caseRef) ?? '';
        }
        _detail = detail;
        _messages = page?.messages ?? [];
        _after = page?.nextAfterId ?? 0;
        _loaded = true;
      });
    } catch (_) {
      // 用可重试错误提示反馈；原始异常可能含用户正文或上游响应，不写入日志。
      if (mounted) setState(() => _error = '加载工单失败，请重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _more() async {
    final detail = _detail;
    if (detail == null || _busy || _after == 0) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final page = await widget.api.messages(detail.caseRef, afterId: _after);
      if (mounted) {
        setState(() {
          final ids = _messages.map((message) => message.id).toSet();
          _messages = [
            ..._messages,
            ...page.messages.where((message) => !ids.contains(message.id)),
          ];
          _after = page.nextAfterId;
        });
      }
    } catch (_) {
      // 保留已加载消息并提示重试，避免将可能含消息正文的异常写入日志。
      if (mounted) setState(() => _error = '加载消息失败，请重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _write() async {
    final detail = _detail;
    if (detail == null || _busy) return;
    final reopen = detail.status == 'closed' || detail.status == 'resolved';
    final body = _body.text.trim();
    if (!reopen && body.isEmpty) return;
    if (utf8.encode(body).length > 8192) {
      setState(() => _error = '补充信息不能超过 8192 字节。');
      return;
    }
    final fingerprint = jsonEncode([detail.caseRef, body, reopen]);
    var pending = _pendingWrites[detail.caseRef];
    if (pending == null || pending.fingerprint != fingerprint) {
      pending = (
        fingerprint: fingerprint,
        requestId:
            'support-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}',
      );
      _pendingWrites[detail.caseRef] = pending;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    var saved = false;
    try {
      await widget.api.writeMessage(
        detail.caseRef,
        requestId: pending.requestId,
        body: body,
        reopen: reopen,
      );
      _pendingWrites.remove(detail.caseRef);
      if (!mounted) return;
      _body.clear();
      saved = true;
    } catch (_) {
      // 显示错误并保留幂等 ID；不记录可能包含用户补充正文的请求异常。
      if (mounted) setState(() => _error = '提交失败，请重试；相同内容重试不会重复提交。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (saved && mounted) await _load(detail.caseRef);
  }

  Future<void> _resolve(bool resolved) async {
    final detail = _detail;
    if (detail == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    var saved = false;
    try {
      await widget.api.resolve(
        detail.caseRef,
        resolved: resolved,
        answerRevision: detail.assistant!.answerRevision,
      );
      saved = true;
    } catch (_) {
      // 结果未确认时提示重新读取权威状态，不暴露原始上游错误。
      if (mounted) setState(() => _error = '确认失败，请重新加载工单后重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (saved && mounted) await _load(detail.caseRef);
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    final reopen = detail?.status == 'closed' || detail?.status == 'resolved';
    final assistant = detail?.assistant;
    final canConfirm =
        detail?.status == 'waiting_user' &&
        assistant?.state == 'answered' &&
        assistant!.answer.isNotEmpty &&
        assistant.answerRevision.isNotEmpty;
    return SpbCard.group(
      child: SpbExpansionTile(
        key: ValueKey('support-cases-${widget.initialCaseRef ?? "list"}'),
        initiallyExpanded: widget.initialCaseRef != null,
        title: const Text('我的工单'),
        onExpansionChanged: (expanded) {
          if (expanded && !_loaded) _load(widget.initialCaseRef);
        },
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_busy) const LinearProgressIndicator(),
                if (_error != null) Text(_error!),
                TextButton(
                  onPressed: _busy ? null : () => _load(detail?.caseRef),
                  child: const Text('刷新工单'),
                ),
                if (_loaded && _cases.isEmpty)
                  const Text('暂无工单。如需帮助，请在对话中描述问题。'),
                for (final item in _cases)
                  ListTile(
                    title: Text(item.subject),
                    subtitle: Text('${item.status} · ${item.caseRef}'),
                    selected: detail?.caseRef == item.caseRef,
                    onTap: _busy ? null : () => _load(item.caseRef),
                  ),
                if (detail != null) ...[
                  const Divider(),
                  SelectableText(detail.description),
                  if (!canConfirm &&
                      _messages.isEmpty &&
                      (detail.assistant?.answer.isNotEmpty ?? false))
                    SelectableText(detail.assistant!.answer),
                  for (final message in _messages)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            message.authorType == 'user' ? '你' : '支持回复',
                            style: Theme.of(context).textTheme.labelMedium,
                          ),
                          SelectableText(message.body),
                        ],
                      ),
                    ),
                  if (_after > 0)
                    TextButton(
                      onPressed: _busy ? null : _more,
                      child: const Text('加载更多消息'),
                    ),
                  if (canConfirm) ...[
                    const Text('待确认的答复'),
                    SelectableText(assistant.answer),
                    Wrap(
                      spacing: 8,
                      children: [
                        TextButton(
                          onPressed: _busy ? null : () => _resolve(true),
                          child: const Text('已解决'),
                        ),
                        TextButton(
                          onPressed: _busy ? null : () => _resolve(false),
                          child: const Text('尚未解决'),
                        ),
                      ],
                    ),
                  ],
                  TextField(
                    controller: _body,
                    enabled: !_busy,
                    minLines: 2,
                    maxLines: 5,
                    maxLength: 8192,
                    decoration: const InputDecoration(labelText: '补充信息'),
                  ),
                  FilledButton(
                    onPressed: _busy ? null : _write,
                    child: Text(reopen ? '重新打开工单' : '发送补充'),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
