///|
/// Native helper (x11_icon.c): sets `_NET_WM_ICON` on this process's gpui
/// X11 window using the embedded `x11_icon_data.h` payload.
extern "C" fn mc_linux_apply_window_icon() -> Int = "mc_linux_apply_window_icon"

///|
/// Applies the window icon (titlebar / taskbar / alt-tab). Returns true when
/// the window was found and the property was set.
pub fn apply_window_icon() -> Bool {
  mc_linux_apply_window_icon() != 0
}
