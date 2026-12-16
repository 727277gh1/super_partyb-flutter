import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

import 'api_providers.dart';
import 'storage_providers.dart';
import 'sync_settings_providers.dart';

/// 触发一轮同步。
final runSyncActionProvider = Provider<RunSyncAction>((ref) {
  return () async {
    // 每次都重新读设置（同桌面端：用户可能刚改了范围/过滤）。
    final settings = await ref.read(loadSyncSettingsProvider)();

    final root = settings.localRoot;
    if (root == null || root.trim().isEmpty) {
      throw const PlatformError('未找到可用的同步目录');
    }

    final scope = settings.scope.toScope();
    final ufs = ref.read(ufsApiProvider);
    final useCase = DeliverableSyncUseCase(
      ufs: ufs,
      stateStore: ref.read(syncStateStoreProvider),
      sink: LocalFileSink(root),
      downloader: UfsFileDownloader(ufs),
    );

    return useCase.run(
      scope: scope,
      filter: settings.filter,
      sinceDays: settings.sinceDays,
    );
  };
});
