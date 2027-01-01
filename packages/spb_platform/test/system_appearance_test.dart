import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(kSystemAppearanceChannelName);

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    SpbSystemAppearance.debugSetAccentColor(null);
    SpbSystemAppearance.debugSetChrome(const SpbSystemChrome());
  });

  group('SpbSystemAppearance', () {
    test('通道名与原生侧逐字一致（改了必须同步四端原生代码）', () {
      expect(kSystemAppearanceChannelName, 'com.atjog.spb/system_appearance');
    });

    test('通道返回 ARGB int → 解析成 Color', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'accentColor');
            return 0xFF3584E4;
          });
      final color = await SpbSystemAppearance.debugProbeViaChannel();
      expect(color, const Color(0xFF3584E4));
    });

    test('通道返回 null（平台不提供）→ null', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => null);
      expect(await SpbSystemAppearance.debugProbeViaChannel(), isNull);
    });

    test('通道未注册（MissingPluginException）→ null，不抛', () async {
      expect(await SpbSystemAppearance.debugProbeViaChannel(), isNull);
    });

    test('通道抛错 → null，不抛', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'boom');
          });
      expect(await SpbSystemAppearance.debugProbeViaChannel(), isNull);
    });

    test('probe() 在任何平台都不抛（本机无系统色时为 null）', () async {
      await expectLater(SpbSystemAppearance.probe(), completes);
    });

    test('外壳表面色：通道返回亮/暗两套 → 解析成 SpbSystemChrome', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'chromeBackgrounds') {
              return {'light': 0xFFECECEC, 'dark': 0xFF1E1E1E};
            }
            return 0xFF3584E4;
          });
      final chrome = await SpbSystemAppearance.debugProbeChromeViaChannel();
      expect(chrome.light, const Color(0xFFECECEC));
      expect(chrome.dark, const Color(0xFF1E1E1E));
      expect(chrome.forBrightness(Brightness.light), const Color(0xFFECECEC));
      expect(chrome.forBrightness(Brightness.dark), const Color(0xFF1E1E1E));
    });

    test('外壳表面色：只给一侧 / 缺键 / 非 int 值都不抛，缺的那侧为 null', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (call) async => {'light': 0xFFF3F3F3, 'dark': 'oops'},
          );
      final chrome = await SpbSystemAppearance.debugProbeChromeViaChannel();
      expect(chrome.light, const Color(0xFFF3F3F3));
      expect(chrome.dark, isNull, reason: '非 int 当作未读到，回退品牌表面色');

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => null);
      final empty = await SpbSystemAppearance.debugProbeChromeViaChannel();
      expect(empty.light, isNull);
      expect(empty.dark, isNull);
    });

    test('外壳表面色：通道未注册（只实现了 accentColor）→ 两侧皆 null', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'chromeBackgrounds') {
              throw MissingPluginException();
            }
            return 0xFF3584E4;
          });
      final chrome = await SpbSystemAppearance.debugProbeChromeViaChannel();
      expect(chrome.light, isNull);
      expect(chrome.dark, isNull);
    });

    test('chromeSurfaceFor 按主题亮度取缓存值；未探测时为 null', () {
      expect(SpbSystemAppearance.chromeSurfaceFor(Brightness.light), isNull);
      SpbSystemAppearance.debugSetChrome(
        const SpbSystemChrome(
          light: Color(0xFFF2F2F7),
          dark: Color(0xFF1C1C1E),
        ),
      );
      expect(
        SpbSystemAppearance.chromeSurfaceFor(Brightness.light),
        const Color(0xFFF2F2F7),
      );
      expect(
        SpbSystemAppearance.chromeSurfaceFor(Brightness.dark),
        const Color(0xFF1C1C1E),
      );
    });

    test('debugSetAccentColor 直接写缓存', () {
      SpbSystemAppearance.debugSetAccentColor(const Color(0xFF112233));
      expect(SpbSystemAppearance.accentColor, const Color(0xFF112233));
      SpbSystemAppearance.debugSetAccentColor(null);
      expect(SpbSystemAppearance.accentColor, isNull);
    });
  });
}
