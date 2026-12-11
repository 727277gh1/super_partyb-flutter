import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:spb_mobile/auth_deeplink.dart';

/// 静态快捷方式（长按图标「语音输入」）的平台配置与 Dart 常量一致性守卫。
///
/// ## 为什么需要这组断言
///
/// 一条快捷方式需要**四处**同时正确才生效，且任何一处错都是**静默失败**：
///
/// | 位置 | 错了的表现 |
/// |---|---|
/// | `res/xml/shortcuts.xml` | 长按图标没有这一项（ShortcutManager 丢弃） |
/// | manifest `<meta-data android.app.shortcuts>` | 同上，xml 存在也不读 |
/// | manifest intent-filter（scheme/host/path） | 点了回到首页，不打开输入页 |
/// | Dart `VoiceCommandUri` | 收到链接但不认，静默忽略 |
///
/// 这里把四处对起来读，把「改了 Dart 常量忘了改 xml」变成测试红灯。
void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml');
  final shortcuts = File('android/app/src/main/res/xml/shortcuts.xml');
  final shortcutStrings = File('android/app/src/main/res/values/strings.xml');
  final gradle = File('android/app/build.gradle.kts');

  test('manifest 注册 shortcuts.xml 且声明 voice 深链', () {
    expect(manifest.existsSync(), isTrue);
    final xml = manifest.readAsStringSync();

    expect(
      xml,
      contains('android:name="android.app.shortcuts"'),
      reason: '缺 meta-data 时长按图标只有「应用信息」',
    );
    expect(xml, contains('android:resource="@xml/shortcuts"'));
    expect(
      xml,
      contains('android:scheme="${VoiceCommandUri.scheme}"'),
      reason: 'scheme 与 VoiceCommandUri 不一致',
    );
    expect(
      xml,
      contains('android:host="${VoiceCommandUri.host}"'),
      reason: 'host 与 VoiceCommandUri 不一致',
    );
    expect(
      xml,
      contains('android:path="${VoiceCommandUri.path}"'),
      reason: 'path 与 VoiceCommandUri 不一致',
    );
  });

  test('shortcuts.xml 指向主 Activity、包名与 applicationId 一致', () {
    expect(shortcuts.existsSync(), isTrue, reason: '缺少 ${shortcuts.path}');
    // 注释里会解释为何不用临时页，只看真实元素才是有效断言。
    final xml = shortcuts.readAsStringSync().replaceAll(
      RegExp(r'<!--.*?-->', dotAll: true),
      '',
    );

    // 语音指令必须进主 engine：临时分享 engine 不装配唤醒控制器。
    expect(xml, contains('com.atjog.spb.spb_mobile.MainActivity'));
    expect(
      xml,
      isNot(contains('QuickCaptureActivity')),
      reason: '临时页没有采集控制器，点了会打开一个不会录音的输入框',
    );

    // targetPackage 在资源 XML 里不会做 ${applicationId} 替换，必须字面一致。
    expect(gradle.existsSync(), isTrue);
    final applicationId = RegExp(r'applicationId\s*=\s*"([^"]+)"')
        .firstMatch(gradle.readAsStringSync())
        ?.group(1);
    expect(applicationId, isNotNull, reason: '未能从 build.gradle.kts 读取包名');
    expect(
      xml,
      contains('android:targetPackage="$applicationId"'),
      reason: 'targetPackage 与 applicationId 不一致，快捷方式会被系统丢弃',
    );

    // data 必须与 Dart 侧完整地址完全一致。
    expect(xml, contains('android:data="${VoiceCommandUri.launch}"'));
  });

  test('快捷方式引用的文案与图标真实存在', () {
    expect(shortcutStrings.existsSync(), isTrue);
    final strings = shortcutStrings.readAsStringSync();
    final xml = shortcuts.readAsStringSync();

    for (final name in [
      'shortcut_voice_short',
      'shortcut_voice_long',
      'shortcut_voice_disabled',
    ]) {
      expect(
        strings,
        contains('<string name="$name">'),
        reason: '静态快捷方式的 label 只能是字符串资源，缺 $name 会让整条失效',
      );
      expect(xml, contains('@string/$name'));
    }

    final icon = RegExp(r'android:icon="@drawable/([^"]+)"')
        .firstMatch(xml)
        ?.group(1);
    expect(icon, isNotNull);
    expect(
      File('android/app/src/main/res/drawable/$icon.xml').existsSync(),
      isTrue,
      reason: '图标缺失会让 ShortcutManager 丢弃这条快捷方式',
    );
  });

  group('桌面小组件', () {
    File file(String path) => File('android/app/src/main/$path');

    final provider = file(
      'kotlin/com/atjog/spb/spb_mobile/VoiceCommandWidgetProvider.kt',
    );
    final layout = file('res/layout/widget_voice_command.xml');
    final info = file('res/xml/widget_voice_command_info.xml');

    /// 只读真实元素：注释里会提到各种 id/类名，不能算证据。
    String withoutComments(File f) => f.readAsStringSync().replaceAll(
      RegExp(r'<!--.*?-->', dotAll: true),
      '',
    );

    test('manifest 注册 receiver 并提供组件元数据', () {
      final xml = withoutComments(manifest);
      expect(
        xml,
        contains('android:name=".VoiceCommandWidgetProvider"'),
        reason: '没注册 receiver 时组件不会出现在选择器里',
      );
      expect(xml, contains('android.appwidget.action.APPWIDGET_UPDATE'));
      expect(xml, contains('android:name="android.appwidget.provider"'));
      expect(
        xml,
        contains('android:resource="@xml/widget_voice_command_info"'),
        reason: '元数据缺失时组件加进去是一片空白',
      );
      expect(
        xml,
        contains('android:exported="false"'),
        reason: '组件只应接受系统的显式广播，不给其他应用伪造更新的入口',
      );
    });

    test('组件点击复用 voice 深链，不另造一套地址', () {
      expect(provider.existsSync(), isTrue, reason: '缺少 ${provider.path}');
      final kotlin = withoutComments(provider);

      final uri = RegExp(r'VOICE_COMMAND_URI = "([^"]+)"')
          .firstMatch(kotlin)
          ?.group(1);
      expect(uri, isNotNull, reason: '未能从组件读取深链常量');
      expect(
        uri,
        VoiceCommandUri.launch,
        reason: '与 Dart 侧 VoiceCommandUri.launch 不一致，点了会回到首页',
      );

      // 必须交给主 Activity：临时分享页没有唤醒控制器。
      expect(kotlin, contains('MainActivity::class.java'));
      expect(kotlin, isNot(contains('QuickCaptureActivity')));
      // 点击只能用 PendingIntent；FLAG_IMMUTABLE 是 Android 12+ 的硬性要求。
      expect(kotlin, contains('PendingIntent.getActivity'));
      expect(kotlin, contains('PendingIntent.FLAG_IMMUTABLE'));
      // 组件不应自己开录音，也不应拉起前台服务。
      expect(kotlin, isNot(contains('MediaRecorder')));
      expect(kotlin, isNot(contains('startForegroundService')));
    });

    test('布局、元数据与 Kotlin 引用的 id 一致', () {
      expect(layout.existsSync(), isTrue, reason: '缺少 ${layout.path}');
      expect(info.existsSync(), isTrue, reason: '缺少 ${info.path}');
      final kotlin = withoutComments(provider);

      final layoutName = RegExp(r'R.layout.([A-Za-z0-9_]+)')
          .firstMatch(kotlin)
          ?.group(1);
      expect(layoutName, isNotNull, reason: '组件未指定 RemoteViews 布局');
      expect(
        withoutComments(info),
        contains('android:initialLayout="@layout/$layoutName"'),
        reason: '元数据指向的布局与 RemoteViews 用的不一致，加进去会是一片空白',
      );

      final clickIds = RegExp(r'setOnClickPendingIntent\(R.id.([A-Za-z0-9_]+)')
          .allMatches(kotlin)
          .map((m) => m.group(1)!)
          .toList();
      expect(clickIds, isNotEmpty, reason: '组件没有可点的区域就等于装饰');
      final layoutXml = withoutComments(layout);
      for (final id in clickIds) {
        expect(
          layoutXml,
          contains('android:id="@+id/$id"'),
          reason: 'Kotlin 挂点击的 $id 在布局里不存在，点了没反应',
        );
      }

      // RemoteViews 不支持 ConstraintLayout / 自定义控件；只做最小形状校验。
      for (final tag in ['FrameLayout', 'LinearLayout']) {
        expect(layoutXml, contains('<$tag'));
      }
    });

    test('组件不周期性刷新，文案资源存在', () {
      final infoXml = withoutComments(info);
      expect(
        infoXml,
        contains('android:updatePeriodMillis="0"'),
        reason: '非 0 会定期唤醒设备刷这个从不变化的点击目标',
      );
      expect(infoXml, contains('android:minWidth="110dp"'));
      expect(infoXml, contains('android:minHeight="40dp"'));

      final strings = shortcutStrings.readAsStringSync();
      final layoutXml = withoutComments(layout);
      for (final name in [
        'widget_voice_name',
        'widget_voice_title',
        'widget_voice_hint',
      ]) {
        expect(strings, contains('<string name="$name">'));
      }
      expect(withoutComments(manifest), contains('@string/widget_voice_name'));
      for (final name in ['widget_voice_title', 'widget_voice_hint']) {
        expect(layoutXml, contains('@string/$name'));
      }
    });
  });
}
