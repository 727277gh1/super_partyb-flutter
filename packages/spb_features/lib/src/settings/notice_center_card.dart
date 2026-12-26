import 'package:flutter/material.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_ui/spb_ui.dart';

typedef NoticeCenterCard = NoticeCenterEntry;

class NoticeCenterEntry extends StatelessWidget {
  const NoticeCenterEntry({
    super.key,
    required this.center,
    required this.onTap,
  });

  final NoticeCenter center;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => StreamBuilder<NoticeSnapshot>(
    stream: center.changes,
    initialData: center.snapshot,
    builder: (context, snapshot) {
      final unread = (snapshot.data ?? center.snapshot).unread;
      return SpbCard.group(
        child: SpbListRow(
          leading: const Icon(Icons.notifications_outlined),
          title: const Text('通知中心'),
          subtitle: unread > 0 ? Text('$unread 条未读') : null,
          trailing: const Icon(Icons.chevron_right),
          onTap: onTap,
        ),
      );
    },
  );
}
