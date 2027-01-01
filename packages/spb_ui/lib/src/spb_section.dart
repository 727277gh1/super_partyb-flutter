import 'package:flutter/material.dart';

import 'section_title.dart';

/// 高亮小节标题与下方内容。标题自带间距，节间距交给外层布局。
class SpbSection extends StatelessWidget {
  const SpbSection({super.key, required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [SectionTitle(title, highlight: true), child],
  );
}
