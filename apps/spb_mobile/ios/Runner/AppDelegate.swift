import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// 助手页固定状态提示的系统语音（§6.125 §11.41）。只念固定短句，不朗读
  /// 回复正文；缺语音包时 AVSpeechSynthesizer 会静默跳过，页面不受影响。
  private let statusSynthesizer = AVSpeechSynthesizer()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // 系统强调色（平台样式层）：读 `UIColor.tintColor`。
    //
    // ⚠️ 通道名必须与 Dart 侧 `kSystemAppearanceChannelName` 逐字一致；
    // 写错只会表现为 Dart 侧静默回退品牌主色。
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SystemAppearance") {
      let channel = FlutterMethodChannel(
        name: "com.atjog.spb/system_appearance",
        binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler { call, result in
        switch call.method {
        case "accentColor":
          var r: CGFloat = 0
          var g: CGFloat = 0
          var b: CGFloat = 0
          var a: CGFloat = 0
          if UIColor.tintColor.getRed(&r, green: &g, blue: &b, alpha: &a) {
            let argb = (UInt32((a * 255).rounded()) << 24)
              | (UInt32((r * 255).rounded()) << 16)
              | (UInt32((g * 255).rounded()) << 8)
              | UInt32((b * 255).rounded())
            result(Int(argb))
          } else {
            result(nil)
          }
        case "chromeBackgrounds":
          // 外壳表面色：`secondarySystemBackgroundColor`（系统分组列表底色）。
          // 只喂抽屉底，内容表面仍是品牌色板。
          //
          // 亮/暗两套都返回：应用可以强制主题亮度，那时系统外观与主题不一致。
          // 用 `resolvedColor(with:)` 解析动态色——直接 `getRed` 只会拿到当前
          // 外观那一份。
          var payload: [String: Any] = [:]
          if let light = AppDelegate.argb(UIColor.secondarySystemBackgroundColor, style: .light) {
            payload["light"] = light
          }
          if let dark = AppDelegate.argb(UIColor.secondarySystemBackgroundColor, style: .dark) {
            payload["dark"] = dark
          }
          result(payload)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SystemTts") {
      let channel = FlutterMethodChannel(
        name: "com.atjog.spb/system_tts",
        binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler { [weak self] call, result in
        switch call.method {
        case "speak":
          let args = call.arguments as? [String: Any]
          let text = (args?["text"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
          if !text.isEmpty {
            self?.speakStatus(text)
          }
          result(nil)
        case "stop":
          self?.stopStatus()
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
  }

  /// 把动态 `UIColor` 在指定外观下解析成 ARGB int。
  private static func argb(_ color: UIColor, style: UIUserInterfaceStyle) -> Int? {
    let traits = UITraitCollection(userInterfaceStyle: style)
    let resolved = color.resolvedColor(with: traits)
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 0
    guard resolved.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
    return Int(
      (UInt32((a * 255).rounded()) << 24)
        | (UInt32((r * 255).rounded()) << 16)
        | (UInt32((g * 255).rounded()) << 8)
        | UInt32((b * 255).rounded())
    )
  }

  private func speakStatus(_ text: String) {
    if statusSynthesizer.isSpeaking {
      statusSynthesizer.stopSpeaking(at: .immediate)
    }
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
    statusSynthesizer.speak(utterance)
  }

  private func stopStatus() {
    if statusSynthesizer.isSpeaking {
      statusSynthesizer.stopSpeaking(at: .immediate)
    }
  }
}
