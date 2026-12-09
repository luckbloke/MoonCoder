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
/// 是否为盘符根目录（"D:"、"D:\"、"D:/"）。
/// 在这种目录启动时列目录会显示整盘根部的系统文件，作为工作区没有意义，
/// 因此调用方会回落到 exe 所在目录。
fn desktop_is_drive_root(path : String) -> Bool {
  let s = path.trim().to_owned()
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
  selection : @primitives.Color // 输入框选区高亮（VSCode 风格：深色 #264F78 / 浅色 #B3D4FC 系）
}

///|
fn desktop_c(r : Int, g : Int, b : Int) -> @primitives.Color {
  @primitives.Color::rgba(r, g, b, 255).unwrap()
}

///|
fn desktop_themes() -> Array[Theme] {
  [
    Theme::{
      // 参考 DeepSeek Harness：浅色、白侧栏、低对比边框 + 蓝色强调。
      name: "default",
      bg: desktop_c(247, 248, 250),
      fg: desktop_c(31, 35, 41),
      dim: desktop_c(128, 136, 148),
      user: desktop_c(37, 99, 235),
      ai: desktop_c(22, 163, 74),
      sys: desktop_c(180, 83, 9),
      input_box: desktop_c(255, 255, 255),
      header: desktop_c(31, 35, 41),
      border: desktop_c(229, 231, 235),
      msg_user_bg: desktop_c(238, 241, 246),
      msg_ai_bg: desktop_c(255, 255, 255),
      accent: desktop_c(77, 107, 254),
      danger: desktop_c(220, 38, 38),
      panel: desktop_c(255, 255, 255),
      selection: desktop_c(191, 219, 254),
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
      selection: desktop_c(38, 79, 120),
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
      selection: desktop_c(38, 79, 120),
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
      selection: desktop_c(179, 212, 252),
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
      selection: desktop_c(46, 89, 132),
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
      selection: desktop_c(38, 79, 120),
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
      selection: desktop_c(60, 80, 120),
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
  multi_agent : Bool // 多 Agent 协同（规划→执行→验证→审查）
  auto_verify : Bool // 协同流程中自动运行项目构建/测试
  plugin_disabled : Array[String] // 用户禁用的插件名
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
  field : Int // -1 none / 0 base_url / 1 api_key / 2 new model / 3 workdir / 10..13 编辑表单
  field_caret : Int // 当前设置字段光标
  field_anchor : Int // 当前设置字段选择锚点
  list_scroll : Int
  notice : String
  section : Int // 0 通用 / 1 模型 / 2 权限
  workdir : String
  dangerous : Array[String]
  edit_idx : Int // -1 无 / >=0 正在编辑的模型条目下标
  form_new : Bool // true = 添加提供商表单，false = 编辑
  edit_provider : String
  edit_name : String
  edit_model : String
  edit_base : String
  edit_key : String
  multi_agent : Bool
  auto_verify : Bool
  plugin_disabled : Array[String]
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
    field_caret: 0,
    field_anchor: 0,
    list_scroll: 0,
    notice: "",
    section: 0,
    workdir: prefs.workdir,
    dangerous: desktop_clone_models(prefs.dangerous),
    edit_idx: -1,
    form_new: false,
    edit_provider: "",
    edit_name: "",
    edit_model: "",
    edit_base: "",
    edit_key: "",
    multi_agent: prefs.multi_agent,
    auto_verify: prefs.auto_verify,
    plugin_disabled: desktop_clone_models(prefs.plugin_disabled),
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
/// UI 配置读取路径：exe 旁优先，兼容旧版 dist 固定路径。
fn desktop_ui_config_path(exe_dir : String) -> String {
  let beside_exe = exe_dir + "\\mooncoder-ui.json"
  if @mooncoder.js_path_exists(beside_exe) {
    beside_exe
  } else {
    "D:\\mooncoder\\dist\\mooncoder-ui.json"
  }
}

///|
/// UI 配置写入路径：始终写 exe 旁（中文目录同样可写；首次运行即迁移到本目录）。
fn desktop_ui_config_write_path(exe_dir : String) -> String {
  exe_dir + "\\mooncoder-ui.json"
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
    multi_agent: false,
    auto_verify: true,
    plugin_disabled: [],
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
      // 多 Agent 协同 / 自动验证
      match map.get("collaboration") {
        Some(@json.Object(cm)) => {
          match cm.get("multi_agent") {
            Some(@json.True) => prefs = { ..prefs, multi_agent: true }
            Some(@json.False) => prefs = { ..prefs, multi_agent: false }
            _ => ()
          }
          match cm.get("auto_verify") {
            Some(@json.True) => prefs = { ..prefs, auto_verify: true }
            Some(@json.False) => prefs = { ..prefs, auto_verify: false }
            _ => ()
          }
        }
        _ => ()
      }
      // 插件启用覆盖（用户禁用名单）
      match map.get("plugins") {
        Some(@json.Object(pm)) =>
          match pm.get("disabled") {
            Some(@json.Array(items)) => {
              let arr : Array[String] = []
              for it in items {
                match it {
                  @json.String(s) if s != "" => arr.push(s)
                  _ => ()
                }
              }
              prefs = { ..prefs, plugin_disabled: arr }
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
  sb.write_string(",\"collaboration\":{\"multi_agent\":")
  sb.write_string(if prefs.multi_agent { "true" } else { "false" })
  sb.write_string(",\"auto_verify\":")
  sb.write_string(if prefs.auto_verify { "true" } else { "false" })
  sb.write_string("}")
  sb.write_string(",\"plugins\":{\"disabled\":[")
  for i, d in prefs.plugin_disabled {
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
  id : Int // 会话唯一标识（防御纵深：流式任务绑定发起时的会话 id）
  mut generating : Bool // 每会话独立生成状态（替代全局 busy）
  mut stop_requested : Bool // ⏹ 停止标志（流式循环检查点安全退出）
  parent : Int // 0 = 根会话；否则为父会话 id（多智能体子会话）
  agent_name : String // 子智能体名称（空 = 普通会话 / 主会话）
  mut summary : String // 早期消息压缩摘要（不丢关键信息）
  mut compressed_upto : Int // 已折叠进摘要的消息条数（前缀长度）
  created : Double // 创建时间（ms，用于侧栏“刚刚 / N 分钟前”）
  mut workdir : String // 该会话绑定的工作区（工作区跟随会话；空 = 继承全局）
}

///|
/// 全局会话 id 计数器（加载时取已有最大值继续递增）。
let g_session_id_next : Ref[Int] = Ref(1)

///|
/// 新建会话（自动分配 id / 创建时间）。
fn desktop_session_new(title : String, parent : Int, agent_name : String, workdir : String) -> Session {
  let s = Session::{
    title,
    msgs: [],
    id: g_session_id_next.val,
    generating: false,
    stop_requested: false,
    parent,
    agent_name,
    summary: "",
    compressed_upto: 0,
    created: @mooncoder.js_now_ms(),
    workdir,
  }
  g_session_id_next.val += 1
  s
}

///|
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
  let content = @mooncoder.js_read_file(g_sessions_path.val)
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
                  // 会话 id：持久化以保证父子会话关系在重启后仍然有效。
                  let mut sid = g_session_id_next.val
                  match sm.get("id") {
                    Some(@json.Number(n)) => sid = n.to_int()
                    _ => ()
                  }
                  if sid >= g_session_id_next.val {
                    g_session_id_next.val = sid + 1
                  }
                  let mut parent = 0
                  match sm.get("parent") {
                    Some(@json.Number(n)) => parent = n.to_int()
                    _ => ()
                  }
                  let mut agent_name = ""
                  match sm.get("agent") {
                    Some(@json.String(s)) => agent_name = s
                    _ => ()
                  }
                  let mut summary = ""
                  match sm.get("summary") {
                    Some(@json.String(s)) => summary = s
                    _ => ()
                  }
                  let mut compressed_upto = 0
                  match sm.get("compressed_upto") {
                    Some(@json.Number(n)) => compressed_upto = n.to_int()
                    _ => ()
                  }
                  let mut created = 0.0
                  match sm.get("created") {
                    Some(@json.Number(n)) => created = n
                    _ => ()
                  }
                  let mut workdir = ""
                  match sm.get("workdir") {
                    Some(@json.String(s)) => workdir = s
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
                            let mut agent = ""
                            match mm.get("agent") {
                              Some(@json.String(s)) => agent = s
                              _ => ()
                            }
                            if agent != "" {
                              msgs.push(desktop_agent_msg(agent, text))
                            } else {
                              msgs.push(desktop_msg(role, text))
                            }
                          }
                          _ => ()
                        }
                      }
                    _ => ()
                  }
                  sessions.push(Session::{
                    title,
                    msgs,
                    id: sid,
                    generating: false,
                    stop_requested: false,
                    parent,
                    agent_name,
                    summary,
                    compressed_upto,
                    created,
                    workdir,
                  })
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
    sessions.push(desktop_session_new("新会话", 0, "", ""))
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
    sb.write_string(",\"id\":")
    sb.write_string(s.id.to_string())
    if s.parent != 0 {
      sb.write_string(",\"parent\":")
      sb.write_string(s.parent.to_string())
    }
    if s.agent_name != "" {
      sb.write_string(",\"agent\":")
      sb.write_string(@mooncoder.json_escape(s.agent_name))
    }
    if s.summary != "" {
      sb.write_string(",\"summary\":")
      sb.write_string(@mooncoder.json_escape(s.summary))
      sb.write_string(",\"compressed_upto\":")
      sb.write_string(s.compressed_upto.to_string())
    }
    if s.created > 0.0 {
      sb.write_string(",\"created\":")
      sb.write_string(s.created.to_int().to_string())
    }
    if s.workdir != "" {
      sb.write_string(",\"workdir\":")
      sb.write_string(@mooncoder.json_escape(s.workdir))
    }
    sb.write_string(",\"msgs\":[")
    for j, m in s.msgs {
      if j > 0 {
        sb.write_string(",")
      }
      sb.write_string("{\"role\":")
      sb.write_string(@mooncoder.json_escape(m.role))
      sb.write_string(",\"text\":")
      sb.write_string(@mooncoder.json_escape(m.text))
      if m.agent != "" {
        sb.write_string(",\"agent\":")
        sb.write_string(@mooncoder.json_escape(m.agent))
      }
      sb.write_string("}")
    }
    sb.write_string("]}")
  }
  sb.write_string("]}")
  // H3: 原子写（tmp + MoveFileExW），写中途崩溃不再损坏 sessions.json
  @mooncoder.js_write_file_atomic(g_sessions_write_path.val, sb.to_string())
}

///|
/// ---- App state ----

///|
/// 指定下标的会话是否正在生成（每会话独立生成状态）。
fn desktop_session_generating(st : AppState, idx : Int) -> Bool {
  idx >= 0 && idx < st.sessions.length() && st.sessions[idx].generating
}

///|
/// 当前激活会话是否正在生成（驱动 send 按钮 / busy / 状态栏）。
fn desktop_active_generating(st : AppState) -> Bool {
  desktop_session_generating(st, st.active_session)
}

///|
/// 是否有任意会话正在生成（状态栏后台提示用）。
fn desktop_any_generating(st : AppState) -> Int {
  // 返回第一个生成中会话的下标；无则 -1
  for i, s in st.sessions {
    if s.generating {
      return i
    }
  }
  -1
}

///|
struct ChatMsg {
  role : String // "user" | "ai" | "sys"
  mut text : String
  mut reasoning : String // streaming 思考链（GLM reasoning_content）
  mut show_reasoning : Bool
  tool_log : Array[String] // 工具调用折叠区条目
  mut show_tools : Bool
  agent : String // 多 Agent 协同时的子 Agent 名称（空 = 普通消息）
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
  { role, text, reasoning: "", show_reasoning: false, tool_log: [], show_tools: true, agent: "" }
}

///|
/// Message authored by one sub-agent of the collaboration pipeline. The agent
/// label is rendered above the bubble so each sub-agent transcript can be read
/// separately (planner / executor / verifier / fixer / reviewer).
fn desktop_agent_msg(agent : String, text : String) -> ChatMsg {
  { role: "ai", text, reasoning: "", show_reasoning: false, tool_log: [], show_tools: true, agent }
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
/// 截取文本前 n 个字符（超出加省略号），用于摘要。
fn desktop_clip_chars(s : String, n : Int) -> String {
  if desktop_char_count(s) <= n {
    s
  } else {
    @mooncoder.js_substr(s, 0, n) + "…"
  }
}

///|
/// 侧栏相对时间（刚刚 / N 分钟前 / N 小时前 / N 天前）。
fn desktop_relative_time(ms : Double) -> String {
  if ms <= 0.0 {
    return ""
  }
  let d = @mooncoder.js_now_ms() - ms
  if d < 60000.0 {
    "刚刚"
  } else if d < 3600000.0 {
    "\{(d / 60000.0).to_int()} 分钟前"
  } else if d < 86400000.0 {
    "\{(d / 3600000.0).to_int()} 小时前"
  } else {
    "\{(d / 86400000.0).to_int()} 天前"
  }
}

///|
/// 会话总字符数（用于判断是否需要压缩）。
fn desktop_session_chars(msgs : Array[ChatMsg]) -> Int {
  let mut n = 0
  for m in msgs {
    n += desktop_char_count(m.text) + desktop_char_count(m.reasoning)
  }
  n
}

///|
/// 生成“早期消息摘要”：确定性抽取，不依赖网络，保留用户意图、助手结论与
/// 各子智能体的关键输出。已有摘要会作为“更早”段落继续保留。
fn desktop_build_session_summary(s : Session, upto : Int) -> String {
  let sb = StringBuilder()
  if s.summary != "" {
    sb.write_string(s.summary)
    sb.write_string("\n")
  }
  let mut i = s.compressed_upto
  while i < upto && i < s.msgs.length() {
    let m = s.msgs[i]
    let body = m.text.trim().to_owned()
    if body != "" && m.role != "sys" {
      if m.agent != "" {
        sb.write_string("· ")
        sb.write_string(desktop_clip_chars(m.agent, 20))
        sb.write_string(": ")
      } else if m.role == "user" {
        sb.write_string("· 用户: ")
      } else {
        sb.write_string("· 助手: ")
      }
      sb.write_string(desktop_clip_chars(body.replace(old="\n", new=" "), 180))
      sb.write_string("\n")
    }
    i += 1
  }
  let text = sb.to_string().trim().to_owned()
  // 摘要本身也要封顶，避免无限增长；保留最近（更有用）的部分。
  let cap = 4000
  if desktop_char_count(text) > cap {
    @mooncoder.js_substr(text, desktop_char_count(text) - cap, cap)
  } else {
    text
  }
}

///|
/// 会话过大时自动压缩：把较早消息折叠成摘要，最近 8 条保留原文。
/// 原始消息仍完整保留在会话记录里（转录区可查看），只是不再全部发给模型。
fn desktop_maybe_compress(ctx : DesktopCtx, session_id : Int) -> Unit {
  let total = {
    let mut t = 0
    for s in ctx.state.val.sessions {
      if s.id == session_id {
        t = desktop_session_chars(s.msgs) + desktop_char_count(s.summary)
      }
    }
    t
  }
  if total <= 16000 {
    return
  }
  for s in ctx.state.val.sessions {
    if s.id == session_id {
      let keep = 8
      let upto = s.msgs.length() - keep
      if upto > s.compressed_upto {
        let summary = desktop_build_session_summary(s, upto)
        if summary != "" {
          s.summary = summary
          s.compressed_upto = upto
          @mooncoder.log_append(
            "会话压缩: sid=\{s.id} 折叠前 \{upto} 条，摘要 \{desktop_char_count(summary)} 字，总字符 \{total}",
          )
        }
      }
    }
  }
}

///|
/// 统计某主会话下的子智能体会话数量。
fn desktop_child_count(st : AppState, parent_id : Int) -> Int {
  let mut n = 0
  for s in st.sessions {
    if s.parent == parent_id {
      n += 1
    }
  }
  n
}

///|
/// 递归收集某会话的所有后代（按数组顺序），depth 从 1 开始。
fn desktop_collect_children(
  sessions : Array[Session],
  pid : Int,
  depth : Int,
  out : Array[(Int, Int)],
) -> Unit {
  for i, s in sessions {
    if s.parent == pid {
      out.push((i, depth))
      desktop_collect_children(sessions, s.id, depth + 1, out)
    }
  }
}

///|
/// 按 id 查找会话下标（找不到返回 -1）。
fn desktop_session_index(st : AppState, id : Int) -> Int {
  let mut idx = -1
  for i, s in st.sessions {
    if s.id == id {
      idx = i
    }
  }
  idx
}

///|
/// 会话的有效工作区：会话自带且仍然存在则用它；否则继承当前全局工作区。
fn desktop_effective_session_workdir(ctx : DesktopCtx, idx : Int) -> String {
  let st = ctx.state.val
  if idx >= 0 && idx < st.sessions.length() {
    let wd = st.sessions[idx].workdir
    if wd != "" && !desktop_is_drive_root(wd) && @mooncoder.js_is_dir(wd) {
      return wd
    }
  }
  ctx.workspace_path.val
}

///|
/// 应用某会话绑定的工作区（切换会话 / 启动恢复 / 新会话）。工作区跟随会话：
/// 每个会话记住自己的工作目录，切回时恢复工具 cwd、插件扫描基准与工作区面板。
fn desktop_apply_session_workdir(ctx : DesktopCtx, idx : Int) -> Unit {
  let st = ctx.state.val
  if idx < 0 || idx >= st.sessions.length() {
    return
  }
  let wd = desktop_effective_session_workdir(ctx, idx)
  if wd == "" || wd == "." || desktop_is_drive_root(wd) {
    return
  }
  // 记录到会话（迁移旧数据：无 workdir 的会话继承当前工作区）。
  st.sessions[idx].workdir = wd
  if wd == ctx.workspace_path.val {
    return
  }
  ctx.workspace_path.val = wd
  ctx.ui.val = { ..ctx.ui.val, workdir: wd }
  desktop_save_ui(ctx.exe_dir, ctx.ui.val)
  @mooncoder.set_tool_cwd(wd)
  desktop_reload_plugins(ctx)
  desktop_refresh_workspace(ctx)
  desktop_refresh_ws_dirs(ctx)
}

///|
/// 找到或创建某主会话下的子智能体会话（同一 agent 复用同一会话）。
/// 返回子会话 id。调用方随后可继续向该子会话追加消息。
fn desktop_ensure_child_session(ctx : DesktopCtx, parent_id : Int, label : String) -> Int {
  let st = ctx.state.val
  let mut base_wd = ctx.workspace_path.val
  for s in st.sessions {
    if s.parent == parent_id && s.agent_name == label {
      return s.id
    }
    if s.id == parent_id && s.workdir != "" {
      base_wd = s.workdir
    }
  }
  let child = desktop_session_new(label, parent_id, label, base_wd)
  st.sessions.push(child)
  @mooncoder.log_append("创建子智能体会话: \{label} (parent=\{parent_id}, id=\{child.id})")
  child.id
}

///|
/// 把会话转换为请求历史（多轮上下文）。
/// - 若会话已压缩：摘要作为最早的一条 assistant 上下文保留；
/// - 之后只带最近的消息（默认 20 条 / 10000 字），单条超长截断。
fn desktop_history_msgs(s : Session) -> Array[@mooncoder.Msg] {
  let entries : Array[(String, String)] = []
  for i, m in s.msgs {
    if i < s.compressed_upto {
      continue
    }
    entries.push((m.role, m.text))
  }
  let recent = @mooncoder.build_history_msgs(entries, max_chars=10000)
  let out : Array[@mooncoder.Msg] = []
  if s.summary != "" {
    out.push(@mooncoder.Msg::Assistant("【较早会话摘要】\n" + s.summary))
  }
  for m in recent {
    out.push(m)
  }
  out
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
  input_caret : Int // 输入框光标（UTF-16 code unit）
  input_anchor : Int // 输入框选择锚点
  sel_msg_a : Int // 消息选择锚点（-1 = 无选择）
  sel_off_a : Int
  sel_msg_b : Int // 消息选择焦点
  sel_off_b : Int
  sidebar_query : String // 侧栏会话搜索
  sidebar_search_focus : Bool
  attachments : Array[String] // 附件路径列表（不读内容，发送时按类型处理）
  input_view_row : Int // 输入框可视窗口首行（容器封顶 6 行后跟随光标/滚轮）
  input_view_manual : Bool // 用户手动滚动过输入视口（暂停自动跟随）
  input_manual_caret : Int // 手动滚动时的光标位置（光标变化才恢复自动跟随）
}

///|
/// Hit-testable regions + scrollbar geometry produced by the last scene build.
struct UiLayout {
  input_rect : @primitives.Rect
  input_track_rect : @primitives.Rect // 输入框滚动条轨道
  input_thumb_rect : @primitives.Rect // 输入框滚动条 thumb
  input_line_rects : Array[(Int, @primitives.Rect)] // 每行文本命中区（起始偏移, rect）
  msg_line_rects : Array[(Int, Int, Int, @primitives.Rect)] // 消息内容行（msg, start, end, rect）
  send_rect : @primitives.Rect
  msgs_rect : @primitives.Rect
  track_rect : @primitives.Rect
  thumb_rect : @primitives.Rect
  scrollable : Int // total_lines - visible_lines
  dropdown_items : Array[(Int, @primitives.Rect)]
  panel_rect : @primitives.Rect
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
  sidebar_menu_rects : Array[(Int, @primitives.Rect)] // 侧栏菜单（0 插件 / 1 自动化任务 / 2 更多）
  workspace_refresh_rect : @primitives.Rect // 工作区刷新按钮
  workspace_pick_rect : @primitives.Rect // 工作区：选择目录按钮
  workspace_file_rects : Array[(String, @primitives.Rect)] // 工作区文件点击插入路径
  model_manage_rect : @primitives.Rect // 模型下拉里的“管理模型…”
  settings_panel_rect : @primitives.Rect
  settings_nav_rects : Array[(Int, @primitives.Rect)] // 分区导航
  settings_card_edit_rects : Array[(Int, @primitives.Rect)] // 模型卡片「编辑」
  settings_toggle_rects : Array[(String, @primitives.Rect)] // 权限开关
  settings_plugin_toggle_rects : Array[(Int, @primitives.Rect)] // 插件启用开关
  settings_plugin_reload_rect : @primitives.Rect // 插件：重新扫描
  settings_plugin_open_rect : @primitives.Rect // 插件：打开插件目录
  settings_plugin_sample_rect : @primitives.Rect // 插件：创建示例插件
  settings_mode_toggle_rects : Array[(String, @primitives.Rect)] // 协作模式开关
  settings_openfile_rect : @primitives.Rect // 打开配置文件
  settings_edit_save_rect : @primitives.Rect // 编辑表单保存
  settings_edit_cancel_rect : @primitives.Rect // 编辑表单取消
  att_remove_rects : Array[(Int, @primitives.Rect)] // 附件 chip ✕ 移除命中区
  delgen_stop_rect : @primitives.Rect // 删除生成中会话确认：停止并删除
  delgen_cancel_rect : @primitives.Rect // 删除生成中会话确认：取消
  settings_preset_rects : Array[(Int, @primitives.Rect)] // 添加表单的提供商预设
  settings_list_rect : @primitives.Rect // 模型卡片列表区域（滚轮）
  settings_close_rect : @primitives.Rect
  settings_field_rects : Array[(Int, @primitives.Rect)] // 0 端点 / 1 key / 2 新模型
  settings_theme_rects : Array[(Int, @primitives.Rect)]
  settings_model_rects : Array[(Int, @primitives.Rect)]
  settings_model_del_rects : Array[(Int, @primitives.Rect)]
  settings_add_rect : @primitives.Rect
  settings_save_rect : @primitives.Rect
  settings_cancel_rect : @primitives.Rect
  tasks_panel_rect : @primitives.Rect // 自动化任务弹窗面板
  tasks_panel_close_rect : @primitives.Rect // 弹窗右上角 ✕
  tasks_close_rect : @primitives.Rect // （保留兼容）
  tasks_tab_rects : Array[(Int, @primitives.Rect)] // 状态页签
  tasks_search_rect : @primitives.Rect // 任务搜索框
  tasks_new_rect : @primitives.Rect // 顶部「＋ 新建」
  tasks_empty_new_rect : @primitives.Rect // 空状态「新建自动化任务」
  tasks_item_rects : Array[(Int, @primitives.Rect)] // 任务卡片（可见下标 → rect）
  tasks_del_rects : Array[(Int, @primitives.Rect)] // 任务 ✕ 删除
  tasks_toggle_rects : Array[(Int, @primitives.Rect)] // 暂停/开启
  tasks_cancel_rect : @primitives.Rect // 放弃
  tasks_create_rect : @primitives.Rect // 创建
  tasks_field_rects : Array[(Int, @primitives.Rect)] // 0 名称 / 1 内容 / 2 日期 / 3 时间
  tasks_loc_rect : @primitives.Rect // 执行位置
  tasks_ws_rect : @primitives.Rect // 关联工作区
  tasks_repeat_rect : @primitives.Rect // 重复
  tasks_tz_rect : @primitives.Rect // 时区行
  tasks_dd_rect : @primitives.Rect // 任务下拉面板
  tasks_dd_item_rects : Array[(Int, @primitives.Rect)] // 任务下拉选项
  tasks_date_rect : @primitives.Rect // 日期行
  tasks_time_rect : @primitives.Rect // 时间行
  tasks_list_rect : @primitives.Rect // 任务列表滚轮区
}

///|
fn desktop_default_layout() -> UiLayout {
  UiLayout::{
    input_rect: @primitives.Rect::new(0.0, 0.0, 1.0, 1.0).unwrap(),
    input_track_rect: @primitives.Rect::new(0.0, 0.0, 1.0, 1.0).unwrap(),
    input_thumb_rect: @primitives.Rect::new(0.0, 0.0, 1.0, 1.0).unwrap(),
    input_line_rects: [],
    msg_line_rects: [],
    send_rect: @primitives.Rect::new(0.0, 0.0, 1.0, 1.0).unwrap(),
    msgs_rect: @primitives.Rect::new(0.0, 0.0, 1.0, 1.0).unwrap(),
    track_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    thumb_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    scrollable: 0,
    dropdown_items: [],
    panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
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
    sidebar_menu_rects: [],
    workspace_refresh_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    workspace_pick_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    workspace_file_rects: [],
    model_manage_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
settings_nav_rects: [],
    settings_card_edit_rects: [],
    settings_toggle_rects: [],
    settings_plugin_toggle_rects: [],
    settings_plugin_reload_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_plugin_open_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_plugin_sample_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_mode_toggle_rects: [],
    settings_openfile_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_edit_save_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_edit_cancel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    att_remove_rects: [],
    delgen_stop_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    delgen_cancel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_preset_rects: [],
    settings_list_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_close_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_field_rects: [],
    settings_theme_rects: [],
    settings_model_rects: [],
    settings_model_del_rects: [],
    settings_add_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_save_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_cancel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_panel_close_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_close_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_tab_rects: [],
    tasks_search_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_new_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_empty_new_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_item_rects: [],
    tasks_del_rects: [],
    tasks_toggle_rects: [],
    tasks_cancel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_create_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_field_rects: [],
    tasks_loc_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_ws_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_repeat_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_tz_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_dd_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_dd_item_rects: [],
    tasks_date_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_time_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_list_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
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
  input_scroll_grab : Ref[Double?] // 输入框滚动条 thumb 拖拽（grab 时 thumb 内 y 偏移比例）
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
  plugins : Ref[Array[@plugin.Plugin]] // 已发现插件（工作目录 + exe 目录）
  plugin_notice : Ref[String] // 插件分区操作提示
  help_open : Ref[Bool] // 帮助模态弹窗
  tasks_open : Ref[Bool] // 自动化任务模态弹窗
  tasks : Ref[Array[AutomTask]] // 自动化任务列表（懒加载）
  tasks_loaded : Ref[Bool]
  tasks_draft : Ref[AutomDraft?] // 「手动创建」表单草稿（None = 未在创建）
  tasks_tab : Ref[Int] // 0 已开启 / 1 已暂停 / 2 已结束 / 3 全部
  tasks_query : Ref[String] // 任务搜索
  tasks_scroll : Ref[Int] // 任务列表滚动（跳过条目数）
  tasks_drag : Ref[Bool] // 任务字段拖选进行中
  tasks_notice : Ref[String] // 任务表单校验提示（创建/保存失败原因）
  tasks_dd : Ref[Int] // 任务表单下拉：-1 无 / 0 执行位置 / 1 工作区 / 2 重复 / 3 时区
  tasks_search_focus : Ref[Bool] // 任务搜索框聚焦
  tasks_last_check : Ref[Double] // 到期检查节流时间戳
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
  input_drag : Ref[Bool] // 输入框内拖动选择
  msg_drag : Ref[Bool] // 消息区拖动选择
  sidebar_scroll : Ref[Int] // 侧栏会话列表滚轮偏移（跳过的条目数）
  last_session_save : Ref[Double] // H3: 流式节流持久化时间戳
  settings_drag : Ref[Bool] // 设置字段拖选进行中
  delete_gen_pending : Ref[Int] // 删除生成中会话的确认对话框（会话下标）
  desktop_bg_hint_shown : Ref[Bool] // 「任务已转入后台」提示仅首次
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
///|
/// 会话持久化路径：main 里按 exe_dir 初始化（中文目录也能读写），
/// 兼容旧版 dist 固定路径（exe 旁不存在而 dist 存在时沿用 dist）。
let g_sessions_path : Ref[String] = Ref("D:\\mooncoder\\dist\\mooncoder-sessions.json")

///|
/// 会话写入路径：始终写 exe 旁（中文目录同样可写；读取兼容旧 dist 路径）。
let g_sessions_write_path : Ref[String] = Ref("D:\\mooncoder\\dist\\mooncoder-sessions.json")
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
/// UTF-16 code units occupied by one char (surrogate pair = 2).
fn desktop_char_units(ch : Char) -> Int {
  if ch.to_int() > 0xFFFF {
    2
  } else {
    1
  }
}

///|
/// Clamp a caret/offset index into `[0, text.length()]`.
fn desktop_clamp_index(text : String, idx : Int) -> Int {
  if idx < 0 {
    0
  } else if idx > text.length() {
    text.length()
  } else {
    idx
  }
}

///|
/// Replace `[start, end)` in `text` with `ins` (indices are code units).
fn desktop_splice_text(text : String, start : Int, end : Int, ins : String) -> String {
  let n = text.length()
  let a = desktop_clamp_index(text, start)
  let b = desktop_clamp_index(text, end)
  let lo = if a < b { a } else { b }
  let hi = if a < b { b } else { a }
  @mooncoder.js_substr(text, 0, lo) + ins + @mooncoder.js_substr(text, hi, n - hi)
}

///|
/// Width of the first `units` code units of `text` (same metric as desktop_text_width).
fn desktop_prefix_width(text : String, units : Int, size : Double) -> Double {
  let mut w = 0.0
  let mut i = 0
  for ch in text {
    if i >= units {
      break
    }
    let adv = if ch.to_int() >= 0x2000 { size } else { size * 0.55 }
    w = w + adv
    i = i + desktop_char_units(ch)
  }
  w
}

///|
/// Caret index (code units) nearest to `x` inside a single rendered line.
fn desktop_index_at_x(text : String, x : Double, size : Double) -> Int {
  let mut w = 0.0
  let mut i = 0
  for ch in text {
    let adv = if ch.to_int() >= 0x2000 { size } else { size * 0.55 }
    if x < w + adv * 0.5 {
      return i
    }
    w = w + adv
    i = i + desktop_char_units(ch)
  }
  i
}

///|
/// Measure a single-line text run with the same DirectWrite font/size the
/// renderer uses for scene text. Returns None when native layout is unavailable.
fn desktop_native_measure(
  text : String,
  size : Double,
) -> @text_layout.TextMeasurement? {
  match @text.TextDocument::new(text) {
    Ok(doc) =>
      match @wtext.measure(doc, "Segoe UI", size) {
        Ok(m) => Some(m)
        Err(_) => None
      }
    Err(_) => None
  }
}

///|
/// Caret x-offset (from the text origin) using real glyph advances, falling
/// back to the coarse estimate if DirectWrite cannot lay the run out.
fn desktop_measured_prefix_width(text : String, units : Int, size : Double) -> Double {
  let target = desktop_clamp_index(text, units)
  match desktop_native_measure(text, size) {
    Some(m) =>
      match m.caret_at(target) {
        Ok(c) => c.strong().left()
        Err(_) => {
          let mut best = 0.0
          let mut best_d = 1.0e9
          for c in m.carets() {
            let d = (c.utf16_offset() - target).to_double().abs()
            if d < best_d {
              best_d = d
              best = c.strong().left()
            }
          }
          best
        }
      }
    None => desktop_prefix_width(text, target, size)
  }
}

///|
/// Caret index nearest to `x` using real glyph geometry (settings fields).
fn desktop_measured_index_at_x(text : String, x : Double, size : Double) -> Int {
  match desktop_native_measure(text, size) {
    Some(m) => {
      let mut best = 0
      let mut best_d = 1.0e9
      for c in m.carets() {
        let d = (c.strong().left() - x).abs()
        if d < best_d {
          best_d = d
          best = c.utf16_offset()
        }
      }
      desktop_clamp_index(text, best)
    }
    None => desktop_index_at_x(text, x, size)
  }
}

///|
/// Measured prefix for short runs; falls back to the cheap estimate for very
/// large buffers so a whole-input selection cannot trigger thousands of layouts.
fn desktop_line_prefix_width(
  text : String,
  units : Int,
  size : Double,
  measured : Bool,
) -> Double {
  if measured {
    desktop_measured_prefix_width(text, units, size)
  } else {
    desktop_prefix_width(text, units, size)
  }
}

///|
/// Locate (line index, column) for a caret offset inside multiline text.
fn desktop_caret_loc(text : String, caret : Int) -> (Int, Int) {
  let lines = desktop_split_lines(text)
  let pos = desktop_clamp_index(text, caret)
  let mut start = 0
  for i, line in lines {
    let len = line.length()
    if pos <= start + len {
      return (i, pos - start)
    }
    start = start + len + 1
  }
  let last = lines.length() - 1
  (last, lines[last].length())
}

///|
/// Wrap like desktop_wrap but keep each line's `[start, end)` offset in the
/// original text so mouse selection can map back to the source string.
fn desktop_wrap_spans(text : String, max_units : Int) -> Array[(String, Int, Int)] {
  let lines : Array[(String, Int, Int)] = []
  let mut current = StringBuilder()
  let mut count = 0
  let mut start = 0
  let mut pos = 0
  for ch in text {
    let cu = desktop_char_units(ch)
    if ch == '\n' {
      lines.push((current.to_string(), start, pos))
      current = StringBuilder()
      count = 0
      pos = pos + cu
      start = pos
    } else if ch == '\r' || ch.to_int() == 0 {
      pos = pos + cu
    } else {
      current.write_char(ch)
      count = count + 1
      pos = pos + cu
      if count >= max_units {
        lines.push((current.to_string(), start, pos))
        current = StringBuilder()
        count = 0
        start = pos
      }
    }
  }
  lines.push((current.to_string(), start, pos))
  lines
}

///|
/// Sorted selection range of the main input box.
fn desktop_input_sel_range(state : AppState) -> (Int, Int) {
  let a = desktop_clamp_index(state.input, state.input_anchor)
  let b = desktop_clamp_index(state.input, state.input_caret)
  if a <= b {
    (a, b)
  } else {
    (b, a)
  }
}

///|
fn desktop_input_has_selection(state : AppState) -> Bool {
  let (a, b) = desktop_input_sel_range(state)
  a != b
}

///|
/// Replace the current input selection (or insert at the caret).
fn desktop_input_insert(ctx : DesktopCtx, text : String) -> Unit {
  let state = ctx.state.val
  let (a, b) = desktop_input_sel_range(state)
  let next = desktop_splice_text(state.input, a, b, text)
  let caret = a + text.length()
  ctx.state.val = { ..state, input: next, input_caret: caret, input_anchor: caret }
  ctx.dirty.val = true
}

///|
/// Delete the input selection, or one code unit before the caret.
fn desktop_input_backspace(ctx : DesktopCtx) -> Unit {
  let state = ctx.state.val
  let (a, b) = desktop_input_sel_range(state)
  if a != b {
    let next = desktop_splice_text(state.input, a, b, "")
    ctx.state.val = { ..state, input: next, input_caret: a, input_anchor: a }
  } else if a > 0 {
    let lo = a - 1
    let next = desktop_splice_text(state.input, lo, a, "")
    ctx.state.val = { ..state, input: next, input_caret: lo, input_anchor: lo }
  }
  ctx.dirty.val = true
}

///|
/// Delete the input selection, or one code unit after the caret.
fn desktop_input_delete(ctx : DesktopCtx) -> Unit {
  let state = ctx.state.val
  let (a, b) = desktop_input_sel_range(state)
  if a != b {
    let next = desktop_splice_text(state.input, a, b, "")
    ctx.state.val = { ..state, input: next, input_caret: a, input_anchor: a }
  } else if b < state.input.length() {
    let next = desktop_splice_text(state.input, b, b + 1, "")
    ctx.state.val = { ..state, input: next, input_caret: b, input_anchor: b }
  }
  ctx.dirty.val = true
}

///|
/// Move the input caret horizontally, optionally selectinging the selection.
fn desktop_input_move(ctx : DesktopCtx, delta : Int, selecting : Bool) -> Unit {
  let state = ctx.state.val
  let mut caret = desktop_clamp_index(state.input, state.input_caret)
  let mut anchor = state.input_anchor
  if !selecting {
    let (a, b) = desktop_input_sel_range(state)
    if a != b {
      caret = if delta < 0 { a } else { b }
      anchor = caret
      ctx.state.val = { ..state, input_caret: caret, input_anchor: anchor }
      ctx.dirty.val = true
      return
    }
  } else {
    anchor = state.input_anchor
  }
  caret = desktop_clamp_index(state.input, caret + delta)
  if !selecting {
    anchor = caret
  }
  ctx.state.val = { ..state, input_caret: caret, input_anchor: anchor }
  ctx.dirty.val = true
}

///|
/// Home / End in the input box (current line).
fn desktop_input_home_end(ctx : DesktopCtx, end : Bool, selecting : Bool) -> Unit {
  let state = ctx.state.val
  let (li, _col) = desktop_caret_loc(state.input, state.input_caret)
  let lines = desktop_split_lines(state.input)
  let mut start = 0
  let mut i = 0
  while i < li {
    start = start + lines[i].length() + 1
    i = i + 1
  }
  let caret = if end { start + lines[li].length() } else { start }
  let anchor = if selecting { state.input_anchor } else { caret }
  ctx.state.val = { ..state, input_caret: caret, input_anchor: anchor }
  ctx.dirty.val = true
}

///|
/// Vertical caret movement in the input box (previous / next line).
fn desktop_input_move_vertical(ctx : DesktopCtx, delta : Int, selecting : Bool) -> Unit {
  let state = ctx.state.val
  let lines = desktop_split_lines(state.input)
  let (li, col) = desktop_caret_loc(state.input, state.input_caret)
  let target = (li + delta).clamp(min=0, max=lines.length() - 1)
  let mut start = 0
  let mut i = 0
  while i < target {
    start = start + lines[i].length() + 1
    i = i + 1
  }
  let caret = start + col.clamp(min=0, max=lines[target].length())
  let anchor = if selecting { state.input_anchor } else { caret }
  ctx.state.val = { ..state, input_caret: caret, input_anchor: anchor }
  ctx.dirty.val = true
}

///|
/// Ctrl+A: select the whole input.
fn desktop_input_select_all(ctx : DesktopCtx) -> Unit {
  let state = ctx.state.val
  ctx.state.val = { ..state, input_anchor: 0, input_caret: state.input.length() }
  ctx.dirty.val = true
}

///|
/// Sorted message selection range: (start msg, start off, end msg, end off).
fn desktop_msg_sel_range(state : AppState) -> (Int, Int, Int, Int) {
  let am = state.sel_msg_a
  let bm = state.sel_msg_b
  if am < 0 || bm < 0 {
    return (-1, 0, -1, 0)
  }
  let a_before = am < bm || (am == bm && state.sel_off_a <= state.sel_off_b)
  if a_before {
    (am, state.sel_off_a, bm, state.sel_off_b)
  } else {
    (bm, state.sel_off_b, am, state.sel_off_a)
  }
}

///|
fn desktop_msg_has_selection(state : AppState) -> Bool {
  let (m1, o1, m2, o2) = desktop_msg_sel_range(state)
  m1 >= 0 && (m1 != m2 || o1 != o2)
}

///|
/// Extract selected transcript text across one or more messages.
fn desktop_selected_text(state : AppState) -> String {
  let (m1, o1, m2, o2) = desktop_msg_sel_range(state)
  if m1 < 0 || m1 >= state.msgs.length() {
    return ""
  }
  let buf = StringBuilder()
  let mut i = m1
  let last = if m2 < state.msgs.length() { m2 } else { state.msgs.length() - 1 }
  while i <= last {
    let text = state.msgs[i].text
    let s = if i == m1 { desktop_clamp_index(text, o1) } else { 0 }
    let e = if i == last { desktop_clamp_index(text, o2) } else { text.length() }
    if e > s {
      buf.write_string(@mooncoder.js_substr(text, s, e - s))
    }
    if i < last {
      buf.write_string("\n")
    }
    i = i + 1
  }
  buf.to_string()
}

///|
/// Copy the current transcript selection if there is one.
fn desktop_copy_selection(ctx : DesktopCtx) -> Bool {
  let text = desktop_selected_text(ctx.state.val)
  if text == "" {
    return false
  }
  match ctx.host.write_clipboard(text) {
    Ok(_) => desktop_sys_msg(ctx, "已复制选中内容（\{desktop_char_count(text)} 字）。")
    Err(_) => desktop_sys_msg(ctx, "复制失败。")
  }
  true
}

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
  let chip_row = if state.attachments.length() > 0 { 30.0 } else { 0.0 }
  32.0 + visible.to_double() * LINE_HEIGHT + 6.0 + chip_row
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
    for _, (_, r) in l.settings_nav_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_preset_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_toggle_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    if pt_in(l.settings_close_rect, p) ||
      pt_in(l.settings_add_rect, p) ||
      pt_in(l.settings_openfile_rect, p) ||
      pt_in(l.settings_edit_save_rect, p) ||
      pt_in(l.settings_edit_cancel_rect, p) ||
      pt_in(l.settings_save_rect, p) ||
      pt_in(l.settings_cancel_rect, p) {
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
    for _, (_, r) in l.settings_card_edit_rects {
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
    pt_in(l.tb_sessions_rect, p) ||
    pt_in(l.tb_workspace_rect, p) ||
    pt_in(l.tb_settings_rect, p) ||
    pt_in(l.sidebar_new_rect, p) ||
    pt_in(l.sidebar_refresh_rect, p) ||
    pt_in(l.workspace_pick_rect, p) ||
    pt_in(l.workspace_refresh_rect, p) {
    return 1
  }
  for _, (_, r) in l.sidebar_menu_rects {
    if pt_in(r, p) {
      return 1
    }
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
    // Bug B 防护：非法/越界 quad 不发射（NaN、非正尺寸、完全出视界都会
    // 造成 D3D11 合成异常——黑色矩形渲染损坏的根因）
    let w = bounds.size().width()
    let hgt = bounds.size().height()
    if w.is_nan() || hgt.is_nan() || w <= 0.0 || hgt <= 0.0 {
      return
    }
    if bounds.right() < 0.0 || bounds.bottom() < 0.0 {
      return
    }
    if bounds.left() > state.width || bounds.top() > state.height {
      return
    }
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
    // Bug B 防护：非法 rect 同样不发射
    let w = bounds.size().width()
    let hgt = bounds.size().height()
    if w.is_nan() || hgt.is_nan() || w <= 0.0 || hgt <= 0.0 {
      return
    }
    if bounds.right() < 0.0 || bounds.bottom() < 0.0 {
      return
    }
    if bounds.left() > state.width || bounds.top() > state.height {
      return
    }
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
  // 通用工具栏按钮组件：hover/active 底色 + 图标实测宽度居中 + 文字实测宽度
  // 居中（active 时图标 accent、文字 header，底部 accent 下划线）。
  let render_toolbar_button = (
    rect : @primitives.Rect,
    icon_text : String,
    icon_size : Double,
    label_text : String,
    label_size : Double,
    hovered : Bool,
    active : Bool,
  ) => {
    if active {
      push_quad(rect, theme.msg_user_bg)
      let lw = desktop_text_width(label_text, label_size)
      push_quad(
        @primitives.Rect::new(
          rect.left() + (rect.size().width() - lw) * 0.5,
          rect.top() + rect.size().height() - 2.0,
          lw.clamp(min=24.0, max=rect.size().width() - 8.0),
          2.0,
        ).unwrap(),
        theme.accent,
      )
    } else if hovered {
      push_quad(rect, theme.msg_user_bg)
    }
    let iw = desktop_text_width(icon_text, icon_size)
    emit_text(
      @primitives.Rect::new(
        rect.left() + (rect.size().width() - iw) * 0.5,
        rect.top() + 4.0,
        iw + 8.0,
        18.0,
      ).unwrap(),
      icon_text,
      icon_size,
      if active { theme.accent } else if hovered { theme.header } else { theme.fg },
    )
    let lw = desktop_text_width(label_text, label_size)
    emit_text(
      @primitives.Rect::new(
        rect.left() + (rect.size().width() - lw) * 0.5,
        rect.top() + 22.0,
        lw + 8.0,
        14.0,
      ).unwrap(),
      label_text,
      label_size,
      if active { theme.header } else { theme.dim },
    )
  }
  // 设置字段的选择高亮 / 光标（文本从 rect.left()+10 开始，垂直居中）
  let field_sel = (
    r : @primitives.Rect,
    text : String,
    caret : Int,
    anchor : Int,
    size : Double,
  ) => {
    let a = desktop_clamp_index(text, anchor)
    let b = desktop_clamp_index(text, caret)
    let lo = if a < b { a } else { b }
    let hi = if a < b { b } else { a }
    if hi > lo {
      let x1 = r.left() + 10.0 + desktop_measured_prefix_width(text, lo, size)
      let x2 = r.left() + 10.0 + desktop_measured_prefix_width(text, hi, size)
      if x2 > x1 {
        push_quad(
          @primitives.Rect::new(x1, r.top() + 7.0, x2 - x1, (r.size().height() - 14.0).clamp(min=2.0, max=40.0)).unwrap(),
          theme.selection,
        )
      }
    }
  }
  let field_caret = (
    r : @primitives.Rect,
    text : String,
    caret : Int,
    size : Double,
  ) => {
    let blink_on = ((@mooncoder.js_now_ms() / 500.0) % 2.0) < 1.0
    if blink_on {
      let pos = desktop_clamp_index(text, caret)
      let x = r.left() + 10.0 + desktop_measured_prefix_width(text, pos, size)
      push_quad(
        @primitives.Rect::new(x, r.top() + 7.0, 2.0, (r.size().height() - 14.0).clamp(min=2.0, max=40.0)).unwrap(),
        theme.accent,
      )
    }
  }
  // 通用设置输入框组件：焦点边框 → 底色 → 选区高亮（theme.selection）→
  // 文本/占位符 → 闪烁光标。所有设置分区输入框统一走此组件，保证
  // 选区/光标/占位符效果完全一致。display 为脱敏后的显示文本（可为空 →
  // placeholder），value 为真实值（选区与光标按它定位）。
  let render_input_field = (
    rect : @primitives.Rect,
    display : String,
    value : String,
    caret : Int,
    anchor : Int,
    focused : Bool,
    placeholder : String,
    size : Double,
  ) => {
    push_quad(
      @primitives.Rect::new(
        rect.left() - 1.0,
        rect.top() - 1.0,
        rect.size().width() + 2.0,
        rect.size().height() + 2.0,
      ).unwrap(),
      if focused { theme.accent } else { theme.border },
    )
    push_quad(rect, theme.input_box)
    if focused {
      field_sel(rect, value, caret, anchor, size)
    }
    emit_text(
      @primitives.Rect::new(
        rect.left() + 10.0,
        rect.top() + (rect.size().height() - 20.0) * 0.5 + 1.0,
        rect.size().width() - 20.0,
        20.0,
      ).unwrap(),
      if display == "" { placeholder } else { display },
      size,
      if display == "" { theme.dim } else { theme.fg },
    )
    if focused {
      field_caret(rect, value, caret, size)
    }
  }
  // ---- Base background ----
  push_quad(viewport, theme.bg)  // ---- Top menu bar ----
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
  // 菜单栏：仅保留 设置 / 帮助，**右起排布**（右边界 = state.width - MARGIN，
  // 与下方 MoonBit · Agent 标识同一右边界/右边距；「设置」靠右缘、「帮助」在其左）
  let menu_labels : Array[String] = ["帮助", "设置"]
  let menu_rects : Array[(Int, @primitives.Rect)] = []
  let mut menu_right = state.width - MARGIN
  for i, label in menu_labels {
    let mw = desktop_text_width(label, 12.0) + 22.0
    menu_right = menu_right - mw
    let mr = @primitives.Rect::new(menu_right, 6.0, mw, 28.0).unwrap()
    let mh = pt_in(mr, hp0)
    if mh {
      push_quad(mr, theme.msg_user_bg)
    }
    emit_text(
      @primitives.Rect::new(menu_right + 11.0, 11.0, mw - 16.0, 18.0).unwrap(),
      label,
      12.0,
      if mh { theme.header } else { theme.fg },
    )
    menu_rects.push((i, mr))
  }
  // 顶栏右侧仅保留静态产品标识（模型 chip 已移除，模型管理走设置对话框
  // / 输入区「模型▾」/ /model 命令）。生成计时只在底部状态栏显示，避免重复。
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
    // x 随侧栏/工作区开合偏移（content_left），避免被左侧面板遮挡
    let notice_x = MARGIN + sidebar_w
    let notice_w = (state.width - notice_x - MARGIN - workspace_w).clamp(min=40.0, max=100000.0)
    emit_text(
      @primitives.Rect::new(notice_x, toolbar_top + TOOLBAR_H + 50.0, notice_w, 18.0).unwrap(),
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
  // 「新建会话」按钮已移入侧栏顶部（此处仅保留 会话/工作区/设置 三个按钮）
  let tb_sessions_rect = @primitives.Rect::new(MARGIN, btn_y, 78.0, btn_h).unwrap()
  let tb_workspace_rect = @primitives.Rect::new(MARGIN + 82.0, btn_y, 78.0, btn_h).unwrap()
  let tb_settings_rect = @primitives.Rect::new(MARGIN + 164.0, btn_y, 78.0, btn_h).unwrap()
  let sess_active = ctx.sidebar_open.val
  let ws_active = ctx.workspace_open.val
  render_toolbar_button(
    tb_sessions_rect,
    "☰",
    15.0,
    "会话",
    10.0,
    pt_in(tb_sessions_rect, hp0),
    sess_active,
  )
  render_toolbar_button(
    tb_workspace_rect,
    "▤",
    15.0,
    "工作区",
    10.0,
    pt_in(tb_workspace_rect, hp0),
    ws_active,
  )
  render_toolbar_button(
    tb_settings_rect,
    "⚙",
    16.0,
    "设置",
    10.0,
    pt_in(tb_settings_rect, hp0),
    false,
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
  let content_left = MARGIN + sidebar_w
  let content_right = state.width - workspace_w - MARGIN - 14.0
  // ---- Chat header（会话标题 / 模式 / 子智能体数量）----
  let ch_h = 46.0
  let ch_top = toolbar_top + TOOLBAR_H
  let ch_w = (content_right - content_left).clamp(min=1.0, max=100000.0)
  push_quad(
    @primitives.Rect::new(content_left, ch_top, ch_w, ch_h).unwrap(),
    theme.bg,
  )
  push_quad(
    @primitives.Rect::new(content_left, ch_top + ch_h - 1.0, ch_w, 1.0).unwrap(),
    theme.border,
  )
  if state.active_session >= 0 && state.active_session < state.sessions.length() {
    let act = state.sessions[state.active_session]
    let title = if act.title == "" { "新会话" } else { act.title }
    emit_text(
      @primitives.Rect::new(content_left + 4.0, ch_top + 12.0, ch_w - 240.0, 22.0).unwrap(),
      title,
      15.0,
      theme.fg,
    )
    let mode = if act.parent != 0 {
      "子智能体 · " + act.agent_name
    } else if ctx.ui.val.multi_agent {
      "多智能体协作"
    } else {
      "单智能体"
    }
    let kids = desktop_child_count(state, act.id)
    let badge = if kids > 0 { "\{mode} · \{kids} 个子会话" } else { mode }
    let bw = desktop_text_width(badge, 10.5) + 20.0
    let bx = (content_left + ch_w - bw - 4.0).clamp(min=content_left, max=content_right)
    push_quad(
      @primitives.Rect::new(bx, ch_top + 13.0, bw, 22.0).unwrap(),
      theme.msg_user_bg,
    )
    emit_text(
      @primitives.Rect::new(bx + 10.0, ch_top + 16.0, bw - 14.0, 16.0).unwrap(),
      badge,
      10.5,
      theme.dim,
    )
  }
  let transcript_top = toolbar_top + TOOLBAR_H + ch_h + SP_2 + notice_h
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
    input_track_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    input_thumb_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    input_line_rects: [],
    msg_line_rects: [],
    send_rect,
    msgs_rect,
    track_rect,
    thumb_rect,
    scrollable: max_scroll,
    dropdown_items: [],
    panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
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
    sidebar_menu_rects: [],
    workspace_refresh_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    workspace_pick_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    workspace_file_rects: [],
    model_manage_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
settings_nav_rects: [],
    settings_card_edit_rects: [],
    settings_toggle_rects: [],
    settings_plugin_toggle_rects: [],
    settings_plugin_reload_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_plugin_open_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_plugin_sample_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_mode_toggle_rects: [],
    settings_openfile_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_edit_save_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_edit_cancel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    att_remove_rects: [],
    delgen_stop_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    delgen_cancel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_preset_rects: [],
    settings_list_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_close_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_field_rects: [],
    settings_theme_rects: [],
    settings_model_rects: [],
    settings_model_del_rects: [],
    settings_add_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_save_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    settings_cancel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_panel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_panel_close_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_close_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_tab_rects: [],
    tasks_search_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_new_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_empty_new_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_item_rects: [],
    tasks_del_rects: [],
    tasks_toggle_rects: [],
    tasks_cancel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_create_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_field_rects: [],
    tasks_loc_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_ws_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_repeat_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_tz_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_dd_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_dd_item_rects: [],
    tasks_date_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_time_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
    tasks_list_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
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
  // ---- 会话压缩提示条（早期消息已折叠为摘要，原文仍保留）----
  if state.msgs.length() > 0 && state.active_session >= 0 &&
    state.active_session < state.sessions.length() {
    let act = state.sessions[state.active_session]
    if act.summary != "" {
      // 放在顶部提示行之下、消息区之上，避免与欢迎提示重叠。
      let cr = @primitives.Rect::new(
        content_left,
        transcript_top + 62.0,
        (content_right - content_left).clamp(min=40.0, max=100000.0),
        22.0,
      ).unwrap()
      push_quad(cr, theme.msg_user_bg)
      emit_text(
        @primitives.Rect::new(content_left + 10.0, transcript_top + 65.0, (content_right - content_left - 20.0).clamp(min=40.0, max=100000.0), 18.0).unwrap(),
        "⛶ 已压缩较早的 \{act.compressed_upto} 条消息为摘要 · 原始记录仍可回看 · /compress 手动压缩",
        10.5,
        theme.dim,
      )
    }
  }
  // ---- Transcript (newest at the bottom, older lines scroll up) ----
  let rendered : Array[@scene.SceneItem] = []
  let reasoning_rects : Array[(Int, @primitives.Rect)] = []
  let tool_rects : Array[(Int, @primitives.Rect)] = []
  let msg_line_rects : Array[(Int, Int, Int, @primitives.Rect)] = []
  let (sel_m1, sel_o1, sel_m2, sel_o2) = desktop_msg_sel_range(state)
  let sel_visible = sel_m1 >= 0 && (sel_m1 != sel_m2 || sel_o1 != sel_o2)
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
    let content_row_start = rows.length() - lines.length()
    let spans = if msg.role == "sys" {
      []
    } else {
      desktop_wrap_spans(msg.text, max_units)
    }
    let content_height = rows.length().to_double() * LINE_HEIGHT
    // message background + role accent bar (always on the left)
    let role_label = if msg.agent != "" {
      "◈ 协作 · " + msg.agent
    } else {
      match msg.role {
        "user" => "你"
        "ai" => "mooncoder"
        _ => ""
      }
    }
    match msg_bg {
      Some(bg) => {
        let mut top = row_y - content_height - MSG_PAD * 2.0
        let mut height = content_height + MSG_PAD * 2.0
        if top < content_top {
          height = height - (content_top - top)
          top = content_top
        }
        // 底界裁剪：背景越界到输入区以下的部分不绘制
        let transcript_bottom = input_top - 8.0
        if top + height > transcript_bottom {
          height = height - (top + height - transcript_bottom)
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
              @primitives.Rect::new(
                content_left + 11.0,
                top - ROLE_LABEL_H - 2.0,
                (content_right - content_left - 11.0).clamp(min=40.0, max=100000.0),
                ROLE_LABEL_H,
              ).unwrap(),
              role_label,
              11.0,
              if msg.agent != "" { theme.header } else { theme.dim },
            )
          }
        }
      }
      None => ()
    }
    row_y = row_y - MSG_PAD
    let mut ri = rows.length()
    let transcript_bottom = input_top - 8.0
    while ri > 0 {
      ri -= 1
      let (txt, size, rcol) = rows[ri]
      let height = LINE_HEIGHT
      let top = row_y - height
      if top < content_top {
        stop = true
        break
      }
      // 底界裁剪：滚动偏移使新消息行落到输入区以下时，越界行不绘制
      //（继续向上渲染仍可见的旧行）
      if top >= transcript_bottom {
        row_y = top
        continue
      }
      // all messages are left-aligned (user kept its role color bar)
      let line_left = content_left
      let bounds = @primitives.Rect::new(
        line_left,
        top,
        (content_right - line_left + 2.0).clamp(min=1.0, max=100000.0),
        height,
      ).unwrap()
      // 消息文本选择：登记行命中区，并在文字下方绘制高亮
      let si = ri - content_row_start
      if si >= 0 && si < spans.length() {
        let (line_txt, span_start, span_end) = spans[si]
        msg_line_rects.push((index, span_start, span_end, bounds))
        if sel_visible && index >= sel_m1 && index <= sel_m2 {
          let a0 = if index == sel_m1 { sel_o1 } else { span_start }
          let b0 = if index == sel_m2 { sel_o2 } else { span_end }
          let local_a = a0.clamp(min=span_start, max=span_end)
          let local_b = b0.clamp(min=span_start, max=span_end)
          if local_b > local_a {
            let x1 = line_left + desktop_prefix_width(line_txt, local_a - span_start, size)
            let x2 = line_left + desktop_prefix_width(line_txt, local_b - span_start, size)
            if x2 > x1 {
              push_quad(
                @primitives.Rect::new(x1, top + 1.0, x2 - x1, height - 2.0).unwrap(),
                theme.accent,
              )
            }
          }
        }
      }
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
  ctx.layout.val = {
    ..l0,
    reasoning_headers: reasoning_rects,
    tool_headers: tool_rects,
    msg_line_rects,
  }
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
  let input_lines = desktop_split_lines(state.input)
  let input_line_rects : Array[(Int, @primitives.Rect)] = []
  let (isel_a, isel_b) = desktop_input_sel_range(state)
  let sel_on = state.input_focused && isel_b > isel_a
  let measured_input = state.input.length() <= 4000
  // 附件条占位（按钮行之下、文本行之上）：有附件时文本行整体下移一行
  let att_row_h = if state.attachments.length() > 0 { 30.0 } else { 0.0 }
  let att_remove_rects : Array[(Int, @primitives.Rect)] = []
  if state.attachments.length() > 0 {
    let mut chip_x = content_left + 12.0
    let chip_y = input_top + 34.0
    let chip_h = 24.0
    for ai, apath in state.attachments {
      let kind = desktop_att_kind(apath)
      let label = "\{desktop_att_tag(kind)} \{desktop_att_name(apath)}"
      let label_w = desktop_text_width(label, SMALL_SIZE).clamp(min=40.0, max=360.0)
      let chip_w = label_w + 26.0
      let chip_r = @primitives.Rect::new(chip_x, chip_y, chip_w, chip_h).unwrap()
      push_quad(chip_r, theme.msg_user_bg)
      emit_text(
        @primitives.Rect::new(chip_x + 8.0, chip_y + 4.0, label_w + 6.0, 18.0).unwrap(),
        label,
        SMALL_SIZE,
        if kind == 1 { theme.sys } else { theme.fg },
      )
      // ✕ 移除按钮（chip 右端）
      let xr = @primitives.Rect::new(chip_x + chip_w - 18.0, chip_y + 4.0, 16.0, 16.0).unwrap()
      emit_text(
        @primitives.Rect::new(xr.left(), xr.top() + 1.0, 16.0, 16.0).unwrap(),
        "✕",
        10.0,
        if pt_in(xr, hp0) { theme.danger } else { theme.dim },
      )
      att_remove_rects.push((ai, xr))
      chip_x = chip_x + chip_w + 6.0
      if chip_x > content_right - 80.0 {
        // 超宽横向截断（后续 chip 以 +N 表示）
        let more = state.attachments.length() - ai - 1
        if more > 0 {
          emit_text(
            @primitives.Rect::new(chip_x, chip_y + 4.0, 80.0, 18.0).unwrap(),
            "+\{more} …",
            SMALL_SIZE,
            theme.dim,
          )
        }
        break
      }
    }
    let la = ctx.layout.val
    ctx.layout.val = { ..la, att_remove_rects }
  }
  let mut line_start = 0
  let mut li = 0
  // 输入框容器封顶 6 行：可视窗口（首行号）跟随光标所在行——光标行必须可见，
  // 超出容器的行不绘制（Bug：长文本溢出容器画到输入区外/状态栏上）。
  let visible_rows = 6
  let total_rows = input_lines.length()
  let max_view = if total_rows > visible_rows { total_rows - visible_rows } else { 0 }
  let (caret_row0, _) = desktop_caret_loc(state.input, state.input_caret)
  let mut view = state.input_view_row
  let mut manual = state.input_view_manual
  if view > max_view {
    view = max_view
  }
  // 手动滚动后暂停自动跟随；只有光标位置变化（输入/点击/移动光标）才恢复跟随，
  // 否则向上翻看历史时会被“光标在末尾”立刻拉回底部。
  if manual && state.input_caret != state.input_manual_caret {
    manual = false
  }
  if !manual {
    if caret_row0 < view {
      view = caret_row0
    }
    if caret_row0 >= view + visible_rows {
      view = caret_row0 - visible_rows + 1
    }
    if view > max_view {
      view = max_view
    }
  }
  if view < 0 {
    view = 0
  }
  if view != state.input_view_row || manual != state.input_view_manual {
    ctx.state.val = { ..state, input_view_row: view, input_view_manual: manual }
  }
  for line in input_lines {
    if li < view || li >= view + visible_rows {
      // 容器裁剪：视口外的行不绘制（命中区也不注册）
      line_start += line.length() + 1
      li += 1
      continue
    }
    let line_rect = @primitives.Rect::new(
      content_left + 12.0,
      input_top + 36.0 + att_row_h + (li - view).to_double() * LINE_HEIGHT,
      (input_w - 24.0).clamp(min=1.0, max=100000.0),
      LINE_HEIGHT,
    ).unwrap()
    input_line_rects.push((line_start, line_rect))
    if sel_on {
      let line_end = line_start + line.length()
      let s = if isel_a > line_start { isel_a } else { line_start }
      let e = if isel_b < line_end { isel_b } else { line_end }
      if e > s {
        let x1 = line_rect.left() + desktop_line_prefix_width(line, s - line_start, FONT_SIZE, measured_input)
        let x2 = line_rect.left() + desktop_line_prefix_width(line, e - line_start, FONT_SIZE, measured_input)
        if x2 > x1 {
          push_quad(
            @primitives.Rect::new(x1, line_rect.top() + 1.0, x2 - x1, LINE_HEIGHT - 2.0).unwrap(),
            theme.accent,
          )
        }
      }
    }
    if line != "" {
      emit_text(line_rect, line, FONT_SIZE, theme.fg)
    }
    line_start += line.length() + 1
    li += 1
  }
  if state.input == "" && view == 0 {
    emit_text(
      @primitives.Rect::new(content_left + 12.0, input_top + 36.0 + att_row_h, input_w - 24.0, 24.0).unwrap(),
      if state.busy { "正在生成回复…" } else { "发消息或创建任务，/ 调用指令，@ 文件或对话" },
      FONT_SIZE,
      theme.dim,
    )
  }
  let l1 = ctx.layout.val
  ctx.layout.val = { ..l1, input_line_rects }
  // 输入框滚动条（内容超容器封顶时渲染）：轨道 4px @ 容器右缘内侧，
  // thumb 位置 = 视口在文本内容中的比例；与 transcript 滚动条同款样式。
  if max_view > 0 {
    let track_x = content_left + input_w - 8.0
    let track_top = input_top + 36.0 + att_row_h
    let track_h = visible_rows.to_double() * LINE_HEIGHT
    let track_r = @primitives.Rect::new(track_x, track_top, 4.0, track_h).unwrap()
    let thumb_h = (track_h * visible_rows.to_double() / total_rows.to_double()).clamp(min=16.0, max=track_h)
    let thumb_y = track_r.top() + (view.to_double() / max_view.to_double()) * (track_h - thumb_h)
    let thumb_r = @primitives.Rect::new(track_x, thumb_y, 4.0, thumb_h).unwrap()
    let dragging = ctx.input_scroll_grab.val is Some(_)
    push_quad(track_r, theme.border)
    push_quad(thumb_r, if dragging || pt_in(thumb_r, hp0) { theme.header } else { theme.dim })
    let l2 = ctx.layout.val
    ctx.layout.val = { ..l2, input_track_rect: track_r, input_thumb_rect: thumb_r }
  }
  // 输入光标：按实际 caret 位置绘制，500ms 闪烁；busy 隐藏；视口外不画
  if state.input_focused && !state.busy {
    let (ci, ccol) = desktop_caret_loc(state.input, state.input_caret)
    if ci >= view && ci < view + visible_rows {
      let cline = input_lines[ci]
      let blink_on = ((@mooncoder.js_now_ms() / 500.0) % 2.0) < 1.0
      if blink_on {
        let caret_x = content_left + 12.0 + desktop_line_prefix_width(cline, ccol, FONT_SIZE, measured_input)
        let caret_r = @primitives.Rect::new(
          caret_x,
          input_top + 36.0 + att_row_h + (ci - view).to_double() * LINE_HEIGHT + 2.0,
          2.0,
          LINE_HEIGHT - 4.0,
        ).unwrap()
        push_quad(caret_r, theme.accent)
      }
    }
  }
  // send button: idle+input = 发送（accent）；当前会话生成中 = ⏹ 停止（danger）；
  // 后台会话生成中且本会话空闲 = 正常发送（允许并发多会话生成）
  let active_gen = desktop_active_generating(state)
  let send_enabled = !active_gen && state.input != ""
  let send_white = desktop_c(255, 255, 255)
  let send_bg = if active_gen {
    theme.danger
  } else if send_enabled {
    theme.accent
  } else {
    theme.border
  }
  let send_fg = if active_gen {
    send_white
  } else if !send_enabled {
    theme.dim
  } else {
    send_white
  }
  push_quad(send_rect, send_bg)
  if send_enabled {
    push_quad(
      @primitives.Rect::new(send_x + 2.0, input_top + 2.0, SEND_W - 4.0, 2.0).unwrap(),
      theme.header,
    )
  }
  emit_text(
    @primitives.Rect::new(send_x + 14.0, input_top + input_height * 0.5 - 11.0, SEND_W - 22.0, 22.0).unwrap(),
    if active_gen { "⏹ 停止" } else { "发送 ↵" },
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
  // ---- Sessions sidebar (left, DeepSeek Harness 风格) ----
  let sidebar_item_rects : Array[(Int, @primitives.Rect)] = []
  let sidebar_del_rects : Array[(Int, @primitives.Rect)] = []
  let sidebar_menu_rects : Array[(Int, @primitives.Rect)] = []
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
    // 顶部：整宽「新建会话」按钮（参考 DeepSeek Harness）
    sidebar_new_rect = @primitives.Rect::new(12.0, panel_top + 12.0, SIDEBAR_W - 24.0, 38.0).unwrap()
    let new_hover = pt_in(sidebar_new_rect, hp0)
    push_quad(
      sidebar_new_rect,
      if new_hover { theme.msg_user_bg } else { theme.bg },
    )
    push_quad(
      @primitives.Rect::new(sidebar_new_rect.left(), sidebar_new_rect.top(), 3.0, 38.0).unwrap(),
      theme.accent,
    )
    emit_text(
      @primitives.Rect::new(sidebar_new_rect.left() + 16.0, panel_top + 21.0, SIDEBAR_W - 50.0, 20.0).unwrap(),
      "＋  新建会话",
      13.0,
      if new_hover { theme.header } else { theme.fg },
    )
    // 菜单：插件 / 自动化任务 / 更多
    let menu_labels : Array[String] = ["◇  插件", "⏱  自动化任务", "⋯  更多"]
    let mut my = panel_top + 56.0
    for mi, label in menu_labels {
      let mr = @primitives.Rect::new(12.0, my, SIDEBAR_W - 24.0, 30.0).unwrap()
      let mh = pt_in(mr, hp0)
      if mh {
        push_quad(mr, theme.msg_user_bg)
      }
      emit_text(
        @primitives.Rect::new(22.0, my + 7.0, SIDEBAR_W - 44.0, 18.0).unwrap(),
        label,
        SMALL_SIZE,
        if mh { theme.header } else { theme.fg },
      )
      sidebar_menu_rects.push((mi, mr))
      my += 32.0
    }
    // 工作区分组标题 + 刷新
    let ws_title = "工作区 · " + desktop_basename(ctx.workspace_path.val)
    emit_text(
      @primitives.Rect::new(16.0, panel_top + 160.0, SIDEBAR_W - 52.0, 18.0).unwrap(),
      ws_title,
      10.5,
      theme.dim,
    )
    sidebar_refresh_rect = @primitives.Rect::new(SIDEBAR_W - 34.0, panel_top + 156.0, 24.0, 24.0).unwrap()
    let ref_hover = pt_in(sidebar_refresh_rect, hp0)
    if ref_hover {
      push_quad(sidebar_refresh_rect, theme.msg_user_bg)
    }
    emit_text(
      @primitives.Rect::new(SIDEBAR_W - 26.0, panel_top + 161.0, 16.0, 16.0).unwrap(),
      "↻",
      12.0,
      if ref_hover { theme.header } else { theme.dim },
    )
    // 搜索框
    sidebar_search_rect = @primitives.Rect::new(12.0, panel_top + 184.0, SIDEBAR_W - 24.0, 30.0).unwrap()
    let search_focus = state.sidebar_search_focus
    push_quad(
      @primitives.Rect::new(12.0, panel_top + 184.0, SIDEBAR_W - 24.0, 30.0).unwrap(),
      theme.bg,
    )
    push_quad(
      @primitives.Rect::new(12.0, panel_top + 184.0, SIDEBAR_W - 24.0, 1.0).unwrap(),
      if search_focus { theme.accent } else { theme.border },
    )
    let search_text = if state.sidebar_query == "" { "搜索会话…" } else { state.sidebar_query }
    emit_text(
      @primitives.Rect::new(22.0, panel_top + 191.0, SIDEBAR_W - 48.0, 18.0).unwrap(),
      search_text,
      SMALL_SIZE,
      if state.sidebar_query == "" { theme.dim } else { theme.fg },
    )
    if search_focus {
      push_quad(
        @primitives.Rect::new(
          (22.0 + desktop_text_width(state.sidebar_query, SMALL_SIZE) + 1.0).clamp(min=22.0, max=SIDEBAR_W - 26.0),
          panel_top + 190.0,
          1.0,
          18.0,
        ).unwrap(),
        theme.accent,
      )
    }
    let q = desktop_ascii_lower(state.sidebar_query)
    let sessions = state.sessions
    // 父子排序：主会话后紧跟其子孙会话（任意深度），depth 决定缩进层级。
    let order : Array[(Int, Int)] = []
    for i, s in sessions {
      if s.parent == 0 {
        order.push((i, 0))
        desktop_collect_children(sessions, s.id, 1, order)
      }
    }
    // 孤立子会话（父已不存在）仍按根级别显示，避免会话“消失”。
    for i, s in sessions {
      if s.parent != 0 && desktop_session_index(state, s.parent) < 0 {
        order.push((i, 0))
      }
    }
    let visible : Array[(Int, Int)] = []
    for item in order {
      let (i, _d) = item
      let s = sessions[i]
      if q == "" ||
        desktop_ascii_lower(s.title).contains(q) ||
        desktop_ascii_lower(s.agent_name).contains(q) {
        visible.push(item)
      }
    }
    let list_top = panel_top + 224.0
    let list_bottom = state.height - STATUS_H - 6.0
    let visible_rows = ((list_bottom - list_top) / 46.0).to_int().clamp(min=1, max=200)
    let max_side_scroll = (visible.length() - visible_rows).clamp(min=0, max=10000)
    let side_scroll = ctx.sidebar_scroll.val.clamp(min=0, max=max_side_scroll)
    let mut sy = list_top
    let mut skipped = 0
    for item in visible {
      let (i, depth) = item
      let s = sessions[i]
      let is_child = depth > 0
      if skipped < side_scroll {
        skipped += 1
        continue
      }
      if sy + 46.0 > list_bottom {
        break
      }
      let indent = (depth * 14).to_double()
      let r = @primitives.Rect::new(8.0 + indent, sy, SIDEBAR_W - 16.0 - indent, 42.0).unwrap()
      let del_r = @primitives.Rect::new(SIDEBAR_W - 34.0, sy + 11.0, 22.0, 20.0).unwrap()
      let active = i == state.active_session
      if active || pt_in(r, hp0) || pt_in(del_r, hp0) {
        push_quad(r, if active { theme.msg_user_bg } else { theme.bg })
      }
      if active {
        push_quad(
          @primitives.Rect::new(8.0 + indent, sy + 6.0, 3.0, 30.0).unwrap(),
          theme.accent,
        )
      }
      if is_child {
        push_quad(
          @primitives.Rect::new(8.0 + indent - 8.0, sy + 6.0, 1.0, 30.0).unwrap(),
          theme.border,
        )
      }
      let item_fg = if state.busy && !active { theme.dim } else if active { theme.header } else { theme.fg }
      emit_text(
        @primitives.Rect::new(20.0 + indent, sy + 10.0, 18.0, 18.0).unwrap(),
        if is_child { "◈" } else { "▣" },
        12.0,
        if is_child { theme.ai } else if active { theme.accent } else { theme.dim },
      )
      if s.generating {
        push_quad(
          @primitives.Rect::new(SIDEBAR_W - 22.0, sy + 9.0, 8.0, 8.0).unwrap(),
          desktop_c(76, 175, 80),
        )
      }
      emit_text(
        @primitives.Rect::new(40.0 + indent, sy + 5.0, SIDEBAR_W - 84.0 - indent, 18.0).unwrap(),
        s.title,
        SMALL_SIZE,
        item_fg,
      )
      let rel = desktop_relative_time(s.created)
      let meta = if s.generating {
        "⟳ 生成中…"
      } else {
        let parts : Array[String] = []
        if is_child && s.agent_name != "" {
          parts.push("子智能体")
        }
        if rel != "" {
          parts.push(rel)
        }
        parts.push("\{s.msgs.length()} 条")
        if s.summary != "" {
          parts.push("已压缩")
        }
        let children = desktop_child_count(state, s.id)
        if children > 0 {
          parts.push("\{children} 子会话")
        }
        let meta_sb = StringBuilder()
        for pi, part in parts {
          if pi > 0 {
            meta_sb.write_string(" · ")
          }
          meta_sb.write_string(part)
        }
        meta_sb.to_string()
      }
      emit_text(
        @primitives.Rect::new(40.0 + indent, sy + 23.0, SIDEBAR_W - 80.0 - indent, 14.0).unwrap(),
        meta,
        10.5,
        if s.generating { desktop_c(76, 175, 80) } else { theme.dim },
      )
      if pt_in(r, hp0) || pt_in(del_r, hp0) {
        emit_text(
          @primitives.Rect::new(SIDEBAR_W - 32.0, sy + 12.0, 20.0, 18.0).unwrap(),
          "✕",
          SMALL_SIZE,
          if pt_in(del_r, hp0) { theme.danger } else { theme.dim },
        )
      }
      sidebar_item_rects.push((i, r))
      sidebar_del_rects.push((i, del_r))
      sy += 48.0
    }
    if sidebar_item_rects.length() == 0 {
      emit_text(
        @primitives.Rect::new(22.0, list_top + 8.0, SIDEBAR_W - 44.0, 18.0).unwrap(),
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
      sidebar_menu_rects,
    }
  }
  // ---- Workspace panel (right) ----
  let mut workspace_refresh_rect = @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap()
  let mut workspace_pick_rect = @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap()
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
      @primitives.Rect::new(px + 12.0, panel_top + 9.0, WORKSPACE_W - 110.0, 18.0).unwrap(),
      "工作区",
      SMALL_SIZE,
      theme.header,
    )
    workspace_pick_rect = @primitives.Rect::new(px + WORKSPACE_W - 96.0, panel_top + 6.0, 54.0, 24.0).unwrap()
    push_quad(
      workspace_pick_rect,
      if pt_in(workspace_pick_rect, hp0) { theme.border } else { theme.msg_user_bg },
    )
    emit_text(
      @primitives.Rect::new(px + WORKSPACE_W - 84.0, panel_top + 9.0, 44.0, 18.0).unwrap(),
      "选择…",
      10.5,
      if pt_in(workspace_pick_rect, hp0) { theme.header } else { theme.fg },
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
      workspace_pick_rect,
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
  let busy_secs = if state.busy {
    ((@mooncoder.js_now_ms() - state.busy_started) / 1000.0).to_int().clamp(min=0, max=100000)
  } else {
    0
  }
  // 状态栏：激活会话生成中 = 计时；后台会话生成中 = 提示「生成中: <名>（可切换）」
  let bg_gen_idx = desktop_any_generating(state)
  let bg_gen_name = if bg_gen_idx >= 0 && bg_gen_idx < state.sessions.length() {
    state.sessions[bg_gen_idx].title
  } else {
    ""
  }
  let status_label = if state.busy {
    "生成中 · \{busy_secs}s"
  } else if bg_gen_idx >= 0 {
    "生成中: \{bg_gen_name}（可切换）"
  } else {
    "就绪"
  }
  emit_text(
    @primitives.Rect::new(26.0, status_top + 5.0, 260.0, 16.0).unwrap(),
    status_label,
    11.0,
    if state.busy || bg_gen_idx >= 0 { theme.sys } else { theme.fg },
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
    let has_global_key = ctx.ui.val.api_key != "" || ctx.fallback_key != ""
    let rows = desktop_model_menu_rows(models, ctx.ui.val.model, has_global_key)
    let panel_w = 330.0
    let panel_h = desktop_model_menu_height(rows)
    let panel_y = HEADER_H + 4.0
    let panel_x = (state.width - MARGIN - panel_w).clamp(min=MARGIN, max=100000.0)
    push_quad(
      @primitives.Rect::new(panel_x - 1.0, panel_y - 1.0, panel_w + 2.0, panel_h + 2.0).unwrap(),
      theme.border,
    )
    push_quad(
      @primitives.Rect::new(panel_x, panel_y, panel_w, panel_h).unwrap(),
      theme.input_box,
    )
    let item_rects : Array[(Int, @primitives.Rect)] = []
    let mut ry = panel_y + 6.0
    for row in rows {
      let rh = if row.kind == 0 { 24.0 } else { 30.0 }
      let item = @primitives.Rect::new(panel_x + 4.0, ry, panel_w - 8.0, rh - 2.0).unwrap()
      let iw = item.size().width()
      if row.kind == 0 {
        push_quad(
          @primitives.Rect::new(item.left() + 8.0, ry + 10.0, 5.0, 5.0).unwrap(),
          theme.border,
        )
        emit_text(
          @primitives.Rect::new(item.left() + 19.0, ry + 4.0, iw - 100.0, 16.0).unwrap(),
          row.label,
          10.0,
          theme.dim,
        )
        let cw = desktop_text_width(row.sub, 9.0)
        emit_text(
          @primitives.Rect::new(item.left() + iw - cw - 8.0, ry + 4.0, cw + 4.0, 16.0).unwrap(),
          row.sub,
          9.0,
          theme.dim,
        )
      } else if row.kind == 1 {
        let hovered = pt_in(item, hp0)
        if row.selected {
          push_quad(item, theme.msg_ai_bg)
        } else if hovered {
          push_quad(item, theme.msg_user_bg)
        }
        if row.selected {
          push_quad(
            @primitives.Rect::new(item.left(), ry, 3.0, rh - 2.0).unwrap(),
            theme.accent,
          )
        }
        let dot_col = if row.configured {
          desktop_c(22, 163, 74)
        } else if row.inherited {
          theme.sys
        } else {
          desktop_c(220, 38, 38)
        }
        push_quad(
          @primitives.Rect::new(item.left() + 10.0, ry + 12.0, 6.0, 6.0).unwrap(),
          dot_col,
        )
        let sub_w = desktop_text_width(row.sub, 9.5)
        emit_text(
          @primitives.Rect::new(item.left() + 24.0, ry + 11.0, iw - 34.0 - sub_w, 18.0).unwrap(),
          row.label,
          SMALL_SIZE,
          if row.selected { theme.header } else { theme.fg },
        )
        emit_text(
          @primitives.Rect::new(item.left() + iw - sub_w - 8.0, ry + 8.0, sub_w + 4.0, 14.0).unwrap(),
          row.sub,
          9.5,
          theme.dim,
        )
        item_rects.push((row.idx, item))
      } else {
        push_quad(
          @primitives.Rect::new(panel_x + 8.0, ry - 3.0, panel_w - 16.0, 1.0).unwrap(),
          theme.border,
        )
        if pt_in(item, hp0) {
          push_quad(item, theme.msg_ai_bg)
        }
        emit_text(
          @primitives.Rect::new(item.left() + 10.0, ry + 6.0, iw - 20.0, 18.0).unwrap(),
          row.label,
          SMALL_SIZE,
          if pt_in(item, hp0) { theme.header } else { theme.fg },
        )
        model_manage_rect = item
      }
      ry = ry + rh
    }
    let panel_rect = @primitives.Rect::new(panel_x, panel_y, panel_w, panel_h).unwrap()
    let l = ctx.layout.val
    ctx.layout.val = { ..l, dropdown_items: item_rects, panel_rect, model_manage_rect }
  }
  // ---- Input-row dropdown panels (topmost) ----
  if ctx.panel_open.val == 1 {
    let dirs = ctx.workspace_dirs.val
    let panel_w = 260.0
    // 最后一行固定是「选择其他目录…」，可跳出当前目录树向上/跨盘选择。
    let panel_h = (dirs.length() + 1).to_double() * 24.0 + 8.0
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
    for i, d in dirs {
      let r = @primitives.Rect::new(panel_x + 4.0, panel_y + 4.0 + i.to_double() * 24.0, panel_w - 8.0, 22.0).unwrap()
      if pt_in(r, hp0) {
        push_quad(r, theme.msg_ai_bg)
      }
      emit_text(
        @primitives.Rect::new(panel_x + 12.0, panel_y + 7.0 + i.to_double() * 24.0, panel_w - 24.0, 17.0).unwrap(),
        "▸ " + d,
        SMALL_SIZE,
        theme.fg,
      )
      items.push((i, r))
    }
    // 选择其他目录…（系统目录选择框）
    let pi = dirs.length()
    let pr = @primitives.Rect::new(panel_x + 4.0, panel_y + 4.0 + pi.to_double() * 24.0, panel_w - 8.0, 22.0).unwrap()
    if dirs.length() > 0 {
      push_quad(
        @primitives.Rect::new(panel_x + 8.0, pr.top() - 1.0, panel_w - 16.0, 1.0).unwrap(),
        theme.border,
      )
    }
    if pt_in(pr, hp0) {
      push_quad(pr, theme.msg_ai_bg)
    }
    emit_text(
      @primitives.Rect::new(panel_x + 12.0, panel_y + 7.0 + pi.to_double() * 24.0, panel_w - 24.0, 17.0).unwrap(),
      "🗁 选择其他目录…",
      SMALL_SIZE,
      if pt_in(pr, hp0) { theme.header } else { theme.accent },
    )
    items.push((pi, pr))
    let l = ctx.layout.val
    ctx.layout.val = {
      ..l,
      ws_panel_items: items,
      ws_panel_rect: @primitives.Rect::new(panel_x, panel_y, panel_w, panel_h).unwrap(),
    }
  }
  if ctx.panel_open.val == 2 {
    let models = ctx.ui.val.models
    let has_global_key = ctx.ui.val.api_key != "" || ctx.fallback_key != ""
    let rows = desktop_model_menu_rows(models, ctx.ui.val.model, has_global_key)
    let panel_w = 330.0
    let panel_h = desktop_model_menu_height(rows)
    let max_x = (state.width - MARGIN - panel_w).clamp(min=MARGIN, max=100000.0)
    let panel_x = inp_model_rect.left().clamp(min=MARGIN, max=max_x)
    let mut panel_y = input_top - panel_h - 6.0
    if panel_y < toolbar_top + TOOLBAR_H + 6.0 {
      panel_y = toolbar_top + TOOLBAR_H + 6.0
    }
    push_quad(
      @primitives.Rect::new(panel_x - 1.0, panel_y - 1.0, panel_w + 2.0, panel_h + 2.0).unwrap(),
      theme.border,
    )
    push_quad(
      @primitives.Rect::new(panel_x, panel_y, panel_w, panel_h).unwrap(),
      theme.input_box,
    )
    let items : Array[(Int, @primitives.Rect)] = []
    let mut ry = panel_y + 6.0
    for row in rows {
      let rh = if row.kind == 0 { 24.0 } else { 30.0 }
      let item = @primitives.Rect::new(panel_x + 4.0, ry, panel_w - 8.0, rh - 2.0).unwrap()
      let iw = item.size().width()
      if row.kind == 0 {
        push_quad(
          @primitives.Rect::new(item.left() + 8.0, ry + 10.0, 5.0, 5.0).unwrap(),
          theme.border,
        )
        emit_text(
          @primitives.Rect::new(item.left() + 19.0, ry + 4.0, iw - 100.0, 16.0).unwrap(),
          row.label,
          10.0,
          theme.dim,
        )
        let cw = desktop_text_width(row.sub, 9.0)
        emit_text(
          @primitives.Rect::new(item.left() + iw - cw - 8.0, ry + 4.0, cw + 4.0, 16.0).unwrap(),
          row.sub,
          9.0,
          theme.dim,
        )
      } else if row.kind == 1 {
        let hovered = pt_in(item, hp0)
        if row.selected {
          push_quad(item, theme.msg_ai_bg)
        } else if hovered {
          push_quad(item, theme.msg_user_bg)
        }
        if row.selected {
          push_quad(
            @primitives.Rect::new(item.left(), ry, 3.0, rh - 2.0).unwrap(),
            theme.accent,
          )
        }
        let dot_col = if row.configured {
          desktop_c(22, 163, 74)
        } else if row.inherited {
          theme.sys
        } else {
          desktop_c(220, 38, 38)
        }
        push_quad(
          @primitives.Rect::new(item.left() + 10.0, ry + 12.0, 6.0, 6.0).unwrap(),
          dot_col,
        )
        let sub_w = desktop_text_width(row.sub, 9.5)
        emit_text(
          @primitives.Rect::new(item.left() + 24.0, ry + 11.0, iw - 34.0 - sub_w, 18.0).unwrap(),
          row.label,
          SMALL_SIZE,
          if row.selected { theme.header } else { theme.fg },
        )
        emit_text(
          @primitives.Rect::new(item.left() + iw - sub_w - 8.0, ry + 8.0, sub_w + 4.0, 14.0).unwrap(),
          row.sub,
          9.5,
          theme.dim,
        )
        items.push((row.idx, item))
      } else {
        push_quad(
          @primitives.Rect::new(panel_x + 8.0, ry - 3.0, panel_w - 16.0, 1.0).unwrap(),
          theme.border,
        )
        if pt_in(item, hp0) {
          push_quad(item, theme.msg_ai_bg)
        }
        emit_text(
          @primitives.Rect::new(item.left() + 10.0, ry + 6.0, iw - 20.0, 18.0).unwrap(),
          row.label,
          SMALL_SIZE,
          if pt_in(item, hp0) { theme.header } else { theme.fg },
        )
        model_manage_rect = item
      }
      ry = ry + rh
    }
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
    let panel_w = (state.width - 64.0).clamp(min=640.0, max=760.0)
    let nav_w = 170.0
    // --- DSH 风格：左侧分区导航 + 右侧内容区，高度按分区内容自适应 ---
    let themes0 = desktop_themes()
    let chip_w0 = 92.0
    let chip_gap0 = 8.0
    let cw0 = panel_w - nav_w - 48.0
    let per_row = ((cw0 + chip_gap0) / (chip_w0 + chip_gap0)).to_int().clamp(min=1, max=10)
    let theme_rows0 = (themes0.length() + per_row - 1) / per_row
    let danger_rows0 = (sd.dangerous.length() + 2).clamp(min=1, max=8)
    let form_open0 = sd.edit_idx >= 0 || sd.form_new
    let visible_models0 = sd.models.length().clamp(min=1, max=6)
    let visible_plugins0 = ctx.plugins.val.length().clamp(min=1, max=6)
    let section_h = match sd.section {
      0 =>
        20.0 +
        theme_rows0.to_double() * 36.0 + 8.0 +
        (16.0 + 16.0 + 36.0 + 12.0) + // 工作目录
        (16.0 + 16.0 + 36.0 + 12.0) + // 全局端点
        (16.0 + 16.0 + 36.0 + 12.0) + // 全局 Key
        26.0 // 危险操作说明
      1 =>
        if form_open0 {
          // 表单模式：列表让位给完整表单，避免列表 + 表单把底栏顶掉。
          if sd.form_new {
            494.0
          } else {
            402.0
          }
        } else {
          36.0 + visible_models0.to_double() * 58.0 + 24.0
        }
      3 =>
        30.0 + 42.0 + visible_plugins0.to_double() * 56.0 + 52.0
      4 => 26.0 + 2.0 * 52.0 + 82.0
      _ => 20.0 + danger_rows0.to_double() * 36.0 + 60.0
    }
    let content_h = 78.0 + section_h + (56.0 + 10.0)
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
    // 打开配置文件按钮（系统默认编辑器）
    let openfile_rect = @primitives.Rect::new(px + panel_w - 200.0, py + 14.0, 140.0, 30.0).unwrap()
    let of_hover = pt_in(openfile_rect, hp0)
    push_quad(openfile_rect, if of_hover { theme.border } else { theme.msg_user_bg })
    emit_text(
      @primitives.Rect::new(openfile_rect.left() + 14.0, py + 20.0, 120.0, 18.0).unwrap(),
      "打开配置文件",
      11.0,
      if of_hover { theme.header } else { theme.fg },
    )
    push_quad(
      @primitives.Rect::new(px + 1.0, py + 62.0, panel_w - 2.0, 1.0).unwrap(),
      theme.border,
    )
    // ---- 左侧分区导航（DSH 风格）----
    let nav_rects : Array[(Int, @primitives.Rect)] = []
    let nav_labels : Array[String] = ["通用", "模型", "权限", "插件", "协作"]
    let mut ny = py + 78.0
    for ni, label in nav_labels {
      let nr = @primitives.Rect::new(px + 8.0, ny, nav_w - 24.0, 36.0).unwrap()
      let active = sd.section == ni
      let nh = pt_in(nr, hp0)
      if active {
        push_quad(nr, theme.accent)
        emit_text(
          @primitives.Rect::new(nr.left() + 14.0, ny + 9.0, nav_w - 52.0, 18.0).unwrap(),
          label,
          SMALL_SIZE,
          desktop_c(255, 255, 255),
        )
      } else {
        if nh {
          push_quad(nr, theme.msg_user_bg)
        }
        emit_text(
          @primitives.Rect::new(nr.left() + 14.0, ny + 9.0, nav_w - 52.0, 18.0).unwrap(),
          label,
          SMALL_SIZE,
          if nh { theme.header } else { theme.fg },
        )
      }
      nav_rects.push((ni, nr))
      ny += 36.0
    }
    push_quad(
      @primitives.Rect::new(px + nav_w, py + 70.0, 1.0, panel_h - 70.0).unwrap(),
      theme.border,
    )
    let inner_l = px + nav_w + 20.0
    let inner_w = panel_w - nav_w - 48.0
    let mut cy = py + 78.0
    let field_rects : Array[(Int, @primitives.Rect)] = []
    let theme_rects : Array[(Int, @primitives.Rect)] = []
    let model_rects : Array[(Int, @primitives.Rect)] = []
    let model_del_rects : Array[(Int, @primitives.Rect)] = []
    let card_edit_rects : Array[(Int, @primitives.Rect)] = []
    // 分区切换时清除上一帧的临时命中区，避免悬停在已隐藏控件上。
    ctx.layout.val = {
      ..ctx.layout.val,
      settings_preset_rects: [],
      settings_list_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
      settings_toggle_rects: [],
      settings_plugin_toggle_rects: [],
      settings_plugin_reload_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
      settings_plugin_open_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
      settings_plugin_sample_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
      settings_mode_toggle_rects: [],
    }
    let mut add_rect = @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap()
    let mut es_rect = @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap()
    let mut ec_rect = @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap()
    if sd.section == 0 {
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
    field_rects.push((0, base_rect))
    render_input_field(
      base_rect,
      sd.base_url,
      sd.base_url,
      sd.field_caret,
      sd.field_anchor,
      sd.field == 0,
      "https://api.z.ai/api/coding/paas/v4",
      SMALL_SIZE,
    )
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
      "留空将回退到环境变量（全局默认对话使用）",
      10.0,
      theme.dim,
    )
    let key_rect = @primitives.Rect::new(inner_l, cy + 34.0, inner_w, 34.0).unwrap()
    field_rects.push((1, key_rect))
    let key_display = if sd.field == 1 { sd.api_key } else { desktop_mask_key(sd.api_key) }
    render_input_field(
      key_rect,
      key_display,
      sd.api_key,
      sd.field_caret,
      sd.field_anchor,
      sd.field == 1,
      "（未设置，将回退到环境变量）",
      SMALL_SIZE,
    )
    cy = cy + 34.0 + 36.0 + 12.0
    // --- 工作目录（代理工具执行命令与读写文件的位置）---
    emit_text(
      @primitives.Rect::new(inner_l, cy, inner_w, 16.0).unwrap(),
      "工作目录",
      12.0,
      theme.dim,
    )
    emit_text(
      @primitives.Rect::new(inner_l, cy + 17.0, inner_w, 14.0).unwrap(),
      "代理执行命令与读写文件的位置 · Enter 应用",
      10.0,
      theme.dim,
    )
    let wd_rect = @primitives.Rect::new(inner_l, cy + 34.0, inner_w, 34.0).unwrap()
    field_rects.push((3, wd_rect))
    render_input_field(
      wd_rect,
      sd.workdir,
      sd.workdir,
      sd.field_caret,
      sd.field_anchor,
      sd.field == 3,
      "（当前目录）",
      SMALL_SIZE,
    )
    cy = cy + 34.0 + 36.0 + 12.0
    // --- 危险操作说明 ---
    emit_text(
      @primitives.Rect::new(inner_l, cy, inner_w, 18.0).unwrap(),
      "危险命令与写入操作默认执行前需确认，可在「权限」分区调整。",
      10.0,
      theme.dim,
    )
    }
    if sd.section == 1 {
    let form_open = sd.edit_idx >= 0 || sd.form_new
    if form_open {
      // ---- 添加 / 编辑表单：独立页面，避免与列表、底栏互相遮挡 ----
      let title = if sd.form_new { "添加提供商" } else { "编辑提供商" }
      emit_text(
        @primitives.Rect::new(inner_l, cy, inner_w, 20.0).unwrap(),
        title,
        14.0,
        theme.fg,
      )
      cy += 24.0
      emit_text(
        @primitives.Rect::new(inner_l, cy, inner_w, 16.0).unwrap(),
        if sd.form_new {
          "选择预设后填写模型 ID 与 Key；留空的字段会回落到全局配置。"
        } else {
          "修改后会立即更新列表，保存设置后写入 mooncoder-ui.json。"
        },
        10.5,
        theme.dim,
      )
      cy += 22.0
      if sd.form_new {
        emit_text(
          @primitives.Rect::new(inner_l, cy, inner_w, 14.0).unwrap(),
          "快捷填入提供商预设",
          10.0,
          theme.dim,
        )
        cy += 16.0
        let presets = desktop_provider_presets()
        let pchip_w = 92.0
        let pchip_gap = 8.0
        let pper_row = ((inner_w + pchip_gap) / (pchip_w + pchip_gap)).to_int().clamp(min=1, max=8)
        let presets_rects : Array[(Int, @primitives.Rect)] = []
        let mut pcol = 0
        let mut prow = 0
        for pi, preset in presets {
          let (pname, pbase) = preset
          let px = inner_l + pcol.to_double() * (pchip_w + pchip_gap)
          let py = cy + prow.to_double() * 34.0
          let pr = @primitives.Rect::new(px, py, pchip_w, 28.0).unwrap()
          let psel = sd.edit_provider == pname
          let ph = pt_in(pr, hp0)
          push_quad(
            pr,
            if psel { theme.accent } else if ph { theme.border } else { theme.input_box },
          )
          emit_text(
            @primitives.Rect::new(px + 10.0, py + 5.0, pchip_w - 14.0, 18.0).unwrap(),
            pname,
            10.5,
            if psel { desktop_c(255, 255, 255) } else if ph { theme.header } else { theme.fg },
          )
          presets_rects.push((pi, pr))
          pcol += 1
          if pcol >= pper_row {
            pcol = 0
            prow += 1
          }
          let _ = pbase
        }
        let preset_rows = (presets.length() + pper_row - 1) / pper_row
        cy += preset_rows.to_double() * 34.0 + 8.0
        let l0 = ctx.layout.val
        ctx.layout.val = { ..l0, settings_preset_rects: presets_rects }
      }
      // 表单字段：提供商 / 显示名 / 模型 ID / API 地址 / API Key
      let edit_fields : Array[(Int, String, String)] = [
        (14, "提供商名称", sd.edit_provider),
        (10, "显示名（下拉里展示的名字）", sd.edit_name),
        (11, "模型 ID（请求体里的 model）", sd.edit_model),
        (12, "API 地址 base_url", sd.edit_base),
        (13, "API Key（留空 = 免 token 直连，不发送 Authorization）", sd.edit_key),
      ]
      for ef in edit_fields {
        let (fidx, flabel, fval) = ef
        emit_text(
          @primitives.Rect::new(inner_l, cy, inner_w, 14.0).unwrap(),
          flabel,
          10.0,
          theme.dim,
        )
        let fr = @primitives.Rect::new(inner_l, cy + 17.0, inner_w, 30.0).unwrap()
        field_rects.push((fidx, fr))
        let fshow = if fidx == 13 && sd.field != fidx { desktop_mask_key(fval) } else { fval }
        let placeholder = match fidx {
          14 => "例如 Z.ai / DeepSeek / 自定义"
          10 => "例如 智谱-快速版"
          11 => "例如 glm-5.3-flash"
          12 => "例如 https://api.z.ai/api/coding/paas/v4"
          _ => "例如 sk-…"
        }
        render_input_field(
          fr,
          fshow,
          fval,
          sd.field_caret,
          sd.field_anchor,
          sd.field == fidx,
          placeholder,
          SMALL_SIZE,
        )
        cy += 58.0
      }
      emit_text(
        @primitives.Rect::new(inner_l, cy, inner_w, 18.0).unwrap(),
        "兼容 OpenAI Chat Completions 的端点均可直接使用；Key 只保存在本机配置文件。",
        10.0,
        theme.dim,
      )
      cy += 22.0
      let es_w = 128.0
      let ec_w = 92.0
      es_rect = @primitives.Rect::new(inner_l + inner_w - es_w, cy, es_w, 34.0).unwrap()
      ec_rect = @primitives.Rect::new(inner_l + inner_w - es_w - 10.0 - ec_w, cy, ec_w, 34.0).unwrap()
      push_quad(
        ec_rect,
        if pt_in(ec_rect, hp0) { theme.border } else { theme.msg_user_bg },
      )
      emit_text(
        @primitives.Rect::new(ec_rect.left() + 24.0, cy + 8.0, ec_w - 28.0, 18.0).unwrap(),
        "取消",
        SMALL_SIZE,
        theme.fg,
      )
      push_quad(
        es_rect,
        if pt_in(es_rect, hp0) { theme.header } else { theme.accent },
      )
      emit_text(
        @primitives.Rect::new(es_rect.left() + 22.0, cy + 8.0, es_w - 32.0, 18.0).unwrap(),
        if sd.form_new { "添加到列表" } else { "保存修改" },
        SMALL_SIZE,
        desktop_c(255, 255, 255),
      )
      cy += 44.0
    } else {
      // ---- 提供商 / 模型卡片列表 ----
      let configured_count = Ref(0)
      let inherited_count = Ref(0)
      for m in sd.models {
        if desktop_model_field(m, "api_key") != "" {
          configured_count.val = configured_count.val + 1
        } else if ctx.ui.val.api_key != "" || ctx.fallback_key != "" {
          inherited_count.val = inherited_count.val + 1
        }
      }
      emit_text(
        @primitives.Rect::new(inner_l, cy, inner_w - 140.0, 18.0).unwrap(),
        "模型与提供商 · \{sd.models.length()} 个模型",
        12.0,
        theme.fg,
      )
      emit_text(
        @primitives.Rect::new(inner_l, cy + 19.0, inner_w - 140.0, 16.0).unwrap(),
        "\{configured_count.val} 个使用独立 Key · \{inherited_count.val} 个跟随全局 Key · 点击卡片切换当前模型",
        10.0,
        theme.dim,
      )
      let add_w = 116.0
      add_rect = @primitives.Rect::new(inner_l + inner_w - add_w, cy + 2.0, add_w, 30.0).unwrap()
      let add_hover = pt_in(add_rect, hp0)
      push_quad(
        add_rect,
        if add_hover { theme.header } else { theme.accent },
      )
      emit_text(
        @primitives.Rect::new(add_rect.left() + 18.0, cy + 9.0, add_w - 24.0, 18.0).unwrap(),
        "＋ 添加提供商",
        11.0,
        desktop_c(255, 255, 255),
      )
      cy += 36.0
      let max_visible = 6
      let total_models = sd.models.length()
      let start = sd.list_scroll.clamp(min=0, max=(total_models - 1).clamp(min=0, max=10000))
      let end = (start + max_visible).clamp(min=0, max=total_models)
      let list_top = cy
      for mi in start..<end {
        let m = sd.models[mi]
        let m_name = desktop_model_display(m)
        let m_base = desktop_model_field(m, "base_url")
        let m_key = desktop_model_field(m, "api_key")
        let m_model = desktop_model_field(m, "model")
        let provider = desktop_model_provider(m)
        let inherited = m_key == "" && (ctx.ui.val.api_key != "" || ctx.fallback_key != "")
        let status_txt = if m_key != "" { "已配置 Key" } else if inherited { "跟随全局 Key" } else { "未配置 Key" }
        let status_col = if m_key != "" {
          desktop_c(22, 163, 74)
        } else if inherited {
          theme.sys
        } else {
          desktop_c(220, 38, 38)
        }
        let r = @primitives.Rect::new(inner_l, cy, inner_w, 54.0).unwrap()
        let edit_r = @primitives.Rect::new(inner_l + inner_w - 108.0, cy + 15.0, 48.0, 24.0).unwrap()
        let del_r = @primitives.Rect::new(inner_l + inner_w - 54.0, cy + 15.0, 48.0, 24.0).unwrap()
        let selected = m_name == sd.model
        let hovered = pt_in(r, hp0)
        push_quad(
          r,
          if selected { theme.msg_ai_bg } else if hovered { theme.msg_user_bg } else { theme.input_box },
        )
        push_quad(
          @primitives.Rect::new(r.left(), r.top(), 3.0, 54.0).unwrap(),
          if selected { theme.accent } else { theme.border },
        )
        // provider initial tile
        let tile = @primitives.Rect::new(r.left() + 12.0, cy + 12.0, 30.0, 30.0).unwrap()
        push_quad(tile, if selected { theme.accent } else { theme.panel })
        let initial = if provider != "" {
          @mooncoder.js_substr(provider, 0, 1)
        } else {
          "M"
        }
        emit_text(
          @primitives.Rect::new(tile.left() + 9.0, cy + 18.0, 18.0, 18.0).unwrap(),
          initial,
          13.0,
          if selected { desktop_c(255, 255, 255) } else { theme.header },
        )
        emit_text(
          @primitives.Rect::new(r.left() + 52.0, cy + 6.0, 220.0, 14.0).unwrap(),
          provider,
          10.0,
          if selected { theme.header } else { theme.dim },
        )
        emit_text(
          @primitives.Rect::new(r.left() + 52.0, cy + 21.0, inner_w - 280.0, 18.0).unwrap(),
          m_name,
          SMALL_SIZE,
          if selected { theme.header } else { theme.fg },
        )
        let sub = if m_model != "" && m_model != m_name {
          m_model + "  ·  " + (if m_base == "" { "全局端点" } else { m_base })
        } else if m_base != "" {
          m_base
        } else {
          "使用全局端点"
        }
        emit_text(
          @primitives.Rect::new(r.left() + 52.0, cy + 39.0, inner_w - 280.0, 12.0).unwrap(),
          sub,
          9.5,
          theme.dim,
        )
        push_quad(
          @primitives.Rect::new(r.left() + inner_w - 220.0, cy + 8.0, 6.0, 6.0).unwrap(),
          status_col,
        )
        emit_text(
          @primitives.Rect::new(r.left() + inner_w - 210.0, cy + 4.0, 100.0, 14.0).unwrap(),
          status_txt,
          9.5,
          status_col,
        )
        if selected {
          emit_text(
            @primitives.Rect::new(r.left() + inner_w - 220.0, cy + 32.0, 100.0, 14.0).unwrap(),
            "● 当前使用",
            9.5,
            theme.accent,
          )
        }
        let eh = pt_in(edit_r, hp0)
        push_quad(edit_r, if eh { theme.header } else { theme.border })
        emit_text(
          @primitives.Rect::new(edit_r.left() + 8.0, cy + 20.0, 40.0, 16.0).unwrap(),
          "编辑",
          11.0,
          if eh { desktop_c(255, 255, 255) } else { theme.fg },
        )
        let dh = pt_in(del_r, hp0)
        push_quad(del_r, if dh { theme.danger } else { theme.border })
        emit_text(
          @primitives.Rect::new(del_r.left() + 8.0, cy + 20.0, 40.0, 16.0).unwrap(),
          "删除",
          11.0,
          if dh { desktop_c(255, 255, 255) } else { theme.danger },
        )
        model_rects.push((mi, r))
        card_edit_rects.push((mi, edit_r))
        model_del_rects.push((mi, del_r))
        cy += 58.0
      }
      let list_rect = @primitives.Rect::new(inner_l, list_top, inner_w, (cy - list_top).clamp(min=0.0, max=100000.0)).unwrap()
      if total_models > max_visible {
        emit_text(
          @primitives.Rect::new(inner_l, cy + 4.0, inner_w, 18.0).unwrap(),
          "滚轮查看更多 · \{start + 1}–\{end} / \{total_models}",
          10.0,
          theme.dim,
        )
        cy += 24.0
      } else {
        emit_text(
          @primitives.Rect::new(inner_l, cy + 4.0, inner_w, 18.0).unwrap(),
          "提示：编辑里可以改 Key / 端点；删除后不会影响其他条目。",
          10.0,
          theme.dim,
        )
        cy += 24.0
      }
      let l1 = ctx.layout.val
      ctx.layout.val = { ..l1, settings_list_rect: list_rect }
    }
    }
    // ---- 权限分区（危险工具确认开关）----
    if sd.section == 2 {
      emit_text(
        @primitives.Rect::new(inner_l, cy, inner_w, 16.0).unwrap(),
        "危险操作确认",
        12.0,
        theme.dim,
      )
      emit_text(
        @primitives.Rect::new(inner_l, cy + 17.0, inner_w, 14.0).unwrap(),
        "开启后，下列工具执行前会弹窗确认（可永久放行单个会话）。",
        10.0,
        theme.dim,
      )
      cy += 34.0
      let toggle_tools : Array[String] = ["run_command", "write_file"]
      let toggle_labels : Array[String] = ["执行命令 (run_command)", "写入文件 (write_file)"]
      let toggle_rects : Array[(String, @primitives.Rect)] = []
      for ti, t in toggle_tools {
        let tr = @primitives.Rect::new(inner_l, cy, inner_w, 36.0).unwrap()
        let th = pt_in(tr, hp0)
        let mut on = false
        for d in sd.dangerous {
          if d == t {
            on = true
          }
        }
        if th {
          push_quad(tr, theme.msg_user_bg)
        }
        emit_text(
          @primitives.Rect::new(inner_l + 10.0, cy + 9.0, inner_w - 120.0, 18.0).unwrap(),
          toggle_labels[ti],
          SMALL_SIZE,
          theme.fg,
        )
        // 开关（36x18 圆角矩形模拟）
        let sw = @primitives.Rect::new(inner_l + inner_w - 56.0, cy + 9.0, 36.0, 18.0).unwrap()
        push_quad(sw, if on { theme.accent } else { theme.border })
        push_quad(
          @primitives.Rect::new(
            if on { sw.left() + 19.0 } else { sw.left() + 2.0 },
            cy + 11.0,
            14.0,
            14.0,
          ).unwrap(),
          desktop_c(255, 255, 255),
        )
        emit_text(
          @primitives.Rect::new(sw.left() - 60.0, cy + 9.0, 56.0, 18.0).unwrap(),
          if on { "需确认" } else { "免确认" },
          10.0,
          if on { theme.sys } else { theme.dim },
        )
        toggle_rects.push((t, tr))
        cy += 36.0
      }
      ctx.layout.val = {
        ..ctx.layout.val,
        settings_toggle_rects: toggle_rects,
      }
    }
    // ---- 插件分区 ----
    if sd.section == 3 {
      let base = desktop_plugin_base(ctx)
      emit_text(
        @primitives.Rect::new(inner_l, cy, inner_w, 20.0).unwrap(),
        "插件",
        12.0,
        theme.dim,
      )
      emit_text(
        @primitives.Rect::new(inner_l, cy + 19.0, inner_w, 14.0).unwrap(),
        "在 \{base}\\plugins 放置 plugin.json 即可接入自定义工具（保存后生效）",
        10.0,
        theme.dim,
      )
      cy += 42.0
      let bw = 100.0
      let reload_r = @primitives.Rect::new(inner_l, cy, bw, 30.0).unwrap()
      let open_r = @primitives.Rect::new(inner_l + bw + 8.0, cy, bw, 30.0).unwrap()
      let sample_r = @primitives.Rect::new(inner_l + (bw + 8.0) * 2.0, cy, bw, 30.0).unwrap()
      for item in [(reload_r, "重新扫描"), (open_r, "打开目录"), (sample_r, "创建示例")] {
        let (r, label) = item
        let h = pt_in(r, hp0)
        push_quad(r, if h { theme.header } else { theme.msg_user_bg })
        emit_text(
          @primitives.Rect::new(r.left() + 16.0, cy + 7.0, bw - 20.0, 18.0).unwrap(),
          label,
          10.5,
          if h { desktop_c(255, 255, 255) } else { theme.fg },
        )
      }
      cy += 40.0
      let plugin_toggle_rects : Array[(Int, @primitives.Rect)] = []
      let plugins = ctx.plugins.val
      let plugin_list_top = cy
      if plugins.length() == 0 {
        let r = @primitives.Rect::new(inner_l, cy, inner_w, 46.0).unwrap()
        push_quad(r, theme.input_box)
        emit_text(
          @primitives.Rect::new(inner_l + 12.0, cy + 8.0, inner_w - 24.0, 16.0).unwrap(),
          "尚未发现插件。点「创建示例」生成 plugins\\hello，或参考 plugins\\README.md。",
          10.5,
          theme.dim,
        )
        emit_text(
          @primitives.Rect::new(inner_l + 12.0, cy + 26.0, inner_w - 24.0, 14.0).unwrap(),
          "插件工具会以 plugin_<插件>_<工具> 的名字提供给模型。",
          9.5,
          theme.dim,
        )
        cy += 56.0
      } else {
        let max_visible = 6
        let total = plugins.length()
        let start = sd.list_scroll.clamp(min=0, max=(total - 1).clamp(min=0, max=10000))
        let end = (start + max_visible).clamp(min=0, max=total)
        for pi in start..<end {
          let p = plugins[pi]
          let on = p.enabled() && !@plugin.is_disabled(sd.plugin_disabled, p.name())
          let r = @primitives.Rect::new(inner_l, cy, inner_w, 52.0).unwrap()
          let h = pt_in(r, hp0)
          push_quad(r, if h { theme.msg_user_bg } else { theme.input_box })
          push_quad(
            @primitives.Rect::new(r.left(), r.top(), 3.0, 52.0).unwrap(),
            if on { theme.accent } else { theme.border },
          )
          emit_text(
            @primitives.Rect::new(inner_l + 12.0, cy + 6.0, inner_w - 120.0, 16.0).unwrap(),
            p.name() + "  v" + p.version(),
            11.0,
            if on { theme.fg } else { theme.dim },
          )
          let tnames = StringBuilder()
          let ptools = p.tools()
          for ti, t in ptools {
            if ti > 0 {
              tnames.write_string(", ")
            }
            if ti >= 3 {
              tnames.write_string("…")
              break
            }
            tnames.write_string(t.name())
          }
          let sub = if p.description() != "" {
            p.description() + " · " + ptools.length().to_string() + " 个工具"
          } else {
            ptools.length().to_string() + " 个工具 · " + tnames.to_string()
          }
          emit_text(
            @primitives.Rect::new(inner_l + 12.0, cy + 24.0, inner_w - 130.0, 14.0).unwrap(),
            sub,
            9.5,
            theme.dim,
          )
          emit_text(
            @primitives.Rect::new(inner_l + 12.0, cy + 38.0, inner_w - 130.0, 12.0).unwrap(),
            tnames.to_string(),
            9.0,
            theme.dim,
          )
          emit_text(
            @primitives.Rect::new(inner_l + inner_w - 118.0, cy + 18.0, 52.0, 16.0).unwrap(),
            if on { "已启用" } else { "已禁用" },
            10.0,
            if on { theme.sys } else { theme.dim },
          )
          let sw = @primitives.Rect::new(inner_l + inner_w - 58.0, cy + 18.0, 36.0, 18.0).unwrap()
          push_quad(sw, if on { theme.accent } else { theme.border })
          push_quad(
            @primitives.Rect::new(
              if on { sw.left() + 19.0 } else { sw.left() + 2.0 },
              cy + 20.0,
              14.0,
              14.0,
            ).unwrap(),
            desktop_c(255, 255, 255),
          )
          plugin_toggle_rects.push((pi, r))
          cy += 56.0
        }
        if total > max_visible {
          emit_text(
            @primitives.Rect::new(inner_l, cy + 2.0, inner_w, 16.0).unwrap(),
            "滚轮查看更多 · \{start + 1}–\{end} / \{total}",
            9.5,
            theme.dim,
          )
          cy += 20.0
        }
      }
      ctx.layout.val = {
        ..ctx.layout.val,
        settings_plugin_toggle_rects: plugin_toggle_rects,
        settings_plugin_reload_rect: reload_r,
        settings_plugin_open_rect: open_r,
        settings_plugin_sample_rect: sample_r,
        settings_list_rect: @primitives.Rect::new(
          inner_l,
          plugin_list_top,
          inner_w,
          (cy - plugin_list_top).clamp(min=0.0, max=100000.0),
        ).unwrap(),
      }
    }
    // ---- 协作分区 ----
    if sd.section == 4 {
      emit_text(
        @primitives.Rect::new(inner_l, cy, inner_w, 20.0).unwrap(),
        "多 Agent 协同",
        12.0,
        theme.dim,
      )
      emit_text(
        @primitives.Rect::new(inner_l, cy + 19.0, inner_w, 14.0).unwrap(),
        "规划 → 执行 → 验证/修复 → 审查；各角色使用独立系统提示，共享目标与阶段输出。",
        10.0,
        theme.dim,
      )
      cy += 30.0
      let mode_rects : Array[(String, @primitives.Rect)] = []
      let modes : Array[(String, String, Bool, String)] = [
        ("multi_agent", "多 Agent 协同", sd.multi_agent, "输入框提交走完整流水线"),
        ("auto_verify", "自动测试验证", sd.auto_verify, "运行项目构建/测试，失败回灌修复"),
      ]
      for m in modes {
        let (key, label, on, desc) = m
        let r = @primitives.Rect::new(inner_l, cy, inner_w, 48.0).unwrap()
        let h = pt_in(r, hp0)
        if h {
          push_quad(r, theme.msg_user_bg)
        }
        emit_text(
          @primitives.Rect::new(inner_l + 8.0, cy + 6.0, inner_w - 100.0, 16.0).unwrap(),
          label,
          11.0,
          theme.fg,
        )
        emit_text(
          @primitives.Rect::new(inner_l + 8.0, cy + 24.0, inner_w - 100.0, 14.0).unwrap(),
          desc,
          9.5,
          theme.dim,
        )
        let sw = @primitives.Rect::new(inner_l + inner_w - 56.0, cy + 15.0, 36.0, 18.0).unwrap()
        push_quad(sw, if on { theme.accent } else { theme.border })
        push_quad(
          @primitives.Rect::new(
            if on { sw.left() + 19.0 } else { sw.left() + 2.0 },
            cy + 17.0,
            14.0,
            14.0,
          ).unwrap(),
          desktop_c(255, 255, 255),
        )
        mode_rects.push((key, r))
        cy += 52.0
      }
      emit_text(
        @primitives.Rect::new(inner_l, cy + 4.0, inner_w, 16.0).unwrap(),
        "提示：/verify 可单独对当前工作目录运行构建与测试；/collab on|off 快速切换协同模式。",
        9.5,
        theme.dim,
      )
      cy += 26.0
      ctx.layout.val = {
        ..ctx.layout.val,
        settings_mode_toggle_rects: mode_rects,
      }
    }
    // ---- 共享 footer（固定 panel 底部）----
    let footer_y = py + panel_h - 56.0
    push_quad(
      @primitives.Rect::new(px + 1.0, footer_y - 10.0, panel_w - 2.0, 1.0).unwrap(),
      theme.border,
    )
    let notice_text = if sd.notice != "" {
      sd.notice
    } else if form_open0 {
      "Enter 保存表单 · Esc 返回列表 · Ctrl+S 保存并关闭"
    } else {
      "Enter 保存设置 · Ctrl+S 保存 · Esc 取消"
    }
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
      settings_openfile_rect: openfile_rect,
      settings_nav_rects: nav_rects,
      settings_card_edit_rects: card_edit_rects,
      settings_edit_save_rect: es_rect,
      settings_edit_cancel_rect: ec_rect,
      settings_field_rects: field_rects,
      settings_theme_rects: theme_rects,
      settings_model_rects: model_rects,
      settings_model_del_rects: model_del_rects,
      settings_add_rect: add_rect,
      settings_save_rect: save_rect,
      settings_cancel_rect: cancel_rect,
    }
  }
  // ---- 删除生成中会话确认对话框（模态）----
  if ctx.delete_gen_pending.val >= 0 {
    let overlay_c = @primitives.Color::rgba(0, 0, 0, 150).unwrap()
    let did0 = next_id
    next_id += 1UL
    match
      @scene.SceneItem::quad(
        did0,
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
      @primitives.Rect::new(px + 24.0, py + 18.0, panel_w - 48.0, 24.0).unwrap(),
      "删除确认",
      17.0,
      theme.danger,
    )
    emit_text(
      @primitives.Rect::new(px + 24.0, py + 56.0, panel_w - 48.0, LINE_HEIGHT).unwrap(),
      "会话正在生成，删除将停止该任务。",
      FONT_SIZE,
      theme.fg,
    )
    emit_text(
      @primitives.Rect::new(px + 24.0, py + 82.0, panel_w - 48.0, LINE_HEIGHT).unwrap(),
      "已收到的内容不会保留。",
      SMALL_SIZE,
      theme.dim,
    )
    let send_white = desktop_c(255, 255, 255)
    let bw = 160.0
    let bh = 36.0
    let by = py + panel_h - bh - 20.0
    let stop_r = @primitives.Rect::new(px + 32.0, by, bw, bh).unwrap()
    let cancel_r = @primitives.Rect::new(px + panel_w - bw - 32.0, by, bw, bh).unwrap()
    push_quad(stop_r, if pt_in(stop_r, hp0) { theme.header } else { theme.danger })
    emit_text(
      @primitives.Rect::new(stop_r.left() + 14.0, by + 8.0, bw - 20.0, 20.0).unwrap(),
      "停止并删除",
      SMALL_SIZE,
      send_white,
    )
    push_quad(cancel_r, if pt_in(cancel_r, hp0) { theme.accent } else { theme.border })
    push_quad(
      @primitives.Rect::new(cancel_r.left() + 1.0, by + 1.0, bw - 2.0, bh - 2.0).unwrap(),
      theme.bg,
    )
    emit_text(
      @primitives.Rect::new(cancel_r.left() + 34.0, by + 8.0, bw - 40.0, 20.0).unwrap(),
      "取消",
      SMALL_SIZE,
      theme.fg,
    )
    let ldg = ctx.layout.val
    ctx.layout.val = {
      ..ldg,
      delgen_stop_rect: stop_r,
      delgen_cancel_rect: cancel_r,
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
      (26.0 + 10.0 * LINE_HEIGHT + 14.0) +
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
      "/verify         运行构建与测试",
      "/plugins        查看已接入插件",
      "/collab on|off  切换多 Agent 协同",
      "/agents         查看协作角色",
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
  // ---- 自动化任务弹窗（侧栏菜单「⏱ 自动化任务」）----
  if ctx.tasks_open.val {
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
    let panel_w = (state.width - 40.0).clamp(min=520.0, max=980.0)
    let panel_h = (state.height - 40.0).clamp(min=480.0, max=780.0)
    let px = ((state.width - panel_w) * 0.5).clamp(min=0.0, max=100000.0)
    let py = ((state.height - panel_h) * 0.5).clamp(min=0.0, max=100000.0)
    push_quad(@primitives.Rect::new(px - 1.0, py - 1.0, panel_w + 2.0, panel_h + 2.0).unwrap(), theme.border)
    push_quad(@primitives.Rect::new(px, py, panel_w, panel_h).unwrap(), theme.bg)
    // 表单未展开时列表占满整宽；展开时右列让位（列表收窄）
    let has_draft = ctx.tasks_draft.val is Some(_)
    let lw = if has_draft {
      (panel_w * 0.54).clamp(min=300.0, max=560.0)
    } else {
      panel_w
    }
    let left_l = px + 24.0
    let left_w = lw - 48.0
    let blink_on = ((@mooncoder.js_now_ms() / 500.0) % 2.0) < 1.0
    // ===== 左列：任务列表 =====
    emit_text(
      @primitives.Rect::new(left_l, py + 20.0, 200.0, 26.0).unwrap(),
      "自动化任务",
      17.0,
      theme.header,
    )
    let new_rect = @primitives.Rect::new(px + lw - 140.0, py + 16.0, 100.0, 32.0).unwrap()
    push_quad(new_rect, if pt_in(new_rect, hp0) { theme.fg } else { theme.header })
    emit_text(
      @primitives.Rect::new(new_rect.left() + 16.0, py + 23.0, 84.0, 18.0).unwrap(),
      "＋ 新建",
      SMALL_SIZE,
      desktop_c(255, 255, 255),
    )
    // 弹窗右上角 ✕：关闭自动化任务窗口
    let pclose_rect = @primitives.Rect::new(px + lw - 34.0, py + 16.0, 26.0, 26.0).unwrap()
    emit_text(
      @primitives.Rect::new(pclose_rect.left() + 6.0, py + 18.0, 16.0, 20.0).unwrap(),
      "✕",
      13.0,
      if pt_in(pclose_rect, hp0) { theme.header } else { theme.dim },
    )
    // 状态页签
    let tab_rects : Array[(Int, @primitives.Rect)] = []
    let mut tx = left_l
    let tab_y = py + 60.0
    for tabi in [0, 1, 2, 3] {
      let label = desktop_tasks_tab_label(tabi)
      let tw = desktop_text_width(label, SMALL_SIZE) + 24.0
      let tr = @primitives.Rect::new(tx, tab_y, tw, 26.0).unwrap()
      if ctx.tasks_tab.val == tabi {
        push_quad(tr, theme.msg_user_bg)
      }
      emit_text(
        @primitives.Rect::new(tx + 12.0, tab_y + 5.0, tw - 16.0, 18.0).unwrap(),
        label,
        SMALL_SIZE,
        if ctx.tasks_tab.val == tabi { theme.header } else { theme.dim },
      )
      tab_rects.push((tabi, tr))
      tx += tw + 6.0
    }
    // 搜索框
    let search_r = @primitives.Rect::new(left_l, py + 94.0, left_w, 30.0).unwrap()
    push_quad(
      @primitives.Rect::new(search_r.left() - 1.0, search_r.top() - 1.0, search_r.size().width() + 2.0, search_r.size().height() + 2.0).unwrap(),
      if ctx.tasks_search_focus.val { theme.accent } else { theme.border },
    )
    push_quad(search_r, theme.panel)
    let q = ctx.tasks_query.val
    emit_text(
      @primitives.Rect::new(search_r.left() + 10.0, search_r.top() + 7.0, left_w - 20.0, 18.0).unwrap(),
      if q == "" { "搜索自动化任务" } else { q },
      SMALL_SIZE,
      if q == "" { theme.dim } else { theme.fg },
    )
    if ctx.tasks_search_focus.val && blink_on {
      push_quad(
        @primitives.Rect::new(search_r.left() + 10.0 + desktop_measured_prefix_width(q, desktop_char_count(q), SMALL_SIZE), search_r.top() + 7.0, 1.5, 18.0).unwrap(),
        theme.fg,
      )
    }
    // 任务列表
    let list_top = py + 134.0
    let list_bottom = py + panel_h - 16.0
    let list_h = (list_bottom - list_top).clamp(min=40.0, max=100000.0)
    let vis_idx = desktop_tasks_visible(ctx)
    let item_rects : Array[(Int, @primitives.Rect)] = []
    let del_rects : Array[(Int, @primitives.Rect)] = []
    let toggle_rects : Array[(Int, @primitives.Rect)] = []
    if vis_idx.length() > 0 {
      let item_h = 78.0
      let max_scroll = (vis_idx.length() - (list_h / item_h).to_int()).clamp(min=0, max=10000)
      let start = ctx.tasks_scroll.val.clamp(min=0, max=max_scroll)
      let mut cy = list_top
      for k in start..<vis_idx.length() {
        let ti = vis_idx[k]
        let t = ctx.tasks.val[ti]
        if cy + item_h > list_bottom {
          break
        }
        let r = @primitives.Rect::new(left_l, cy, left_w, item_h - 6.0).unwrap()
        push_quad(@primitives.Rect::new(r.left() - 1.0, r.top() - 1.0, r.size().width() + 2.0, r.size().height() + 2.0).unwrap(), theme.border)
        push_quad(r, theme.panel)
        emit_text(
          @primitives.Rect::new(r.left() + 12.0, cy + 8.0, left_w - 130.0, 18.0).unwrap(),
          t.name,
          SMALL_SIZE,
          theme.header,
        )
        let meta = "\{desktop_tasks_repeat_label(t.repeat_idx)} · \{t.date} \{t.time} · \{desktop_tasks_status_label(t.status)}"
        emit_text(
          @primitives.Rect::new(r.left() + 12.0, cy + 30.0, left_w - 130.0, 16.0).unwrap(),
          meta,
          11.0,
          theme.dim,
        )
        let snippet = if t.content.length() > 46 {
          @mooncoder.js_substr(t.content, 0, 46) + "…"
        } else {
          t.content
        }
        emit_text(
          @primitives.Rect::new(r.left() + 12.0, cy + 48.0, left_w - 130.0, 16.0).unwrap(),
          snippet,
          11.0,
          theme.dim,
        )
        let tog_label = if t.status == 0 { "暂停" } else if t.status == 1 { "开启" } else { "已结束" }
        let tog_r = @primitives.Rect::new(r.left() + r.size().width() - 100.0, cy + 10.0, 44.0, 24.0).unwrap()
        if t.status != 2 {
          push_quad(tog_r, if pt_in(tog_r, hp0) { theme.border } else { theme.msg_user_bg })
          emit_text(
            @primitives.Rect::new(tog_r.left() + 6.0, cy + 15.0, 34.0, 16.0).unwrap(),
            tog_label,
            11.0,
            theme.fg,
          )
          toggle_rects.push((ti, tog_r))
        } else {
          emit_text(
            @primitives.Rect::new(tog_r.left() + 2.0, cy + 15.0, 48.0, 16.0).unwrap(),
            "已结束",
            11.0,
            theme.dim,
          )
        }
        let del_r = @primitives.Rect::new(r.left() + r.size().width() - 44.0, cy + 10.0, 24.0, 24.0).unwrap()
        emit_text(
          @primitives.Rect::new(del_r.left() + 6.0, cy + 13.0, 14.0, 18.0).unwrap(),
          "✕",
          12.0,
          if pt_in(del_r, hp0) { theme.danger } else { theme.dim },
        )
        del_rects.push((ti, del_r))
        item_rects.push((ti, r))
        cy += item_h
      }
    } else {
      let label = if ctx.tasks_tab.val == 0 {
        "没有已开启的自动化任务"
      } else {
        "暂无自动化任务"
      }
      emit_text(
        @primitives.Rect::new(left_l, list_top + list_h * 0.32, left_w, 20.0).unwrap(),
        label,
        SMALL_SIZE,
        theme.dim,
      )
      let btn = @primitives.Rect::new(
        left_l + (left_w - 128.0) * 0.5,
        list_top + list_h * 0.32 + 34.0,
        128.0,
        32.0,
      ).unwrap()
      push_quad(@primitives.Rect::new(btn.left() - 1.0, btn.top() - 1.0, 130.0, 34.0).unwrap(), theme.border)
      push_quad(btn, if pt_in(btn, hp0) { theme.border } else { theme.panel })
      emit_text(
        @primitives.Rect::new(btn.left() + 18.0, btn.top() + 7.0, 100.0, 18.0).unwrap(),
        "新建自动化任务",
        SMALL_SIZE,
        theme.fg,
      )
      let lh2 = ctx.layout.val
      ctx.layout.val = { ..lh2, tasks_empty_new_rect: btn }
    }
    // ===== 右列：手动创建表单（新建/编辑时才展开）=====
    if ctx.tasks_draft.val is Some(d) {
      push_quad(
        @primitives.Rect::new(px + lw, py + 1.0, 1.0, panel_h - 2.0).unwrap(),
        theme.border,
      )
      let rx = px + lw + 24.0
      let rw = panel_w - lw - 48.0
      emit_text(
        @primitives.Rect::new(rx, py + 18.0, rw - 40.0, 24.0).unwrap(),
        if d.edit_id >= 0 { "编辑任务" } else { "手动创建" },
        15.0,
        theme.header,
      )
      let field_rects : Array[(Int, @primitives.Rect)] = []
      let mut fy = py + 56.0
      // 名称
      emit_text(
        @primitives.Rect::new(rx, fy, rw, 18.0).unwrap(),
        "自动化任务名称",
        SMALL_SIZE,
        theme.header,
      )
      fy += 24.0
      let name_r = @primitives.Rect::new(rx, fy, rw, 34.0).unwrap()
      push_quad(@primitives.Rect::new(name_r.left() - 1.0, name_r.top() - 1.0, name_r.size().width() + 2.0, name_r.size().height() + 2.0).unwrap(), if d.field == 0 { theme.accent } else { theme.border })
      push_quad(name_r, theme.panel)
      // 选区先画（在文字之下，不遮挡文字，同设置窗口）
      if d.field == 0 {
        let (a, b) = desktop_tasks_sel_range(d)
        if a != b {
          let x1 = name_r.left() + 10.0 + desktop_measured_prefix_width(d.name, a, SMALL_SIZE)
          let x2 = name_r.left() + 10.0 + desktop_measured_prefix_width(d.name, b, SMALL_SIZE)
          push_quad(
            @primitives.Rect::new(x1, name_r.top() + 8.0, (x2 - x1).clamp(min=1.0, max=100000.0), 18.0).unwrap(),
            theme.selection,
          )
        }
      }
      let name_show = if d.name == "" { "例如：每日阅读摘要" } else { d.name }
      emit_text(
        @primitives.Rect::new(name_r.left() + 10.0, fy + 8.0, rw - 20.0, 18.0).unwrap(),
        name_show,
        SMALL_SIZE,
        if d.name == "" { theme.dim } else { theme.fg },
      )
      // 光标画在文字之上
      if d.field == 0 && blink_on {
        let (cpx, cpy) = desktop_tasks_caret_xy(d.name, d.field_caret, name_r)
        push_quad(@primitives.Rect::new(cpx, cpy, 1.5, 18.0).unwrap(), theme.fg)
      }
      field_rects.push((0, name_r))
      fy += 46.0
      // 内容
      emit_text(
        @primitives.Rect::new(rx, fy, rw, 18.0).unwrap(),
        "自动化任务内容",
        SMALL_SIZE,
        theme.header,
      )
      fy += 24.0
      let content_h = 96.0
      let content_r = @primitives.Rect::new(rx, fy, rw, content_h).unwrap()
      push_quad(@primitives.Rect::new(content_r.left() - 1.0, content_r.top() - 1.0, content_r.size().width() + 2.0, content_r.size().height() + 2.0).unwrap(), if d.field == 1 { theme.accent } else { theme.border })
      push_quad(content_r, theme.panel)
      // 选区先画（在文字之下，不遮挡文字，同设置窗口）
      if d.field == 1 {
        let (a, b) = desktop_tasks_sel_range(d)
        if a != b {
          let (x1, y1) = desktop_tasks_caret_xy(d.content, a, content_r)
          let (x2, y2) = desktop_tasks_caret_xy(d.content, b, content_r)
          if y1 == y2 {
            push_quad(
              @primitives.Rect::new(x1, y1, (x2 - x1).clamp(min=1.0, max=100000.0), 18.0).unwrap(),
              theme.selection,
            )
          } else {
            // 跨行选区：起点行尾 → 中间整行 → 终点行首
            let row_h = LINE_HEIGHT
            let y_mid_top = y1 + row_h
            if y2 > y_mid_top {
              push_quad(
                @primitives.Rect::new(content_r.left() + 10.0, y_mid_top, rw - 20.0, y2 - y_mid_top).unwrap(),
                theme.selection,
              )
            }
            push_quad(
              @primitives.Rect::new(x1, y1, content_r.left() + rw - 10.0 - x1, 18.0).unwrap(),
              theme.selection,
            )
            push_quad(
              @primitives.Rect::new(content_r.left() + 10.0, y2, (x2 - content_r.left() - 10.0).clamp(min=1.0, max=100000.0), 18.0).unwrap(),
              theme.selection,
            )
          }
        }
      }
      if d.content == "" {
        emit_text(
          @primitives.Rect::new(content_r.left() + 10.0, fy + 10.0, rw - 20.0, 18.0).unwrap(),
          "说明任务内容和预期结果",
          SMALL_SIZE,
          theme.dim,
        )
        emit_text(
          @primitives.Rect::new(content_r.left() + 10.0, fy + 32.0, rw - 20.0, 18.0).unwrap(),
          "例如：汇总阅读清单中的新文章，并附原文链接",
          SMALL_SIZE,
          theme.dim,
        )
      } else {
        let lines = desktop_tasks_lines(d.content)
        let mut ly = fy + 8.0
        for ln in lines {
          if ly > fy + content_h - LINE_HEIGHT {
            break
          }
          emit_text(
            @primitives.Rect::new(content_r.left() + 10.0, ly, rw - 20.0, LINE_HEIGHT).unwrap(),
            ln,
            SMALL_SIZE,
            theme.fg,
          )
          ly += LINE_HEIGHT
        }
      }
      // 光标画在文字之上
      if d.field == 1 && blink_on {
        let (cpx, cpy) = desktop_tasks_caret_xy(d.content, d.field_caret, content_r)
        push_quad(@primitives.Rect::new(cpx, cpy, 1.5, 18.0).unwrap(), theme.fg)
      }
      field_rects.push((1, content_r))
      fy += content_h + 16.0
      // 执行位置 / 关联工作区卡片
      let card_r = @primitives.Rect::new(rx, fy, rw, 84.0).unwrap()
      push_quad(@primitives.Rect::new(card_r.left() - 1.0, card_r.top() - 1.0, card_r.size().width() + 2.0, card_r.size().height() + 2.0).unwrap(), theme.border)
      push_quad(card_r, theme.panel)
      let ws_label = if d.ws_idx == 0 {
        "默认工作区"
      } else {
        desktop_basename(ctx.workspace_path.val)
      }
      let rows : Array[(String, String, Bool)] = [
        ("执行位置", desktop_tasks_exec_label(d.exec_idx), true),
        ("关联工作区", ws_label, true),
      ]
      let mut ry = fy + 8.0
      for row in rows {
        let (label, value, arrow) = row
        emit_text(
          @primitives.Rect::new(rx + 14.0, ry + 12.0, rw * 0.4, 18.0).unwrap(),
          label,
          SMALL_SIZE,
          theme.header,
        )
        emit_text(
          @primitives.Rect::new(rx + rw * 0.4, ry + 12.0, rw * 0.5, 18.0).unwrap(),
          value,
          SMALL_SIZE,
          theme.fg,
        )
        if arrow {
          emit_text(
            @primitives.Rect::new(rx + rw - 34.0, ry + 12.0, 20.0, 18.0).unwrap(),
            "▾",
            11.0,
            theme.dim,
          )
        }
        ry += 42.0
      }
      let loc_r = @primitives.Rect::new(rx, fy, rw, 42.0).unwrap()
      let ws_r = @primitives.Rect::new(rx, fy + 42.0, rw, 42.0).unwrap()
      push_quad(@primitives.Rect::new(rx + 1.0, fy + 41.0, rw - 2.0, 1.0).unwrap(), theme.border)
      fy += 84.0 + 16.0
      // 运行时间
      emit_text(
        @primitives.Rect::new(rx, fy, rw, 18.0).unwrap(),
        "运行时间",
        SMALL_SIZE,
        theme.header,
      )
      fy += 24.0
      let tz_label = desktop_tasks_tz_label(d.tz_idx)
      let time_rows : Array[(String, String, Int)] = [
        ("重复", desktop_tasks_repeat_label(d.repeat_idx), -1),
        ("日期", d.date, 2),
        ("时间", d.time, 3),
        ("时区", tz_label, -1),
      ]
      let card_h = 4.0 * 42.0
      let tcard = @primitives.Rect::new(rx, fy, rw, card_h).unwrap()
      push_quad(@primitives.Rect::new(tcard.left() - 1.0, tcard.top() - 1.0, tcard.size().width() + 2.0, tcard.size().height() + 2.0).unwrap(), theme.border)
      push_quad(tcard, theme.panel)
      let repeat_r = @primitives.Rect::new(rx, fy, rw, 42.0).unwrap()
      let mut tz_rect = @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap()
      let mut ty = fy
      for row in time_rows {
        let (label, value, fidx) = row
        let row_r = @primitives.Rect::new(rx, ty, rw, 42.0).unwrap()
        let focused = fidx >= 0 && d.field == fidx
        let caret_r = @primitives.Rect::new(rx + rw * 0.3 - 10.0, ty, rw, 42.0).unwrap()
        if focused {
          push_quad(@primitives.Rect::new(rx + 1.0, ty + 1.0, rw - 2.0, 40.0).unwrap(), theme.selection)
          // 选区先画（在文字之下，不遮挡文字）
          let (a, b) = desktop_tasks_sel_range(d)
          if a != b {
            let (x1, y1) = desktop_tasks_caret_xy(value, a, caret_r)
            let (x2, _y2) = desktop_tasks_caret_xy(value, b, caret_r)
            push_quad(
              @primitives.Rect::new(x1, y1, (x2 - x1).clamp(min=1.0, max=100000.0), 18.0).unwrap(),
              theme.selection,
            )
          }
        }
        emit_text(
          @primitives.Rect::new(rx + 14.0, ty + 12.0, rw * 0.25, 18.0).unwrap(),
          label,
          SMALL_SIZE,
          theme.header,
        )
        emit_text(
          @primitives.Rect::new(rx + rw * 0.3, ty + 12.0, rw * 0.55, 18.0).unwrap(),
          value,
          SMALL_SIZE,
          if value == "" { theme.dim } else { theme.fg },
        )
        if fidx != -1 || label == "重复" || label == "时区" {
          emit_text(
            @primitives.Rect::new(rx + rw - 34.0, ty + 12.0, 20.0, 18.0).unwrap(),
            "▾",
            11.0,
            theme.dim,
          )
        }
        if focused && blink_on {
          let (cpx, cpy) = desktop_tasks_caret_xy(value, d.field_caret, caret_r)
          push_quad(@primitives.Rect::new(cpx, cpy, 1.5, 18.0).unwrap(), theme.fg)
        }
        if fidx >= 0 {
          field_rects.push((fidx, @primitives.Rect::new(rx + rw * 0.3 - 10.0, ty, rw, 42.0).unwrap()))
        }
        if label == "时区" {
          tz_rect = row_r
        }
        if ty > fy {
          push_quad(@primitives.Rect::new(rx + 1.0, ty - 1.0, rw - 2.0, 1.0).unwrap(), theme.border)
        }
        ty += 42.0
      }
      let date_r = @primitives.Rect::new(rx, fy + 42.0, rw, 42.0).unwrap()
      let time_r = @primitives.Rect::new(rx, fy + 84.0, rw, 42.0).unwrap()
      fy += card_h + 16.0
      // 校验提示（创建/保存失败原因）
      if ctx.tasks_notice.val != "" {
        emit_text(
          @primitives.Rect::new(rx, fy, rw, 18.0).unwrap(),
          ctx.tasks_notice.val,
          SMALL_SIZE,
          theme.danger,
        )
      }
      // 下拉选项面板（最后绘制保证置顶；点外部由点击处理收起）
      if ctx.tasks_dd.val >= 0 {
        let anchor = match ctx.tasks_dd.val {
          0 => loc_r
          1 => ws_r
          2 => repeat_r
          _ => tz_rect
        }
        let sel_idx = match ctx.tasks_dd.val {
          0 => d.exec_idx
          1 => d.ws_idx
          2 => d.repeat_idx
          _ => d.tz_idx
        }
        let options : Array[String] = match ctx.tasks_dd.val {
          0 => ["新建会话并复用", "新建会话"]
          1 => ["默认工作区", desktop_basename(ctx.workspace_path.val)]
          2 => ["仅一次", "每天", "每周"]
          _ => [
            "UTC+08:00 · 中国标准时间",
            "UTC+09:00 · 日本标准时间",
            "UTC+00:00 · 格林尼治标准时间",
            "UTC-05:00 · 美国东部时间",
          ]
        }
        let row_h = 34.0
        let dd_h = options.length().to_double() * row_h
        let mut dd_y = anchor.bottom() + 2.0
        if dd_y + dd_h > py + panel_h - 12.0 {
          dd_y = (anchor.top() - dd_h - 2.0).clamp(min=py + 40.0, max=100000.0)
        }
        let dd_r = @primitives.Rect::new(rx, dd_y, rw, dd_h).unwrap()
        push_quad(@primitives.Rect::new(dd_r.left() - 1.0, dd_r.top() - 1.0, dd_r.size().width() + 2.0, dd_r.size().height() + 2.0).unwrap(), theme.border)
        push_quad(dd_r, theme.panel)
        let dd_items : Array[(Int, @primitives.Rect)] = []
        let mut dy = dd_y
        for oi in 0..<options.length() {
          let ir = @primitives.Rect::new(rx + 1.0, dy, rw - 2.0, row_h).unwrap()
          if oi == sel_idx {
            push_quad(ir, theme.msg_user_bg)
          } else if pt_in(ir, hp0) {
            push_quad(ir, theme.msg_ai_bg)
          }
          emit_text(
            @primitives.Rect::new(rx + 14.0, dy + 8.0, rw - 28.0, 18.0).unwrap(),
            options[oi],
            SMALL_SIZE,
            if oi == sel_idx { theme.header } else { theme.fg },
          )
          dd_items.push((oi, ir))
          dy += row_h
        }
        let lh5 = ctx.layout.val
        ctx.layout.val = {
          ..lh5,
          tasks_dd_rect: dd_r,
          tasks_dd_item_rects: dd_items,
        }
      } else {
        let lh5 = ctx.layout.val
        ctx.layout.val = {
          ..lh5,
          tasks_dd_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
          tasks_dd_item_rects: [],
        }
      }
      // footer：放弃 / 创建
      let foot_y = py + panel_h - 52.0
      push_quad(@primitives.Rect::new(rx, foot_y - 10.0, panel_w - lw - 26.0, 1.0).unwrap(), theme.border)
      let create_r = @primitives.Rect::new(px + panel_w - 24.0 - 96.0, foot_y + 2.0, 96.0, 34.0).unwrap()
      let cancel_r = @primitives.Rect::new(create_r.left() - 90.0, foot_y + 2.0, 80.0, 34.0).unwrap()
      emit_text(
        @primitives.Rect::new(cancel_r.left() + 26.0, foot_y + 9.0, 40.0, 18.0).unwrap(),
        "放弃",
        SMALL_SIZE,
        if pt_in(cancel_r, hp0) { theme.header } else { theme.dim },
      )
      push_quad(
        create_r,
        if pt_in(create_r, hp0) { theme.header } else { theme.accent },
      )
      emit_text(
        @primitives.Rect::new(create_r.left() + 32.0, foot_y + 9.0, 56.0, 18.0).unwrap(),
        if d.edit_id >= 0 { "保存" } else { "创建" },
        SMALL_SIZE,
        desktop_c(255, 255, 255),
      )
      let lh3 = ctx.layout.val
      ctx.layout.val = {
        ..lh3,
        tasks_cancel_rect: cancel_r,
        tasks_create_rect: create_r,
        tasks_loc_rect: loc_r,
        tasks_ws_rect: ws_r,
        tasks_repeat_rect: repeat_r,
        tasks_tz_rect: tz_rect,
        tasks_field_rects: field_rects,
        tasks_date_rect: date_r,
        tasks_time_rect: time_r,
      }
    } else {
      let lh3 = ctx.layout.val
      ctx.layout.val = {
        ..lh3,
        tasks_field_rects: [],
        tasks_loc_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
        tasks_ws_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
        tasks_repeat_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
        tasks_tz_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
        tasks_date_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
        tasks_time_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
        tasks_create_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
        tasks_cancel_rect: @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap(),
      }
    }
    let lh4 = ctx.layout.val
    ctx.layout.val = {
      ..lh4,
      tasks_panel_rect: @primitives.Rect::new(px, py, panel_w, panel_h).unwrap(),
      tasks_panel_close_rect: pclose_rect,
      tasks_tab_rects: tab_rects,
      tasks_search_rect: search_r,
      tasks_new_rect: new_rect,
      tasks_item_rects: item_rects,
      tasks_del_rects: del_rects,
      tasks_toggle_rects: toggle_rects,
      tasks_list_rect: @primitives.Rect::new(left_l, list_top, left_w, list_h).unwrap(),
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
        // 每次 present 失败都记录（Bug B：黑色矩形渲染损坏的现场证据）
        @mooncoder.log_append("present 错误: code=\{e.code().label()} poll=\{ctx.poll_count.val}")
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
  ctx.last_session_save.val = @mooncoder.js_now_ms()
  desktop_save_sessions(st.sessions, st.active_session)
}

///|
/// H3: 流式期间的节流持久化（距上次落盘 >3s 才写盘），不只 on_done。
fn desktop_persist_sessions_throttled(ctx : DesktopCtx) -> Unit {
  let now = @mooncoder.js_now_ms()
  if now - ctx.last_session_save.val > 3000.0 {
    desktop_persist_sessions(ctx)
  }
}

///|
/// Toolbar "新建会话": title + keep the current session, open a fresh one.
fn desktop_new_session(ctx : DesktopCtx) -> Unit {
  let st0 = ctx.state.val
  if st0.sessions[st0.active_session].agent_name == "" {
    st0.sessions[st0.active_session].title = desktop_session_title(st0.msgs)
  }
  st0.sessions.push(desktop_session_new("新会话", 0, "", ctx.workspace_path.val))
  let idx = st0.sessions.length() - 1
  ctx.state.val = {
    ..st0,
    msgs: st0.sessions[idx].msgs,
    active_session: idx,
    busy: false,
    busy_started: 0.0,
    scroll: 0,
    sidebar_search_focus: false,
    sel_msg_a: -1,
    sel_msg_b: -1,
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
  // 后台生成模型：切走生成中的会话 → 任务继续在后台写回原会话
  let old_gen = desktop_session_generating(st0, st0.active_session)
  if st0.sessions[st0.active_session].agent_name == "" {
    st0.sessions[st0.active_session].title = desktop_session_title(st0.msgs)
  }
  ctx.state.val = {
    ..st0,
    msgs: st0.sessions[idx].msgs,
    active_session: idx,
    busy: desktop_session_generating(st0, idx),
    busy_started: if desktop_session_generating(st0, idx) { st0.busy_started } else { 0.0 },
    scroll: 0,
    sidebar_search_focus: false,
    sel_msg_a: -1,
    sel_msg_b: -1,
  }
  ctx.wrap_cache.val.clear()
  // 工作区跟随会话：切到目标会话时恢复它自己的工作目录。
  desktop_apply_session_workdir(ctx, idx)
  if old_gen && !ctx.desktop_bg_hint_shown.val {
    ctx.desktop_bg_hint_shown.val = true
    desktop_sys_msg(ctx, "任务已转入后台继续生成，可随时切回查看。")
  }
  ctx.dirty.val = true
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
  // 生成中的会话删除 → 确认对话框（停止任务 + 删除）
  if desktop_session_generating(st0, idx) {
    ctx.delete_gen_pending.val = idx
    ctx.dirty.val = true
    return
  }
  // 级联删除：删除主会话时一并删除它的子智能体会话（可多层）。
  let doomed : Array[Int] = [st0.sessions[idx].id]
  let mut grew = true
  while grew {
    grew = false
    for s in st0.sessions {
      if doomed.contains(s.parent) && !doomed.contains(s.id) {
        doomed.push(s.id)
        grew = true
      }
    }
  }
  let active_id = st0.sessions[st0.active_session].id
  let kept : Array[Session] = []
  for _, s in st0.sessions {
    if !doomed.contains(s.id) {
      kept.push(s)
    }
  }
  if kept.length() == 0 {
    kept.push(desktop_session_new("新会话", 0, "", ctx.workspace_path.val))
  }
  let mut new_active = -1
  for i, s in kept {
    if s.id == active_id {
      new_active = i
    }
  }
  if new_active < 0 {
    new_active = if idx < kept.length() { idx } else { kept.length() - 1 }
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
  // busy 反映新激活会话的生成状态
  ctx.state.val = { ..ctx.state.val, busy: desktop_active_generating(ctx.state.val) }
  ctx.wrap_cache.val.clear()
  desktop_persist_sessions(ctx)
  desktop_repaint(ctx)
}

///|
/// Sidebar ↻: reload the session list from disk and keep the first valid
/// active session. Unsaved in-memory drafts are discarded intentionally.
fn desktop_reload_sessions(ctx : DesktopCtx) -> Unit {
  // 后台生成模型：重载会丢弃内存中的会话（含生成中任务的任务状态）
  let (sessions, active) = desktop_load_sessions()
  let safe_active = if active < 0 || active >= sessions.length() { 0 } else { active }
  ctx.state.val = {
    ..ctx.state.val,
    msgs: sessions[safe_active].msgs,
    sessions,
    active_session: safe_active,
    busy: false, // 载入的会话 generating 均为 false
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
    if @mooncoder.js_is_dir(full) {
      dirs.push(t)
      if dirs.length() >= 30 {
        break
      }
    }
  }
  ctx.workspace_dirs.val = dirs
}

///|
/// 把工作区切换为任意绝对路径（目录选择框 / 子目录跳转共用）。
/// 工作区跟随会话：写入当前会话的 workdir 并持久化。
fn desktop_set_workspace(ctx : DesktopCtx, full : String) -> Unit {
  let trimmed = full.trim().to_owned()
  if trimmed == "" {
    return
  }
  if desktop_is_drive_root(trimmed) {
    desktop_sys_msg(ctx, "工作区不能是盘符根目录，请选择具体文件夹。")
    return
  }
  if !@mooncoder.js_is_dir(trimmed) {
    desktop_sys_msg(ctx, "目录不存在: \{trimmed}")
    return
  }
  @mooncoder.set_tool_cwd(trimmed)
  ctx.workspace_path.val = trimmed
  ctx.ui.val = { ..ctx.ui.val, workdir: trimmed }
  desktop_save_ui(ctx.exe_dir, ctx.ui.val)
  let st = ctx.state.val
  if st.active_session >= 0 && st.active_session < st.sessions.length() {
    st.sessions[st.active_session].workdir = trimmed
  }
  // 工作目录变化后，插件发现基准也随之变化
  desktop_reload_plugins(ctx)
  desktop_refresh_workspace(ctx)
  desktop_refresh_ws_dirs(ctx)
  desktop_persist_sessions(ctx)
  desktop_sys_msg(ctx, "工作区已切换为 \{trimmed}")
}

///|
/// 弹出系统目录选择框，可跳到任意父级 / 其他盘；取消则不改变工作区。
fn desktop_pick_workspace(ctx : DesktopCtx) -> Unit {
  let start = if ctx.workspace_path.val == "." { "" } else { ctx.workspace_path.val }
  @mooncoder.log_append("目录选择: 打开，起点=\{start}")
  let picked = @mooncoder.js_pick_folder(start)
  @mooncoder.log_append("目录选择: 结果=\{picked}")
  if picked.trim() == "" {
    return
  }
  desktop_set_workspace(ctx, picked)
  desktop_repaint(ctx)
}

///|
/// Switch the agent working directory (affects run_command / list_dir cwd).
fn desktop_switch_workdir(ctx : DesktopCtx, dir : String) -> Unit {
  let base = ctx.workspace_path.val
  let full = if base == "." { dir } else { base + "\\" + dir }
  desktop_set_workspace(ctx, full)
}

///|
/// 附件类型分类：0=文本 1=图片 2=其它二进制（按扩展名）。
fn desktop_att_kind(path : String) -> Int {
  let lower = desktop_ascii_lower(path)
  let cur = StringBuilder()
  for ch in lower {
    if ch == '.' {
      cur.reset() // 每个点号重置：只保留最后一个点之后的部分
    } else if ch == '\\' || ch == '/' || ch == '\n' {
      cur.reset()
    } else {
      cur.write_char(ch)
    }
  }
  let e = ".\{cur}"
  if e == ".png" || e == ".jpg" || e == ".jpeg" || e == ".gif" ||
    e == ".bmp" || e == ".webp" || e == ".ico" {
    return 1
  }
  if e == ".docx" || e == ".xlsx" || e == ".pptx" {
    return 3
  }
  if e == ".txt" || e == ".md" || e == ".py" || e == ".js" ||
    e == ".ts" || e == ".json" || e == ".c" || e == ".h" ||
    e == ".cpp" || e == ".mbt" || e == ".yaml" || e == ".yml" ||
    e == ".toml" || e == ".html" || e == ".css" || e == ".csv" ||
    e == ".log" || e == ".bat" || e == ".ps1" || e == ".sh" ||
    e == ".moon_pkg" || e == ".mod" {
    return 0
  }
  2
}

///|
/// 附件 chip 前缀（BMP 内字符，emoji 不用——gpui 拒绝非 BMP）。
fn desktop_att_tag(kind : Int) -> String {
  match kind {
    0 => "[T]"
    1 => "[I]"
    3 => "[O]"
    _ => "[B]"
  }
}

///|
/// 文件名（去目录）。
fn desktop_att_name(path : String) -> String {
  let mut cut = -1
  let mut i = 0
  for ch in path {
    if ch == '\\' || ch == '/' {
      cut = i
    }
    i += 1
  }
  if cut >= 0 && cut + 1 < path.length() {
    path.substring(start=cut + 1, end=path.length())
  } else {
    path
  }
}

///|
/// 附件按钮: pick a file and record its path only（不读内容——图片/大文件
/// 同步读取会阻塞主线程导致卡死）。发送时按类型处理。
fn desktop_attach_file(ctx : DesktopCtx) -> Unit {
  let path = desktop_pick_file()
  if path == "" {
    return // cancelled
  }
  let st = ctx.state.val
  let mut exists = false
  for a in st.attachments {
    if a == path {
      exists = true
    }
  }
  if !exists {
    st.attachments.push(path)
    ctx.state.val = { ..st }
  }
  desktop_repaint(ctx)
}

///|
/// 移除指定下标的附件。
fn desktop_remove_attachment(ctx : DesktopCtx, idx : Int) -> Unit {
  let st = ctx.state.val
  if idx < 0 || idx >= st.attachments.length() {
    return
  }
  let kept : Array[String] = []
  for i, a in st.attachments {
    if i != idx {
      kept.push(a)
    }
  }
  ctx.state.val = { ..st, attachments: kept }
  desktop_repaint(ctx)
}

///|
/// 发送前把附件内容拼进 prompt：文本类读内容（100KB 截断），
/// 图片/二进制只给路径（agent 可用工具按需处理）。
///|
/// 文本/二进制附件的 prompt 注入（图片走多模态直发，不在此拼路径引用——
/// 仅留一行提示告知模型图片已随消息提供）。
fn desktop_attachments_prompt(atts : Array[String]) -> String {
  let sb = StringBuilder()
  for a in atts {
    let kind = desktop_att_kind(a)
    let name = desktop_att_name(a)
    if kind == 0 {
      let mut content = @mooncoder.js_read_file(a)
      if content.has_prefix("ERROR") {
        content = "（读取失败）"
      }
      if content.length() > 100000 {
        content = @mooncoder.js_substr(content, 0, 100000) + "\n…（截断）"
      }
      sb.write_string("[附件: \{name}]\n\{content}\n\n")
    } else if kind == 1 {
      sb.write_string("[图片: \{name} 已随消息提供（多模态）]\n\n")
    } else if kind == 3 {
      sb.write_string(
        "[Office 文档: \{a}]（agent 可用 read_office_document 工具读取内容）\n\n",
      )
    } else {
      sb.write_string(
        "[二进制文件: \{a}]（二进制文件，无法直接查看内容；不要读取该文件。如需相关信息请直接询问用户）\n\n",
      )
    }
  }
  sb.to_string()
}

///|
/// 收集图片附件路径（多模态直发；>10MB 拒绝并提示）。
fn desktop_collect_image_paths(
  ctx : DesktopCtx,
  atts : Array[String],
) -> Array[String] {
  let out : Array[String] = []
  for a in atts {
    if desktop_att_kind(a) == 1 {
      let size = @mooncoder.js_path_size(a)
      if size > 10_000_000 {
        desktop_sys_msg(ctx, "图片附件过大（\{size} 字节 >10MB），已跳过: \{a}")
        continue
      }
      out.push(a)
    }
  }
  out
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
/// Ctrl+V: insert clipboard text at the input caret (replacing selection).
fn desktop_paste_clipboard(ctx : DesktopCtx) -> Unit {
  match ctx.host.read_clipboard() {
    Ok(text) =>
      if text != "" {
        if !ctx.state.val.input_focused {
          ctx.state.val = { ..ctx.state.val, input_focused: true }
        }
        desktop_input_insert(ctx, text)
        desktop_repaint(ctx)
      }
    Err(_) => ()
  }
}

///|
/// Copy the input selection (returns false when there is no selection).
fn desktop_input_copy(ctx : DesktopCtx) -> Bool {
  let state = ctx.state.val
  let (a, b) = desktop_input_sel_range(state)
  if a == b {
    return false
  }
  let text = @mooncoder.js_substr(state.input, a, b - a)
  match ctx.host.write_clipboard(text) {
    Ok(_) => true
    Err(_) => false
  }
}

///|
/// Ctrl+X: cut the input selection.
fn desktop_input_cut(ctx : DesktopCtx) -> Bool {
  let state = ctx.state.val
  let (a, b) = desktop_input_sel_range(state)
  if a == b {
    return false
  }
  let text = @mooncoder.js_substr(state.input, a, b - a)
  match ctx.host.write_clipboard(text) {
    Ok(_) => {
      let next = desktop_splice_text(state.input, a, b, "")
      ctx.state.val = { ..state, input: next, input_caret: a, input_anchor: a }
      ctx.dirty.val = true
      true
    }
    Err(_) => false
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
/// 提供商预设：添加表单里点一下即可填好 base_url。
fn desktop_provider_presets() -> Array[(String, String)] {
  [
    ("Z.ai", "https://api.z.ai/api/coding/paas/v4"),
    ("DeepSeek", "https://api.deepseek.com"),
    ("OpenAI", "https://api.openai.com/v1"),
    ("Moonshot", "https://api.moonshot.cn/v1"),
    ("OpenRouter", "https://openrouter.ai/api/v1"),
    ("自定义", ""),
  ]
}

///|
/// 推断条目的提供商名称：显式 provider 字段 > base_url 域名 > 模型 ID 前缀。
fn desktop_model_provider(entry : String) -> String {
  let explicit = desktop_model_field(entry, "provider")
  if explicit != "" {
    return explicit
  }
  let base = desktop_ascii_lower(desktop_model_field(entry, "base_url"))
  let name = desktop_ascii_lower(desktop_model_display(entry))
  let mid = desktop_ascii_lower(desktop_model_field(entry, "model"))
  let hint = name + " " + mid
  if base.contains("z.ai") || base.contains("bigmodel.cn") {
    "Z.ai"
  } else if base.contains("deepseek") {
    "DeepSeek"
  } else if base.contains("openai") {
    "OpenAI"
  } else if base.contains("moonshot") {
    "Moonshot"
  } else if base.contains("openrouter") {
    "OpenRouter"
  } else if base.contains("siliconflow") {
    "SiliconFlow"
  } else if base.contains("localhost") || base.contains("127.0.0.1") {
    "本地模型"
  } else if hint.contains("deepseek") {
    "DeepSeek"
  } else if hint.contains("glm") || hint.contains("zhipu") {
    "Z.ai"
  } else if hint.contains("gpt") || hint.contains("o1") || hint.contains("o3") {
    "OpenAI"
  } else if hint.contains("moonshot") || hint.contains("kimi") {
    "Moonshot"
  } else if hint.contains("claude") {
    "Anthropic"
  } else {
    "自定义提供商"
  }
}

///|
/// 主窗口模型菜单的一行：0 提供商分组标题 / 1 模型 / 2 管理入口。
struct ModelMenuRow {
  kind : Int
  idx : Int
  label : String
  sub : String
  selected : Bool
  configured : Bool
  inherited : Bool
}

///|
/// 按提供商分组生成下拉菜单行，保持模型原有顺序。
fn desktop_model_menu_rows(
  models : Array[String],
  selected : String,
  has_global_key : Bool,
) -> Array[ModelMenuRow] {
  let rows : Array[ModelMenuRow] = []
  let providers : Array[String] = []
  for m in models {
    let p = desktop_model_provider(m)
    let mut seen = false
    for x in providers {
      if x == p {
        seen = true
      }
    }
    if !seen {
      providers.push(p)
    }
  }
  for p in providers {
    let count = Ref(0)
    for m in models {
      if desktop_model_provider(m) == p {
        count.val = count.val + 1
      }
    }
    rows.push(ModelMenuRow::{
      kind: 0,
      idx: -1,
      label: p,
      sub: "\{count.val} 个模型",
      selected: false,
      configured: false,
      inherited: false,
    })
    for i, m in models {
      if desktop_model_provider(m) == p {
        let d = desktop_model_display(m)
        let key = desktop_model_field(m, "api_key")
        let mid = desktop_model_field(m, "model")
        let sub = if mid != "" && mid != d {
          mid
        } else {
          let base = desktop_model_field(m, "base_url")
          if base == "" { "全局端点" } else { base }
        }
        rows.push(ModelMenuRow::{
          kind: 1,
          idx: i,
          label: d,
          sub,
          selected: d == selected,
          configured: key != "",
          inherited: key == "" && has_global_key,
        })
      }
    }
  }
  rows.push(ModelMenuRow::{
    kind: 2,
    idx: -1,
    label: "管理与添加模型…",
    sub: "",
    selected: false,
    configured: false,
    inherited: false,
  })
  rows
}

///|
fn desktop_model_menu_height(rows : Array[ModelMenuRow]) -> Double {
  let mut h = 10.0
  for r in rows {
    h = h + (if r.kind == 0 { 24.0 } else { 30.0 })
  }
  h + 8.0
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
    if desktop_model_display(m) == model {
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
  desktop_open_settings_at(ctx, 0)
}

///|
/// Base directory used for plugin discovery (active working directory).
fn desktop_plugin_base(ctx : DesktopCtx) -> String {
  // 以当前会话的工作区为准（工具 cwd 可能被后台会话临时改回它自己的工作区）。
  let wd = ctx.workspace_path.val
  if wd != "" && wd != "." {
    return wd
  }
  // 未显式切换工作目录（或为 "."）时，用进程 cwd（通常即 exe 所在目录 / dist）。
  let cwd = @mooncoder.js_get_cwd()
  if cwd != "" {
    cwd
  } else {
    ctx.exe_dir
  }
}

/// Rescan plugins from the working directory and the exe directory, then
/// inject enabled plugin tools into the core tool registry.
fn desktop_reload_plugins(ctx : DesktopCtx) -> Unit {
  let base = desktop_plugin_base(ctx)
  let from_cwd = @plugin.discover(base)
  let from_exe = @plugin.discover(ctx.exe_dir)
  let list = @plugin.merge(from_cwd, from_exe)
  ctx.plugins.val = list
  @mooncoder.set_plugin_tools(@plugin.tool_defs(list, ctx.ui.val.plugin_disabled))
  @mooncoder.log_append(
    "插件扫描: base=\{base} cwd=\{@mooncoder.js_get_cwd()} exe=\{ctx.exe_dir} exists=\{@mooncoder.js_path_exists(base + "\\plugins")} count=\{list.length()} tools=\{@plugin.count_tools(list, ctx.ui.val.plugin_disabled)}",
  )
}

/// Toggle a plugin on/off in the settings draft (applied on save).
fn desktop_settings_toggle_plugin(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  if idx < 0 || idx >= ctx.plugins.val.length() {
    return
  }
  let name = ctx.plugins.val[idx].name()
  let next : Array[String] = []
  let mut was_off = false
  for d in sd.plugin_disabled {
    if d == name {
      was_off = true
    } else {
      next.push(d)
    }
  }
  if !was_off {
    next.push(name)
  }
  ctx.settings.val = {
    ..sd,
    plugin_disabled: next,
    notice: if was_off { "已启用插件 \{name}（保存后生效）" } else { "已禁用插件 \{name}（保存后生效）" },
  }
  desktop_repaint(ctx)
}

/// Rescan plugin manifests.
fn desktop_settings_reload_plugins(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  // 先用草稿中的禁用名单计算工具注入，保证提示与开关一致。
  let base = desktop_plugin_base(ctx)
  let list = @plugin.merge(@plugin.discover(base), @plugin.discover(ctx.exe_dir))
  ctx.plugins.val = list
  ctx.settings.val = {
    ..sd,
    list_scroll: 0,
    notice: "已重新扫描：\{list.length()} 个插件 · \{@plugin.count_tools(list, sd.plugin_disabled)} 个工具",
  }
  desktop_repaint(ctx)
}

/// Open (and create if needed) the plugins directory.
fn desktop_settings_open_plugin_dir(ctx : DesktopCtx) -> Unit {
  let dir = desktop_plugin_base(ctx) + "\\plugins"
  @mooncoder.ensure_dir(dir)
  @mooncoder.js_shell_open(dir)
  let sd = ctx.settings.val
  ctx.settings.val = { ..sd, notice: "插件目录：\{dir}" }
  desktop_repaint(ctx)
}

/// Scaffold the sample plugin and rescan.
fn desktop_settings_sample_plugin(ctx : DesktopCtx) -> Unit {
  let notice = @plugin.ensure_sample(desktop_plugin_base(ctx))
  let sd = ctx.settings.val
  let list = @plugin.merge(
    @plugin.discover(desktop_plugin_base(ctx)),
    @plugin.discover(ctx.exe_dir),
  )
  ctx.plugins.val = list
  ctx.settings.val = { ..sd, notice }
  desktop_repaint(ctx)
}

/// Open settings directly at a section (0 通用 / 1 模型 / 2 权限 / 3 插件 / 4 协作).
fn desktop_open_settings_at(ctx : DesktopCtx, section : Int) -> Unit {
  desktop_reload_plugins(ctx)
  let sd = desktop_settings_draft(ctx.ui.val)
  ctx.settings.val = { ..sd, section: section }
  ctx.settings_open.val = true
  ctx.dropdown_open.val = false
  ctx.panel_open.val = 0
  ctx.state.val = { ..ctx.state.val, input_focused: false, sidebar_search_focus: false }
  desktop_repaint(ctx)
}

///|
/// 侧栏菜单：0 插件 / 1 自动化任务 / 2 更多。
fn desktop_sidebar_menu(ctx : DesktopCtx, kind : Int) -> Unit {
  match kind {
    0 => desktop_open_settings_at(ctx, 3)
    1 => desktop_open_tasks(ctx)
    _ => desktop_open_help(ctx)
  }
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
  if save && (ctx.settings.val.edit_idx >= 0 || ctx.settings.val.form_new) {
    // 表单未提交时点「保存设置」：先落库，失败则保持表单并提示。
    if !desktop_settings_save_edit(ctx) {
      return
    }
  }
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
    // 工作目录应用 + 持久化（空 / "." / 盘符根目录 → 回落到 exe 目录，
    // 避免工作区列出整盘根部的系统文件）
    let wd = sd.workdir.trim().to_owned()
    let wd2 = if wd == "" || wd == "." || desktop_is_drive_root(wd) ||
      !@mooncoder.js_path_exists(wd) {
      ctx.exe_dir
    } else {
      wd
    }
    @mooncoder.set_tool_cwd(wd2)
    ctx.workspace_path.val = wd2
    desktop_refresh_workspace(ctx)
    desktop_refresh_ws_dirs(ctx)
    ctx.ui.val = {
      ..ctx.ui.val,
      theme,
      base_url,
      api_key,
      model,
      models,
      workdir: wd2,
      dangerous: desktop_clone_models(sd.dangerous),
      multi_agent: sd.multi_agent,
      auto_verify: sd.auto_verify,
      plugin_disabled: desktop_clone_models(sd.plugin_disabled),
    }
    ctx.state.val = { ..ctx.state.val, theme: desktop_theme_by_name(theme) }
    desktop_save_ui(ctx.exe_dir, ctx.ui.val)
    desktop_reload_plugins(ctx)
    ctx.settings_open.val = false
    ctx.settings.val = { ..sd, field: -1, notice: "" }
    desktop_sys_msg(
      ctx,
      "设置已保存 · 模型 \{model}" +
      (if sd.multi_agent { " · 多 Agent 已开启" } else { "" }) +
      (if sd.auto_verify { " · 自动验证已开启" } else { "" }),
    )
  } else {
    ctx.state.val = { ..ctx.state.val, theme: desktop_theme_by_name(ctx.ui.val.theme) }
    ctx.settings_open.val = false
    ctx.settings.val = { ..ctx.settings.val, field: -1 }
    desktop_repaint(ctx)
  }
}

///|
/// 进入某条模型条目的原位编辑表单。
fn desktop_settings_start_edit(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  if idx < 0 || idx >= sd.models.length() {
    return
  }
  let m = sd.models[idx]
  let base = desktop_model_field(m, "base_url")
  let key = desktop_model_field(m, "api_key")
  let mid = desktop_model_field(m, "model")
  let provider = desktop_model_provider(m)
  let edit_model = if mid != "" { mid } else { m }
  ctx.settings.val = {
    ..sd,
    edit_idx: idx,
    form_new: false,
    edit_provider: provider,
    edit_name: desktop_model_display(m),
    edit_model,
    edit_base: base,
    edit_key: key,
    field: 11,
    field_caret: edit_model.length(),
    field_anchor: edit_model.length(),
    notice: "",
  }
  desktop_repaint(ctx)
}

///|
/// 打开“添加提供商”表单：预填全局端点，字段全部为空，不再要求用户输入 JSON。
fn desktop_settings_start_add(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  let global_base = ctx.ui.val.base_url
  let preset_base = if global_base == "" { DEFAULT_BASE_URL } else { global_base }
  ctx.settings.val = {
    ..sd,
    edit_idx: -1,
    form_new: true,
    edit_provider: desktop_model_provider("{\"base_url\":" + @mooncoder.json_escape(preset_base) + "}"),
    edit_name: "",
    edit_model: "",
    edit_base: preset_base,
    edit_key: "",
    field: 11,
    field_caret: 0,
    field_anchor: 0,
    notice: "选择预设可快速填写 API 地址",
  }
  desktop_repaint(ctx)
}

///|
/// 点击预设：只覆盖提供商与端点，已填写的模型 ID / Key 保留。
fn desktop_settings_apply_preset(ctx : DesktopCtx, idx : Int) -> Unit {
  let presets = desktop_provider_presets()
  if idx < 0 || idx >= presets.length() {
    return
  }
  let (name, base) = presets[idx]
  let sd = ctx.settings.val
  let new_base = if base == "" { sd.edit_base } else { base }
  ctx.settings.val = {
    ..sd,
    edit_provider: name,
    edit_base: new_base,
    notice: "已填入 \{name} 预设",
  }
  desktop_repaint(ctx)
}

///|
/// 保存编辑表单：写回 sd.models[edit_idx] 并更新当前选中名。
fn desktop_settings_save_edit(ctx : DesktopCtx) -> Bool {
  let sd = ctx.settings.val
  let name = sd.edit_name.trim().to_owned()
  let model = sd.edit_model.trim().to_owned()
  let provider = sd.edit_provider.trim().to_owned()
  let base = sd.edit_base.trim().to_owned()
  let key = sd.edit_key.trim().to_owned()
  if model == "" {
    ctx.settings.val = { ..sd, notice: "模型 ID 不能为空" }
    desktop_repaint(ctx)
    return false
  }
  let mut display = if name != "" { name } else { model }
  // 编辑时不允许和其他条目重名；新增时自动追加 #2 后缀，避免保存失败。
  for i, m in sd.models {
    if i != sd.edit_idx && desktop_model_display(m) == display {
      if sd.form_new {
        display = desktop_unique_display(sd.models, display)
      } else {
        ctx.settings.val = { ..sd, notice: "显示名与其他条目重复，请修改" }
        desktop_repaint(ctx)
        return false
      }
    }
  }
  // 组装条目：纯 ID（无任何自定义字段且 name==model）或 JSON 对象
  let entry = if base == "" && key == "" && provider == "" && (name == "" || name == model) {
    model
  } else {
    "{\"name\":" +
    @mooncoder.json_escape(display) +
    ",\"provider\":" +
    @mooncoder.json_escape(provider) +
    ",\"model\":" +
    @mooncoder.json_escape(model) +
    ",\"base_url\":" +
    @mooncoder.json_escape(base) +
    ",\"api_key\":" +
    @mooncoder.json_escape(key) +
    "}"
  }
  let models = desktop_clone_models(sd.models)
  if sd.form_new {
    models.push(entry)
  } else if sd.edit_idx >= 0 && sd.edit_idx < models.length() {
    models[sd.edit_idx] = entry
  }
  let scroll = if sd.form_new {
    (models.length() - 6).clamp(min=0, max=10000)
  } else {
    sd.list_scroll
  }
  // M1: 仅当被编辑条目本来就是当前选中时才更新当前选择，否则保持
  let old_display = if !sd.form_new && sd.edit_idx >= 0 && sd.edit_idx < sd.models.length() {
    desktop_model_display(sd.models[sd.edit_idx])
  } else {
    ""
  }
  let new_selected = if sd.form_new {
    display
  } else if sd.model == old_display {
    display
  } else {
    sd.model
  }
  ctx.settings.val = {
    ..sd,
    models,
    model: new_selected,
    edit_idx: -1,
    form_new: false,
    field: -1,
    list_scroll: scroll,
    notice: if sd.form_new { "已添加模型 \{display}" } else { "已更新模型 \{display}" },
  }
  desktop_repaint(ctx)
  true
}

///|
/// 权限分区：切换危险工具确认开关（写回草稿，保存时持久化）。
fn desktop_settings_toggle_dangerous(ctx : DesktopCtx, tool : String) -> Unit {
  let sd = ctx.settings.val
  let dangerous : Array[String] = []
  let mut was_on = false
  for d in sd.dangerous {
    if d == tool {
      was_on = true
    } else {
      dangerous.push(d)
    }
  }
  if !was_on {
    dangerous.push(tool)
  }
  ctx.settings.val = { ..sd, dangerous, notice: "" }
  desktop_repaint(ctx)
}

/// Toggle a collaboration mode switch in the draft (saved with 设置).
fn desktop_settings_toggle_mode(ctx : DesktopCtx, key : String) -> Unit {
  let sd = ctx.settings.val
  if key == "multi_agent" {
    ctx.settings.val = {
      ..sd,
      multi_agent: !sd.multi_agent,
      notice: if sd.multi_agent { "已关闭多 Agent 协同" } else { "已开启多 Agent 协同（保存后生效）" },
    }
  } else if key == "auto_verify" {
    ctx.settings.val = {
      ..sd,
      auto_verify: !sd.auto_verify,
      notice: if sd.auto_verify { "已关闭自动验证" } else { "已开启自动验证（保存后生效）" },
    }
  }
  desktop_repaint(ctx)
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
  let scroll = sd.list_scroll.clamp(
    min=0,
    max=(models.length() - 6).clamp(min=0, max=10000),
  )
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
/// Current editable value of a settings field ("" for unknown ids).
fn desktop_settings_field_value(sd : SettingsDraft, fidx : Int) -> String {
  match fidx {
    0 => sd.base_url
    1 => sd.api_key
    2 => sd.new_model
    3 => sd.workdir
    10 => sd.edit_name
    11 => sd.edit_model
    12 => sd.edit_base
    13 => sd.edit_key
    14 => sd.edit_provider
    _ => ""
  }
}

///|
/// Return a copy of the draft with one field replaced.
fn desktop_settings_with_field(
  sd : SettingsDraft,
  fidx : Int,
  value : String,
) -> SettingsDraft {
  match fidx {
    0 => { ..sd, base_url: value, notice: "" }
    1 => { ..sd, api_key: value, notice: "" }
    2 => { ..sd, new_model: value, notice: "" }
    3 => { ..sd, workdir: value, notice: "" }
    10 => { ..sd, edit_name: value, notice: "" }
    11 => { ..sd, edit_model: value, notice: "" }
    12 => { ..sd, edit_base: value, notice: "" }
    13 => { ..sd, edit_key: value, notice: "" }
    14 => { ..sd, edit_provider: value, notice: "" }
    _ => sd
  }
}

///|
/// Sorted selection range inside the focused settings field.
fn desktop_settings_sel_range(sd : SettingsDraft) -> (Int, Int) {
  let text = desktop_settings_field_value(sd, sd.field)
  let a = desktop_clamp_index(text, sd.field_anchor)
  let b = desktop_clamp_index(text, sd.field_caret)
  if a <= b {
    (a, b)
  } else {
    (b, a)
  }
}

///|
/// Focus a settings field and place its caret at `caret` (code units).
fn desktop_settings_focus(ctx : DesktopCtx, fidx : Int, caret : Int) -> Unit {
  let sd = ctx.settings.val
  let text = desktop_settings_field_value(sd, fidx)
  let pos = desktop_clamp_index(text, caret)
  ctx.settings.val = { ..sd, field: fidx, field_caret: pos, field_anchor: pos }
  ctx.dirty.val = true
}

///|
/// Insert typed text at the focused settings field caret.
fn desktop_settings_append(ctx : DesktopCtx, text : String) -> Unit {
  let sd = ctx.settings.val
  if text == "" || text == "\r" || sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  let (a, b) = desktop_settings_sel_range(sd)
  let next = desktop_splice_text(value, a, b, text)
  let caret = a + text.length()
  ctx.settings.val = {
    ..desktop_settings_with_field(sd, sd.field, next),
    field_caret: caret,
    field_anchor: caret,
  }
  desktop_repaint(ctx)
}

///|
/// Backspace in the focused settings field.
fn desktop_settings_backspace(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  if sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  let (a, b) = desktop_settings_sel_range(sd)
  if a != b {
    let next = desktop_splice_text(value, a, b, "")
    ctx.settings.val = {
      ..desktop_settings_with_field(sd, sd.field, next),
      field_caret: a,
      field_anchor: a,
    }
  } else if a > 0 {
    let next = desktop_splice_text(value, a - 1, a, "")
    ctx.settings.val = {
      ..desktop_settings_with_field(sd, sd.field, next),
      field_caret: a - 1,
      field_anchor: a - 1,
    }
  }
  desktop_repaint(ctx)
}

///|
/// Delete key in the focused settings field.
fn desktop_settings_delete(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  if sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  let (a, b) = desktop_settings_sel_range(sd)
  if a != b {
    let next = desktop_splice_text(value, a, b, "")
    ctx.settings.val = {
      ..desktop_settings_with_field(sd, sd.field, next),
      field_caret: a,
      field_anchor: a,
    }
  } else if b < value.length() {
    let next = desktop_splice_text(value, b, b + 1, "")
    ctx.settings.val = {
      ..desktop_settings_with_field(sd, sd.field, next),
      field_caret: b,
      field_anchor: b,
    }
  }
  desktop_repaint(ctx)
}

///|
/// Left/right caret movement inside the focused settings field.
fn desktop_settings_move(ctx : DesktopCtx, delta : Int, selecting : Bool) -> Unit {
  let sd = ctx.settings.val
  if sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  let (a, b) = desktop_settings_sel_range(sd)
  let mut caret = desktop_clamp_index(value, sd.field_caret)
  if !selecting && a != b {
    caret = if delta < 0 { a } else { b }
    ctx.settings.val = { ..sd, field_caret: caret, field_anchor: caret }
    ctx.dirty.val = true
    return
  }
  caret = desktop_clamp_index(value, caret + delta)
  let anchor = if selecting { sd.field_anchor } else { caret }
  ctx.settings.val = { ..sd, field_caret: caret, field_anchor: anchor }
  ctx.dirty.val = true
}

///|
/// Home / End inside the focused settings field.
fn desktop_settings_home_end(ctx : DesktopCtx, end : Bool, selecting : Bool) -> Unit {
  let sd = ctx.settings.val
  if sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  let caret = if end { value.length() } else { 0 }
  let anchor = if selecting { sd.field_anchor } else { caret }
  ctx.settings.val = { ..sd, field_caret: caret, field_anchor: anchor }
  ctx.dirty.val = true
}

///|
/// Ctrl+A inside the focused settings field.
fn desktop_settings_select_all(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  if sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  ctx.settings.val = { ..sd, field_anchor: 0, field_caret: value.length() }
  ctx.dirty.val = true
}

///|
/// Ctrl+C inside the focused settings field.
fn desktop_settings_copy(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  if sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  let (a, b) = desktop_settings_sel_range(sd)
  let text = if a != b {
    @mooncoder.js_substr(value, a, b - a)
  } else {
    value // 无选区时复制整个字段
  }
  if text != "" {
    let _ = ctx.host.write_clipboard(text)
  }
}

///|
/// Ctrl+X inside the focused settings field.
fn desktop_settings_cut(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  if sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  let (a, b) = desktop_settings_sel_range(sd)
  if a != b {
    let text = @mooncoder.js_substr(value, a, b - a)
    match ctx.host.write_clipboard(text) {
      Ok(_) => {
        let next = desktop_splice_text(value, a, b, "")
        ctx.settings.val = {
          ..desktop_settings_with_field(sd, sd.field, next),
          field_caret: a,
          field_anchor: a,
        }
        desktop_repaint(ctx)
      }
      Err(_) => ()
    }
  }
}

///|
/// Ctrl+V: paste clipboard text into the focused settings field at the caret.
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
/// 确认删除生成中的会话：立即移除会话；流式任务在下个检查点发现
/// 发起会话已不存在（origin_alive 失败）→ 安全退出（写入自然丢弃）。
fn desktop_confirm_delete_generating(ctx : DesktopCtx) -> Unit {
  let idx = ctx.delete_gen_pending.val
  ctx.delete_gen_pending.val = -1
  let st0 = ctx.state.val
  if idx < 0 || idx >= st0.sessions.length() {
    return
  }
  // 级联删除子智能体会话。
  let doomed : Array[Int] = [st0.sessions[idx].id]
  let mut grew = true
  while grew {
    grew = false
    for s in st0.sessions {
      if doomed.contains(s.parent) && !doomed.contains(s.id) {
        doomed.push(s.id)
        grew = true
      }
    }
  }
  let active_id = st0.sessions[st0.active_session].id
  let kept : Array[Session] = []
  for _, s in st0.sessions {
    if !doomed.contains(s.id) {
      kept.push(s)
    }
  }
  if kept.length() == 0 {
    kept.push(desktop_session_new("新会话", 0, "", ctx.workspace_path.val))
  }
  let mut new_active = -1
  for i, s in kept {
    if s.id == active_id {
      new_active = i
    }
  }
  if new_active < 0 {
    new_active = if idx < kept.length() { idx } else { kept.length() - 1 }
  }
  if new_active < 0 {
    new_active = 0
  }
  ctx.state.val = {
    ..st0,
    msgs: kept[new_active].msgs,
    sessions: kept,
    active_session: new_active,
    busy: false,
    scroll: 0,
    sidebar_search_focus: false,
    sel_msg_a: -1,
    sel_msg_b: -1,
  }
  ctx.wrap_cache.val.clear()
  desktop_persist_sessions(ctx)
  desktop_sys_msg(ctx, "生成任务已停止，会话已删除。")
  desktop_repaint(ctx)
}

///|
/// Mouse click routing while the settings dialog is open.
/// 优先级：编辑表单按钮/输入框 > 卡片按钮 > 导航 > 遮罩。
fn desktop_handle_settings_click(
  ctx : DesktopCtx,
  position : @primitives.Point,
) -> Unit {
  let l = ctx.layout.val
  // 0. 分区导航（低项：切换分区前若有打开的编辑表单，先自动保存再切换）
  for _, (idx, r) in l.settings_nav_rects {
    if pt_in(r, position) {
      if idx != ctx.settings.val.section || ctx.settings.val.edit_idx >= 0 || ctx.settings.val.form_new {
        // 自动保存未落盘的编辑表单（校验失败则停留在当前分区，不静默丢弃）
        if ctx.settings.val.edit_idx >= 0 || ctx.settings.val.form_new {
          if !desktop_settings_save_edit(ctx) {
            desktop_update_cursor(ctx)
            return
          }
        }
        ctx.settings.val = {
          ..ctx.settings.val,
          section: idx,
          edit_idx: -1,
          form_new: false,
          field: -1,
          notice: "",
        }
        ctx.dirty.val = true
      }
      desktop_update_cursor(ctx)
      return
    }
  }
  // 1. 添加 / 编辑表单（打开时吞掉内容区点击）
  if ctx.settings.val.edit_idx >= 0 || ctx.settings.val.form_new {
    if pt_in(l.settings_edit_save_rect, position) {
      let _ = desktop_settings_save_edit(ctx)
      return
    }
    if pt_in(l.settings_edit_cancel_rect, position) {
      let sd = ctx.settings.val
      ctx.settings.val = { ..sd, edit_idx: -1, form_new: false, field: -1, notice: "" }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 底栏按钮在表单模式下也要可用：保存会先提交表单，再关闭并持久化。
    if pt_in(l.settings_save_rect, position) {
      desktop_close_settings(ctx, true)
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.settings_cancel_rect, position) {
      desktop_close_settings(ctx, false)
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.settings_close_rect, position) {
      desktop_close_settings(ctx, false)
      desktop_update_cursor(ctx)
      return
    }
    for _, (pidx, r) in l.settings_preset_rects {
      if pt_in(r, position) {
        desktop_settings_apply_preset(ctx, pidx)
        return
      }
    }
    for _, (fidx, r) in l.settings_field_rects {
      if fidx >= 10 && pt_in(r, position) {
        let text = desktop_settings_field_value(ctx.settings.val, fidx)
        let caret = desktop_measured_index_at_x(text, position.x() - (r.left() + 10.0), SMALL_SIZE)
        desktop_settings_focus(ctx, fidx, caret)
        // 拖选起点：编辑表单字段与通用分区一致，按住拖动扩展选区
        ctx.settings_drag.val = true
        ctx.settings.val = { ..ctx.settings.val, notice: "" }
        desktop_update_cursor(ctx)
        return
      }
    }
    // 表单区域外的点击吞掉（模态编辑）
    ctx.dirty.val = true
    return
  }
  if pt_in(l.settings_close_rect, position) || pt_in(l.settings_cancel_rect, position) {
    desktop_close_settings(ctx, false)
    return
  }
  if pt_in(l.settings_save_rect, position) {
    desktop_close_settings(ctx, true)
    return
  }
  if pt_in(l.settings_openfile_rect, position) {
    @mooncoder.js_shell_open(desktop_ui_config_path(ctx.exe_dir))
    return
  }
  for _, (idx, r) in l.settings_field_rects {
    if pt_in(r, position) {
      let text = desktop_settings_field_value(ctx.settings.val, idx)
      let caret = desktop_measured_index_at_x(text, position.x() - (r.left() + 10.0), SMALL_SIZE)
      desktop_settings_focus(ctx, idx, caret)
      // 拖选起点：按住拖动时以该锚点扩展选区
      ctx.settings_drag.val = true
      ctx.settings.val = { ..ctx.settings.val, notice: "" }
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
  // 2. 模型卡片按钮：编辑 / 删除
  for _, (idx, r) in l.settings_card_edit_rects {
    if pt_in(r, position) {
      desktop_settings_start_edit(ctx, idx)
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
    desktop_settings_start_add(ctx)
    return
  }
  // 3. 权限开关
  for _, (tool, r) in l.settings_toggle_rects {
    if pt_in(r, position) {
      desktop_settings_toggle_dangerous(ctx, tool)
      return
    }
  }
  // 4. 插件分区
  if pt_in(l.settings_plugin_reload_rect, position) {
    desktop_settings_reload_plugins(ctx)
    return
  }
  if pt_in(l.settings_plugin_open_rect, position) {
    desktop_settings_open_plugin_dir(ctx)
    return
  }
  if pt_in(l.settings_plugin_sample_rect, position) {
    desktop_settings_sample_plugin(ctx)
    return
  }
  for _, (idx, r) in l.settings_plugin_toggle_rects {
    if pt_in(r, position) {
      desktop_settings_toggle_plugin(ctx, idx)
      return
    }
  }
  // 5. 协作分区开关
  for _, (key, r) in l.settings_mode_toggle_rects {
    if pt_in(r, position) {
      desktop_settings_toggle_mode(ctx, key)
      return
    }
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
  let sd = ctx.settings.val
  if sd.edit_idx >= 0 || sd.form_new {
    return false
  }
  let count = if sd.section == 1 {
    sd.models.length()
  } else if sd.section == 3 {
    ctx.plugins.val.length()
  } else {
    return false
  }
  let list_rect = ctx.layout.val.settings_list_rect
  let (p, _) = ctx.hover_pos.val
  if !pt_in(list_rect, p) || count <= 6 {
    return false
  }
  let max_scroll = (count - 6).clamp(min=0, max=10000)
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

/// Run project build/test verification in a background task.
fn desktop_start_verify(ctx : DesktopCtx) -> Unit {
  if desktop_active_generating(ctx.state.val) {
    desktop_sys_msg(ctx, "当前会话有任务在运行，等完成后再 /verify。")
    return
  }
  let tg = match ctx.tg {
    Some(t) => t
    None => {
      desktop_sys_msg(ctx, "内部错误：任务组未就绪。")
      return
    }
  }
  // 验证在当前查看会话的工作区执行（工作区跟随会话）。
  let verify_wd = if ctx.workspace_path.val != "" && ctx.workspace_path.val != "." {
    ctx.workspace_path.val
  } else {
    @mooncoder.tool_cwd()
  }
  @mooncoder.set_tool_cwd(verify_wd)
  let plan = @verify.detect_project(verify_wd)
  if !plan.has_steps() {
    desktop_sys_msg(
      ctx,
      "未检测到可识别的项目类型（moon.mod / package.json / Cargo.toml / go.mod / pyproject.toml / CMakeLists.txt 等）。请先切换工作目录。",
    )
    return
  }
  ctx.state.val = {
    ..ctx.state.val,
    busy: true,
    busy_started: @mooncoder.js_now_ms(),
    notice: "",
    scroll: 0,
  }
  ctx.state.val.msgs.push(desktop_msg("ai", "自动验证 · \{plan.kind()}\n"))
  let idx = ctx.state.val.msgs.length() - 1
  ctx.dirty.val = true
  tg.spawn_bg(() => {
    @mooncoder.log_append("verify 开始: \{plan.kind()} @ \{verify_wd}")
    let results = @verify.run_plan(plan, workdir=verify_wd)
    let report = @verify.render(results)
    let ok = @verify.all_ok(results)
    ctx.state.val.msgs[idx].text =
      "自动验证 · \{plan.kind()} · " + (if ok { "通过" } else { "未通过" }) + "\n\n" + report
    ctx.state.val.msgs.push(
      desktop_msg(
        "sys",
        @verify.summary_line(results) + "（可在设置 → 协作 开启自动修复闭环）",
      ),
    )
    @mooncoder.log_append("verify 结束: " + (if ok { "通过" } else { "失败" }))
    ctx.state.val = { ..ctx.state.val, busy: false }
    desktop_persist_sessions(ctx)
    desktop_repaint(ctx)
  })
}

/// One-line / multi-line plugin summary for `/plugins`.
fn desktop_plugins_summary(ctx : DesktopCtx) -> String {
  desktop_reload_plugins(ctx)
  let list = ctx.plugins.val
  if list.length() == 0 {
    return "尚未发现插件。打开「设置 → 插件」可创建示例插件；或把 plugin.json 放到 <工作目录>\\plugins。"
  }
  let buf = StringBuilder()
  buf.write_string("插件 · \{list.length()} 个（工具前缀 plugin_<插件>_<工具>）\n")
  for p in list {
    let on = p.enabled() && !@plugin.is_disabled(ctx.ui.val.plugin_disabled, p.name())
    buf.write_string(
      (if on { "● " } else { "○ " }) + p.name() +
      (if p.version() != "" { " v" + p.version() } else { "" }) +
      " · \{p.tools().length()} 个工具" +
      (if on { "" } else { "（已禁用）" }) + "\n",
    )
    for t in p.tools() {
      buf.write_string("    - " + @plugin.tool_full_name(p.name(), t.name()) + "：")
      buf.write_string(if t.description() == "" { "（无说明）" } else { t.description() })
      buf.write_string("\n")
    }
  }
  buf.to_string()
}

/// `/collab on|off` — toggle multi-agent mode outside the settings dialog.
fn desktop_set_collab(ctx : DesktopCtx, on : Bool) -> Unit {
  ctx.ui.val = { ..ctx.ui.val, multi_agent: on }
  ctx.settings.val = { ..ctx.settings.val, multi_agent: on }
  desktop_save_ui(ctx.exe_dir, ctx.ui.val)
  desktop_sys_msg(
    ctx,
    if on {
      "多 Agent 协同已开启：输入框提交将依次执行 规划 → 执行 → 验证/修复 → 审查。"
    } else {
      "多 Agent 协同已关闭，恢复单 Agent 对话。"
    },
  )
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
    "/compress" => {
      let st = ctx.state.val
      let sid = st.sessions[st.active_session].id
      for s in st.sessions {
        if s.id == sid {
          let keep = 8
          let upto = s.msgs.length() - keep
          if upto > s.compressed_upto {
            let summary = desktop_build_session_summary(s, upto)
            if summary != "" {
              s.summary = summary
              s.compressed_upto = upto
            }
          }
        }
      }
      desktop_persist_sessions(ctx)
      let act = ctx.state.val.sessions[ctx.state.val.active_session]
      if act.summary != "" {
        desktop_sys_msg(
          ctx,
          "已压缩较早的 \{act.compressed_upto} 条消息为摘要（原始记录仍保留，历史请求会带上摘要）。",
        )
      } else {
        desktop_sys_msg(ctx, "消息较少，暂不需要压缩。")
      }
      desktop_repaint(ctx)
    }
    "/settings" => desktop_open_settings(ctx)
    "/verify" => desktop_start_verify(ctx)
    "/plugins" => desktop_sys_msg(ctx, desktop_plugins_summary(ctx))
    "/collab" =>
      if arg == "" {
        desktop_sys_msg(
          ctx,
          "多 Agent 协同：\{if ctx.ui.val.multi_agent { "开启" } else { "关闭" }} · 自动验证：\{if ctx.ui.val.auto_verify { "开启" } else { "关闭" }}。用法：/collab on|off",
        )
      } else {
        let a = desktop_ascii_lower(arg)
        if a == "on" || a == "1" || a == "true" {
          desktop_set_collab(ctx, true)
        } else if a == "off" || a == "0" || a == "false" {
          desktop_set_collab(ctx, false)
        } else {
          desktop_sys_msg(ctx, "用法：/collab on|off")
        }
      }
    "/agents" =>
      desktop_sys_msg(
        ctx,
        "多 Agent 角色：规划者（只读调研 + 计划）→ 执行者（改代码 + 自测）→ 验证者（构建/测试，失败回灌修复）→ 审查者（风险与交付结论）。当前：\{if ctx.ui.val.multi_agent { "开启" } else { "关闭" }}（/collab on 开启，设置 → 协作 可配置自动验证）。",
      )
    _ =>
      desktop_sys_msg(
        ctx,
        "未知命令 \{cmd}。可用：/settings /model /url /key /theme /themes /config /verify /plugins /collab /agents",
      )
  }
  true
}

///|
/// Human-readable sub-agent name for a pipeline stage.
fn desktop_collab_agent_label(stage : String) -> String {
  match stage {
    "规划" => "规划者"
    "执行" => "执行者"
    "验证" => "验证者"
    "修复" => "修复者"
    "审查" => "审查者"
    _ => stage
  }
}

///|
/// Multi-agent submission: planner → executor → verify/fix → reviewer.
/// Each stage streams into its own sub-agent message so the transcript of every
/// sub-agent (text, reasoning, tool calls) stays independently viewable.
async fn desktop_run_multi_agent(
  ctx : DesktopCtx,
  config : @mooncoder.Config,
  prompt : String,
  origin_alive~ : () -> Bool,
  origin_is_active~ : () -> Bool,
  origin_stop~ : () -> Bool,
  origin_msgs : Array[ChatMsg],
  history : Array[@mooncoder.Msg],
  task_session_id : Int,
  task_workdir : String,
) -> Unit {
  let stage_idx = Ref(-1)
  let got_output = Ref(false)
  // 当前阶段对应的子智能体会话（跨会话管理：侧栏可见 / 可打开 / 可续聊）。
  let child_id = Ref(-1)
  let child_msg = Ref(-1)
  // 每个阶段同时写入两条转录：主会话（带子 Agent 标签）与独立子会话。
  let begin_stage = fn(name : String, desc : String) {
    if !origin_alive() {
      return
    }
    if stage_idx.val >= 0 {
      let prev = origin_msgs[stage_idx.val]
      if prev.text == "" && prev.reasoning == "" && prev.tool_log.length() == 0 {
        prev.text = "（本阶段无输出）"
      }
    }
    let label = desktop_collab_agent_label(name)
    let title = if desc == "" { label } else { label + " · " + desc }
    origin_msgs.push(desktop_agent_msg(title, ""))
    stage_idx.val = origin_msgs.length() - 1
    got_output.val = false
    // 为当前阶段准备一个可独立打开的 child session。
    let cid = desktop_ensure_child_session(ctx, task_session_id, label)
    child_id.val = cid
    child_msg.val = -1
    let st = ctx.state.val
    let ci = desktop_session_index(st, cid)
    if ci >= 0 {
      let cs = st.sessions[ci]
      // 其他子会话不再显示生成中
      for s2 in st.sessions {
        if s2.parent == task_session_id && s2.id != cid {
          s2.generating = false
        }
      }
      if cs.msgs.length() == 0 {
        cs.msgs.push(desktop_msg("user", "任务：\{prompt}"))
      }
      cs.msgs.push(desktop_msg("sys", if desc == "" { "—— \{label} ——" } else { "—— \{label} · \{desc} ——" }))
      cs.msgs.push(desktop_msg("ai", ""))
      child_msg.val = cs.msgs.length() - 1
      cs.title = label
      cs.generating = true
    }
    desktop_persist_sessions_throttled(ctx)
    if origin_is_active() {
      desktop_repaint(ctx)
    }
  }
  let append = fn(s : String) {
    if !origin_alive() || stage_idx.val < 0 {
      return
    }
    if s != "" {
      got_output.val = true
      let m = origin_msgs[stage_idx.val]
      m.text = m.text + s
      // 同步写入子智能体会话转录
      let st = ctx.state.val
      let ci = desktop_session_index(st, child_id.val)
      if ci >= 0 && child_msg.val >= 0 && child_msg.val < st.sessions[ci].msgs.length() {
        st.sessions[ci].msgs[child_msg.val].text = st.sessions[ci].msgs[child_msg.val].text + s
      }
      desktop_persist_sessions_throttled(ctx)
      if origin_is_active() {
        desktop_repaint(ctx)
      }
    }
  }
  @orchestrator.run_pipeline(
    config,
    prompt,
    history~,
    @orchestrator.PipelineOptions::make(ctx.ui.val.auto_verify, 2),
    should_stop=origin_stop,
    on_stage=fn(name, desc) {
      begin_stage(name, desc)
    },
    on_delta=fn(s) { append(s) },
    on_reasoning=fn(s) {
      if !origin_alive() || stage_idx.val < 0 { return }
      let m = origin_msgs[stage_idx.val]
      m.reasoning = m.reasoning + s
      if !got_output.val {
        m.show_reasoning = true
      }
      let st = ctx.state.val
      let ci = desktop_session_index(st, child_id.val)
      if ci >= 0 && child_msg.val >= 0 && child_msg.val < st.sessions[ci].msgs.length() {
        let cm = st.sessions[ci].msgs[child_msg.val]
        cm.reasoning = cm.reasoning + s
      }
      desktop_persist_sessions_throttled(ctx)
      desktop_repaint(ctx)
    },
    on_tool=fn(name, args) {
      if !origin_alive() || stage_idx.val < 0 { return }
      let mut a = args
      if a.length() > 60 {
        a = @mooncoder.js_substr(a, 0, 60) + "…"
      }
      let line = "[调用] \{name} \{a}"
      origin_msgs[stage_idx.val].tool_log.push(line)
      let st = ctx.state.val
      let ci = desktop_session_index(st, child_id.val)
      if ci >= 0 && child_msg.val >= 0 && child_msg.val < st.sessions[ci].msgs.length() {
        st.sessions[ci].msgs[child_msg.val].tool_log.push(line)
      }
      desktop_repaint(ctx)
    },
    on_tool_result=fn(result) {
      if !origin_alive() || stage_idx.val < 0 { return }
      let mut r = result
      if r.length() > 200 {
        r = @mooncoder.js_substr(r, 0, 200) + "…"
      }
      let line = "[完成] \{r}"
      origin_msgs[stage_idx.val].tool_log.push(line)
      let st = ctx.state.val
      let ci = desktop_session_index(st, child_id.val)
      if ci >= 0 && child_msg.val >= 0 && child_msg.val < st.sessions[ci].msgs.length() {
        st.sessions[ci].msgs[child_msg.val].tool_log.push(line)
      }
      desktop_persist_sessions_throttled(ctx)
      desktop_repaint(ctx)
    },
    on_done=fn(result) {
      let alive = origin_alive()
      let stopped = origin_stop()
      match result {
        Ok(reply) => {
          if !got_output.val && alive {
            let placeholder = if stopped {
              "（已停止，无文本输出）"
            } else if reply == "" {
              "（协作流程结束，无文本输出）"
            } else {
              reply
            }
            if stage_idx.val >= 0 {
              origin_msgs[stage_idx.val].text = placeholder
            } else {
              origin_msgs.push(desktop_agent_msg("协作", placeholder))
            }
            let st = ctx.state.val
            let ci = desktop_session_index(st, child_id.val)
            if ci >= 0 && child_msg.val >= 0 && child_msg.val < st.sessions[ci].msgs.length() &&
              st.sessions[ci].msgs[child_msg.val].text == "" {
              st.sessions[ci].msgs[child_msg.val].text = placeholder
            }
          }
          @mooncoder.log_append("collab done ok=true stopped=\{stopped}")
        }
        Err(err) => {
          if stopped {
            // 用户主动停止不是失败：保留已收内容，只追加停止说明，不弹失败提示。
            if stage_idx.val >= 0 {
              append("\n\n⏹ 已停止（保留以上已收内容）")
            }
            if alive {
              origin_msgs.push(desktop_msg("sys", "已停止当前协作任务。"))
            }
            @mooncoder.log_append("collab stopped")
          } else {
            append("\n\n（协作失败：\{err}）")
            if alive {
              origin_msgs.push(desktop_msg("sys", "协作失败: \{err}"))
            }
            @mooncoder.log_append("多 Agent 协作失败: \{err}")
            @mooncoder.log_append("collab done ok=false")
          }
        }
      }
      // 关键修复：协作 pipeline 结束后（成功 / 失败 / 停止）必须清掉发起会话的
      // generating 与 stop_requested。否则发送按钮一直显示「⏹ 停止」、状态栏
      // 一直「生成中」，用户点停止也没有任务可响应，界面卡在生成态。
      let st = ctx.state.val
      for s in st.sessions {
        if s.id == task_session_id || s.parent == task_session_id {
          s.generating = false
          s.stop_requested = false
        }
      }
      ctx.state.val = {
        ..ctx.state.val,
        busy: desktop_active_generating(ctx.state.val),
      }
      desktop_maybe_compress(ctx, task_session_id)
      desktop_persist_sessions(ctx)
      desktop_repaint(ctx)
    },
    dangerous=ctx.ui.val.dangerous,
    workdir=task_workdir,
    confirm=async fn(name, args) {
      if ctx.session_allow.val.contains(name) {
        @mooncoder.log_append("confirm \{name}: allowlist 命中，直接放行")
        return true
      }
      @mooncoder.log_append("confirm \{name}: allowlist 未命中，弹窗确认")
      let decision : Ref[Int] = Ref(0)
      ctx.pending_confirm.val = Some({ name, args, decision })
      desktop_repaint(ctx)
      while decision.val == 0 && !ctx.done.val {
        @async.sleep(50)
      }
      ctx.pending_confirm.val = None
      if decision.val == 2 {
        ctx.session_allow.val.set(name, true)
        @mooncoder.log_append("confirm \{name}: 总是允许 → allowlist 已写入")
      }
      desktop_repaint(ctx)
      decision.val == 1 || decision.val == 2
    },
  )
}

///|
/// Async submit: push the user message, spawn a background agent task that
/// streams the reply into a live "ai" message. Never blocks the UI loop.
fn desktop_submit(ctx : DesktopCtx) -> Unit {
  let prompt = ctx.state.val.input
  let st0 = ctx.state.val
  // 每会话独立生成：仅当当前激活会话正在生成时禁止再次发送
  let active_gen = st0.active_session >= 0 &&
    st0.active_session < st0.sessions.length() &&
    st0.sessions[st0.active_session].generating
  if prompt == "" && st0.attachments.length() == 0 {
    return
  }
  if active_gen {
    return
  }
  // 附件拼进 prompt（文本读内容 100KB 截断；图片走多模态直发；二进制只提示）
  let att_prefix = desktop_attachments_prompt(st0.attachments)
  let image_paths = desktop_collect_image_paths(ctx, st0.attachments)
  @mooncoder.log_append("附件收集: 共 \{st0.attachments.length()} 个，图片 \{image_paths.length()} 个")
  let full_prompt = if att_prefix != "" {
    att_prefix + prompt
  } else {
    prompt
  }
  if desktop_handle_command(ctx, prompt) {
    ctx.state.val = { ..ctx.state.val, input: "", input_caret: 0, input_anchor: 0, scroll: 0 }
    desktop_repaint(ctx)
    return
  }
  ctx.state.val = {
    ..ctx.state.val,
    input: "",
    input_caret: 0,
    input_anchor: 0,
    busy: true,
    busy_started: @mooncoder.js_now_ms(),
    notice: "",
    scroll: 0,
    input_view_row: 0,
    input_view_manual: false,
    input_manual_caret: 0,
  }
  ctx.last_timer_sec.val = -1
  // 会话历史（多轮上下文）：必须在写入本轮 user 消息之前快照，
  // 否则历史里会重复包含当前 prompt。
  let history = desktop_history_msgs(st0.sessions[st0.active_session])
  @mooncoder.log_append("会话历史: \{history.length()} 条（已带上多轮上下文）")
  // 写入发起会话的 msgs（捕获数组引用：切走后任务继续写回原会话）
  let origin_msgs = st0.sessions[st0.active_session].msgs
  origin_msgs.push(desktop_msg("user", full_prompt))
  st0.sessions[st0.active_session].generating = true
  st0.sessions[st0.active_session].stop_requested = false
  // 发送成功 → 清空附件列表
  ctx.state.val = { ..ctx.state.val, attachments: [] }
  // 后续任务使用含附件内容的完整 prompt
  let prompt = full_prompt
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
  // JSON 条目（含 base_url/api_key/model）严格使用条目自己的凭据：
  // api_key 为空 = 不带 Authorization 头（免 token 端点，如 kilo）；
  // 纯 ID 条目（无 JSON）才回落全局 base_url/api_key。
  let mut base = ctx.ui.val.base_url
  let mut key = desktop_effective_key(ctx)
  let mut model_id = ctx.ui.val.model
  // 选中的 JSON 条目未配置 api_key → 提示免 token 语义
  let mut entry_key_missing = false
  for entry in ctx.ui.val.models {
    if desktop_model_display(entry) == model_id {
      if entry.has_prefix("{") {
        // JSON 条目：字段优先，api_key 空 = 免 token（不回落全局）
        let b = desktop_model_field(entry, "base_url")
        let k = desktop_model_field(entry, "api_key")
        let m = desktop_model_field(entry, "model")
        if b != "" {
          base = b
        }
        key = k
        if m != "" {
          model_id = m
        }
        if k == "" {
          entry_key_missing = true
        }
      }
      // 纯 ID 条目：保持全局 key/base
    }
  }
  @mooncoder.log_append("请求目标: base=\{base} model=\{model_id} key=\{if key == "" { "未配置（免 token 端点）" } else { "已配置" }}")
  if entry_key_missing {
    ctx.state.val.msgs.push(desktop_msg("sys", "ℹ 当前模型条目 API Key 为空 = 免 token 直连（不发送 Authorization 头）。"))
  }
  // 允许空 token（如 kilo 免费模型）：只要 base_url/model 配了就发请求，
  // 不再因 resolve_api_key 返回 None 而阻止发送。
  let config : @mooncoder.Config? = if model_id == "" || base == "" {
    None
  } else {
    Some(@mooncoder.Config::make(key, base, model_id))
  }
  // 防御纵深：流式任务写入发起会话的 msgs 数组（引用捕获，切走后仍有效）。
  // origin_exists 校验发起会话仍在列表中（删除后会话已移除 → 丢弃写入）。
  let task_session_id = if ctx.state.val.active_session >= 0 &&
    ctx.state.val.active_session < ctx.state.val.sessions.length() {
    ctx.state.val.sessions[ctx.state.val.active_session].id
  } else {
    -1
  }
  let origin_msgs = ctx.state.val.sessions[ctx.state.val.active_session].msgs
  // 任务绑定的工作区：取发起会话的 workdir；后台生成期间用户切换会话也不会
  // 改变本任务的工具 cwd（每次工具调用前会重置）。
  let task_workdir = desktop_effective_session_workdir(ctx, ctx.state.val.active_session)
  let origin_alive = fn() -> Bool {
    let st = ctx.state.val
    let mut found = false
    for s in st.sessions {
      if s.id == task_session_id {
        found = true
      }
    }
    found
  }
  let origin_is_active = fn() -> Bool {
    let st = ctx.state.val
    if st.active_session < 0 || st.active_session >= st.sessions.length() {
      return false
    }
    let act = st.sessions[st.active_session]
    // 正在查看主会话或其任一子智能体会话时都需要重绘。
    act.id == task_session_id || act.parent == task_session_id
  }
  let origin_stop_requested = fn() -> Bool {
    let st = ctx.state.val
    let mut stop = false
    for s in st.sessions {
      // 主会话或多智能体子会话上的“停止”都终止同一次协作任务。
      if (s.id == task_session_id || s.parent == task_session_id) && s.stop_requested {
        stop = true
      }
    }
    stop
  }
  // 子智能体会话续聊时保持单 Agent：避免在子会话下再嵌套生成一层子 Agent。
  let active_is_child = st0.active_session >= 0 &&
    st0.active_session < st0.sessions.length() &&
    st0.sessions[st0.active_session].parent != 0
  tg.spawn_bg(() => {
    match config {
      None => {
        origin_msgs.push(desktop_msg("sys", "模型或端点未配置，无法发送请求。请在「设置 → 模型」中检查。"))
        if origin_is_active() {
          ctx.state.val = { ..ctx.state.val, busy: false }
        } else {
          for s in ctx.state.val.sessions {
            if s.id == task_session_id {
              s.generating = false
            }
          }
        }
        desktop_repaint(ctx)
      }
      Some(config) => {
        // 先理解意图：只有「需要对仓库/本机执行操作」的复杂任务才走多 Agent
        // 拆解规划；问候与简单问答直接回答，避免对一句「你好」也去遍历代码库。
        let is_small_talk = @mooncoder.looks_like_small_talk(prompt)
        let need_work = @mooncoder.needs_tool_work(prompt)
        if ctx.ui.val.multi_agent && need_work && !is_small_talk && !active_is_child {
          desktop_run_multi_agent(ctx, config, prompt, origin_alive~, origin_is_active~, origin_stop=origin_stop_requested, origin_msgs, history, task_session_id, task_workdir)
        } else {
        // A live (empty) AI message is appended immediately into the ORIGIN
        // session's msgs (captured array ref) — switching away never breaks it.
        origin_msgs.push(desktop_msg("ai", ""))
        let idx = origin_msgs.length() - 1
        let content = Ref("")
        let got_content = Ref(false)
        let flush = fn() {
          if !origin_alive() {
            @mooncoder.log_append("结果已丢弃：会话已删除 (task_sid=\{task_session_id})")
            return
          }
          origin_msgs[idx].text = content.val
          desktop_persist_sessions_throttled(ctx)
          if origin_is_active() {
            desktop_repaint(ctx)
          }
        }
        let on_delta = fn(s : String) {
          // first content delta auto-collapses the reasoning section
          if !got_content.val {
            got_content.val = true
            origin_msgs[idx].show_reasoning = false
          }
          content.val = content.val + s
          flush()
        }
        let on_reasoning = fn(s : String) {
          if !origin_alive() {
            return
          }
          let m = origin_msgs[idx]
          m.reasoning = m.reasoning + s
          // while nothing else is visible yet, keep the thinking expanded
          if !got_content.val {
            m.show_reasoning = true
          }
          desktop_persist_sessions_throttled(ctx)
          if origin_is_active() {
            desktop_repaint(ctx)
          }
        }
        let on_done = fn(result : Result[String, String]) {
          // 清理发起会话的 generating 状态（会话被删除则跳过）
          let st = ctx.state.val
          let mut found = false
          let mut was_active = false
          for s in st.sessions {
            if s.id == task_session_id {
              s.generating = false
              found = true
            }
          }
          if !found {
            @mooncoder.log_append("on_done：发起会话已删除，跳过写入 (task_sid=\{task_session_id})")
            desktop_repaint(ctx)
            return
          }
          if origin_is_active() {
            was_active = true
          }
          let stop_note = fn(base : String) -> String {
            if origin_stop_requested() {
              base + "\n\n⏹ 已停止（保留以上已收内容）"
            } else {
              base
            }
          }
          match result {
            Ok(reply) => {
              let base = if reply == "" {
                // 空回复占位：避免"纯空白块没反应"的观感
                "（模型返回了空回复）"
              } else {
                reply
              }
              origin_msgs[idx].text = stop_note(base)
            }
            Err(err) => {
              // 错误显示在 AI 回复位置（用户视线所在）；后台会话仅写回原会话
              origin_msgs[idx].text = stop_note("（请求失败：\{err}）")
              if was_active {
                ctx.state.val.msgs.push(desktop_msg("sys", "请求失败: \{err}"))
              }
              @mooncoder.log_append("on_done: 失败 \{err}")
            }
          }
          // busy 只反映激活会话的生成状态；后台会话完成不影响当前会话
          ctx.state.val = {
            ..ctx.state.val,
            busy: desktop_active_generating(ctx.state.val),
          }
          // 会话超长时自动压缩（保留最近 8 条原文 + 早期摘要）。
          desktop_maybe_compress(ctx, task_session_id)
          if found {
            desktop_persist_sessions(ctx)
          }
          if was_active || found {
            desktop_repaint(ctx)
          }
        }
        let on_retry = fn(n : Int, total : Int) {
          // 重试进度显示在 AI 消息里（发起会话；激活时才触发重绘）
          if !origin_alive() {
            return
          }
          origin_msgs[idx].text = "⟳ 瞬时错误重试 (\{n}/\{total})"
          desktop_persist_sessions_throttled(ctx)
          if origin_is_active() {
            desktop_repaint(ctx)
          }
        }
        if is_small_talk {
          // 无工具轻量对话：单轮请求，不暴露任何工具，也不展示内部推理，
          // 让「你好」这类输入保持简单直接。
          @mooncoder.run_chat_stream_with_callback(
            config,
            prompt,
            history~,
            on_delta~,
            on_done~,
            should_stop=origin_stop_requested,
            image_paths=image_paths,
            workdir=task_workdir,
          )
        } else if !need_work {
          // 简单问题 / 闲聊：同样不暴露工具，直接简洁回答。
          @mooncoder.run_chat_stream_with_callback(
            config,
            prompt,
            history~,
            on_delta~,
            on_done~,
            system=@mooncoder.simple_system_prompt,
            should_stop=origin_stop_requested,
            image_paths=image_paths,
            workdir=task_workdir,
          )
        } else {
          let on_tool = fn(name : String, args : String) {
            if !origin_alive() {
              return
            }
            let mut a = args
            if a.length() > 60 {
              a = @mooncoder.js_substr(a, 0, 60) + "…"
            }
            origin_msgs[idx].tool_log.push("[运行] \{name} \{a}")
            desktop_repaint(ctx)
          }
          let on_tool_result = fn(result : String) {
            if !origin_alive() {
              return
            }
            let mut r = result
            if r.length() > 200 {
              r = @mooncoder.js_substr(r, 0, 200) + "…"
            }
            let text = "[完成] \{r}"
            origin_msgs[idx].tool_log.push(text)
            desktop_persist_sessions_throttled(ctx)
            desktop_repaint(ctx)
          }
          @mooncoder.run_once_stream_with_callback(
            config,
            prompt,
            history~,
            on_delta~,
            on_reasoning~,
            on_tool~,
            on_tool_result~,
            on_done~,
            dangerous=ctx.ui.val.dangerous,
            should_stop=origin_stop_requested,
            on_retry=on_retry,
            image_paths=image_paths,
            workdir=task_workdir,
            confirm=async fn(name, args) {
              // session-level "always allow" list (memory only)
              if ctx.session_allow.val.contains(name) {
                @mooncoder.log_append("confirm \{name}: allowlist 命中，直接放行")
                return true
              }
              @mooncoder.log_append("confirm \{name}: allowlist 未命中，弹窗确认")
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
                @mooncoder.log_append("confirm \{name}: 总是允许 → allowlist 已写入")
              }
              desktop_repaint(ctx)
              decision.val == 1 || decision.val == 2
            },
          )
        }
        }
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
/// Hit-test transcript text lines: return (message index, code-unit offset).
fn desktop_msg_hit_test(
  ctx : DesktopCtx,
  p : @primitives.Point,
) -> (Int, Int)? {
  let l = ctx.layout.val
  for _, (mi, start, end, r) in l.msg_line_rects {
    if p.y() >= r.top() && p.y() < r.top() + r.size().height() {
      if mi < 0 || mi >= ctx.state.val.msgs.length() {
        return None
      }
      let msg = ctx.state.val.msgs[mi]
      let text = msg.text
      let line_txt = @mooncoder.js_substr(text, start, (end - start).clamp(min=0, max=1000000))
      let size = if msg.role == "sys" { SMALL_SIZE } else { FONT_SIZE }
      let local = desktop_index_at_x(line_txt, p.x() - r.left(), size)
      return Some((mi, (start + local).clamp(min=start, max=end)))
    }
  }
  None
}

///|
/// Like `desktop_msg_hit_test`, but clamps to the nearest visible line when the
/// pointer is above/below the transcript (used while dragging a selection).
fn desktop_msg_hit_clamped(
  ctx : DesktopCtx,
  p : @primitives.Point,
) -> (Int, Int)? {
  match desktop_msg_hit_test(ctx, p) {
    Some(hit) => Some(hit)
    None => {
      let rects = ctx.layout.val.msg_line_rects
      if rects.length() == 0 {
        return None
      }
      let mut top_i = 0
      let mut bot_i = 0
      let mut top_y = rects[0].3.top()
      let mut bot_y = rects[0].3.top() + rects[0].3.size().height()
      for i, (_mi, _s, _e, r) in rects {
        if r.top() < top_y {
          top_y = r.top()
          top_i = i
        }
        if r.top() + r.size().height() > bot_y {
          bot_y = r.top() + r.size().height()
          bot_i = i
        }
      }
      if p.y() < top_y {
        let (mi, start, _e, _r) = rects[top_i]
        Some((mi, start))
      } else if p.y() >= bot_y {
        let (mi, _s, e, _r) = rects[bot_i]
        Some((mi, e))
      } else {
        None
      }
    }
  }
}

///|
/// Hit-test the main input box and return the nearest caret offset.
fn desktop_input_hit_test(ctx : DesktopCtx, p : @primitives.Point) -> Int {
  let state = ctx.state.val
  let l = ctx.layout.val
  let lines = desktop_split_lines(state.input)
  let rects = l.input_line_rects
  if rects.length() == 0 {
    return state.input.length()
  }
  let mut chosen = -1
  for i, (_start, r) in rects {
    if p.y() >= r.top() && p.y() < r.top() + r.size().height() {
      chosen = i
    }
  }
  if chosen < 0 {
    let top = rects[0].1.top()
    let idx = ((p.y() - top) / LINE_HEIGHT).to_int()
    chosen = idx.clamp(min=0, max=rects.length() - 1)
  }
  let (start, r) = rects[chosen]
  let line_txt = if chosen < lines.length() { lines[chosen] } else { "" }
  let local = desktop_index_at_x(line_txt, p.x() - r.left(), FONT_SIZE)
  start + local.clamp(min=0, max=line_txt.length())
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
    // 输入框滚动条拖拽：指针移动时按 grab 偏移换算视口首行
    if ctx.input_scroll_grab.val is Some(grab) {
      let total = desktop_split_lines(ctx.state.val.input).length()
      let visible = 6
      let max_view = if total > visible { total - visible } else { 0 }
      let track_top = l.input_track_rect.top()
      let track_h = l.input_track_rect.size().height()
      let thumb_h = (track_h * visible.to_double() / total.to_double()).clamp(
        min=16.0,
        max=track_h,
      )
      if max_view > 0 && track_h > thumb_h {
        let ratio = ((position.y() - track_top - grab) / (track_h - thumb_h)).clamp(
          min=0.0,
          max=1.0,
        )
        let target = (ratio * max_view.to_double()).to_int()
        if target != ctx.state.val.input_view_row {
          ctx.state.val = {
            ..ctx.state.val,
            input_view_row: target,
            input_view_manual: true,
            input_manual_caret: ctx.state.val.input_caret,
          }
          ctx.dirty.val = true
        }
      }
      desktop_update_cursor(ctx)
      return
    }
    if ctx.settings_drag.val {
      // 设置字段拖选：按位置更新 caret（anchor 保持），高亮随之可见
      let sd = ctx.settings.val
      let l = ctx.layout.val
      for _, (fidx, r) in l.settings_field_rects {
        if fidx == sd.field && position.y() >= r.top() && position.y() <= r.top() + r.size().height() + 8.0 {
          let text = desktop_settings_field_value(sd, fidx)
          let caret = desktop_measured_index_at_x(text, position.x() - (r.left() + 10.0), SMALL_SIZE)
          ctx.settings.val = { ..sd, field_caret: caret }
          ctx.dirty.val = true
          return
        }
      }
    }
    if ctx.tasks_drag.val {
      // 任务字段拖选：按位置更新 caret（anchor 保持）
      if ctx.tasks_draft.val is Some(d) && d.field >= 0 {
        let l = ctx.layout.val
        for _, (fidx, r) in l.tasks_field_rects {
          if fidx == d.field && position.y() >= r.top() - 4.0 &&
            position.y() <= r.top() + r.size().height() + 4.0 {
            let text = desktop_tasks_field_value(d, fidx)
            let caret = desktop_tasks_caret_at(text, r, position)
            ctx.tasks_draft.val = Some({ ..d, field_caret: caret })
            ctx.dirty.val = true
            return
          }
        }
      }
    }
    if ctx.input_drag.val {
      let caret = desktop_input_hit_test(ctx, position)
      ctx.state.val = { ..ctx.state.val, input_caret: caret }
      ctx.dirty.val = true
      return
    }
    if ctx.msg_drag.val {
      match desktop_msg_hit_clamped(ctx, position) {
        Some((mi, off)) =>
          ctx.state.val = { ..ctx.state.val, sel_msg_b: mi, sel_off_b: off }
        None => ()
      }
      ctx.dirty.val = true
      return
    }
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
    // -0.6 输入框滚动条：thumb 拖拽 / 轨道点击（内容超封顶时）
    // 轨道只有 4px 宽，命中区向左右各放宽 6px，方便鼠标抓住拖动。
    let inp_track_hit = @primitives.Rect::new(
      l.input_track_rect.left() - 6.0,
      l.input_track_rect.top(),
      l.input_track_rect.size().width() + 12.0,
      l.input_track_rect.size().height(),
    ).unwrap()
    let inp_thumb_hit = @primitives.Rect::new(
      inp_track_hit.left(),
      l.input_thumb_rect.top() - 2.0,
      inp_track_hit.size().width(),
      (l.input_thumb_rect.size().height() + 4.0).clamp(min=1.0, max=100000.0),
    ).unwrap()
    let inp_scroll_active = l.input_track_rect.size().height() > 0.0 &&
      !ctx.settings_open.val &&
      !ctx.help_open.val &&
      !ctx.exit_confirm_open.val &&
      ctx.delete_gen_pending.val < 0
    if inp_scroll_active && pt_in(inp_thumb_hit, position) {
      // 抓住 thumb：记录 grab 偏移（指针相对 thumb 顶部的行比例）
      let track_h = l.input_track_rect.size().height()
      let total = desktop_split_lines(ctx.state.val.input).length()
      let visible = 6
      let thumb_h = (track_h * visible.to_double() / total.to_double()).clamp(min=16.0, max=track_h)
      let grab_ratio = ((position.y() - l.input_thumb_rect.top()) / thumb_h).clamp(min=0.0, max=1.0)
      ctx.input_scroll_grab.val = Some(grab_ratio)
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if inp_scroll_active && pt_in(inp_track_hit, position) {
      // 轨道点击：视口跳到点击位置
      let track_top = l.input_track_rect.top()
      let track_h = l.input_track_rect.size().height()
      let total = desktop_split_lines(ctx.state.val.input).length()
      let visible = 6
      let max_view = if total > visible { total - visible } else { 0 }
      let ratio = ((position.y() - track_top) / track_h).clamp(min=0.0, max=1.0)
      ctx.state.val = {
        ..ctx.state.val,
        input_view_row: (ratio * max_view.to_double()).to_int(),
        input_view_manual: true,
        input_manual_caret: ctx.state.val.input_caret,
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // -0.55 删除生成中会话确认对话框（模态）
    if ctx.delete_gen_pending.val >= 0 {
      if pt_in(l.delgen_stop_rect, position) {
        desktop_confirm_delete_generating(ctx)
      } else if pt_in(l.delgen_cancel_rect, position) {
        ctx.delete_gen_pending.val = -1
        ctx.dirty.val = true
      }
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
    // -0.55 自动化任务弹窗（模态：点面板外关闭）
    if ctx.tasks_open.val {
      desktop_tasks_click(ctx, position)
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
    // 0. menu bar items（仅 设置 / 帮助 两项）
    let mut menu_hit = false
    for _, (mi, r) in l.menu_rects {
      if !menu_hit && pt_in(r, position) {
        match mi {
          0 => desktop_open_help(ctx)
          1 => desktop_open_settings(ctx)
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
          } else if i == dirs.length() {
            // 选择其他目录…（系统目录选择框，可跳出当前目录树）
            ctx.panel_open.val = 0
            ctx.dirty.val = true
            desktop_pick_workspace(ctx)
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
        desktop_open_settings_at(ctx, 1)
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
        desktop_open_settings_at(ctx, 1)
        desktop_update_cursor(ctx)
        return
      }
      if !pt_in(l.panel_rect, position) {
        ctx.dropdown_open.val = false
        ctx.dirty.val = true
      }
    }
    // 3. toolbar buttons: 新建会话 / 会话 ▾ / 工作区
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
    if ctx.sidebar_open.val {
      for _, (kind, r) in l.sidebar_menu_rects {
        if pt_in(r, position) {
          desktop_sidebar_menu(ctx, kind)
          desktop_update_cursor(ctx)
          return
        }
      }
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
    if ctx.workspace_open.val && pt_in(l.workspace_pick_rect, position) {
      desktop_pick_workspace(ctx)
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
            let added = (if st.input == "" { "" } else { " " }) + full
            ctx.state.val = {
              ..st,
              input: st.input + added,
              input_caret: st.input.length() + added.length(),
              input_anchor: st.input.length() + added.length(),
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
            input_caret: prompt.length(),
            input_anchor: prompt.length(),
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
    // 3c. transcript text selection: click a content line to place the caret,
    //     then drag to select. Clicking blank transcript clears the selection.
    if pt_in(l.msgs_rect, position) {
      match desktop_msg_hit_test(ctx, position) {
        Some((mi, off)) =>
          ctx.state.val = {
            ..ctx.state.val,
            sel_msg_a: mi,
            sel_off_a: off,
            sel_msg_b: mi,
            sel_off_b: off,
            input_focused: false,
          }
        None => ctx.state.val = { ..ctx.state.val, sel_msg_a: -1, sel_msg_b: -1 }
      }
      ctx.msg_drag.val = true
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 3a-0. 附件 chip ✕ 移除
    for _, (ai, r) in l.att_remove_rects {
      if pt_in(r, position) {
        desktop_remove_attachment(ctx, ai)
        desktop_update_cursor(ctx)
        return
      }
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
    // 4. send button：空闲=发送；当前会话生成中=⏹ 停止
    if pt_in(l.send_rect, position) {
      if desktop_active_generating(state) {
        // 置停止标志，流式循环下个检查点安全退出（已收内容保留）
        if state.active_session >= 0 && state.active_session < state.sessions.length() {
          state.sessions[state.active_session].stop_requested = true
          ctx.state.val = { ..state }
          desktop_sys_msg(ctx, "已请求停止当前生成任务。")
        }
      } else if state.input != "" {
        desktop_submit(ctx)
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 4. input box focuses the editor and places the caret
    if pt_in(l.input_rect, position) {
      let caret = desktop_input_hit_test(ctx, position)
      ctx.state.val = {
        ..ctx.state.val,
        input_focused: true,
        sidebar_search_focus: false,
        input_caret: caret,
        input_anchor: caret,
        sel_msg_a: -1,
        sel_msg_b: -1,
      }
      ctx.input_drag.val = true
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
  if kind == 9 {
    if ctx.input_scroll_grab.val is Some(_) {
      ctx.input_scroll_grab.val = None
      ctx.dirty.val = true
    }
    if ctx.input_drag.val {
      ctx.input_drag.val = false
      ctx.dirty.val = true
    }
    if ctx.msg_drag.val {
      ctx.msg_drag.val = false
      ctx.dirty.val = true
    }
    if ctx.settings_drag.val {
      ctx.settings_drag.val = false
      ctx.dirty.val = true
    }
    if ctx.tasks_drag.val {
      ctx.tasks_drag.val = false
      ctx.dirty.val = true
    }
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
          if ctx.tasks_open.val && ctx.tasks_search_focus.val && text != "\r" {
            ctx.tasks_query.val = ctx.tasks_query.val + text
            ctx.tasks_scroll.val = 0
            ctx.dirty.val = true
          } else if ctx.tasks_open.val {
            desktop_tasks_field_append(ctx, text)
          } else if ctx.settings_open.val {
            desktop_settings_append(ctx, text)
          } else if ctx.state.val.sidebar_search_focus && ctx.sidebar_open.val && text != "\r" {
            ctx.state.val = {
              ..ctx.state.val,
              sidebar_query: ctx.state.val.sidebar_query + text,
            }
            ctx.dirty.val = true
          } else if text != "\r" {
            if !ctx.state.val.input_focused {
              ctx.state.val = { ..ctx.state.val, input_focused: true, sidebar_search_focus: false }
            }
            desktop_input_insert(ctx, text)
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.Backspace, ..),
        ) =>
          if ctx.tasks_open.val && ctx.tasks_search_focus.val {
            ctx.tasks_query.val = desktop_drop_last(ctx.tasks_query.val)
            ctx.dirty.val = true
          } else if ctx.tasks_open.val {
            desktop_tasks_field_backspace(ctx)
          } else if ctx.settings_open.val {
            desktop_settings_backspace(ctx)
          } else if ctx.state.val.sidebar_search_focus && ctx.sidebar_open.val {
            ctx.state.val = {
              ..ctx.state.val,
              sidebar_query: desktop_drop_last(ctx.state.val.sidebar_query),
            }
            ctx.dirty.val = true
          } else if ctx.state.val.input != "" || desktop_input_has_selection(ctx.state.val) {
            desktop_input_backspace(ctx)
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.Delete, ..),
        ) =>
          if ctx.tasks_open.val {
            desktop_tasks_field_delete(ctx)
          } else if ctx.settings_open.val {
            desktop_settings_delete(ctx)
          } else if !ctx.state.val.sidebar_search_focus {
            desktop_input_delete(ctx)
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.ArrowLeft, modifiers~, ..),
        ) =>
          if ctx.tasks_open.val {
            desktop_tasks_field_move(ctx, -1, modifiers.shift())
          } else if ctx.settings_open.val {
            desktop_settings_move(ctx, -1, modifiers.shift())
          } else if !ctx.state.val.sidebar_search_focus {
            desktop_input_move(ctx, -1, modifiers.shift())
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.ArrowRight, modifiers~, ..),
        ) =>
          if ctx.tasks_open.val {
            desktop_tasks_field_move(ctx, 1, modifiers.shift())
          } else if ctx.settings_open.val {
            desktop_settings_move(ctx, 1, modifiers.shift())
          } else if !ctx.state.val.sidebar_search_focus {
            desktop_input_move(ctx, 1, modifiers.shift())
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.ArrowUp, modifiers~, ..),
        ) =>
          if ctx.settings_open.val {
            ignore(modifiers)
          } else if !ctx.state.val.sidebar_search_focus {
            desktop_input_move_vertical(ctx, -1, modifiers.shift())
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.ArrowDown, modifiers~, ..),
        ) =>
          if ctx.settings_open.val {
            ignore(modifiers)
          } else if !ctx.state.val.sidebar_search_focus {
            desktop_input_move_vertical(ctx, 1, modifiers.shift())
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.Home, modifiers~, ..),
        ) =>
          if ctx.tasks_open.val {
            desktop_tasks_field_home_end(ctx, false, modifiers.shift())
          } else if ctx.settings_open.val {
            desktop_settings_home_end(ctx, false, modifiers.shift())
          } else if !ctx.state.val.sidebar_search_focus {
            desktop_input_home_end(ctx, false, modifiers.shift())
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.End, modifiers~, ..),
        ) =>
          if ctx.tasks_open.val {
            desktop_tasks_field_home_end(ctx, true, modifiers.shift())
          } else if ctx.settings_open.val {
            desktop_settings_home_end(ctx, true, modifiers.shift())
          } else if !ctx.state.val.sidebar_search_focus {
            desktop_input_home_end(ctx, true, modifiers.shift())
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
        @platform.Input(@primitives.Scroll(position~, delta~, modifiers=_)) => {
          let notches = (delta.y() / 40.0).to_int()
          if ctx.tasks_open.val {
            let lt = ctx.layout.val
            if pt_in(lt.tasks_list_rect, position) {
              let item_h = 78.0
              let list_h = lt.tasks_list_rect.size().height().clamp(min=40.0, max=100000.0)
              let vis = ((list_h / item_h).to_int()).clamp(min=1, max=200)
              let max_s = (desktop_tasks_visible(ctx).length() - vis).clamp(min=0, max=10000)
              ctx.tasks_scroll.val = (ctx.tasks_scroll.val - notches).clamp(min=0, max=max_s)
              ctx.dirty.val = true
            }
          } else if ctx.settings_open.val {
            ignore(desktop_settings_wheel(ctx, notches))
          } else if ctx.sidebar_open.val && position.x() < SIDEBAR_W &&
            position.y() > HEADER_H + TOOLBAR_H + 100.0 {
            // 侧栏会话列表滚动（独立偏移，跳过条目数）
            let list_top = HEADER_H + TOOLBAR_H + 120.0
            let list_bottom = ctx.state.val.height - STATUS_H - 6.0
            let visible_rows = ((list_bottom - list_top) / 44.0).to_int().clamp(min=1, max=200)
            let max_side = (ctx.state.val.sessions.length() - visible_rows).clamp(min=0, max=10000)
            ctx.sidebar_scroll.val = (ctx.sidebar_scroll.val + notches).clamp(min=0, max=max_side)
            ctx.dirty.val = true
          } else if position.y() > ctx.state.val.height - STATUS_H - desktop_input_height(ctx.state.val) - 8.0 &&
            position.x() >= MARGIN + (if ctx.sidebar_open.val { SIDEBAR_W } else { 0.0 }) &&
            position.x() < ctx.state.val.width - MARGIN - (if ctx.workspace_open.val { WORKSPACE_W } else { 0.0 }) {
            // 输入视口滚动（悬停优先）：指针在输入框容器内即滚动输入文本视口，
            // 无论是否聚焦（Bug：旧条件要求聚焦，悬停未聚焦时滚轮无效）。
            // 前推 = 看更早的行；无溢出内容时此分支为空操作（不抢 transcript）。
            let total = desktop_split_lines(ctx.state.val.input).length()
            let visible = 6
            let max_view = if total > visible { total - visible } else { 0 }
            let new_view = (ctx.state.val.input_view_row - notches).clamp(min=0, max=max_view)
            let old_view = ctx.state.val.input_view_row
            if new_view != old_view {
              ctx.state.val = {
                ..ctx.state.val,
                input_view_row: new_view,
                input_view_manual: true,
                input_manual_caret: ctx.state.val.input_caret,
              }
              ctx.dirty.val = true
            }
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
          if ctx.tasks_open.val {
            if modifiers.control() && c == "v" {
              desktop_tasks_field_paste(ctx)
            } else if modifiers.control() && c == "c" {
              desktop_tasks_field_copy(ctx)
            } else if modifiers.control() && c == "x" {
              desktop_tasks_field_cut(ctx)
            } else if modifiers.control() && c == "a" {
              desktop_tasks_field_select_all(ctx)
            }
          } else if ctx.settings_open.val {
            if modifiers.control() && c == "v" {
              desktop_settings_paste(ctx)
            } else if modifiers.control() && c == "c" {
              desktop_settings_copy(ctx)
            } else if modifiers.control() && c == "x" {
              desktop_settings_cut(ctx)
            } else if modifiers.control() && c == "a" {
              desktop_settings_select_all(ctx)
            } else if modifiers.control() && c == "s" {
              desktop_close_settings(ctx, true)
            }
          } else if modifiers.control() && c == "v" {
            desktop_paste_clipboard(ctx)
          } else if modifiers.control() && c == "c" {
            if modifiers.shift() {
              desktop_copy_last_ai(ctx)
            } else if !(ctx.state.val.input_focused && desktop_input_copy(ctx)) &&
              !desktop_copy_selection(ctx) {
              desktop_copy_last_ai(ctx)
            }
          } else if modifiers.control() && c == "x" {
            if ctx.state.val.input_focused {
              let _ = desktop_input_cut(ctx)
            }
          } else if modifiers.control() && c == "a" {
            desktop_input_select_all(ctx)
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
          if ctx.tasks_open.val && (ctx.tasks_draft.val is Some(td)) {
            // 内容字段 Shift+Enter 换行；其余情况 Enter 提交创建/保存
            if modifiers.shift() && td.field == 1 {
              desktop_tasks_field_append(ctx, "\n")
            } else {
              desktop_tasks_create(ctx)
            }
            ctx.dirty.val = true
          } else if ctx.settings_open.val {
            let f = ctx.settings.val.field
            if ctx.settings.val.edit_idx >= 0 || ctx.settings.val.form_new {
              let _ = desktop_settings_save_edit(ctx)
            } else if f == 2 {
              desktop_settings_add_model(ctx)
            } else if f == 3 {
              // M2: 应用工作目录仅更新内存（工具 cwd + 工作区面板刷新）；
              // 持久化统一由「保存设置」完成，取消不落盘可回滚。
              let sd = ctx.settings.val
              let wd = sd.workdir.trim().to_owned()
              let wd2 = if wd == "" || wd == "." || desktop_is_drive_root(wd) ||
                !@mooncoder.js_path_exists(wd) {
                ctx.exe_dir
              } else {
                wd
              }
              @mooncoder.set_tool_cwd(wd2)
              ctx.workspace_path.val = wd2
              desktop_refresh_workspace(ctx)
              desktop_refresh_ws_dirs(ctx)
              ctx.settings.val = { ..sd, notice: "工作目录已应用（保存设置后持久化）：\{wd2}" }
            } else {
              desktop_close_settings(ctx, true)
            }
            ctx.dirty.val = true
          } else if ctx.state.val.sidebar_search_focus && ctx.sidebar_open.val {
            ctx.state.val = { ..ctx.state.val, sidebar_search_focus: false }
            ctx.dirty.val = true
          } else if modifiers.shift() || modifiers.control() {
            desktop_input_insert(ctx, "\n")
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
          if ctx.delete_gen_pending.val >= 0 {
            ctx.delete_gen_pending.val = -1
            ctx.dirty.val = true
          } else if ctx.exit_confirm_open.val {
            ctx.exit_confirm_open.val = false
            ctx.dirty.val = true
          } else if ctx.tasks_open.val {
            if ctx.tasks_search_focus.val {
              ctx.tasks_search_focus.val = false
            } else if ctx.tasks_draft.val is Some(_) {
              ctx.tasks_draft.val = None
              ctx.tasks_notice.val = ""
              ctx.tasks_dd.val = -1
            } else {
              desktop_close_tasks(ctx)
            }
            ctx.dirty.val = true
          } else if ctx.help_open.val {
            desktop_close_help(ctx)
          } else if ctx.pending_confirm.val is Some(req) {
            req.decision.val = 3
            ctx.dirty.val = true
          } else if ctx.settings_open.val {
            if ctx.settings.val.edit_idx >= 0 || ctx.settings.val.form_new {
              let sd = ctx.settings.val
              ctx.settings.val = { ..sd, edit_idx: -1, form_new: false, field: -1, notice: "" }
              ctx.dirty.val = true
            } else {
              desktop_close_settings(ctx, false)
            }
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
        // 设置对话框聚焦输入框时同样跟随其光标位置。
        if ctx.settings_open.val && ctx.settings.val.field >= 0 {
          let f = ctx.settings.val.field
          for _, (fidx, fr) in ctx.layout.val.settings_field_rects {
            if fidx == f {
              let hwnd = g_desktop_hwnd.val
              if hwnd != 0L {
                let ftext = desktop_settings_field_value(ctx.settings.val, f)
                let fcaret = desktop_clamp_index(ftext, ctx.settings.val.field_caret)
                let px = ((fr.left() + 10.0 + desktop_measured_prefix_width(ftext, fcaret, SMALL_SIZE)) * ctx.state.val.scale).to_int()
                let py = ((fr.top() + 10.0) * ctx.state.val.scale).to_int()
                let rc = desktop_ime_set_caret(hwnd, px, py)
                if !ctx.ime_logged.val {
                  ctx.ime_logged.val = true
                  @mooncoder.log_append("settings ime_set_caret 返回 \{rc}（field=\{f}）")
                }
              }
            }
          }
        } else if ctx.tasks_open.val && (ctx.tasks_draft.val is Some(d)) && d.field >= 0 {
          // 自动化任务字段：IME 候选窗跟随光标（与设置窗口一致）
          let f = d.field
          for _, (fidx, fr) in ctx.layout.val.tasks_field_rects {
            if fidx == f {
              let hwnd = g_desktop_hwnd.val
              if hwnd != 0L {
                let ftext = desktop_tasks_field_value(d, f)
                let fcaret = desktop_clamp_index(ftext, d.field_caret)
                // 日期/时间字段的光标按值文本起点计算（字段矩形已含偏移）
                let (cxv, cyv) = desktop_tasks_caret_xy(ftext, fcaret, fr)
                let px = (cxv * ctx.state.val.scale).to_int()
                let py = ((cyv + 18.0) * ctx.state.val.scale).to_int()
                let rc = desktop_ime_set_caret(hwnd, px, py)
                if !ctx.ime_logged.val {
                  ctx.ime_logged.val = true
                  @mooncoder.log_append("tasks ime_set_caret 返回 \{rc}（field=\{f}）")
                }
              }
            }
          }
        } else if ctx.state.val.input_focused {
          let ir = ctx.layout.val.input_rect
          let ilines = desktop_split_lines(ctx.state.val.input)
          let (ci, ccol) = desktop_caret_loc(ctx.state.val.input, ctx.state.val.input_caret)
          let cline = ilines[ci]
          let cx = ir.left() + 12.0 + desktop_line_prefix_width(cline, ccol, FONT_SIZE, ctx.state.val.input.length() <= 4000)
          let cy_phys = ir.top() + 36.0 + ci.to_double() * LINE_HEIGHT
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
  // 自动化任务到期检查：每秒一次（后台触发已开启任务）
  if @mooncoder.js_now_ms() - self.ctx.tasks_last_check.val >= 1000.0 {
    self.ctx.tasks_last_check.val = @mooncoder.js_now_ms()
    desktop_tasks_check_due(self.ctx)
  }
  // Drive the gpui message pump; wake messages posted by the async runtime
  // (Host::wake → PostThreadMessageW) interrupt this wait immediately.
  // Wake messages interrupt this wait immediately, so a 16ms tick is enough
  // for smooth streaming while avoiding a busy 8ms poll loop.
  // 输入光标闪烁：每 500ms 翻转相位并置 dirty（聚焦且非 busy 时才重绘）
  let phase = ((@mooncoder.js_now_ms() / 500.0) % 2.0).to_int()
  if phase != self.ctx.blink_phase.val {
    self.ctx.blink_phase.val = phase
    if (self.ctx.state.val.input_focused && !self.ctx.state.val.busy) ||
      (self.ctx.settings_open.val && self.ctx.settings.val.field >= 0) {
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
  // 会话文件放 exe 旁（兼容旧 dist 路径）；中文目录同样可读写
  let sessions_beside = exe_dir + "\\mooncoder-sessions.json"
  if @mooncoder.js_path_exists(sessions_beside) || !@mooncoder.js_path_exists("D:\\mooncoder\\dist\\mooncoder-sessions.json") {
    g_sessions_path.val = sessions_beside
  }
  g_sessions_write_path.val = sessions_beside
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
  // 工作区路径：优先使用真实进程 cwd（即启动时的当前目录），避免继承来的
  // 陈旧 %CD% 环境变量导致「工作区」与实际 list_dir / 插件扫描不一致。
  let proc_cwd = @mooncoder.js_get_cwd()
  let raw_cwd = if proc_cwd != "" { proc_cwd } else { @mooncoder.js_env_get("CD") }
  // 若进程 cwd 恰好是盘符根目录（如从 D:\ 启动），列表会显示整盘根文件，
  // 并非用户期望的工作区；此时回落到 exe 所在目录（dist）。
  let cwd_env = if raw_cwd == "" || desktop_is_drive_root(raw_cwd) {
    exe_dir
  } else {
    raw_cwd
  }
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
        input_caret: 0,
        input_anchor: 0,
        sel_msg_a: -1,
        sel_off_a: 0,
        sel_msg_b: -1,
        sel_off_b: 0,
        sidebar_query: "",
        sidebar_search_focus: false,
        attachments: [],
        input_view_row: 0,
        input_view_manual: false,
        input_manual_caret: 0,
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
    plugins: Ref([]),
    plugin_notice: Ref(""),
    help_open: Ref(false),
    tasks_open: Ref(false),
    tasks: Ref([]),
    tasks_loaded: Ref(false),
    tasks_draft: Ref(None),
    tasks_tab: Ref(0),
    tasks_query: Ref(""),
    tasks_scroll: Ref(0),
    tasks_drag: Ref(false),
    tasks_notice: Ref(""),
    tasks_dd: Ref(-1),
    tasks_search_focus: Ref(false),
    tasks_last_check: Ref(0.0),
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
    input_drag: Ref(false),
    msg_drag: Ref(false),
    sidebar_scroll: Ref(0),
    last_session_save: Ref(0.0),
    settings_drag: Ref(false),
    delete_gen_pending: Ref(-1),
    input_scroll_grab: Ref(None),
    desktop_bg_hint_shown: Ref(false),
    tg: None,
  }
  // 恢复持久化的工作目录（影响 run_command / list_dir 的 cwd）
  if prefs.workdir != "" && prefs.workdir != "." &&
    !desktop_is_drive_root(prefs.workdir) &&
    @mooncoder.js_path_exists(prefs.workdir) {
    @mooncoder.set_tool_cwd(prefs.workdir)
    ctx.workspace_path.val = prefs.workdir
  } else if ctx.workspace_path.val != "" && ctx.workspace_path.val != "." {
    // 未显式配置工作目录时，把工具 cwd 固定为进程当前目录，使系统提示、
    // list_dir、插件扫描与工作区面板保持一致。
    @mooncoder.set_tool_cwd(ctx.workspace_path.val)
  }
  // 诊断日志：工作区最终取值与列目录来源（排查「列出盘符根目录」问题）。
  let ws_listing = @mooncoder.list_dir_public(ctx.workspace_path.val)
  @mooncoder.log_append(
    "工作区初始化: proc_cwd=\{proc_cwd} raw=\{raw_cwd} resolved=\{ctx.workspace_path.val} tool_cwd=\{@mooncoder.tool_cwd()} exe=\{exe_dir}",
  )
  @mooncoder.log_append(
    "工作区列表: " + @mooncoder.js_substr(ws_listing.replace(old="\n", new="|"), 0, 160),
  )
  // 发现插件并把启用的插件工具注入核心工具表
  desktop_reload_plugins(ctx)
  // Register the external event loop before any real async work starts,
  // as required by moonbitlang/core/async.
  let loop_impl = GpuiLoop::{ ctx }
  g_wake_host.val = Some(host)
  @async.set_external_event_loop(loop_impl)
  // 工作区跟随会话：启动时恢复激活会话绑定的工作区。
  desktop_apply_session_workdir(ctx, ctx.state.val.active_session)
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
