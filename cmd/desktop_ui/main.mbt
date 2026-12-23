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
/// ---- Themes ----

///|
priv struct Theme {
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
      // Windows 10 Fluent 浅色：内容区纯白、chrome/侧栏 #F3F3F3、1px #E5E5E5
      // 分隔线、强调色 #0078D4，正文一律中性深灰，不用彩色正文。
      name: "default",
      bg: desktop_c(255, 255, 255),
      fg: desktop_c(27, 27, 27),
      dim: desktop_c(96, 94, 92),
      user: desktop_c(0, 120, 212),
      ai: desktop_c(16, 124, 16),
      sys: desktop_c(152, 111, 11),
      input_box: desktop_c(255, 255, 255),
      header: desktop_c(0, 0, 0),
      border: desktop_c(229, 229, 229),
      msg_user_bg: desktop_c(236, 236, 236),
      msg_ai_bg: desktop_c(255, 255, 255),
      accent: desktop_c(0, 120, 212),
      danger: desktop_c(196, 43, 28),
      panel: desktop_c(243, 243, 243),
      selection: desktop_c(204, 228, 247),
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
      // 与 default 同一套 Win10 Fluent 浅色，区别仅在于输入框用浅灰底。
      name: "light",
      bg: desktop_c(255, 255, 255),
      fg: desktop_c(27, 27, 27),
      dim: desktop_c(96, 94, 92),
      user: desktop_c(0, 120, 212),
      ai: desktop_c(16, 124, 16),
      sys: desktop_c(152, 111, 11),
      input_box: desktop_c(249, 249, 249),
      header: desktop_c(0, 0, 0),
      border: desktop_c(229, 229, 229),
      msg_user_bg: desktop_c(236, 236, 236),
      msg_ai_bg: desktop_c(255, 255, 255),
      accent: desktop_c(0, 120, 212),
      danger: desktop_c(196, 43, 28),
      panel: desktop_c(243, 243, 243),
      selection: desktop_c(204, 228, 247),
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
  permission_rules : Array[String] // 权限规则（permissions.rules）
  multi_agent : Bool // 多 Agent 协同（规划→执行→验证→审查）
  auto_verify : Bool // 协同流程中自动运行项目构建/测试
  executors : Int // 执行者数量上限（1-8，默认 CPU 逻辑核数；实际人数由任务数决定）
  max_fix_rounds : Int // 验证失败后的自动修复轮数
  planner_tool_rounds : Int // 规划阶段允许的工具调用轮次
  tool_rounds : Int // 单 Agent / 执行阶段单回合工具轮次上限
  plugin_disabled : Array[String] // 用户禁用的插件名
  // 外部平台集成（设置 → 集成）：按 provider id 存开关/镜像/字段值，
  // 新增集成无需再改 UiPrefs 结构。
  integration_enabled : Map[String, Bool] // id -> 是否启用
  integration_mirror : Map[String, Bool] // id -> 是否镜像到会话列表
  integration_values : Map[String, String] // "id/field" -> 配置值
  // 输入区权限：workspace = 仅允许在工作区内修改；full = 完全权限。
  permission_mode : String
  // 会话（上下文压缩）设置：表驱动（见 settings_spec.mbt）。
  // 键 -> 字符串值；新增一项只需在 desktop_context_specs() 里加一行。
  context : Map[String, String]
  // 调试日志开关（mooncoder-ui.json 顶层 debug_log，默认 false = 只记 INFO）。
  debug_log : Bool
}

///|
/// 面板高度：按内容自适应，窗口内留 40px 边距，最小 420。
fn desktop_settings_panel_height(state_h : Double, section_h : Double) -> Double {
  desktop_clamp(78.0 + section_h + 66.0, 420.0, state_h - 40.0)
}

///|
/// 正文最大滚动量：内容底（py+78+section_h）超出正文视口底（py+panel_h-66）
/// 的像素数。0 = 不需要滚动（默认窗口下各分区都放得下）。
fn desktop_settings_scroll_max(section_h : Double, panel_h : Double) -> Double {
  ((78.0 + section_h) - (panel_h - 66.0)).clamp(min=0.0, max=100000.0)
}

///|
/// 设置弹窗几何：面板尺寸 + 正文可视区 + 最大滚动量。
/// emit（绘制）、滚轮（滚动量）与 scene（裁剪链）共用这一份，避免三处各算
/// 一套导致「滚不到底 / 内容盖住底栏」。
priv struct SettingsMetrics {
  panel_w : Double
  panel_h : Double
  px : Double
  py : Double
  nav_w : Double
  body_top : Double
  body_bottom : Double
  max_scroll : Double
}

///|
/// 设置「模型」分区里按供应商聚合的模型下标（保持模型原有顺序）。
priv struct ProviderGroup {
  name : String
  indices : Array[Int]
}

///|
fn desktop_provider_groups(models : Array[String]) -> Array[ProviderGroup] {
  let groups : Array[ProviderGroup] = []
  for i, m in models {
    let p = desktop_model_provider(m)
    let mut found = false
    for g in groups {
      if g.name == p {
        g.indices.push(i)
        found = true
      }
    }
    if !found {
      groups.push(ProviderGroup::{ name: p, indices: [i] })
    }
  }
  groups
}

///|
/// 「获取可用模型」结果面板高度（与 emit 的绘制保持一致）。
fn desktop_settings_fetch_panel_height(rows_total : Int) -> Double {
  let rows_visible = rows_total.clamp(min=1, max=8)
  40.0 + rows_visible.to_double() * 32.0 + 44.0
}

///|
/// 供应商卡片高度：头部(34) + API 密钥行(30) + 模型列表头(32) + 模型行(50×N)
/// + 可选的内嵌获取结果面板 + 上下内边距(8+8)。
fn desktop_provider_card_height(
  model_count : Int,
  fetch_here : Bool,
  fetch_rows : Int,
) -> Double {
  let fetch_block = if fetch_here {
    12.0 + desktop_settings_fetch_panel_height(fetch_rows)
  } else {
    0.0
  }
  8.0 + 34.0 + 30.0 + 32.0 + model_count.to_double() * 50.0 + fetch_block + 8.0
}

///|
/// 设置「模型」分区正文总高度（顶部标题/按钮 36 + 各供应商卡片 + 底部提示 24）。
fn desktop_settings_models_height(
  models : Array[String],
  fetch_open : Bool,
  fetch_provider : String,
  fetch_rows : Int,
) -> Double {
  let groups = desktop_provider_groups(models)
  let mut h = 36.0
  if groups.length() == 0 {
    h += 44.0
  } else {
    for g in groups {
      let fetch_here = fetch_open && g.name == fetch_provider
      h += desktop_provider_card_height(
        g.indices.length(),
        fetch_here,
        if fetch_here { fetch_rows } else { 0 },
      ) + 10.0
    }
  }
  h + 24.0
}

///|
/// 编辑/添加表单高度（基础表单 + 可选的内嵌获取可用模型结果面板）。
fn desktop_settings_form_height(
  form_new : Bool,
  fetch_open : Bool,
  fetch_rows : Int,
) -> Double {
  let base = if form_new { 494.0 } else { 402.0 }
  let extra = if fetch_open {
    8.0 + desktop_settings_fetch_panel_height(fetch_rows)
  } else {
    0.0
  }
  base + extra
}

///|
fn desktop_settings_metrics(ctx : DesktopCtx) -> SettingsMetrics {
  let state = ctx.state.val
  let sd = ctx.settings.val
  let panel_w = (state.width - 64.0).clamp(min=640.0, max=760.0)
  let nav_w = 170.0
  // --- DSH 风格：左侧分区导航 + 右侧内容区，高度按分区内容自适应 ---
  let themes0 = desktop_themes()
  let chip_w0 = 92.0
  let chip_gap0 = 8.0
  let cw0 = panel_w - nav_w - 48.0
  let per_row = ((cw0 + chip_gap0) / (chip_w0 + chip_gap0)).to_int().clamp(min=1, max=10)
  let theme_rows0 = (themes0.length() + per_row - 1) / per_row
  let form_open0 = sd.edit_idx >= 0 || sd.form_new
  let visible_plugins0 = ctx.plugins.val.length().clamp(min=1, max=6)
  let section_h = match sd.section {
    0 =>
      20.0 +
      theme_rows0.to_double() * 36.0 + 8.0 +
      (16.0 + 16.0 + 36.0 + 12.0) + // 工作目录
      (16.0 + 16.0 + 36.0 + 12.0) + // 全局端点
      (16.0 + 16.0 + 36.0 + 12.0) + // 全局 Key
      52.0 + // 调试日志开关
      26.0 // 危险操作说明
    1 =>
      if form_open0 {
        // 表单模式：列表让位给完整表单，避免列表 + 表单把底栏顶掉。
        desktop_settings_form_height(
          sd.form_new,
          sd.fetch_open,
          sd.fetch_ids.length(),
        )
      } else {
        desktop_settings_models_height(
          sd.models,
          sd.fetch_open,
          sd.fetch_provider,
          sd.fetch_ids.length(),
        )
      }
    3 => 30.0 + 42.0 + visible_plugins0.to_double() * 56.0 + 52.0
    4 => 368.0
    // 集成分区：按 provider 数量与字段数动态计算
    5 => desktop_integration_section_height(cw0)
    // 会话分区：高度同样由设置表推导（新增一项不再改这里）
    6 => desktop_context_section_height()
    _ => desktop_permission_section_height(sd.permission_rules.length())
  }
  let panel_h = desktop_settings_panel_height(state.height, section_h)
  let px = ((state.width - panel_w) * 0.5).clamp(min=0.0, max=100000.0)
  let py = ((state.height - panel_h) * 0.5).clamp(min=0.0, max=100000.0)
  // 正文可视区：头部 72 / 底栏 66 之内（底栏有分隔线，固定不随滚动移动）
  let body_top = py + 72.0
  let body_bottom = py + panel_h - 66.0
  let max_scroll = desktop_settings_scroll_max(section_h, panel_h)
  {
    panel_w,
    panel_h,
    px,
    py,
    nav_w,
    body_top,
    body_bottom,
    max_scroll,
  }
}

///|
/// 权限分区高度：危险开关两行 + 权限规则列表（空态占一行）+ 输入行 + 提示。
/// 与 emit 侧布局共用同一份公式，规则增删后正文滚动量会立即跟着变。
fn desktop_permission_section_height(rule_count : Int) -> Double {
  let rows = rule_count.clamp(min=1, max=10000)
  34.0 + 2.0 * 36.0 + 14.0 + 52.0 + rows.to_double() * 34.0 + 44.0 + 18.0 + 16.0
}

///|
fn desktop_settings_body_rect(m : SettingsMetrics) -> @primitives.Rect {
  desktop_rect(
    m.px + m.nav_w + 1.0,
    m.body_top,
    m.panel_w - m.nav_w - 2.0,
    (m.body_bottom - m.body_top).clamp(min=0.0, max=100000.0),
  )
}

///|
/// Editable copy of the UI preferences while the settings dialog is open.
priv struct SettingsDraft {
  theme : String
  base_url : String
  api_key : String
  model : String
  models : Array[String]
  new_model : String
  field : Int // -1 none / 0 base_url / 1 api_key / 2 new model / 3 workdir / 4 新权限规则 / 10..13 编辑表单
  field_caret : Int // 当前设置字段光标
  field_anchor : Int // 当前设置字段选择锚点
  list_scroll : Int
  notice : String
  section : Int // 0 通用 / 1 模型 / 2 权限
  workdir : String
  dangerous : Array[String]
  permission_rules : Array[String] // 权限规则草稿（permissions.rules）
  permission_rule_input : String // 权限分区「添加规则」输入框内容
  edit_idx : Int // -1 无 / >=0 正在编辑的模型条目下标
  form_new : Bool // true = 添加提供商表单，false = 编辑
  edit_provider : String
  edit_name : String
  edit_model : String
  edit_base : String
  edit_key : String
  form_auto_name : String // 由「获取可用模型」自动填入的显示名（用户手改后不再覆盖）
  multi_agent : Bool
  auto_verify : Bool
  executors : Int
  max_fix_rounds : Int
  planner_tool_rounds : Int
  tool_rounds : Int
  plugin_disabled : Array[String]
  integration_enabled : Map[String, Bool]
  integration_mirror : Map[String, Bool]
  integration_values : Map[String, String]
  context : Map[String, String] // 与 UiPrefs.context 同构（副本，取消不影响已保存值）
  debug_log : Bool // 调试日志开关草稿
  // 「获取可用模型」面板（只在设置草稿内有效，不落盘）
  fetch_open : Bool
  fetch_loading : Bool
  fetch_provider : String
  fetch_base : String
  fetch_key : String
  fetch_ids : Array[String]
  fetch_names : Array[String]
  fetch_checked : Array[Bool]
  fetch_note : String
}

///|
/// 旧版 integrations 段（feishu_* / weaver_* 平铺字段）迁移到通用 map，
/// 保证已有 mooncoder-ui.json 不丢配置。
fn desktop_load_legacy_integrations(
  prefs : UiPrefs,
  im : Map[String, @json.Json],
) -> Unit {
  let enabled = fn(id : String, key : String) {
    match im.get(key) {
      Some(@json.True) => prefs.integration_enabled.set(id, true)
      Some(@json.False) => prefs.integration_enabled.set(id, false)
      _ => ()
    }
  }
  let value = fn(id : String, field : String, key : String) {
    match im.get(key) {
      Some(@json.String(s)) => prefs.integration_values.set(id + "/" + field, s)
      _ => ()
    }
  }
  let mirror = fn(id : String, key : String) {
    match im.get(key) {
      Some(@json.True) => prefs.integration_mirror.set(id, true)
      Some(@json.False) => prefs.integration_mirror.set(id, false)
      _ => ()
    }
  }
  enabled("feishu", "feishu_enabled")
  value("feishu", "app_id", "feishu_app_id")
  value("feishu", "app_secret", "feishu_app_secret")
  mirror("feishu", "feishu_mirror")
  enabled("weaveroa", "weaver_enabled")
  value("weaveroa", "api_url", "weaver_api_url")
  value("weaveroa", "ws_url", "weaver_ws_url")
  value("weaveroa", "username", "weaver_username")
  value("weaveroa", "password", "weaver_password")
  value("weaveroa", "user_id", "weaver_user_id")
  // 旧的 weaver_corp_id 语义就是账号切换目标，先迁移再用新键覆盖
  value("weaveroa", "account_id", "weaver_corp_id")
  value("weaveroa", "account_id", "weaver_account_id")
  mirror("weaveroa", "weaver_mirror")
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
fn desktop_clone_bool_map(m : Map[String, Bool]) -> Map[String, Bool] {
  let out : Map[String, Bool] = Map([])
  for k, v in m {
    out.set(k, v)
  }
  out
}

///|
fn desktop_clone_str_map(m : Map[String, String]) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  for k, v in m {
    out.set(k, v)
  }
  out
}

///|
/// 集成的默认镜像策略：新平台默认镜像到会话列表（与旧行为一致）。
fn desktop_integration_mirror_default() -> Bool {
  true
}

///|
fn desktop_ui_integration_enabled(ui : UiPrefs, id : String) -> Bool {
  match ui.integration_enabled.get(id) {
    Some(v) => v
    None => false
  }
}

///|
fn desktop_ui_integration_mirror(ui : UiPrefs, id : String) -> Bool {
  match ui.integration_mirror.get(id) {
    Some(v) => v
    None => desktop_integration_mirror_default()
  }
}

///|
fn desktop_ui_integration_value(ui : UiPrefs, id : String, key : String) -> String {
  match ui.integration_values.get(id + "/" + key) {
    Some(v) => v
    None => ""
  }
}

///|
/// 解密失败的凭据字段（`"feishu/app_secret"`）。DPAPI 密文与用户的 Windows
/// 主密钥绑定：换机器、换账户（或换完整性级别）后永远解不开，只能重填。
/// 记下来是为了在启动集成时给出一句能照着做的提示，而不是拿密文去请求接口。
let g_secret_broken : Ref[Map[String, Bool]] = Ref(Map([]))

///|
/// 集成凭据：与模型 key 共用 DPAPI 密封（`dpapi1:<hex>`）。读侧兼容历史明文。
/// 解密失败返回空串 —— 绝不能把密文当明文用（会被原样发到平台接口，
/// 表现为“连接中断”，排查时看不到真正原因）。
fn desktop_integration_secret_plain(
  id : String,
  key : String,
  v : String,
) -> String {
  if v == "" {
    return ""
  }
  if @mooncoder.secret_is_sealed(v) {
    let plain = @mooncoder.secret_unprotect(v)
    if plain != "" {
      return plain
    }
    // 换机器/换用户/数据损坏：保留密文（下次保存时原样写回，不丢原始数据），
    // 但本次运行时视该字段为空，并记录位置供启动时提示。
    let slot = id + "/" + key
    let first = g_secret_broken.val.get(slot) is None
    g_secret_broken.val.set(slot, true)
    if first {
      @mooncoder.log_append(
        "集成凭据无法解密：" + slot +
        "（DPAPI 密文属于其他电脑/账户），请在设置中重新输入后保存",
      )
    }
    ""
  } else {
    // 明文 = 用户重新输入过（或历史明文配置），清掉此前的失败标记。
    g_secret_broken.val.remove(id + "/" + key)
    v
  }
}

///|
/// 某个平台是否有解不开的凭据字段，返回逗号分隔的字段名（无 = 空串）。
fn desktop_integration_broken_fields(id : String) -> String {
  let sb = StringBuilder()
  let fields = match @clients.integration_provider(id) {
    Some(p) => p.fields
    None => []
  }
  for f in fields {
    if g_secret_broken.val.get(id + "/" + f.key) is Some(_) {
      if sb.to_string() != "" {
        sb.write_string(", ")
      }
      sb.write_string(f.key)
    }
  }
  sb.to_string()
}

///|
fn desktop_integration_secret_sealed(v : String) -> String {
  if v == "" || @mooncoder.secret_is_sealed(v) {
    return v
  }
  let enc = @mooncoder.secret_protect(v)
  if enc == "" {
    g_pref_secret_fallback.val = true
    v
  } else {
    enc
  }
}

///|
fn desktop_draft_integration_enabled(sd : SettingsDraft, id : String) -> Bool {
  match sd.integration_enabled.get(id) {
    Some(v) => v
    None => false
  }
}

///|
fn desktop_draft_integration_mirror(sd : SettingsDraft, id : String) -> Bool {
  match sd.integration_mirror.get(id) {
    Some(v) => v
    None => desktop_integration_mirror_default()
  }
}

///|
fn desktop_draft_integration_value(
  sd : SettingsDraft,
  id : String,
  key : String,
) -> String {
  match sd.integration_values.get(id + "/" + key) {
    Some(v) => v
    None => ""
  }
}

///|
/// 保存时统一 trim，避免前后空格进入凭据。
///
/// 凭据字段的「留空」= 不修改：把盘上原有密文原样写回（包括解不开的那种）。
/// 否则用户在密文解不开时随手点一次保存，密文就被空串覆盖 —— 原始数据丢了，
/// 设置面板的「无法解密，请重新输入」红字也会跟着消失，看起来像配置莫名丢失。
fn desktop_trim_integration_values(
  sd : SettingsDraft,
  prefs : UiPrefs,
) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  for p in @clients.integration_providers() {
    for f in p.fields {
      let slot = p.id + "/" + f.key
      let v = desktop_draft_integration_value(sd, p.id, f.key).trim().to_owned()
      if f.secret {
        let stored = desktop_ui_integration_value(prefs, p.id, f.key)
        if v == "" && @mooncoder.secret_is_sealed(stored) {
          out.set(slot, stored)
        } else if v == "" {
          out.set(slot, "")
        } else if @mooncoder.secret_is_sealed(v) {
          out.set(slot, v)
        } else {
          // 用户重新输入了明文：恢复成功（标记清掉），落盘前统一密封
          g_secret_broken.val.remove(slot)
          out.set(slot, desktop_integration_secret_sealed(v))
        }
      } else {
        out.set(slot, v)
      }
    }
  }
  out
}

///|
/// 某个平台当前的字段值集合（供 create() 使用）。
fn desktop_integration_values_for(
  ui : UiPrefs,
  id : String,
) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  match @clients.integration_provider(id) {
    Some(p) =>
      for f in p.fields {
        let raw = desktop_ui_integration_value(ui, id, f.key)
        out.set(
          f.key,
          if f.secret {
            // 盘上是密文，客户端要的是明文（解不开 → 空 = 视为未配置）
            desktop_integration_secret_plain(id, f.key, raw)
          } else {
            raw
          },
        )
      }
    None => ()
  }
  out
}

///|
/// 设置面板里的「可编辑值」：已密封的凭据读成空 —— 输入框里既不该出现
/// `dpapi1:` 密文，也不该把明文摊在屏幕上；留空 = 不修改。
fn desktop_editable_integration_values(prefs : UiPrefs) -> Map[String, String] {
  let out = desktop_clone_str_map(prefs.integration_values)
  for p in @clients.integration_providers() {
    for f in p.fields {
      if f.secret &&
        @mooncoder.secret_is_sealed(
          desktop_ui_integration_value(prefs, p.id, f.key),
        ) {
        out.set(p.id + "/" + f.key, "")
      }
    }
  }
  out
}

///|
/// 集成字段的全局索引（设置面板复用同一个 field 光标状态）。
/// 从 20 开始，按 provider 顺序连续分配。
fn desktop_integration_field_index(id : String, key : String) -> Int {
  let mut idx = 20
  for p in @clients.integration_providers() {
    for f in p.fields {
      if p.id == id && f.key == key {
        return idx
      }
      idx += 1
    }
  }
  -1
}

///|
/// 反查字段索引对应的 (provider id, 字段 key, 是否密钥)。
fn desktop_integration_field_target(fidx : Int) -> (String, String, Bool)? {
  let mut idx = 20
  for p in @clients.integration_providers() {
    for f in p.fields {
      if idx == fidx {
        return Some((p.id, f.key, f.secret))
      }
      idx += 1
    }
  }
  None
}

///|
/// 集成分区的动态高度：标题/开关/字段 + 说明 + 镜像行（按内容宽度自动换行）。
fn desktop_integration_section_height(content_w : Double) -> Double {
  let mut h = 0.0
  // 与 emit 侧一致：宽面板字段两列排布
  let cols = if content_w >= 520.0 { 2 } else { 1 }
  for p in @clients.integration_providers() {
    let rows = (p.fields.length() + cols - 1) / cols
    h += 30.0 + 48.0 + rows.to_double() * 54.0
  }
  // 底部说明 + 镜像开关行
  h += 38.0
  let mut rows = 1
  let mut x = 120.0
  for p in @clients.integration_providers() {
    let w = desktop_text_width(p.name, 10.0) + 34.0
    if x + w > content_w && x > 0.0 {
      rows += 1
      x = 0.0
    }
    x += w + 8.0
  }
  h + (rows - 1).to_double() * 28.0 + 34.0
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
    permission_rules: desktop_clone_models(prefs.permission_rules),
    permission_rule_input: "",
    edit_idx: -1,
    form_new: false,
    edit_provider: "",
    edit_name: "",
    edit_model: "",
    edit_base: "",
    edit_key: "",
    form_auto_name: "",
    multi_agent: prefs.multi_agent,
    auto_verify: prefs.auto_verify,
    executors: prefs.executors,
    max_fix_rounds: prefs.max_fix_rounds,
    planner_tool_rounds: prefs.planner_tool_rounds,
    tool_rounds: prefs.tool_rounds,
    plugin_disabled: desktop_clone_models(prefs.plugin_disabled),
    integration_enabled: desktop_clone_bool_map(prefs.integration_enabled),
    integration_mirror: desktop_clone_bool_map(prefs.integration_mirror),
    integration_values: desktop_editable_integration_values(prefs),
    context: desktop_clone_str_map(prefs.context),
    debug_log: prefs.debug_log,
    fetch_open: false,
    fetch_loading: false,
    fetch_provider: "",
    fetch_base: "",
    fetch_key: "",
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
  }
}

///|
/// UI 配置读取路径：始终在 exe 旁（不再回退到某台机器上的固定绝对路径）。
fn desktop_ui_config_path(exe_dir : String) -> String {
  desktop_join_path(exe_dir, "mooncoder-ui.json")
}

///|
/// UI 配置写入路径：始终写 exe 旁（中文目录同样可写；首次运行即迁移到本目录）。
fn desktop_ui_config_write_path(exe_dir : String) -> String {
  desktop_join_path(exe_dir, "mooncoder-ui.json")
}

///|
/// Load prefs from `mooncoder-ui.json` and apply the persisted debug-log switch.
/// Every missing/malformed field falls back to defaults.
fn desktop_load_ui(exe_dir : String) -> UiPrefs {
  let prefs = desktop_load_ui_raw(exe_dir)
  @mooncoder.log_set_debug(prefs.debug_log)
  prefs
}

///|
/// Raw loader shared by `desktop_load_ui` (no global log switch side effect).
fn desktop_load_ui_raw(exe_dir : String) -> UiPrefs {
  let path = desktop_ui_config_path(exe_dir)
  // 并行执行者默认 = CPU 逻辑核数（1-8）
  let cpu_parts = desktop_tasks_scan_ints(@mooncoder.js_env_get("NUMBER_OF_PROCESSORS"))
  let ncpu = if cpu_parts.length() > 0 { cpu_parts[0] } else { 4 }
  let mut prefs = UiPrefs::{
    theme: "default",
    base_url: DEFAULT_BASE_URL,
    model: DEFAULT_MODEL,
    api_key: "",
    models: desktop_default_models(),
    workdir: "",
    dangerous: desktop_default_dangerous(),
    permission_rules: [],
    multi_agent: false,
    auto_verify: false,
    executors: ncpu.clamp(min=1, max=8),
    max_fix_rounds: 2,
    planner_tool_rounds: @mooncoder.DEFAULT_PLANNER_TOOL_ROUNDS,
    tool_rounds: @mooncoder.DEFAULT_MAX_TOOL_ROUNDS,
    plugin_disabled: [],
    integration_enabled: Map([]),
    integration_mirror: Map([]),
    integration_values: Map([]),
    permission_mode: "workspace",
    context: desktop_context_defaults(),
    debug_log: false,
  }
  let content = @mooncoder.js_read_file(path)
  if content.has_prefix("ERROR") ||
    !desktop_json_depth_ok(content, MAX_JSON_DEPTH) {
    return prefs
  }
  let parsed : @json.Json = try @json.parse(content) catch {
    _ => return prefs
  }
  match parsed {
    @json.Object(map) => {
      // 旧文件的明文 api_key 是否需要迁移（读入后立刻加密回写）
      let mut legacy_secret = false
      // 顶层标量 / 数组：表驱动（settings_spec.mbt 的 desktop_pref_specs）。
      // 新增一个字段只需在那张表里加一行，写盘 / 读盘共用同一张表。
      prefs = desktop_pref_apply_section(prefs, map, "")
      // 先应用调试日志开关，后面的 load 归一化等 debug 诊断才按新配置落盘。
      @mooncoder.log_set_debug(prefs.debug_log)
      // 旧文件兼容：schema_version <= 2 的 api_key 是明文。读入后立刻加密
      // 回写（见本函数末尾），用户不用重新输入密钥。
      if prefs.api_key == "" {
        match map.get("api_key") {
          Some(@json.String(sLegal)) if sLegal != "" => {
            prefs = { ..prefs, api_key: sLegal }
            legacy_secret = true
          }
          _ => ()
        }
      }
      // 权限：表驱动（dangerous 允许为空 = 全部免确认）
      match map.get("permissions") {
        Some(@json.Object(pm)) =>
          prefs = desktop_pref_apply_section(prefs, pm, "permissions")
        _ => ()
      }
      // 多 Agent 协同 / 自动验证：表驱动
      match map.get("collaboration") {
        Some(@json.Object(cm)) =>
          prefs = desktop_pref_apply_section(prefs, cm, "collaboration")
        _ => ()
      }
      // 插件启用覆盖（用户禁用名单）：表驱动
      match map.get("plugins") {
        Some(@json.Object(pm)) => prefs = desktop_pref_apply_section(prefs, pm, "plugins")
        _ => ()
      }
      // 外部平台集成（可插拔：旧格式兼容 + 新 clients 段）
      match map.get("integrations") {
        Some(@json.Object(im)) => {
          desktop_load_legacy_integrations(prefs, im)
          match im.get("clients") {
            Some(@json.Object(cm)) =>
              for spec in @clients.integration_providers() {
                match cm.get(spec.id) {
                  Some(@json.Object(entry)) => {
                    match entry.get("enabled") {
                      Some(@json.True) =>
                        prefs.integration_enabled.set(spec.id, true)
                      Some(@json.False) =>
                        prefs.integration_enabled.set(spec.id, false)
                      _ => ()
                    }
                    match entry.get("mirror") {
                      Some(@json.True) =>
                        prefs.integration_mirror.set(spec.id, true)
                      Some(@json.False) =>
                        prefs.integration_mirror.set(spec.id, false)
                      _ => ()
                    }
                    match entry.get("fields") {
                      Some(@json.Object(fm)) =>
                        for f in spec.fields {
                          match fm.get(f.key) {
                            Some(@json.String(s)) => {
                              // 原值原样保留（可能是 DPAPI 密文）：解不开也不能丢，
                              // 保存时要能原样写回，设置面板的红字提示也靠它。
                              prefs.integration_values.set(spec.id + "/" + f.key, s)
                              if f.secret {
                                // 只探测一次：解不开就在 g_secret_broken 留标记，
                                // 面板据此把标签标红（提示重新输入）。
                                let _ = desktop_integration_secret_plain(
                                  spec.id,
                                  f.key,
                                  s,
                                )
                              }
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
            _ => ()
          }
        }
        _ => ()
      }
      // 会话设置：表驱动解析（新增项只需改 desktop_context_specs）
      match map.get("context") {
        Some(@json.Object(cm)) =>
          prefs = { ..prefs, context: desktop_context_from_json(cm) }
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
      @mooncoder.log_debug("load 归一化: model=\{prefs.model} entries=\{prefs.models.length()}")
      for m in prefs.models {
        let dm = desktop_model_display(m)
        @mooncoder.log_debug("  entry: \{dm}")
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
      if legacy_secret {
        // 一次性迁移：立刻以 DPAPI 密文回写，下次启动文件里就没有明文了。
        desktop_save_ui(exe_dir, prefs)
        @mooncoder.log_append("ui.json: api_key 已从明文迁移为 DPAPI 加密")
      }
    }
    _ => ()
  }
  prefs
}

///|
///|
/// 整个 ui.json 的文本（不落盘）。`desktop_save_ui` 只负责原子写。
///
/// 单独抽出来是为了能在测试里直接 `@json.parse` 这份文本——审计 P2-5 引入
/// 表驱动后，这里一度把分区名拼成了 `,""permissions":{`（`json_escape` 自带
/// 引号），顶层首字段也漏了逗号，产出的是**非法 JSON**，而当时的往返测试自己
/// 拼了同样的串所以照样通过。序列化必须能被真实解析器验证。
fn desktop_ui_document(prefs : UiPrefs) -> String {
  let sb = StringBuilder()
  sb.write_string("{\"schema_version\":3")
  // 审计 P2：字段一律来自 settings_spec.mbt 的 desktop_pref_specs()。
  // 写与读共用同一张表 —— 新增设置只在表里加一行，两侧都不会漏。
  for section in desktop_pref_sections() {
    if section == "" {
      // 顶层字段紧跟在 schema_version 后面，首字段也要带逗号
      desktop_pref_write_section(sb, prefs, "", true)
    } else {
      sb.write_string(",")
      // json_escape 自带两侧引号，不能再手写一对
      sb.write_string(@mooncoder.json_escape(section))
      sb.write_string(":{")
      desktop_pref_write_section(sb, prefs, section, false)
      sb.write_string("}")
    }
  }
  // DPAPI 不可用（组策略禁掉）时的明文回落标记；正常路径不会出现这个键。
  if g_pref_secret_fallback.val {
    sb.write_string(",\"api_key_plain\":true")
  }
  // 外部平台集成：统一写 clients 段。旧的 feishu_* / weaver_* 平铺字段不再
  // 写出（读取侧仍兼容老文件），新增平台只认 clients。
  sb.write_string(",\"integrations\":{\"clients\":{")
  // 通用格式：新增平台自动落盘，无需再改这里。
  let mut first_provider = true
  for p in @clients.integration_providers() {
    if !first_provider {
      sb.write_string(",")
    }
    first_provider = false
    sb.write_string(@mooncoder.json_escape(p.id))
    sb.write_string(":{\"enabled\":")
    sb.write_string(
      if desktop_ui_integration_enabled(prefs, p.id) {
        "true"
      } else {
        "false"
      },
    )
    sb.write_string(",\"mirror\":")
    sb.write_string(
      if desktop_ui_integration_mirror(prefs, p.id) {
        "true"
      } else {
        "false"
      },
    )
    sb.write_string(",\"fields\":{")
    let mut first_field = true
    for f in p.fields {
      if !first_field {
        sb.write_string(",")
      }
      first_field = false
      sb.write_string(@mooncoder.json_escape(f.key))
      sb.write_string(":")
      let raw = desktop_ui_integration_value(prefs, p.id, f.key)
      sb.write_string(
        @mooncoder.json_escape(
          if f.secret {
            desktop_integration_secret_sealed(raw)
          } else {
            raw
          },
        ),
      )
    }
    sb.write_string("}}")
  }
  sb.write_string("}}")
  sb.write_string(",\"context\":{")
  sb.write_string(desktop_context_to_json(prefs.context))
  sb.write_string("}")
  sb.write_string("}")
  sb.to_string()
}

///|
fn desktop_save_ui(exe_dir : String, prefs : UiPrefs) -> Unit {
  let text = desktop_ui_document(prefs)
  // 原子写：含 API key，写中途崩溃不能留下半截配置（审计 P1-7）
  @mooncoder.js_write_file_atomic(desktop_ui_config_write_path(exe_dir), text)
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
/// Cached wrap result. The cache key is a stable message slot, so streaming
/// deltas replace one entry instead of allocating a full-text key per frame.
priv struct WrapEntry {
  text : String
  lines : Array[String]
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
fn desktop_build_session_summary(s : Session, upto : Int, cap : Int) -> String {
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
  let cap = cap.clamp(min=500, max=50000)
  if desktop_char_count(text) > cap {
    @mooncoder.js_substr(text, desktop_char_count(text) - cap, cap)
  } else {
    text
  }
}

///|
/// 摘要生成方式："model" 用当前模型压缩，其余一律走本地确定性抽取。
fn desktop_summary_mode(ui : UiPrefs) -> String {
  if desktop_ctx_raw(ui.context, "summary_mode") == "model" {
    "model"
  } else {
    "local"
  }
}

///|
/// 模型摘要的输入预算（字符）：待折叠原文拼成转录后超过该值就只留尾部。
const SUMMARY_INPUT_BUDGET : Int = 12000

///|
/// 待折叠消息 → 纯文本转录，作为模型摘要的输入。单条截断 1200 字符，
/// 总量超预算时保留尾部（越新越有信息量）。
fn desktop_fold_transcript(ctx : DesktopCtx, sid : Int, upto : Int) -> String {
  let sb = StringBuilder()
  let sessions = ctx.state.val.sessions
  let idx = desktop_session_index(ctx.state.val, sid)
  if idx >= 0 {
    let s = sessions[idx]
    let mut i = s.compressed_upto
    while i < upto && i < s.msgs.length() {
      let m = s.msgs[i]
      let body = m.text.trim().to_owned()
      if body != "" && m.role != "sys" {
        if m.agent != "" {
          sb.write_string("[" + m.agent + "] ")
        } else if m.role == "user" {
          sb.write_string("用户: ")
        } else {
          sb.write_string("助手: ")
        }
        sb.write_string(desktop_clip_chars(body, 1200))
        sb.write_string("\n")
      }
      i += 1
    }
  }
  let text = sb.to_string()
  let n = desktop_char_count(text)
  if n > SUMMARY_INPUT_BUDGET {
    @mooncoder.js_substr(text, n - SUMMARY_INPUT_BUDGET, SUMMARY_INPUT_BUDGET)
  } else {
    text
  }
}

///|
/// 模型摘要提示词。已有摘要作为"更早的对话"一并交给模型，多轮压缩不丢信息。
fn desktop_model_summary_prompt(
  prev : String,
  transcript : String,
  cap : Int,
) -> (String, String) {
  let system = "你是会话压缩器。把用户给出的较早对话压缩成一段中文摘要，供后续对话作为背景。" +
    "要求：1) 保留用户目标与约束、已确认的决定、关键文件路径与代码片段、执行过的命令、未完成事项；" +
    "2) 删除寒暄、重复与过程性废话；3) 只输出摘要正文，不要标题、不要额外解释；" +
    "4) 全文不超过 " + cap.to_string() + " 字。"
  let user = if prev == "" {
    "【需要压缩的对话】\n" + transcript
  } else {
    "【已有摘要（更早的对话）】\n" + prev + "\n\n【需要压缩的对话】\n" + transcript
  }
  (system, user)
}

///|
/// 模型摘要收尾：去空白并按上限截断（摘要的开头最有价值，保留头部）。
fn desktop_fit_summary(text : String, cap : Int) -> String {
  let t = text.trim().to_owned()
  let cap = cap.clamp(min=500, max=50000)
  if desktop_char_count(t) > cap {
    @mooncoder.js_substr(t, 0, cap) + "…"
  } else {
    t
  }
}

///|
/// 本地确定性摘要（给定会话与折叠边界）。
fn desktop_local_summary_for(ctx : DesktopCtx, sid : Int, upto : Int, cap : Int) -> String {
  let idx = desktop_session_index(ctx.state.val, sid)
  if idx < 0 {
    ""
  } else {
    desktop_build_session_summary(ctx.state.val.sessions[idx], upto, cap)
  }
}

///|
/// 把摘要落回会话。期间若压缩进度已被推进（并发的另一轮先完成）则放弃本次
/// 结果，保证 compressed_upto 永远不回退、摘要不被旧内容覆盖。
fn desktop_apply_summary(
  ctx : DesktopCtx,
  sid : Int,
  upto : Int,
  summary : String,
) -> Bool {
  if summary == "" {
    return false
  }
  let idx = desktop_session_index(ctx.state.val, sid)
  if idx < 0 {
    return false
  }
  let s = ctx.state.val.sessions[idx]
  if upto <= s.compressed_upto {
    return false
  }
  s.summary = summary
  s.compressed_upto = upto
  true
}

///|
/// 压缩某会话的早期消息（不判断阈值，由调用方决定时机）。
/// 返回 0 = 无可压缩内容 / 1 = 已用本地摘要完成 / 2 = 已排队模型摘要。
fn desktop_compress_session(ctx : DesktopCtx, sid : Int) -> Int {
  let ui = ctx.ui.val
  let keep = desktop_ctx_int(ui.context, "keep_recent")
  let cap = desktop_ctx_int(ui.context, "summary_cap")
  let idx = desktop_session_index(ctx.state.val, sid)
  if idx < 0 {
    return 0
  }
  let s = ctx.state.val.sessions[idx]
  let upto = (s.msgs.length() - keep).clamp(min=0, max=s.msgs.length())
  if upto <= s.compressed_upto {
    return 0
  }
  let prev = s.summary
  let total = desktop_session_chars(s.msgs) + desktop_char_count(s.summary)
  // ---- 模型摘要：后台一次非流式请求，失败回落本地摘要 ----
  if desktop_summary_mode(ui) == "model" {
    match desktop_ui_config(ctx) {
      Some(cfg) =>
        match ctx.tg {
          Some(tg) => {
            let transcript = desktop_fold_transcript(ctx, sid, upto)
            tg.spawn_bg(
              async fn() {
                let (sys, usr) = desktop_model_summary_prompt(prev, transcript, cap)
                let summary = match @mooncoder.model_summary_once(cfg, sys, usr) {
                  Ok(t) => desktop_fit_summary(t, cap)
                  Err(e) => {
                    @mooncoder.log_append(
                      "模型摘要失败，回落本地摘要: sid=\{sid} \{e}",
                    )
                    desktop_local_summary_for(ctx, sid, upto, cap)
                  }
                }
                if desktop_apply_summary(ctx, sid, upto, summary) {
                  @mooncoder.log_append(
                    "会话压缩(模型): sid=\{sid} 折叠 \{upto} 条，摘要 \{desktop_char_count(summary)} 字",
                  )
                  desktop_persist_sessions(ctx)
                  desktop_repaint(ctx)
                }
              },
              no_wait=true,
              allow_failure=true,
            )
            @mooncoder.log_append("会话压缩(模型): sid=\{sid} 已排队，待摘要返回")
            return 2
          }
          None => ()
        }
      None => ()
    }
  }
  // ---- 本地摘要：同步完成，离线可用 ----
  let summary = desktop_local_summary_for(ctx, sid, upto, cap)
  if desktop_apply_summary(ctx, sid, upto, summary) {
    @mooncoder.log_append(
      "会话压缩: sid=\{sid} 折叠前 \{upto} 条，摘要 \{desktop_char_count(summary)} 字，总字符 \{total}",
    )
    1
  } else {
    0
  }
}

///|
/// 会话过大时自动压缩：把较早消息折叠成摘要，最近 N 条保留原文。
/// 原始消息仍完整保留在会话记录里（转录区可查看），只是不再全部发给模型。
fn desktop_maybe_compress(ctx : DesktopCtx, session_id : Int) -> Unit {
  if !desktop_ctx_bool(ctx.ui.val.context, "auto_compress") {
    return
  }
  let threshold = desktop_ctx_int(ctx.ui.val.context, "threshold")
  let idx = desktop_session_index(ctx.state.val, session_id)
  if idx < 0 {
    return
  }
  let total = desktop_session_chars(ctx.state.val.sessions[idx].msgs) +
    desktop_char_count(ctx.state.val.sessions[idx].summary)
  if total <= threshold {
    return
  }
  ignore(desktop_compress_session(ctx, session_id))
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
/// 某个父会话是否处于折叠状态（默认展开）。
fn desktop_sidebar_collapsed(collapsed : Map[Int, Bool], id : Int) -> Bool {
  match collapsed.get(id) {
    Some(v) => v
    None => false
  }
}

///|
/// 递归收集某会话的所有后代（按数组顺序），depth 从 1 开始。
/// 父会话已折叠且未处于搜索展开状态时，跳过其整棵子树。
fn desktop_collect_children(
  sessions : Array[Session],
  pid : Int,
  depth : Int,
  collapsed : Map[Int, Bool],
  expand_all : Bool,
  out : Array[(Int, Int)],
  visited : Map[Int, Bool],
) -> Unit {
  // 防御性上限：即使运行期数据被外部因素破坏成环/超深，也绝不无限递归。
  if depth > 64 || out.length() >= 5000 {
    return
  }
  for i, s in sessions {
    if s.parent == pid && !desktop_map_has_int(visited, i) {
      visited.set(i, true)
      out.push((i, depth))
      if expand_all || !desktop_sidebar_collapsed(collapsed, s.id) {
        desktop_collect_children(
          sessions,
          s.id,
          depth + 1,
          collapsed,
          expand_all,
          out,
          visited,
        )
      }
    }
  }
}

///|
/// 侧栏完整树（父子顺序 + 折叠）：不做搜索过滤，供工作区分组复用。
fn desktop_sidebar_tree(
  sessions : Array[Session],
  collapsed : Map[Int, Bool],
  expand_all : Bool,
) -> Array[(Int, Int)] {
  let order : Array[(Int, Int)] = []
  let visited : Map[Int, Bool] = Map([])
  for i, s in sessions {
    if s.parent == 0 && !desktop_map_has_int(visited, i) {
      visited.set(i, true)
      order.push((i, 0))
      // 父会话折叠时整棵子树都不收集（否则 caret 变了但子会话还在）。
      if expand_all || !desktop_sidebar_collapsed(collapsed, s.id) {
        desktop_collect_children(
          sessions,
          s.id,
          1,
          collapsed,
          expand_all,
          order,
          visited,
        )
      }
    }
  }
  // 孤立子会话（父已不存在）仍按根级别显示，避免会话“消失”。
  for i, s in sessions {
    if s.parent != 0 && desktop_session_index_in(sessions, s.parent) < 0 &&
      !desktop_map_has_int(visited, i) {
      visited.set(i, true)
      order.push((i, 0))
    }
  }
  order
}

///|
/// 按 id 查找会话下标（找不到返回 -1）。
fn desktop_session_index_in(sessions : Array[Session], id : Int) -> Int {
  let mut idx = -1
  for i, s in sessions {
    if s.id == id {
      idx = i
    }
  }
  idx
}

fn desktop_session_index(st : AppState, id : Int) -> Int {
  desktop_session_index_in(st.sessions, id)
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
  ctx.workspace_browse_path.val = wd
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
/// - 之后只带最近的消息（条数与字符上限由设置 → 上下文决定；0 表示不限制），
///   单条超长截断。
fn desktop_history_msgs(s : Session, max_msgs : Int, max_chars : Int) -> Array[@mooncoder.Msg] {
  let entries : Array[(String, String)] = []
  for i, m in s.msgs {
    if i < s.compressed_upto {
      continue
    }
    entries.push((m.role, m.text))
  }
  let lim_msgs = if max_msgs <= 0 { 1000000 } else { max_msgs }
  let lim_chars = if max_chars <= 0 { 100000000 } else { max_chars }
  let recent = @mooncoder.build_history_msgs(
    entries,
    max_msgs=lim_msgs,
    max_chars=lim_chars,
  )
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
priv struct ConfirmReq {
  name : String
  args : String
  decision : Ref[Int] // 0 等待 / 1 允许 / 2 总是允许 / 3 拒绝
}

///|
priv struct AppState {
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
priv struct UiLayout {
  input_rect : @primitives.Rect
  input_track_rect : @primitives.Rect // 输入框滚动条轨道
  input_thumb_rect : @primitives.Rect // 输入框滚动条 thumb
  input_line_rects : Array[(Int, String, @primitives.Rect)] // 每行文本命中区（起始偏移, 行文本, rect）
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
  reasoning_headers : Array[(Int, @primitives.Rect)] // 思考过程折叠头（msg 索引）
  tool_headers : Array[(Int, @primitives.Rect)] // 工具调用折叠头（msg 索引）
  att_rect : @primitives.Rect // 附件按钮（输入区左侧）
  inp_ws_rect : @primitives.Rect // 工作区下拉按钮（输入区）
  inp_model_rect : @primitives.Rect // 模型下拉按钮（输入区）
  inp_perm_rect : @primitives.Rect // 权限模式按钮（输入区）
  perm_panel_items : Array[(Int, @primitives.Rect)] // 权限模式候选（0 工作区 / 1 完全）
  perm_panel_rect : @primitives.Rect
  ws_panel_items : Array[(Int, @primitives.Rect)] // 子目录候选
  ws_panel_rect : @primitives.Rect
  model_panel_items : Array[(Int, @primitives.Rect)] // 输入区模型候选
  model_panel_rect : @primitives.Rect
  model_search_rect : @primitives.Rect // 模型下拉顶部搜索框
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
  sidebar_new_ws_rect : @primitives.Rect // 侧栏新建工作区
  sidebar_search_icon_rect : @primitives.Rect // 侧栏搜索图标（聚焦搜索框）
  sidebar_ws_toggle_rects : Array[(String, @primitives.Rect)] // 工作区分组折叠
  sidebar_ws_new_rects : Array[(String, @primitives.Rect)] // 工作区头「＋」新建会话（工作区路径, 命中区）
  sidebar_menu_rects : Array[(Int, @primitives.Rect)] // 侧栏菜单（0 插件 / 1 自动化任务 / 2 更多）
  sidebar_more_rects : Array[(Int, @primitives.Rect)] // 「更多」弹出项（0 浏览更多插件 / 1 创建你的插件）
  sidebar_list_rect : @primitives.Rect // 侧栏会话列表视口
  sidebar_track_rect : @primitives.Rect // 侧栏会话列表滚动条轨道
  sidebar_thumb_rect : @primitives.Rect // 侧栏会话列表滚动条 thumb
  sidebar_scrollable : Int // 侧栏可滚动条目数
  sidebar_toggle_rects : Array[(Int, @primitives.Rect)] // 子会话折叠/展开（父会话 id）
  workspace_refresh_rect : @primitives.Rect // 工作区刷新按钮
  workspace_pick_rect : @primitives.Rect // 工作区：选择目录按钮
  workspace_back_rect : @primitives.Rect // 工作区：返回上级目录
  workspace_root_rect : @primitives.Rect // 工作区：返回代理工作区根目录
  workspace_file_rects : Array[(String, @primitives.Rect)] // 工作区文件/文件夹点击
  queue_rect : @primitives.Rect // 待发送消息队列区域（输入框上方）
  queue_remove_rects : Array[(Int, @primitives.Rect)] // 队列卡片 ✕（队列内下标）
  queue_edit_rects : Array[(Int, @primitives.Rect)] // 队列卡片 ✎ 编辑
  queue_send_rects : Array[(Int, @primitives.Rect)] // 队列卡片 ➤ 立即发送
  model_manage_rect : @primitives.Rect // 模型下拉里的“管理模型…”
  settings_nav_rects : Array[(Int, @primitives.Rect)] // 分区导航
  settings_card_edit_rects : Array[(Int, @primitives.Rect)] // 模型卡片「编辑」
  settings_provider_del_rects : Array[(String, @primitives.Rect)] // 供应商卡片「删除」（按 provider 名删除整组）
  settings_toggle_rects : Array[(String, @primitives.Rect)] // 权限开关
  settings_rule_del_rects : Array[(Int, @primitives.Rect)] // 权限规则「删除」（规则下标, 命中区）
  settings_rule_add_rect : @primitives.Rect // 权限规则「添加规则」按钮
  settings_plugin_toggle_rects : Array[(Int, @primitives.Rect)] // 插件启用开关
  settings_plugin_reload_rect : @primitives.Rect // 插件：重新扫描
  settings_plugin_open_rect : @primitives.Rect // 插件：打开插件目录
  settings_plugin_sample_rect : @primitives.Rect // 插件：创建示例插件
  settings_mode_toggle_rects : Array[(String, @primitives.Rect)] // 协作模式开关
  settings_exec_minus_rect : @primitives.Rect // 并行执行者数 −
  settings_exec_plus_rect : @primitives.Rect // 并行执行者数 ＋
  settings_rounds_minus_rect : @primitives.Rect // 修复轮数 −
  settings_rounds_plus_rect : @primitives.Rect // 修复轮数 ＋
  settings_planner_minus_rect : @primitives.Rect // 规划工具轮次 −
  settings_planner_plus_rect : @primitives.Rect // 规划工具轮次 ＋
  settings_tool_minus_rect : @primitives.Rect // 工具轮次上限 −
  settings_tool_plus_rect : @primitives.Rect // 工具轮次上限 ＋
  settings_context_step_rects : Array[(String, Int, @primitives.Rect)] // 上下文压缩步进器（键, +1/-1, 命中区）
  settings_openfile_rect : @primitives.Rect // 打开配置文件
  settings_edit_save_rect : @primitives.Rect // 编辑表单保存
  settings_edit_cancel_rect : @primitives.Rect // 编辑表单取消
  att_remove_rects : Array[(Int, @primitives.Rect)] // 附件 chip ✕ 移除命中区
  delgen_stop_rect : @primitives.Rect // 删除生成中会话确认：停止并删除
  delgen_cancel_rect : @primitives.Rect // 删除生成中会话确认：取消
  settings_preset_rects : Array[(Int, @primitives.Rect)] // 添加表单的提供商预设
  settings_list_rect : @primitives.Rect // 模型卡片列表区域（滚轮）
  settings_body_rect : @primitives.Rect // 设置正文可视区（内部滚动 + 裁剪）
  settings_close_rect : @primitives.Rect
  settings_field_rects : Array[(Int, @primitives.Rect)] // 0 端点 / 1 key / 2 新模型
  settings_theme_rects : Array[(Int, @primitives.Rect)]
  settings_model_rects : Array[(Int, @primitives.Rect)]
  settings_model_del_rects : Array[(Int, @primitives.Rect)]
  settings_add_rect : @primitives.Rect
  settings_fetch_rects : Array[(String, @primitives.Rect)] // 各供应商卡片「获取可用模型」按钮（provider, 命中区）
  settings_form_fetch_rect : @primitives.Rect // 编辑/添加表单「获取可用模型」按钮
  settings_fetch_item_rects : Array[(Int, @primitives.Rect)] // 获取结果勾选行
  settings_fetch_all_rect : @primitives.Rect // 「添加所选」按钮
  settings_fetch_close_rect : @primitives.Rect // 关闭获取结果面板
  settings_save_rect : @primitives.Rect
  settings_cancel_rect : @primitives.Rect
  tasks_panel_rect : @primitives.Rect // 自动化任务弹窗面板
  tasks_panel_close_rect : @primitives.Rect // 弹窗右上角 ✕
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
  tasks_dd_item_rects : Array[(Int, @primitives.Rect)] // 任务下拉选项
  tasks_list_rect : @primitives.Rect // 任务列表滚轮区
}

///|
fn desktop_default_layout() -> UiLayout {
  UiLayout::{
    input_rect: desktop_rect(0.0, 0.0, 1.0, 1.0),
    input_track_rect: desktop_rect(0.0, 0.0, 1.0, 1.0),
    input_thumb_rect: desktop_rect(0.0, 0.0, 1.0, 1.0),
    input_line_rects: [],
    msg_line_rects: [],
    send_rect: desktop_rect(0.0, 0.0, 1.0, 1.0),
    msgs_rect: desktop_rect(0.0, 0.0, 1.0, 1.0),
    track_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    thumb_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    scrollable: 0,
    dropdown_items: [],
    panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tb_sessions_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tb_workspace_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_items: [],
    sidebar_del_rects: [],
    reasoning_headers: [],
    tool_headers: [],
    att_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    inp_ws_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    inp_model_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    inp_perm_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    perm_panel_items: [],
    perm_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    ws_panel_items: [],
    ws_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    model_panel_items: [],
    model_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    model_search_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    confirm_allow_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    confirm_always_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    confirm_deny_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    exit_stop_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    exit_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    help_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    help_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    quick_prompts: [],
    welcome_actions: [],
    tb_settings_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    menu_rects: [],
    sidebar_new_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_refresh_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_search_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_new_ws_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_search_icon_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_ws_toggle_rects: [],
    sidebar_ws_new_rects: [],
    sidebar_menu_rects: [],
    sidebar_more_rects: [],
    sidebar_list_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_track_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_thumb_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_scrollable: 0,
    sidebar_toggle_rects: [],
    workspace_refresh_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    workspace_pick_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    workspace_back_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    workspace_root_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    workspace_file_rects: [],
    queue_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    queue_remove_rects: [],
    queue_edit_rects: [],
    queue_send_rects: [],
    model_manage_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_nav_rects: [],
    settings_card_edit_rects: [],
    settings_provider_del_rects: [],
    settings_toggle_rects: [],
    settings_rule_del_rects: [],
    settings_rule_add_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_plugin_toggle_rects: [],
    settings_plugin_reload_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_plugin_open_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_plugin_sample_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_mode_toggle_rects: [],
    settings_exec_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_exec_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_rounds_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_rounds_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_planner_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_planner_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_tool_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_tool_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_context_step_rects: [],
    settings_openfile_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_edit_save_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_edit_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    att_remove_rects: [],
    delgen_stop_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    delgen_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_preset_rects: [],
    settings_list_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_body_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_field_rects: [],
    settings_theme_rects: [],
    settings_model_rects: [],
    settings_model_del_rects: [],
    settings_add_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_fetch_rects: [],
    settings_form_fetch_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_fetch_item_rects: [],
    settings_fetch_all_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_fetch_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_save_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_panel_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_tab_rects: [],
    tasks_search_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_new_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_empty_new_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_item_rects: [],
    tasks_del_rects: [],
    tasks_toggle_rects: [],
    tasks_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_create_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_field_rects: [],
    tasks_loc_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_ws_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_repeat_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_tz_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_dd_item_rects: [],
    tasks_list_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
  }
}

///|
/// Shared UI/loop context, mutated only from the main thread
/// (all MoonBit code runs on the main thread under the external event loop).
priv struct DesktopCtx {
  host : &DesktopHost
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
  scroll_total_cache : Ref[Int] // 上次 clamp 时的转录总行数（新行增长时补偿回看偏移）
  input_scroll_grab : Ref[Double?] // 输入框滚动条 thumb 拖拽（grab 时 thumb 内 y 偏移比例）
  wrap_cache : Ref[Map[String, WrapEntry]]
  cursor_kind : Ref[Int] // 0 arrow, 1 hand, 2 text
  sidebar_open : Ref[Bool]
  workspace_open : Ref[Bool]
  workspace_files : Ref[Array[String]]
  workspace_path : Ref[String] // 代理工作目录（真正影响 tool cwd / list_dir）
  workspace_browse_path : Ref[String] // 工作区面板浏览路径（只读浏览，不改变 cwd）
  workspace_dirs : Ref[Array[String]] // 输入区工作区下拉的子目录候选
  panel_open : Ref[Int] // 0 关 / 1 工作区子目录下拉 / 2 输入区模型下拉 / 3 权限模式下拉
  model_query : Ref[String] // 输入区模型下拉顶部搜索词（仅面板打开时有效）
  settings_open : Ref[Bool]
  settings : Ref[SettingsDraft]
  plugins : Ref[Array[@plugin.Plugin]] // 已发现插件（工作目录 + exe 目录）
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
  more_menu_open : Ref[Bool] // 侧栏「更多」弹出菜单
  last_timer_sec : Ref[Int] // last rendered busy-seconds value
  last_wake_ms : Ref[Double] // repaint wake throttle (ms)
  poll_count : Ref[Int] // poll invocations (loop-liveness diagnostics)
  pending_confirm : Ref[ConfirmReq?] // 进行中的危险操作确认（None = 无）
  confirm_lock : Ref[Bool] // 串行化确认弹窗：并行执行者不能互相覆盖 pending_confirm
  session_allow : Ref[Map[String, Bool]] // 本会话"总是允许"名单（仅内存）
  exit_confirm_open : Ref[Bool] // busy 中点 ✕ 的退出确认对话框
  resize_pending : Ref[Bool] // Resized 风暴节流：有待应用的新尺寸
  last_resize_ms : Ref[Double] // 最近一次 Resized 时间戳
  err_dumped : Ref[Bool] // present 失败时一次性导出诊断
  present_busy_seen : Ref[Int] // 距上次打日志累计的 present busy 次数
  present_busy_last_ms : Ref[Double] // 上次记录 present busy 的时间
  present_retry_at : Ref[Double] // 非 busy present 失败后的下次重试时间（避免黑屏定格/空转）戳
  ime_logged : Ref[Bool] // IME FFI 异常返回只记一次日志
  blink_phase : Ref[Int] // 输入光标闪烁相位（驱动重绘）
  input_drag : Ref[Bool] // 输入框内拖动选择
  msg_drag : Ref[Bool] // 消息区拖动选择
  sidebar_scroll : Ref[Int] // 侧栏会话列表滚轮偏移（跳过的条目数）
  sidebar_scroll_drag : Ref[Double?] // 侧栏滚动条 thumb 拖拽内的 grab 偏移
  sidebar_collapsed : Ref[Map[Int, Bool]] // 子会话折叠状态（父会话 id → 是否收起）
  workspace_collapsed : Ref[Map[String, Bool]] // 工作区分组折叠（workdir 小写 → 是否收起）
  session_queue : Ref[Array[(Int, String)]] // 生成中排队消息（会话 id, 文本），仅内存
  last_session_save : Ref[Double] // H3: 流式节流持久化时间戳
  settings_drag : Ref[Bool] // 设置字段拖选进行中
  settings_scroll : Ref[Double] // 设置正文滚动偏移（像素，0 = 顶部）
  delete_gen_pending : Ref[Int] // 删除生成中会话的确认对话框（会话下标）
  desktop_bg_hint_shown : Ref[Bool] // 「任务已转入后台」提示仅首次
  mut tg : @async.TaskGroup?
}

///|
/// gpui host loop integration for the MoonBit async runtime.
priv struct GpuiLoop {
  ctx : DesktopCtx
}

///|
/// 唤醒 UI 消息线程（审计 P1-1）：纯 C FFI，不读全局、不分配、不做任何
/// MoonBit 引用计数——跨线程唤醒回调的契约要求如此（见 desktop_stub.c）。
extern "C" fn mc_ui_bind_wake() -> Unit = "mc_ui_bind_wake"

///|
extern "C" fn mc_ui_wake() -> Unit = "mc_ui_wake"

///|
fn[T] desktop_required(result : Result[T, @diagnostics.FrameworkError]) -> T {
  match result {
    Ok(value) => value
    Err(error) => abort("\{error.operation()}: \{error.code().label()}")
  }
}

///|
/// 构造矩形，**永不 panic**（审计 P0：窗口缩到很窄时 `Rect::new(..).unwrap()`
/// 直接 abort，退出码 0xC0000409）。
///
/// `Rect::new` 对负数尺寸 / NaN / 溢出都返回 Err，而布局里到处是
/// `a - b`、`w - 240` 这类会随窗口宽度变负的表达式：一旦用户把窗口拖窄，
/// unwrap 就变成整进程崩溃。这里把非法尺寸收敛为 0（宽高各自 clamp），
/// 退化矩形不会命中、也不会被 push_quad / emit_text 发射（它们本身也过滤
/// 非正尺寸），所以视觉上等于「这块不画」，而不是崩掉。
fn desktop_rect(x : Double, y : Double, w : Double, h : Double) -> @primitives.Rect {
  let safe_w = if w.is_nan() || w < 0.0 { 0.0 } else { w }
  let safe_h = if h.is_nan() || h < 0.0 { 0.0 } else { h }
  match @primitives.Rect::new(x, y, safe_w, safe_h) {
    Ok(rect) => rect
    // 原点非有限 / 右下边界溢出：退化成零矩形（同样不发射、不命中）
    Err(_) => @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap()
  }
}

///|
/// 区间收敛，**永不 panic**（审计 P0：`clamp(min>max)` 会触发 PanicError）。
///
/// MoonBit 的 `Double::clamp` 在 `min > max` 时直接 panic。布局里到处是
/// `clamp(min=content_left, max=content_right)` 这类「上下界都来自视口尺寸」
/// 的写法：窗口被拖窄后上界会小于下界，于是整进程崩溃（实测 280×780 必崩）。
/// 这里把空区间退化为下界，语义是「挤不下就贴最小可用位置」。
fn desktop_clamp(v : Double, lo : Double, hi : Double) -> Double {
  if hi < lo {
    lo
  } else if v.is_nan() {
    lo
  } else {
    v.clamp(min=lo, max=hi)
  }
}

///|
/// 整数版区间收敛（同理：空区间退化为下界，永不 panic）。
fn desktop_clampi(v : Int, lo : Int, hi : Int) -> Int {
  if hi < lo {
    lo
  } else if v < lo {
    lo
  } else if v > hi {
    hi
  } else {
    v
  }
}

///|
/// 视口尺寸的兜底值：只在宿主报上来的尺寸非法（0 / 负数 / NaN）时使用。
const MIN_VIEW_W : Double = 480.0
const MIN_VIEW_H : Double = 380.0

///|
/// 逻辑视口尺寸 = 宿主报上来的客户区尺寸，非法值才兜底。
///
/// 审计 P2-4 第一版曾经把视口**放大**到 480×380（"最小视口"），想让小窗口
/// 里的布局仍有可用宽度。那是个陷阱：视口一旦大于真实客户区，`present`
/// 画到的是一块比窗口更大的面，窗口缩到 464 宽之后整屏就停在旧帧上不再
/// 更新（实测：resize 后截图永远是最初 1180 宽的画面被裁一角）。
/// 所以这里**不再放大**——小尺寸靠布局自身的下界兜底（P0 的 `desktop_rect`
/// / `desktop_clamp`，以及 `input_top` 的下界），视口永远等于真实客户区。
fn desktop_view_size(width : Double, height : Double) -> (Double, Double) {
  let w = if !(width > 0.0) || width.is_nan() {
    MIN_VIEW_W
  } else {
    width
  }
  let h = if !(height > 0.0) || height.is_nan() {
    MIN_VIEW_H
  } else {
    height
  }
  (w, h)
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
/// 设置正文每格滚轮的滚动像素（略大于一个字段行距，滚动手感贴近系统列表）
const SETTINGS_SCROLL_STEP : Double = 48.0
const STATUS_H : Double = 26.0
const WELCOME_H : Double = 86.0
// 统一间距栅格（视觉对齐迭代）：4 / 8 / 12 / 16 / 24
const SP_1 : Double = 4.0
const SP_2 : Double = 8.0
const SP_3 : Double = 12.0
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
/// Measure a single-line text run with the same font/size the renderer uses
/// for scene text. Adapters inject their platform measurement hook.
fn desktop_native_measure(
  text : String,
  size : Double,
) -> @text_layout.TextMeasurement? {
  match g_desktop_measure.val {
    Some(measure) => measure(text, size)
    None => None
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
/// Wrap like desktop_wrap but by rendered pixel width (same metric as
/// desktop_wrap_width), keeping each line's `[start, end)` offset in the
/// original text so mouse selection can map back to the source string.
fn desktop_wrap_spans_width(
  text : String,
  max_width : Double,
  size : Double,
) -> Array[(String, Int, Int)] {
  let lines : Array[(String, Int, Int)] = []
  let width = if max_width > 8.0 { max_width } else { 8.0 }
  let mut current = StringBuilder()
  let mut cur_w = 0.0
  let mut start = 0
  let mut pos = 0
  for ch in text {
    let cu = desktop_char_units(ch)
    if ch == '\n' {
      lines.push((current.to_string(), start, pos))
      current = StringBuilder()
      cur_w = 0.0
      pos = pos + cu
      start = pos
    } else if ch == '\r' || ch.to_int() == 0 {
      pos = pos + cu
    } else {
      let adv = desktop_char_adv(ch, size)
      if cur_w + adv > width && cur_w > 0.0 {
        lines.push((current.to_string(), start, pos))
        current = StringBuilder()
        cur_w = 0.0
        start = pos
      }
      current.write_char(ch)
      cur_w = cur_w + adv
      pos = pos + cu
    }
  }
  lines.push((current.to_string(), start, pos))
  lines
}

///|
/// Advance (pixels) of one character at `size`; a slightly conservative
/// estimate so wrapped rows never overflow the text area.
fn desktop_char_adv(ch : Char, size : Double) -> Double {
  if ch.to_int() >= 0x2000 {
    size
  } else {
    size * 0.62
  }
}

///|
/// Wrap the input text by rendered pixel width (not by logical lines), keeping
/// each row's `[start, end)` offset in the source so caret/selection can map
/// back to the original string. CJK glyphs take a full em, ASCII ~0.62em.
fn desktop_input_wrap(text : String, max_width : Double) -> Array[(String, Int, Int)] {
  let rows : Array[(String, Int, Int)] = []
  let width = if max_width > 8.0 { max_width } else { 8.0 }
  let mut current = StringBuilder()
  let mut cur_w = 0.0
  let mut start = 0
  let mut pos = 0
  for ch in text {
    let cu = desktop_char_units(ch)
    if ch == '\n' {
      rows.push((current.to_string(), start, pos))
      current = StringBuilder()
      cur_w = 0.0
      pos = pos + cu
      start = pos
    } else if ch == '\r' || ch.to_int() == 0 {
      pos = pos + cu
    } else {
      let adv = desktop_char_adv(ch, FONT_SIZE)
      if cur_w + adv > width && cur_w > 0.0 {
        rows.push((current.to_string(), start, pos))
        current = StringBuilder()
        cur_w = 0.0
        start = pos
      }
      current.write_char(ch)
      cur_w = cur_w + adv
      pos = pos + cu
    }
  }
  rows.push((current.to_string(), start, pos))
  rows
}

///|
/// Locate (row index, column) for a caret offset inside wrapped input rows.
fn desktop_input_caret_loc(
  rows : Array[(String, Int, Int)],
  caret : Int,
) -> (Int, Int) {
  let n = rows.length()
  let mut i = 0
  while i < n {
    let (line, start, end) = rows[i]
    if caret <= end || i == n - 1 {
      let col = (caret - start).clamp(min=0, max=line.length())
      return (i, col)
    }
    i = i + 1
  }
  (0, 0)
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
/// Home / End in the input box (current visual row).
fn desktop_input_home_end(ctx : DesktopCtx, end : Bool, selecting : Bool) -> Unit {
  let state = ctx.state.val
  let rows = desktop_input_rows(ctx)
  let (li, _col) = desktop_input_caret_loc(rows, state.input_caret)
  let (line, start, _e) = rows[li]
  let caret = if end { start + line.length() } else { start }
  let anchor = if selecting { state.input_anchor } else { caret }
  ctx.state.val = { ..state, input_caret: caret, input_anchor: anchor }
  ctx.dirty.val = true
}

///|
/// Vertical caret movement in the input box (previous / next visual row).
fn desktop_input_move_vertical(ctx : DesktopCtx, delta : Int, selecting : Bool) -> Unit {
  let state = ctx.state.val
  let rows = desktop_input_rows(ctx)
  let (li, col) = desktop_input_caret_loc(rows, state.input_caret)
  let target = (li + delta).clamp(min=0, max=rows.length() - 1)
  let (line, start, _e) = rows[target]
  let caret = start + col.clamp(min=0, max=line.length())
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
/// Wrap transcript text by rendered pixel width: CJK glyphs use one em and
/// ASCII uses a conservative 0.62em, matching desktop_input_wrap. Callers pass
/// the conversation area width so wrapping follows window/panel resizes.
fn desktop_wrap_width(
  text : String,
  max_width : Double,
  size : Double,
) -> Array[String] {
  let lines : Array[String] = []
  let width = if max_width > 8.0 { max_width } else { 8.0 }
  let mut current = StringBuilder()
  let mut cur_w = 0.0
  for ch in text {
    if ch == '\n' {
      lines.push(current.to_string())
      current = StringBuilder()
      cur_w = 0.0
    } else if ch == '\r' || ch.to_int() == 0 {
      // drop control chars here so the per-frame render path never needs to
      // allocate sanitized copies of every visible line
    } else {
      let adv = desktop_char_adv(ch, size)
      if cur_w + adv > width && cur_w > 0.0 {
        lines.push(current.to_string())
        current = StringBuilder()
        cur_w = 0.0
      }
      current.write_char(ch)
      cur_w = cur_w + adv
    }
  }
  lines.push(current.to_string())
  lines
}

///|
/// Wrapped lines cached by a stable slot id (message index + section),
/// text, size and pixel width. Streaming changes only the last message, so
/// other entries are pure cache hits and the streaming entry is replaced in
/// place.
fn desktop_wrap_cached(
  ctx : DesktopCtx,
  slot : String,
  text : String,
  max_width : Double,
  size : Double,
) -> Array[String] {
  let cache = ctx.wrap_cache
  let key = "\{slot}|\{size.to_int()}|\{max_width.to_int()}"
  match cache.val.get(key) {
    Some(entry) =>
      if entry.text == text {
        entry.lines
      } else {
        let lines = desktop_wrap_width(text, max_width, size)
        cache.val.set(key, WrapEntry::{ text, lines })
        lines
      }
    None => {
      if cache.val.length() > 4096 {
        cache.val.clear()
      }
      let lines = desktop_wrap_width(text, max_width, size)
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
/// 输入框文本区宽度（容器减去左右内边距）。
fn desktop_input_text_width(input_w : Double) -> Double {
  (input_w - 24.0).clamp(min=1.0, max=100000.0)
}

///|
/// 输入框容器宽度（受侧栏 / 工作区 / 发送按钮影响），与绘制布局保持一致。
fn desktop_input_box_width(
  state : AppState,
  sidebar_w : Double,
  workspace_w : Double,
) -> Double {
  // 与绘制布局共用同一个纯函数（layout.mbt），两处算法分叉过一次：
  // 这里曾独立写 `send_x - 8 - content_left`，窄窗口下与 layout 算出的宽度不一致。
  desktop_layout_input_width(state.width, sidebar_w, workspace_w)
}

///|
/// 按当前可视宽度换行后的输入行（含源文本偏移）。
fn desktop_input_rows(ctx : DesktopCtx) -> Array[(String, Int, Int)] {
  let state = ctx.state.val
  let side = if ctx.sidebar_open.val { SIDEBAR_W } else { 0.0 }
  let wsp = if ctx.workspace_open.val { WORKSPACE_W } else { 0.0 }
  let input_w = desktop_input_box_width(state, side, wsp)
  desktop_input_wrap(state.input, desktop_input_text_width(input_w))
}

///|
/// 输入文本按可视宽度换行后的行数。
fn desktop_input_row_count(ctx : DesktopCtx) -> Int {
  desktop_input_rows(ctx).length()
}

///|
/// 当前输入框高度（内部两行：按钮行 26px + 文本行随换行后的行数扩展）。
fn desktop_input_height(state : AppState, input_w : Double) -> Double {
  let rows = desktop_input_wrap(state.input, desktop_input_text_width(input_w)).length()
  let visible = if rows < 1 { 1 } else if rows > 6 { 6 } else { rows }
  let chip_row = if state.attachments.length() > 0 { 30.0 } else { 0.0 }
  32.0 + visible.to_double() * LINE_HEIGHT + 6.0 + chip_row
}

///|
fn desktop_input_height_of(ctx : DesktopCtx) -> Double {
  let side = if ctx.sidebar_open.val { SIDEBAR_W } else { 0.0 }
  let wsp = if ctx.workspace_open.val { WORKSPACE_W } else { 0.0 }
  let input_w = desktop_input_box_width(ctx.state.val, side, wsp)
  let queue_h = desktop_queue_height(desktop_queue_active(ctx).length())
  let queue_gap = if queue_h > 0.0 { 8.0 } else { 0.0 }
  desktop_input_height(ctx.state.val, input_w) + queue_h + queue_gap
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
  max_width : Double,
) -> Array[String] {
  let prefix = desktop_msg_prefix(msg.role)
  let text = if prefix == "" { msg.text } else { prefix + msg.text }
  let size = if msg.role == "sys" { SMALL_SIZE } else { FONT_SIZE }
  desktop_wrap_cached(ctx, "\{slot}:b", text, max_width, size)
}

///|
/// Extra visual rows for the reasoning / tool-log fold sections of a message.
fn desktop_msg_extra_rows(
  ctx : DesktopCtx,
  msg : ChatMsg,
  slot : Int,
  max_width : Double,
) -> Int {
  let mut n = 0
  if msg.reasoning != "" {
    n += 1
    if msg.show_reasoning {
      n += desktop_wrap_cached(
        ctx,
        "\{slot}:r",
        msg.reasoning,
        max_width,
        SMALL_SIZE,
      ).length()
    }
  }
  if msg.tool_log.length() > 0 {
    n += 1
    if msg.show_tools {
      for i, entry in msg.tool_log {
        n += desktop_wrap_cached(
          ctx,
          "\{slot}:t\{i}",
          entry,
          max_width,
          SMALL_SIZE,
        ).length()
      }
    }
  }
  n
}

///|
fn desktop_total_lines(
  ctx : DesktopCtx,
  state : AppState,
  text_w : Double,
) -> Int {
  let mut total = 0
  for i, msg in state.msgs {
    // 用户/AI 消息额外占 1 行角色名 + 约 1 行消息间隙；系统消息仅间隙
    total += desktop_msg_lines(ctx, msg, i, text_w).length() +
      desktop_msg_extra_rows(ctx, msg, i, text_w) +
      (if msg.role == "sys" { 1 } else { 2 })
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
    // 只认正文可视区内的字段：滚出可视区的输入框不该再把光标变成 I 形
    let body = l.settings_body_rect
    for _, (_, r) in l.settings_field_rects {
      if pt_in(r, p) && pt_in(body, p) {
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
    for _, (_, r) in l.settings_rule_del_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    if pt_in(l.settings_close_rect, p) ||
      pt_in(l.settings_rule_add_rect, p) ||
      pt_in(l.settings_add_rect, p) ||
      pt_in(l.settings_form_fetch_rect, p) ||
      pt_in(l.settings_fetch_all_rect, p) ||
      pt_in(l.settings_fetch_close_rect, p) ||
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
    for _, (_, r) in l.settings_fetch_item_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_fetch_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_provider_del_rects {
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
  for _, (_, r) in l.queue_edit_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.queue_send_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.queue_remove_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  if pt_in(l.send_rect, p) ||
    pt_in(l.track_rect, p) ||
    pt_in(l.att_rect, p) ||
    pt_in(l.inp_ws_rect, p) ||
    pt_in(l.inp_model_rect, p) ||
    pt_in(l.inp_perm_rect, p) ||
    pt_in(l.tb_sessions_rect, p) ||
    pt_in(l.tb_workspace_rect, p) ||
    pt_in(l.tb_settings_rect, p) ||
    pt_in(l.sidebar_new_rect, p) ||
    pt_in(l.sidebar_refresh_rect, p) ||
    pt_in(l.sidebar_new_ws_rect, p) ||
    pt_in(l.sidebar_search_icon_rect, p) ||
    pt_in(l.workspace_pick_rect, p) ||
    pt_in(l.workspace_refresh_rect, p) {
    return 1
  }
  for _, (_, r) in l.sidebar_menu_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.sidebar_ws_new_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.sidebar_ws_toggle_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  if pt_in(l.sidebar_search_rect, p) {
    return 2
  }
  if ctx.panel_open.val == 2 && pt_in(l.model_search_rect, p) {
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
  for _, (_, r) in l.perm_panel_items {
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
/// present 遇到 DirectWrite UNSUPPORTED（缺字形/彩色字形等）时切到仅 ASCII
/// 文本兜底，保证任何环境下至少还能显示界面骨架而不是整窗白屏。
let g_text_ascii_fallback : Ref[Bool] = Ref(false)

///|
/// 单行文本可安全栅格化的字符白名单（Segoe UI + 中文回退字体、单色字形）。
/// DirectWrite 只要遇到一个缺字形（glyph index 0）或彩色字形，整帧 present
/// 就会返回 unsupported_capability 导致白屏。因此不放行私有区、非 BMP、
/// 未分配码位、emoji 和组合控制符。
fn desktop_char_displayable(code : Int) -> Bool {
  // ASCII 可打印 + Latin-1（含 · ± × 等）
  (code >= 0x20 && code <= 0x7E) ||
  (code >= 0xA0 && code <= 0xFF) ||
  // General Punctuation：“ ” … — – • 等
  (code >= 0x2010 && code <= 0x2027) ||
  // 界面箭头 / 数学符号 / 图标（cmd/desktop_ui 源码里实际用到的字符）
  code == 0x2139 ||
  (code >= 0x2190 && code <= 0x2193) ||
  code == 0x21B0 ||
  code == 0x21B5 ||
  code == 0x21BB ||
  code == 0x21C4 ||
  code == 0x2212 ||
  code == 0x221E ||
  code == 0x2264 ||
  code == 0x2265 ||
  code == 0x2295 ||
  code == 0x22EF ||
  code == 0x2302 ||
  code == 0x2315 ||
  (code >= 0x23F1 && code <= 0x23F3) ||
  code == 0x23F9 ||
  // Geometric Shapes（▤ ▸ ▾ ◇ ◈ ○ ● 等）
  (code >= 0x25A0 && code <= 0x25FF) ||
  code == 0x2630 ||
  code == 0x2699 ||
  code == 0x26A0 ||
  code == 0x26F6 ||
  code == 0x270E ||
  code == 0x2713 ||
  code == 0x2715 ||
  code == 0x2726 ||
  code == 0x27A4 ||
  code == 0x27F3 ||
  // CJK 标点、汉字、全角符号（中文回退字体）
  (code >= 0x3000 && code <= 0x303F) ||
  (code >= 0x4E00 && code <= 0x9FFF) ||
  (code >= 0xFF00 && code <= 0xFFEF)
}

///|
fn desktop_sanitize_line_impl(s : String, ascii_only : Bool) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c : Char = ch
    let code = c.to_int()
    if code == 0x0A || code == 0x0D || code == 0x09 {
      sb.write_char(' ')
    } else if ascii_only {
      if code >= 0x20 && code <= 0x7E {
        sb.write_char(ch)
      }
    } else if desktop_char_displayable(code) {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
/// Sanitize one line of text for the gpui legacy ABI / DirectWrite raster:
/// - 控制字符（\n \r \0 \t 及 U+2028/2029）→ 空格（present UNSUPPORTED）
/// - emoji / 变体选择符 / ZWJ（彩色字体回退 → UNSUPPORTED_COLOR）→ 删除
/// - 私有区（U+E000..U+F8FF，损坏文件/二进制读取结果里常见）→ 删除，
///   否则缺字形导致整帧 present 失败。
/// - 白名单之外的非常用字符 → 删除
fn desktop_sanitize_line(s : String) -> String {
  desktop_sanitize_line_impl(s, g_text_ascii_fallback.val)
}

///|
/// Build the whole frame: header bar, transcript, scrollbar, input + send.
///|
fn desktop_scene(ctx : DesktopCtx) -> @scene.SceneSnapshot {
  let state = ctx.state.val
  // P1-3 第一步：算布局 / 发射 items 分开。几何单测见 layout_wbtest.mbt。
  let layout = desktop_scene_layout(ctx)
  let items = desktop_scene_emit(ctx, layout)
  let viewport = desktop_rect(0.0, 0.0, state.width, state.height)
  // 设置正文的裁剪链（id 0）：滚动时正文内容必须被关在可视区里，否则会盖到
  // 头部/底栏上。只有设置弹窗打开时才会有 item 引用它。
  let chains : Array[@scene.ClipChain] = if ctx.settings_open.val {
    [@scene.ClipChain::new(0, [ctx.layout.val.settings_body_rect])]
  } else {
    []
  }
  match @scene.SceneSnapshot::new(viewport, state.scale, [], chains, items) {
    Ok(s) => s
    // 极端尺寸下某一项可能校验失败（NaN / 非有限变换）。整帧校验不通过时
    // 宁可退化成空场景（这一帧空白，下一帧重试），也不 abort 整进程。
    Err(_) =>
      match @scene.SceneSnapshot::new(viewport, state.scale, [], [], []) {
        Ok(empty) => empty
        Err(_) => abort("scene snapshot 无法构造（viewport/scale 非法）")
      }
  }
}

///|
/// 算布局：只读窗口尺寸 / 面板开合 / 消息行数，产出 `SceneLayout`。
/// 几何本身是 layout.mbt 里的纯函数，这里只喂输入（总行数走换行缓存）。
fn desktop_scene_layout(ctx : DesktopCtx) -> SceneLayout {
  let state = ctx.state.val
  let sidebar_open = ctx.sidebar_open.val
  let workspace_open = ctx.workspace_open.val
  let sidebar_w = if sidebar_open { SIDEBAR_W } else { 0.0 }
  let workspace_w = if workspace_open { WORKSPACE_W } else { 0.0 }
  let input_w = desktop_layout_input_width(state.width, sidebar_w, workspace_w)
  let input_height = desktop_input_height(state, input_w)
  let queue_h = desktop_queue_height(desktop_queue_active(ctx).length())
  let base = desktop_layout_metrics(
    state.width,
    state.height,
    sidebar_open,
    workspace_open,
    state.notice != "",
    input_height,
    queue_h=queue_h,
  )
  let total_lines = desktop_total_lines(ctx, state, base.text_w)
  desktop_layout_with_lines(base, total_lines, state.scroll)
}

///|
/// 发射 items：把当前状态画出来。窗口相关尺寸一律来自 `layout`，本函数不再算。
/// 字段先绑定成同名局部量，是为了让下面四千行渲染代码保持原样。
fn desktop_scene_emit(
  ctx : DesktopCtx,
  layout : SceneLayout,
) -> Array[@scene.SceneItem] {
  let state = ctx.state.val
  let (hp0, _) = ctx.hover_pos.val
  // 每帧先重置命中区：谁负责的矩形由谁写（各自 `ctx.layout.val = {.., x}`）。
    ctx.layout.val = UiLayout::{
      input_rect: layout.box_rect,
      input_track_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      input_thumb_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      input_line_rects: [],
      msg_line_rects: [],
      send_rect: layout.send_rect,
      msgs_rect: layout.msgs_rect,
      track_rect: layout.track_rect,
      thumb_rect: layout.thumb_rect,
      scrollable: layout.max_scroll,
      dropdown_items: [],
      panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tb_sessions_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tb_workspace_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      sidebar_rect: desktop_rect(
        0.0,
        layout.toolbar_top,
        SIDEBAR_W,
        state.height - layout.toolbar_top - STATUS_H,
      ),
      sidebar_items: [],
      sidebar_del_rects: [],
      reasoning_headers: [],
      tool_headers: [],
      att_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      inp_ws_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      inp_model_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    inp_perm_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    perm_panel_items: [],
    perm_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      ws_panel_items: [],
      ws_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      model_panel_items: [],
      model_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      model_search_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      confirm_allow_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      confirm_always_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      confirm_deny_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      exit_stop_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      exit_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      help_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      help_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      quick_prompts: [],
      welcome_actions: [],
      tb_settings_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      menu_rects: [],
      sidebar_new_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      sidebar_refresh_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      sidebar_search_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_new_ws_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_search_icon_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_ws_toggle_rects: [],
    sidebar_ws_new_rects: [],
      sidebar_menu_rects: [],
      sidebar_more_rects: [],
      sidebar_list_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      sidebar_track_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      sidebar_thumb_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      sidebar_scrollable: 0,
      sidebar_toggle_rects: [],
      workspace_refresh_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      workspace_pick_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      workspace_back_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      workspace_root_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      workspace_file_rects: [],
      queue_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      queue_remove_rects: [],
      queue_edit_rects: [],
      queue_send_rects: [],
      model_manage_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_nav_rects: [],
      settings_card_edit_rects: [],
      settings_toggle_rects: [],
      settings_rule_del_rects: [],
      settings_rule_add_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_plugin_toggle_rects: [],
      settings_plugin_reload_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_plugin_open_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_plugin_sample_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_mode_toggle_rects: [],
      settings_exec_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_exec_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_rounds_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_rounds_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_planner_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_planner_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_tool_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_tool_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_context_step_rects: [],
      settings_openfile_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_edit_save_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_edit_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      att_remove_rects: [],
      delgen_stop_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      delgen_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_preset_rects: [],
      settings_list_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_body_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_field_rects: [],
      settings_theme_rects: [],
      settings_model_rects: [],
      settings_model_del_rects: [],
      settings_provider_del_rects: [],
      settings_add_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_fetch_rects: [],
      settings_form_fetch_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_fetch_item_rects: [],
      settings_fetch_all_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_fetch_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_save_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_panel_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_tab_rects: [],
      tasks_search_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_new_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_empty_new_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_item_rects: [],
      tasks_del_rects: [],
      tasks_toggle_rects: [],
      tasks_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_create_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_field_rects: [],
      tasks_loc_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_ws_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_repeat_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_tz_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_dd_item_rects: [],
      tasks_list_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    }
  let e = EmitCtx::{
    ctx,
    layout,
    state,
    theme: state.theme,
    hp0,
    viewport: desktop_rect(0.0, 0.0, state.width, state.height),
    items: [],
    id: Ref(2UL),
    clip: Ref(None),
  }
  // 顺序即 z 序：后面的盖住前面的。
  emit_background(e)
  emit_toolbar(e)
  emit_chat_header(e)
  emit_welcome(e)
  emit_compress_notice(e)
  emit_transcript(e)
  emit_queue(e)
  emit_input_box(e)
  emit_scrollbar(e)
  emit_input_tools(e)
  emit_sidebar(e)
  emit_workspace(e)
  emit_status_bar(e)
  emit_model_menu(e)
  emit_input_menus(e)
  emit_settings_dialog(e)
  emit_delete_confirm(e)
  emit_help_modal(e)
  emit_tasks_modal(e)
  emit_danger_confirm(e)
  emit_exit_confirm(e)
  e.items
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
    @mooncoder.log_debug("diag text[\{idx}] 禁字符: \{bad} text=\{@mooncoder.js_substr(label, 0, 60)}")
  }
  let _ = size
}

///|
fn desktop_present(ctx : DesktopCtx) -> Unit {
  let mut snapshot = desktop_scene(ctx)
  let mut items = snapshot.items()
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
    @mooncoder.log_debug("present 诊断: items=\{items.length()} text=\{text_count} max_font=\{max_font} scale=\{snapshot.scale()}")
  }
  let mut result = ctx.host.present(ctx.window, snapshot)
  let mut need_ascii_fallback = false
  match result {
    Err(err) =>
      if err.code().label() == "unsupported_capability" &&
        !g_text_ascii_fallback.val {
        need_ascii_fallback = true
      }
    Ok(_) => ()
  }
  if need_ascii_fallback {
    // DirectWrite 整帧栅格失败（缺字形 / 彩色字形等）时的最后兜底：切到仅
    // ASCII 文本重建当前帧并立即重试，避免整个窗口永久白屏。
    g_text_ascii_fallback.val = true
    @mooncoder.log_append(
      "present unsupported_capability: 切换 ASCII 文本兜底并重试",
    )
    snapshot = desktop_scene(ctx)
    items = snapshot.items()
    result = ctx.host.present(ctx.window, snapshot)
  }
  match result {
    Ok(_) => {
      ctx.present_retry_at.val = 0.0
      if ctx.poll_count.val <= 1 {
        @mooncoder.log_debug("present OK (items=\{items.length()})")
      }
    }
    Err(e) => {
      let label = e.code().label()
      // Busy = 上一帧仍在渲染管线中：保留 dirty，下个 poll 重试，不丢帧。
      // 这类重试可能每帧发生，逐条写日志会把 mooncoder.log 冲成 80% 噪音，
      // 因此按分钟聚合成一条（首次立即记，之后每 60s 报一次累计次数）。
      if label == "busy" {
        ctx.dirty.val = true
        ctx.present_busy_seen.val = ctx.present_busy_seen.val + 1
        let now = @mooncoder.js_now_ms()
        if ctx.present_busy_seen.val == 1 ||
          now - ctx.present_busy_last_ms.val >= 60_000.0 {
          @mooncoder.log_debug(
            "present busy: 累计 \{ctx.present_busy_seen.val} 次（渲染管线忙，已合并重试）",
          )
          ctx.present_busy_seen.val = 0
          ctx.present_busy_last_ms.val = now
        }
      } else {
        // 非 busy 失败也必须重试：之前失败后 dirty 被清掉，窗口会永久停在黑屏。
        // 500ms 退避避免持续失败时空转 / 刷日志。
        let now = @mooncoder.js_now_ms()
        ctx.dirty.val = true
        ctx.present_retry_at.val = now + 500.0
        @mooncoder.log_append("present err: \{e.operation()} \{label}")
        if ctx.poll_count.val > 0 {
          // 每次 present 失败都记录（Bug B：黑色矩形渲染损坏的现场证据）
          @mooncoder.log_append("present 错误: code=\{label} poll=\{ctx.poll_count.val}")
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
    // 走纯 FFI（与跨线程唤醒同一条路径）：不再每次唤醒构造 Result、也不再
    // 依赖 Host 实例（审计 P2）。
    mc_ui_wake()
  }
}

///|
/// 唤醒 UI 消息泵（集成事件投递用）。纯 C FFI：不分配、不碰 MoonBit 堆，
/// 因此也可用于少数真正跨线程的边界（见 docs/threading-model.md）。
/// 不节流：事件投递本身低频，丢一次唤醒会让消息最多等一个 poll 周期（16ms）；
/// desktop_repaint 的 12ms 节流是为高频流式回调准备的。
fn desktop_wake_ui() -> Unit {
  mc_ui_wake()
}

///|
/// Push a system notice line into the transcript.
fn desktop_sys_msg(ctx : DesktopCtx, text : String) -> Unit {
  ctx.state.val.msgs.push(desktop_msg("sys", text))
  desktop_repaint(ctx)
}

///|
/// Persist the session list (silent on failure).
/// 走增量：只把变化追加到 sessions.json.journal，不再每次重写整份会话文件。
fn desktop_persist_sessions(ctx : DesktopCtx) -> Unit {
  let st = ctx.state.val
  ctx.last_session_save.val = @mooncoder.js_now_ms()
  desktop_persist_incremental(st.sessions, st.active_session)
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
  if st0.sessions[st0.active_session].agent_name == "" &&
    st0.sessions[st0.active_session].integration == "" {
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
  ctx.scroll_total_cache.val = 0
  ctx.wrap_cache.val.clear()
  desktop_persist_sessions(ctx)
  desktop_repaint(ctx)
}

///|
/// 侧栏工作区头「＋」：在该工作区下新建会话并切换过去。
fn desktop_new_session_in_workdir(ctx : DesktopCtx, workdir : String) -> Unit {
  desktop_new_session(ctx)
  let st0 = ctx.state.val
  let idx = st0.active_session
  if idx < 0 || idx >= st0.sessions.length() {
    return
  }
  st0.sessions[idx].workdir = workdir
  // 工作区跟随会话：应用该工作区（目录不存在时回退到当前工作区）。
  desktop_apply_session_workdir(ctx, idx)
  desktop_persist_sessions(ctx)
  desktop_repaint(ctx)
}

///|
/// Sidebar click: swap the live transcript with the target session snapshot.
fn desktop_switch_session(
  ctx : DesktopCtx,
  idx : Int,
  hint~ : Bool = true,
) -> Unit {
  let st0 = ctx.state.val
  if idx < 0 || idx >= st0.sessions.length() || idx == st0.active_session {
    return
  }
  // 后台生成模型：切走生成中的会话 → 任务继续在后台写回原会话
  let old_gen = desktop_session_generating(st0, st0.active_session)
  if st0.sessions[st0.active_session].agent_name == "" &&
    st0.sessions[st0.active_session].integration == "" {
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
  ctx.scroll_total_cache.val = 0
  ctx.wrap_cache.val.clear()
  // 工作区跟随会话：切到目标会话时恢复它自己的工作目录。
  desktop_apply_session_workdir(ctx, idx)
  if old_gen && hint && !ctx.desktop_bg_hint_shown.val {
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
  // 被删掉的会话不再需要排队消息 / 折叠状态。
  for did in doomed {
    desktop_queue_forget(ctx, did)
    ctx.sidebar_collapsed.val.remove(did)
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
  ctx.scroll_total_cache.val = 0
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
  ctx.scroll_total_cache.val = 0
  ctx.wrap_cache.val.clear()
  desktop_sys_msg(ctx, "会话列表已刷新。")
}

///|
/// Re-read the listing for the workspace panel (browse path, read-only).
fn desktop_refresh_workspace(ctx : DesktopCtx) -> Unit {
  let mut path = ctx.workspace_browse_path.val
  if path == "" || path == "." || !@mooncoder.js_is_dir(path) {
    path = ctx.workspace_path.val
    ctx.workspace_browse_path.val = path
  }
  let listing = @mooncoder.list_dir_public(path)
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
/// 工作区面板「浏览」到某个目录：只改变面板显示，不碰 tool cwd / 会话 workdir。
fn desktop_browse_workspace(ctx : DesktopCtx, full : String) -> Unit {
  let trimmed = full.trim().to_owned()
  if trimmed == "" {
    return
  }
  if !@mooncoder.js_is_dir(trimmed) {
    desktop_refresh_workspace(ctx)
    return
  }
  ctx.workspace_browse_path.val = trimmed
  desktop_refresh_workspace(ctx)
  ctx.dirty.val = true
}

///|
/// 侧栏会话列表的行高（条目 rect 42 + 间距，与 emit_sidebar 保持一致）。
const SIDEBAR_ROW_H : Double = 48.0

///|
/// 工作区分组头的高度。
const SIDEBAR_GROUP_H : Double = 34.0

///|
/// 执行者小组折叠头的高度。
const SIDEBAR_SUBGROUP_H : Double = 30.0

///|
/// 是否是多执行者并行产生的执行者子会话。
fn desktop_is_executor_session(s : Session) -> Bool {
  s.agent_name.has_prefix("执行者") || s.title.has_prefix("执行者")
}

///|
/// 侧栏搜索框是否可见：聚焦中或已有搜索词（有词时不收起，避免看不到内容）。
fn desktop_sidebar_search_visible(state : AppState) -> Bool {
  state.sidebar_search_focus || state.sidebar_query != ""
}

///|
/// 侧栏会话列表的视口矩形（与 emit_sidebar 用同一套几何）。
fn desktop_sidebar_list_rect(state : AppState) -> @primitives.Rect {
  let panel_top = HEADER_H + TOOLBAR_H
  let search_h = if desktop_sidebar_search_visible(state) { 38.0 } else { 0.0 }
  let top = panel_top + 178.0 + search_h
  let bottom = state.height - STATUS_H - 6.0
  desktop_rect(
    0.0,
    top,
    SIDEBAR_W,
    (bottom - top).clamp(min=0.0, max=100000.0),
  )
}

///|
/// 会话是否匹配当前搜索词（标题 / 智能体名，大小写不敏感）。
fn desktop_sidebar_match(s : Session, q : String) -> Bool {
  q == "" ||
  desktop_ascii_lower(s.title).contains(q) ||
  desktop_ascii_lower(s.agent_name).contains(q)
}

///|
/// 一条侧栏行：工作区分组头（kind 0）、会话条目（kind 1）或执行者小组头（kind 2）。
priv struct SidebarRow {
  kind : Int
  idx : Int // kind 1: 会话数组下标
  depth : Int // kind 1/2: 父子缩进层级
  key : String // 折叠状态 key（工作区或 #exec:<父会话id>）
  label : String // kind 0/2: 显示名
  count : Int // kind 0/2: 组内会话/执行者数量
  collapsed : Bool // kind 0/2: 是否收起
  workdir : String // kind 0: 工作区路径（保留原始大小写；其它行为空）
}

///|
/// 会话所属工作区（跟随根会话的 workdir；为空则用当前全局工作区）。
fn desktop_sidebar_root_workdir(
  sessions : Array[Session],
  base_workdir : String,
  idx : Int,
) -> String {
  if idx < 0 || idx >= sessions.length() {
    return base_workdir
  }
  let mut root = sessions[idx]
  let mut pid = root.parent
  let mut hops = 0
  while pid != 0 && hops < 64 {
    let ri = desktop_session_index_in(sessions, pid)
    if ri < 0 {
      break
    }
    root = sessions[ri]
    pid = root.parent
    hops += 1
  }
  if root.workdir != "" {
    root.workdir
  } else {
    base_workdir
  }
}

///|
/// 工作区分组的 key（小写路径；空串表示默认工作区）。
fn desktop_sidebar_ws_key(
  sessions : Array[Session],
  base_workdir : String,
  idx : Int,
) -> String {
  desktop_ascii_lower(desktop_sidebar_root_workdir(sessions, base_workdir, idx))
}

///|
/// 工作区分组的显示名。
fn desktop_sidebar_ws_label(
  sessions : Array[Session],
  base_workdir : String,
  idx : Int,
) -> String {
  let wd = desktop_sidebar_root_workdir(sessions, base_workdir, idx)
  if wd == "" {
    "默认工作区"
  } else {
    desktop_basename(wd)
  }
}

///|
/// 按工作区分组后的侧栏行（工作区头 + 会话）。
/// 搜索同时匹配工作区名与会话标题；命中工作区时整组会话都显示。
/// 工作区折叠仅在无搜索词时生效（否则匹配项会被藏起来）。
fn desktop_sidebar_rows(
  sessions : Array[Session],
  base_workdir : String,
  query : String,
  collapsed : Map[Int, Bool],
  ws_collapsed : Map[String, Bool],
) -> Array[SidebarRow] {
  let q = desktop_ascii_lower(query)
  let tree = desktop_sidebar_tree(sessions, collapsed, q != "")
  let keys : Array[String] = []
  let labels : Array[String] = []
  let groups : Array[Array[(Int, Int)]] = []
  for item in tree {
    let (i, _depth) = item
    let key = desktop_sidebar_ws_key(sessions, base_workdir, i)
    let mut gi = -1
    for k, existing in keys {
      if existing == key {
        gi = k
      }
    }
    if gi < 0 {
      keys.push(key)
      labels.push(desktop_sidebar_ws_label(sessions, base_workdir, i))
      groups.push([])
      gi = keys.length() - 1
    }
    groups[gi].push(item)
  }
  let rows : Array[SidebarRow] = []
  for gi, entries in groups {
    let key = keys[gi]
    let label = labels[gi]
    let ws_match = q != "" && desktop_ascii_lower(label).contains(q)
    let item_matches = fn(idx : Int) -> Bool {
      q == "" || ws_match || desktop_sidebar_match(sessions[idx], q)
    }
    // 把同一父会话下连续出现的多个执行者子会话合成一个可点击折叠的小组，
    // 折叠状态复用 ws_collapsed（键为 #exec:<父会话id>），搜索时临时展开。
    let inner_rows : Array[SidebarRow] = []
    let mut ei = 0
    let n_entries = entries.length()
    while ei < n_entries {
      let (i, depth) = entries[ei]
      if depth >= 1 && desktop_is_executor_session(sessions[i]) {
        let parent_id = sessions[i].parent
        let mut run_end = ei + 1
        while run_end < n_entries {
          let (j, d2) = entries[run_end]
          if d2 == depth && sessions[j].parent == parent_id &&
            desktop_is_executor_session(sessions[j]) {
            run_end += 1
          } else {
            break
          }
        }
        let kept : Array[Int] = []
        for k in ei..<run_end {
          let (j, _d) = entries[k]
          if item_matches(j) {
            kept.push(j)
          }
        }
        if kept.length() >= 2 {
          let exec_key = "#exec:" + parent_id.to_string()
          let stored_exec = match ws_collapsed.get(exec_key) {
            Some(v) => v
            None => false
          }
          let exec_collapsed = stored_exec && q == ""
          inner_rows.push({
            kind: 2,
            idx: 0,
            depth,
            key: exec_key,
            label: "执行者",
            count: kept.length(),
            collapsed: exec_collapsed,
            workdir: "",
          })
          if !exec_collapsed {
            for j in kept {
              inner_rows.push({
                kind: 1,
                idx: j,
                depth: depth + 1,
                key: exec_key,
                label: "",
                count: 0,
                collapsed: false,
                workdir: "",
              })
            }
          }
        } else {
          for j in kept {
            inner_rows.push({
              kind: 1,
              idx: j,
              depth,
              key: "",
              label: "",
              count: 0,
              collapsed: false,
              workdir: "",
            })
          }
        }
        ei = run_end
        continue
      }
      if item_matches(i) {
        inner_rows.push({
          kind: 1,
          idx: i,
          depth,
          key: "",
          label: "",
          count: 0,
          collapsed: false,
          workdir: "",
        })
      }
      ei += 1
    }
    if inner_rows.length() == 0 {
      continue
    }
    let mut session_count = 0
    for r in inner_rows {
      if r.kind == 1 {
        session_count += 1
      }
    }
    let stored = match ws_collapsed.get(key) {
      Some(v) => v
      None => false
    }
    let group_collapsed = stored && q == ""
    rows.push({
      kind: 0,
      idx: 0,
      depth: 0,
      key,
      label,
      count: session_count,
      collapsed: group_collapsed,
      workdir: desktop_sidebar_root_workdir(sessions, base_workdir, entries[0].0),
    })
    if !group_collapsed {
      for r in inner_rows {
        rows.push(r)
      }
    }
  }
  rows
}

///|
/// 侧栏内容总高度（像素），用于滚动条与滚动范围。
fn desktop_sidebar_content_height(rows : Array[SidebarRow]) -> Double {
  let mut h = 0.0
  for row in rows {
    h += if row.kind == 0 {
      SIDEBAR_GROUP_H
    } else if row.kind == 2 {
      SIDEBAR_SUBGROUP_H
    } else {
      SIDEBAR_ROW_H
    }
  }
  h
}

///|
/// 排队消息面板的固定高度（最多显示 QUEUE_MAX_CARDS 张卡片）。
const QUEUE_HEADER_H : Double = 18.0
const QUEUE_CARD_H : Double = 30.0
const QUEUE_MAX_CARDS : Int = 3

fn desktop_queue_height(count : Int) -> Double {
  if count <= 0 {
    0.0
  } else {
    let shown = count.clamp(min=1, max=QUEUE_MAX_CARDS)
    QUEUE_HEADER_H + shown.to_double() * QUEUE_CARD_H + 2.0
  }
}

///|
/// 当前激活会话的排队消息（按加入顺序）。
fn desktop_queue_active(ctx : DesktopCtx) -> Array[String] {
  let st = ctx.state.val
  let out : Array[String] = []
  if st.active_session < 0 || st.active_session >= st.sessions.length() {
    return out
  }
  let sid = st.sessions[st.active_session].id
  for pair in ctx.session_queue.val {
    let (qid, text) = pair
    if qid == sid {
      out.push(text)
    }
  }
  out
}

///|
/// 往某会话的队列尾部追加一条消息。
fn desktop_queue_add(ctx : DesktopCtx, sid : Int, text : String) -> Unit {
  let q = ctx.session_queue.val
  q.push((sid, text))
  ctx.session_queue.val = q
}

///|
/// 插到某会话队列最前面（Ctrl+Enter 插话优先发送）。
fn desktop_queue_prepend(ctx : DesktopCtx, sid : Int, text : String) -> Unit {
  let q : Array[(Int, String)] = [(sid, text)]
  for pair in ctx.session_queue.val {
    q.push(pair)
  }
  ctx.session_queue.val = q
}

///|
/// 删除某会话队列中第 index 条（index 为该会话内的序号）。
fn desktop_queue_remove(ctx : DesktopCtx, sid : Int, index : Int) -> Unit {
  let q : Array[(Int, String)] = []
  let mut seen = 0
  for pair in ctx.session_queue.val {
    let (qid, _) = pair
    if qid == sid {
      if seen == index {
        seen += 1
        continue
      }
      seen += 1
    }
    q.push(pair)
  }
  ctx.session_queue.val = q
}

///|
/// 取出某会话队列中第 index 条并从队列移除（index 为该会话内的序号）。
fn desktop_queue_take(ctx : DesktopCtx, sid : Int, index : Int) -> String? {
  let q : Array[(Int, String)] = []
  let mut found : String? = None
  let mut seen = 0
  for pair in ctx.session_queue.val {
    let (qid, text) = pair
    if qid == sid {
      if seen == index {
        found = Some(text)
        seen += 1
        continue
      }
      seen += 1
    }
    q.push(pair)
  }
  ctx.session_queue.val = q
  found
}

///|
/// 编辑排队消息：把它从队列取出放到输入框（输入框非空时不动，避免吞掉草稿）。
fn desktop_queue_edit(ctx : DesktopCtx, sid : Int, index : Int) -> Unit {
  if ctx.state.val.input.trim() != "" {
    desktop_sys_msg(ctx, "输入框已有内容；请先清空或发送，再编辑排队消息。")
    return
  }
  match desktop_queue_take(ctx, sid, index) {
    Some(text) => {
      ctx.state.val = {
        ..ctx.state.val,
        input: text,
        input_caret: text.length(),
        input_anchor: text.length(),
        input_view_row: 0,
        input_view_manual: false,
        input_manual_caret: 0,
        input_focused: true,
      }
      ctx.dirty.val = true
      desktop_repaint(ctx)
    }
    None => ()
  }
}

///|
/// 立即发送某条排队消息：生成中则请求停止当前生成并把它插到队首（停止后
/// 由 `desktop_maybe_flush_queue` 先发它）；空闲时直接提交。
fn desktop_queue_send_now(ctx : DesktopCtx, sid : Int, index : Int) -> Unit {
  let st = ctx.state.val
  if st.active_session < 0 || st.active_session >= st.sessions.length() ||
    st.sessions[st.active_session].id != sid {
    return
  }
  match desktop_queue_take(ctx, sid, index) {
    Some(text) => {
      if desktop_active_generating(st) {
        desktop_queue_prepend(ctx, sid, text)
        st.sessions[st.active_session].stop_requested = true
        ctx.state.val = { ..ctx.state.val, busy: true }
        desktop_sys_msg(ctx, "已请求停止当前生成；停止后立即发送这条排队消息。")
      } else {
        let cur = ctx.state.val
        ctx.state.val = {
          ..cur,
          input: text,
          input_caret: text.length(),
          input_anchor: text.length(),
          input_view_row: 0,
          input_view_manual: false,
          input_manual_caret: 0,
        }
        desktop_submit(ctx)
        ctx.dirty.val = true
      }
      desktop_repaint(ctx)
    }
    None => ()
  }
}

///|
/// 清空某会话的全部排队消息。
fn desktop_queue_clear(ctx : DesktopCtx, sid : Int) -> Unit {
  let q : Array[(Int, String)] = []
  for pair in ctx.session_queue.val {
    let (qid, _) = pair
    if qid != sid {
      q.push(pair)
    }
  }
  ctx.session_queue.val = q
}

///|
/// 取出某会话队列的第一条（没有则返回 None）。
fn desktop_queue_take_first(ctx : DesktopCtx, sid : Int) -> String? {
  let q : Array[(Int, String)] = []
  let mut found : String? = None
  for pair in ctx.session_queue.val {
    let (qid, text) = pair
    if qid == sid && found is None {
      found = Some(text)
    } else {
      q.push(pair)
    }
  }
  ctx.session_queue.val = q
  found
}

///|
/// 会话被删除后清掉它的队列，避免内存里残留永远不会发送的消息。
fn desktop_queue_forget(ctx : DesktopCtx, sid : Int) -> Unit {
  desktop_queue_clear(ctx, sid)
}

///|
/// 生成结束后自动发送该会话队列里的下一条消息。
fn desktop_maybe_flush_queue(ctx : DesktopCtx) -> Unit {
  let st = ctx.state.val
  let sid = if st.active_session >= 0 && st.active_session < st.sessions.length() {
    st.sessions[st.active_session].id
  } else {
    -1
  }
  let gen = desktop_active_generating(st)
  // 只给「当前激活会话」发：后台会话的队列等用户切回来再继续。
  if sid < 0 || gen || desktop_queue_active(ctx).length() == 0 {
    return
  }
  match desktop_queue_take_first(ctx, sid) {
    Some(text) => {
      let cur = ctx.state.val
      ctx.state.val = {
        ..cur,
        input: text,
        input_caret: text.length(),
        input_anchor: text.length(),
        input_view_row: 0,
        input_view_manual: false,
        input_manual_caret: 0,
      }
      desktop_submit(ctx)
      ctx.dirty.val = true
    }
    None => ()
  }
}

///|
/// 目录的上级路径；盘符根 / 相对路径 / 无法解析时返回 ""（不显示「上级」）。
fn desktop_parent_dir(path : String) -> String {
  let p = path.trim().to_owned()
  if p == "" || p == "." {
    return ""
  }
  let mut end = p.length()
  while end > 0 {
    let ch = p[end - 1]
    if ch == '\\' || ch == '/' {
      end -= 1
    } else {
      break
    }
  }
  if end <= 0 {
    return ""
  }
  let trimmed = p[:end].to_owned()
  // 盘符根（C: / C:\）没有上级。
  if trimmed.length() <= 2 && trimmed.length() >= 1 &&
    trimmed[trimmed.length() - 1] == ':' {
    return ""
  }
  let mut i = end
  while i > 0 {
    let ch = trimmed[i - 1]
    if ch == '\\' || ch == '/' {
      let parent = trimmed[:i - 1].to_owned()
      // 去掉多余末尾分隔符后仍为盘符根 / 空则视为无上级。
      if parent == "" {
        return ""
      }
      if parent.length() == 2 && parent[1] == ':' {
        return ""
      }
      return parent
    }
    i -= 1
  }
  ""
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
    let full = desktop_join_path(base, t)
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
fn desktop_set_workspace(
  ctx : DesktopCtx,
  full : String,
  quiet~ : Bool = false,
) -> Unit {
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
  // 显式切换工作区时，浏览路径回到新的根目录。
  ctx.workspace_browse_path.val = trimmed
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
  if !quiet {
    desktop_sys_msg(ctx, "工作区已切换为 \{trimmed}")
  }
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
/// 侧栏「新建工作区」：选择一个目录，并在该目录下新建绑定工作区的会话。
fn desktop_new_workspace(ctx : DesktopCtx) -> Unit {
  let start = if ctx.workspace_path.val == "." { "" } else { ctx.workspace_path.val }
  let picked = @mooncoder.js_pick_folder(start).trim().to_owned()
  if picked == "" {
    return
  }
  if desktop_is_drive_root(picked) {
    desktop_sys_msg(ctx, "工作区不能是盘符根目录，请选择具体文件夹。")
    return
  }
  if !@mooncoder.js_is_dir(picked) {
    desktop_sys_msg(ctx, "目录不存在: \{picked}")
    return
  }
  desktop_new_session(ctx)
  desktop_set_workspace(ctx, picked, quiet=true)
  desktop_sys_msg(ctx, "已新建工作区会话: \{picked}")
  desktop_repaint(ctx)
}

///|
/// Switch the agent working directory (affects run_command / list_dir cwd).
fn desktop_switch_workdir(ctx : DesktopCtx, dir : String) -> Unit {
  let base = ctx.workspace_path.val
  let full = desktop_join_path(base, dir)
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
path[cut + 1:path.length()].to_owned()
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
/// 用当前设置构造模型配置（与发送路径同一套规则：JSON 条目自带 base/key/model
/// 优先，纯 ID 条目回落全局 base_url + 有效 key）。用于模型摘要等辅助请求。
fn desktop_ui_config(ctx : DesktopCtx) -> @mooncoder.Config? {
  let mut base = ctx.ui.val.base_url
  let mut key = desktop_effective_key(ctx)
  let mut model_id = ctx.ui.val.model
  for entry in ctx.ui.val.models {
    if desktop_model_display(entry) == model_id && entry.has_prefix("{") {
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
    }
  }
  if model_id == "" || base == "" {
    None
  } else {
    Some(@mooncoder.Config::make(key, base, model_id))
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
/// 从 JSON 对象模型条目取字段的**原始值**（不解密）；纯 ID 条目返回 ""。
fn desktop_model_field_raw(entry : String, field : String) -> String {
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
/// 从 JSON 对象模型条目取字段；纯 ID 条目返回 ""（回落全局值）。
/// `api_key` 落盘时是 DPAPI 密文（审计 P2），这里统一解密——
/// 调用方（请求构造 / 设置表单 / 集成）拿到的永远是明文。
fn desktop_model_field(entry : String, field : String) -> String {
  let v = desktop_model_field_raw(entry, field)
  if field == "api_key" {
    @mooncoder.secret_unprotect(v)
  } else {
    v
  }
}

///|
/// 写盘前把条目里的 api_key 换成 DPAPI 密文；已封 / 无 key 原样返回。
fn desktop_model_seal(entry : String) -> String {
  let raw = desktop_model_field_raw(entry, "api_key")
  if raw == "" || @mooncoder.secret_is_sealed(raw) {
    return entry
  }
  let enc = @mooncoder.secret_protect(raw)
  if enc == "" {
    return entry
  }
  desktop_json_set_str(entry, "api_key", enc)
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
/// 主窗口模型菜单的一行：0 提供商分组标题 / 1 模型 / 2 管理入口 / 3 无匹配提示。
priv struct ModelMenuRow {
  kind : Int
  idx : Int
  label : String
  sub : String
  selected : Bool
  configured : Bool
  inherited : Bool
}

///|
/// 模型是否命中搜索词（空词全命中）：匹配供应商名、显示名与模型 ID。
fn desktop_model_menu_match(m : String, p : String, q : String) -> Bool {
  if q == "" {
    return true
  }
  desktop_ascii_lower(p).contains(q) ||
  desktop_ascii_lower(desktop_model_display(m)).contains(q) ||
  desktop_ascii_lower(desktop_model_field(m, "model")).contains(q)
}

///|
/// 按提供商分组生成下拉菜单行，保持模型原有顺序；`query` 非空时按供应商名 /
/// 显示名 / 模型 ID 做大小写不敏感子串过滤，过滤后空分组整组隐藏。
fn desktop_model_menu_rows(
  models : Array[String],
  selected : String,
  has_global_key : Bool,
  query~ : String = "",
) -> Array[ModelMenuRow] {
  let rows : Array[ModelMenuRow] = []
  let q = desktop_ascii_lower(query.trim().to_owned())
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
  let mut matched_total = 0
  for p in providers {
    let hits : Array[Int] = []
    for i, m in models {
      if desktop_model_provider(m) == p && desktop_model_menu_match(m, p, q) {
        hits.push(i)
      }
    }
    if hits.length() == 0 {
      continue
    }
    rows.push(ModelMenuRow::{
      kind: 0,
      idx: -1,
      label: p,
      sub: "\{hits.length()} 个模型",
      selected: false,
      configured: false,
      inherited: false,
    })
    for i in hits {
      let m = models[i]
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
      matched_total += 1
    }
  }
  if matched_total == 0 {
    rows.push(ModelMenuRow::{
      kind: 3,
      idx: -1,
      label: if q == "" { "还没有配置模型" } else { "没有匹配的模型" },
      sub: "",
      selected: false,
      configured: false,
      inherited: false,
    })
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
  // 顶部搜索框 28 + 上下间距 16；底部留白 8
  let mut h = 44.0
  for r in rows {
    h = h +
      (if r.kind == 0 {
        24.0
      } else if r.kind == 3 {
        34.0
      } else {
        30.0
      })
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
  desktop_json_set_str(entry, "name", new_name)
}

///|
/// 通用版：把条目里 `key_name` 的字符串值替换成 `new_value`（不存在则插到头部）。
fn desktop_json_set_str(entry : String, key_name : String, new_value : String) -> String {
  let key = "\"" + key_name + "\""
  let n = entry.length()
  let klen = key.length()
  let mut ki = 1 // 跳过前导 '{'
  let mut found = -1
  while ki + klen <= n && found < 0 {
if entry[ki:ki + klen].to_owned() == key {
      found = ki
    } else {
      ki += 1
    }
  }
  let quoted = @mooncoder.json_escape(new_value)
  if found < 0 {
    // 无该字段：插入到对象头部
    return "{\"" + key_name + "\":" + quoted + "," +entry[1:].to_owned()
  }
  // 跳过 key 与值之间的空白和冒号，定位值字符串
  let mut j = found + klen
  while j < n {
    let c =entry[j:j + 1].to_owned()
    if c == " " || c == ":" || c == "\t" {
      j += 1
    } else {
      break
    }
  }
  if j >= n ||entry[j:j + 1].to_owned() != "\"" {
    return "{\"" + key_name + "\":" + quoted + "," +entry[1:].to_owned()
  }
  let q0 = j
  let mut q1 = q0 + 1
  while q1 < n {
    let c =entry[q1:q1 + 1].to_owned()
    if c == "\\" {
      q1 += 2
    } else if c == "\"" {
      break
    } else {
      q1 += 1
    }
  }
  if q1 >= n {
    return "{\"" + key_name + "\":" + quoted + "," +entry[1:].to_owned()
  }
entry[0:q0].to_owned() + quoted +entry[q1 + 1:].to_owned()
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
/// Base directory used for plugin discovery（exe 所在目录，与工作区无关）。
/// 插件是应用级扩展，不随会话工作区切换；示例/自定义插件统一放在
/// exe_dir\plugins（打包分发也始终有效）。
fn desktop_plugin_base(ctx : DesktopCtx) -> String {
  ctx.exe_dir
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
  @mooncoder.log_debug(
    "插件扫描: base=\{base} cwd=\{@mooncoder.js_get_cwd()} exe=\{ctx.exe_dir} exists=\{@mooncoder.js_path_exists(desktop_join_path(base, "plugins"))} count=\{list.length()} tools=\{@plugin.count_tools(list, ctx.ui.val.plugin_disabled)}",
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

///|
/// 打开插件目录（exe_dir\plugins；不存在则先创建）。
fn desktop_open_plugins_dir(ctx : DesktopCtx) -> Unit {
  let dir = desktop_join_path(desktop_plugin_base(ctx), "plugins")
  @mooncoder.ensure_dir(dir)
  @mooncoder.js_shell_open(dir)
}

///|
/// 「更多 → 创建你的插件」：新建一个插件开发会话，
/// 预填插件标准与开发任务模板，直接进入对话迭代。
fn desktop_create_plugin_session(ctx : DesktopCtx) -> Unit {
  desktop_new_session(ctx)
  let dir = desktop_join_path(desktop_plugin_base(ctx), "plugins")
  let tpl =
    "请帮我创建一个 mooncoder 插件。功能需求：（在这里补充你想让插件做什么）\n" +
    "\n" +
    "【插件标准】\n" +
    "目录结构（放在插件目录 " + dir + " 下，自动被发现）：\n" +
    "plugins/\n" +
    "  你的插件名/\n" +
    "    plugin.json\n" +
    "    你的脚本（.cmd / .py 等）\n" +
    "\n" +
    "plugin.json 字段：\n" +
    "- name：插件唯一名（必填，建议小写字母/数字/连字符）\n" +
    "- description / version：说明与版本\n" +
    "- enabled：默认 true；也可写 \"disabled\": true\n" +
    "- tools：工具数组，每个工具包含：\n" +
    "  - name：工具名（对外自动加 plugin_<插件名>_ 前缀）\n" +
    "  - description：给模型看的说明（何时调用、参数含义）\n" +
    "  - parameters：JSON Schema 对象或字符串（模型参数的结构）\n" +
    "  - command：要执行的命令，可含 {args_file} 与 {plugin_dir} 占位符；\n" +
    "    若命令中没有 {args_file}，参数文件路径会自动追加到命令末尾\n" +
    "\n" +
    "调用约定：模型生成的参数 JSON 写入临时文件（{args_file} 指向它），\n" +
    "命令的 stdout/stderr 作为工具结果返回给模型。\n" +
    "参考示例：\{desktop_join_path("plugins", desktop_join_path("hello", "plugin.json"))} 与 \{desktop_join_path("plugins", desktop_join_path("hello", "hello.cmd"))}（可用 /plugins 查看已加载插件）。\n" +
    "\n" +
    "【要求】\n" +
    "1. 先给出插件方案与文件清单（plugin.json + 脚本），确认后写入上述目录；\n" +
    "2. 写完提示我到 设置→插件→重新扫描 加载，并说明如何调用自测。\n"
  let n = desktop_char_count(tpl)
  ctx.state.val = {
    ..ctx.state.val,
    input: tpl,
    input_focused: true,
    input_caret: n,
    input_anchor: n,
    input_view_row: 0,
    input_view_manual: false,
    input_manual_caret: n,
  }
  desktop_repaint(ctx)
}

/// Open (and create if needed) the plugins directory.
fn desktop_settings_open_plugin_dir(ctx : DesktopCtx) -> Unit {
  desktop_open_plugins_dir(ctx)
  let dir = desktop_join_path(desktop_plugin_base(ctx), "plugins")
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
  // 每次打开都从顶部开始，避免上次滚到一半的位置带过来
  ctx.settings_scroll.val = 0.0
  ctx.dropdown_open.val = false
  ctx.panel_open.val = 0
  ctx.model_query.val = ""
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
  ctx.model_query.val = ""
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
/// 会话工作区是否「继承全局默认」：空（从未绑定）或等于某个旧的全局默认值。
///
/// 为什么要认两个旧默认：切换工作区（工作区面板）会把 ui.json 的默认值改掉，
/// 而启动恢复又可能被某个会话自带的 workdir 覆盖运行时全局值，两者会短时间
/// 分叉。只认一个会让另一批「其实在继承默认」的会话保留旧路径（审计 P1-4）。
fn desktop_wd_inherits_default(wd : String, old_runtime : String, old_persisted : String) -> Bool {
  wd == "" || wd == old_runtime || (old_persisted != "" && wd == old_persisted)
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
    // 工作区隔断：保存设置时同步写回会话，否则切换会话/重启会被会话的旧
    // workdir 覆盖（审计 P1-4）。规则：
    //   · 当前会话总是跟随新设置；
    //   · 其它「继承默认工作区」的会话（空 / 等于旧运行时工作区 / 等于
    //     ui.json 里持久化的旧默认）一并更新；
    //   · 显式绑定过其它工作区的会话保持不动。
    let old_default = ctx.workspace_path.val
    let old_persisted = ctx.ui.val.workdir
    let st_ws = ctx.state.val
    for i, s in st_ws.sessions {
      if i == st_ws.active_session ||
        desktop_wd_inherits_default(s.workdir, old_default, old_persisted) {
        s.workdir = wd2
      }
    }
    desktop_persist_sessions(ctx)
    @mooncoder.set_tool_cwd(wd2)
    ctx.workspace_path.val = wd2
    ctx.workspace_browse_path.val = wd2
    desktop_refresh_workspace(ctx)
    desktop_refresh_ws_dirs(ctx)
    ctx.ui.val = {
      theme,
      base_url,
      api_key,
      model,
      models,
      workdir: wd2,
      dangerous: desktop_clone_models(sd.dangerous),
      permission_rules: desktop_clone_models(sd.permission_rules),
      multi_agent: sd.multi_agent,
      auto_verify: sd.auto_verify,
      executors: sd.executors,
      max_fix_rounds: sd.max_fix_rounds,
      planner_tool_rounds: sd.planner_tool_rounds,
      tool_rounds: sd.tool_rounds,
      plugin_disabled: desktop_clone_models(sd.plugin_disabled),
      integration_enabled: desktop_clone_bool_map(sd.integration_enabled),
      integration_mirror: desktop_clone_bool_map(sd.integration_mirror),
      integration_values: desktop_trim_integration_values(sd, ctx.ui.val),
      permission_mode: desktop_permission_mode_normalize(ctx.ui.val.permission_mode),
      context: desktop_clone_str_map(sd.context),
      debug_log: sd.debug_log,
    }
    ctx.state.val = { ..ctx.state.val, theme: desktop_theme_by_name(theme) }
    desktop_save_ui(ctx.exe_dir, ctx.ui.val)
    @mooncoder.log_set_debug(ctx.ui.val.debug_log)
    @mooncoder.log_info(
      "设置已保存: debug_log=\{ctx.ui.val.debug_log} theme=\{theme} model=\{model}",
    )
    desktop_reload_plugins(ctx)
    desktop_restart_integrations(ctx)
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
    form_auto_name: "",
    field: -1,
    field_caret: 0,
    field_anchor: 0,
    fetch_open: false,
    fetch_loading: false,
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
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
    form_auto_name: "",
    field: -1,
    field_caret: 0,
    field_anchor: 0,
    fetch_open: false,
    fetch_loading: false,
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
    notice: "选择预设可快速填写 API 地址，再点「获取可用模型」选择模型",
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
    form_auto_name: "",
    fetch_open: false,
    fetch_loading: false,
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
    notice: "已填入 \{name} 预设，可点「获取可用模型」选择模型",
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
    ctx.settings.val = { ..sd, notice: "请先点「获取可用模型」并选择模型" }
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
    form_auto_name: "",
    field: -1,
    list_scroll: scroll,
    fetch_open: false,
    fetch_loading: false,
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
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

///|
/// 上下文压缩步进器：步长与上下限来自设置表（见 settings_spec.mbt）。
fn desktop_settings_adjust_context(ctx : DesktopCtx, key : String, delta : Int) -> Unit {
  let sd = ctx.settings.val
  if !desktop_ctx_adjust(sd.context, key, delta) {
    return
  }
  ctx.settings.val = { ..sd, notice: "" }
  ctx.dirty.val = true
  desktop_update_cursor(ctx)
}

///|
/// 会话分区的点击处理（表驱动）。返回是否命中：
///   Toggle 项：key 精确匹配 → 翻转
///   Choice 项：key 形如 "<项>:<取值>" → 设为该取值
fn desktop_settings_click_context(ctx : DesktopCtx, key : String) -> Bool {
  let sd = ctx.settings.val
  match desktop_context_spec(key) {
    Some(spec) =>
      match spec.kind {
        Toggle => {
          let was_on = desktop_ctx_bool(sd.context, spec.key)
          sd.context.set(spec.key, if was_on { "false" } else { "true" })
          let idx = if was_on { 1 } else { 0 }
          let note = if idx < spec.notes.length() {
            spec.notes[idx]
          } else {
            spec.label + (if was_on { "：已关闭（保存后生效）" } else { "：已开启（保存后生效）" })
          }
          ctx.settings.val = { ..sd, notice: note }
          ctx.dirty.val = true
          return true
        }
        _ => ()
      }
    None => ()
  }
  // 分段控件：不引入 split（StringView 惰性迭代容易踩生命周期），直接比对前缀
  for spec in desktop_context_specs() {
    match spec.kind {
      Choice(options~, ..) => {
        let prefix = spec.key + ":"
        if key.has_prefix(prefix) {
          let want = key[prefix.length():].to_owned()
          let mut known = false
          for o in options {
            if o == want {
              known = true
            }
          }
          if known {
            sd.context.set(spec.key, want)
            let mut note = spec.label + "：" + want
            for k, o in options {
              if o == want && k < spec.notes.length() {
                note = spec.notes[k]
              }
            }
            ctx.settings.val = { ..sd, notice: note }
            ctx.dirty.val = true
            return true
          }
        }
      }
      _ => ()
    }
  }
  false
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
  } else if key == "debug_log" {
    ctx.settings.val = {
      ..sd,
      debug_log: !sd.debug_log,
      notice: if sd.debug_log {
        "已关闭调试日志（保存后生效）"
      } else {
        "已开启调试日志（保存后生效）"
      },
    }
  } else if desktop_settings_click_context(ctx, key) {
    // 会话分区：表驱动的开关 / 分段控件（settings_spec.mbt），命中即返回
  } else if key.has_prefix("integration_enabled:") {
    let id = key[20:].to_owned()
    let was_on = desktop_draft_integration_enabled(sd, id)
    sd.integration_enabled.set(id, !was_on)
    let name = @clients.integration_display_name(id)
    ctx.settings.val = {
      ..sd,
      notice: if was_on {
        "已关闭 \{name}"
      } else {
        "已开启 \{name}（保存后连接）"
      },
    }
  } else if key.has_prefix("integration_mirror:") {
    let id = key[19:].to_owned()
    let was_on = desktop_draft_integration_mirror(sd, id)
    sd.integration_mirror.set(id, !was_on)
    let name = @clients.integration_display_name(id)
    ctx.settings.val = {
      ..sd,
      notice: if was_on {
        "\{name}会话不再显示到会话列表"
      } else {
        "\{name}会话将显示到会话列表（保存后生效）"
      },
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
/// Add the permission rule typed in the input field to the draft rules list.
fn desktop_settings_add_rule(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  let text = sd.permission_rule_input.trim().to_owned()
  if text == "" {
    ctx.settings.val = {
      ..sd,
      notice: "请输入权限规则再添加，例如：deny run_command rd /s",
    }
    desktop_repaint(ctx)
    return
  }
  match @mooncoder.parse_permission_rule(text) {
    None => {
      ctx.settings.val = {
        ..sd,
        notice: "规则格式无效（应为 allow|ask|deny <tool> <pattern>）",
      }
      desktop_repaint(ctx)
      return
    }
    Some(_) => ()
  }
  let rules = desktop_clone_models(sd.permission_rules)
  rules.push(text)
  ctx.settings.val = {
    ..sd,
    permission_rules: rules,
    permission_rule_input: "",
    field_caret: 0,
    field_anchor: 0,
    notice: "已添加权限规则（保存后生效）",
  }
  desktop_repaint(ctx)
}

///|
/// Remove one permission rule from the draft list.
fn desktop_settings_remove_rule(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  if idx < 0 || idx >= sd.permission_rules.length() {
    return
  }
  let rules : Array[String] = []
  for i, r in sd.permission_rules {
    if i != idx {
      rules.push(r)
    }
  }
  ctx.settings.val = {
    ..sd,
    permission_rules: rules,
    notice: "已删除权限规则（保存后生效）",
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
/// 「获取可用模型」目标（按供应商卡片）：取该供应商组内当前选中的模型条目
/// （否则取组内第一条）的端点与 Key；纯 ID 条目回落全局配置，JSON 条目
/// api_key 为空表示免 token。
fn desktop_settings_fetch_target(
  ctx : DesktopCtx,
  provider : String,
) -> (String, String, String) {
  let sd = ctx.settings.val
  let target_provider = if provider == "" { "默认供应商" } else { provider }
  let mut base = ctx.ui.val.base_url
  let mut key = desktop_effective_key(ctx)
  let mut chosen = -1
  for i, m in sd.models {
    if desktop_model_provider(m) == target_provider {
      if chosen < 0 {
        chosen = i
      }
      if desktop_model_display(m) == sd.model {
        chosen = i
      }
    }
  }
  if chosen >= 0 {
    let m = sd.models[chosen]
    let b = desktop_model_field(m, "base_url")
    if b != "" {
      base = b
    }
    if m.has_prefix("{") {
      key = desktop_model_field(m, "api_key")
    }
  }
  (target_provider, base, key)
}

///|
/// 解析 OpenAI 兼容 `GET /models` 响应里的 `data[].id` / `data[].name`，按 id 去重。
fn desktop_settings_parse_models(text : String) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  let parsed : @json.Json = try @json.parse(text) catch { _ => @json.null }
  match parsed {
    @json.Object(map) =>
      match map.get("data") {
        Some(@json.Array(items)) =>
          for item in items {
            match item {
              @json.Object(m) => {
                let id = match m.get("id") {
                  Some(@json.String(s)) => s
                  _ => ""
                }
                let nm = match m.get("name") {
                  Some(@json.String(s)) => s
                  _ => ""
                }
                if id != "" {
                  let mut dup = false
                  for existing in out {
                    if existing.0 == id {
                      dup = true
                    }
                  }
                  if !dup {
                    out.push((id, if nm != "" { nm } else { id }))
                  }
                }
              }
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  out
}

///|
/// 从失败响应里提取可读错误信息（`{error:{message}}` 或原始文本片段）。
fn desktop_settings_api_error_text(text : String) -> String {
  let parsed : @json.Json = try @json.parse(text) catch { _ => @json.null }
  let mut msg = ""
  match parsed {
    @json.Object(map) =>
      match map.get("error") {
        Some(@json.Object(em)) =>
          match em.get("message") {
            Some(@json.String(s)) => msg = s
            _ => ()
          }
        Some(@json.String(s)) => msg = s
        _ => ()
      }
    _ => ()
  }
  if msg == "" {
    let t = text.trim().to_owned()
    msg = if t.length() > 160 {
      @mooncoder.js_substr(t, 0, 160) + "…"
    } else {
      t
    }
  }
  msg
}

///|
/// 删除某个供应商卡片（该 provider 组内全部模型）；至少保留一个模型。
fn desktop_settings_remove_provider(ctx : DesktopCtx, provider : String) -> Unit {
  let sd = ctx.settings.val
  let models : Array[String] = []
  let mut removed = 0
  for m in sd.models {
    if desktop_model_provider(m) == provider {
      removed += 1
    } else {
      models.push(m)
    }
  }
  if removed == 0 {
    return
  }
  if models.length() == 0 {
    ctx.settings.val = { ..sd, notice: "至少保留一个模型" }
    desktop_repaint(ctx)
    return
  }
  let mut model = sd.model
  let mut still = false
  for m in models {
    if desktop_model_display(m) == model {
      still = true
    }
  }
  if !still {
    model = desktop_model_display(models[0])
  }
  let close_fetch = sd.fetch_open && sd.fetch_provider == provider
  ctx.settings.val = {
    ..sd,
    models,
    model,
    fetch_open: if close_fetch { false } else { sd.fetch_open },
    fetch_loading: if close_fetch { false } else { sd.fetch_loading },
    fetch_ids: if close_fetch { [] } else { sd.fetch_ids },
    fetch_names: if close_fetch { [] } else { sd.fetch_names },
    fetch_checked: if close_fetch { [] } else { sd.fetch_checked },
    fetch_note: if close_fetch { "" } else { sd.fetch_note },
    notice: "已删除供应商「\{provider}」的 \{removed} 个模型",
  }
  desktop_repaint(ctx)
}

///|
/// 发起 `GET /models` 并进入加载态（卡片与编辑表单共用）。
fn desktop_settings_fetch_begin(
  ctx : DesktopCtx,
  provider : String,
  base : String,
  key : String,
) -> Unit {
  let sd = ctx.settings.val
  if sd.fetch_loading {
    return
  }
  let tg = match ctx.tg {
    Some(t) => t
    None => {
      ctx.settings.val = { ..sd, notice: "内部错误：任务组未就绪" }
      desktop_repaint(ctx)
      return
    }
  }
  ctx.settings.val = {
    ..sd,
    fetch_open: true,
    fetch_loading: true,
    fetch_provider: provider,
    fetch_base: base,
    fetch_key: key,
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
    notice: "正在从 \{base}/models 获取可用模型…",
  }
  desktop_repaint(ctx)
  tg.spawn_bg(() => {
    desktop_settings_fetch_run(ctx, provider, base, key)
  })
}

///|
/// 「获取可用模型」：异步请求指定供应商卡片的 `GET /models`，结果写入草稿供勾选。
fn desktop_settings_fetch_start(ctx : DesktopCtx, provider : String) -> Unit {
  let sd = ctx.settings.val
  if sd.fetch_loading {
    return
  }
  let (provider, base, key) = desktop_settings_fetch_target(ctx, provider)
  if base.trim() == "" {
    ctx.settings.val = {
      ..sd,
      notice: "供应商「\{provider}」没有 API 地址：请先编辑模型填写 base_url",
    }
    desktop_repaint(ctx)
    return
  }
  desktop_settings_fetch_begin(ctx, provider, base, key)
}

///|
/// 编辑/添加表单里的「获取可用模型」：用表单当前填写的端点 / Key / 名称请求。
fn desktop_settings_form_fetch_start(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  if sd.fetch_loading {
    return
  }
  let base0 = sd.edit_base.trim().to_owned()
  let base = if base0 != "" {
    base0
  } else if ctx.ui.val.base_url.trim() != "" {
    ctx.ui.val.base_url.trim().to_owned()
  } else {
    DEFAULT_BASE_URL
  }
  let key = sd.edit_key.trim().to_owned()
  let provider = if sd.edit_provider.trim() != "" {
    sd.edit_provider.trim().to_owned()
  } else {
    "当前提供商"
  }
  desktop_settings_fetch_begin(ctx, provider, base, key)
}

///|
/// 表单点选可用模型后的字段更新：返回 (edit_model, edit_name, form_auto_name)。
/// 显示名为空、仍是上次自动填入值或等于原模型 ID 时，跟随所选模型的显示名；
/// 用户手改过的显示名保持不变（之后换模型也不再覆盖）。
fn desktop_settings_form_pick_fields(
  edit_model : String,
  edit_name : String,
  form_auto_name : String,
  fetched_id : String,
  fetched_name : String,
) -> (String, String, String) {
  if edit_name.trim() == "" || edit_name == form_auto_name || edit_name == edit_model {
    let dname = if fetched_name != "" { fetched_name } else { fetched_id }
    (fetched_id, dname, dname)
  } else {
    (fetched_id, edit_name, "")
  }
}

///|
/// 在表单的可用模型列表里点选模型：填入模型 ID；显示名为空 / 仍是自动填入值时
/// 同步成接口返回的显示名（用户手动改过的显示名保持不变）。
fn desktop_settings_form_pick_model(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  if idx < 0 || idx >= sd.fetch_ids.length() {
    return
  }
  let id = sd.fetch_ids[idx]
  let fetched_name = if idx < sd.fetch_names.length() {
    sd.fetch_names[idx]
  } else {
    ""
  }
  let (new_model, new_name, new_auto) = desktop_settings_form_pick_fields(
    sd.edit_model,
    sd.edit_name,
    sd.form_auto_name,
    id,
    fetched_name,
  )
  ctx.settings.val = {
    ..sd,
    edit_model: new_model,
    edit_name: new_name,
    form_auto_name: new_auto,
    notice: "已选择模型 \{id}",
  }
  desktop_repaint(ctx)
}

///|
/// 后台执行模型列表请求；回到主线程后写回草稿并重绘。
async fn desktop_settings_fetch_run(
  ctx : DesktopCtx,
  provider : String,
  base : String,
  key : String,
) -> Unit {
  let mut url_base = base.trim().to_owned()
  while url_base.length() > 0 && url_base.has_suffix("/") {
    url_base = @mooncoder.js_substr(url_base, 0, url_base.length() - 1)
  }
  let result : Result[String, String] = try {
    let cfg = @mooncoder.Config::make(key, url_base, "")
    Ok(@mooncoder.native_http_get(cfg, "/models"))
  } catch {
    e => Err("网络错误: \{e}")
  }
  let current = ctx.settings.val
  // 面板已关闭或目标已切换：丢弃过期结果
  if !current.fetch_open || current.fetch_base != base ||
    current.fetch_provider != provider {
    return
  }
  match result {
    Err(e) => {
      ctx.settings.val = {
        ..current,
        fetch_loading: false,
        fetch_ids: [],
        fetch_names: [],
        fetch_checked: [],
        fetch_note: e,
        notice: "获取可用模型失败: " + @mooncoder.js_substr(e, 0, 120),
      }
      @mooncoder.log_append("获取可用模型失败 (\{provider}): \{e}")
      desktop_repaint(ctx)
    }
    Ok(text) => {
      let rows = desktop_settings_parse_models(text)
      if rows.length() == 0 {
        let err = desktop_settings_api_error_text(text)
        let note = if err == "" { "接口未返回任何模型" } else { err }
        ctx.settings.val = {
          ..current,
          fetch_loading: false,
          fetch_ids: [],
          fetch_names: [],
          fetch_checked: [],
          fetch_note: note,
          notice: "获取可用模型失败: " + @mooncoder.js_substr(note, 0, 120),
        }
        @mooncoder.log_append("获取可用模型为空 (\{provider}): \{note}")
        desktop_repaint(ctx)
      } else {
        let ids : Array[String] = []
        let names : Array[String] = []
        let checked : Array[Bool] = []
        for r in rows {
          ids.push(r.0)
          names.push(r.1)
          checked.push(true)
        }
        ctx.settings.val = {
          ..current,
          fetch_loading: false,
          fetch_ids: ids,
          fetch_names: names,
          fetch_checked: checked,
          fetch_note: "",
          notice: "已获取 \{ids.length()} 个可用模型（\{provider}）",
        }
        @mooncoder.log_append("获取可用模型成功: \{provider} \{ids.length()} 个")
        desktop_repaint(ctx)
      }
    }
  }
}

///|
/// 勾选/取消勾选某条获取到的模型。
fn desktop_settings_fetch_toggle(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  if idx < 0 || idx >= sd.fetch_checked.length() {
    return
  }
  let checked : Array[Bool] = []
  for i, v in sd.fetch_checked {
    checked.push(if i == idx { !v } else { v })
  }
  ctx.settings.val = { ..sd, fetch_checked: checked, notice: "" }
  desktop_repaint(ctx)
}

///|
/// 把勾选的模型批量写入草稿：同一供应商/端点/Key，显示名自动去重。
fn desktop_settings_fetch_add(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  let models = desktop_clone_models(sd.models)
  let mut added = 0
  let mut skipped = 0
  let mut first_name = ""
  for i, id in sd.fetch_ids {
    let on = i < sd.fetch_checked.length() && sd.fetch_checked[i]
    if !on {
      continue
    }
    let mut exists = false
    for m in models {
      if desktop_model_field(m, "model") == id &&
        desktop_model_provider(m) == sd.fetch_provider {
        exists = true
      }
    }
    if exists {
      skipped += 1
      continue
    }
    let raw_name = if i < sd.fetch_names.length() && sd.fetch_names[i] != "" {
      sd.fetch_names[i]
    } else {
      id
    }
    let display = desktop_unique_display(models, raw_name)
    let entry = "{\"name\":" +
      @mooncoder.json_escape(display) +
      ",\"provider\":" +
      @mooncoder.json_escape(sd.fetch_provider) +
      ",\"model\":" +
      @mooncoder.json_escape(id) +
      ",\"base_url\":" +
      @mooncoder.json_escape(sd.fetch_base) +
      ",\"api_key\":" +
      @mooncoder.json_escape(sd.fetch_key) +
      "}"
    models.push(entry)
    if first_name == "" {
      first_name = display
    }
    added += 1
  }
  if added == 0 {
    ctx.settings.val = {
      ..sd,
      notice: if skipped > 0 {
        "所选模型都已存在（跳过 \{skipped} 个）"
      } else {
        "请先勾选要添加的模型"
      },
    }
    desktop_repaint(ctx)
    return
  }
  ctx.settings.val = {
    ..sd,
    models,
    model: if first_name != "" { first_name } else { sd.model },
    fetch_open: false,
    fetch_loading: false,
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
    notice: "已添加 \{added} 个模型" +
      (if skipped > 0 { "，跳过 \{skipped} 个已存在条目" } else { "" }),
  }
  desktop_repaint(ctx)
}

///|
/// 关闭「获取可用模型」结果面板。
fn desktop_settings_fetch_close(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  ctx.settings.val = {
    ..sd,
    fetch_open: false,
    fetch_loading: false,
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
    notice: "",
  }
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
    4 => sd.permission_rule_input
    10 => sd.edit_name
    11 => sd.edit_model
    12 => sd.edit_base
    13 => sd.edit_key
    14 => sd.edit_provider
    _ =>
      match desktop_integration_field_target(fidx) {
        Some((id, key, _)) => desktop_draft_integration_value(sd, id, key)
        None => ""
      }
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
    4 => { ..sd, permission_rule_input: value, notice: "" }
    10 => { ..sd, edit_name: value, form_auto_name: "", notice: "" }
    11 => { ..sd, edit_model: value, notice: "" }
    12 =>
      {
        ..sd,
        edit_base: value,
        fetch_open: false,
        fetch_loading: false,
        fetch_ids: [],
        fetch_names: [],
        fetch_checked: [],
        fetch_note: "",
        notice: "",
      }
    13 =>
      {
        ..sd,
        edit_key: value,
        fetch_open: false,
        fetch_loading: false,
        fetch_ids: [],
        fetch_names: [],
        fetch_checked: [],
        fetch_note: "",
        notice: "",
      }
    14 =>
      {
        ..sd,
        edit_provider: value,
        fetch_open: false,
        fetch_loading: false,
        fetch_ids: [],
        fetch_names: [],
        fetch_checked: [],
        fetch_note: "",
        notice: "",
      }
    _ =>
      match desktop_integration_field_target(fidx) {
        Some((id, key, _)) => {
          sd.integration_values.set(id + "/" + key, value)
          { ..sd, notice: "" }
        }
        None => sd
      }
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
  // 被删掉的会话不再需要排队消息 / 折叠状态。
  for did in doomed {
    desktop_queue_forget(ctx, did)
    ctx.sidebar_collapsed.val.remove(did)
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
  ctx.scroll_total_cache.val = 0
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
          form_auto_name: "",
          field: -1,
          fetch_open: false,
          fetch_loading: false,
          fetch_ids: [],
          fetch_names: [],
          fetch_checked: [],
          fetch_note: "",
          notice: "",
        }
        // 切分区回到顶部：不同分区高度差很大，留着旧偏移会直接滚过头
        ctx.settings_scroll.val = 0.0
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
      ctx.settings.val = {
        ..sd,
        edit_idx: -1,
        form_new: false,
        form_auto_name: "",
        field: -1,
        fetch_open: false,
        fetch_loading: false,
        fetch_ids: [],
        fetch_names: [],
        fetch_checked: [],
        fetch_note: "",
        notice: "",
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 底栏按钮在表单模式下也要可用：保存会先提交表单，再关闭并持久化。
    if pt_in(l.settings_form_fetch_rect, position) {
      desktop_settings_form_fetch_start(ctx)
      return
    }
    for _, (i, r) in l.settings_fetch_item_rects {
      if pt_in(r, position) {
        desktop_settings_form_pick_model(ctx, i)
        return
      }
    }
    if pt_in(l.settings_fetch_close_rect, position) {
      desktop_settings_fetch_close(ctx)
      return
    }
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
  // 正文滚动后，滚出可视区的控件不能再接收点击（命中区仍是原坐标）。
  // 头部、导航、底栏按钮都在上面处理完了，这里只剩正文内容。
  if !pt_in(l.settings_body_rect, position) {
    ctx.dirty.val = true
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
  // 权限规则：删除 / 添加（在字段命中之后，避免输入框聚焦被吞）
  for _, (idx, r) in l.settings_rule_del_rects {
    if pt_in(r, position) {
      desktop_settings_remove_rule(ctx, idx)
      return
    }
  }
  if pt_in(l.settings_rule_add_rect, position) {
    desktop_settings_add_rule(ctx)
    return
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
  for _, (idx, r) in l.settings_fetch_item_rects {
    if pt_in(r, position) {
      desktop_settings_fetch_toggle(ctx, idx)
      return
    }
  }
  if pt_in(l.settings_fetch_all_rect, position) {
    desktop_settings_fetch_add(ctx)
    return
  }
  for _, (provider, r) in l.settings_fetch_rects {
    if pt_in(r, position) {
      desktop_settings_fetch_start(ctx, provider)
      return
    }
  }
  for _, (provider, r) in l.settings_provider_del_rects {
    if pt_in(r, position) {
      desktop_settings_remove_provider(ctx, provider)
      return
    }
  }
  if pt_in(l.settings_fetch_close_rect, position) {
    desktop_settings_fetch_close(ctx)
    return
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
  // 5. 协作 / 上下文开关（共用 mode_toggle_rects）
  for _, (key, r) in l.settings_mode_toggle_rects {
    if pt_in(r, position) {
      desktop_settings_toggle_mode(ctx, key)
      return
    }
  }
  // 5a. 上下文压缩步进器
  for _, (key, delta, r) in l.settings_context_step_rects {
    if pt_in(r, position) {
      desktop_settings_adjust_context(ctx, key, delta)
      return
    }
  }
  // 5b. 协作步进器：并行执行者数 / 修复轮数
  if pt_in(l.settings_exec_minus_rect, position) {
    let sd = ctx.settings.val
    if sd.executors > 1 {
      ctx.settings.val = { ..sd, executors: sd.executors - 1, notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  if pt_in(l.settings_exec_plus_rect, position) {
    let sd = ctx.settings.val
    if sd.executors < 8 {
      ctx.settings.val = { ..sd, executors: sd.executors + 1, notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  if pt_in(l.settings_rounds_minus_rect, position) {
    let sd = ctx.settings.val
    if sd.max_fix_rounds > 0 {
      ctx.settings.val = { ..sd, max_fix_rounds: sd.max_fix_rounds - 1, notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  if pt_in(l.settings_rounds_plus_rect, position) {
    let sd = ctx.settings.val
    if sd.max_fix_rounds < 5 {
      ctx.settings.val = { ..sd, max_fix_rounds: sd.max_fix_rounds + 1, notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  if pt_in(l.settings_planner_minus_rect, position) {
    let sd = ctx.settings.val
    // 0 = 不限制（∞）
    if sd.planner_tool_rounds > 0 {
      ctx.settings.val = { ..sd, planner_tool_rounds: sd.planner_tool_rounds - 1, notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  if pt_in(l.settings_planner_plus_rect, position) {
    let sd = ctx.settings.val
    if sd.planner_tool_rounds < 64 {
      ctx.settings.val = { ..sd, planner_tool_rounds: sd.planner_tool_rounds + 1, notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  if pt_in(l.settings_tool_minus_rect, position) {
    let sd = ctx.settings.val
    // 步进 4；0 = 不限制（∞）
    if sd.tool_rounds > 0 {
      ctx.settings.val = { ..sd, tool_rounds: (sd.tool_rounds - 4).clamp(min=0, max=200), notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  if pt_in(l.settings_tool_plus_rect, position) {
    let sd = ctx.settings.val
    if sd.tool_rounds < 200 {
      ctx.settings.val = { ..sd, tool_rounds: sd.tool_rounds + 4, notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  // Modal: clicks inside/outside the panel are swallowed.
  ctx.dirty.val = true
}

///|
/// Wheel scrolling inside the settings dialog：插件分区优先独立列表滚动，其余走正文滚动。
fn desktop_settings_wheel(ctx : DesktopCtx, notches : Int) -> Bool {
  if !ctx.settings_open.val || notches == 0 {
    return false
  }
  let sd = ctx.settings.val
  let (p, _) = ctx.hover_pos.val
  // 1. 插件列表独立偏移优先（表单打开时让位给正文）；模型分区改为卡片随正文整体滚动。
  if sd.edit_idx < 0 && !sd.form_new && sd.section == 3 {
    let count = ctx.plugins.val.length()
    let list_rect = ctx.layout.val.settings_list_rect
    if count > 6 && pt_in(list_rect, p) {
      let max_scroll = (count - 6).clamp(min=0, max=10000)
      let next = (sd.list_scroll - notches).clamp(min=0, max=max_scroll)
      if next != sd.list_scroll {
        ctx.settings.val = { ..sd, list_scroll: next }
        ctx.dirty.val = true
      }
      return true
    }
  }
  // 2. 正文整体滚动（指针在正文可视区内）。滚不动的分区也吃掉滚轮，
  //    否则会漏到外面的对话区，用户看到的是「设置挡住了，对话却在滚」。
  let body = ctx.layout.val.settings_body_rect
  if !pt_in(body, p) {
    return false
  }
  let m = desktop_settings_metrics(ctx)
  if m.max_scroll <= 0.0 {
    return true
  }
  let next = (ctx.settings_scroll.val - notches.to_double() * SETTINGS_SCROLL_STEP)
    .clamp(min=0.0, max=m.max_scroll)
  if next != ctx.settings_scroll.val {
    ctx.settings_scroll.val = next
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
  }
  // 审计 P1 同类：这里原本捕获 `msgs[idx]` 下标，等验证跑完再写回。验证期间用户
  // 切了会话，`state.msgs` 已经指向**另一个会话**的数组——结果会写进别的会话，
  // 新会话消息更少时直接越界崩溃。改成 (会话 id, 消息 mid) 稳定寻址。
  let verify_sid = if ctx.state.val.active_session >= 0 &&
    ctx.state.val.active_session < ctx.state.val.sessions.length() {
    ctx.state.val.sessions[ctx.state.val.active_session].id
  } else {
    -1
  }
  let verify_msg = desktop_msg("ai", "自动验证 · \{plan.kind()}\n")
  ctx.state.val.msgs.push(verify_msg)
  let verify_mid = verify_msg.mid
  ctx.dirty.val = true
  tg.spawn_bg(() => {
    @mooncoder.log_append("verify 开始: \{plan.kind()} @ \{verify_wd}")
    let results = @verify.run_plan(plan, workdir=verify_wd)
    let report = @verify.render(results)
    let ok = @verify.all_ok(results)
    let final_text = "自动验证 · \{plan.kind()} · " +
      (if ok { "通过" } else { "未通过" }) + "\n\n" + report
    let wrote = desktop_msg_with(
      ctx.state.val.sessions,
      verify_sid,
      verify_mid,
      fn(m) { m.text = final_text },
    )
    if !wrote {
      @mooncoder.log_append(
        "verify 结果已丢弃：会话 \{verify_sid} 的消息 #\{verify_mid} 已不存在",
      )
    } else {
      // 结论行只追加到发起会话，不污染用户后来切过去的会话
      match desktop_session_by_id(ctx.state.val.sessions, verify_sid) {
        Some(s) =>
          s.msgs.push(
            desktop_msg(
              "sys",
              @verify.summary_line(results) + "（可在设置 → 协作 开启自动修复闭环）",
            ),
          )
        None => ()
      }
    }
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
    return "尚未发现插件。打开「设置 → 插件」可创建示例插件；或把 plugin.json 放到 \{desktop_join_path("<工作目录>", "plugins")}。"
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
      "多 Agent 协同已开启：提交后由模型自行判断——简单问答直接回复，需要实际处理的任务再依次执行 规划 → 执行 → 验证/修复 → 审查。"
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
    trimmed[tokens[0].length() + 1:].to_owned().trim().to_owned()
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
      if st.active_session < 0 || st.active_session >= st.sessions.length() {
        desktop_sys_msg(ctx, "当前没有可压缩的会话。")
        return true
      }
      let sid = st.sessions[st.active_session].id
      // 统一入口：本地摘要同步完成；模型摘要后台排队，失败回落本地。
      let r = desktop_compress_session(ctx, sid)
      desktop_persist_sessions(ctx)
      let act = ctx.state.val.sessions[ctx.state.val.active_session]
      if r == 2 {
        // 模型摘要异步返回，此刻 compressed_upto 还没推进，不报具体条数。
        desktop_sys_msg(
          ctx,
          "已用模型开始压缩早期消息（完成后自动应用；失败自动回落本地摘要）。",
        )
      } else if r == 1 && act.summary != "" {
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
          "多 Agent 协同：\{if ctx.ui.val.multi_agent { "开启" } else { "关闭" }} · 自动验证：\{if ctx.ui.val.auto_verify { "开启" } else { "关闭" }} · 执行者上限：\{ctx.ui.val.executors}（按任务数自动分配） · 修复轮数：\{ctx.ui.val.max_fix_rounds}。用法：/collab on|off",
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
        "多 Agent 角色：规划者（自行判断需求：简单问答直接回复并跳过后续阶段；实际任务先确定任务数并标注依赖，再给出计划）→ 执行者（按独立任务组分配，最多 \{ctx.ui.val.executors} 名，改代码 + 自测）→ 验证者（构建/测试，失败回灌修复 ≤\{ctx.ui.val.max_fix_rounds} 轮）→ 审查者（风险与交付结论）。是否使用 computer_use 由模型检测系统环境与已安装软件后自行决定。当前：\{if ctx.ui.val.multi_agent { "开启" } else { "关闭" }}（/collab on 开启，设置 → 协作 可配置执行者上限与修复轮数）。",
      )
    "/integrations" =>
      if desktop_ascii_lower(arg) == "open" {
        desktop_open_settings_at(ctx, 5)
      } else {
        let sb = StringBuilder()
        sb.write_string("集成状态")
        for p in @clients.integration_providers() {
          let enabled = desktop_ui_integration_enabled(ctx.ui.val, p.id)
          let status = match g_integrations.val.runtimes.get(p.id) {
            Some(rt) => (rt.status)()
            None => if enabled { "等待连接" } else { "未启用" }
          }
          let mirror = if desktop_ui_integration_mirror(ctx.ui.val, p.id) {
            "开"
          } else {
            "关"
          }
          sb.write_string(" · ")
          sb.write_string(p.name)
          sb.write_string("：")
          sb.write_string(status)
          sb.write_string("（镜像")
          sb.write_string(mirror)
          sb.write_string("）")
        }
        sb.write_string("。输入 /integrations open 打开「设置 → 集成」。")
        desktop_sys_msg(ctx, sb.to_string())
      }
    _ =>
      desktop_sys_msg(
        ctx,
        "未知命令 \{cmd}。可用：/settings /model /url /key /theme /themes /config /verify /plugins /collab /agents /integrations",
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
/// 当前权限模式是否只允许工作区内修改（sandbox_paths = true）。
/// 输入区「工作区内修改 / 完全权限」共用这一判定。
fn desktop_sandbox_paths(ctx : DesktopCtx) -> Bool {
  desktop_permission_mode_normalize(ctx.ui.val.permission_mode) != "full"
}

///|
/// 按工作目录计算本次任务的用户规则与组织 Policies：
/// ui.json 的 permissions.rules + `.mooncoder\permissions.json` / exe 旁 permissions.json，
/// Policies 来自 exe 旁 mooncoder-policies.json 与 `.mooncoder\policies.json`（只收紧）。
fn desktop_permission_rules_for(
  ctx : DesktopCtx,
  workdir : String,
) -> (Array[@mooncoder.PermissionRule], Array[@mooncoder.PermissionRule]) {
  let (file_user, policy) = @mooncoder.load_permission_rules_for_dirs(
    workdir,
    ctx.exe_dir,
  )
  let user : Array[@mooncoder.PermissionRule] = []
  for r in @mooncoder.parse_permission_rule_strings(ctx.ui.val.permission_rules) {
    user.push(r)
  }
  for r in file_user {
    user.push(r)
  }
  (user, policy)
}

///|
/// 危险操作确认（全局串行）：并行执行者 / 后台会话可能同时请求确认，
/// 单一 pending_confirm 槽位若被覆盖，前一个确认会永远等不到结果而卡住。
async fn desktop_confirm_tool(
  ctx : DesktopCtx,
  name : String,
  args : String,
  cancelled~ : () -> Bool = fn() { false },
) -> Bool {
  // 完全权限：不再逐个弹窗确认（用户已在输入区显式授权）。
  if !desktop_sandbox_paths(ctx) {
    @mooncoder.log_append("confirm \{name}: 完全权限模式，直接放行")
    return true
  }
  if ctx.session_allow.val.contains(name) {
    @mooncoder.log_append("confirm \{name}: allowlist 命中，直接放行")
    return true
  }
  // 排队：同一时刻只展示一个确认弹窗，避免并行执行者互相覆盖。
  while ctx.confirm_lock.val && !ctx.done.val && !cancelled() {
    @async.sleep(50)
  }
  if ctx.done.val || cancelled() {
    @mooncoder.log_append("confirm \{name}: 已停止，放弃确认")
    return false
  }
  // 排队期间可能有别的任务选择“总是允许”，拿到锁后重新检查。
  if ctx.session_allow.val.contains(name) {
    @mooncoder.log_append("confirm \{name}: 排队期间已加入 allowlist，直接放行")
    return true
  }
  ctx.confirm_lock.val = true
  defer {
    ctx.pending_confirm.val = None
    ctx.confirm_lock.val = false
  }
  @mooncoder.log_append("confirm \{name}: allowlist 未命中，弹窗确认")
  let decision : Ref[Int] = Ref(0)
  // 给确认弹窗一份人类可读摘要（命令 / 脚本 / 参数 / 超时 / 写入预览），
  // 而不是原始参数 JSON。
  ctx.pending_confirm.val = Some({
    name,
    args: @mooncoder.describe_tool_call(name, args),
    decision,
  })
  desktop_repaint(ctx)
  // All MoonBit code runs on the main thread under the gpui-driven external
  // event loop, so sleeping here lets pointer events flow and the UI writes
  // `decision` — the agent task just suspends. 用户停止或会话删除时立即结束等待，
  // 避免确认弹窗把 agent 永久挂住。
  while decision.val == 0 && !ctx.done.val && !cancelled() {
    @async.sleep(50)
  }
  if decision.val == 0 && (ctx.done.val || cancelled()) {
    @mooncoder.log_append("confirm \{name}: 等待确认期间已停止，视为拒绝")
    desktop_repaint(ctx)
    return false
  }
  if decision.val == 2 {
    ctx.session_allow.val.set(name, true)
    @mooncoder.log_append("confirm \{name}: 总是允许 → allowlist 已写入")
  }
  desktop_repaint(ctx)
  decision.val == 1 || decision.val == 2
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
  // 兜底清理：无论 pipeline 正常结束、报错还是被取消，都必须清掉主会话与
  // 所有子会话的 generating / stop_requested，否则执行者子会话会一直显示“生成中”。
  let finish_cleanup = fn() {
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
    desktop_persist_sessions(ctx)
    desktop_repaint(ctx)
  }
  defer finish_cleanup()
  // 清理旧版本并行路径残留的空占位「执行者」子会话（没有任何 AI 输出/工具记录），
  // 避免侧栏出现一个永远空白、让人看不懂的执行者条目。
  let clean_st = ctx.state.val
  let act_id = if clean_st.active_session >= 0 &&
    clean_st.active_session < clean_st.sessions.length() {
    clean_st.sessions[clean_st.active_session].id
  } else {
    -1
  }
  let kept_sessions : Array[Session] = []
  let mut removed_stale = false
  for s in clean_st.sessions {
    let mut drop = false
    if s.parent == task_session_id && !s.generating && s.agent_name == "执行者" {
      let mut has_ai = false
      for m in s.msgs {
        if m.role == "ai" &&
          (m.text.trim().to_owned() != "" ||
            m.reasoning.trim().to_owned() != "" ||
            m.tool_log.length() > 0) {
          has_ai = true
        }
      }
      if !has_ai {
        drop = true
      }
    }
    if drop {
      removed_stale = true
    } else {
      kept_sessions.push(s)
    }
  }
  if removed_stale {
    let new_idx = if act_id >= 0 {
      desktop_session_index_in(kept_sessions, act_id)
    } else {
      clean_st.active_session
    }
    ctx.state.val = {
      ..clean_st,
      sessions: kept_sessions,
      active_session: if new_idx >= 0 { new_idx } else { 0 },
    }
    desktop_persist_sessions_throttled(ctx)
  }
  // 上一次异常退出的执行者子会话可能残留生成态，本轮开始前先清一遍。
  for s in ctx.state.val.sessions {
    if s.parent == task_session_id {
      s.generating = false
      s.stop_requested = false
    }
  }
  // 稳定寻址（审计 P1）：只持有 (会话 id, 消息 id)，写入时重新解析。
  // 会话被压缩（msgs 数组被重建）/ 被删除后写不中 → 丢弃，绝不落到别的消息上。
  let stage_mid = Ref(0)
  let got_output = Ref(false)
  // 当前阶段对应的子智能体会话（跨会话管理：侧栏可见 / 可打开 / 可续聊）。
  let child_id = Ref(-1)
  let child_mid = Ref(0)
  // 并行执行者视图：执行者下标 → (origin 消息 mid, 子会话 id, 子会话消息 mid)。
  // 每名执行者有独立的侧栏子会话与转录，互不交错。
  let exec_views : Ref[Map[Int, (Int, Int, Int)]] = Ref(Map([]))
  // 写入原语：mid <= 0 或目标已消失返回 false（调用方据此跳过持久化 / 重绘）。
  let write_msg = fn(sid : Int, mid : Int, f : (ChatMsg) -> Unit) -> Bool {
    if mid <= 0 {
      return false
    }
    desktop_msg_with(ctx.state.val.sessions, sid, mid, f)
  }
  // 规划阶段先按普通 mooncoder 回复展示：只有确认是实际任务（规划者调用工具，
  // 或流水线进入执行/验证/审查阶段）才升级为「协作 · 规划者」消息并创建规划者子会话。
  // 这样开启多 Agent 时的简单问答不会出现规划横幅与空的子会话。
  let planner_provisional = Ref(false)
  let planner_agent_title = Ref("")
  let promote_planner = fn() {
    if !planner_provisional.val {
      return
    }
    planner_provisional.val = false
    if stage_mid.val <= 0 {
      return
    }
    let title = planner_agent_title.val
    let copy_text = Ref("")
    let copy_reasoning = Ref("")
    let copy_tools : Array[String] = []
    let main_ok = write_msg(task_session_id, stage_mid.val, fn(m) {
      if m.agent == "" {
        m.agent = title
      }
      copy_text.val = m.text
      copy_reasoning.val = m.reasoning
      for t in m.tool_log {
        copy_tools.push(t)
      }
    })
    if !main_ok {
      return
    }
    let label = desktop_collab_agent_label("规划")
    let cid = desktop_ensure_child_session(ctx, task_session_id, label)
    child_id.val = cid
    child_mid.val = 0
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
      cs.msgs.push(desktop_msg("sys", "—— " + title + " ——"))
      let cm = desktop_msg("ai", copy_text.val)
      cm.reasoning = copy_reasoning.val
      for t in copy_tools {
        cm.tool_log.push(t)
      }
      child_mid.val = cm.mid
      cs.msgs.push(cm)
      cs.title = label
      cs.generating = true
    }
    desktop_persist_sessions_throttled(ctx)
    if origin_is_active() {
      desktop_repaint(ctx)
    }
  }
  // 每个阶段同时写入两条转录：主会话（带子 Agent 标签）与独立子会话。
  let begin_stage = fn(name : String, desc : String) {
    if !origin_alive() {
      return
    }
    if name == "规划" && stage_mid.val == 0 && !planner_provisional.val {
      let label = desktop_collab_agent_label(name)
      let title = if desc == "" { label } else { label + " · " + desc }
      planner_agent_title.val = title
      planner_provisional.val = true
      let stage_msg = desktop_msg("ai", "")
      stage_mid.val = stage_msg.mid
      origin_msgs.push(stage_msg)
      got_output.val = false
      child_id.val = -1
      child_mid.val = 0
      desktop_persist_sessions_throttled(ctx)
      if origin_is_active() {
        desktop_repaint(ctx)
      }
      return
    }
    if planner_provisional.val {
      promote_planner()
    }
    if stage_mid.val > 0 {
      ignore(write_msg(task_session_id, stage_mid.val, fn(prev) {
        if prev.text == "" && prev.reasoning == "" && prev.tool_log.length() == 0 {
          prev.text = "（本阶段无输出）"
        }
      }))
    }
    let label = desktop_collab_agent_label(name)
    let title = if desc == "" { label } else { label + " · " + desc }
    let stage_msg = desktop_agent_msg(title, "")
    stage_mid.val = stage_msg.mid
    origin_msgs.push(stage_msg)
    got_output.val = false
    // 为当前阶段准备一个可独立打开的 child session。
    let cid = desktop_ensure_child_session(ctx, task_session_id, label)
    child_id.val = cid
    child_mid.val = 0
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
      let cm = desktop_msg("ai", "")
      child_mid.val = cm.mid
      cs.msgs.push(cm)
      cs.title = label
      cs.generating = true
    }
    desktop_persist_sessions_throttled(ctx)
    if origin_is_active() {
      desktop_repaint(ctx)
    }
  }
  let append = fn(s : String) {
    if !origin_alive() || stage_mid.val <= 0 {
      return
    }
    if s != "" {
      got_output.val = true
      ignore(write_msg(task_session_id, stage_mid.val, fn(m) { m.text = m.text + s }))
      // 同步写入子智能体会话转录
      ignore(write_msg(child_id.val, child_mid.val, fn(m) { m.text = m.text + s }))
      desktop_persist_sessions_throttled(ctx)
      if origin_is_active() {
        desktop_repaint(ctx)
      }
    }
  }
  // ---- 并行执行者回调（多执行者时每人有独立子会话与消息）----
  let exec_begin = fn(
    idx : Int,
    total : Int,
    desc : String,
    task_brief : String,
    full_prompt : String,
  ) -> Unit {
    if !origin_alive() {
      return
    }
    // 并行执行者路径不会先触发 on_stage("执行")，这里同样把暂存的规划阶段升级为协作消息。
    if planner_provisional.val {
      promote_planner()
    }
    let label = "执行者 \{idx + 1}/\{total}"
    let title = if desc == "" { label } else { label + " · " + desc }
    // 主会话与子会话都先显示规划者分配的任务清单，避免打开执行者只见空内容、
    // 不知道自己在执行什么；随后流式输出接在清单之后。
    let assignment = if task_brief.trim().to_owned() == "" {
      ""
    } else {
      "📋 规划者分配的任务：\n" + task_brief + "\n\n"
    }
    let om = desktop_agent_msg(title, assignment)
    let omid = om.mid
    origin_msgs.push(om)
    let cid = desktop_ensure_child_session(ctx, task_session_id, label)
    let mut cmid = 0
    let st = ctx.state.val
    let ci = desktop_session_index(st, cid)
    if ci >= 0 {
      let cs = st.sessions[ci]
      // 子会话保留执行者实际收到的完整任务说明（用户目标 + 计划 + 分工任务）。
      cs.msgs.push(desktop_msg("user", "任务：\n" + full_prompt))
      cs.msgs.push(desktop_msg("sys", "—— \{title} ——"))
      let cm = desktop_msg("ai", assignment)
      cmid = cm.mid
      cs.msgs.push(cm)
      cs.title = label
      cs.generating = true
    }
    exec_views.val.set(idx, (omid, cid, cmid))
    desktop_persist_sessions_throttled(ctx)
    if origin_is_active() {
      desktop_repaint(ctx)
    }
  }
  let exec_view = fn(idx : Int) -> (Int, Int, Int)? {
    exec_views.val.get(idx)
  }
  let exec_append = fn(idx : Int, s : String) -> Unit {
    if !origin_alive() || s == "" {
      return
    }
    if exec_view(idx) is Some(v) {
      let (omid, cid, cmid) = v
      ignore(write_msg(task_session_id, omid, fn(m) { m.text = m.text + s }))
      ignore(write_msg(cid, cmid, fn(m) { m.text = m.text + s }))
      desktop_persist_sessions_throttled(ctx)
      if origin_is_active() {
        desktop_repaint(ctx)
      }
    }
  }
  let exec_reasoning = fn(idx : Int, s : String) -> Unit {
    if !origin_alive() || s == "" {
      return
    }
    if exec_view(idx) is Some(v) {
      let (omid, cid, cmid) = v
      let grow = fn(m : ChatMsg) {
        m.reasoning = m.reasoning + s
        if m.text == "" {
          m.show_reasoning = true
        }
      }
      ignore(write_msg(task_session_id, omid, grow))
      ignore(write_msg(cid, cmid, grow))
      desktop_persist_sessions_throttled(ctx)
      if origin_is_active() {
        desktop_repaint(ctx)
      }
    }
  }
  let exec_tool = fn(idx : Int, name : String, args : String) -> Unit {
    if !origin_alive() {
      return
    }
    let mut a = args
    if a.length() > 60 {
      a = @mooncoder.js_substr(a, 0, 60) + "…"
    }
    let line = "[调用] \{name} \{a}"
    if exec_view(idx) is Some(v) {
      let (omid, cid, cmid) = v
      let push = fn(m : ChatMsg) { m.tool_log.push(line) }
      ignore(write_msg(task_session_id, omid, push))
      ignore(write_msg(cid, cmid, push))
    }
    desktop_repaint(ctx)
  }
  let exec_tool_result = fn(idx : Int, result : String) -> Unit {
    if !origin_alive() {
      return
    }
    let mut r = result
    if r.length() > 200 {
      r = @mooncoder.js_substr(r, 0, 200) + "…"
    }
    let line = "[完成] \{r}"
    if exec_view(idx) is Some(v) {
      let (omid, cid, cmid) = v
      let push = fn(m : ChatMsg) { m.tool_log.push(line) }
      ignore(write_msg(task_session_id, omid, push))
      ignore(write_msg(cid, cmid, push))
    }
    desktop_repaint(ctx)
  }
  let (perm_rules, policy_rules) = desktop_permission_rules_for(ctx, task_workdir)
  @orchestrator.run_pipeline(
    config,
    prompt,
    history~,
    @orchestrator.PipelineOptions::make(
      ctx.ui.val.auto_verify,
      ctx.ui.val.max_fix_rounds,
      executors=ctx.ui.val.executors,
      planner_tool_rounds=ctx.ui.val.planner_tool_rounds,
      tool_rounds=ctx.ui.val.tool_rounds,
      context_tokens=desktop_ctx_int(ctx.ui.val.context, "context_window"),
    ),
    should_stop=origin_stop,
    on_stage=fn(name, desc) {
      begin_stage(name, desc)
    },
    on_delta=fn(s) { append(s) },
    on_executor_stage=fn(i, t, d, b, p) { exec_begin(i, t, d, b, p) },
    on_executor_delta=fn(i, s) { exec_append(i, s) },
    on_executor_reasoning=fn(i, s) { exec_reasoning(i, s) },
    on_executor_tool=fn(i, n, a) { exec_tool(i, n, a) },
    on_executor_tool_result=fn(i, r) { exec_tool_result(i, r) },
    on_reasoning=fn(s) {
      if !origin_alive() || stage_mid.val <= 0 { return }
      let grow = fn(m : ChatMsg) {
        m.reasoning = m.reasoning + s
        if !got_output.val {
          m.show_reasoning = true
        }
      }
      ignore(write_msg(task_session_id, stage_mid.val, grow))
      ignore(write_msg(child_id.val, child_mid.val, fn(m) { m.reasoning = m.reasoning + s }))
      desktop_persist_sessions_throttled(ctx)
      desktop_repaint(ctx)
    },
    on_tool=fn(name, args) {
      if !origin_alive() || stage_mid.val <= 0 { return }
      // 规划者开始调用工具说明这确实是需要执行的任务：先升级为协作消息/子会话。
      if planner_provisional.val {
        promote_planner()
      }
      let mut a = args
      if a.length() > 60 {
        a = @mooncoder.js_substr(a, 0, 60) + "…"
      }
      let line = "[调用] \{name} \{a}"
      let push = fn(m : ChatMsg) { m.tool_log.push(line) }
      ignore(write_msg(task_session_id, stage_mid.val, push))
      ignore(write_msg(child_id.val, child_mid.val, push))
      desktop_repaint(ctx)
    },
    on_tool_result=fn(result) {
      if !origin_alive() || stage_mid.val <= 0 { return }
      let mut r = result
      if r.length() > 200 {
        r = @mooncoder.js_substr(r, 0, 200) + "…"
      }
      let line = "[完成] \{r}"
      let push = fn(m : ChatMsg) { m.tool_log.push(line) }
      ignore(write_msg(task_session_id, stage_mid.val, push))
      ignore(write_msg(child_id.val, child_mid.val, push))
      desktop_persist_sessions_throttled(ctx)
      desktop_repaint(ctx)
    },
    on_done=fn(result) {
      let alive = origin_alive()
      let stopped = origin_stop()
      // 规划阶段尚未升级 = 模型判定为可直接回答的简单问答（或规划阶段失败）。
      let direct_answer = planner_provisional.val
      match result {
        Ok(reply) => {
          if !got_output.val && alive {
            let placeholder = if stopped {
              "（已停止，无文本输出）"
            } else if reply == "" {
              if direct_answer {
                "（模型返回了空回复）"
              } else {
                "（协作流程结束，无文本输出）"
              }
            } else {
              reply
            }
            if stage_mid.val > 0 {
              ignore(write_msg(task_session_id, stage_mid.val, fn(m) { m.text = placeholder }))
            } else {
              origin_msgs.push(desktop_agent_msg("协作", placeholder))
            }
            ignore(write_msg(child_id.val, child_mid.val, fn(m) {
              if m.text == "" {
                m.text = placeholder
              }
            }))
          }
          @mooncoder.log_append("collab done ok=true stopped=\{stopped}")
        }
        Err(err) => {
          if stopped {
            // 用户主动停止不是失败：保留已收内容，只追加停止说明，不弹失败提示。
            if stage_mid.val > 0 {
              append("\n\n⏹ 已停止（保留以上已收内容）")
            }
            if alive {
              origin_msgs.push(
                desktop_msg("sys", if direct_answer { "已停止当前请求。" } else { "已停止当前协作任务。" }),
              )
            }
            @mooncoder.log_append("collab stopped")
          } else {
            let hint = @mooncoder.collaboration_error_hint(err)
            let detail = if hint != "" { err + "\n" + hint } else { err }
            if direct_answer {
              // 简单问答走的是普通回复外观，失败时也按普通请求失败展示。
              if stage_mid.val > 0 {
                ignore(write_msg(task_session_id, stage_mid.val, fn(m) {
                  m.text = if m.text.trim() == "" {
                    "（请求失败：\{detail}）"
                  } else {
                    m.text + "\n\n（请求失败：\{detail}）"
                  }
                }))
              }
              if alive {
                origin_msgs.push(desktop_msg("sys", "请求失败: \{detail}"))
              }
              @mooncoder.log_append("多 Agent 规划阶段（直接回答）失败: \{err}")
            } else {
              append("\n\n（协作失败：\{detail}）")
              if alive {
                origin_msgs.push(desktop_msg("sys", "协作失败: \{detail}"))
              }
              @mooncoder.log_append("多 Agent 协作失败: \{err}")
              @mooncoder.log_append("collab done ok=false")
            }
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
    sandbox_paths=desktop_sandbox_paths(ctx),
    rules=perm_rules,
    policy_rules=policy_rules,
    confirm=async fn(name, args) {
      desktop_confirm_tool(ctx, name, args, cancelled=origin_stop)
    },
  )
}

///|
/// Async submit: push the user message, spawn a background agent task that
/// streams the reply into a live "ai" message. Never blocks the UI loop.
///|
/// 拼接多条文本（跳过空白项），用于 Ctrl+Enter 把排队消息 + 当前输入合成一条。
fn desktop_join_messages(parts : Array[String]) -> String {
  let sb = StringBuilder()
  let mut first = true
  for part in parts {
    let t = part.trim().to_owned()
    if t != "" {
      if !first {
        sb.write_string("\n\n")
      }
      sb.write_string(t)
      first = false
    }
  }
  sb.to_string()
}

///|
/// Ctrl+Enter「插话」：把当前输入与所有排队消息合成一条，请求停止当前生成，
/// 并把它插到队列最前面；生成真正结束后由 `desktop_maybe_flush_queue` 发送。
fn desktop_interject_queue(ctx : DesktopCtx) -> Unit {
  let st = ctx.state.val
  if st.active_session < 0 || st.active_session >= st.sessions.length() {
    return
  }
  let parts : Array[String] = []
  for text in desktop_queue_active(ctx) {
    parts.push(text)
  }
  if st.input.trim() != "" {
    parts.push(st.input)
  }
  if parts.length() == 0 {
    return
  }
  let combined = desktop_join_messages(parts)
  if combined == "" {
    return
  }
  let sid = st.sessions[st.active_session].id
  desktop_queue_clear(ctx, sid)
  desktop_queue_prepend(ctx, sid, combined)
  st.sessions[st.active_session].stop_requested = true
  ctx.state.val = {
    ..ctx.state.val,
    input: "",
    input_caret: 0,
    input_anchor: 0,
    input_view_row: 0,
    input_view_manual: false,
    input_manual_caret: 0,
    busy: true,
  }
  desktop_sys_msg(ctx, "已请求停止当前生成；停止后立即发送插话（含排队消息）。")
  ctx.dirty.val = true
}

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
    // 生成中：斜杠命令仍立即执行；普通消息进入队列，等生成结束自动发送。
    if prompt.trim().has_prefix("/") {
      if desktop_handle_command(ctx, prompt) {
        ctx.state.val = {
          ..ctx.state.val,
          input: "",
          input_caret: 0,
          input_anchor: 0,
        }
        desktop_repaint(ctx)
        return
      }
    }
    if st0.attachments.length() > 0 {
      desktop_sys_msg(ctx, "生成中无法排队附件，请等待当前回复结束后再发送。")
      return
    }
    let sid = st0.sessions[st0.active_session].id
    desktop_queue_add(ctx, sid, prompt)
    ctx.state.val = {
      ..ctx.state.val,
      input: "",
      input_caret: 0,
      input_anchor: 0,
      input_view_row: 0,
      input_view_manual: false,
      input_manual_caret: 0,
    }
    ctx.dirty.val = true
    desktop_repaint(ctx)
    return
  }
  // 附件拼进 prompt（文本读内容 100KB 截断；图片走多模态直发；二进制只提示）
  let att_prefix = desktop_attachments_prompt(st0.attachments)
  let image_paths = desktop_collect_image_paths(ctx, st0.attachments)
  @mooncoder.log_debug("附件收集: 共 \{st0.attachments.length()} 个，图片 \{image_paths.length()} 个")
  let full_prompt = if att_prefix != "" {
    att_prefix + prompt
  } else {
    prompt
  }
  if desktop_handle_command(ctx, prompt) {
    ctx.state.val = { ..ctx.state.val, input: "", input_caret: 0, input_anchor: 0 }
    desktop_repaint(ctx)
    return
  }
  // 集成镜像会话只读：正常消息不会发回外部平台，避免用户误以为已发送。
  if st0.active_session >= 0 && st0.active_session < st0.sessions.length() &&
    st0.sessions[st0.active_session].integration != "" {
    desktop_sys_msg(
      ctx,
      "此会话是外部平台（飞书 / 泛微 OA）的镜像，请在对应客户端中回复；桌面端输入不会发送到外部平台（斜杠命令仍可用）。",
    )
    ctx.state.val = {
      ..ctx.state.val,
      input: "",
      input_caret: 0,
      input_anchor: 0,
    }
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
    input_view_row: 0,
    input_view_manual: false,
    input_manual_caret: 0,
  }
  ctx.last_timer_sec.val = -1
  // 会话历史（多轮上下文）：必须在写入本轮 user 消息之前快照，
  // 否则历史里会重复包含当前 prompt。
  let history = desktop_history_msgs(
    st0.sessions[st0.active_session],
    desktop_ctx_int(ctx.ui.val.context, "recent_msgs"),
    desktop_ctx_int(ctx.ui.val.context, "recent_chars"),
  )
  @mooncoder.log_debug("会话历史: \{history.length()} 条（已带上多轮上下文）")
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
  if st.sessions[st.active_session].integration == "" &&
    (st.sessions[st.active_session].title == "新会话" ||
      st.sessions[st.active_session].title == "") {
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
    // 发起会话被删除后已无接收者：当作「停止」，避免继续白烧 token。
    if !origin_alive() {
      return true
    }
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
        // 是否简单问答 / 是否需要操作本机或代码库，均由模型依据用户需求自行判断，
        // 不再使用关键词/长度等硬编码规则做路由。
        // 未开启多 Agent 时统一走带完整工具的 agent 循环：模型自行决定直接回答还是调用工具。
        // 开启多 Agent 时交给规划者判断：简单问答直接回复，只有实际任务才拆分执行。
        if ctx.ui.val.multi_agent && !active_is_child {
          desktop_run_multi_agent(ctx, config, prompt, origin_alive~, origin_is_active~, origin_stop=origin_stop_requested, origin_msgs, history, task_session_id, task_workdir)
        } else {
        // A live (empty) AI message is appended immediately into the ORIGIN
        // session's msgs — switching away never breaks it.
        // 审计 P1：回调不再持有数组下标（压缩 / 裁剪后会指向别的消息），
        // 只记 (task_session_id, ai_mid)，写入时重新解析；找不到就丢弃。
        let ai_msg = desktop_msg("ai", "")
        let ai_mid = ai_msg.mid
        origin_msgs.push(ai_msg)
        let content = Ref("")
        let got_content = Ref(false)
        let dropped = Ref(false)
        let apply = fn(f : (ChatMsg) -> Unit) -> Bool {
          let ok = desktop_msg_with(ctx.state.val.sessions, task_session_id, ai_mid, f)
          if !ok && !dropped.val {
            dropped.val = true
            @mooncoder.log_append("结果已丢弃：会话 \{task_session_id} 的消息 #\{ai_mid} 已不存在")
          }
          ok
        }
        let on_delta = fn(s : String) {
          // first content delta auto-collapses the reasoning section
          let first = !got_content.val
          got_content.val = true
          content.val = content.val + s
          let text = content.val
          if !apply(fn(m) {
            if first {
              m.show_reasoning = false
            }
            m.text = text
          }) {
            return
          }
          desktop_persist_sessions_throttled(ctx)
          if origin_is_active() {
            desktop_repaint(ctx)
          }
        }
        let on_reasoning = fn(s : String) {
          let expand = !got_content.val
          if !apply(fn(m) {
            m.reasoning = m.reasoning + s
            // while nothing else is visible yet, keep the thinking expanded
            if expand {
              m.show_reasoning = true
            }
          }) {
            return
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
              let answer = stop_note(base)
              ignore(apply(fn(m) { m.text = answer }))
            }
            Err(err) => {
              // 错误显示在 AI 回复位置（用户视线所在）；后台会话仅写回原会话
              let hint = @mooncoder.collaboration_error_hint(err)
              let detail = if hint != "" { err + "\n" + hint } else { err }
              let failure = stop_note("（请求失败：\{detail}）")
              ignore(apply(fn(m) { m.text = failure }))
              if was_active {
                ctx.state.val.msgs.push(desktop_msg("sys", "请求失败: \{detail}"))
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
          // 重试进度显示在 AI 消息里（发起会话；激活时才触发重绘）。
          // 关键：重试会重新流式输出，必须清空累计缓冲与旧文本，否则旧内容
          // 会与重试内容拼接，UI/持久化出现重复段落（审计 P1-6）。
          content.val = ""
          got_content.val = false
          let note = "⟳ 瞬时错误重试 (\{n}/\{total})"
          if !apply(fn(m) {
            m.text = note
            m.reasoning = ""
            m.show_reasoning = false
          }) {
            return
          }
          desktop_persist_sessions_throttled(ctx)
          if origin_is_active() {
            desktop_repaint(ctx)
          }
        }
        let on_tool = fn(name : String, args : String) {
            if !origin_alive() {
              return
            }
            let mut a = args
            if a.length() > 60 {
              a = @mooncoder.js_substr(a, 0, 60) + "…"
            }
            ignore(apply(fn(m) { m.tool_log.push("[运行] \{name} \{a}") }))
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
            ignore(apply(fn(m) { m.tool_log.push(text) }))
            desktop_persist_sessions_throttled(ctx)
            desktop_repaint(ctx)
          }
          let (single_rules, single_policy_rules) = desktop_permission_rules_for(
            ctx,
            task_workdir,
          )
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
            max_rounds=ctx.ui.val.tool_rounds,
            context_tokens=desktop_ctx_int(ctx.ui.val.context, "context_window"),
            sandbox_paths=desktop_sandbox_paths(ctx),
            rules=single_rules,
            policy_rules=single_policy_rules,
            confirm=async fn(name, args) {
              // session-level "always allow" list (memory only)
              desktop_confirm_tool(
                ctx,
                name,
                args,
                cancelled=origin_stop_requested,
              )
            },
          )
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
  let text_w = desktop_layout_text_width(state.width, side, wsp)
  let total = desktop_total_lines(ctx, state, text_w)
  let input_w = desktop_input_box_width(state, side, wsp)
  let queue_h = desktop_queue_height(desktop_queue_active(ctx).length())
  let queue_gap = if queue_h > 0.0 { 8.0 } else { 0.0 }
  let visible = ((state.height - STATUS_H - desktop_input_height(state, input_w) -
    queue_h - queue_gap - 46.0 - TOOLBAR_H - WELCOME_H) / LINE_HEIGHT)
    .to_int()
    .clamp(min=1, max=10000)
  let max_scroll = if total > visible { total - visible } else { 0 }
  // 新消息/流式增长使总行数增加时：scroll > 0（正在回看历史）则同步增加
  // 回看偏移，保持视口里的旧内容不动；scroll == 0（滚动条在底部）继续贴底跟随。
  // prev_total <= 0 表示刚切换会话/尚未建过帧，不做跨会话补偿。
  let prev_total = ctx.scroll_total_cache.val
  let adjusted = if state.scroll > 0 && prev_total > 0 && total > prev_total {
    state.scroll + (total - prev_total)
  } else {
    state.scroll
  }
  ctx.scroll_total_cache.val = total
  ctx.state.val = { ..state, scroll: adjusted.clamp(min=0, max=max_scroll) }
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
      let at = desktop_index_at_x(line_txt, p.x() - r.left(), size)
      return Some((mi, (start + at).clamp(min=start, max=end)))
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
  let rects = l.input_line_rects
  if rects.length() == 0 {
    return state.input.length()
  }
  let mut chosen = -1
  for i, (_start, _txt, r) in rects {
    if p.y() >= r.top() && p.y() < r.top() + r.size().height() {
      chosen = i
    }
  }
  if chosen < 0 {
    let top = rects[0].2.top()
    let idx = ((p.y() - top) / LINE_HEIGHT).to_int()
    chosen = idx.clamp(min=0, max=rects.length() - 1)
  }
  let (start, line_txt, r) = rects[chosen]
  let at = desktop_index_at_x(line_txt, p.x() - r.left(), FONT_SIZE)
  start + at.clamp(min=0, max=line_txt.length())
}

///|
/// Mouse hit-testing + scrollbar drag.
fn desktop_handle_pointer(
  ctx : DesktopCtx,
  kind : Int, // 7 move, 8 down, 9 up
  position : @primitives.Point,
  pressed : Bool, // primary button down for this event
  ctrl~ : Bool = false, // Ctrl 按下（工作区文件：插入路径而非打开）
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
    pt_in(l.sidebar_track_rect, position) ||
    pt_in(l.queue_rect, position) ||
    pt_in(l.workspace_root_rect, position) ||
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
      let total = desktop_input_row_count(ctx)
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
    // 侧栏会话列表滚动条拖拽：thumb 顶部对齐（0 = 列表顶部）
    if ctx.sidebar_scroll_drag.val is Some(grab) {
      let track_h = l.sidebar_track_rect.size().height()
      let thumb_h = l.sidebar_thumb_rect.size().height()
      if track_h > thumb_h && l.sidebar_scrollable > 0 {
        let ty = position.y() - grab
        let ratio = ((ty - l.sidebar_track_rect.top()) / (track_h - thumb_h))
          .clamp(min=0.0, max=1.0)
        let target = (ratio * l.sidebar_scrollable.to_double()).to_int()
        if target != ctx.sidebar_scroll.val {
          ctx.sidebar_scroll.val = target
          ctx.dirty.val = true
        }
      }
      desktop_update_cursor(ctx)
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
    let inp_track_hit = desktop_rect(
      l.input_track_rect.left() - 6.0,
      l.input_track_rect.top(),
      l.input_track_rect.size().width() + 12.0,
      l.input_track_rect.size().height(),
    )
    let inp_thumb_hit = desktop_rect(
      inp_track_hit.left(),
      l.input_thumb_rect.top() - 2.0,
      inp_track_hit.size().width(),
      (l.input_thumb_rect.size().height() + 4.0).clamp(min=1.0, max=100000.0),
    )
    let inp_scroll_active = l.input_track_rect.size().height() > 0.0 &&
      !ctx.settings_open.val &&
      !ctx.help_open.val &&
      !ctx.exit_confirm_open.val &&
      ctx.delete_gen_pending.val < 0
    if inp_scroll_active && pt_in(inp_thumb_hit, position) {
      // 抓住 thumb：记录 grab 偏移（指针相对 thumb 顶部的行比例）
      let track_h = l.input_track_rect.size().height()
      let total = desktop_input_row_count(ctx)
      let visible = 6
      let thumb_h = desktop_clamp(
        track_h * visible.to_double() / total.to_double(),
        16.0,
        track_h,
      )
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
      let total = desktop_input_row_count(ctx)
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
      ctx.model_query.val = ""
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
          ctx.model_query.val = ""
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
        ctx.model_query.val = ""
        desktop_open_settings_at(ctx, 1)
        desktop_update_cursor(ctx)
        return
      }
      if !pt_in(l.model_panel_rect, position) && !pt_in(l.inp_model_rect, position) {
        ctx.panel_open.val = 0
        ctx.model_query.val = ""
        ctx.dirty.val = true
      }
    } else if ctx.panel_open.val == 3 {
      let mut consumed = false
      for _, (i, r) in l.perm_panel_items {
        if !consumed && pt_in(r, position) {
          let mode = if i == 1 { "full" } else { "workspace" }
          ctx.ui.val = { ..ctx.ui.val, permission_mode: mode }
          desktop_save_ui(ctx.exe_dir, ctx.ui.val)
          @mooncoder.log_append("permission mode -> \{mode}")
          ctx.panel_open.val = 0
          ctx.dirty.val = true
          consumed = true
        }
      }
      if consumed {
        desktop_update_cursor(ctx)
        return
      }
      if !pt_in(l.perm_panel_rect, position) && !pt_in(l.inp_perm_rect, position) {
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
      // 「更多」弹出项优先（弹窗在菜单项上层）
      if ctx.more_menu_open.val {
        let mut picked = false
        for _, (ii, r) in l.sidebar_more_rects {
          if !picked && pt_in(r, position) {
            picked = true
            ctx.more_menu_open.val = false
            if ii == 0 {
              desktop_open_plugins_dir(ctx)
            } else {
              desktop_create_plugin_session(ctx)
            }
            desktop_update_cursor(ctx)
            return
          }
        }
        if !picked {
          // 点弹窗外：仅收起弹窗
          ctx.more_menu_open.val = false
          ctx.dirty.val = true
          desktop_update_cursor(ctx)
          return
        }
      }
      for _, (kind, r) in l.sidebar_menu_rects {
        if pt_in(r, position) {
          if kind == 2 {
            ctx.more_menu_open.val = !ctx.more_menu_open.val
            ctx.dirty.val = true
          } else {
            ctx.more_menu_open.val = false
            desktop_sidebar_menu(ctx, kind)
          }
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
    if ctx.sidebar_open.val && pt_in(l.sidebar_search_icon_rect, position) {
      // 点击搜索图标：展开并聚焦；再次点击收起并清空搜索词。
      if desktop_sidebar_search_visible(state) {
        ctx.state.val = {
          ..ctx.state.val,
          sidebar_search_focus: false,
          sidebar_query: "",
          input_focused: false,
        }
        ctx.sidebar_scroll.val = 0
      } else {
        ctx.state.val = { ..ctx.state.val, sidebar_search_focus: true, input_focused: false }
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if ctx.sidebar_open.val && pt_in(l.sidebar_new_ws_rect, position) {
      desktop_new_workspace(ctx)
      desktop_update_cursor(ctx)
      return
    }
    for _, (workdir, r) in l.sidebar_ws_new_rects {
      if pt_in(r, position) {
        desktop_new_session_in_workdir(ctx, workdir)
        desktop_update_cursor(ctx)
        return
      }
    }
    for _, (key, r) in l.sidebar_ws_toggle_rects {
      if pt_in(r, position) {
        let cur = match ctx.workspace_collapsed.val.get(key) {
          Some(v) => v
          None => false
        }
        ctx.workspace_collapsed.val.set(key, !cur)
        // 执行者小组折叠不重置侧栏滚动位置，避免列表跳回顶部。
        if !key.has_prefix("#exec:") {
          ctx.sidebar_scroll.val = 0
        }
        ctx.dirty.val = true
        desktop_update_cursor(ctx)
        return
      }
    }
    if ctx.sidebar_open.val && pt_in(l.sidebar_refresh_rect, position) {
      desktop_reload_sessions(ctx)
      desktop_update_cursor(ctx)
      return
    }
    // 侧栏滚动条：命中区左右各放宽 6px；thumb 内按下=拖拽，轨道=跳转
    let sb_track_hit = desktop_rect(
      l.sidebar_track_rect.left() - 6.0,
      l.sidebar_track_rect.top(),
      l.sidebar_track_rect.size().width() + 12.0,
      l.sidebar_track_rect.size().height(),
    )
    if ctx.sidebar_open.val && l.sidebar_scrollable > 0 &&
      l.sidebar_track_rect.size().height() > 0.0 &&
      pt_in(sb_track_hit, position) {
      let track_top = l.sidebar_track_rect.top()
      let track_h = l.sidebar_track_rect.size().height()
      let thumb_h = l.sidebar_thumb_rect.size().height()
      if track_h > thumb_h {
        let grab = if pt_in(l.sidebar_thumb_rect, position) {
          position.y() - l.sidebar_thumb_rect.top()
        } else {
          let half = thumb_h * 0.5
          let ty = (position.y() - half).clamp(
            min=track_top,
            max=track_top + track_h - thumb_h,
          )
          let ratio = ((ty - track_top) / (track_h - thumb_h)).clamp(
            min=0.0,
            max=1.0,
          )
          ctx.sidebar_scroll.val = (ratio * l.sidebar_scrollable.to_double()).to_int()
          half
        }
        ctx.sidebar_scroll_drag.val = Some(grab)
        ctx.dirty.val = true
        desktop_update_cursor(ctx)
        return
      }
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
    if ctx.workspace_open.val && pt_in(l.workspace_root_rect, position) {
      desktop_browse_workspace(ctx, ctx.workspace_path.val)
      desktop_repaint(ctx)
      desktop_update_cursor(ctx)
      return
    }
    if ctx.workspace_open.val && pt_in(l.workspace_back_rect, position) {
      let parent = desktop_parent_dir(ctx.workspace_browse_path.val)
      if parent != "" {
        desktop_browse_workspace(ctx, parent)
        desktop_repaint(ctx)
      }
      desktop_update_cursor(ctx)
      return
    }
    if ctx.workspace_open.val {
      for _, (f, r) in l.workspace_file_rects {
        if pt_in(r, position) {
          let browse = ctx.workspace_browse_path.val
          let full = desktop_join_path(browse, f)
          if ctrl {
            // Ctrl+点击：沿用旧行为，把路径插入输入框
            let st = ctx.state.val
            let added = (if st.input == "" { "" } else { " " }) + full
            ctx.state.val = {
              ..st,
              input: st.input + added,
              input_caret: st.input.length() + added.length(),
              input_anchor: st.input.length() + added.length(),
              input_focused: true,
            }
          } else if @mooncoder.js_is_dir(full) {
            // 文件夹：只改变面板浏览路径，不改变代理工作目录
            desktop_browse_workspace(ctx, full)
          } else {
            // 文件：用系统默认程序打开查看（关联失败回退记事本）
            @mooncoder.js_shell_open(full)
          }
          desktop_repaint(ctx)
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
        ctx.model_query.val = ""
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
        ctx.model_query.val = ""
        ctx.dropdown_open.val = false
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.inp_perm_rect, position) {
      if ctx.panel_open.val == 3 {
        ctx.panel_open.val = 0
      } else {
        ctx.panel_open.val = 3
        ctx.model_query.val = ""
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
    // 3a-1. 排队消息卡片：✎ 编辑 / ➤ 立即发送 / ✕ 移除（只作用于当前会话）
    if ctx.state.val.active_session >= 0 &&
      ctx.state.val.active_session < ctx.state.val.sessions.length() &&
      (l.queue_edit_rects.length() > 0 ||
        l.queue_send_rects.length() > 0 ||
        l.queue_remove_rects.length() > 0) {
      let qsid = ctx.state.val.sessions[ctx.state.val.active_session].id
      for _, (qi, r) in l.queue_edit_rects {
        if pt_in(r, position) {
          desktop_queue_edit(ctx, qsid, qi)
          ctx.dirty.val = true
          desktop_update_cursor(ctx)
          return
        }
      }
      for _, (qi, r) in l.queue_send_rects {
        if pt_in(r, position) {
          desktop_queue_send_now(ctx, qsid, qi)
          ctx.dirty.val = true
          desktop_update_cursor(ctx)
          return
        }
      }
      for _, (qi, r) in l.queue_remove_rects {
        if pt_in(r, position) {
          desktop_queue_remove(ctx, qsid, qi)
          ctx.dirty.val = true
          desktop_update_cursor(ctx)
          return
        }
      }
    }
    // 队列区域的空白点击不穿透到文稿 / 输入框
    if pt_in(l.queue_rect, position) {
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
      // 折叠/展开子会话：优先于条目选择
      for _, (pid, r) in l.sidebar_toggle_rects {
        if !consumed && pt_in(r, position) {
          let cur = desktop_sidebar_collapsed(ctx.sidebar_collapsed.val, pid)
          ctx.sidebar_collapsed.val.set(pid, !cur)
          ctx.dirty.val = true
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
    if ctx.sidebar_scroll_drag.val is Some(_) {
      ctx.sidebar_scroll_drag.val = None
      ctx.dirty.val = true
    }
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
///
/// 先消费后台线程投递的集成事件（P1-5）：平台消息 / 流式增量都只在 UI 线程
/// 落地，避免与渲染线程并发改同一个 msgs 数组。事件不产生窗口事件时也要
/// 消费，所以这一句在 for 循环之前、且不依赖 events 是否为空。
fn desktop_handle_events(ctx : DesktopCtx, events : Array[@platform.Event]) -> Unit {
  desktop_apply_integration_events(ctx)
  for event in events {
    if event.window() == ctx.window {
      let kind = event.kind()
      match kind {
        @platform.Resized(width~, height~) => {
          if width > 0.0 && height > 0.0 && !width.is_nan() && !height.is_nan() {
            let (vw, vh) = desktop_view_size(width, height)
            @mooncoder.log_debug(
              "resize: 事件 \{width}x\{height} → 视口 \{vw}x\{vh}",
            )
            ctx.state.val = { ..ctx.state.val, width: vw, height: vh }
            // B: 拖动边框时 WM_SIZE 风暴 — 记录时间戳，present_if_dirty 节流
            ctx.resize_pending.val = true
            ctx.last_resize_ms.val = @mooncoder.js_now_ms()
            ctx.dirty.val = true
          }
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
          } else if ctx.panel_open.val == 2 && text != "\r" {
            ctx.model_query.val = ctx.model_query.val + text
            ctx.dirty.val = true
          } else if ctx.state.val.sidebar_search_focus && ctx.sidebar_open.val && text != "\r" {
            ctx.state.val = {
              ..ctx.state.val,
              sidebar_query: ctx.state.val.sidebar_query + text,
            }
            ctx.sidebar_scroll.val = 0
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
          } else if ctx.panel_open.val == 2 {
            ctx.model_query.val = desktop_drop_last(ctx.model_query.val)
            ctx.dirty.val = true
          } else if ctx.state.val.sidebar_search_focus && ctx.sidebar_open.val {
            ctx.state.val = {
              ..ctx.state.val,
              sidebar_query: desktop_drop_last(ctx.state.val.sidebar_query),
            }
            ctx.sidebar_scroll.val = 0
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
          } else if ctx.panel_open.val == 2 {
            ignore(ctx.model_query.val)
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
          @primitives.PointerButtonPressed(
            position~,
            button=@primitives.Primary,
            modifiers~,
          ),
        ) => desktop_handle_pointer(ctx, 8, position, true, ctrl=modifiers.control())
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
          } else if ctx.sidebar_open.val &&
            pt_in(ctx.layout.val.sidebar_list_rect, position) {
            // 侧栏会话列表滚动：前推滚轮 = 往上看更早的会话（偏移减小），
            // 与列表「顶部为起点」的坐标方向一致。
            let max_side = ctx.layout.val.sidebar_scrollable
            let next = (ctx.sidebar_scroll.val - notches * 48).clamp(
              min=0,
              max=max_side,
            )
            if next != ctx.sidebar_scroll.val {
              ctx.sidebar_scroll.val = next
              ctx.dirty.val = true
            }
          } else if position.y() > ctx.state.val.height - STATUS_H - desktop_input_height_of(ctx) - 8.0 &&
            position.x() >= MARGIN + (if ctx.sidebar_open.val { SIDEBAR_W } else { 0.0 }) &&
            position.x() < ctx.state.val.width - MARGIN - (if ctx.workspace_open.val { WORKSPACE_W } else { 0.0 }) {
            // 输入视口滚动（悬停优先）：指针在输入框容器内即滚动输入文本视口，
            // 无论是否聚焦（Bug：旧条件要求聚焦，悬停未聚焦时滚轮无效）。
            // 前推 = 看更早的行；无溢出内容时此分支为空操作（不抢 transcript）。
            let total = desktop_input_row_count(ctx)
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
            @mooncoder.log_debug("wheel notches=\{notches} scroll \{before} -> \{ctx.state.val.scroll}")
            ctx.dirty.val = true
          }
        }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.PageUp, ..),
        ) =>
          if !ctx.settings_open.val {
            let visible = ((ctx.state.val.height - STATUS_H - desktop_input_height_of(ctx) - 46.0) / LINE_HEIGHT).to_int().clamp(min=1, max=200)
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
            let visible = ((ctx.state.val.height - STATUS_H - desktop_input_height_of(ctx) - 46.0) / LINE_HEIGHT).to_int().clamp(min=1, max=200)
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
            } else if f == 4 {
              desktop_settings_add_rule(ctx)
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
              ctx.workspace_browse_path.val = wd2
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
          } else if modifiers.control() {
            // 生成中 Ctrl+Enter = 插话：合并排队消息 + 当前输入，停止后立即发送。
            if desktop_active_generating(ctx.state.val) &&
              (ctx.state.val.input.trim() != "" ||
                desktop_queue_active(ctx).length() > 0) {
              desktop_interject_queue(ctx)
            } else {
              desktop_input_insert(ctx, "\n")
            }
            ctx.dirty.val = true
          } else if modifiers.shift() {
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
          } else if ctx.more_menu_open.val {
            ctx.more_menu_open.val = false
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
              ctx.settings.val = {
                ..sd,
                edit_idx: -1,
                form_new: false,
                form_auto_name: "",
                field: -1,
                fetch_open: false,
                fetch_loading: false,
                fetch_ids: [],
                fetch_names: [],
                fetch_checked: [],
                fetch_note: "",
                notice: "",
              }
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
            ctx.model_query.val = ""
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
  if ctx.done.val || ctx.host.state() != DesktopHostState::Running {
    ctx.dirty.val = false
    return
  }
  if ctx.dirty.val {
    // 非 busy present 失败后的退避窗口：保持 dirty，到点自动重试，避免黑屏定格。
    if @mooncoder.js_now_ms() < ctx.present_retry_at.val {
      return
    }
    // B: resize 风暴节流 — 拖动中最多 ~12fps 重建，静默 100ms 后补一帧
    if ctx.resize_pending.val && @mooncoder.js_now_ms() - ctx.last_resize_ms.val < 100.0 {
      mc_ui_wake()
      return
    }
    ctx.resize_pending.val = false
    match ctx.host.window_metrics(ctx.window) {
      Ok((w, h, s)) => {
        if w > 0.0 && h > 0.0 {
          let (vw, vh) = desktop_view_size(w, h)
          ctx.state.val = { ..ctx.state.val, width: vw, height: vh, scale: s }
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
                  @mooncoder.log_debug("settings ime_set_caret 返回 \{rc}（field=\{f}）")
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
                  @mooncoder.log_debug("tasks ime_set_caret 返回 \{rc}（field=\{f}）")
                }
              }
            }
          }
        } else if ctx.panel_open.val == 2 {
          // 输入区模型下拉搜索框：IME 候选窗跟随搜索词光标
          let mr = ctx.layout.val.model_search_rect
          if mr.size().width() > 0.0 {
            let qtext = ctx.model_query.val
            let cx = (mr.left() + 10.0 + desktop_text_width(qtext, SMALL_SIZE) + 1.0)
              .clamp(min=mr.left() + 10.0, max=mr.right() - 4.0)
            let cy = mr.top() + 5.0
            ignore(
              ctx.host.set_text_composition_caret(
                ctx.window,
                desktop_rect(cx, cy, 1.0, 18.0),
              ),
            )
            let hwnd = g_desktop_hwnd.val
            if hwnd != 0L {
              let px = (cx * ctx.state.val.scale).to_int()
              let py = ((cy + 18.0) * ctx.state.val.scale).to_int()
              ignore(desktop_ime_set_caret(hwnd, px, py))
            }
          }
        } else if ctx.state.val.sidebar_search_focus && ctx.sidebar_open.val {
          // 侧栏搜索框：IME 候选窗跟随搜索框光标（原先缺失 → 候选窗飘到
          // 上次输入框位置 / 窗口左上角）。
          let sr = ctx.layout.val.sidebar_search_rect
          if sr.size().width() > 0.0 {
            let stext = ctx.state.val.sidebar_query
            let cx = (sr.left() + 10.0 + desktop_text_width(stext, SMALL_SIZE) + 1.0)
              .clamp(min=sr.left() + 10.0, max=sr.right() - 4.0)
            let cy = sr.top() + 7.0
            ignore(
              ctx.host.set_text_composition_caret(
                ctx.window,
                desktop_rect(cx, cy, 1.0, 18.0),
              ),
            )
            let hwnd = g_desktop_hwnd.val
            if hwnd != 0L {
              let px = (cx * ctx.state.val.scale).to_int()
              let py = ((cy + 18.0) * ctx.state.val.scale).to_int()
              let rc = desktop_ime_set_caret(hwnd, px, py)
              if !ctx.ime_logged.val {
                ctx.ime_logged.val = true
                @mooncoder.log_debug("sidebar ime_set_caret 返回 \{rc}")
              }
            }
          }
        } else if ctx.state.val.input_focused {
          let ir = ctx.layout.val.input_rect
          let irows = desktop_input_rows(ctx)
          let (ci, ccol) = desktop_input_caret_loc(irows, ctx.state.val.input_caret)
          let cline = irows[ci].0
          let att_row_h = if ctx.state.val.attachments.length() > 0 { 30.0 } else { 0.0 }
          let vis_row = (ci - ctx.state.val.input_view_row).clamp(min=0, max=5)
          let cx = ir.left() + 12.0 + desktop_line_prefix_width(cline, ccol, FONT_SIZE, ctx.state.val.input.length() <= 4000)
          let cy_phys = ir.top() + 36.0 + att_row_h + vis_row.to_double() * LINE_HEIGHT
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
              @mooncoder.log_debug("ime_set_caret 首次返回 \{rc}（1=成功, hwnd=\{hwnd}, pt=\{px},\{py}）")
            }
          }
        }
      }
      Err(_) => ctx.done.val = true
    }
    // present 失败会设置未来的重试时间；此时保留 dirty，到点再重试。
    if @mooncoder.js_now_ms() >= ctx.present_retry_at.val {
      ctx.dirty.val = false
    }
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
  let dispatch_timeout = match timeout {
    Some(t) =>
      if @mooncoder.is_windows() {
        t
      } else if t > default_timeout {
        default_timeout
      } else {
        t
      }
    None => default_timeout
  }
  self.ctx.poll_count.val = self.ctx.poll_count.val + 1
  let pc = self.ctx.poll_count.val
  if pc <= 10 || pc % 100 == 0 {
    @mooncoder.log_debug("poll #\{pc}")
  }
  match self.ctx.host.dispatch(dispatch_timeout) {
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
        @mooncoder.log_debug("dispatch #\{pc} events=\{events.length()}: \{kinds}")
      }
      desktop_handle_events(self.ctx, events)
    }
  }
  // 生成结束后自动发送该会话队列里的下一条消息。
  desktop_maybe_flush_queue(self.ctx)
  desktop_present_if_dirty(self.ctx)
}

///|
impl @external_loop_integration.ExternalEventLoop for GpuiLoop with fn get_wakeup_callback_for_foreign_thread(
  _self,
) {
  // Called from the async runtime's dedicated waiting thread.
  // 契约（external_loop.mbt）：回调只能直接调 C FFI，且 FFI 内不得做任何
  // MoonBit 引用计数。这里唯一做的事是 PostThreadMessageW(WM_NULL)：
  // 不读全局、不取 Host、不构造 Result（审计 P1-1）。
  () => mc_ui_wake()
}

///|
impl @external_loop_integration.ExternalEventLoop for GpuiLoop with fn terminate(
  self,
) {
  ignore(self.ctx.host.request_exit())
  self.ctx.done.val = true
}

///|
pub async fn desktop_main(host : &DesktopHost) -> Unit {
  let exe_dir = desktop_exe_dir()
  // 审计 P2-3：日志默认落 exe 旁（不可写时回落 %LOCALAPPDATA%\mooncoder），
  // 用户侧出事才有现场可查。必须在其它 log_append 之前初始化。
  @mooncoder.log_init(exe_dir)
  // 审计 P3：崩溃处理器要在任何窗口 / 异步任务之前装好，否则早期崩溃
  // （比如 Host::start 失败）就没有现场。
  @mooncoder.crash_install()
  @mooncoder.log_append("=== main 开始 ===")
  @mooncoder.log_append("host started")
  // 调试钩子：MOONCODER_WINDOW_SIZE=1180x560 指定初始窗口尺寸（默认 1180x780），
  // 用于在小窗口下核对设置正文滚动等布局。不设置时行为不变。
  let mut win_w = 1180
  let mut win_h = 780
  let size_env = @mooncoder.js_env_get("MOONCODER_WINDOW_SIZE")
  if size_env != "" {
    // "1180x560" → [1180, 560]（复用任务表单的数字扫描，支持 x / X / 逗号分隔）
    let nums = desktop_tasks_scan_ints(size_env)
    if nums.length() > 0 {
      win_w = nums[0].clamp(min=480, max=10000)
    }
    if nums.length() > 1 {
      win_h = nums[1].clamp(min=360, max=10000)
    }
    @mooncoder.log_debug("调试: 初始窗口 \{win_w}x\{win_h}")
  }
  let window = desktop_required(
    host.create_window(win_w, win_h, "mooncoder desktop"),
  )
  let (width, height, scale) = desktop_required(host.window_metrics(window))
  @mooncoder.log_append("window created \{width}x\{height} scale=\{scale}")
  // 会话文件放 exe 旁（兼容旧 dist 路径）；中文目录同样可读写
  let sessions_beside = desktop_join_path(exe_dir, "mooncoder-sessions.json")
  g_sessions_path.val = sessions_beside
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
  let (sessions, active_loaded) = desktop_load_sessions()
  let active_session = if active_loaded < 0 || active_loaded >= sessions.length() {
    0
  } else {
    active_loaded
  }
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
    scroll_total_cache: Ref(0),
    wrap_cache: Ref(Map([])),
    cursor_kind: Ref(-1),
    sidebar_open: Ref(true),
    workspace_open: Ref(false),
    workspace_files: Ref([]),
    workspace_path: Ref(if cwd_env == "" { "." } else { cwd_env }),
    workspace_browse_path: Ref(if cwd_env == "" { "." } else { cwd_env }),
    workspace_dirs: Ref([]),
    panel_open: Ref(0),
    model_query: Ref(""),
    settings_open: Ref(false),
    settings: Ref(desktop_settings_draft(prefs)),
    plugins: Ref([]),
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
    more_menu_open: Ref(false),
    last_timer_sec: Ref(-1),
    last_wake_ms: Ref(0.0),
    poll_count: Ref(0),
    pending_confirm: Ref(None),
    confirm_lock: Ref(false),
    session_allow: Ref(Map([])),
    exit_confirm_open: Ref(false),
    resize_pending: Ref(false),
    last_resize_ms: Ref(0.0),
    err_dumped: Ref(false),
    present_busy_seen: Ref(0),
    present_busy_last_ms: Ref(0.0),
    present_retry_at: Ref(0.0),
    ime_logged: Ref(false),
    blink_phase: Ref(-1),
    input_drag: Ref(false),
    msg_drag: Ref(false),
    sidebar_scroll: Ref(0),
    sidebar_scroll_drag: Ref(None),
    sidebar_collapsed: Ref(Map([])),
    workspace_collapsed: Ref(Map([])),
    session_queue: Ref([]),
    last_session_save: Ref(0.0),
    settings_drag: Ref(false),
    settings_scroll: Ref(0.0),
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
  // 工作区面板默认浏览代理工作区根目录。
  ctx.workspace_browse_path.val = ctx.workspace_path.val
  desktop_refresh_workspace(ctx)
  // 诊断日志：工作区最终取值与列目录来源（排查「列出盘符根目录」问题）。
  let ws_listing = @mooncoder.list_dir_public(ctx.workspace_path.val)
  @mooncoder.log_debug(
    "工作区初始化: proc_cwd=\{proc_cwd} raw=\{raw_cwd} resolved=\{ctx.workspace_path.val} tool_cwd=\{@mooncoder.tool_cwd()} exe=\{exe_dir}",
  )
  @mooncoder.log_debug(
    "工作区列表: " + @mooncoder.js_substr(ws_listing.replace(old="\n", new="|"), 0, 160),
  )
  // 发现插件并把启用的插件工具注入核心工具表
  desktop_reload_plugins(ctx)
  // 调试钩子：MOONCODER_OPEN_SETTINGS=5 或 5@120 启动即打开设置分区（可选指定
  // 正文滚动像素），用于截图核对布局。不设置时完全不生效。
  let open_settings_env = @mooncoder.js_env_get("MOONCODER_OPEN_SETTINGS")
  if open_settings_env != "" {
    let at = match open_settings_env.find("@") {
      Some(i) => i
      None => open_settings_env.length()
    }
    let sec_parts = desktop_tasks_scan_ints(open_settings_env[:at].to_owned())
    let sec = if sec_parts.length() > 0 {
      sec_parts[0].clamp(min=0, max=6)
    } else {
      0
    }
    let scroll_px = if at < open_settings_env.length() {
      let tail = desktop_tasks_scan_ints(
        open_settings_env[at + 1:].to_owned(),
      )
      if tail.length() > 0 {
        tail[0].to_double()
      } else {
        0.0
      }
    } else {
      0.0
    }
    desktop_open_settings_at(ctx, sec)
    ctx.settings_scroll.val = scroll_px.clamp(min=0.0, max=100000.0)
    @mooncoder.log_debug("调试: 打开设置分区 \{sec}（scroll=\{scroll_px}）")
  }
  // Register the external event loop before any real async work starts,
  // as required by moonbitlang/core/async.
  let loop_impl = GpuiLoop::{ ctx }
  mc_ui_bind_wake()
  @async.set_external_event_loop(loop_impl)
  // 工作区跟随会话：启动时恢复激活会话绑定的工作区。
  desktop_apply_session_workdir(ctx, ctx.state.val.active_session)
  desktop_present(ctx)
  // Keeper task: run until the window is closed; agent tasks are spawned
  // into this group from the Enter key handler and stream on the main thread.
  @async.with_task_group(tg => {
    ctx.tg = Some(tg)
    // 启动外部平台集成（设置 → 集成，凭据来自 mooncoder-ui.json）
    desktop_restart_integrations(ctx)
    let mut job_poll_tick = 0
    while !ctx.done.val && host.state() != DesktopHostState::Stopped {
      @async.sleep(16)
      job_poll_tick += 1
      // 每 4 个 16ms tick（约 64ms）轮询一次后台作业完成状态；
      // poll_job_notifications 保证每个作业只通知一次，输出本身由作业工具按需读取。
      if job_poll_tick >= 4 {
        job_poll_tick = 0
        for note in @mooncoder.poll_job_notifications() {
          desktop_sys_msg(ctx, note)
        }
      }
    }
  })
  let state_desc = match host.state() {
    DesktopHostState::Running => "Running"
    DesktopHostState::Quiescing => "Quiescing"
    _ => "Stopped"
  }
  @mooncoder.log_append("keeper 退出, host.state=\{state_desc} done=\{ctx.done.val}")
  ignore(host.destroy_window(window))
  ignore(host.stop())
  @mooncoder.log_append("=== main 结束 ===")
}
