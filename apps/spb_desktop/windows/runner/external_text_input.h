#ifndef RUNNER_EXTERNAL_TEXT_INPUT_H_
#define RUNNER_EXTERNAL_TEXT_INPUT_H_

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <cstdint>
#include <memory>
#include <string>

// 只保存窗口身份与焦点，不读取外部输入框正文。一次捕获至多发送一次粘贴。
class ExternalTextInput {
 public:
  void Handle(const flutter::MethodCall<flutter::EncodableValue>& call,
              std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
    if (call.method_name() == "capture") {
      target_ = ::GetForegroundWindow();
      focus_ = nullptr;
      DWORD pid = 0;
      const DWORD thread = ::GetWindowThreadProcessId(target_, &pid);
      GUITHREADINFO info = {};
      info.cbSize = sizeof(info);
      if (!target_ || pid == ::GetCurrentProcessId() ||
          !::GetGUIThreadInfo(thread, &info) || !info.hwndFocus) {
        target_ = nullptr;
        result->Success();
        return;
      }
      focus_ = info.hwndFocus;
      pid_ = pid;
      consumed_ = false;
      result->Success(flutter::EncodableValue(++generation_));
      return;
    }
    if (call.method_name() != "canPaste" && call.method_name() != "activate" &&
        call.method_name() != "validate" && call.method_name() != "paste") {
      result->NotImplemented();
      return;
    }
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (!args) {
      result->Success(flutter::EncodableValue(false));
      return;
    }
    const auto it = args->find(flutter::EncodableValue("target"));
    const int64_t generation = it == args->end() ? 0 : it->second.LongValue();
    bool ok = generation == generation_ && IsValid();
    if (ok && call.method_name() == "canPaste") {
      ok = ForegroundAllowed();
    } else if (ok && call.method_name() == "activate") {
      ok = ForegroundAllowed();
      if (ok) {
        // 前台锁拒绝时返回 false，绝不向未知前台窗口发送按键。
        ::SetForegroundWindow(target_);
        ok = ::GetForegroundWindow() == target_;
      }
    } else if (ok) {
      ok = FocusMatches() && ModifiersReleased();
      if (ok && call.method_name() == "paste") {
        INPUT keys[4] = {};
        for (auto& key : keys) key.type = INPUT_KEYBOARD;
        keys[0].ki.wVk = VK_CONTROL;
        keys[1].ki.wVk = 'V';
        keys[2].ki.wVk = 'V';
        keys[2].ki.dwFlags = KEYEVENTF_KEYUP;
        keys[3].ki.wVk = VK_CONTROL;
        keys[3].ki.dwFlags = KEYEVENTF_KEYUP;
        // 先消费编号，阻止重入/重试重复粘贴（即使系统只接收了部分事件）。
        consumed_ = true;
        ok = ::SendInput(4, keys, sizeof(INPUT)) == 4;
      }
    }
    result->Success(flutter::EncodableValue(ok));
  }

 private:
  bool IsValid() const {
    DWORD pid = 0;
    ::GetWindowThreadProcessId(target_, &pid);
    return !consumed_ && target_ && focus_ && ::IsWindow(target_) &&
           ::IsWindow(focus_) && pid == pid_ &&
           ::GetAncestor(focus_, GA_ROOT) == target_;
  }
  bool ForegroundAllowed() const {
    const HWND current = ::GetForegroundWindow();
    DWORD pid = 0;
    ::GetWindowThreadProcessId(current, &pid);
    return current == target_ || pid == ::GetCurrentProcessId();
  }
  bool FocusMatches() const {
    if (::GetForegroundWindow() != target_) return false;
    GUITHREADINFO info = {};
    info.cbSize = sizeof(info);
    const DWORD thread = ::GetWindowThreadProcessId(target_, nullptr);
    return ::GetGUIThreadInfo(thread, &info) && info.hwndFocus == focus_;
  }
  static bool ModifiersReleased() {
    for (int key : {VK_CONTROL, VK_MENU, VK_SHIFT, VK_LWIN, VK_RWIN}) {
      if (::GetAsyncKeyState(key) & 0x8000) return false;
    }
    return true;
  }
  HWND target_ = nullptr;
  HWND focus_ = nullptr;
  DWORD pid_ = 0;
  int64_t generation_ = 0;
  bool consumed_ = true;
};

#endif
