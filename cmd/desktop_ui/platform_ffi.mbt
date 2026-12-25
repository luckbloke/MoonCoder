// 桌面平台 FFI：文件选择、IME 定位、窗口图标与 UTF-16 转换（从 main.mbt 拆出）。
/// mooncoder desktop chat window (gpui.mbt / win32-d3d11 backend)
/// Non-blocking async agent: the gpui message loop drives the MoonBit async
/// runtime via `@async.set_external_event_loop`, so sending a message streams
/// tokens live without freezing the UI.
///
/// Features: taskbar/titlebar icon via FFI, switchable color themes persisted
/// in mooncoder-ui.json, runtime slash commands for model/endpoint/api key,
/// full mouse interaction (model dropdown, send button, draggable scrollbar),
/// wrap-result caching and dirty-only presentation.

///|
/// ---- Platform FFI (implemented in desktop_stub.c for Windows and POSIX) ----

///|
/// Open a file-picker dialog. Fills the UTF-16LE buffer and returns 1 on
/// success, or 0 when cancelled/unavailable.
#borrow(buf)
extern "C" fn c_open_file_dialog(buf : FixedArray[Byte], out_chars : Int) -> Int = "desktop_open_file_dialog"

///|
fn desktop_pick_file() -> String {
  let buf : FixedArray[Byte] = FixedArray::make(4096, b'\x00')
  if c_open_file_dialog(buf, 2048) == 1 {
    desktop_utf16_to_string(buf, 2048)
  } else {
    ""
  }
}

///|
/// IME 定位（imm32 动态加载，stub 内实现）：设置合成窗 + 候选窗到客户区坐标。
/// 返回：1=两处都成功 0=IMM 拒绝/无上下文 -1=dll/函数不可用
extern "C" fn desktop_ime_set_caret(hwnd : Int64, x : Int, y : Int) -> Int = "desktop_ime_set_caret"

///|
/// Show/hide the horizontal resize cursor (IDC_SIZEWE) for the workspace
/// panel edge. The platform Cursor enum only exposes Arrow/PointingHand/Text,
/// so this goes through our own Win32 stub (no-op on POSIX).
extern "C" fn desktop_set_hresize_cursor(hwnd : Int64, on : Int) -> Int = "desktop_set_hresize_cursor"

///|
/// Cache of the main window HWND (updated by desktop_apply_icon on Windows).
let g_desktop_hwnd : Ref[Int64] = Ref(0L)

///|
/// Decode a UTF-16LE buffer (as filled by GetModuleFileNameW) into a String.
fn desktop_utf16_to_string(buf : FixedArray[Byte], nchars : Int) -> String {
  let sb = StringBuilder()
  let mut i = 0
  while i < nchars {
    let code = buf[i * 2].to_int() | (buf[i * 2 + 1].to_int() << 8)
    if code >= 0xD800 && code < 0xDC00 && i + 1 < nchars {
      let lo = buf[(i + 1) * 2].to_int() | (buf[(i + 1) * 2 + 1].to_int() << 8)
      if lo >= 0xDC00 && lo < 0xE000 {
        sb.write_char((((code - 0xD800) << 10) + (lo - 0xDC00) + 0x10000).unsafe_to_char())
        i += 2
        continue
      }
    }
    if code == 0 {
      break
    }
    sb.write_char(code.unsafe_to_char())
    i += 1
  }
  sb.to_string()
}

///|
/// Directory containing the running exe (no trailing backslash).
///
/// 实现收在根包 `@mooncoder.exe_dir()` 里：CLI 也要用同一个结果（日志与崩溃
/// 转储都落 exe 旁），两处各写一份 GetModuleFileNameW 迟早会分叉。
fn desktop_exe_dir() -> String {
  @mooncoder.exe_dir()
}

///|
/// 是否为盘符根目录（"D:"、"D:\"、"D:/"）。
/// 在这种目录启动时列目录会显示整盘根部的系统文件，作为工作区没有意义，
/// 因此调用方会回落到 exe 所在目录。
fn desktop_is_drive_root(path : String) -> Bool {
  let s = path.trim().to_owned()
  if !@mooncoder.is_windows() {
    return s == "/"
  }
  let n = s.length()
  if n != 2 && n != 3 {
    return false
  }
  let c0 = s.code_unit_at(0).to_int()
  let alpha = (c0 >= 0x41 && c0 <= 0x5A) || (c0 >= 0x61 && c0 <= 0x7A)
  if !alpha {
    return false
  }
  if s.code_unit_at(1).to_int() != 0x3A {
    return false
  }
  if n == 2 {
    return true
  }
  let c2 = s.code_unit_at(2).to_int()
  c2 == 0x5C || c2 == 0x2F
}

///|
/// One-shot attempt to apply the embedded icon (RT_GROUP_ICON id=1) to the
/// chat window. Returns false while the hwnd is not findable yet; the poll
/// loop retries until it succeeds. On POSIX the stub reports success
/// immediately and the hwnd stays 0.
extern "C" fn c_desktop_apply_icon() -> Int = "mc_desktop_apply_icon"

///|
extern "C" fn c_desktop_current_hwnd() -> Int64 = "mc_desktop_current_hwnd"

///|
fn desktop_apply_icon() -> Bool {
  if c_desktop_apply_icon() == 0 {
    return false
  }
  g_desktop_hwnd.val = c_desktop_current_hwnd()
  true
}

///|
/// ---- Embedded WebView2 browser (Windows; no-op stubs on POSIX) ----
extern "C" fn c_desktop_webview_available() -> Int = "desktop_webview_available"

///|
extern "C" fn c_desktop_webview_sync(
  x : Int,
  y : Int,
  w : Int,
  h : Int,
  visible : Int,
  bg_rgb : Int,
) -> Int = "desktop_webview_sync"

///|
#borrow(url)
extern "C" fn c_desktop_webview_navigate(url : Bytes) -> Int = "desktop_webview_navigate"

///|
extern "C" fn c_desktop_webview_reload() -> Int = "desktop_webview_reload"

///|
extern "C" fn c_desktop_webview_go_back() -> Int = "desktop_webview_go_back"

///|
extern "C" fn c_desktop_webview_go_forward() -> Int = "desktop_webview_go_forward"

///|
extern "C" fn c_desktop_webview_can_back() -> Int = "desktop_webview_can_back"

///|
extern "C" fn c_desktop_webview_can_forward() -> Int = "desktop_webview_can_forward"

///|
extern "C" fn c_desktop_webview_focus() -> Int = "desktop_webview_focus"

///|
extern "C" fn c_desktop_webview_focus_parent() -> Int = "desktop_webview_focus_parent"

///|
#borrow(out)
extern "C" fn c_desktop_webview_get_url(out : FixedArray[Byte], cap : Int) -> Int = "desktop_webview_get_url"

///|
#borrow(out)
extern "C" fn c_desktop_webview_get_title(out : FixedArray[Byte], cap : Int) -> Int = "desktop_webview_get_title"

///|
extern "C" fn c_desktop_webview_is_loading() -> Int = "desktop_webview_is_loading"

///|
extern "C" fn c_desktop_webview_state() -> Int = "desktop_webview_state"

///|
/// UTF-8 字符串转 NUL 结尾的 C 字符串。
fn desktop_utf8_cstr(s : String) -> Bytes {
  let b = @utf8.encode(s)
  let out : FixedArray[Byte] = FixedArray::make(b.length() + 1, b'\x00')
  out.blit_from_bytes(0, b, 0, b.length())
  Bytes::from_array(out)
}

///|
/// 解码定长字节缓冲（C 侧写入 UTF-8）为 String；非法 UTF-8 回落为空串。
fn desktop_utf8_buffer(buf : FixedArray[Byte], n : Int) -> String {
  if n <= 0 {
    return ""
  }
  let len = if n > buf.length() { buf.length() } else { n }
  let out : FixedArray[Byte] = FixedArray::make(len, b'\x00')
  buf.blit_to(out, len=len)
  try @utf8.decode(Bytes::from_array(out).exact_view()) catch { _ => "" }
}

///|
fn desktop_webview_available() -> Bool {
  c_desktop_webview_available() != 0
}

///|
fn desktop_webview_state() -> Int {
  c_desktop_webview_state()
}

///|
fn desktop_webview_sync(
  x : Int,
  y : Int,
  w : Int,
  h : Int,
  visible : Bool,
  bg_rgb : Int,
) -> Unit {
  ignore(
    c_desktop_webview_sync(x, y, w, h, if visible { 1 } else { 0 }, bg_rgb),
  )
}

///|
fn desktop_webview_navigate(url : String) -> Unit {
  ignore(c_desktop_webview_navigate(desktop_utf8_cstr(url)))
}

///|
fn desktop_webview_focus() -> Unit {
  ignore(c_desktop_webview_focus())
}

///|
fn desktop_webview_focus_parent() -> Unit {
  ignore(c_desktop_webview_focus_parent())
}

///|
fn desktop_webview_read_url() -> String {
  let buf : FixedArray[Byte] = FixedArray::make(4096, b'\x00')
  let n = c_desktop_webview_get_url(buf, 4096)
  desktop_utf8_buffer(buf, n)
}

///|
fn desktop_webview_read_title() -> String {
  let buf : FixedArray[Byte] = FixedArray::make(1024, b'\x00')
  let n = c_desktop_webview_get_title(buf, 1024)
  desktop_utf8_buffer(buf, n)
}
