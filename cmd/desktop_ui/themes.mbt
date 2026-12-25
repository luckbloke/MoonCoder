// 桌面主题与默认模型/危险工具列表（从 main.mbt 拆出）。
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
  diff_add_fg : @primitives.Color // diff 新增行文字
  diff_add_bg : @primitives.Color // diff 新增行底色
  diff_del_fg : @primitives.Color // diff 删除行文字
  diff_del_bg : @primitives.Color // diff 删除行底色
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
      diff_add_fg: desktop_c(22, 120, 50),
      diff_add_bg: desktop_c(232, 247, 236),
      diff_del_fg: desktop_c(190, 45, 40),
      diff_del_bg: desktop_c(253, 235, 234),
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
      diff_add_fg: desktop_c(110, 230, 140),
      diff_add_bg: desktop_c(14, 36, 22),
      diff_del_fg: desktop_c(255, 120, 110),
      diff_del_bg: desktop_c(44, 18, 20),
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
      diff_add_fg: desktop_c(133, 220, 150),
      diff_add_bg: desktop_c(12, 70, 60),
      diff_del_fg: desktop_c(230, 110, 100),
      diff_del_bg: desktop_c(70, 30, 30),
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
      diff_add_fg: desktop_c(22, 120, 50),
      diff_add_bg: desktop_c(232, 247, 236),
      diff_del_fg: desktop_c(190, 45, 40),
      diff_del_bg: desktop_c(253, 235, 234),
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
      diff_add_fg: desktop_c(150, 240, 170),
      diff_add_bg: desktop_c(26, 60, 38),
      diff_del_fg: desktop_c(240, 130, 120),
      diff_del_bg: desktop_c(55, 30, 30),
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
      diff_add_fg: desktop_c(110, 231, 183),
      diff_add_bg: desktop_c(16, 48, 42),
      diff_del_fg: desktop_c(244, 114, 114),
      diff_del_bg: desktop_c(52, 24, 34),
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
      diff_add_fg: desktop_c(160, 220, 170),
      diff_add_bg: desktop_c(30, 44, 35),
      diff_del_fg: desktop_c(230, 130, 125),
      diff_del_bg: desktop_c(48, 30, 31),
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
