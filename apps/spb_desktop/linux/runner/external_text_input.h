#ifndef RUNNER_EXTERNAL_TEXT_INPUT_H_
#define RUNNER_EXTERNAL_TEXT_INPUT_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
#include <initializer_list>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#include <X11/Xatom.h>
#include <X11/keysym.h>
#include <dlfcn.h>
#include <unistd.h>
#endif

// Wayland 不伪装成可用；X11 只恢复原窗口，并要求原来的焦点控件仍然匹配。
class ExternalTextInput {
 public:
  explicit ExternalTextInput(GtkWindow* window) : window_(window) {}
  ~ExternalTextInput() {
#ifdef GDK_WINDOWING_X11
    if (xtst_) dlclose(xtst_);
#endif
  }

  FlValue* Handle(FlMethodCall* call) {
#ifdef GDK_WINDOWING_X11
    GdkDisplay* gdk = gdk_display_get_default();
    if (!GDK_IS_X11_DISPLAY(gdk)) return fl_value_new_null();
    Display* display = gdk_x11_display_get_xdisplay(gdk);
    const gchar* method = fl_method_call_get_name(call);
    gdk_x11_display_error_trap_push(gdk);
    FlValue* result = HandleX11(call, method, display);
    XSync(display, False);
    if (gdk_x11_display_error_trap_pop(gdk) != 0) {
      fl_value_unref(result);
      return fl_value_new_null();
    }
    return result;
#else
    return fl_value_new_null();
#endif
  }

 private:
  GtkWindow* window_;
#ifdef GDK_WINDOWING_X11
  using FakeKey = int (*)(Display*, unsigned int, int, unsigned long);
  void* xtst_ = nullptr;
  FakeKey fake_key_ = nullptr;
  Window target_ = 0;
  Window focus_ = 0;
  unsigned long pid_ = 0;
  int64_t generation_ = 0;
  bool consumed_ = true;

  static unsigned long Property(Display* display, Window window,
                                const char* name, Atom type) {
    Atom actual = 0;
    int format = 0;
    unsigned long count = 0, remaining = 0;
    unsigned char* bytes = nullptr;
    const int status = XGetWindowProperty(
        display, window, XInternAtom(display, name, False), 0, 1, False,
        type, &actual, &format, &count, &remaining, &bytes);
    unsigned long value = 0;
    if (status == Success && bytes && actual == type && format == 32 && count == 1)
      value = *reinterpret_cast<unsigned long*>(bytes);
    if (bytes) XFree(bytes);
    return value;
  }
  static Window Focus(Display* display) {
    Window window = 0;
    int revert = 0;
    XGetInputFocus(display, &window, &revert);
    return window;
  }
  static bool Descendant(Display* display, Window child, Window ancestor) {
    for (int depth = 0; child > 1 && depth < 64; ++depth) {
      if (child == ancestor) return true;
      Window root = 0, parent = 0;
      Window* children = nullptr;
      unsigned int count = 0;
      const auto ok = XQueryTree(display, child, &root, &parent, &children, &count);
      if (children) XFree(children);
      if (!ok || parent == child) return false;
      child = parent;
    }
    return false;
  }
  Window Active(Display* display) const {
    return Property(display, DefaultRootWindow(display), "_NET_ACTIVE_WINDOW", XA_WINDOW);
  }
  bool Allowed(Display* display) const {
    const Window active = Active(display);
    GdkWindow* own = gtk_widget_get_window(GTK_WIDGET(window_));
    return active == target_ || (own && active == GDK_WINDOW_XID(own));
  }
  bool Valid(Display* display) const {
    return !consumed_ && target_ > 1 && focus_ > 1 &&
        Property(display, target_, "_NET_WM_PID", XA_CARDINAL) == pid_ &&
        Descendant(display, focus_, target_);
  }
  bool FocusMatches(Display* display) const {
    return Active(display) == target_ && Focus(display) == focus_;
  }
  static bool ModifiersReleased(Display* display) {
    char keys[32] = {};
    XQueryKeymap(display, keys);
    for (const auto symbol : {XK_Control_L, XK_Control_R, XK_Shift_L, XK_Shift_R,
                              XK_Alt_L, XK_Alt_R, XK_Super_L, XK_Super_R}) {
      const KeyCode code = XKeysymToKeycode(display, symbol);
      if (code && (keys[code / 8] & (1 << (code % 8)))) return false;
    }
    return true;
  }
  FlValue* HandleX11(FlMethodCall* call, const gchar* method, Display* display) {
    if (g_str_equal(method, "capture")) {
      if (!xtst_) xtst_ = dlopen("libXtst.so.6", RTLD_LAZY | RTLD_LOCAL);
      if (xtst_) fake_key_ = reinterpret_cast<FakeKey>(dlsym(xtst_, "XTestFakeKeyEvent"));
      target_ = Active(display);
      focus_ = Focus(display);
      pid_ = target_ > 1 ? Property(display, target_, "_NET_WM_PID", XA_CARDINAL) : 0;
      consumed_ = false;
      if (!fake_key_ || !pid_ || pid_ == static_cast<unsigned long>(getpid()) || !Valid(display)) {
        consumed_ = true;
        return fl_value_new_null();
      }
      return fl_value_new_int(++generation_);
    }
    FlValue* args = fl_method_call_get_args(call);
    if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return fl_value_new_bool(false);
    FlValue* generation = fl_value_lookup_string(args, "target");
    if (!generation || fl_value_get_type(generation) != FL_VALUE_TYPE_INT ||
        fl_value_get_int(generation) != generation_ || !Valid(display)) return fl_value_new_bool(false);
    if (g_str_equal(method, "canPaste")) return fl_value_new_bool(Allowed(display));
    if (g_str_equal(method, "activate")) {
      if (!Allowed(display)) return fl_value_new_bool(false);
      XEvent event = {};
      event.xclient.type = ClientMessage;
      event.xclient.window = target_;
      event.xclient.message_type = XInternAtom(display, "_NET_ACTIVE_WINDOW", False);
      event.xclient.format = 32;
      event.xclient.data.l[0] = 1;
      event.xclient.data.l[1] = CurrentTime;
      return fl_value_new_bool(XSendEvent(display, DefaultRootWindow(display), False,
          SubstructureRedirectMask | SubstructureNotifyMask, &event) != 0);
    }
    const bool focused = FocusMatches(display) && ModifiersReleased(display);
    if (g_str_equal(method, "validate")) return fl_value_new_bool(focused);
    if (g_str_equal(method, "paste") && focused && fake_key_) {
      const KeyCode ctrl = XKeysymToKeycode(display, XK_Control_L);
      const KeyCode v = XKeysymToKeycode(display, XK_v);
      if (!ctrl || !v) return fl_value_new_bool(false);
      consumed_ = true;
      // 释放事件不能短路；即使按下失败也不能把 Ctrl 留在按下态。
      const bool a = fake_key_(display, ctrl, True, CurrentTime);
      const bool b = fake_key_(display, v, True, CurrentTime);
      const bool c = fake_key_(display, v, False, CurrentTime);
      const bool d = fake_key_(display, ctrl, False, CurrentTime);
      XFlush(display);
      return fl_value_new_bool(a && b && c && d);
    }
    return fl_value_new_bool(false);
  }
#endif
};

#endif
