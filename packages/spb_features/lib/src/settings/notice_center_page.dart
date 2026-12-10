import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';

/// 两端共用站内通知中心；显示通知不会自动把别端的未读状态清掉。
class NoticeCenterPage extends StatefulWidget {
  const NoticeCenterPage({super.key, required this.center, this.onOpen});

  final NoticeCenter? center;
  final void Function(String route)? onOpen;

  @override
  State<NoticeCenterPage> createState() => _NoticeCenterPageState();
}

class _NoticeCenterPageState extends State<NoticeCenterPage> {
  bool _busy = false;
  String? _error;

  Future<void> _markRead({String? id}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.center!.markRead(
        ids: id == null ? const [] : [id],
        all: id == null,
      );
    } catch (_) {
      // 错误在通知中心内保留，用户可重试；不能先乐观清掉服务端未读状态。
      if (mounted) setState(() => _error = '标记已读失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<NoticeSnapshot>(
    stream: widget.center?.changes,
    initialData: widget.center?.snapshot,
    builder: (context, snapshot) {
      final state = snapshot.data;
      if (state == null) {
        return Scaffold(
          appBar: AppBar(title: const Text('通知中心')),
          body: const Center(child: Text('通知中心暂不可用')),
        );
      }
      final error = _error ?? state.error;
      return Scaffold(
        appBar: AppBar(
          title: const Text('通知中心'),
          actions: [
            IconButton(
              tooltip: '刷新通知',
              onPressed: widget.center!.refresh,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              if (error != null)
                Padding(
                  padding: const EdgeInsets.all(SpbSpacing.md),
                  child: Text(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              if (state.unread > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: SpbSpacing.md,
                  ),
                  child: Row(
                    children: [
                      Expanded(child: Text('${state.unread} 条未读')),
                      TextButton(
                        onPressed: _busy ? null : () => _markRead(),
                        child: const Text('全部标记已读'),
                      ),
                    ],
                  ),
                ),
              if (state.notices.isEmpty && error == null)
                const Expanded(child: Center(child: Text('暂无通知'))),
              if (state.notices.isNotEmpty)
                Expanded(
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(
                      horizontal: SpbSpacing.md,
                    ),
                    itemCount: state.notices.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final notice = state.notices[index];
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          notice.severity == 'info'
                              ? Icons.notifications_outlined
                              : Icons.warning_amber_outlined,
                          color: notice.isRead
                              ? null
                              : Theme.of(context).colorScheme.primary,
                        ),
                        title: Text(
                          '${notice.isRead ? '' : '● '}${notice.title}',
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(notice.displayBody(DateTime.now())),
                            Text(
                              (notice.updatedAt ?? notice.createdAt)
                                  .toLocal()
                                  .toString()
                                  .split('.')
                                  .first,
                            ),
                            Wrap(
                              children: [
                                if (notice.deepLinkGroupId != null &&
                                    widget.onOpen != null)
                                  TextButton(
                                    onPressed: () =>
                                        widget.onOpen!(notice.route),
                                    child: const Text('查看对话'),
                                  ),
                                if (!notice.isRead)
                                  TextButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _markRead(id: notice.id),
                                    child: const Text('标记已读'),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}
