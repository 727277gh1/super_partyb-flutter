/// 用户孪生（Twin）页面族。
///
/// 页面只收回调、不碰 HTTP（同 `MemoryPage` / `HabitsPage` 的取向）；HTTP 与
/// 错误翻译在装配层，规则在 `spb_domain`。
library;

export 'twin_common.dart';
export 'twin_delegation_tab.dart';
export 'twin_page.dart';
export 'twin_profile_tab.dart';
export 'twin_watch_tab.dart';
