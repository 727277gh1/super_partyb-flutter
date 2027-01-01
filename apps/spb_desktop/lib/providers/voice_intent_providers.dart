import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_features/spb_features.dart';

/// 免手页的可消费唤醒接管请求，独立于一次性命令入口。
final handsFreeWakeIntentProvider = Provider<HandsFreeWakeIntent>((ref) {
  final intent = HandsFreeWakeIntent();
  ref.onDispose(intent.dispose);
  return intent;
});
