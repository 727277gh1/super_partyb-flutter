import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_domain/spb_domain.dart';

import '../local_capability_runtime.dart';
import 'chat_providers.dart';
import 'network_providers.dart';
import 'platform_providers.dart';
import 'storage_providers.dart';

final localCapabilityRuntimeManagerProvider =
    Provider<LocalCapabilityRuntimeManager>((ref) {
      ProviderSubscription<ChatStreamController>? streamSubscription;
      String? streamUserId;
      ref.onDispose(() => streamSubscription?.close());
      final manager = LocalCapabilityRuntimeManager(
        api: LocalCapabilityApi(ref.watch(dioProvider)),
        identities: LocalCapabilityDeviceStore(),
        ledger: LocalCapabilityLedgerStore(ref.watch(appDatabaseProvider)),
        preferences: ref.watch(preferencesStoreProvider),
        bridge: ref.watch(localCapabilityPromptBridgeProvider),
        sse: ref.watch(sseClientProvider),
        setSseActive: (userId, active) async {
          if (!active) {
            if (streamUserId == userId) {
              streamSubscription?.close();
              streamSubscription = null;
              streamUserId = null;
            }
            return;
          }
          if (streamUserId != userId) {
            streamSubscription?.close();
            streamSubscription = ref.listen(
              chatStreamControllerProvider(userId),
              (_, _) {},
            );
            streamUserId = userId;
          }
          await ref
              .read(chatStreamControllerProvider(userId))
              .ensureConnected();
        },
        openUrl: (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
      );
      ref.onDispose(() => unawaited(manager.dispose()));
      return manager;
    });
