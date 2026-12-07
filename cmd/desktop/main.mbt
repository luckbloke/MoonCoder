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
/// ---- Win32 FFI for icon setup & exe path ----

///|
extern "C" fn c_get_module_handle_w(name : Int64) -> Int64 = "GetModuleHandleW"

///|
extern "C" fn c_load_image_w(
  hinst : Int64,
  name : Int64,
  type_ : Int,
  cx : Int,
  cy : Int,
  flags : Int,
) -> Int64 = "LoadImageW"

///|
#borrow(title)
extern "C" fn c_find_window_w(cls : Int64, title : FixedArray[Byte]) -> Int64 = "FindWindowW"

///|
extern "C" fn c_send_message_w(hwnd : Int64, msg : Int, w : Int64, l : Int64) -> Int64 = "SendMessageW"

///|
#borrow(buf)
extern "C" fn c_get_module_file_name_w(
  hmod : Int64,
  buf : FixedArray[Byte],
  size : Int,
) -> Int = "GetModuleFileNameW"

///|
/// Open a file-picker dialog (comdlg32 loaded dynamically in desktop_stub.c).
/// Returns the chosen path, or "" when cancelled.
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
/// 缓存的主窗口 HWND（desktop_apply_icon 找到后写入）。
let g_desktop_hwnd : Ref[Int64] = Ref(0L)

///|
/// UTF-16LE bytes (NUL-terminated) for wide-char Win32 APIs.
fn desktop_utf16(s : String) -> FixedArray[Byte] {
  let out : Array[Byte] = []
  for ch in s {
    let code = ch.to_int()
    if code < 0x10000 {
      out.push((code & 0xFF).to_byte())
      out.push(((code >> 8) & 0xFF).to_byte())
    } else {
      let v = code - 0x10000
      let hi = 0xD800 + (v >> 10)
      let lo = 0xDC00 + (v & 0x3FF)
      out.push((hi & 0xFF).to_byte())
      out.push(((hi >> 8) & 0xFF).to_byte())
      out.push((lo & 0xFF).to_byte())
      out.push(((lo >> 8) & 0xFF).to_byte())
    }
  }
  out.push(b'\x00')
  out.push(b'\x00')
  let arr : FixedArray[Byte] = FixedArray::make(out.length(), b'\x00')
  for i, b in out {
    arr[i] = b
  }
  arr
}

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
fn desktop_exe_dir() -> String {
  let buf : FixedArray[Byte] = FixedArray::make(4096, b'\x00')
  let n = c_get_module_file_name_w(0L, buf, 2048)
  if n <= 0 || n >= 2048 {
    return "."
  }
  let full = desktop_utf16_to_string(buf, n)
  let bytes = @utf8.encode(full)
  // find last '\\' or '/'
  let mut cut = -1
  for i in 0..<bytes.length() {
    let b = bytes[i]
    if b == b'\\' || b == b'/' {
      cut = i
    }
  }
  if cut <= 0 {
    "."
  } else {
    bytes_to_string_prefix(bytes, cut)
  }
}

///|
fn bytes_to_string_prefix(b : Bytes, len : Int) -> String {
  let arr : FixedArray[Byte] = FixedArray::make(len, b'\x00')
  arr.blit_from_bytes(0, b, 0, len)
  try @utf8.decode(Bytes::from_array(arr).exact_view()) catch {
    _ => ""
  }
}

///|
/// One-shot attempt to apply the embedded icon (RT_GROUP_ICON id=1) to the
/// chat window. Returns false while the hwnd is not findable yet; the poll
/// loop retries until it succeeds.
fn desktop_apply_icon() -> Bool {
  let hwnd = c_find_window_w(0L, desktop_utf16("mooncoder desktop"))
  if hwnd == 0L {
    return false
  }
  g_desktop_hwnd.val = hwnd
  let hinst = c_get_module_handle_w(0L)
  // type=1 IMAGE_ICON; flags=0x40 LR_DEFAULTSIZE (0x10 would be LR_LOADFROMFILE!)
  let hbig = c_load_image_w(hinst, 1L, 1, 32, 32, 0x40)
  let hsmall = c_load_image_w(hinst, 1L, 1, 16, 16, 0x40)
  if hbig == 0L && hsmall == 0L {
    // resource missing/unusable; report done so we stop retrying
    return true
  }
  // WM_SETICON=0x80, wParam 1=ICON_BIG, 0=ICON_SMALL
  if hbig != 0L {
    ignore(c_send_message_w(hwnd, 0x80, 1L, hbig))
  }
  if hsmall != 0L {
    ignore(c_send_message_w(hwnd, 0x80, 0L, hsmall))
  }
  true
}

///|
/// ---- Themes ----

///|
struct Theme {
  name : String
  bg : @primitives.Color
  fg : @primitives.Color
  dim : @primitives.Color
  user : @primitives.Color
  ai : @primitives.Color
  sys : @primitives.Color
  input_box : @primitives.Color
  header : @primitives.Color
  border : @primitives.Color
  msg_user_bg : @primitives.Color
  msg_ai_bg : @primitives.Color
  accent : @primitives.Color // 主强调色（焦点边框 / 发送按钮 / 主按钮）
  danger : @primitives.Color // 危险/警示色（确认对话框 / 拒绝按钮）
  panel : @primitives.Color // 面板底色（比 bg 亮一档，用于卡片/侧栏）
}

///|
fn desktop_c(r : Int, g : Int, b : Int) -> @primitives.Color {
  @primitives.Color::rgba(r, g, b, 255).unwrap()
}

///|
fn desktop_themes() -> Array[Theme] {
  [
    Theme::{
      name: "default",
      bg: desktop_c(15, 17, 23),
      fg: desktop_c(232, 236, 244),
      dim: desktop_c(139, 148, 166),
      user: desktop_c(96, 165, 250),
      ai: desktop_c(74, 222, 128),
      sys: desktop_c(251, 191, 36),
      input_box: desktop_c(28, 32, 42),
      header: desktop_c(125, 211, 252),
      border: desktop_c(52, 60, 76),
      msg_user_bg: desktop_c(21, 26, 36),
      msg_ai_bg: desktop_c(18, 28, 24),
      accent: desktop_c(99, 102, 241),
      danger: desktop_c(239, 68, 68),
      panel: desktop_c(23, 26, 34),
    },
    Theme::{
      name: "midnight",
      bg: desktop_c(0, 0, 0),
      fg: desktop_c(240, 240, 240),
      dim: desktop_c(128, 128, 138),
      user: desktop_c(80, 180, 255),
      ai: desktop_c(120, 255, 150),
      sys: desktop_c(255, 200, 100),
      input_box: desktop_c(18, 18, 22),
      header: desktop_c(255, 255, 255),
      border: desktop_c(58, 58, 68),
      msg_user_bg: desktop_c(12, 12, 16),
      msg_ai_bg: desktop_c(10, 16, 12),
      accent: desktop_c(74, 158, 255),
      danger: desktop_c(229, 83, 75),
      panel: desktop_c(16, 16, 20),
    },
    Theme::{
      name: "solarized",
      bg: desktop_c(0, 43, 54),
      fg: desktop_c(147, 161, 161),
      dim: desktop_c(101, 123, 131),
      user: desktop_c(108, 180, 240),
      ai: desktop_c(133, 220, 150),
      sys: desktop_c(203, 180, 90),
      input_box: desktop_c(7, 54, 66),
      header: desktop_c(147, 161, 161),
      border: desktop_c(24, 74, 88),
      msg_user_bg: desktop_c(4, 52, 63),
      msg_ai_bg: desktop_c(3, 56, 56),
      accent: desktop_c(38, 139, 210),
      danger: desktop_c(220, 80, 70),
      panel: desktop_c(8, 58, 72),
    },
    Theme::{
      name: "light",
      bg: desktop_c(246, 247, 249),
      fg: desktop_c(31, 35, 41),
      dim: desktop_c(132, 140, 152),
      user: desktop_c(37, 99, 235),
      ai: desktop_c(22, 163, 74),
      sys: desktop_c(180, 83, 9),
      input_box: desktop_c(242, 244, 247),
      header: desktop_c(37, 99, 235),
      border: desktop_c(226, 229, 234),
      msg_user_bg: desktop_c(238, 244, 253),
      msg_ai_bg: desktop_c(243, 247, 244),
      accent: desktop_c(59, 130, 246),
      danger: desktop_c(220, 38, 38),
      panel: desktop_c(255, 255, 255),
    },
    Theme::{
      name: "forest",
      bg: desktop_c(18, 30, 22),
      fg: desktop_c(225, 235, 225),
      dim: desktop_c(140, 160, 145),
      user: desktop_c(130, 210, 255),
      ai: desktop_c(150, 240, 170),
      sys: desktop_c(240, 200, 130),
      input_box: desktop_c(32, 50, 38),
      header: desktop_c(160, 220, 170),
      border: desktop_c(52, 78, 60),
      msg_user_bg: desktop_c(26, 42, 31),
      msg_ai_bg: desktop_c(24, 46, 29),
      accent: desktop_c(110, 190, 140),
      danger: desktop_c(210, 90, 80),
      panel: desktop_c(26, 42, 32),
    },
    Theme::{
      name: "aurora",
      bg: desktop_c(12, 14, 28),
      fg: desktop_c(231, 235, 250),
      dim: desktop_c(142, 150, 184),
      user: desktop_c(129, 180, 255),
      ai: desktop_c(110, 231, 183),
      sys: desktop_c(253, 186, 116),
      input_box: desktop_c(25, 29, 50),
      header: desktop_c(196, 181, 253),
      border: desktop_c(54, 60, 96),
      msg_user_bg: desktop_c(20, 24, 43),
      msg_ai_bg: desktop_c(17, 30, 34),
      accent: desktop_c(139, 92, 246),
      danger: desktop_c(244, 114, 114),
      panel: desktop_c(21, 24, 40),
    },
    Theme::{
      name: "graphite",
      bg: desktop_c(28, 29, 31),
      fg: desktop_c(235, 235, 238),
      dim: desktop_c(152, 153, 158),
      user: desktop_c(186, 204, 230),
      ai: desktop_c(178, 214, 188),
      sys: desktop_c(222, 196, 150),
      input_box: desktop_c(40, 41, 44),
      header: desktop_c(214, 216, 222),
      border: desktop_c(68, 70, 75),
      msg_user_bg: desktop_c(35, 36, 39),
      msg_ai_bg: desktop_c(33, 37, 34),
      accent: desktop_c(148, 163, 184),
      danger: desktop_c(220, 100, 94),
      panel: desktop_c(34, 35, 38),
    },
  ]
}

///|
/// Look up a theme by name; unknown names fall back to `default`.
fn desktop_theme_by_name(name : String) -> Theme {
  let lower = desktop_ascii_lower(name)
  match desktop_find_theme(lower) {
    Some(t) => t
    None => desktop_default_theme()
  }
}

///|
fn desktop_find_theme(name : String) -> Theme? {
  for t in desktop_themes() {
    if t.name == name {
      return Some(t)
    }
  }
  None
}

///|
fn desktop_default_theme() -> Theme {
  match desktop_find_theme("default") {
    Some(t) => t
    None => abort("default theme missing")
  }
}

///|
/// Human-friendly names for the theme chips in the settings panel.
fn desktop_theme_label(name : String) -> String {
  match name {
    "default" => "默认"
    "midnight" => "午夜"
    "solarized" => "日光"
    "light" => "浅色"
    "forest" => "森林"
    "aurora" => "极光"
    "graphite" => "石墨"
    _ => name
  }
}

///|
fn desktop_ascii_lower(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c : Char = ch
    let code = c.to_int()
    if code >= 65 && code <= 90 {
      sb.write_char((code + 32).unsafe_to_char())
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// ---- Persisted UI config (mooncoder-ui.json) ----

///|
const DEFAULT_BASE_URL : String = "https://api.z.ai/api/coding/paas/v4"

///|
const DEFAULT_MODEL : String = "glm-5.3-flash"

///|
fn desktop_default_models() -> Array[String] {
  ["glm-5.3-flash", "glm-4.7", "glm-4.6", "deepseek-chat", "deepseek-reasoner"]
}

///|
fn desktop_default_dangerous() -> Array[String] {
  ["run_command", "write_file"]
}

///|
struct UiPrefs {
  theme : String
  base_url : String
  model : String
  api_key : String
  models : Array[String]
  workdir : String
  dangerous : Array[String] // 需要确认的危险工具名单（permissions.dangerous）
}

///|
/// Editable copy of the UI preferences while the settings dialog is open.
struct SettingsDraft {
  theme : String
  base_url : String
  api_key : String
  model : String
  models : Array[String]
  new_model : String
  field : Int // -1 none / 0 base_url / 1 api_key / 2 new model
  list_scroll : Int
  notice : String
}

///|
fn desktop_clone_models(models : Array[String]) -> Array[String] {
  let out : Array[String] = []
  for m in models {
    out.push(m)
  }
  out
}

///|
fn desktop_settings_draft(prefs : UiPrefs) -> SettingsDraft {
  SettingsDraft::{
    theme: prefs.theme,
    base_url: prefs.base_url,
    api_key: prefs.api_key,
    model: prefs.model,
    models: desktop_clone_models(prefs.models),
    new_model: "",
    field: -1,
    list_scroll: 0,
    notice: "",
  }
}

///|
fn desktop_model_index(models : Array[String], model : String) -> Int {
  let mut idx = -1
  for i, m in models {
    if m == model {
      idx = i
    }
  }
  idx
}

///|
fn desktop_ui_config_path(exe_dir : String) -> String {
  let beside_exe = exe_dir + "\\mooncoder-ui.json"
  if @mooncoder.js_path_exists(beside_exe) {
    beside_exe
  } else {
    "D:\\mooncoder\\dist\\mooncoder-ui.json"
  }
}

///|
/// Load prefs; every missing/malformed field falls back to defaults.
fn desktop_load_ui(exe_dir : String) -> UiPrefs {
  let path = desktop_ui_config_path(exe_dir)
  let mut prefs = UiPrefs::{
    theme: "default",
    base_url: DEFAULT_BASE_URL,
    model: DEFAULT_MODEL,
    api_key: "",
    models: desktop_default_models(),
    workdir: "",
    dangerous: desktop_default_dangerous(),
  }
  let content = @mooncoder.js_read_file(path)
  if content.has_prefix("ERROR") {
    return prefs
  }
  let parsed : @json.Json = try @json.parse(content) catch {
    _ => return prefs
  }
  match parsed {
    @json.Object(map) => {
      match map.get("theme") {
        Some(@json.String(s)) if s != "" => prefs = { ..prefs, theme: s }
        _ => ()
      }
      match map.get("base_url") {
        Some(@json.String(s)) if s != "" => prefs = { ..prefs, base_url: s }
        _ => ()
      }
      match map.get("model") {
        Some(@json.String(s)) if s != "" => prefs = { ..prefs, model: s }
        _ => ()
      }
      match map.get("api_key") {
        Some(@json.String(s)) => prefs = { ..prefs, api_key: s }
        _ => ()
      }
      match map.get("models") {
        Some(@json.Array(items)) => {
          let arr : Array[String] = []
          for it in items {
            match it {
              @json.String(s) if s != "" => arr.push(s)
              _ => ()
            }
          }
          if arr.length() > 0 {
            prefs = { ..prefs, models: arr }
          }
        }
        _ => ()
      }
      match map.get("workdir") {
        Some(@json.String(s)) => prefs = { ..prefs, workdir: s }
        _ => ()
      }
      match map.get("permissions") {
        Some(@json.Object(pm)) =>
          match pm.get("dangerous") {
            Some(@json.Array(items)) => {
              let arr : Array[String] = []
              for it in items {
                match it {
                  @json.String(s) if s != "" => arr.push(s)
                  _ => ()
                }
              }
              prefs = { ..prefs, dangerous: arr } // 允许清空（全部免确认）
            }
            _ => ()
          }
        _ => ()
      }
      // 显示名归一化：同 model ID 多厂商条目各自 name 必须唯一——
      // 仅当与已见条目重名时自动追加 " #2" 后缀（选中条目不受牵连改名）
      let seen : Array[String] = []
      let fixed : Array[String] = []
      let mut model_key = prefs.model
      for m in prefs.models {
        let d = desktop_model_display(m)
        let mut dup = false
        for s in seen {
          if s == d {
            dup = true
          }
        }
        if dup {
          let u = desktop_unique_display(seen, d)
          let m2 = if m.has_prefix("{") {
            desktop_json_set_name(m, u)
          } else {
            u
          }
          if d == model_key {
            model_key = u
          }
          seen.push(u)
          fixed.push(m2)
        } else {
          seen.push(d)
          fixed.push(m)
        }
      }
      prefs = { ..prefs, models: fixed, model: model_key }
      @mooncoder.log_append("load 归一化: model=\{prefs.model} entries=\{prefs.models.length()}")
      for m in prefs.models {
        let dm = desktop_model_display(m)
        let raw_len = m.length()
        let cut = if raw_len > 80 { 80 } else { raw_len }
        @mooncoder.log_append("  entry: \{dm} | raw=\{@mooncoder.js_substr(m, 0, cut)}")
      }
      // make sure the persisted model is selectable in the dropdown
      let mut found = false
      for m in prefs.models {
        if desktop_model_display(m) == prefs.model {
          found = true
        }
      }
      if !found {
        prefs.models.push(prefs.model)
      }
    }
    _ => ()
  }
  prefs
}

///|
fn desktop_save_ui(exe_dir : String, prefs : UiPrefs) -> Unit {
  let sb = StringBuilder()
  sb.write_string("{\"theme\":")
  sb.write_string(@mooncoder.json_escape(prefs.theme))
  sb.write_string(",\"base_url\":")
  sb.write_string(@mooncoder.json_escape(prefs.base_url))
  sb.write_string(",\"model\":")
  sb.write_string(@mooncoder.json_escape(prefs.model))
  sb.write_string(",\"api_key\":")
  sb.write_string(@mooncoder.json_escape(prefs.api_key))
  sb.write_string(",\"models\":[")
  for i, m in prefs.models {
    if i > 0 {
      sb.write_string(",")
    }
    sb.write_string(@mooncoder.json_escape(m))
  }
  sb.write_string("],\"workdir\":")
  sb.write_string(@mooncoder.json_escape(prefs.workdir))
  sb.write_string(",\"permissions\":{\"dangerous\":[")
  for i, d in prefs.dangerous {
    if i > 0 {
      sb.write_string(",")
    }
    sb.write_string(@mooncoder.json_escape(d))
  }
  sb.write_string("]}")
  sb.write_string("}")
  @mooncoder.js_write_file(exe_dir + "\\mooncoder-ui.json", sb.to_string())
}

///|
/// ---- Persisted sessions (mooncoder-sessions.json) ----

///|
struct Session {
  mut title : String
  msgs : Array[ChatMsg]
}

///|
/// Title of a session = first user message, clipped to 20 chars.
fn desktop_session_title(msgs : Array[ChatMsg]) -> String {
  for m in msgs {
    if m.role == "user" {
      let buf = StringBuilder()
      let mut n = 0
      for ch in m.text {
        if n >= 20 {
          break
        }
        buf.write_char(ch)
        n += 1
      }
      let s = buf.to_string().trim().to_owned()
      if s != "" {
        return s
      }
    }
  }
  "新会话"
}

///|
/// Load persisted sessions; any malformed content silently falls back to one
/// empty session. Never crashes.
fn desktop_load_sessions() -> (Array[Session], Int) {
  let sessions : Array[Session] = []
  let mut active = 0
  let content = @mooncoder.js_read_file(SESSIONS_PATH)
  if !content.has_prefix("ERROR") {
    let parsed : @json.Json? = try {
      Some(@json.parse(content))
    } catch {
      _ => None
    }
    match parsed {
      Some(@json.Object(map)) => {
        match map.get("active") {
          Some(@json.Number(n)) => active = n.to_int()
          _ => ()
        }
        match map.get("sessions") {
          Some(@json.Array(items)) =>
            for it in items {
              match it {
                @json.Object(sm) => {
                  let mut title = "新会话"
                  match sm.get("title") {
                    Some(@json.String(s)) => title = s
                    _ => ()
                  }
                  let msgs : Array[ChatMsg] = []
                  match sm.get("msgs") {
                    Some(@json.Array(ms)) =>
                      for m in ms {
                        match m {
                          @json.Object(mm) => {
                            let mut role = "sys"
                            let mut text = ""
                            match mm.get("role") {
                              Some(@json.String(s)) => role = s
                              _ => ()
                            }
                            match mm.get("text") {
                              Some(@json.String(s)) => text = s
                              _ => ()
                            }
                            msgs.push(desktop_msg(role, text))
                          }
                          _ => ()
                        }
                      }
                    _ => ()
                  }
                  sessions.push(Session::{ title, msgs })
                }
                _ => ()
              }
            }
          _ => ()
        }
      }
      _ => ()
    }
  }
  if sessions.length() == 0 {
    sessions.push(Session::{ title: "新会话", msgs: [] })
    active = 0
  }
  if active < 0 || active >= sessions.length() {
    active = sessions.length() - 1
  }
  (sessions, active)
}

///|
/// Serialize sessions; write failures are silently ignored.
fn desktop_save_sessions(sessions : Array[Session], active : Int) -> Unit {
  let sb = StringBuilder()
  sb.write_string("{\"active\":")
  sb.write_string(active.to_string())
  sb.write_string(",\"sessions\":[")
  for i, s in sessions {
    if i > 0 {
      sb.write_string(",")
    }
    sb.write_string("{\"title\":")
    sb.write_string(@mooncoder.json_escape(s.title))
    sb.write_string(",\"msgs\":[")
    for j, m in s.msgs {
      if j > 0 {
        sb.write_string(",")
      }
      sb.write_string("{\"role\":")
      sb.write_string(@mooncoder.json_escape(m.role))
      sb.write_string(",\"text\":")
      sb.write_string(@mooncoder.json_escape(m.text))
      sb.write_string("}")
    }
    sb.write_string("]}")
  }
  sb.write_string("]}")
  @mooncoder.js_write_file(SESSIONS_PATH, sb.to_string())
}

///|
/// ---- App state ----

///|
struct ChatMsg {
  role : String // "user" | "ai" | "sys"
  mut text : String
  mut reasoning : String // streaming 思考链（GLM reasoning_content）
  mut show_reasoning : Bool
  tool_log : Array[String] // 工具调用折叠区条目
  mut show_tools : Bool
}

///|
/// Cached wrap result. The cache key is a stable message slot, so streaming
/// deltas replace one entry instead of allocating a full-text key per frame.
struct WrapEntry {
  text : String
  lines : Array[String]
}

///|
/// Full-value ChatMsg constructor with defaults for old persisted data.
fn desktop_msg(role : String, text : String) -> ChatMsg {
  { role, text, reasoning: "", show_reasoning: false, tool_log: [], show_tools: true }
}

///|
/// Char count used by the reasoning collapse header (N 字).
fn desktop_char_count(s : String) -> Int {
  let mut n = 0
  for _c in s {
    n += 1
  }
  n
}

///|
/// Mask an API key for display (keep the last 4 characters).
fn desktop_mask_key(s : String) -> String {
  let n = desktop_char_count(s)
  if n == 0 {
    return ""
  }
  if n <= 4 {
    return "••••"
  }
  "••••••••" + @mooncoder.js_substr(s, n - 4, 4)
}

///|
/// Last path segment for compact workspace labels.
fn desktop_basename(path : String) -> String {
  let n = desktop_char_count(path)
  if n == 0 {
    return path
  }
  let mut cut = 0
  let mut i = 0
  for ch in path {
    if ch == '\\' || ch == '/' {
      cut = i + 1
    }
    i += 1
  }
  if cut <= 0 {
    path
  } else {
    @mooncoder.js_substr(path, cut, n - cut)
  }
}

///|
/// 待确认的危险操作：agent 任务在 `decision` 上等待，UI 线程写入结果。
struct ConfirmReq {
  name : String
  args : String
  decision : Ref[Int] // 0 等待 / 1 允许 / 2 总是允许 / 3 拒绝
}

///|
struct AppState {
  msgs : Array[ChatMsg]
  sessions : Array[Session]
  active_session : Int
  input : String
  busy : Bool
  busy_started : Double // GetTickCount64 ms when the current request started
  notice : String
  width : Double
  height : Double
  scale : Double
  scroll : Int // 行数向上回看的偏移（0 = 最新消息）
  theme : Theme
  input_focused : Bool
  sidebar_query : String // 侧栏会话搜索
  sidebar_search_focus : Bool
}

///|
/// Hit-testable regions + scrollbar geometry produced by the last scene build.
struct UiLayout {
  input_rect : @primitives.Rect
  send_rect : @primitives.Rect
  msgs_rect : @primitives.Rect
  track_rect : @primitives.Rect
  thumb_rect : @primitives.Rect
  scrollable : Int // total_lines - visible_lines
  dropdown_items : Array[(Int, @primitives.Rect)]
  panel_rect : @primitives.Rect
  tb_new_rect : @primitives.Rect
  tb_sessions_rect : @primitives.Rect
  tb_workspace_rect : @primitives.Rect
  sidebar_rect : @primitives.Rect
  sidebar_items : Array[(Int, @primitives.Rect)]
  sidebar_del_rects : Array[(Int, @primitives.Rect)] // 侧栏会话 ✕ 删除命中区
  workspace_rect : @primitives.Rect
  reasoning_headers : Array[(Int, @primitives.Rect)] // 思考过程折叠头（msg 索引）
  tool_headers : Array[(Int, @primitives.Rect)] // 工具调用折叠头（msg 索引）
  att_rect : @primitives.Rect // 附件按钮（输入区左侧）
  inp_ws_rect : @primitives.Rect // 工作区下拉按钮（输入区）
  inp_model_rect : @primitives.Rect // 模型下拉按钮（输入区）
  ws_panel_items : Array[(Int, @primitives.Rect)] // 子目录候选
  ws_panel_rect : @primitives.Rect
  model_panel_items : Array[(Int, @primitives.Rect)] // 输入区模型候选
  model_panel_rect : @primitives.Rect
  confirm_allow_rect : @primitives.Rect // 危险操作确认对话框按钮
  confirm_always_rect : @primitives.Rect
  confirm_deny_rect : @primitives.Rect
  exit_stop_rect : @primitives.Rect // 退出确认：停止任务并退出
  exit_cancel_rect : @primitives.Rect // 退出确认：取消
  help_panel_rect : @primitives.Rect // 帮助弹窗面板
  help_close_rect : @primitives.Rect // 帮助弹窗关闭按钮
  quick_prompts : Array[(String, @primitives.Rect)] // 空状态快捷提示胶囊（文本, 命中区）
  welcome_actions : Array[(Int, @primitives.Rect)] // 空状态快捷键胶囊（0 设置 / 1 新建 / 2 复制）
  tb_settings_rect : @primitives.Rect // 工具栏设置按钮
  menu_rects : Array[(Int, @primitives.Rect)] // 顶部菜单命中区
  sidebar_new_rect : @primitives.Rect // 侧栏新建会话
  sidebar_refresh_rect : @primitives.Rect // 侧栏刷新会话
  sidebar_search_rect : @primitives.Rect // 侧栏搜索框
  workspace_refresh_rect : @primitives.Rect // 工作区刷新按钮
  workspace_file_rects : Array[(String, @primitives.Rect)] // 工作区文件点击插入路径
  model_manage_rect : @primitives.Rect // 模型下拉里的“管理模型…”
  settings_panel_rect : @primitives.Rect
  settings_close_rect : @primitives.Rect
  settings_field_rects : Array[(Int, @primitives.Rect)] // 0 端点 / 1 key / 2 新模型
  settings_theme_rects : Array[(Int, @primitives.Rect)]
  settings_model_rects : Array[(Int, @primitives.Rect)]
  settings_model_del_rects : Array[(Int, @primitives.Rect)]
  settings_add_rect : @primitives.Rect
  settings_save_rect : @primitives.Rect
  settings_cancel_rect : @primitives.Rect
  settings_list_rect : @primitives.Rect
}

///|
fn desktop_default_layout() -> UiLayout {
  UiLayout::{
    input_rect: @primitives.Rect::new(0.0, 0.0, 1.0, 1.0).unwrap(),
    send_rect: @primitives.Rect::new(0.0, 0.0, 1.0, 1.0).unwrap(),
    msgs_rect: @primitives.Rect::new(0.0, 0.0, 1.0, 1.0).unwrap(),
    track_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    thumb_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    scrollable: 0,
    dropdown_items: [],
    panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tb_new_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tb_sessions_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tb_workspace_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    sidebar_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    sidebar_items: [],
    sidebar_del_rects: [],
    workspace_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    reasoning_headers: [],
    tool_headers: [],
    att_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    inp_ws_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    inp_model_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    ws_panel_items: [],
    ws_panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    model_panel_items: [],
    model_panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    confirm_allow_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    confirm_always_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    confirm_deny_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    exit_stop_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    exit_cancel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    help_panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    help_close_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    quick_prompts: [],
    welcome_actions: [],
    tb_settings_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    menu_rects: [],
    sidebar_new_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    sidebar_refresh_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    sidebar_search_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    workspace_refresh_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    workspace_file_rects: [],
    model_manage_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_close_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_field_rects: [],
    settings_theme_rects: [],
    settings_model_rects: [],
    settings_model_del_rects: [],
    settings_add_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_save_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_cancel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_list_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
  }
}

///|
/// Shared UI/loop context, mutated only from the main thread
/// (all MoonBit code runs on the main thread under the external event loop).
struct DesktopCtx {
  host : @native.Host
  window : @platform.WindowId
  state : Ref[AppState]
  dirty : Ref[Bool]
  done : Ref[Bool]
  ui : Ref[UiPrefs]
  fallback_key : String // resolved from env/secrets when json api_key is empty
  exe_dir : String
  icon_done : Ref[Bool]
  layout : Ref[UiLayout]
  hover : Ref[Bool] // any interactive element hovered (visual highlight)
  hover_pos : Ref[(@primitives.Point, Bool)] // last pointer position + inside window
  dropdown_open : Ref[Bool]
  scroll_drag : Ref[Double?] // grab offset inside the thumb while dragging
  wrap_cache : Ref[Map[String, WrapEntry]]
  cursor_kind : Ref[Int] // 0 arrow, 1 hand, 2 text
  sidebar_open : Ref[Bool]
  workspace_open : Ref[Bool]
  workspace_files : Ref[Array[String]]
  workspace_path : Ref[String]
  workspace_dirs : Ref[Array[String]] // 输入区工作区下拉的子目录候选
  panel_open : Ref[Int] // 0 关 / 1 工作区子目录下拉 / 2 输入区模型下拉
  settings_open : Ref[Bool]
  settings : Ref[SettingsDraft]
  help_open : Ref[Bool] // 帮助模态弹窗
  last_timer_sec : Ref[Int] // last rendered busy-seconds value
  last_wake_ms : Ref[Double] // repaint wake throttle (ms)
  poll_count : Ref[Int] // poll invocations (loop-liveness diagnostics)
  pending_confirm : Ref[ConfirmReq?] // 进行中的危险操作确认（None = 无）
  session_allow : Ref[Map[String, Bool]] // 本会话"总是允许"名单（仅内存）
  exit_confirm_open : Ref[Bool] // busy 中点 ✕ 的退出确认对话框
  resize_pending : Ref[Bool] // Resized 风暴节流：有待应用的新尺寸
  last_resize_ms : Ref[Double] // 最近一次 Resized 时间戳
  err_dumped : Ref[Bool] // present 失败时一次性导出诊断
  ime_logged : Ref[Bool] // IME FFI 异常返回只记一次日志
  blink_phase : Ref[Int] // 输入光标闪烁相位（驱动重绘）
  mut tg : @async.TaskGroup?
}

///|
/// gpui host loop integration for the MoonBit async runtime.
struct GpuiLoop {
  ctx : DesktopCtx
}

///|
/// Global wake target: FuncRef wakeups must be capture-free, so the wakeup
/// callback reads the host from this global instead of capturing it.
let g_wake_host : Ref[@native.Host?] = Ref(None)

///|
fn[T] desktop_required(result : Result[T, @diagnostics.FrameworkError]) -> T {
  match result {
    Ok(value) => value
    Err(error) => abort("\{error.operation()}: \{error.code().label()}")
  }
}

///|
const FONT_SIZE : Double = 15.0
const SMALL_SIZE : Double = 13.0
const LINE_HEIGHT : Double = 21.0
const MARGIN : Double = 16.0
const HEADER_H : Double = 40.0
const SEND_W : Double = 96.0
const TOOLBAR_H : Double = 46.0
const SIDEBAR_W : Double = 232.0
const WORKSPACE_W : Double = 240.0
const STATUS_H : Double = 26.0
const WELCOME_H : Double = 86.0
const SETTINGS_ROW_H : Double = 32.0
const SESSIONS_PATH : String = "D:\\mooncoder\\dist\\mooncoder-sessions.json"
// 统一间距栅格（视觉对齐迭代）：4 / 8 / 12 / 16 / 24
const SP_1 : Double = 4.0
const SP_2 : Double = 8.0
const SP_3 : Double = 12.0
const SP_4 : Double = 16.0
const SP_5 : Double = 24.0
// 消息排版
const MSG_PAD : Double = 10.0 // 消息底色块内边距
const MSG_GAP : Double = 12.0 // 消息之间的空隙
const ROLE_LABEL_H : Double = 16.0 // 角色名小字高度

///|
fn desktop_drop_last(text : String) -> String {
  let total = text.length()
  if total <= 0 {
    return ""
  }
  let buf = StringBuilder()
  let mut index = 0
  for ch in text {
    if index < total - 1 {
      buf.write_char(ch)
    }
    index += 1
  }
  buf.to_string()
}

///|
/// Rough monospace-ish advance estimate used for right-alignment.
/// CJK 感知：全角（≥ U+2E80）按 1.0×字号，其余按 0.55×字号。
fn desktop_text_width(text : String, size : Double) -> Double {
  let mut w = 0.0
  for ch in text {
    if ch.to_int() >= 0x2000 {
      w = w + size * 1.0
    } else {
      w = w + size * 0.55
    }
  }
  w
}

///|
fn desktop_wrap(text : String, max_units : Int) -> Array[String] {
  let lines : Array[String] = []
  let mut current = StringBuilder()
  let mut count = 0
  for ch in text {
    if ch == '\n' {
      lines.push(current.to_string())
      current = StringBuilder()
      count = 0
    } else if ch == '\r' || ch.to_int() == 0 {
      // drop control chars here so the per-frame render path never needs to
      // allocate sanitized copies of every visible line
    } else {
      current.write_char(ch)
      count += 1
      if count >= max_units {
        lines.push(current.to_string())
        current = StringBuilder()
        count = 0
      }
    }
  }
  lines.push(current.to_string())
  lines
}

///|
/// Wrapped lines cached by a stable slot id (message index + section) and
/// width. Streaming changes only the last message, so other entries are pure
/// cache hits and the streaming entry is replaced in place.
fn desktop_wrap_cached(
  ctx : DesktopCtx,
  slot : String,
  text : String,
  max_units : Int,
) -> Array[String] {
  let cache = ctx.wrap_cache
  let key = "\{slot}|\{max_units}"
  match cache.val.get(key) {
    Some(entry) =>
      if entry.text == text {
        entry.lines
      } else {
        let lines = desktop_wrap(text, max_units)
        cache.val.set(key, WrapEntry::{ text, lines })
        lines
      }
    None => {
      if cache.val.length() > 4096 {
        cache.val.clear()
      }
      let lines = desktop_wrap(text, max_units)
      cache.val.set(key, WrapEntry::{ text, lines })
      lines
    }
  }
}

///|
/// 仅按 '\n' 拆行（用于输入框多行渲染）。
fn desktop_split_lines(text : String) -> Array[String] {
  let lines : Array[String] = []
  let mut current = StringBuilder()
  for ch in text {
    if ch == '\n' {
      lines.push(current.to_string())
      current = StringBuilder()
    } else {
      current.write_char(ch)
    }
  }
  lines.push(current.to_string())
  lines
}

///|
/// 当前输入框高度（内部两行：按钮行 26px + 文本行随行数扩展）。
fn desktop_input_height(state : AppState) -> Double {
  let rows = desktop_split_lines(state.input).length()
  let visible = if rows < 1 { 1 } else if rows > 6 { 6 } else { rows }
  32.0 + visible.to_double() * LINE_HEIGHT + 6.0
}

///|
fn desktop_msg_prefix(role : String) -> String {
  match role {
    "user" => ""
    "ai" => ""
    _ => "• "
  }
}

///|
fn desktop_msg_lines(
  ctx : DesktopCtx,
  msg : ChatMsg,
  slot : Int,
  max_units : Int,
) -> Array[String] {
  let prefix = desktop_msg_prefix(msg.role)
  let text = if prefix == "" { msg.text } else { prefix + msg.text }
  desktop_wrap_cached(ctx, "\{slot}:b", text, max_units)
}

///|
/// Extra visual rows for the reasoning / tool-log fold sections of a message.
fn desktop_msg_extra_rows(
  ctx : DesktopCtx,
  msg : ChatMsg,
  slot : Int,
  max_units_small : Int,
) -> Int {
  let mut n = 0
  if msg.reasoning != "" {
    n += 1
    if msg.show_reasoning {
      n += desktop_wrap_cached(ctx, "\{slot}:r", msg.reasoning, max_units_small).length()
    }
  }
  if msg.tool_log.length() > 0 {
    n += 1
    if msg.show_tools {
      for i, entry in msg.tool_log {
        n += desktop_wrap_cached(ctx, "\{slot}:t\{i}", entry, max_units_small).length()
      }
    }
  }
  n
}

///|
fn desktop_total_lines(ctx : DesktopCtx, state : AppState, max_units : Int) -> Int {
  let max_units_small = (max_units.to_double() * FONT_SIZE / SMALL_SIZE).to_int().clamp(min=10, max=300)
  let mut total = 0
  for i, msg in state.msgs {
    // 用户/AI 消息额外占 1 行角色名 + 约 1 行消息间隙；系统消息仅间隙
    total += desktop_msg_lines(ctx, msg, i, max_units).length() + desktop_msg_extra_rows(ctx, msg, i, max_units_small) + (
      if msg.role == "sys" { 1 } else { 2 }
    )
  }
  total
}

///|
fn pt_in(rect : @primitives.Rect, p : @primitives.Point) -> Bool {
  rect.contains(p)
}

///|
/// Desired cursor for the current pointer position (0 arrow / 1 hand / 2 text).
fn desktop_cursor_for(ctx : DesktopCtx, p : @primitives.Point) -> Int {
  let l = ctx.layout.val
  // Confirm dialog is the topmost layer.
  if ctx.pending_confirm.val is Some(_) {
    if pt_in(l.confirm_allow_rect, p) ||
      pt_in(l.confirm_always_rect, p) ||
      pt_in(l.confirm_deny_rect, p) {
      return 1
    }
    return 0
  }
  // Settings dialog swallows everything behind it.
  if ctx.settings_open.val {
    for _, (_, r) in l.settings_field_rects {
      if pt_in(r, p) {
        return 2
      }
    }
    if pt_in(l.settings_close_rect, p) ||
      pt_in(l.settings_add_rect, p) ||
      pt_in(l.settings_save_rect, p) ||
      pt_in(l.settings_cancel_rect, p) ||
      pt_in(l.settings_list_rect, p) {
      return 1
    }
    for _, (_, r) in l.settings_theme_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_model_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_model_del_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    return 0
  }
  // Help modal swallows everything behind it.
  if ctx.help_open.val {
    if pt_in(l.help_close_rect, p) {
      return 1
    }
    return 0
  }
  if ctx.dropdown_open.val {
    for _, (_, r) in l.dropdown_items {
      if pt_in(r, p) {
        return 1
      }
    }
    if pt_in(l.model_manage_rect, p) {
      return 1
    }
    if pt_in(l.panel_rect, p) {
      return 0
    }
  }
  for _, (_, r) in l.menu_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  if pt_in(l.send_rect, p) ||
    pt_in(l.track_rect, p) ||
    pt_in(l.att_rect, p) ||
    pt_in(l.inp_ws_rect, p) ||
    pt_in(l.inp_model_rect, p) ||
    pt_in(l.tb_new_rect, p) ||
    pt_in(l.tb_sessions_rect, p) ||
    pt_in(l.tb_workspace_rect, p) ||
    pt_in(l.tb_settings_rect, p) ||
    pt_in(l.sidebar_new_rect, p) ||
    pt_in(l.sidebar_refresh_rect, p) ||
    pt_in(l.workspace_refresh_rect, p) {
    return 1
  }
  if pt_in(l.sidebar_search_rect, p) {
    return 2
  }
  for _, (_, r) in l.workspace_file_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.model_panel_items {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.ws_panel_items {
    if pt_in(r, p) {
      return 1
    }
  }
  // 空状态快捷提示胶囊 / 快捷键胶囊 → 手型
  for _, (_, r) in l.quick_prompts {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.welcome_actions {
    if pt_in(r, p) {
      return 1
    }
  }
  if pt_in(l.input_rect, p) {
    return 2
  }
  0
}

///|
/// Apply the hover cursor if it changed since the last frame.
fn desktop_update_cursor(ctx : DesktopCtx) -> Unit {
  let (p, inside) = ctx.hover_pos.val
  let want = if inside { desktop_cursor_for(ctx, p) } else { 0 }
  if want != ctx.cursor_kind.val {
    ctx.cursor_kind.val = want
    let cur = match want {
      1 => @platform.Cursor::PointingHand
      2 => @platform.Cursor::Text
      _ => @platform.Cursor::Arrow
    }
    ignore(ctx.host.set_cursor(cur))
  }
}

///|
/// Sanitize one line of text for the gpui legacy ABI / DirectWrite raster:
/// - 控制字符（\n \r \0 \t 及 U+2028/2029）→ 空格（present UNSUPPORTED）
/// - emoji / 变体选择符 / ZWJ（彩色字体回退 → UNSUPPORTED_COLOR）→ 删除
fn desktop_sanitize_line(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c : Char = ch
    let code = c.to_int()
    let bad = code == 0 ||
      code == 0x0A ||
      code == 0x0D ||
      code == 0x09 ||
      code == 0x2028 ||
      code == 0x2029 ||
      code >= 0x1F000 ||
      code == 0xFE0E ||
      code == 0xFE0F ||
      code == 0x200D ||
      code == 0x20E3
    if bad {
      if code == 0x0A || code == 0x0D || code == 0x09 {
        sb.write_char(' ')
      }
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
/// Build the whole frame: header bar, transcript, scrollbar, input + send.
fn desktop_scene(ctx : DesktopCtx) -> @scene.SceneSnapshot {
  let state = ctx.state.val
  let theme = state.theme
  let viewport = @primitives.Rect::new(0.0, 0.0, state.width, state.height).unwrap()
  let items : Array[@scene.SceneItem] = []
  let mut next_id : UInt64 = 2UL
  let push_quad = (
    bounds : @primitives.Rect,
    color : @primitives.Color,
  ) => {
    let id = next_id
    next_id += 1UL
    match
      @scene.SceneItem::quad(
        id,
        bounds,
        color,
        @scene.AffineTransform::identity(),
        1.0,
        None,
      ) {
      Ok(item) => items.push(item)
      Err(_) => ()
    }
  }
  // sanitize helper must live at top level; inline the call here
  let emit_text = (
    bounds : @primitives.Rect,
    label : String,
    size : Double,
    color : @primitives.Color,
  ) => {
    let id = next_id
    next_id += 1UL
    let safe = desktop_sanitize_line(label)
  // gpui legacy ABI limits: font ≤ 32px, ≤ 4096 UTF-8 bytes per text run
  let clamped_size = if size > 32.0 { 32.0 } else { size }
  let bounded = if safe.length() > 1000 {
    @mooncoder.js_substr(safe, 0, 1000) + "…"
  } else {
    safe
  }
    match
      @scene.SceneItem::text(
        id,
        bounds,
        bounded,
        clamped_size,
        color,
        @scene.AffineTransform::identity(),
        1.0,
        None,
      ) {
      Ok(item) => items.push(item)
      Err(_) => ()
    }
  }
  // ---- Base background ----
  push_quad(viewport, theme.bg)
  // ---- Top menu bar ----
  let (hp0, _) = ctx.hover_pos.val
  push_quad(
    @primitives.Rect::new(0.0, 0.0, state.width, HEADER_H).unwrap(),
    theme.panel,
  )
  // brand mark + wordmark
  let brand_rect = @primitives.Rect::new(MARGIN, 9.0, 22.0, 22.0).unwrap()
  push_quad(brand_rect, theme.accent)
  emit_text(
    @primitives.Rect::new(MARGIN + 5.0, 11.0, 18.0, 18.0).unwrap(),
    "M",
    14.0,
    desktop_c(255, 255, 255),
  )
  emit_text(
    @primitives.Rect::new(MARGIN + 28.0, 9.0, 140.0, 22.0).unwrap(),
    "mooncoder",
    16.0,
    theme.fg,
  )
  // menu items (文件 会话 视图 设置 帮助)
  let menu_labels : Array[String] = ["文件", "会话", "视图", "设置", "帮助"]
  let menu_rects : Array[(Int, @primitives.Rect)] = []
  let mut menu_x = MARGIN + 128.0
  for i, label in menu_labels {
    let mw = desktop_text_width(label, 12.0) + 22.0
    let mr = @primitives.Rect::new(menu_x, 6.0, mw, 28.0).unwrap()
    let mh = pt_in(mr, hp0)
    if mh {
      push_quad(mr, theme.msg_user_bg)
    }
    emit_text(
      @primitives.Rect::new(menu_x + 11.0, 11.0, mw - 16.0, 18.0).unwrap(),
      label,
      12.0,
      if mh { theme.header } else { theme.fg },
    )
    menu_rects.push((i, mr))
    menu_x = menu_x + mw
  }
  // 顶栏右侧：busy 计时 + 静态产品标识（模型 chip 已移除，模型管理走设置对话框
  // / 输入区「模型▾」/ /model 命令）
  let busy_secs = if state.busy {
    ((@mooncoder.js_now_ms() - state.busy_started) / 1000.0).to_int().clamp(min=0, max=100000)
  } else {
    0
  }
  if state.busy {
    let label = "● 生成中 · \{busy_secs}s"
    emit_text(
      @primitives.Rect::new(
        (state.width - MARGIN - 170.0 - desktop_text_width("MoonBit · Agent", 11.0)).clamp(min=MARGIN, max=100000.0),
        11.0,
        160.0,
        18.0,
      ).unwrap(),
      label,
      SMALL_SIZE,
      theme.sys,
    )
  }
  push_quad(
    @primitives.Rect::new(0.0, HEADER_H, state.width, 1.0).unwrap(),
    theme.border,
  )
  // ---- Toolbar (icon + label buttons) ----
  let sidebar_w = if ctx.sidebar_open.val { SIDEBAR_W } else { 0.0 }
  let workspace_w = if ctx.workspace_open.val { WORKSPACE_W } else { 0.0 }
  let toolbar_top = HEADER_H
  let notice_h = if state.notice != "" { 22.0 } else { 0.0 }
  if state.notice != "" {
    emit_text(
      @primitives.Rect::new(MARGIN, toolbar_top + TOOLBAR_H + 4.0, state.width - 2.0 * MARGIN, 18.0).unwrap(),
      state.notice,
      SMALL_SIZE,
      theme.sys,
    )
  }
  push_quad(
    @primitives.Rect::new(0.0, toolbar_top, state.width, TOOLBAR_H).unwrap(),
    theme.panel,
  )
  push_quad(
    @primitives.Rect::new(0.0, toolbar_top + TOOLBAR_H, state.width, 1.0).unwrap(),
    theme.border,
  )
  let btn_y = toolbar_top + 4.0
  let btn_h = TOOLBAR_H - 8.0
  let tb_new_rect = @primitives.Rect::new(MARGIN, btn_y, 78.0, btn_h).unwrap()
  let tb_sessions_rect = @primitives.Rect::new(MARGIN + 82.0, btn_y, 78.0, btn_h).unwrap()
  let tb_workspace_rect = @primitives.Rect::new(MARGIN + 164.0, btn_y, 78.0, btn_h).unwrap()
  let tb_settings_rect = @primitives.Rect::new(MARGIN + 246.0, btn_y, 78.0, btn_h).unwrap()
  let sess_active = ctx.sidebar_open.val
  let ws_active = ctx.workspace_open.val
  // 新建会话
  let new_hover = pt_in(tb_new_rect, hp0)
  if new_hover {
    push_quad(tb_new_rect, theme.msg_user_bg)
  }
  emit_text(
    @primitives.Rect::new(
      tb_new_rect.left(),
      btn_y + 4.0,
      22.0,
      18.0,
    ).unwrap(),
    "＋",
    16.0,
    if new_hover { theme.accent } else { theme.fg },
  )
  emit_text(
    @primitives.Rect::new(
      tb_new_rect.left() + (78.0 - desktop_text_width("新建会话", 10.0)) * 0.5,
      btn_y + 22.0,
      62.0,
      14.0,
    ).unwrap(),
    "新建会话",
    10.0,
    if new_hover { theme.header } else { theme.dim },
  )
  // 会话
  if sess_active {
    push_quad(tb_sessions_rect, theme.msg_user_bg)
    push_quad(
      @primitives.Rect::new(tb_sessions_rect.left() + 20.0, tb_sessions_rect.top() + btn_h - 2.0, 38.0, 2.0).unwrap(),
      theme.accent,
    )
  } else if pt_in(tb_sessions_rect, hp0) {
    push_quad(tb_sessions_rect, theme.msg_user_bg)
  }
  emit_text(
    @primitives.Rect::new(
      tb_sessions_rect.left(),
      btn_y + 4.0,
      22.0,
      18.0,
    ).unwrap(),
    "☰",
    15.0,
    if sess_active { theme.accent } else { theme.fg },
  )
  emit_text(
    @primitives.Rect::new(
      tb_sessions_rect.left() + (78.0 - desktop_text_width("会话", 10.0)) * 0.5,
      btn_y + 22.0,
      36.0,
      14.0,
    ).unwrap(),
    "会话",
    10.0,
    if sess_active { theme.header } else { theme.dim },
  )
  // 工作区
  if ws_active {
    push_quad(tb_workspace_rect, theme.msg_user_bg)
    push_quad(
      @primitives.Rect::new(tb_workspace_rect.left() + 20.0, tb_workspace_rect.top() + btn_h - 2.0, 38.0, 2.0).unwrap(),
      theme.accent,
    )
  } else if pt_in(tb_workspace_rect, hp0) {
    push_quad(tb_workspace_rect, theme.msg_user_bg)
  }
  emit_text(
    @primitives.Rect::new(
      tb_workspace_rect.left(),
      btn_y + 4.0,
      22.0,
      18.0,
    ).unwrap(),
    "▤",
    15.0,
    if ws_active { theme.accent } else { theme.fg },
  )
  emit_text(
    @primitives.Rect::new(
      tb_workspace_rect.left(),
      btn_y + 22.0,
      36.0,
      14.0,
    ).unwrap(),
    "工作区",
    10.0,
    if ws_active { theme.header } else { theme.dim },
  )
  // 设置（与其它按钮同一排版模板：图标 16px @ y+4，文字 10px @ y+22）
  let set_hover = pt_in(tb_settings_rect, hp0)
  if set_hover {
    push_quad(tb_settings_rect, theme.msg_user_bg)
  }
  emit_text(
    @primitives.Rect::new(
      tb_settings_rect.left(),
      btn_y + 4.0,
      22.0,
      18.0,
    ).unwrap(),
    "⚙",
    16.0,
    if set_hover { theme.accent } else { theme.fg },
  )
  emit_text(
    @primitives.Rect::new(
      tb_settings_rect.left(),
      btn_y + 22.0,
      36.0,
      14.0,
    ).unwrap(),
    "设置",
    10.0,
    if set_hover { theme.header } else { theme.dim },
  )
  // right side: product tag + scroll hint
  let tag_label = "MoonBit · Agent"
  emit_text(
    @primitives.Rect::new(
      (state.width - MARGIN - desktop_text_width(tag_label, 11.0) - 4.0).clamp(min=MARGIN, max=100000.0),
      btn_y + 14.0,
      desktop_text_width(tag_label, 11.0) + 8.0,
      16.0,
    ).unwrap(),
    tag_label,
    11.0,
    theme.dim,
  )
  if state.scroll > 0 {
    let hint = "↑ 回看 \{state.scroll} 行"
    emit_text(
      @primitives.Rect::new(
        (state.width - MARGIN - 140.0 - desktop_text_width(tag_label, 11.0)).clamp(min=MARGIN, max=100000.0),
        btn_y + 14.0,
        130.0,
        16.0,
      ).unwrap(),
      hint,
      11.0,
      theme.sys,
    )
  }
  // ---- Layout metrics (transcript width shrinks with sidebar/workspace) ----
  let transcript_top = toolbar_top + TOOLBAR_H + SP_2 + notice_h
  let content_left = MARGIN + sidebar_w
  let content_right = state.width - workspace_w - MARGIN - 14.0
  let input_height = desktop_input_height(state)
  let input_top = state.height - STATUS_H - input_height - SP_3
  let send_x = state.width - workspace_w - MARGIN - SEND_W
  let input_w = (send_x - 8.0 - content_left).clamp(min=80.0, max=100000.0)
  let box_rect = @primitives.Rect::new(content_left, input_top, input_w, input_height).unwrap()
  let send_rect = @primitives.Rect::new(send_x, input_top, SEND_W, input_height).unwrap()
  let msgs_rect = @primitives.Rect::new(
    content_left,
    transcript_top,
    (content_right - content_left).clamp(min=20.0, max=100000.0),
    (input_top - 10.0 - transcript_top).clamp(min=0.0, max=100000.0),
  ).unwrap()
  let track_rect = @primitives.Rect::new(
    state.width - workspace_w - 8.0,
    transcript_top,
    4.0,
    msgs_rect.size().height(),
  ).unwrap()
  // fixed welcome block: pinned to the top of the transcript, never scrolls
  let welcome_bottom = transcript_top + WELCOME_H
  let content_top = welcome_bottom
  let max_units = ((msgs_rect.size().width()) / (FONT_SIZE * 0.62)).to_int().clamp(min=10, max=200)
  let total_lines = desktop_total_lines(ctx, state, max_units)
  let visible = ((input_top - 10.0 - welcome_bottom) / LINE_HEIGHT).to_int()
  let max_scroll = if total_lines > visible && visible > 0 { total_lines - visible } else { 0 }
  let scroll = state.scroll.clamp(min=0, max=max_scroll)
  let track_h = track_rect.size().height()
  let thumb_h = if total_lines > 0 {
    ((track_h * visible.clamp(min=1, max=100000).to_double() / total_lines.to_double()).clamp(min=28.0, max=track_h))
  } else {
    track_h
  }
  // thumb 语义：scroll=0（最新）→ thumb 在底部；scroll 增大（回看历史）→ 上移
  let thumb_top = if max_scroll > 0 {
    track_rect.top() + (1.0 - scroll.to_double() / max_scroll.to_double()) * (track_h - thumb_h)
  } else {
    track_rect.top() + track_h - thumb_h
  }
  let thumb_rect = @primitives.Rect::new(track_rect.left(), thumb_top, 4.0, thumb_h).unwrap()
  // persist layout for hit-testing before rendering
  ctx.layout.val = UiLayout::{
    input_rect: box_rect,
    send_rect,
    msgs_rect,
    track_rect,
    thumb_rect,
    scrollable: max_scroll,
    dropdown_items: [],
    panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tb_new_rect,
    tb_sessions_rect,
    tb_workspace_rect,
    sidebar_rect: @primitives.Rect::new(0.0, toolbar_top, SIDEBAR_W, state.height - toolbar_top - STATUS_H).unwrap(),
    sidebar_items: [],
    sidebar_del_rects: [],
    workspace_rect: @primitives.Rect::new(state.width - WORKSPACE_W, toolbar_top, WORKSPACE_W, state.height - toolbar_top - STATUS_H).unwrap(),
    reasoning_headers: [],
    tool_headers: [],
    att_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    inp_ws_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    inp_model_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    ws_panel_items: [],
    ws_panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    model_panel_items: [],
    model_panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    confirm_allow_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    confirm_always_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    confirm_deny_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    exit_stop_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    exit_cancel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    help_panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    help_close_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    quick_prompts: [],
    welcome_actions: [],
    tb_settings_rect: tb_settings_rect,
    menu_rects,
    sidebar_new_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    sidebar_refresh_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    sidebar_search_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    workspace_refresh_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    workspace_file_rects: [],
    model_manage_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_close_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_field_rects: [],
    settings_theme_rects: [],
    settings_model_rects: [],
    settings_model_del_rects: [],
    settings_add_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_save_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_cancel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_list_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
  }
  // ---- Welcome block (fixed, does not scroll) / 空状态引导卡片 ----
  if state.msgs.length() == 0 {
    let avail_w = (content_right - content_left).clamp(min=60.0, max=100000.0)
    let avail_h = (input_top - SP_3 - transcript_top).clamp(min=60.0, max=100000.0)
    let card_w = 580.0.clamp(min=60.0, max=avail_w)
    let card_h = 348.0.clamp(min=60.0, max=avail_h)
    let cx = content_left + (avail_w - card_w) * 0.5
    let cy = transcript_top + (avail_h - card_h) * 0.5
    push_quad(
      @primitives.Rect::new(cx - 1.0, cy - 1.0, card_w + 2.0, card_h + 2.0).unwrap(),
      theme.border,
    )
    push_quad(@primitives.Rect::new(cx, cy, card_w, card_h).unwrap(), theme.panel)
    // soft accent strip on top
    push_quad(@primitives.Rect::new(cx, cy, card_w, 2.0).unwrap(), theme.accent)
    // icon tile
    let icon_size = 64.0
    let icon_x = cx + (card_w - icon_size) * 0.5
    let icon_y = cy + 26.0
    push_quad(
      @primitives.Rect::new(icon_x - 1.0, icon_y - 1.0, icon_size + 2.0, icon_size + 2.0).unwrap(),
      theme.accent,
    )
    push_quad(
      @primitives.Rect::new(icon_x, icon_y, icon_size, icon_size).unwrap(),
      theme.input_box,
    )
    emit_text(
      @primitives.Rect::new(icon_x + 20.0, icon_y + 15.0, 44.0, 42.0).unwrap(),
      "M",
      32.0,
      theme.accent,
    )
    let title = "全功能 Agent 客户端 · 模型 / 工具 / 会话"
    let title_w = desktop_text_width(title, 19.0)
    emit_text(
      @primitives.Rect::new(cx + (card_w - title_w) * 0.5, cy + 104.0, title_w + 8.0, 28.0).unwrap(),
      title,
      19.0,
      theme.fg,
    )
    let subtitle = "选择一个会话开始工作，或用下面的快捷方式快速操作"
    let sub_w = desktop_text_width(subtitle, SMALL_SIZE)
    emit_text(
      @primitives.Rect::new(cx + (card_w - sub_w) * 0.5, cy + 134.0, sub_w + 8.0, 20.0).unwrap(),
      subtitle,
      SMALL_SIZE,
      theme.dim,
    )
    // quick prompt chips (clickable -> fill input)
    let prompts : Array[String] = ["✦ 写一个爬虫程序", "✦ 分析这个项目", "✦ 修复一个 bug"]
    let chip_h = 30.0
    let chip_gap = SP_2
    let widths : Array[Double] = []
    let mut total_w = 0.0
    for p in prompts {
      let w = desktop_text_width(p, SMALL_SIZE) + SP_5
      widths.push(w)
      total_w = total_w + w
    }
    total_w = total_w + chip_gap * (prompts.length() - 1).to_double()
    let mut px = cx + (card_w - total_w) * 0.5
    let py = cy + 172.0
    let quick_rects : Array[(String, @primitives.Rect)] = []
    for i, p in prompts {
      let w = widths[i]
      let r = @primitives.Rect::new(px, py, w, chip_h).unwrap()
      let hovered = pt_in(r, hp0)
      push_quad(r, if hovered { theme.border } else { theme.input_box })
      emit_text(
        @primitives.Rect::new(px + SP_3, py + 5.0, w - 2.0 * SP_3, 20.0).unwrap(),
        p,
        SMALL_SIZE,
        if hovered { theme.header } else { theme.dim },
      )
      let clean = if p.has_prefix("✦ ") { @mooncoder.js_substr(p, 2, p.length() - 2) } else { p }
      quick_rects.push((clean, r))
      px = px + w + chip_gap
    }
    // keyboard shortcut hints (static chips)
    let keys : Array[String] = ["Ctrl+,  设置", "Ctrl+N  新建会话", "Ctrl+Shift+C  复制回复"]
    let kw : Array[Double] = []
    let mut ktotal = 0.0
    for k in keys {
      let w = desktop_text_width(k, 11.0) + 22.0
      kw.push(w)
      ktotal = ktotal + w
    }
    ktotal = ktotal + chip_gap * (keys.length() - 1).to_double()
    let mut kx = cx + (card_w - ktotal) * 0.5
    let ky = cy + 226.0
    let key_rects : Array[(Int, @primitives.Rect)] = []
    for i, k in keys {
      let w = kw[i]
      let kr = @primitives.Rect::new(kx, ky, w, 26.0).unwrap()
      let kh = pt_in(kr, hp0)
      push_quad(kr, if kh { theme.msg_user_bg } else { theme.bg })
      emit_text(
        @primitives.Rect::new(kx + 11.0, ky + 5.0, w - 16.0, 18.0).unwrap(),
        k,
        11.0,
        if kh { theme.header } else { theme.dim },
      )
      key_rects.push((i, kr))
      kx = kx + w + chip_gap
    }
    let hint = "提示：Ctrl+, 打开设置 · /settings 同效 · Esc 关闭面板"
    let hint_w = desktop_text_width(hint, 11.0)
    emit_text(
      @primitives.Rect::new(cx + (card_w - hint_w) * 0.5, cy + card_h - 38.0, hint_w + 8.0, 18.0).unwrap(),
      hint,
      11.0,
      theme.dim,
    )
    let lq = ctx.layout.val
    ctx.layout.val = { ..lq, quick_prompts: quick_rects, welcome_actions: key_rects }
  } else {
    emit_text(
      @primitives.Rect::new(content_left, transcript_top + 2.0, content_right - content_left, LINE_HEIGHT).unwrap(),
      "欢迎。输入消息并按 Enter 发送。",
      FONT_SIZE,
      theme.fg,
    )
    emit_text(
      @primitives.Rect::new(content_left, transcript_top + LINE_HEIGHT + SP_1, content_right - content_left, LINE_HEIGHT).unwrap(),
      "/config 查看配置 · /themes 查看配色 · Ctrl+, 打开设置",
      SMALL_SIZE,
      theme.dim,
    )
    emit_text(
      @primitives.Rect::new(content_left, transcript_top + LINE_HEIGHT + 22.0, content_right - content_left, LINE_HEIGHT).unwrap(),
      "菜单：会话 · 视图 · 设置 · 帮助（Esc 关闭面板）",
      SMALL_SIZE,
      theme.dim,
    )
  }
  // ---- Transcript (newest at the bottom, older lines scroll up) ----
  let rendered : Array[@scene.SceneItem] = []
  let reasoning_rects : Array[(Int, @primitives.Rect)] = []
  let tool_rects : Array[(Int, @primitives.Rect)] = []
  let max_units_small = (max_units.to_double() * FONT_SIZE / SMALL_SIZE).to_int().clamp(min=10, max=300)
  let mut row_y = input_top - 10.0 + scroll.to_double() * LINE_HEIGHT
  let total = state.msgs.length()
  let mut index = total
  let mut stop = false
  while index > 0 && !stop {
    index -= 1
    let msg = state.msgs[index]
    let lines = desktop_msg_lines(ctx, msg, index, max_units)
    let color = match msg.role {
      "user" => theme.user
      "ai" => theme.ai
      _ => theme.sys
    }
    let msg_bg = match msg.role {
      "user" => Some(theme.msg_user_bg)
      "ai" => Some(theme.msg_ai_bg)
      _ => None
    }
    // Build the full top-down row list: reasoning fold, tool fold, content.
    let rows : Array[(String, Double, @primitives.Color)] = []
    let mut reason_hdr = -1
    let mut tool_hdr = -1
    if msg.reasoning != "" {
      reason_hdr = rows.length()
      let head = if msg.show_reasoning {
        "▾ 思考过程"
      } else {
        "▸ 思考过程（\{desktop_char_count(msg.reasoning)} 字）"
      }
      rows.push((head, SMALL_SIZE, theme.dim))
      if msg.show_reasoning {
        for l in desktop_wrap_cached(ctx, "\{index}:r", msg.reasoning, max_units_small) {
          rows.push((l, SMALL_SIZE, theme.dim))
        }
      }
    }
    if msg.tool_log.length() > 0 {
      tool_hdr = rows.length()
      let head = if msg.show_tools {
        "▾ 工具调用（\{msg.tool_log.length()}）"
      } else {
        "▸ 工具调用（\{msg.tool_log.length()}）"
      }
      rows.push((head, SMALL_SIZE, theme.sys))
      if msg.show_tools {
        for ti, entry in msg.tool_log {
          for l in desktop_wrap_cached(ctx, "\{index}:t\{ti}", entry, max_units_small) {
            rows.push((l, SMALL_SIZE, theme.sys))
          }
        }
      }
    }
    for l in lines {
      rows.push((l, if msg.role == "sys" { SMALL_SIZE } else { FONT_SIZE }, color))
    }
    let content_height = rows.length().to_double() * LINE_HEIGHT
    // message background + role accent bar (always on the left)
    let role_label = match msg.role {
      "user" => "你"
      "ai" => "mooncoder"
      _ => ""
    }
    match msg_bg {
      Some(bg) => {
        let mut top = row_y - content_height - MSG_PAD * 2.0
        let mut height = content_height + MSG_PAD * 2.0
        if top < content_top {
          height = height - (content_top - top)
          top = content_top
        }
        if height > 0.0 {
          push_quad(
            @primitives.Rect::new(content_left - 6.0, top, content_right - content_left + 12.0, height).unwrap(),
            bg,
          )
          push_quad(
            @primitives.Rect::new(content_left - 6.0, top + 2.0, 3.0, (height - 4.0).clamp(min=0.0, max=100000.0)).unwrap(),
            color,
          )
          // 角色名（小圆点 + 小字，底色块上方）
          if role_label != "" && top - ROLE_LABEL_H - 2.0 >= content_top {
            push_quad(
              @primitives.Rect::new(content_left, top - ROLE_LABEL_H + 3.0, 6.0, 6.0).unwrap(),
              color,
            )
            emit_text(
              @primitives.Rect::new(content_left + 11.0, top - ROLE_LABEL_H - 2.0, 220.0, ROLE_LABEL_H).unwrap(),
              role_label,
              11.0,
              theme.dim,
            )
          }
        }
      }
      None => ()
    }
    row_y = row_y - MSG_PAD
    let mut ri = rows.length()
    while ri > 0 {
      ri -= 1
      let (txt, size, rcol) = rows[ri]
      let height = LINE_HEIGHT
      let top = row_y - height
      if top < content_top {
        stop = true
        break
      }
      // all messages are left-aligned (user kept its role color bar)
      let line_left = content_left
      let bounds = @primitives.Rect::new(
        line_left,
        top,
        (content_right - line_left + 2.0).clamp(min=1.0, max=100000.0),
        height,
      ).unwrap()
      let id = next_id
      next_id += 1UL
      // 同一 sanitize 通道：wrap 已拆行，但消息文本里的 emoji 仍需剔除
      let safe_txt = desktop_sanitize_line(txt)
      let safe_txt = if safe_txt.length() > 1000 {
        @mooncoder.js_substr(safe_txt, 0, 1000) + "…"
      } else {
        safe_txt
      }
      let clamped = if size > 32.0 { 32.0 } else { size }
      match
        @scene.SceneItem::text(
          id,
          bounds,
          safe_txt,
          clamped,
          rcol,
          @scene.AffineTransform::identity(),
          1.0,
          None,
        ) {
        Ok(item) => rendered.push(item)
        Err(_) => ()
      }
      // fold headers register their hit rects for pointer handling
      if ri == reason_hdr {
        reasoning_rects.push((index, bounds))
      }
      if ri == tool_hdr {
        tool_rects.push((index, bounds))
      }
      row_y = top
    }
    if stop {
      break
    }
    row_y = row_y - MSG_PAD - MSG_GAP
  }
  // rendered was collected newest-first; push reversed so ids ascend visually
  for i = rendered.length() - 1; i >= 0; i = i - 1 {
    items.push(rendered[i])
  }
  // register fold-header hit rects for pointer handling
  let l0 = ctx.layout.val
  ctx.layout.val = { ..l0, reasoning_headers: reasoning_rects, tool_headers: tool_rects }
  // ---- Input box + send button ----
  // 焦点时边框用 accent，失焦用灰色边框
  let border_color = if state.input_focused {
    theme.accent
  } else {
    theme.border
  }
  push_quad(
    @primitives.Rect::new(
      content_left - 1.0,
      input_top - 1.0,
      input_w + 2.0,
      input_height + 2.0,
    ).unwrap(),
    border_color,
  )
  push_quad(
    @primitives.Rect::new(content_left, input_top, input_w, input_height).unwrap(),
    theme.input_box,
  )
  if state.input_focused {
    push_quad(
      @primitives.Rect::new(content_left, input_top, input_w, 2.0).unwrap(),
      theme.accent,
    )
  }
  if state.input == "" {
    emit_text(
      @primitives.Rect::new(content_left + 12.0, input_top + 36.0, input_w - 24.0, 24.0).unwrap(),
      if state.busy { "正在生成回复…" } else { "输入消息，Enter 发送 · Shift+Enter 换行" },
      FONT_SIZE,
      theme.dim,
    )
  } else {
    let input_lines = desktop_split_lines(state.input)
    let mut li = 0
    for line in input_lines {
      emit_text(
        @primitives.Rect::new(
          content_left + 12.0,
          input_top + 36.0 + li.to_double() * LINE_HEIGHT,
          input_w - 24.0,
          LINE_HEIGHT,
        ).unwrap(),
        line,
        FONT_SIZE,
        theme.fg,
      )
      li += 1
    }
  }
  // 输入光标：按钮行之下的文本行内，跟随最后一行行尾；500ms 闪烁；busy 隐藏
  if state.input_focused && !state.busy {
    let ilines = desktop_split_lines(state.input)
    let last_line = ilines[ilines.length() - 1]
    let blink_on = ((@mooncoder.js_now_ms() / 500.0) % 2.0) < 1.0
    if blink_on {
      let caret_x = content_left + 12.0 + desktop_text_width(last_line, FONT_SIZE)
      let caret_r = @primitives.Rect::new(
        caret_x,
        input_top + 36.0 + (ilines.length() - 1).to_double() * LINE_HEIGHT + 2.0,
        2.0,
        LINE_HEIGHT - 4.0,
      ).unwrap()
      push_quad(caret_r, theme.accent)
    }
  }
  // send button: enabled when idle with input (accent fill + white text);
  // shows 生成中 (disabled) while busy; disabled = gray
  let send_enabled = !state.busy && state.input != ""
  let send_white = desktop_c(255, 255, 255)
  let send_bg = if state.busy {
    theme.input_box
  } else if send_enabled {
    theme.accent
  } else {
    theme.border
  }
  let send_fg = if state.busy || !send_enabled { theme.dim } else { send_white }
  push_quad(send_rect, send_bg)
  if send_enabled {
    push_quad(
      @primitives.Rect::new(send_x + 2.0, input_top + 2.0, SEND_W - 4.0, 2.0).unwrap(),
      theme.header,
    )
  }
  emit_text(
    @primitives.Rect::new(send_x + 20.0, input_top + input_height * 0.5 - 11.0, SEND_W - 28.0, 22.0).unwrap(),
    if state.busy { "生成中…" } else { "发送 ↵" },
    FONT_SIZE,
    send_fg,
  )
  // ---- Scrollbar ----
  if max_scroll > 0 {
    push_quad(track_rect, theme.border)
    push_quad(thumb_rect, if ctx.scroll_drag.val != None { theme.header } else { theme.dim })
  }
  // ---- Input-row tool buttons: 附件 / 工作区▾ / 模型▾（输入框容器内部首行）----
  let btnrow_y = input_top + 5.0
  let att_rect = @primitives.Rect::new(content_left + 8.0, btnrow_y, 70.0, 22.0).unwrap()
  let inp_ws_rect = @primitives.Rect::new(content_left + 84.0, btnrow_y, 110.0, 22.0).unwrap()
  let inp_model_rect = @primitives.Rect::new(content_left + 200.0, btnrow_y, 128.0, 22.0).unwrap()
  let ws_open = ctx.panel_open.val == 1
  let mdl_open = ctx.panel_open.val == 2
  push_quad(
    att_rect,
    if pt_in(att_rect, hp0) { theme.border } else { theme.panel },
  )
  emit_text(
    @primitives.Rect::new(content_left + 10.0, btnrow_y + 3.0, 58.0, 16.0).unwrap(),
    "⊕ 附件",
    SMALL_SIZE,
    if pt_in(att_rect, hp0) { theme.header } else { theme.fg },
  )
  push_quad(
    inp_ws_rect,
    if pt_in(inp_ws_rect, hp0) || ws_open { theme.border } else { theme.panel },
  )
  emit_text(
    @primitives.Rect::new(content_left + 86.0, btnrow_y + 3.0, 100.0, 16.0).unwrap(),
    "▤ " + desktop_basename(ctx.workspace_path.val),
    11.0,
    if ws_open { theme.header } else { theme.fg },
  )
  push_quad(
    inp_model_rect,
    if pt_in(inp_model_rect, hp0) || mdl_open { theme.border } else { theme.panel },
  )
  emit_text(
    @primitives.Rect::new(content_left + 202.0, btnrow_y + 3.0, 118.0, 16.0).unwrap(),
    "◈ \{ctx.ui.val.model} ▾",
    11.0,
    if mdl_open { theme.header } else { theme.fg },
  )
  // character count + keyboard hint on the right of the tool row（容器内右侧）
  if state.input != "" {
    let count = "\{desktop_char_count(state.input)} 字"
    emit_text(
      @primitives.Rect::new(
        (content_left + input_w - desktop_text_width(count, 11.0) - 12.0).clamp(min=content_left, max=100000.0),
        btnrow_y + 4.0,
        100.0,
        16.0,
      ).unwrap(),
      count,
      11.0,
      theme.dim,
    )
  }
  // ---- Sessions sidebar (left) ----
  let sidebar_item_rects : Array[(Int, @primitives.Rect)] = []
  let mut sidebar_new_rect = @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap()
  let mut sidebar_refresh_rect = @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap()
  let mut sidebar_search_rect = @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap()
  if ctx.sidebar_open.val {
    let panel_top = toolbar_top + TOOLBAR_H
    let panel_h = (state.height - panel_top - STATUS_H).clamp(min=0.0, max=100000.0)
    push_quad(
      @primitives.Rect::new(0.0, panel_top, SIDEBAR_W, panel_h).unwrap(),
      theme.panel,
    )
    push_quad(
      @primitives.Rect::new(SIDEBAR_W, panel_top, 1.0, panel_h).unwrap(),
      theme.border,
    )
    // tabs: 会话（唯一标签；工具/宏已移除）
    let tabs : Array[String] = ["会话"]
    let mut tx = 14.0
    for ti, label in tabs {
      let tw = desktop_text_width(label, 12.0) + 20.0
      let active = ti == 0
      emit_text(
        @primitives.Rect::new(tx + 10.0, panel_top + 10.0, tw - 12.0, 18.0).unwrap(),
        label,
        12.0,
        if active { theme.header } else { theme.dim },
      )
      if active {
        push_quad(
          @primitives.Rect::new(tx + 6.0, panel_top + 30.0, tw - 14.0, 2.0).unwrap(),
          theme.accent,
        )
      }
      tx = tx + tw
    }
    emit_text(
      @primitives.Rect::new(SIDEBAR_W - 54.0, panel_top + 10.0, 44.0, 18.0).unwrap(),
      "\{state.sessions.length()}",
      11.0,
      theme.dim,
    )
    // new + refresh buttons
    sidebar_new_rect = @primitives.Rect::new(12.0, panel_top + 42.0, 96.0, 30.0).unwrap()
    let new_hover = pt_in(sidebar_new_rect, hp0)
    push_quad(sidebar_new_rect, if new_hover { theme.border } else { theme.msg_user_bg })
    emit_text(
      @primitives.Rect::new(24.0, panel_top + 49.0, 76.0, 18.0).unwrap(),
      "＋ 新建",
      SMALL_SIZE,
      if new_hover { theme.header } else { theme.fg },
    )
    sidebar_refresh_rect = @primitives.Rect::new(114.0, panel_top + 42.0, 34.0, 30.0).unwrap()
    let ref_hover = pt_in(sidebar_refresh_rect, hp0)
    push_quad(sidebar_refresh_rect, if ref_hover { theme.border } else { theme.msg_user_bg })
    emit_text(
      @primitives.Rect::new(123.0, panel_top + 48.0, 20.0, 18.0).unwrap(),
      "↻",
      14.0,
      if ref_hover { theme.header } else { theme.fg },
    )
    // search box
    sidebar_search_rect = @primitives.Rect::new(12.0, panel_top + 80.0, SIDEBAR_W - 24.0, 30.0).unwrap()
    let search_focus = state.sidebar_search_focus
    push_quad(
      @primitives.Rect::new(11.0, panel_top + 79.0, SIDEBAR_W - 22.0, 32.0).unwrap(),
      if search_focus { theme.accent } else { theme.border },
    )
    push_quad(sidebar_search_rect, theme.bg)
    let search_text = if state.sidebar_query == "" { "搜索会话…" } else { state.sidebar_query }
    emit_text(
      @primitives.Rect::new(22.0, panel_top + 87.0, SIDEBAR_W - 48.0, 18.0).unwrap(),
      search_text,
      SMALL_SIZE,
      if state.sidebar_query == "" { theme.dim } else { theme.fg },
    )
    if search_focus {
      push_quad(
        @primitives.Rect::new(
          (22.0 + desktop_text_width(state.sidebar_query, SMALL_SIZE) + 1.0).clamp(min=22.0, max=SIDEBAR_W - 26.0),
          panel_top + 86.0,
          1.0,
          18.0,
        ).unwrap(),
        theme.accent,
      )
    }
    let q = desktop_ascii_lower(state.sidebar_query)
    let sessions = state.sessions
    let sidebar_del_rects : Array[(Int, @primitives.Rect)] = []
    let mut sy = panel_top + 120.0
    let list_bottom = state.height - STATUS_H - 6.0
    for i, s in sessions {
      if q != "" && !desktop_ascii_lower(s.title).contains(q) {
        continue
      }
      if sy + 44.0 > list_bottom {
        break
      }
      let r = @primitives.Rect::new(8.0, sy, SIDEBAR_W - 16.0, 40.0).unwrap()
      let del_r = @primitives.Rect::new(SIDEBAR_W - 34.0, sy + 10.0, 22.0, 20.0).unwrap()
      let active = i == state.active_session
      if active || pt_in(r, hp0) || pt_in(del_r, hp0) {
        push_quad(r, if active { theme.msg_user_bg } else { theme.bg })
      }
      if active {
        push_quad(
          @primitives.Rect::new(8.0, sy + 6.0, 3.0, 28.0).unwrap(),
          theme.accent,
        )
      }
      emit_text(
        @primitives.Rect::new(20.0, sy + 10.0, 18.0, 18.0).unwrap(),
        "▣",
        12.0,
        if active { theme.accent } else { theme.dim },
      )
      emit_text(
        @primitives.Rect::new(40.0, sy + 5.0, SIDEBAR_W - 84.0, 18.0).unwrap(),
        s.title,
        SMALL_SIZE,
        if active { theme.header } else { theme.fg },
      )
      emit_text(
        @primitives.Rect::new(40.0, sy + 22.0, SIDEBAR_W - 84.0, 14.0).unwrap(),
        "\{s.msgs.length()} 条消息",
        11.0,
        theme.dim,
      )
      if pt_in(r, hp0) || pt_in(del_r, hp0) {
        emit_text(
          @primitives.Rect::new(SIDEBAR_W - 32.0, sy + 11.0, 20.0, 18.0).unwrap(),
          "✕",
          SMALL_SIZE,
          if pt_in(del_r, hp0) { theme.danger } else { theme.dim },
        )
      }
      sidebar_item_rects.push((i, r))
      sidebar_del_rects.push((i, del_r))
      sy += 46.0
    }
    if sidebar_item_rects.length() == 0 {
      emit_text(
        @primitives.Rect::new(22.0, panel_top + 128.0, SIDEBAR_W - 44.0, 18.0).unwrap(),
        if q == "" { "（暂无会话）" } else { "（无匹配会话）" },
        SMALL_SIZE,
        theme.dim,
      )
    }
    let l = ctx.layout.val
    ctx.layout.val = {
      ..l,
      sidebar_items: sidebar_item_rects,
      sidebar_del_rects,
      sidebar_new_rect,
      sidebar_refresh_rect,
      sidebar_search_rect,
    }
  }
  // ---- Workspace panel (right) ----
  let mut workspace_refresh_rect = @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap()
  let workspace_file_rects : Array[(String, @primitives.Rect)] = []
  if ctx.workspace_open.val {
    let px = state.width - WORKSPACE_W
    let panel_top = toolbar_top + TOOLBAR_H
    let panel_h = (state.height - panel_top - STATUS_H).clamp(min=0.0, max=100000.0)
    push_quad(
      @primitives.Rect::new(px, panel_top, WORKSPACE_W, panel_h).unwrap(),
      theme.panel,
    )
    push_quad(
      @primitives.Rect::new(px - 1.0, panel_top, 1.0, panel_h).unwrap(),
      theme.border,
    )
    emit_text(
      @primitives.Rect::new(px + 12.0, panel_top + 9.0, WORKSPACE_W - 60.0, 18.0).unwrap(),
      "工作区",
      SMALL_SIZE,
      theme.header,
    )
    workspace_refresh_rect = @primitives.Rect::new(px + WORKSPACE_W - 38.0, panel_top + 6.0, 28.0, 24.0).unwrap()
    push_quad(
      workspace_refresh_rect,
      if pt_in(workspace_refresh_rect, hp0) { theme.border } else { theme.msg_user_bg },
    )
    emit_text(
      @primitives.Rect::new(px + WORKSPACE_W - 31.0, panel_top + 9.0, 20.0, 18.0).unwrap(),
      "↻",
      SMALL_SIZE,
      if pt_in(workspace_refresh_rect, hp0) { theme.header } else { theme.fg },
    )
    emit_text(
      @primitives.Rect::new(px + 12.0, panel_top + 31.0, WORKSPACE_W - 24.0, 16.0).unwrap(),
      ctx.workspace_path.val,
      11.0,
      theme.dim,
    )
    emit_text(
      @primitives.Rect::new(px + 12.0, panel_top + 50.0, WORKSPACE_W - 24.0, 14.0).unwrap(),
      "点击文件可插入路径",
      10.0,
      theme.dim,
    )
    let mut wy = panel_top + 70.0
    for f in ctx.workspace_files.val {
      if wy + 20.0 > state.height {
        break
      }
      let is_dir = @mooncoder.js_path_exists(f + "\\.")
      let r = @primitives.Rect::new(px + 8.0, wy, WORKSPACE_W - 16.0, 19.0).unwrap()
      let hovered = pt_in(r, hp0)
      if hovered && !is_dir {
        push_quad(r, theme.msg_user_bg)
      }
      emit_text(
        @primitives.Rect::new(px + 12.0, wy + 2.0, WORKSPACE_W - 24.0, 16.0).unwrap(),
        (if is_dir { "▸ " } else { "· " }) + f,
        12.0,
        if is_dir { theme.header } else if hovered { theme.accent } else { theme.fg },
      )
      workspace_file_rects.push((f, r))
      wy += 20.0
    }
    if ctx.workspace_files.val.length() == 0 {
      emit_text(
        @primitives.Rect::new(px + 12.0, wy, WORKSPACE_W - 24.0, 16.0).unwrap(),
        "（空）",
        12.0,
        theme.dim,
      )
    }
    let lw = ctx.layout.val
    ctx.layout.val = {
      ..lw,
      workspace_refresh_rect,
      workspace_file_rects,
    }
  }
  // ---- Status bar (bottom) ----
  let status_top = state.height - STATUS_H
  push_quad(
    @primitives.Rect::new(0.0, status_top, state.width, STATUS_H).unwrap(),
    theme.panel,
  )
  push_quad(
    @primitives.Rect::new(0.0, status_top, state.width, 1.0).unwrap(),
    theme.border,
  )
  let status_dot = if state.busy { theme.sys } else { theme.ai }
  push_quad(
    @primitives.Rect::new(14.0, status_top + 10.0, 6.0, 6.0).unwrap(),
    status_dot,
  )
  let status_label = if state.busy { "生成中 · \{busy_secs}s" } else { "就绪" }
  emit_text(
    @primitives.Rect::new(26.0, status_top + 5.0, 110.0, 16.0).unwrap(),
    status_label,
    11.0,
    if state.busy { theme.sys } else { theme.fg },
  )
  let status_detail = "  ·  \{desktop_basename(ctx.workspace_path.val)}  ·  \{ctx.ui.val.model}"
  emit_text(
    @primitives.Rect::new(26.0 + desktop_text_width(status_label, 11.0), status_top + 5.0, 520.0, 16.0).unwrap(),
    status_detail,
    11.0,
    theme.dim,
  )
  let status_right = "会话 \{state.sessions.length()}  ·  消息 \{state.msgs.length()}  ·  \{desktop_theme_label(ctx.ui.val.theme)}"
  let sr_w = desktop_text_width(status_right, 11.0)
  emit_text(
    @primitives.Rect::new((state.width - MARGIN - sr_w).clamp(min=MARGIN, max=100000.0), status_top + 5.0, sr_w + 6.0, 16.0).unwrap(),
    status_right,
    11.0,
    theme.dim,
  )
  // ---- Model dropdown overlay (on top of everything) ----
  let mut model_manage_rect = @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap()
  if ctx.dropdown_open.val {
    let models = ctx.ui.val.models
    let panel_w = 280.0
    let panel_y = HEADER_H - 4.0
    let panel_h = models.length().to_double() * 30.0 + 38.0
    let panel_x = (state.width - MARGIN - panel_w).clamp(min=MARGIN, max=100000.0)
    push_quad(
      @primitives.Rect::new(panel_x - 1.0, panel_y - 1.0, panel_w + 2.0, panel_h + 2.0).unwrap(),
      theme.border,
    )
    push_quad(
      @primitives.Rect::new(panel_x, panel_y, panel_w, panel_h).unwrap(),
      theme.input_box,
    )
    emit_text(
      @primitives.Rect::new(panel_x + 12.0, panel_y + 5.0, panel_w - 24.0, 16.0).unwrap(),
      "选择模型",
      10.0,
      theme.dim,
    )
    let item_rects : Array[(Int, @primitives.Rect)] = []
    for i, m in models {
      let r = @primitives.Rect::new(panel_x + 4.0, panel_y + 22.0 + i.to_double() * 30.0, panel_w - 8.0, 28.0).unwrap()
      let selected = desktop_model_display(m) == ctx.ui.val.model
      let (hp, _) = ctx.hover_pos.val
      let hovered = pt_in(r, hp)
      if selected || hovered {
        push_quad(r, if selected { theme.border } else { theme.msg_ai_bg })
      }
      emit_text(
        @primitives.Rect::new(panel_x + 12.0, panel_y + 26.0 + i.to_double() * 30.0, 18.0, 20.0).unwrap(),
        if selected { "●" } else { "○" },
        11.0,
        if selected { theme.accent } else { theme.dim },
      )
      emit_text(
        @primitives.Rect::new(panel_x + 30.0, panel_y + 26.0 + i.to_double() * 30.0, panel_w - 42.0, 20.0).unwrap(),
        desktop_model_display(m),
        SMALL_SIZE,
        if selected { theme.header } else { theme.fg },
      )
      item_rects.push((i, r))
    }
    let manage_y = panel_y + 22.0 + models.length().to_double() * 30.0 + 4.0
    model_manage_rect = @primitives.Rect::new(panel_x + 4.0, manage_y, panel_w - 8.0, 26.0).unwrap()
    push_quad(
      @primitives.Rect::new(panel_x + 4.0, manage_y - 5.0, panel_w - 8.0, 1.0).unwrap(),
      theme.border,
    )
    if pt_in(model_manage_rect, hp0) {
      push_quad(model_manage_rect, theme.msg_ai_bg)
    }
    emit_text(
      @primitives.Rect::new(panel_x + 12.0, manage_y + 4.0, panel_w - 24.0, 18.0).unwrap(),
      "⚙ 管理模型…",
      SMALL_SIZE,
      if pt_in(model_manage_rect, hp0) { theme.header } else { theme.fg },
    )
    let panel_rect = @primitives.Rect::new(panel_x, panel_y, panel_w, panel_h).unwrap()
    let l = ctx.layout.val
    ctx.layout.val = { ..l, dropdown_items: item_rects, panel_rect, model_manage_rect }
  }
  // ---- Input-row dropdown panels (topmost) ----
  if ctx.panel_open.val == 1 {
    let dirs = ctx.workspace_dirs.val
    let panel_w = 240.0
    let panel_h = if dirs.length() == 0 { 30.0 } else { dirs.length().to_double() * 24.0 + 8.0 }
    let panel_x = inp_ws_rect.left()
    let panel_y = input_top - panel_h - 6.0
    push_quad(
      @primitives.Rect::new(panel_x - 1.0, panel_y - 1.0, panel_w + 2.0, panel_h + 2.0).unwrap(),
      theme.border,
    )
    push_quad(
      @primitives.Rect::new(panel_x, panel_y, panel_w, panel_h).unwrap(),
      theme.input_box,
    )
    let items : Array[(Int, @primitives.Rect)] = []
    if dirs.length() == 0 {
      emit_text(
        @primitives.Rect::new(panel_x + 10.0, panel_y + 6.0, panel_w - 20.0, 18.0).unwrap(),
        "（无子目录）",
        SMALL_SIZE,
        theme.dim,
      )
    }
    for i, d in dirs {
      let r = @primitives.Rect::new(panel_x + 4.0, panel_y + 4.0 + i.to_double() * 24.0, panel_w - 8.0, 22.0).unwrap()
      if pt_in(r, hp0) {
        push_quad(r, theme.msg_ai_bg)
      }
      emit_text(
        @primitives.Rect::new(panel_x + 12.0, panel_y + 7.0 + i.to_double() * 24.0, panel_w - 24.0, 17.0).unwrap(),
        d,
        SMALL_SIZE,
        theme.fg,
      )
      items.push((i, r))
    }
    let l = ctx.layout.val
    ctx.layout.val = {
      ..l,
      ws_panel_items: items,
      ws_panel_rect: @primitives.Rect::new(panel_x, panel_y, panel_w, panel_h).unwrap(),
    }
  }
  if ctx.panel_open.val == 2 {
    let models = ctx.ui.val.models
    let panel_w = 280.0
    let panel_h = models.length().to_double() * 26.0 + 42.0
    let panel_x = inp_model_rect.left()
    let panel_y = input_top - panel_h - 6.0
    push_quad(
      @primitives.Rect::new(panel_x - 1.0, panel_y - 1.0, panel_w + 2.0, panel_h + 2.0).unwrap(),
      theme.border,
    )
    push_quad(
      @primitives.Rect::new(panel_x, panel_y, panel_w, panel_h).unwrap(),
      theme.input_box,
    )
    let items : Array[(Int, @primitives.Rect)] = []
    for i, m in models {
      let r = @primitives.Rect::new(panel_x + 4.0, panel_y + 4.0 + i.to_double() * 26.0, panel_w - 8.0, 24.0).unwrap()
      let selected = desktop_model_display(m) == ctx.ui.val.model
      if selected || pt_in(r, hp0) {
        push_quad(r, if selected { theme.border } else { theme.msg_ai_bg })
      }
      emit_text(
        @primitives.Rect::new(panel_x + 12.0, panel_y + 8.0 + i.to_double() * 26.0, 18.0, 18.0).unwrap(),
        if selected { "●" } else { "○" },
        11.0,
        if selected { theme.accent } else { theme.dim },
      )
      emit_text(
        @primitives.Rect::new(panel_x + 30.0, panel_y + 8.0 + i.to_double() * 26.0, panel_w - 42.0, 18.0).unwrap(),
        desktop_model_display(m),
        SMALL_SIZE,
        if selected { theme.header } else { theme.fg },
      )
      items.push((i, r))
    }
    let manage_y = panel_y + 4.0 + models.length().to_double() * 26.0 + 6.0
    model_manage_rect = @primitives.Rect::new(panel_x + 4.0, manage_y, panel_w - 8.0, 24.0).unwrap()
    push_quad(
      @primitives.Rect::new(panel_x + 4.0, manage_y - 5.0, panel_w - 8.0, 1.0).unwrap(),
      theme.border,
    )
    if pt_in(model_manage_rect, hp0) {
      push_quad(model_manage_rect, theme.msg_ai_bg)
    }
    emit_text(
      @primitives.Rect::new(panel_x + 12.0, manage_y + 3.0, panel_w - 24.0, 18.0).unwrap(),
      "⚙ 管理模型…",
      SMALL_SIZE,
      if pt_in(model_manage_rect, hp0) { theme.header } else { theme.fg },
    )
    let l = ctx.layout.val
    ctx.layout.val = {
      ..l,
      model_panel_items: items,
      model_panel_rect: @primitives.Rect::new(panel_x, panel_y, panel_w, panel_h).unwrap(),
      model_manage_rect,
    }
  }
  // register input-row tool button rects for hit-testing
  let lf = ctx.layout.val
  ctx.layout.val = {
    ..lf,
    att_rect,
    inp_ws_rect,
    inp_model_rect,
  }
  // ---- Settings dialog (above all panels, below the confirm dialog) ----
  if ctx.settings_open.val {
    let sd = ctx.settings.val
    // dim backdrop
    let dim = @primitives.Color::rgba(0, 0, 0, 170).unwrap()
    let did = next_id
    next_id += 1UL
    match
      @scene.SceneItem::quad(
        did,
        viewport,
        dim,
        @scene.AffineTransform::identity(),
        1.0,
        None,
      ) {
      Ok(item) => items.push(item)
      Err(_) => ()
    }
    let panel_w = (state.width - 64.0).clamp(min=440.0, max=680.0)
    let inner_w_calc = panel_w - 56.0
    // --- flow layout: compute content height BEFORE drawing so the panel
    // always fits its content (labels 16px + subtitles 14px + controls +
    // 12px group gaps; model list sized by its item count) ---
    let themes0 = desktop_themes()
    let chip_w0 = 92.0
    let chip_gap0 = 8.0
    let per_row = ((inner_w_calc + chip_gap0) / (chip_w0 + chip_gap0)).to_int().clamp(min=1, max=10)
    let theme_rows0 = (themes0.length() + per_row - 1) / per_row
    let list_rows0 = sd.models.length().clamp(min=3, max=6)
    let list_h0 = list_rows0.to_double() * SETTINGS_ROW_H + 4.0
    let content_h = 78.0 +
      16.0 + theme_rows0.to_double() * 36.0 + 12.0 +
      (16.0 + 16.0 + 36.0 + 12.0) +
      (16.0 + 16.0 + 36.0 + 12.0) +
      (16.0 + 16.0 + list_h0 + 12.0) +
      (34.0 + 12.0) +
      (56.0 + 10.0)
    let panel_h = content_h.clamp(min=420.0, max=(state.height - 40.0))
    let px = ((state.width - panel_w) * 0.5).clamp(min=0.0, max=100000.0)
    let py = ((state.height - panel_h) * 0.5).clamp(min=0.0, max=100000.0)
    // soft shadow + panel shell
    push_quad(
      @primitives.Rect::new(px + 5.0, py + 7.0, panel_w, panel_h).unwrap(),
      @primitives.Color::rgba(0, 0, 0, 90).unwrap(),
    )
    push_quad(
      @primitives.Rect::new(px - 1.0, py - 1.0, panel_w + 2.0, panel_h + 2.0).unwrap(),
      theme.border,
    )
    push_quad(@primitives.Rect::new(px, py, panel_w, panel_h).unwrap(), theme.panel)
    push_quad(@primitives.Rect::new(px, py, panel_w, 3.0).unwrap(), theme.accent)
    emit_text(
      @primitives.Rect::new(px + 26.0, py + 15.0, panel_w - 80.0, 28.0).unwrap(),
      "设置",
      20.0,
      theme.fg,
    )
    emit_text(
      @primitives.Rect::new(px + 27.0, py + 41.0, panel_w - 80.0, 16.0).unwrap(),
      "自定义模型、API 端点与界面主题 · 保存在 mooncoder-ui.json",
      11.0,
      theme.dim,
    )
    let close_rect = @primitives.Rect::new(px + panel_w - 48.0, py + 14.0, 30.0, 30.0).unwrap()
    let close_hover = pt_in(close_rect, hp0)
    push_quad(close_rect, if close_hover { theme.danger } else { theme.msg_user_bg })
    emit_text(
      @primitives.Rect::new(px + panel_w - 39.0, py + 19.0, 22.0, 20.0).unwrap(),
      "✕",
      15.0,
      if close_hover { desktop_c(255, 255, 255) } else { theme.dim },
    )
    push_quad(
      @primitives.Rect::new(px + 1.0, py + 62.0, panel_w - 2.0, 1.0).unwrap(),
      theme.border,
    )
    let inner_l = px + 28.0
    let inner_w = panel_w - 56.0
    let mut cy = py + 78.0
    let field_rects : Array[(Int, @primitives.Rect)] = []
    // --- theme chips ---
    emit_text(
      @primitives.Rect::new(inner_l, cy, inner_w, 16.0).unwrap(),
      "界面主题",
      12.0,
      theme.dim,
    )
    let themes = desktop_themes()
    let chip_w = 92.0
    let chip_h = 28.0
    let chip_gap = 8.0
    let per_row = ((inner_w + chip_gap) / (chip_w + chip_gap)).to_int().clamp(min=1, max=10)
    let theme_rects : Array[(Int, @primitives.Rect)] = []
    let mut col = 0
    let mut row = 0
    for i, t in themes {
      let x = inner_l + col.to_double() * (chip_w + chip_gap)
      let y = cy + 20.0 + row.to_double() * 36.0
      let r = @primitives.Rect::new(x, y, chip_w, chip_h).unwrap()
      let selected = t.name == sd.theme
      let hovered = pt_in(r, hp0)
      push_quad(
        r,
        if selected { theme.accent } else if hovered { theme.border } else { theme.input_box },
      )
      if selected {
        push_quad(
          @primitives.Rect::new(x + 1.0, y + 1.0, chip_w - 2.0, 2.0).unwrap(),
          theme.header,
        )
      }
      emit_text(
        @primitives.Rect::new(x + 12.0, y + 5.0, chip_w - 18.0, 18.0).unwrap(),
        desktop_theme_label(t.name),
        SMALL_SIZE,
        if selected { desktop_c(255, 255, 255) } else if hovered { theme.header } else { theme.fg },
      )
      theme_rects.push((i, r))
      col += 1
      if col >= per_row {
        col = 0
        row += 1
      }
    }
    let theme_rows = (themes.length() + per_row - 1) / per_row
    cy = cy + 20.0 + theme_rows.to_double() * 36.0 + 8.0
    // --- API endpoint（标签在上，控件在下，流式不重叠）---
    emit_text(
      @primitives.Rect::new(inner_l, cy, inner_w, 16.0).unwrap(),
      "API 端点",
      12.0,
      theme.dim,
    )
    emit_text(
      @primitives.Rect::new(inner_l, cy + 17.0, inner_w, 14.0).unwrap(),
      "OpenAI 兼容 base_url",
      10.0,
      theme.dim,
    )
    let base_rect = @primitives.Rect::new(inner_l, cy + 34.0, inner_w, 34.0).unwrap()
    let base_focus = sd.field == 0
    push_quad(
      @primitives.Rect::new(inner_l - 1.0, cy + 33.0, inner_w + 2.0, 36.0).unwrap(),
      if base_focus { theme.accent } else { theme.border },
    )
    push_quad(base_rect, theme.input_box)
    emit_text(
      @primitives.Rect::new(inner_l + 10.0, cy + 41.0, inner_w - 20.0, 20.0).unwrap(),
      if sd.base_url == "" { "https://api.z.ai/api/coding/paas/v4" } else { sd.base_url },
      SMALL_SIZE,
      if sd.base_url == "" { theme.dim } else { theme.fg },
    )
    field_rects.push((0, base_rect))
    cy = cy + 34.0 + 36.0 + 12.0
    // --- API key ---
    emit_text(
      @primitives.Rect::new(inner_l, cy, inner_w, 16.0).unwrap(),
      "API Key",
      12.0,
      theme.dim,
    )
    emit_text(
      @primitives.Rect::new(inner_l, cy + 17.0, inner_w, 14.0).unwrap(),
      "留空则使用环境变量或 secrets 文件",
      10.0,
      theme.dim,
    )
    let key_rect = @primitives.Rect::new(inner_l, cy + 34.0, inner_w, 34.0).unwrap()
    let key_focus = sd.field == 1
    push_quad(
      @primitives.Rect::new(inner_l - 1.0, cy + 33.0, inner_w + 2.0, 36.0).unwrap(),
      if key_focus { theme.accent } else { theme.border },
    )
    push_quad(key_rect, theme.input_box)
    let key_display = if key_focus { sd.api_key } else { desktop_mask_key(sd.api_key) }
    emit_text(
      @primitives.Rect::new(inner_l + 10.0, cy + 41.0, inner_w - 20.0, 20.0).unwrap(),
      if key_display == "" { "（未设置，将回退到环境变量）" } else { key_display },
      SMALL_SIZE,
      if key_display == "" { theme.dim } else { theme.fg },
    )
    field_rects.push((1, key_rect))
    cy = cy + 34.0 + 36.0 + 12.0
    // --- models ---
    emit_text(
      @primitives.Rect::new(inner_l, cy, inner_w, 16.0).unwrap(),
      "模型",
      12.0,
      theme.dim,
    )
    emit_text(
      @primitives.Rect::new(inner_l, cy + 17.0, inner_w, 14.0).unwrap(),
      "点击选择 · ✕ 移除 · 滚轮翻页 · 条目可为 JSON：{\"id\":\"…\",\"base_url\":\"…\",\"api_key\":\"…\",\"model\":\"…\"}",
      10.0,
      theme.dim,
    )
    let list_top = cy + 34.0
    let list_rows = sd.models.length().clamp(min=3, max=6)
    let list_h = list_rows.to_double() * SETTINGS_ROW_H + 4.0
    let list_rect = @primitives.Rect::new(inner_l, list_top, inner_w, list_h).unwrap()
    push_quad(
      @primitives.Rect::new(inner_l - 1.0, list_top - 1.0, inner_w + 2.0, list_h + 2.0).unwrap(),
      theme.border,
    )
    push_quad(list_rect, theme.bg)
    let model_rects : Array[(Int, @primitives.Rect)] = []
    let model_del_rects : Array[(Int, @primitives.Rect)] = []
    if sd.models.length() == 0 {
      emit_text(
        @primitives.Rect::new(inner_l + 12.0, list_top + 8.0, inner_w - 24.0, 18.0).unwrap(),
        "（暂无模型，请在下方添加）",
        SMALL_SIZE,
        theme.dim,
      )
    }
    let mut mi = sd.list_scroll
    let mut visible_i = 0
    while mi < sd.models.length() && visible_i < list_rows {
      let m = sd.models[mi]
      let r = @primitives.Rect::new(
        inner_l + 4.0,
        list_top + 2.0 + visible_i.to_double() * SETTINGS_ROW_H,
        inner_w - 8.0,
        SETTINGS_ROW_H - 2.0,
      ).unwrap()
      let del_r = @primitives.Rect::new(
        inner_l + inner_w - 34.0,
        list_top + 6.0 + visible_i.to_double() * SETTINGS_ROW_H,
        24.0,
        22.0,
      ).unwrap()
      let m_name = desktop_model_display(m)
      let selected = m_name == sd.model
      let hovered = pt_in(r, hp0)
      if selected || hovered {
        push_quad(r, if selected { theme.msg_user_bg } else { theme.msg_ai_bg })
      }
      if selected {
        push_quad(
          @primitives.Rect::new(r.left(), r.top() + 3.0, 3.0, r.size().height() - 6.0).unwrap(),
          theme.accent,
        )
      }
      emit_text(
        @primitives.Rect::new(inner_l + 14.0, list_top + 9.0 + visible_i.to_double() * SETTINGS_ROW_H, 18.0, 18.0).unwrap(),
        if selected { "●" } else { "○" },
        11.0,
        if selected { theme.accent } else { theme.dim },
      )
      // 自定义条目（JSON）追加端点缩略标示
      let m_tag = if m.has_prefix("{") { desktop_model_field(m, "base_url") } else { "" }
      let m_label = if m_tag != "" { "\{m_name}  ·  \{m_tag}" } else { m_name }
      emit_text(
        @primitives.Rect::new(inner_l + 34.0, list_top + 9.0 + visible_i.to_double() * SETTINGS_ROW_H, inner_w - 76.0, 18.0).unwrap(),
        m_label,
        SMALL_SIZE,
        if selected { theme.header } else { theme.fg },
      )
      let del_hover = pt_in(del_r, hp0)
      emit_text(
        @primitives.Rect::new(inner_l + inner_w - 31.0, list_top + 10.0 + visible_i.to_double() * SETTINGS_ROW_H, 20.0, 18.0).unwrap(),
        "✕",
        SMALL_SIZE,
        if del_hover { theme.danger } else { theme.dim },
      )
      model_rects.push((mi, r))
      model_del_rects.push((mi, del_r))
      mi += 1
      visible_i += 1
    }
    // tiny scroll indicator when the list is longer than the viewport
    if sd.models.length() > list_rows {
      let track_h = list_h - 8.0
      let thumb_h = (track_h * list_rows.to_double() / sd.models.length().to_double()).clamp(min=18.0, max=track_h)
      let max_s = sd.models.length() - list_rows
      let ratio = if max_s > 0 { sd.list_scroll.to_double() / max_s.to_double() } else { 0.0 }
      push_quad(
        @primitives.Rect::new(inner_l + inner_w - 5.0, list_top + 4.0, 3.0, track_h).unwrap(),
        theme.border,
      )
      push_quad(
        @primitives.Rect::new(
          inner_l + inner_w - 5.0,
          list_top + 4.0 + ratio * (track_h - thumb_h),
          3.0,
          thumb_h,
        ).unwrap(),
        theme.dim,
      )
    }
    cy = list_top + list_h + 12.0
    // add model row
    let add_w = 92.0
    let add_rect = @primitives.Rect::new(inner_l + inner_w - add_w, cy, add_w, 32.0).unwrap()
    let new_rect = @primitives.Rect::new(inner_l, cy, inner_w - add_w - 10.0, 32.0).unwrap()
    let new_focus = sd.field == 2
    push_quad(
      @primitives.Rect::new(inner_l - 1.0, cy - 1.0, new_rect.size().width() + 2.0, 34.0).unwrap(),
      if new_focus { theme.accent } else { theme.border },
    )
    push_quad(new_rect, theme.input_box)
    emit_text(
      @primitives.Rect::new(inner_l + 10.0, cy + 7.0, new_rect.size().width() - 20.0, 18.0).unwrap(),
      if sd.new_model == "" { "输入模型 ID，例如 deepseek-chat" } else { sd.new_model },
      SMALL_SIZE,
      if sd.new_model == "" { theme.dim } else { theme.fg },
    )
    field_rects.push((2, new_rect))
    push_quad(
      add_rect,
      if pt_in(add_rect, hp0) { theme.header } else { theme.accent },
    )
    emit_text(
      @primitives.Rect::new(inner_l + inner_w - add_w + 16.0, cy + 7.0, add_w - 24.0, 18.0).unwrap(),
      "＋ 添加",
      SMALL_SIZE,
      desktop_c(255, 255, 255),
    )
    cy = cy + 34.0 + 12.0
    // --- footer（跟随内容流式下移，不再固定 panel 底部）---
    let footer_y = cy
    push_quad(
      @primitives.Rect::new(px + 1.0, footer_y - 10.0, panel_w - 2.0, 1.0).unwrap(),
      theme.border,
    )
    let notice_text = if sd.notice != "" { sd.notice } else { "Enter 添加模型 · Ctrl+S 保存 · Esc 取消" }
    emit_text(
      @primitives.Rect::new(inner_l, footer_y + 10.0, inner_w - 230.0, 18.0).unwrap(),
      notice_text,
      11.0,
      if sd.notice != "" { theme.sys } else { theme.dim },
    )
    let save_w = 116.0
    let cancel_w = 92.0
    let save_rect = @primitives.Rect::new(px + panel_w - 28.0 - save_w, footer_y + 4.0, save_w, 34.0).unwrap()
    let cancel_rect = @primitives.Rect::new(px + panel_w - 28.0 - save_w - 10.0 - cancel_w, footer_y + 4.0, cancel_w, 34.0).unwrap()
    push_quad(
      cancel_rect,
      if pt_in(cancel_rect, hp0) { theme.border } else { theme.msg_user_bg },
    )
    emit_text(
      @primitives.Rect::new(cancel_rect.left() + 24.0, footer_y + 11.0, cancel_w - 32.0, 18.0).unwrap(),
      "取消",
      SMALL_SIZE,
      theme.fg,
    )
    push_quad(
      save_rect,
      if pt_in(save_rect, hp0) { theme.header } else { theme.accent },
    )
    emit_text(
      @primitives.Rect::new(save_rect.left() + 24.0, footer_y + 11.0, save_w - 32.0, 18.0).unwrap(),
      "保存设置",
      SMALL_SIZE,
      desktop_c(255, 255, 255),
    )
    let ls = ctx.layout.val
    ctx.layout.val = {
      ..ls,
      settings_panel_rect: @primitives.Rect::new(px, py, panel_w, panel_h).unwrap(),
      settings_close_rect: close_rect,
      settings_field_rects: field_rects,
      settings_theme_rects: theme_rects,
      settings_model_rects: model_rects,
      settings_model_del_rects: model_del_rects,
      settings_add_rect: add_rect,
      settings_save_rect: save_rect,
      settings_cancel_rect: cancel_rect,
      settings_list_rect: list_rect,
    }
  }
  // ---- Help modal (设置式弹窗；菜单「帮助」) ----
  if ctx.help_open.val {
    let overlay_c = @primitives.Color::rgba(0, 0, 0, 150).unwrap()
    let id0 = next_id
    next_id += 1UL
    match
      @scene.SceneItem::quad(
        id0,
        viewport,
        overlay_c,
        @scene.AffineTransform::identity(),
        1.0,
        None,
      ) {
      Ok(item) => items.push(item)
      Err(_) => ()
    }
    let panel_w = 520.0
    // 内容自适应高度（与设置对话框同一方式）：逐段累加，不再固定 520
    let content_h = 64.0 +
      (26.0 + 6.0 * LINE_HEIGHT + 14.0) +
      (26.0 + 6.0 * LINE_HEIGHT + 14.0) +
      (26.0 + 3.0 * LINE_HEIGHT) +
      (8.0 + 46.0 + 16.0)
    let panel_h = content_h.clamp(min=400.0, max=(state.height - 40.0))
    let px = ((state.width - panel_w) * 0.5).clamp(min=0.0, max=100000.0)
    let py = ((state.height - panel_h) * 0.5).clamp(min=0.0, max=100000.0)
    push_quad(@primitives.Rect::new(px - 1.0, py - 1.0, panel_w + 2.0, panel_h + 2.0).unwrap(), theme.border)
    push_quad(@primitives.Rect::new(px, py, panel_w, panel_h).unwrap(), theme.bg)
    emit_text(
      @primitives.Rect::new(px + 24.0, py + 18.0, panel_w - 48.0, 26.0).unwrap(),
      "帮助",
      17.0,
      theme.header,
    )
    push_quad(
      @primitives.Rect::new(px + 24.0, py + 48.0, panel_w - 48.0, 1.0).unwrap(),
      theme.border,
    )
    let mut hy = py + 64.0
    // --- 快捷键 ---
    emit_text(
      @primitives.Rect::new(px + 24.0, hy, panel_w - 48.0, 20.0).unwrap(),
      "快捷键",
      SMALL_SIZE,
      theme.accent,
    )
    hy += 26.0
    let shortcut_lines : Array[String] = [
      "Ctrl+,          打开设置",
      "Ctrl+N          新建会话",
      "Ctrl+Shift+C    复制回复",
      "PgUp / PgDn     翻页",
      "Shift+Enter     换行",
      "Esc             关闭面板 / 退出",
    ]
    for l in shortcut_lines {
      emit_text(
        @primitives.Rect::new(px + 36.0, hy, panel_w - 60.0, LINE_HEIGHT).unwrap(),
        l,
        SMALL_SIZE,
        theme.fg,
      )
      hy += LINE_HEIGHT
    }
    hy += 14.0
    // --- 斜杠命令 ---
    emit_text(
      @primitives.Rect::new(px + 24.0, hy, panel_w - 48.0, 20.0).unwrap(),
      "斜杠命令",
      SMALL_SIZE,
      theme.accent,
    )
    hy += 26.0
    let slash_lines : Array[String] = [
      "/model <id>     切换模型",
      "/url <base>     设置 API 端点",
      "/key <key>      设置 API Key",
      "/theme <名>     切换配色",
      "/themes         查看可用配色",
      "/config         查看当前配置",
    ]
    for l in slash_lines {
      emit_text(
        @primitives.Rect::new(px + 36.0, hy, panel_w - 60.0, LINE_HEIGHT).unwrap(),
        l,
        SMALL_SIZE,
        theme.fg,
      )
      hy += LINE_HEIGHT
    }
    hy += 14.0
    // --- 关于 ---
    emit_text(
      @primitives.Rect::new(px + 24.0, hy, panel_w - 48.0, 20.0).unwrap(),
      "关于",
      SMALL_SIZE,
      theme.accent,
    )
    hy += 26.0
    emit_text(
      @primitives.Rect::new(px + 36.0, hy, panel_w - 60.0, LINE_HEIGHT).unwrap(),
      "mooncoder v0.1.0",
      SMALL_SIZE,
      theme.fg,
    )
    hy += LINE_HEIGHT
    emit_text(
      @primitives.Rect::new(px + 36.0, hy, panel_w - 60.0, LINE_HEIGHT).unwrap(),
      "MoonBit + gpui.mbt (win32-d3d11)",
      SMALL_SIZE,
      theme.fg,
    )
    hy += LINE_HEIGHT
    emit_text(
      @primitives.Rect::new(px + 36.0, hy, panel_w - 60.0, LINE_HEIGHT).unwrap(),
      "API 端点与凭据可在「设置」中按模型分别配置",
      SMALL_SIZE,
      theme.dim,
    )
    // --- footer: 关闭按钮（跟随内容，不再固定 panel 底部遮挡文字）---
    hy += LINE_HEIGHT + 8.0
    let close_w = 116.0
    let close_rect = @primitives.Rect::new(px + panel_w - 28.0 - close_w, hy, close_w, 34.0).unwrap()
    push_quad(
      @primitives.Rect::new(px + 1.0, hy - 12.0, panel_w - 2.0, 1.0).unwrap(),
      theme.border,
    )
    push_quad(
      close_rect,
      if pt_in(close_rect, hp0) { theme.header } else { theme.accent },
    )
    emit_text(
      @primitives.Rect::new(close_rect.left() + 32.0, hy + 7.0, close_w - 40.0, 18.0).unwrap(),
      "关闭",
      SMALL_SIZE,
      desktop_c(255, 255, 255),
    )
    let lh = ctx.layout.val
    ctx.layout.val = {
      ..lh,
      help_panel_rect: @primitives.Rect::new(px, py, panel_w, panel_h).unwrap(),
      help_close_rect: close_rect,
    }
  }
  // ---- Dangerous-operation confirm overlay (topmost, id = largest) ----
  match ctx.pending_confirm.val {
    Some(req) => {
      // full-screen translucent dim
      let overlay_c = @primitives.Color::rgba(0, 0, 0, 150).unwrap()
      let id0 = next_id
      next_id += 1UL
      match
        @scene.SceneItem::quad(
          id0,
          viewport,
          overlay_c,
          @scene.AffineTransform::identity(),
          1.0,
          None,
        ) {
        Ok(item) => items.push(item)
        Err(_) => ()
      }
      // central panel
      let panel_w = 560.0
      let panel_h = 380.0
      let px = ((state.width - panel_w) * 0.5).clamp(min=0.0, max=100000.0)
      let py = ((state.height - panel_h) * 0.5).clamp(min=0.0, max=100000.0)
      push_quad(@primitives.Rect::new(px - 1.0, py - 1.0, panel_w + 2.0, panel_h + 2.0).unwrap(), theme.danger)
      push_quad(@primitives.Rect::new(px, py, panel_w, panel_h).unwrap(), theme.bg)
      emit_text(
        @primitives.Rect::new(px + 18.0, py + 14.0, panel_w - 36.0, 24.0).unwrap(),
        "⚠ 危险操作确认",
        17.0,
        theme.danger,
      )
      push_quad(
        @primitives.Rect::new(px + 18.0, py + 42.0, panel_w - 36.0, 1.0).unwrap(),
        theme.border,
      )
      emit_text(
        @primitives.Rect::new(px + 18.0, py + 52.0, panel_w - 36.0, 20.0).unwrap(),
        "工具：\{req.name}",
        FONT_SIZE,
        theme.header,
      )
      // args, wrapped, at most 10 lines + ellipsis
      let args_units = ((panel_w - 56.0) / (SMALL_SIZE * 0.62)).to_int().clamp(min=10, max=300)
      let all_lines = desktop_wrap(req.args, args_units)
      let shown : Array[String] = []
      let mut truncated = false
      for l in all_lines {
        if shown.length() >= 10 {
          truncated = true
          break
        }
        shown.push(l)
      }
      let mut ay = py + 80.0
      if shown.length() == 0 {
        emit_text(
          @primitives.Rect::new(px + 28.0, ay, panel_w - 56.0, LINE_HEIGHT).unwrap(),
          "（无参数）",
          SMALL_SIZE,
          theme.dim,
        )
        ay += LINE_HEIGHT
      }
      for l in shown {
        emit_text(
          @primitives.Rect::new(px + 28.0, ay, panel_w - 56.0, LINE_HEIGHT).unwrap(),
          l,
          SMALL_SIZE,
          theme.fg,
        )
        ay += LINE_HEIGHT
      }
      if truncated {
        emit_text(
          @primitives.Rect::new(px + 28.0, ay, panel_w - 56.0, LINE_HEIGHT).unwrap(),
          "…（参数过长，已省略 \{all_lines.length() - shown.length()} 行）",
          SMALL_SIZE,
          theme.dim,
        )
      }
      // buttons: 允许（accent 填充+白字） / 总是允许（描边） / 拒绝（红填充+白字）
      let send_white = desktop_c(255, 255, 255)
      let bw = 160.0
      let bh = 34.0
      let by = py + panel_h - bh - 18.0
      let gap = SP_3
      let total_w = bw * 3.0 + gap * 2.0
      let bx0 = px + (panel_w - total_w) * 0.5
      let allow_r = @primitives.Rect::new(bx0, by, bw, bh).unwrap()
      let always_r = @primitives.Rect::new(bx0 + bw + gap, by, bw, bh).unwrap()
      let deny_r = @primitives.Rect::new(bx0 + (bw + gap) * 2.0, by, bw, bh).unwrap()
      let hovered_allow = pt_in(allow_r, hp0)
      let hovered_always = pt_in(always_r, hp0)
      let hovered_deny = pt_in(deny_r, hp0)
      // 允许：accent 填充
      push_quad(allow_r, if hovered_allow { theme.header } else { theme.accent })
      emit_text(
        @primitives.Rect::new(bx0 + 8.0, by + 7.0, bw - 16.0, 20.0).unwrap(),
        "允许",
        FONT_SIZE,
        send_white,
      )
      // 总是允许：描边（边框 quad + 内部 bg quad）
      push_quad(always_r, if hovered_always { theme.accent } else { theme.border })
      push_quad(
        @primitives.Rect::new(bx0 + bw + gap + 1.0, by + 1.0, bw - 2.0, bh - 2.0).unwrap(),
        theme.bg,
      )
      emit_text(
        @primitives.Rect::new(bx0 + bw + gap + 8.0, by + 7.0, bw - 16.0, 20.0).unwrap(),
        "总是允许（本会话）",
        SMALL_SIZE,
        if hovered_always { theme.accent } else { theme.fg },
      )
      // 拒绝：danger 红填充
      push_quad(deny_r, if hovered_deny { theme.header } else { theme.danger })
      emit_text(
        @primitives.Rect::new(bx0 + (bw + gap) * 2.0 + 8.0, by + 7.0, bw - 16.0, 20.0).unwrap(),
        "拒绝",
        FONT_SIZE,
        send_white,
      )
      let lfin = ctx.layout.val
      ctx.layout.val = {
        ..lfin,
        confirm_allow_rect: allow_r,
        confirm_always_rect: always_r,
        confirm_deny_rect: deny_r,
      }
    }
    None => ()
  }
  // ---- Exit confirmation overlay (busy 时点 ✕；最顶层) ----
  if ctx.exit_confirm_open.val {
    let overlay_c = @primitives.Color::rgba(0, 0, 0, 160).unwrap()
    let id0 = next_id
    next_id += 1UL
    match
      @scene.SceneItem::quad(
        id0,
        viewport,
        overlay_c,
        @scene.AffineTransform::identity(),
        1.0,
        None,
      ) {
      Ok(item) => items.push(item)
      Err(_) => ()
    }
    let panel_w = 420.0
    let panel_h = 180.0
    let px = ((state.width - panel_w) * 0.5).clamp(min=0.0, max=100000.0)
    let py = ((state.height - panel_h) * 0.5).clamp(min=0.0, max=100000.0)
    push_quad(@primitives.Rect::new(px - 1.0, py - 1.0, panel_w + 2.0, panel_h + 2.0).unwrap(), theme.border)
    push_quad(@primitives.Rect::new(px, py, panel_w, panel_h).unwrap(), theme.bg)
    emit_text(
      @primitives.Rect::new(px + 20.0, py + 18.0, panel_w - 40.0, 24.0).unwrap(),
      "退出确认",
      17.0,
      theme.danger,
    )
    emit_text(
      @primitives.Rect::new(px + 20.0, py + 54.0, panel_w - 40.0, LINE_HEIGHT).unwrap(),
      "任务正在运行，确定退出吗？",
      FONT_SIZE,
      theme.fg,
    )
    emit_text(
      @primitives.Rect::new(px + 20.0, py + 80.0, panel_w - 40.0, LINE_HEIGHT).unwrap(),
      "（停止任务并退出将中断当前流式回复）",
      SMALL_SIZE,
      theme.dim,
    )
    let send_white = desktop_c(255, 255, 255)
    let bw = 170.0
    let bh = 36.0
    let by = py + panel_h - bh - 20.0
    let stop_r = @primitives.Rect::new(px + 28.0, by, bw, bh).unwrap()
    let cancel_r = @primitives.Rect::new(px + panel_w - bw - 28.0, by, bw, bh).unwrap()
    push_quad(stop_r, if pt_in(stop_r, hp0) { theme.header } else { theme.danger })
    emit_text(
      @primitives.Rect::new(px + 36.0, by + 8.0, bw - 16.0, 20.0).unwrap(),
      "停止任务并退出",
      SMALL_SIZE,
      send_white,
    )
    push_quad(cancel_r, if pt_in(cancel_r, hp0) { theme.accent } else { theme.border })
    push_quad(
      @primitives.Rect::new(px + panel_w - bw - 27.0, by + 1.0, bw - 2.0, bh - 2.0).unwrap(),
      theme.bg,
    )
    emit_text(
      @primitives.Rect::new(px + panel_w - bw - 20.0, by + 8.0, bw - 16.0, 20.0).unwrap(),
      "取消",
      SMALL_SIZE,
      theme.fg,
    )
    let lfin = ctx.layout.val
    ctx.layout.val = {
      ..lfin,
      exit_stop_rect: stop_r,
      exit_cancel_rect: cancel_r,
    }
  }
  @scene.SceneSnapshot::new(viewport, state.scale, [], [], items).unwrap()
}

///|
/// Diagnose one text item against every MoonBit-side present precondition.
fn desktop_diag_text(label : String, idx : Int, size : Double) -> Unit {
  let sb = StringBuilder()
  for ch in label {
    let c : Char = ch
    let code = c.to_int()
    if code == 0 || code == 0x0A || code == 0x0D || code == 0x2028 || code == 0x2029 {
      sb.write_string("U+\{code.to_string(radix=16)} ")
    }
  }
  let bad = sb.to_string()
  if bad != "" {
    @mooncoder.log_append("diag text[\{idx}] 禁字符: \{bad} text=\{@mooncoder.js_substr(label, 0, 60)}")
  }
  let _ = size
}

///|
fn desktop_present(ctx : DesktopCtx) -> Unit {
  let snapshot = desktop_scene(ctx)
  let items = snapshot.items()
  // Self-diagnostics are expensive (full item scan + string checks), so only
  // run them during the first few frames of a session.
  if ctx.poll_count.val <= 3 {
    let mut text_count = 0
    let mut max_font = 0.0
    for i, it in items {
      match it {
        @scene.TextItem(text~, font_size~, ..) | @scene.TextRunItem(text~, font_size~, ..) => {
          text_count += 1
          if font_size > max_font {
            max_font = font_size
          }
          if text_count <= 200 {
            desktop_diag_text(text, i, font_size)
          }
        }
        _ => ()
      }
    }
    @mooncoder.log_append("present 诊断: items=\{items.length()} text=\{text_count} max_font=\{max_font} scale=\{snapshot.scale()}")
  }
  match ctx.host.present(ctx.window, snapshot) {
    Ok(_) =>
      if ctx.poll_count.val <= 1 {
        @mooncoder.log_append("present OK (items=\{items.length()})")
      }
    Err(e) => {
      @mooncoder.log_append("present err: \{e.operation()} \{e.code().label()}")
      // Busy = 上一帧仍在渲染管线中：保留 dirty，下个 poll 重试，不丢帧
      if e.code().label() == "busy" {
        ctx.dirty.val = true
      } else if ctx.poll_count.val > 0 {
        // 首次非 busy 失败时导出可疑字符，定位 raster UNSUPPORTED 来源
        if !ctx.err_dumped.val {
          ctx.err_dumped.val = true
          let mut shown = 0
          for it in desktop_scene(ctx).items() {
            match it {
              @scene.TextItem(text~, font_size~, ..) | @scene.TextRunItem(text~, font_size~, ..) => {
                let sb = StringBuilder()
                for ch in text {
                  let code = ch.to_int()
                  if code >= 0x2000 && code <= 0xFFFF && !(code >= 0x4E00 && code <= 0x9FFF) {
                    sb.write_string("U+\{code.to_string(radix=16)} ")
                  }
                }
                let d = sb.to_string()
                if d != "" && shown < 30 {
                  shown += 1
                  @mooncoder.log_append("errdump f\{font_size}: \{d} | \{@mooncoder.js_substr(text, 0, 50)}")
                }
              }
              _ => ()
            }
          }
          @mooncoder.log_append("errdump 完成 \{shown} 条")
        }
      }
    }
  }
}

///|
/// Mark dirty and interrupt the dispatch wait so the next frame shows ASAP.
/// Streaming callbacks can fire many times per millisecond; throttle wakeups
/// to ~one per 12ms so the UI stays smooth instead of flooding the message
/// queue. The dispatch timeout still guarantees a frame within one tick.
fn desktop_repaint(ctx : DesktopCtx) -> Unit {
  ctx.dirty.val = true
  let now = @mooncoder.js_now_ms()
  if now - ctx.last_wake_ms.val >= 12.0 {
    ctx.last_wake_ms.val = now
    ignore(ctx.host.wake())
  }
}

///|
/// Push a system notice line into the transcript.
fn desktop_sys_msg(ctx : DesktopCtx, text : String) -> Unit {
  ctx.state.val.msgs.push(desktop_msg("sys", text))
  ctx.state.val = { ..ctx.state.val, scroll: 0 }
  desktop_repaint(ctx)
}

///|
/// Persist the session list (silent on failure).
fn desktop_persist_sessions(ctx : DesktopCtx) -> Unit {
  let st = ctx.state.val
  desktop_save_sessions(st.sessions, st.active_session)
}

///|
/// Toolbar "新建会话": title + keep the current session, open a fresh one.
fn desktop_new_session(ctx : DesktopCtx) -> Unit {
  let st0 = ctx.state.val
  st0.sessions[st0.active_session].title = desktop_session_title(st0.msgs)
  st0.sessions.push(Session::{ title: "新会话", msgs: [] })
  let idx = st0.sessions.length() - 1
  ctx.state.val = {
    ..st0,
    msgs: st0.sessions[idx].msgs,
    active_session: idx,
    scroll: 0,
    sidebar_search_focus: false,
  }
  ctx.wrap_cache.val.clear()
  desktop_persist_sessions(ctx)
  desktop_repaint(ctx)
}

///|
/// Sidebar click: swap the live transcript with the target session snapshot.
fn desktop_switch_session(ctx : DesktopCtx, idx : Int) -> Unit {
  let st0 = ctx.state.val
  if idx < 0 || idx >= st0.sessions.length() || idx == st0.active_session {
    return
  }
  if st0.busy {
    desktop_sys_msg(ctx, "正在生成回复，完成后再切换会话。")
    return
  }
  st0.sessions[st0.active_session].title = desktop_session_title(st0.msgs)
  ctx.state.val = {
    ..st0,
    msgs: st0.sessions[idx].msgs,
    active_session: idx,
    scroll: 0,
    sidebar_search_focus: false,
  }
  ctx.wrap_cache.val.clear()
  desktop_persist_sessions(ctx)
  desktop_repaint(ctx)
}

///|
/// Sidebar ✕: delete a session; always keep at least one session and stay
/// on a valid one (the neighbor after deletion, or a fresh empty session).
fn desktop_delete_session(ctx : DesktopCtx, idx : Int) -> Unit {
  let st0 = ctx.state.val
  if idx < 0 || idx >= st0.sessions.length() {
    return
  }
  if st0.busy && idx == st0.active_session {
    desktop_sys_msg(ctx, "正在生成回复，完成后再删除当前会话。")
    return
  }
  let kept : Array[Session] = []
  for i, s in st0.sessions {
    if i != idx {
      kept.push(s)
    }
  }
  if kept.length() == 0 {
    kept.push(Session::{ title: "新会话", msgs: [] })
  }
  let old_active = st0.active_session
  let mut new_active = if old_active < idx {
    old_active
  } else if old_active == idx {
    idx
  } else {
    old_active - 1
  }
  if new_active >= kept.length() {
    new_active = kept.length() - 1
  }
  if new_active < 0 {
    new_active = 0
  }
  ctx.state.val = {
    ..st0,
    msgs: kept[new_active].msgs,
    sessions: kept,
    active_session: new_active,
    scroll: 0,
    sidebar_search_focus: false,
  }
  ctx.wrap_cache.val.clear()
  desktop_persist_sessions(ctx)
  desktop_repaint(ctx)
}

///|
/// Sidebar ↻: reload the session list from disk and keep the first valid
/// active session. Unsaved in-memory drafts are discarded intentionally.
fn desktop_reload_sessions(ctx : DesktopCtx) -> Unit {
  let (sessions, active) = desktop_load_sessions()
  let safe_active = if active < 0 || active >= sessions.length() { 0 } else { active }
  ctx.state.val = {
    ..ctx.state.val,
    msgs: sessions[safe_active].msgs,
    sessions,
    active_session: safe_active,
    scroll: 0,
    sidebar_search_focus: false,
  }
  ctx.wrap_cache.val.clear()
  desktop_sys_msg(ctx, "会话列表已刷新。")
}

///|
/// Re-read the working directory listing for the workspace panel.
fn desktop_refresh_workspace(ctx : DesktopCtx) -> Unit {
  let listing = @mooncoder.list_dir_public(ctx.workspace_path.val)
  let files : Array[String] = []
  for line in desktop_split_lines(listing) {
    let t = line.trim().to_owned()
    if t != "" && files.length() < 40 {
      files.push(t)
    }
  }
  ctx.workspace_files.val = files
}

///|
/// Sub-directory candidates for the input-row workspace dropdown.
fn desktop_refresh_ws_dirs(ctx : DesktopCtx) -> Unit {
  let base = ctx.workspace_path.val
  let listing = @mooncoder.list_dir_public(base)
  let dirs : Array[String] = []
  for line in desktop_split_lines(listing) {
    let t = line.trim().to_owned()
    if t == "" || t.has_prefix("$") {
      continue
    }
    let full = if base == "." { t } else { base + "\\" + t }
    if @mooncoder.js_path_exists(full + "\\.") {
      dirs.push(t)
      if dirs.length() >= 30 {
        break
      }
    }
  }
  ctx.workspace_dirs.val = dirs
}

///|
/// Switch the agent working directory (affects run_command / list_dir cwd).
fn desktop_switch_workdir(ctx : DesktopCtx, dir : String) -> Unit {
  let base = ctx.workspace_path.val
  let full = if base == "." { dir } else { base + "\\" + dir }
  if !@mooncoder.js_path_exists(full + "\\.") {
    desktop_sys_msg(ctx, "目录不存在: \{full}")
    return
  }
  @mooncoder.set_tool_cwd(full)
  ctx.workspace_path.val = full
  ctx.ui.val = { ..ctx.ui.val, workdir: full }
  desktop_save_ui(ctx.exe_dir, ctx.ui.val)
  desktop_refresh_workspace(ctx)
  desktop_refresh_ws_dirs(ctx)
  desktop_sys_msg(ctx, "工作目录已切换为 \{full}")
}

///|
/// 附件按钮: pick a text file and append its content to the input box.
fn desktop_attach_file(ctx : DesktopCtx) -> Unit {
  let path = desktop_pick_file()
  if path == "" {
    return // cancelled
  }
  let mut content = @mooncoder.js_read_file(path)
  if content.has_prefix("ERROR") {
    desktop_sys_msg(ctx, "无法读取附件: \{path}")
    return
  }
  if content.length() > 200000 {
    content = @mooncoder.js_substr(content, 0, 200000) + "\n…（附件超长，已截断至 20 万字符）"
  }
  ctx.state.val = {
    ..ctx.state.val,
    input: ctx.state.val.input + "[附件: \{path}]\n\{content}\n",
  }
  desktop_repaint(ctx)
}

///|
/// Ctrl+Shift+C: copy the last AI message to the clipboard.
fn desktop_copy_last_ai(ctx : DesktopCtx) -> Unit {
  let mut text = ""
  let msgs = ctx.state.val.msgs
  let mut i = msgs.length()
  while i > 0 {
    i -= 1
    if msgs[i].role == "ai" && msgs[i].text != "" {
      text = msgs[i].text
      break
    }
  }
  if text == "" {
    desktop_sys_msg(ctx, "没有可复制的 AI 消息。")
    return
  }
  match ctx.host.write_clipboard(text) {
    Ok(_) =>
      desktop_sys_msg(ctx, "已复制最后一条 AI 消息（\{desktop_char_count(text)} 字）。")
    Err(_) => desktop_sys_msg(ctx, "复制失败。")
  }
}

///|
/// Ctrl+V: append clipboard text to the input box.
fn desktop_paste_clipboard(ctx : DesktopCtx) -> Unit {
  match ctx.host.read_clipboard() {
    Ok(text) =>
      if text != "" {
        ctx.state.val = {
          ..ctx.state.val,
          input: ctx.state.val.input + text,
        }
        desktop_repaint(ctx)
      }
    Err(_) => ()
  }
}

///|
/// Effective API key: ui json / `/key` override first, env/secrets fallback.
fn desktop_effective_key(ctx : DesktopCtx) -> String {
  let k = ctx.ui.val.api_key
  if k != "" {
    k
  } else {
    ctx.fallback_key
  }
}

///|
/// 模型条目显示名（唯一选择键）：JSON 对象优先取 name 字段，其次 model / id；
/// 纯字符串条目 name = model = 该字符串。同一 model ID 可存在于多家厂商，
/// 靠各自的 name 区分。
fn desktop_model_display(entry : String) -> String {
  let t = entry.trim().to_owned()
  if !t.has_prefix("{") {
    return t
  }
  let parsed : @json.Json = try @json.parse(t) catch {
    _ => @json.null
  }
  match parsed {
    @json.Object(map) => {
      for k in ["name", "model", "id"] {
        match map.get(k) {
          Some(@json.String(s)) if s != "" => return s
          _ => ()
        }
      }
      t
    }
    _ => t
  }
}

///|
/// 从 JSON 对象模型条目取字段；纯 ID 条目返回 ""（回落全局值）。
fn desktop_model_field(entry : String, field : String) -> String {
  let t = entry.trim().to_owned()
  if !t.has_prefix("{") {
    return ""
  }
  let parsed : @json.Json = try @json.parse(t) catch {
    _ => @json.null
  }
  match parsed {
    @json.Object(map) =>
      match map.get(field) {
        Some(@json.String(s)) => s.trim().to_owned()
        _ => ""
      }
    _ => ""
  }
}

///|
/// 显示名去重：若与 seen 中已有条目重名，自动追加 " #2"/" #3"… 后缀。
fn desktop_unique_display(seen : Array[String], name : String) -> String {
  let mut candidate = name
  let mut k = 2
  let mut dup = true
  while dup && k < 100 {
    dup = false
    for s in seen {
      if desktop_model_display(s) == candidate {
        dup = true
      }
    }
    if dup {
      candidate = "\{name} #\{k}"
      k += 1
    }
  }
  candidate
}

///|
/// 把 JSON 模型条目的 name 字段改写为 new_name（缺失则插入到对象头部）。
fn desktop_json_set_name(entry : String, new_name : String) -> String {
  let key = "\"name\""
  let n = entry.length()
  let klen = key.length()
  let mut ki = 1 // 跳过前导 '{'
  let mut found = -1
  while ki + klen <= n && found < 0 {
    if entry.substring(start=ki, end=ki + klen) == key {
      found = ki
    } else {
      ki += 1
    }
  }
  let quoted = @mooncoder.json_escape(new_name)
  if found < 0 {
    // 无 name 字段：插入到对象头部
    return "{\"name\":" + quoted + "," + entry.substring(start=1)
  }
  // 跳过 key 与值之间的空白和冒号，定位值字符串
  let mut j = found + klen
  while j < n {
    let c = entry.substring(start=j, end=j + 1)
    if c == " " || c == ":" || c == "\t" {
      j += 1
    } else {
      break
    }
  }
  if j >= n || entry.substring(start=j, end=j + 1) != "\"" {
    return "{\"name\":" + quoted + "," + entry.substring(start=1)
  }
  let q0 = j
  let mut q1 = q0 + 1
  while q1 < n {
    let c = entry.substring(start=q1, end=q1 + 1)
    if c == "\\" {
      q1 += 2
    } else if c == "\"" {
      break
    } else {
      q1 += 1
    }
  }
  if q1 >= n {
    return "{\"name\":" + quoted + "," + entry.substring(start=1)
  }
  entry.substring(start=0, end=q0) + quoted + entry.substring(start=q1 + 1)
}

///|
/// Switch model: shared by the /model command and the header dropdown.
fn desktop_select_model(ctx : DesktopCtx, model : String) -> Unit {
  ctx.ui.val = { ..ctx.ui.val, model }
  let mut found = false
  for m in ctx.ui.val.models {
    if m == model {
      found = true
    }
  }
  if !found {
    ctx.ui.val.models.push(model)
  }
  desktop_save_ui(ctx.exe_dir, ctx.ui.val)
  desktop_sys_msg(ctx, "模型已切换为 \{model} 并保存。")
}

///|
/// Open the settings dialog with a fresh editable copy of the saved prefs.
fn desktop_open_settings(ctx : DesktopCtx) -> Unit {
  ctx.settings.val = desktop_settings_draft(ctx.ui.val)
  ctx.settings_open.val = true
  ctx.dropdown_open.val = false
  ctx.panel_open.val = 0
  ctx.state.val = { ..ctx.state.val, input_focused: false, sidebar_search_focus: false }
  desktop_repaint(ctx)
}

///|
/// Open the help modal (菜单「帮助」).
fn desktop_open_help(ctx : DesktopCtx) -> Unit {
  ctx.help_open.val = true
  ctx.dropdown_open.val = false
  ctx.panel_open.val = 0
  ctx.state.val = { ..ctx.state.val, input_focused: false, sidebar_search_focus: false }
  desktop_repaint(ctx)
}

///|
fn desktop_close_help(ctx : DesktopCtx) -> Unit {
  ctx.help_open.val = false
  ctx.state.val = { ..ctx.state.val, input_focused: true }
  desktop_repaint(ctx)
}

///|
/// Close the dialog. Cancel restores the previously saved theme so the live
/// preview does not leak out.
fn desktop_close_settings(ctx : DesktopCtx, save : Bool) -> Unit {
  if save {
    let sd = ctx.settings.val
    let mut base_url = sd.base_url.trim().to_owned()
    let api_key = sd.api_key.trim().to_owned()
    let mut model = sd.model.trim().to_owned()
    let models : Array[String] = []
    // 去重按显示名（name 唯一键）；重名条目自动追加 " #2" 后缀而非丢弃
    for m in sd.models {
      let mut t = m.trim().to_owned()
      if t == "" {
        continue
      }
      let t_display = desktop_model_display(t)
      let mut dup = t_display == model
      if !dup {
        for kept in models {
          if desktop_model_display(kept) == t_display {
            dup = true
          }
        }
      }
      if dup {
        let u = desktop_unique_display(models, t_display)
        t = if t.has_prefix("{") {
          desktop_json_set_name(t, u)
        } else {
          u
        }
      }
      models.push(t)
    }
    if base_url == "" {
      base_url = DEFAULT_BASE_URL
    }
    if model == "" {
      model = if models.length() > 0 { desktop_model_display(models[0]) } else { DEFAULT_MODEL }
    }
    // 确保选中的模型在列表里（按显示名匹配；匹配不到才追加纯 ID）
    let mut selected_present = false
    for m in models {
      if desktop_model_display(m) == model {
        selected_present = true
      }
    }
    if !selected_present {
      models.push(model)
    }
    let theme = desktop_ascii_lower(sd.theme)
    ctx.ui.val = {
      ..ctx.ui.val,
      theme,
      base_url,
      api_key,
      model,
      models,
    }
    ctx.state.val = { ..ctx.state.val, theme: desktop_theme_by_name(theme) }
    desktop_save_ui(ctx.exe_dir, ctx.ui.val)
    ctx.settings_open.val = false
    ctx.settings.val = { ..sd, field: -1, notice: "" }
    desktop_sys_msg(ctx, "设置已保存 · 模型 \{model}")
  } else {
    ctx.state.val = { ..ctx.state.val, theme: desktop_theme_by_name(ctx.ui.val.theme) }
    ctx.settings_open.val = false
    ctx.settings.val = { ..ctx.settings.val, field: -1 }
    desktop_repaint(ctx)
  }
}

///|
/// Add the text in the “new model” field to the draft model list.
fn desktop_settings_add_model(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  let name = sd.new_model.trim().to_owned()
  if name == "" {
    ctx.settings.val = { ..sd, notice: "请输入模型 ID 再添加" }
    return
  }
  // JSON 条目（自定义端点/凭据）先校验合法性与必要字段
  if name.has_prefix("{") {
    let parsed : @json.Json = try @json.parse(name) catch {
      _ => @json.null
    }
    let mut ok = false
    match parsed {
      @json.Object(_) => ok = true
      _ => ()
    }
    if !ok {
      ctx.settings.val = { ..sd, notice: "JSON 格式无效，示例：{\"id\":\"kimi\",\"base_url\":\"https://…/v1\",\"api_key\":\"sk-…\"}" }
      desktop_repaint(ctx)
      return
    }
  }
  let models = desktop_clone_models(sd.models)
  // 显示名重复 → 自动追加 " #2" 后缀（JSON 条目同步改写其 name 字段）
  let new_display = desktop_model_display(name)
  let mut added = name
  let mut notice_text = "已添加模型 \{new_display}"
  let mut dup = false
  for m in models {
    if desktop_model_display(m) == new_display {
      dup = true
    }
  }
  if dup {
    let u = desktop_unique_display(models, new_display)
    added = if name.has_prefix("{") {
      desktop_json_set_name(name, u)
    } else {
      u
    }
    notice_text = "显示名重复，已自动命名为 \{u}"
  }
  models.push(added)
  ctx.settings.val = {
    ..sd,
    models,
    model: desktop_model_display(added),
    new_model: "",
    notice: notice_text,
  }
  desktop_repaint(ctx)
}

///|
/// Remove a model from the draft; keep at least one selectable model.
fn desktop_settings_remove_model(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  if idx < 0 || idx >= sd.models.length() {
    return
  }
  if sd.models.length() <= 1 {
    ctx.settings.val = { ..sd, notice: "至少保留一个模型" }
    return
  }
  let models : Array[String] = []
  for i, m in sd.models {
    if i != idx {
      models.push(m)
    }
  }
  let model = if sd.model == desktop_model_display(sd.models[idx]) {
    desktop_model_display(models[0])
  } else {
    sd.model
  }
  let scroll = sd.list_scroll.clamp(min=0, max=(models.length() - 1).clamp(min=0, max=10000))
  ctx.settings.val = {
    ..sd,
    models,
    model,
    list_scroll: scroll,
    notice: "已移除模型",
  }
  desktop_repaint(ctx)
}

///|
/// Select the model used by the draft configuration.
fn desktop_settings_select_model(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  if idx < 0 || idx >= sd.models.length() {
    return
  }
  ctx.settings.val = { ..sd, model: desktop_model_display(sd.models[idx]), notice: "" }
  desktop_repaint(ctx)
}

///|
/// Apply a theme as a live preview while the settings dialog is open.
fn desktop_settings_select_theme(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  let themes = desktop_themes()
  if idx < 0 || idx >= themes.length() {
    return
  }
  let name = themes[idx].name
  ctx.settings.val = { ..sd, theme: name, notice: "" }
  ctx.state.val = { ..ctx.state.val, theme: desktop_theme_by_name(name) }
  desktop_repaint(ctx)
}

///|
/// Append typed text to the currently focused settings field.
fn desktop_settings_append(ctx : DesktopCtx, text : String) -> Unit {
  let sd = ctx.settings.val
  if text == "" || text == "\r" {
    return
  }
  match sd.field {
    0 => ctx.settings.val = { ..sd, base_url: sd.base_url + text, notice: "" }
    1 => ctx.settings.val = { ..sd, api_key: sd.api_key + text, notice: "" }
    2 => ctx.settings.val = { ..sd, new_model: sd.new_model + text, notice: "" }
    _ => ()
  }
  desktop_repaint(ctx)
}

///|
/// Backspace in the focused settings field.
fn desktop_settings_backspace(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  match sd.field {
    0 =>
      if sd.base_url != "" {
        ctx.settings.val = { ..sd, base_url: desktop_drop_last(sd.base_url), notice: "" }
      }
    1 =>
      if sd.api_key != "" {
        ctx.settings.val = { ..sd, api_key: desktop_drop_last(sd.api_key), notice: "" }
      }
    2 =>
      if sd.new_model != "" {
        ctx.settings.val = { ..sd, new_model: desktop_drop_last(sd.new_model), notice: "" }
      }
    _ => ()
  }
  desktop_repaint(ctx)
}

///|
/// Paste clipboard text into the focused settings field.
fn desktop_settings_paste(ctx : DesktopCtx) -> Unit {
  match ctx.host.read_clipboard() {
    Ok(text) =>
      if text != "" {
        desktop_settings_append(ctx, text)
      }
    Err(_) => ()
  }
}

///|
/// Mouse click routing while the settings dialog is open.
fn desktop_handle_settings_click(
  ctx : DesktopCtx,
  position : @primitives.Point,
) -> Unit {
  let l = ctx.layout.val
  if pt_in(l.settings_close_rect, position) || pt_in(l.settings_cancel_rect, position) {
    desktop_close_settings(ctx, false)
    return
  }
  if pt_in(l.settings_save_rect, position) {
    desktop_close_settings(ctx, true)
    return
  }
  for _, (idx, r) in l.settings_field_rects {
    if pt_in(r, position) {
      let sd = ctx.settings.val
      ctx.settings.val = { ..sd, field: idx, notice: "" }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
  }
  for _, (idx, r) in l.settings_theme_rects {
    if pt_in(r, position) {
      desktop_settings_select_theme(ctx, idx)
      return
    }
  }
  for _, (idx, r) in l.settings_model_del_rects {
    if pt_in(r, position) {
      desktop_settings_remove_model(ctx, idx)
      return
    }
  }
  for _, (idx, r) in l.settings_model_rects {
    if pt_in(r, position) {
      desktop_settings_select_model(ctx, idx)
      return
    }
  }
  if pt_in(l.settings_add_rect, position) {
    desktop_settings_add_model(ctx)
    return
  }
  // Modal: clicks inside/outside the panel are swallowed.
  ctx.dirty.val = true
}

///|
/// Wheel scrolling inside the settings model list.
fn desktop_settings_wheel(ctx : DesktopCtx, notches : Int) -> Bool {
  if !ctx.settings_open.val || notches == 0 {
    return false
  }
  let l = ctx.layout.val
  let (hp, _) = ctx.hover_pos.val
  if !pt_in(l.settings_list_rect, hp) {
    return false
  }
  let sd = ctx.settings.val
  let rows = ((l.settings_list_rect.size().height() - 4.0) / SETTINGS_ROW_H).to_int().clamp(min=1, max=20)
  let max_scroll = (sd.models.length() - rows).clamp(min=0, max=10000)
  let next = (sd.list_scroll - notches).clamp(min=0, max=max_scroll)
  if next != sd.list_scroll {
    ctx.settings.val = { ..sd, list_scroll: next }
    ctx.dirty.val = true
  }
  true
}

///|
/// Slash-command tokenizer (whitespace separated).
fn desktop_tokens(line : String) -> Array[String] {
  let out : Array[String] = []
  let buf = StringBuilder()
  for ch in line {
    let c : Char = ch
    if c == ' ' || c == '\t' {
      if buf.to_string() != "" {
        out.push(buf.to_string())
        buf.reset()
      }
    } else {
      buf.write_char(c)
    }
  }
  if buf.to_string() != "" {
    out.push(buf.to_string())
  }
  out
}

///|
/// Handle runtime slash commands. Returns true when the input was consumed
/// (must not be forwarded to the model).
fn desktop_handle_command(ctx : DesktopCtx, line : String) -> Bool {
  let trimmed = line.trim().to_owned()
  if !trimmed.has_prefix("/") {
    return false
  }
  let tokens = desktop_tokens(trimmed)
  let cmd = if tokens.length() > 0 { desktop_ascii_lower(tokens[0]) } else { "" }
  let arg = if tokens.length() > 1 {
    trimmed[tokens[0].length() + 1:].to_string().trim().to_owned()
  } else {
    ""
  }
  match cmd {
    "/themes" => {
      let names = StringBuilder()
      for i, t in desktop_themes() {
        if i > 0 {
          names.write_string(", ")
        }
        names.write_string(t.name)
      }
      desktop_sys_msg(ctx, "可用配色：\{names}")
    }
    "/theme" =>
      if arg == "" {
        desktop_sys_msg(ctx, "用法：/theme <名称>（/themes 查看列表）")
      } else {
        match desktop_find_theme(desktop_ascii_lower(arg)) {
          Some(_) => {
            ctx.ui.val = { ..ctx.ui.val, theme: desktop_ascii_lower(arg) }
            ctx.state.val = { ..ctx.state.val, theme: desktop_theme_by_name(arg) }
            desktop_save_ui(ctx.exe_dir, ctx.ui.val)
            desktop_sys_msg(ctx, "配色已切换为 \{desktop_ascii_lower(arg)} 并保存。")
          }
          None =>
            desktop_sys_msg(ctx, "未知配色 \"\{arg}\"。/themes 查看可用列表。")
        }
      }
    "/model" =>
      if arg == "" {
        desktop_sys_msg(ctx, "用法：/model <name 或模型id>（当前：\{ctx.ui.val.model}）")
      } else {
        // 先按显示名（name）精确匹配；再按 model id 唯一命中
        let mut found = ""
        let mut id_hits = 0
        let mut id_name = ""
        for m in ctx.ui.val.models {
          let d = desktop_model_display(m)
          if d == arg {
            found = d
          } else if found == "" && desktop_model_field(m, "model") == arg {
            id_hits += 1
            id_name = d
          } else if found == "" && m == arg {
            id_hits += 1
            id_name = d
          }
        }
        if found != "" {
          desktop_select_model(ctx, found)
        } else if id_hits == 1 {
          desktop_select_model(ctx, id_name)
        } else if id_hits > 1 {
          desktop_sys_msg(ctx, "模型 id \{arg} 存在于多家厂商条目（\{id_hits} 个），请用显示名选择。")
        } else {
          desktop_select_model(ctx, arg)
        }
      }
    "/url" =>
      if arg == "" {
        desktop_sys_msg(ctx, "用法：/url <base_url>（当前：\{ctx.ui.val.base_url}）")
      } else {
        ctx.ui.val = { ..ctx.ui.val, base_url: arg }
        desktop_save_ui(ctx.exe_dir, ctx.ui.val)
        desktop_sys_msg(ctx, "端点已切换为 \{arg} 并保存。")
      }
    "/key" =>
      if arg == "" {
        desktop_sys_msg(ctx, "用法：/key <api_key>")
      } else {
        ctx.ui.val = { ..ctx.ui.val, api_key: arg }
        desktop_save_ui(ctx.exe_dir, ctx.ui.val)
        desktop_sys_msg(ctx, "API key 已更新并保存（\{arg.length()} 字符）。")
      }
    "/config" => {
      let key = desktop_effective_key(ctx)
      let key_desc = if key == "" { "（未设置）" } else { "（已设置 \{key.length()} 字符）" }
      desktop_sys_msg(
        ctx,
        "当前配置 → base_url: \{ctx.ui.val.base_url} | model: \{ctx.ui.val.model} | theme: \{ctx.ui.val.theme} | models: \{ctx.ui.val.models.length()} | api_key: \{key_desc}",
      )
    }
    "/settings" => desktop_open_settings(ctx)
    _ =>
      desktop_sys_msg(
        ctx,
        "未知命令 \{cmd}。可用：/settings /model /url /key /theme /themes /config",
      )
  }
  true
}

///|
/// Async submit: push the user message, spawn a background agent task that
/// streams the reply into a live "ai" message. Never blocks the UI loop.
fn desktop_submit(ctx : DesktopCtx) -> Unit {
  let prompt = ctx.state.val.input
  if prompt == "" || ctx.state.val.busy {
    return
  }
  if desktop_handle_command(ctx, prompt) {
    ctx.state.val = { ..ctx.state.val, input: "", scroll: 0 }
    desktop_repaint(ctx)
    return
  }
  ctx.state.val = {
    ..ctx.state.val,
    input: "",
    busy: true,
    busy_started: @mooncoder.js_now_ms(),
    notice: "",
    scroll: 0,
  }
  ctx.last_timer_sec.val = -1
  ctx.state.val.msgs.push(desktop_msg("user", prompt))
  // title the session from its first user message
  let st = ctx.state.val
  if st.sessions[st.active_session].title == "新会话" || st.sessions[st.active_session].title == "" {
    st.sessions[st.active_session].title = desktop_session_title(st.msgs)
    desktop_persist_sessions(ctx)
  }
  ctx.dirty.val = true
  let tg = match ctx.tg {
    Some(t) => t
    None => {
      ctx.state.val.msgs.push(desktop_msg("sys", "内部错误：任务组未就绪。"))
      ctx.state.val = { ..ctx.state.val, busy: false }
      desktop_repaint(ctx)
      return
    }
  }
  // Rebuild the config from the current prefs on every submission.
  // 当前选中模型若为 JSON 条目（含 base_url/api_key/model），优先使用其专属
  // 端点与凭据；缺省字段回落全局 base_url/api_key。
  let mut base = ctx.ui.val.base_url
  let mut key = desktop_effective_key(ctx)
  let mut model_id = ctx.ui.val.model
  for entry in ctx.ui.val.models {
    if desktop_model_display(entry) == model_id {
      let b = desktop_model_field(entry, "base_url")
      let k = desktop_model_field(entry, "api_key")
      let m = desktop_model_field(entry, "model")
      if b != "" {
        base = b
      }
      if k != "" {
        key = k
      }
      if m != "" {
        model_id = m
      }
    }
  }
  @mooncoder.log_append("请求目标: base=\{base} model=\{model_id} key=\{if key == "" { "未配置" } else { "已配置" }}")
  let config : @mooncoder.Config? = if key == "" {
    None
  } else {
    Some(@mooncoder.Config::make(key, base, model_id))
  }
  tg.spawn_bg(() => {
    match config {
      None => {
        ctx.state.val.msgs.push(desktop_msg("sys", "未找到 API key：请设置 ZAI_CODING_CN_API_KEY 或使用 /key <key> 设置。"))
        ctx.state.val = { ..ctx.state.val, busy: false }
        desktop_repaint(ctx)
      }
      Some(config) => {
        // A live (empty) AI message is appended immediately, so the user sees
        // feedback on the very first frame while the request is in flight.
        ctx.state.val.msgs.push(desktop_msg("ai", ""))
        let idx = ctx.state.val.msgs.length() - 1
        let content = Ref("")
        let got_content = Ref(false)
        let flush = fn() {
          ctx.state.val.msgs[idx].text = content.val
          desktop_repaint(ctx)
        }
        @mooncoder.run_once_stream_with_callback(
          config,
          prompt,
          on_delta=fn(s) {
            // first content delta auto-collapses the reasoning section
            if !got_content.val {
              got_content.val = true
              ctx.state.val.msgs[idx].show_reasoning = false
            }
            content.val = content.val + s
            flush()
          },
          on_reasoning=fn(s) {
            let m = ctx.state.val.msgs[idx]
            m.reasoning = m.reasoning + s
            // while nothing else is visible yet, keep the thinking expanded
            if !got_content.val {
              m.show_reasoning = true
            }
            desktop_repaint(ctx)
          },
          on_tool=fn(name, args) {
            let mut a = args
            if a.length() > 60 {
              a = @mooncoder.js_substr(a, 0, 60) + "…"
            }
            ctx.state.val.msgs[idx].tool_log.push("[运行] \{name} \{a}")
            desktop_repaint(ctx)
          },
          on_tool_result=fn(result) {
            let mut r = result
            if r.length() > 200 {
              r = @mooncoder.js_substr(r, 0, 200) + "…"
            }
            let text = "[完成] \{r}"
            ctx.state.val.msgs[idx].tool_log.push(text)
            desktop_repaint(ctx)
          },
          on_done=fn(result) {
            match result {
              Ok(reply) => ctx.state.val.msgs[idx].text = reply
              Err(err) => {
                ctx.state.val.msgs[idx].text = ""
                ctx.state.val.msgs.push(desktop_msg("sys", "请求失败: \{err}"))
              }
            }
            ctx.state.val = { ..ctx.state.val, busy: false }
            desktop_persist_sessions(ctx)
            desktop_repaint(ctx)
          },
          dangerous=ctx.ui.val.dangerous,
          confirm=async fn(name, args) {
            // session-level "always allow" list (memory only)
            if ctx.session_allow.val.contains(name) {
              return true
            }
            let decision : Ref[Int] = Ref(0)
            ctx.pending_confirm.val = Some({ name, args, decision })
            desktop_repaint(ctx)
            // All MoonBit code runs on the main thread under the gpui-driven
            // external event loop, so sleeping here lets pointer events flow
            // and the UI writes `decision` — the agent task just suspends.
            while decision.val == 0 && !ctx.done.val {
              @async.sleep(50)
            }
            ctx.pending_confirm.val = None
            if decision.val == 2 {
              ctx.session_allow.val.set(name, true)
            }
            desktop_repaint(ctx)
            decision.val == 1 || decision.val == 2
          },
        )
      }
    }
  })
}

///|
/// Scroll offset clamped against the cached wrap results.
fn desktop_clamp_scroll(ctx : DesktopCtx) -> Unit {
  let state = ctx.state.val
  let side = if ctx.sidebar_open.val { SIDEBAR_W } else { 0.0 }
  let wsp = if ctx.workspace_open.val { WORKSPACE_W } else { 0.0 }
  let max_units = ((state.width - side - wsp - 2.0 * MARGIN - 14.0) / (FONT_SIZE * 0.62)).to_int().clamp(min=10, max=200)
  let total = desktop_total_lines(ctx, state, max_units)
  let visible = ((state.height - STATUS_H - desktop_input_height(state) - 46.0 - TOOLBAR_H - WELCOME_H) / LINE_HEIGHT).to_int().clamp(min=1, max=10000)
  let max_scroll = if total > visible { total - visible } else { 0 }
  ctx.state.val = { ..state, scroll: state.scroll.clamp(min=0, max=max_scroll) }
}

///|
/// Mouse hit-testing + scrollbar drag.
fn desktop_handle_pointer(
  ctx : DesktopCtx,
  kind : Int, // 7 move, 8 down, 9 up
  position : @primitives.Point,
  pressed : Bool, // primary button down for this event
) -> Unit {
  let l = ctx.layout.val
  let state = ctx.state.val
  ctx.hover_pos.val = (position, true)
  let mut menu_hover = false
  for _, (_, r) in l.menu_rects {
    if pt_in(r, position) {
      menu_hover = true
    }
  }
  ctx.hover.val = pt_in(l.input_rect, position) ||
    pt_in(l.send_rect, position) ||
    pt_in(l.track_rect, position) ||
    pt_in(l.tb_new_rect, position) ||
    pt_in(l.tb_sessions_rect, position) ||
    pt_in(l.tb_workspace_rect, position) ||
    pt_in(l.tb_settings_rect, position) ||
    pt_in(l.sidebar_search_rect, position) ||
    pt_in(l.sidebar_refresh_rect, position) ||
    pt_in(l.att_rect, position) ||
    pt_in(l.inp_ws_rect, position) ||
    pt_in(l.inp_model_rect, position) ||
    menu_hover ||
    (ctx.sidebar_open.val && pt_in(l.sidebar_rect, position)) ||
    ctx.dropdown_open.val ||
    ctx.panel_open.val != 0 ||
    ctx.settings_open.val
  // scrollbar dragging: movement while the button is held inside a drag
  if kind == 7 {
    match ctx.scroll_drag.val {
      Some(grab) => {
        let track_h = l.track_rect.size().height()
        let thumb_h = l.thumb_rect.size().height()
        if track_h > thumb_h && l.scrollable > 0 {
          let ty = position.y() - grab
          // thumb 底部=最新：thumb 越靠上 → scroll 越大
          let ratio = (1.0 - (ty - l.track_rect.top()) / (track_h - thumb_h)).clamp(min=0.0, max=1.0)
          let target = (ratio * l.scrollable.to_double()).to_int()
          if target != state.scroll {
            ctx.state.val = { ..state, scroll: target }
            ctx.dirty.val = true
          }
        }
        return
      }
      None => ()
    }
  }
  if kind == 8 && pressed {
    // -1. dangerous-operation confirm overlay swallows all clicks
    if ctx.pending_confirm.val is Some(req) {
      if pt_in(l.confirm_allow_rect, position) {
        req.decision.val = 1
      } else if pt_in(l.confirm_always_rect, position) {
        req.decision.val = 2
      } else if pt_in(l.confirm_deny_rect, position) {
        req.decision.val = 3
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // -0.5 settings dialog is modal
    if ctx.settings_open.val {
      desktop_handle_settings_click(ctx, position)
      desktop_update_cursor(ctx)
      return
    }
    // -0.6 help modal is modal（点关闭或面板外关闭）
    if ctx.help_open.val {
      if pt_in(l.help_close_rect, position) || !pt_in(l.help_panel_rect, position) {
        desktop_close_help(ctx)
      }
      desktop_update_cursor(ctx)
      return
    }
    // -1. exit confirmation overlay (modal)
    if ctx.exit_confirm_open.val {
      if pt_in(l.exit_stop_rect, position) {
        ctx.exit_confirm_open.val = false
        ctx.done.val = true
        ctx.dirty.val = true
      } else if pt_in(l.exit_cancel_rect, position) {
        ctx.exit_confirm_open.val = false
        ctx.dirty.val = true
      }
      // 点击面板外不关闭（模态）
      desktop_update_cursor(ctx)
      return
    }
    // 0. menu bar items
    let mut menu_hit = false
    for _, (mi, r) in l.menu_rects {
      if !menu_hit && pt_in(r, position) {
        match mi {
          0 => desktop_new_session(ctx)
          1 => {
            ctx.sidebar_open.val = !ctx.sidebar_open.val
            ctx.state.val = { ..ctx.state.val, sidebar_search_focus: false }
          }
          2 => {
            let opening = !ctx.workspace_open.val
            ctx.workspace_open.val = opening
            if opening {
              desktop_refresh_workspace(ctx)
            }
          }
          3 => desktop_open_settings(ctx)
          4 => desktop_open_help(ctx)
          _ => ()
        }
        menu_hit = true
      }
    }
    if menu_hit {
      ctx.dropdown_open.val = false
      ctx.panel_open.val = 0
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 0. input-row panels: item clicks, then click-away close
    if ctx.panel_open.val == 1 {
      let mut consumed = false
      for _, (i, r) in l.ws_panel_items {
        if !consumed && pt_in(r, position) {
          let dirs = ctx.workspace_dirs.val
          if i >= 0 && i < dirs.length() {
            desktop_switch_workdir(ctx, dirs[i])
          }
          ctx.panel_open.val = 0
          ctx.dirty.val = true
          consumed = true
        }
      }
      if consumed {
        desktop_update_cursor(ctx)
        return
      }
      if !pt_in(l.ws_panel_rect, position) && !pt_in(l.inp_ws_rect, position) {
        ctx.panel_open.val = 0
        ctx.dirty.val = true
      }
    } else if ctx.panel_open.val == 2 {
      let mut consumed = false
      for _, (i, r) in l.model_panel_items {
        if !consumed && pt_in(r, position) {
          let models = ctx.ui.val.models
          if i >= 0 && i < models.length() {
            desktop_select_model(ctx, desktop_model_display(models[i]))
          }
          ctx.panel_open.val = 0
          ctx.dirty.val = true
          consumed = true
        }
      }
      if consumed {
        desktop_update_cursor(ctx)
        return
      }
      if pt_in(l.model_manage_rect, position) {
        ctx.panel_open.val = 0
        desktop_open_settings(ctx)
        desktop_update_cursor(ctx)
        return
      }
      if !pt_in(l.model_panel_rect, position) && !pt_in(l.inp_model_rect, position) {
        ctx.panel_open.val = 0
        ctx.dirty.val = true
      }
    }
    // 1. 顶栏模型 chip 已移除（模型管理走设置对话框 / 输入区「模型▾」/ /model）
    // 2. dropdown items / outside click closes it
    if ctx.dropdown_open.val {
      let mut consumed = false
      for _, (i, r) in l.dropdown_items {
        if !consumed && pt_in(r, position) {
          let models = ctx.ui.val.models
          if i >= 0 && i < models.length() {
            desktop_select_model(ctx, desktop_model_display(models[i]))
          }
          ctx.dropdown_open.val = false
          ctx.dirty.val = true
          consumed = true
        }
      }
      if consumed {
        desktop_update_cursor(ctx)
        return
      }
      if pt_in(l.model_manage_rect, position) {
        ctx.dropdown_open.val = false
        desktop_open_settings(ctx)
        desktop_update_cursor(ctx)
        return
      }
      if !pt_in(l.panel_rect, position) {
        ctx.dropdown_open.val = false
        ctx.dirty.val = true
      }
    }
    // 3. toolbar buttons: 新建会话 / 会话 ▾ / 工作区
    if pt_in(l.tb_new_rect, position) {
      desktop_new_session(ctx)
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.tb_sessions_rect, position) {
      ctx.sidebar_open.val = !ctx.sidebar_open.val
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.tb_workspace_rect, position) {
      let opening = !ctx.workspace_open.val
      ctx.workspace_open.val = opening
      if opening {
        desktop_refresh_workspace(ctx)
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.tb_settings_rect, position) {
      desktop_open_settings(ctx)
      desktop_update_cursor(ctx)
      return
    }
    if ctx.sidebar_open.val && pt_in(l.sidebar_new_rect, position) {
      desktop_new_session(ctx)
      desktop_update_cursor(ctx)
      return
    }
    if ctx.sidebar_open.val && pt_in(l.sidebar_refresh_rect, position) {
      desktop_reload_sessions(ctx)
      desktop_update_cursor(ctx)
      return
    }
    if ctx.sidebar_open.val && pt_in(l.sidebar_search_rect, position) {
      ctx.state.val = {
        ..ctx.state.val,
        sidebar_search_focus: true,
        input_focused: false,
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if ctx.workspace_open.val && pt_in(l.workspace_refresh_rect, position) {
      desktop_refresh_workspace(ctx)
      desktop_sys_msg(ctx, "工作区已刷新。")
      desktop_update_cursor(ctx)
      return
    }
    if ctx.workspace_open.val {
      for _, (f, r) in l.workspace_file_rects {
        if pt_in(r, position) {
          let full = if ctx.workspace_path.val == "." { f } else { ctx.workspace_path.val + "\\" + f }
          if !@mooncoder.js_path_exists(full + "\\.") {
            let st = ctx.state.val
            ctx.state.val = {
              ..st,
              input: st.input + (if st.input == "" { "" } else { " " }) + full,
              input_focused: true,
            }
            desktop_repaint(ctx)
          }
          desktop_update_cursor(ctx)
          return
        }
      }
    }
    // 3d. input-row tool buttons: 附件 / 工作区▾ / 模型▾ (mutually exclusive)
    if pt_in(l.att_rect, position) {
      desktop_attach_file(ctx)
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.inp_ws_rect, position) {
      if ctx.panel_open.val == 1 {
        ctx.panel_open.val = 0
      } else {
        ctx.panel_open.val = 1
        ctx.dropdown_open.val = false
        desktop_refresh_ws_dirs(ctx)
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.inp_model_rect, position) {
      if ctx.panel_open.val == 2 {
        ctx.panel_open.val = 0
      } else {
        ctx.panel_open.val = 2
        ctx.dropdown_open.val = false
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 3c. transcript fold headers: reasoning 思考过程 / 工具调用
    // 3d. 空状态快捷键胶囊：设置 / 新建 / 复制
    if ctx.state.val.msgs.length() == 0 && l.welcome_actions.length() > 0 {
      let mut wa_consumed = false
      for _, (ai, r) in l.welcome_actions {
        if !wa_consumed && pt_in(r, position) {
          match ai {
            0 => desktop_open_settings(ctx)
            1 => desktop_new_session(ctx)
            2 => desktop_copy_last_ai(ctx)
            _ => ()
          }
          wa_consumed = true
        }
      }
      if wa_consumed {
        desktop_update_cursor(ctx)
        return
      }
    }
    // 3e. 空状态快捷提示胶囊：点击填入示例提示词
    if ctx.state.val.msgs.length() == 0 && l.quick_prompts.length() > 0 {
      let mut qp_consumed = false
      for _, (prompt, r) in l.quick_prompts {
        if !qp_consumed && pt_in(r, position) {
          ctx.state.val = {
            ..ctx.state.val,
            input: prompt,
            input_focused: true,
          }
          ctx.dirty.val = true
          qp_consumed = true
        }
      }
      if qp_consumed {
        desktop_update_cursor(ctx)
        return
      }
    }
    let mut fold_consumed = false
    for _, (mi, r) in l.reasoning_headers {
      if !fold_consumed && pt_in(r, position) {
        let m = ctx.state.val.msgs[mi]
        m.show_reasoning = !m.show_reasoning
        ctx.dirty.val = true
        fold_consumed = true
      }
    }
    for _, (mi, r) in l.tool_headers {
      if !fold_consumed && pt_in(r, position) {
        let m = ctx.state.val.msgs[mi]
        m.show_tools = !m.show_tools
        ctx.dirty.val = true
        fold_consumed = true
      }
    }
    if fold_consumed {
      desktop_update_cursor(ctx)
      return
    }
    // 3b. sidebar session items (✕ delete zones checked first)
    if ctx.sidebar_open.val {
      let mut consumed = false
      for _, (i, r) in l.sidebar_del_rects {
        if !consumed && pt_in(r, position) {
          desktop_delete_session(ctx, i)
          consumed = true
        }
      }
      if consumed {
        desktop_update_cursor(ctx)
        return
      }
      for _, (i, r) in l.sidebar_items {
        if !consumed && pt_in(r, position) {
          desktop_switch_session(ctx, i)
          consumed = true
        }
      }
      if consumed {
        desktop_update_cursor(ctx)
        return
      }
    }
    // 4. send button
    if pt_in(l.send_rect, position) {
      if !state.busy && state.input != "" {
        desktop_submit(ctx)
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 4. input box focuses the editor
    if pt_in(l.input_rect, position) {
      ctx.state.val = { ..ctx.state.val, input_focused: true, sidebar_search_focus: false }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 5. scrollbar: jump + begin drag
    if pt_in(l.track_rect, position) && l.scrollable > 0 {
      let track_h = l.track_rect.size().height()
      let thumb_h = l.thumb_rect.size().height()
      let grab = if pt_in(l.thumb_rect, position) {
        position.y() - l.thumb_rect.top()
      } else {
        let half = thumb_h * 0.5
        let ty = (position.y() - half).clamp(min=l.track_rect.top(), max=l.track_rect.top() + track_h - thumb_h)
        // thumb 底部=最新：点击轨道按反演映射换算 scroll
        let ratio = if track_h > thumb_h { 1.0 - (ty - l.track_rect.top()) / (track_h - thumb_h) } else { 0.0 }
        let target = (ratio * l.scrollable.to_double()).to_int()
        ctx.state.val = { ..ctx.state.val, scroll: target }
        half
      }
      ctx.scroll_drag.val = Some(grab)
      ctx.dirty.val = true
      ctx.cursor_kind.val = -1 // force cursor refresh
      desktop_update_cursor(ctx)
      return
    }
    // 6. clicking the transcript closes the dropdown (already handled) and
    //    unfocuses nothing; keep focus for typing.
  }
  if kind == 9 && ctx.scroll_drag.val != None {
    ctx.scroll_drag.val = None
    ctx.dirty.val = true
  }
  desktop_update_cursor(ctx)
}

///|
/// Process one batch of gpui events.
fn desktop_handle_events(ctx : DesktopCtx, events : Array[@platform.Event]) -> Unit {
  for event in events {
    if event.window() == ctx.window {
      let kind = event.kind()
      match kind {
        @platform.Resized(width~, height~) =>
          if width > 0.0 && height > 0.0 && !width.is_nan() && !height.is_nan() {
            ctx.state.val = { ..ctx.state.val, width, height }
            // B: 拖动边框时 WM_SIZE 风暴 — 记录时间戳，present_if_dirty 节流
            ctx.resize_pending.val = true
            ctx.last_resize_ms.val = @mooncoder.js_now_ms()
            ctx.dirty.val = true
          }
        @platform.ScaleChanged =>
          ctx.state.val = { ..ctx.state.val, scale: event.scale() }
        @platform.Input(@primitives.TextInput(text~)) =>
          if ctx.settings_open.val {
            desktop_settings_append(ctx, text)
          } else if ctx.state.val.sidebar_search_focus && ctx.sidebar_open.val && text != "\r" {
            ctx.state.val = {
              ..ctx.state.val,
              sidebar_query: ctx.state.val.sidebar_query + text,
            }
            ctx.dirty.val = true
          } else if text != "\r" {
            ctx.state.val = { ..ctx.state.val, input: ctx.state.val.input + text }
            ctx.dirty.val = true
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.Backspace, ..),
        ) =>
          if ctx.settings_open.val {
            desktop_settings_backspace(ctx)
          } else if ctx.state.val.sidebar_search_focus && ctx.sidebar_open.val {
            ctx.state.val = {
              ..ctx.state.val,
              sidebar_query: desktop_drop_last(ctx.state.val.sidebar_query),
            }
            ctx.dirty.val = true
          } else if ctx.state.val.input != "" {
            ctx.state.val = {
              ..ctx.state.val,
              input: desktop_drop_last(ctx.state.val.input),
            }
            ctx.dirty.val = true
          }
        @platform.Input(@primitives.PointerMoved(position~)) =>
          desktop_handle_pointer(ctx, 7, position, false)
        @platform.Input(
          @primitives.PointerButtonPressed(position~, button=@primitives.Primary, ..),
        ) => desktop_handle_pointer(ctx, 8, position, true)
        @platform.Input(
          @primitives.PointerButtonReleased(position~, button=@primitives.Primary, ..),
        ) => desktop_handle_pointer(ctx, 9, position, false)
        // 鼠标滚轮：Windows 后端 WM_MOUSEWHEEL 每格 delta.y = ±40，
        // 正值 = 滚轮前推（想回看旧消息）→ scroll 增大（回看偏移）。
        @platform.Input(@primitives.Scroll(position=_, delta~, modifiers=_)) => {
          let notches = (delta.y() / 40.0).to_int()
          if ctx.settings_open.val {
            ignore(desktop_settings_wheel(ctx, notches))
          } else if notches != 0 {
            let before = ctx.state.val.scroll
            ctx.state.val = {
              ..ctx.state.val,
              scroll: (ctx.state.val.scroll + notches).clamp(min=0, max=100000),
            }
            desktop_clamp_scroll(ctx)
            @mooncoder.log_append("wheel notches=\{notches} scroll \{before} -> \{ctx.state.val.scroll}")
            ctx.dirty.val = true
          }
        }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.PageUp, ..),
        ) =>
          if !ctx.settings_open.val {
            let visible = ((ctx.state.val.height - STATUS_H - desktop_input_height(ctx.state.val) - 46.0) / LINE_HEIGHT).to_int().clamp(min=1, max=200)
            ctx.state.val = {
              ..ctx.state.val,
              scroll: (ctx.state.val.scroll + visible).clamp(min=0, max=100000),
            }
            desktop_clamp_scroll(ctx)
            ctx.dirty.val = true
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.PageDown, ..),
        ) =>
          if !ctx.settings_open.val {
            let visible = ((ctx.state.val.height - STATUS_H - desktop_input_height(ctx.state.val) - 46.0) / LINE_HEIGHT).to_int().clamp(min=1, max=200)
            ctx.state.val = {
              ..ctx.state.val,
              scroll: (ctx.state.val.scroll - visible).clamp(min=0, max=100000),
            }
            desktop_clamp_scroll(ctx)
            ctx.dirty.val = true
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.Character(ch), modifiers~, ..),
        ) => {
          let c = desktop_ascii_lower(ch)
          if ctx.settings_open.val {
            if modifiers.control() && c == "v" {
              desktop_settings_paste(ctx)
            } else if modifiers.control() && c == "s" {
              desktop_close_settings(ctx, true)
            }
          } else if modifiers.control() && c == "v" {
            desktop_paste_clipboard(ctx)
          } else if modifiers.control() && modifiers.shift() && c == "c" {
            desktop_copy_last_ai(ctx)
          } else if modifiers.control() && c == "," {
            desktop_open_settings(ctx)
          } else if modifiers.control() && c == "n" {
            desktop_new_session(ctx)
          }
        }
        @platform.Input(
          @primitives.KeyPressed(
            key=@primitives.Enter,
            modifiers~,
            ..,
          ),
        ) => {
          if ctx.settings_open.val {
            if ctx.settings.val.field == 2 {
              desktop_settings_add_model(ctx)
            } else {
              desktop_close_settings(ctx, true)
            }
            ctx.dirty.val = true
          } else if ctx.state.val.sidebar_search_focus && ctx.sidebar_open.val {
            ctx.state.val = { ..ctx.state.val, sidebar_search_focus: false }
            ctx.dirty.val = true
          } else if modifiers.shift() || modifiers.control() {
            ctx.state.val = { ..ctx.state.val, input: ctx.state.val.input + "\n" }
            ctx.dirty.val = true
          } else {
            desktop_submit(ctx)
            ctx.dirty.val = true
          }
        }
        @platform.Input(@primitives.KeyPressed(key=@primitives.Escape, ..)) => {
          // Esc: dismiss the confirm dialog as 拒绝 first, then close the
          // model dropdown, then the input-row panels, then the sidebar,
          // then the workspace panel; only then exit.
          if ctx.exit_confirm_open.val {
            ctx.exit_confirm_open.val = false
            ctx.dirty.val = true
          } else if ctx.help_open.val {
            desktop_close_help(ctx)
          } else if ctx.pending_confirm.val is Some(req) {
            req.decision.val = 3
            ctx.dirty.val = true
          } else if ctx.settings_open.val {
            desktop_close_settings(ctx, false)
          } else if ctx.state.val.sidebar_search_focus {
            ctx.state.val = { ..ctx.state.val, sidebar_search_focus: false }
            ctx.dirty.val = true
          } else if ctx.dropdown_open.val {
            ctx.dropdown_open.val = false
            ctx.dirty.val = true
          } else if ctx.panel_open.val != 0 {
            ctx.panel_open.val = 0
            ctx.dirty.val = true
          } else if ctx.sidebar_open.val {
            ctx.sidebar_open.val = false
            ctx.dirty.val = true
          } else if ctx.workspace_open.val {
            ctx.workspace_open.val = false
            ctx.dirty.val = true
          } else {
            ctx.done.val = true
          }
        }
        // WM_CLOSE (titlebar ✕): busy 时先弹退出确认，不直接退出。
        // Destroyed 表示窗口已不存在，只能结束。ExitRequested 由宿主发出，
        // 同样走确认路径。不要在这里调 request_exit()（WM_CLOSE ping-pong）。
        @platform.CloseRequested | @platform.ExitRequested =>
          if ctx.state.val.busy && !ctx.exit_confirm_open.val {
            ctx.exit_confirm_open.val = true
            ctx.dirty.val = true
          } else {
            ctx.done.val = true
          }
        @platform.Destroyed => ctx.done.val = true
        @platform.Created | @platform.Wake | @platform.FocusChanged(_) |
        @platform.VisibilityChanged(_) => ctx.dirty.val = true
        // FrameCompleted 只是"上一帧已上屏"的通知。绝不能置 dirty：那会形成
        // present → FrameCompleted → dirty → present 的自激励循环（曾导致
        // busy 风暴与 CPU 空转）。
        @platform.FrameCompleted => ()
        _ => ()
      }
    }
  }
}

///|
/// Present a frame if something changed since the last poll.
fn desktop_present_if_dirty(ctx : DesktopCtx) -> Unit {
  if ctx.done.val || ctx.host.state() != @native.Running {
    ctx.dirty.val = false
    return
  }
  if ctx.dirty.val {
    // B: resize 风暴节流 — 拖动中最多 ~12fps 重建，静默 100ms 后补一帧
    if ctx.resize_pending.val && @mooncoder.js_now_ms() - ctx.last_resize_ms.val < 100.0 {
      ignore(ctx.host.wake())
      return
    }
    ctx.resize_pending.val = false
    match ctx.host.window_metrics(ctx.window) {
      Ok((w, h, s)) => {
        if w > 0.0 && h > 0.0 {
          ctx.state.val = { ..ctx.state.val, width: w, height: h, scale: s }
          desktop_clamp_scroll(ctx)
          desktop_present(ctx)
        }
        // P1: keep the IME composition/candidate window glued to the input
        // caret (fires on focus / input change / resize — every presented
        // frame). imm32 FFI 是确定性方案；set_text_composition_caret 保留兜底。
        if ctx.state.val.input_focused {
          let ir = ctx.layout.val.input_rect
          let ilines = desktop_split_lines(ctx.state.val.input)
          // 光标位于文本行区（按钮行之下）最后一行行尾，与绘制位置一致
          let last_line = ilines[ilines.length() - 1]
          let cx = ir.left() + 12.0 + desktop_text_width(last_line, FONT_SIZE)
          let cy_phys = ir.top() + 36.0 + (ilines.length() - 1).to_double() * LINE_HEIGHT
          match @primitives.Rect::new(cx, cy_phys + 2.0, 2.0, LINE_HEIGHT) {
            Ok(caret) => ignore(ctx.host.set_text_composition_caret(ctx.window, caret))
            Err(_) => ()
          }
          let hwnd = g_desktop_hwnd.val
          if hwnd != 0L {
            // IMM 需要物理像素客户区坐标
            let px = (cx * ctx.state.val.scale).to_int()
            let py = ((cy_phys + 18.0) * ctx.state.val.scale).to_int()
            let rc = desktop_ime_set_caret(hwnd, px, py)
            if !ctx.ime_logged.val {
              ctx.ime_logged.val = true
              @mooncoder.log_append("ime_set_caret 首次返回 \{rc}（1=成功, hwnd=\{hwnd}, pt=\{px},\{py}）")
            }
          }
        }
      }
      Err(_) => ctx.done.val = true
    }
    ctx.dirty.val = false
  }
}

///|
impl @external_loop_integration.ExternalEventLoop for GpuiLoop with fn poll(
  self,
  timeout?,
) {
  // Apply the window/taskbar icon as soon as the hwnd exists (retry each
  // poll until FindWindowW succeeds; usually the first frame).
  if !self.ctx.icon_done.val {
    self.ctx.icon_done.val = desktop_apply_icon()
  }
  // busy timer: refresh once per elapsed second so "思考中 · Ns" ticks live
  if self.ctx.state.val.busy {
    let secs = ((@mooncoder.js_now_ms() - self.ctx.state.val.busy_started) / 1000.0).to_int()
    if secs != self.ctx.last_timer_sec.val {
      self.ctx.last_timer_sec.val = secs
      self.ctx.dirty.val = true
    }
  } else {
    self.ctx.last_timer_sec.val = -1
  }
  // Drive the gpui message pump; wake messages posted by the async runtime
  // (Host::wake → PostThreadMessageW) interrupt this wait immediately.
  // Wake messages interrupt this wait immediately, so a 16ms tick is enough
  // for smooth streaming while avoiding a busy 8ms poll loop.
  // 输入光标闪烁：每 500ms 翻转相位并置 dirty（聚焦且非 busy 时才重绘）
  let phase = ((@mooncoder.js_now_ms() / 500.0) % 2.0).to_int()
  if phase != self.ctx.blink_phase.val {
    self.ctx.blink_phase.val = phase
    if self.ctx.state.val.input_focused && !self.ctx.state.val.busy {
      self.ctx.dirty.val = true
    }
  }
  let default_timeout = 16
  self.ctx.poll_count.val = self.ctx.poll_count.val + 1
  let pc = self.ctx.poll_count.val
  if pc <= 10 || pc % 100 == 0 {
    @mooncoder.log_append("poll #\{pc}")
  }
  match self.ctx.host.dispatch(timeout.unwrap_or(default_timeout)) {
    Err(e) => {
      @mooncoder.log_append("dispatch err #\{pc}: \{e.operation()} \{e.code().label()}")
      self.ctx.done.val = true
    }
    Ok(events) => {
      if pc <= 10 || events.length() > 0 {
        let kinds = StringBuilder()
        for ev in events {
          let k = ev.kind()
          let desc = match k {
            @platform.Created => "Created"
            @platform.Resized(..) => "Resized"
            @platform.Moved(..) => "Moved"
            @platform.ScaleChanged => "ScaleChanged"
            @platform.FocusChanged(_) => "Focus"
            @platform.VisibilityChanged(_) => "Visibility"
            @platform.Input(_) => "Input"
            @platform.Composition(_) => "Composition"
            @platform.CloseRequested => "CloseReq"
            @platform.Destroyed => "Destroyed"
            @platform.FrameCompleted => "FrameCompleted"
            @platform.Wake => "Wake"
            @platform.ExitRequested => "ExitReq"
          }
          kinds.write_string(desc + " ")
        }
        @mooncoder.log_append("dispatch #\{pc} events=\{events.length()}: \{kinds}")
      }
      desktop_handle_events(self.ctx, events)
    }
  }
  desktop_present_if_dirty(self.ctx)
}

///|
impl @external_loop_integration.ExternalEventLoop for GpuiLoop with fn get_wakeup_callback_for_foreign_thread(
  self,
) {
  // Called from the async runtime's dedicated waiting thread.
  // Host::wake is thread-safe (SRWLock-protected PostThreadMessageW).
  // The closure must be capture-free, hence the global.
  () => {
    match g_wake_host.val {
      Some(host) => ignore(host.wake())
      None => ()
    }
  }
}

///|
impl @external_loop_integration.ExternalEventLoop for GpuiLoop with fn terminate(
  self,
) {
  ignore(self.ctx.host.request_exit())
  self.ctx.done.val = true
}

///|
async fn main {
  @mooncoder.log_append("=== main 开始 ===")
  let host = desktop_required(@native.Host::start())
  @mooncoder.log_append("host started")
  let window = desktop_required(host.create_window(1180, 780, "mooncoder desktop"))
  let (width, height, scale) = desktop_required(host.window_metrics(window))
  @mooncoder.log_append("window created \{width}x\{height} scale=\{scale}")
  let exe_dir = desktop_exe_dir()
  let prefs = desktop_load_ui(exe_dir)
  let key = if prefs.api_key != "" {
    Some(prefs.api_key)
  } else {
    @mooncoder.resolve_api_key()
  }
  let fallback_key = match key {
    Some(k) => k
    None => ""
  }
  let notice = if fallback_key != "" || prefs.api_key != "" {
    ""
  } else {
    "未检测到 API key（ZAI_CODING_CN_API_KEY 等），可用 /key <key> 设置"
  }
  let theme = desktop_theme_by_name(prefs.theme)
  let (sessions, active_session) = desktop_load_sessions()
  let cwd_env = @mooncoder.js_env_get("CD")
  let ctx = DesktopCtx::{
    host,
    window,
    state: Ref(
      AppState::{
        msgs: sessions[active_session].msgs,
        sessions,
        active_session,
        input: "",
        busy: false,
        busy_started: 0.0,
        notice,
        width,
        height,
        scale,
        scroll: 0,
        theme,
        input_focused: true,
        sidebar_query: "",
        sidebar_search_focus: false,
      },
    ),
    dirty: Ref(true),
    done: Ref(false),
    ui: Ref(prefs),
    fallback_key,
    exe_dir,
    icon_done: Ref(false),
    layout: Ref(desktop_default_layout()),
    hover: Ref(false),
    hover_pos: Ref((@primitives.Point::new(0.0, 0.0).unwrap(), false)),
    dropdown_open: Ref(false),
    scroll_drag: Ref(None),
    wrap_cache: Ref(Map::new()),
    cursor_kind: Ref(-1),
    sidebar_open: Ref(true),
    workspace_open: Ref(false),
    workspace_files: Ref([]),
    workspace_path: Ref(if cwd_env == "" { "." } else { cwd_env }),
    workspace_dirs: Ref([]),
    panel_open: Ref(0),
    settings_open: Ref(false),
    settings: Ref(desktop_settings_draft(prefs)),
    help_open: Ref(false),
    last_timer_sec: Ref(-1),
    last_wake_ms: Ref(0.0),
    poll_count: Ref(0),
    pending_confirm: Ref(None),
    session_allow: Ref(Map::new()),
    exit_confirm_open: Ref(false),
    resize_pending: Ref(false),
    last_resize_ms: Ref(0.0),
    err_dumped: Ref(false),
    ime_logged: Ref(false),
    blink_phase: Ref(-1),
    tg: None,
  }
  // 恢复持久化的工作目录（影响 run_command / list_dir 的 cwd）
  if prefs.workdir != "" && @mooncoder.js_path_exists(prefs.workdir) {
    @mooncoder.set_tool_cwd(prefs.workdir)
    ctx.workspace_path.val = prefs.workdir
  }
  // Register the external event loop before any real async work starts,
  // as required by moonbitlang/core/async.
  let loop_impl = GpuiLoop::{ ctx }
  g_wake_host.val = Some(host)
  @async.set_external_event_loop(loop_impl)
  desktop_present(ctx)
  // Keeper task: run until the window is closed; agent tasks are spawned
  // into this group from the Enter key handler and stream on the main thread.
  @async.with_task_group(tg => {
    ctx.tg = Some(tg)
    while !ctx.done.val && host.state() != @native.Stopped {
      @async.sleep(16)
    }
  })
  let state_desc = match host.state() {
    @native.Running => "Running"
    @native.Quiescing => "Quiescing"
    _ => "Stopped"
  }
  @mooncoder.log_append("keeper 退出, host.state=\{state_desc} done=\{ctx.done.val}")
  ignore(host.destroy_window(window))
  ignore(host.stop())
  @mooncoder.log_append("=== main 结束 ===")
}
