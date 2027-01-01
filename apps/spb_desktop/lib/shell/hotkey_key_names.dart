import 'package:flutter/services.dart' show KeyboardKey, PhysicalKeyboardKey;

/// 把 [HotkeyBinding.key] 的字符串键名映射到 `KeyboardKey`。
///
/// ## 为什么用显式映射表而不是 `LogicalKeyboardKey.findKeyByKeyId`
///
/// 后者需要**数字 keyId**，而从字符串（`'Space'`）拿 keyId 没有稳定 API
/// （`LogicalKeyboardKey` 的常量是编译期的，无法按名字反射）。显式映射表
/// 虽然要手写，但**支持哪些键一目了然**，且不会因 Flutter 版本变化而静默
/// 匹配到错误的键。
///
/// 返回 null 表示不支持该键名——调用方应提示用户换一个。
KeyboardKey? keyboardKeyForName(String name) {
  final upper = name.toUpperCase();
  return switch (upper) {
    'SPACE' => PhysicalKeyboardKey.space,
    'ENTER' => PhysicalKeyboardKey.enter,
    'TAB' => PhysicalKeyboardKey.tab,
    'ESCAPE' => PhysicalKeyboardKey.escape,
    'BACKQUOTE' => PhysicalKeyboardKey.backquote,
    'A' => PhysicalKeyboardKey.keyA,
    'B' => PhysicalKeyboardKey.keyB,
    'C' => PhysicalKeyboardKey.keyC,
    'D' => PhysicalKeyboardKey.keyD,
    'E' => PhysicalKeyboardKey.keyE,
    'F' => PhysicalKeyboardKey.keyF,
    'G' => PhysicalKeyboardKey.keyG,
    'H' => PhysicalKeyboardKey.keyH,
    'I' => PhysicalKeyboardKey.keyI,
    'J' => PhysicalKeyboardKey.keyJ,
    'K' => PhysicalKeyboardKey.keyK,
    'L' => PhysicalKeyboardKey.keyL,
    'M' => PhysicalKeyboardKey.keyM,
    'N' => PhysicalKeyboardKey.keyN,
    'O' => PhysicalKeyboardKey.keyO,
    'P' => PhysicalKeyboardKey.keyP,
    'Q' => PhysicalKeyboardKey.keyQ,
    'R' => PhysicalKeyboardKey.keyR,
    'S' => PhysicalKeyboardKey.keyS,
    'T' => PhysicalKeyboardKey.keyT,
    'U' => PhysicalKeyboardKey.keyU,
    'V' => PhysicalKeyboardKey.keyV,
    'W' => PhysicalKeyboardKey.keyW,
    'X' => PhysicalKeyboardKey.keyX,
    'Y' => PhysicalKeyboardKey.keyY,
    'Z' => PhysicalKeyboardKey.keyZ,
    '0' => PhysicalKeyboardKey.digit0,
    '1' => PhysicalKeyboardKey.digit1,
    '2' => PhysicalKeyboardKey.digit2,
    '3' => PhysicalKeyboardKey.digit3,
    '4' => PhysicalKeyboardKey.digit4,
    '5' => PhysicalKeyboardKey.digit5,
    '6' => PhysicalKeyboardKey.digit6,
    '7' => PhysicalKeyboardKey.digit7,
    '8' => PhysicalKeyboardKey.digit8,
    '9' => PhysicalKeyboardKey.digit9,
    _ => null,
  };
}
