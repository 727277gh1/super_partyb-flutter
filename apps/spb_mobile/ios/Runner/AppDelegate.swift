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
