// 设置项表驱动：会话（上下文压缩）分区的设置全部由一张表描述。
//
// 之前新增一个设置要改 6 处：UiPrefs 字段、SettingsDraft 字段、默认值、
// load_ui 解析、save_ui 写盘、settings_draft 拷贝，再加渲染与命中处理。
// 「摘要生成方式」就是这么散进去的。现在只剩表里一行：
//
//   { key, label, desc, kind, default, notes }
//
// 渲染（开关 / 步进器 / 分段控件）、命中键、步长与上下限、JSON 读写、
// 默认值、提示文案 全部由本表推导。

///|
/// 设置控件类型。
priv enum SettingKind {
  /// 开关（点击整行切换）
  Toggle
  /// 步进器：− 当前值 ＋
  Steps(lo~ : Int, hi~ : Int, step~ : Int)
  /// 分段控件：按顺序渲染 options，命中键为 `"<key>:<option>"`
  Choice(options~ : Array[String], labels~ : Array[String])
}

///|
/// 一个设置项。
priv struct SettingSpec {
  key : String // UI 命中键，同时是 JSON 里的键
  label : String
  desc : String
  kind : SettingKind
  default : String // 字符串化存储：Toggle "true"/"false"、Steps 十进制、Choice 选项值
  notes : Array[String] // Toggle: [打开, 关闭]；Choice: 与 options 对齐；Steps: []
  zero_label : String // Steps 值为 0 时的显示（""=显示 0，"∞"=不限）
}

///|
/// 表：顺序即渲染顺序。
fn desktop_context_specs() -> Array[SettingSpec] {
  [
    {
      key: "auto_compress",
      label: "自动压缩早期消息",
      desc: "总字符超过阈值后自动折叠；关闭仅保留手动 /compress",
      kind: Toggle,
      default: "true",
      notes: [
        "已开启自动压缩（保存后生效）",
        "已关闭自动压缩（手动 /compress 仍可压缩）",
      ],
      zero_label: "",
    },
    {
      key: "summary_mode",
      label: "摘要生成方式",
      desc: "本地 = 离线确定性抽取；模型 = 调用当前模型（多一次请求，失败自动回落本地）",
      kind: Choice(options=["local", "model"], labels=["本地", "模型"]),
      default: "local",
      notes: [
        "摘要使用本地确定性抽取（离线、零成本）",
        "摘要将由当前模型生成：压缩时多一次请求，失败自动回落本地摘要",
      ],
      zero_label: "",
    },
    {
      key: "threshold",
      label: "自动压缩阈值",
      desc: "会话总字符超过该值后折叠早期消息",
      kind: Steps(lo=4000, hi=64000, step=4000),
      default: "16000",
      notes: [],
      zero_label: "",
    },
    {
      key: "keep_recent",
      label: "保留最近条数",
      desc: "压缩时保留原文的最近消息条数（0 = 全部折叠）",
      kind: Steps(lo=0, hi=40, step=4),
      default: "8",
      notes: [],
      zero_label: "",
    },
    {
      key: "summary_cap",
      label: "摘要上限",
      desc: "早期摘要最多保留的字符数",
      kind: Steps(lo=1000, hi=16000, step=1000),
      default: "4000",
      notes: [],
      zero_label: "",
    },
    {
      key: "recent_msgs",
      label: "请求消息条数",
      desc: "每次请求携带的最近消息条数（0 = 不限）",
      kind: Steps(lo=0, hi=100, step=5),
      default: "20",
      notes: [],
      zero_label: "∞",
    },
    {
      key: "recent_chars",
      label: "请求字符上限",
      desc: "每次请求携带的最近消息字符数（0 = 不限）",
      kind: Steps(lo=0, hi=40000, step=2000),
      default: "10000",
      notes: [],
      zero_label: "∞",
    },
    {
      key: "context_window",
      label: "模型上下文窗口",
      desc: "单次请求的 token 预算（0 = 自动：按模型报错学习 + 保守默认；短上下文模型可手动调小）",
      kind: Steps(lo=0, hi=512000, step=8000),
      default: "0",
      notes: [],
      zero_label: "自动",
    },
  ]
}

///|
fn desktop_context_spec(key : String) -> SettingSpec? {
  for spec in desktop_context_specs() {
    if spec.key == key {
      return Some(spec)
    }
  }
  None
}

///|
fn desktop_context_default(key : String) -> String {
  match desktop_context_spec(key) {
    Some(spec) => spec.default
    None => ""
  }
}

///|
/// 全表默认值（新增设置自动带上，不需要再改 load_ui 的初始化）。
fn desktop_context_defaults() -> Map[String, String] {
  let m : Map[String, String] = Map([])
  for spec in desktop_context_specs() {
    m.set(spec.key, spec.default)
  }
  m
}

///|
/// 十进制解析（不引入 strconv 依赖）；非法输入返回 0，由 clamp 兜底。
fn desktop_context_parse_int(s : String) -> Int {
  let mut i = 0
  let mut neg = false
  let n = s.length()
  if n > 0 && s[0:1].to_owned() == "-" {
    neg = true
    i = 1
  }
  let mut v = 0
  while i < n {
    let c = s[i]
    if c < '0' || c > '9' {
      return 0
    }
    v = v * 10 + (c.to_int() - '0'.to_int())
    i = i + 1
  }
  if neg {
    -v
  } else {
    v
  }
}

///|
/// 原始字符串值（缺失时回落表里的 default）。
fn desktop_ctx_raw(m : Map[String, String], key : String) -> String {
  match m.get(key) {
    Some(v) => v
    None => desktop_context_default(key)
  }
}

///|
/// 布尔值（只有 "true" 为真，与旧版「缺失即默认」的行为一致）。
fn desktop_ctx_bool(m : Map[String, String], key : String) -> Bool {
  desktop_ctx_raw(m, key) == "true"
}

///|
/// 整数值：按表里的上下限 clamp（旧文件里的越界值在这里被收敛）。
fn desktop_ctx_int(m : Map[String, String], key : String) -> Int {
  let n = desktop_context_parse_int(desktop_ctx_raw(m, key))
  match desktop_context_spec(key) {
    Some(spec) =>
      match spec.kind {
        Steps(lo~, hi~, ..) => n.clamp(min=lo, max=hi)
        _ => n
      }
    None => n
  }
}

///|
/// 按步长调整（只对 Steps 项生效）；返回是否生效。
fn desktop_ctx_adjust(m : Map[String, String], key : String, delta : Int) -> Bool {
  match desktop_context_spec(key) {
    Some(spec) =>
      match spec.kind {
        Steps(lo~, hi~, step~) => {
          let next = (desktop_ctx_int(m, key) + delta * step).clamp(min=lo, max=hi)
          m.set(key, next.to_string())
          true
        }
        _ => false
      }
    None => false
  }
}

///|
/// JSON 标量 → 字符串（数字按整数处理；对象/数组/null 返回 None）。
fn desktop_json_scalar(j : @json.Json) -> String? {
  match j {
    @json.String(s) => Some(s)
    @json.Number(n, ..) => Some(n.to_int().to_string())
    @json.True => Some("true")
    @json.False => Some("false")
    _ => None
  }
}

///|
/// 从 ui.json 的 `context` 对象读出全部设置：未知值回落默认、数字收敛到区间。
fn desktop_context_from_json(obj : Map[String, @json.Json]) -> Map[String, String] {
  let out = desktop_context_defaults()
  for spec in desktop_context_specs() {
    match obj.get(spec.key) {
      Some(j) =>
        match desktop_json_scalar(j) {
          Some(raw) =>
            match spec.kind {
              Toggle => out.set(spec.key, if raw == "true" { "true" } else { "false" })
              Steps(lo~, hi~, ..) =>
                out.set(
                  spec.key,
                  desktop_context_parse_int(raw).clamp(min=lo, max=hi).to_string(),
                )
              Choice(options~, ..) => {
                let mut known = false
                for o in options {
                  if o == raw {
                    known = true
                  }
                }
                // 旧版只认 "model"、其余回落本地 —— 语义保持不变
                out.set(spec.key, if known { raw } else { spec.default })
              }
            }
          None => ()
        }
      None => ()
    }
  }
  out
}

///|
/// 序列化成 `context` 对象的内容（不含外层花括号）。
fn desktop_context_to_json(m : Map[String, String]) -> String {
  let sb = StringBuilder()
  for i, spec in desktop_context_specs() {
    if i > 0 {
      sb.write_string(",")
    }
    sb.write_string(@mooncoder.json_escape(spec.key))
    sb.write_string(":")
    match spec.kind {
      Toggle =>
        sb.write_string(if desktop_ctx_bool(m, spec.key) { "true" } else { "false" })
      Steps(lo~, hi~, ..) =>
        sb.write_string(
          desktop_ctx_int(m, spec.key).clamp(min=lo, max=hi).to_string(),
        )
      Choice(..) => sb.write_string(@mooncoder.json_escape(desktop_ctx_raw(m, spec.key)))
    }
  }
  sb.to_string()
}

///|
/// 会话分区的内容高度：由表推导，避免加了一行却忘改面板高度。
fn desktop_context_section_height() -> Double {
  let mut h = 30.0 // 分区标题 + 说明
  for spec in desktop_context_specs() {
    h += match spec.kind {
      Toggle => 52.0
      Steps(..) => 52.0
      Choice(..) => 48.0
    }
  }
  h + 4.0
}

// ---------------------------------------------------------------- ui.json 表
//
// 审计 P2：`desktop_save_ui` / `desktop_load_ui` 原来是 250 + 170 行手写
// 序列化，表驱动只覆盖了「会话」分区。这里把 ui.json 的**其余字段**也收进
// 表：新增一个设置在 `desktop_pref_specs()` 加一行即可，save / load 两个
// 函数不用再改（写与读共用同一张表，字段名不会漏写一侧）。
//
// 约定：
//   · `section` 是 ui.json 里的一级对象名（"" = 顶层）；
//   · `encode` 产出 JSON 标量文本（字符串要自己 json_escape）；
//   · `apply` 用 JSON 值更新 UiPrefs（脏值 / 缺值一律保持原值）。

///|
pub struct PrefSpec {
  section : String
  key : String
  encode : (UiPrefs) -> String
  apply : (UiPrefs, @json.Json) -> UiPrefs
}

///|
fn pref_json_str(s : String) -> String {
  @mooncoder.json_escape(s)
}

///|
fn pref_json_bool(b : Bool) -> String {
  if b {
    "true"
  } else {
    "false"
  }
}

///|
fn pref_json_str_array(a : Array[String]) -> String {
  let sb = StringBuilder()
  sb.write_string("[")
  for i, s in a {
    if i > 0 {
      sb.write_string(",")
    }
    sb.write_string(@mooncoder.json_escape(s))
  }
  sb.write_string("]")
  sb.to_string()
}

///|
fn pref_str(j : @json.Json) -> String? {
  match j {
    @json.String(s) => Some(s)
    _ => None
  }
}

///|
fn pref_bool(j : @json.Json) -> Bool? {
  match j {
    @json.True => Some(true)
    @json.False => Some(false)
    @json.Number(n, ..) => Some(n != 0.0)
    _ => None
  }
}

///|
fn pref_int(j : @json.Json, lo : Int, hi : Int) -> Int? {
  match j {
    @json.Number(n, ..) =>
      if n.is_nan() {
        None
      } else {
        Some(n.to_int().clamp(min=lo, max=hi))
      }
    @json.String(s) => {
      // 手改配置写成非数字时不覆盖默认值（而不是静默变成 0）
      let mut has_digit = false
      for ch in s {
        if ch >= '0' && ch <= '9' {
          has_digit = true
        }
      }
      if has_digit {
        Some(desktop_context_parse_int(s).clamp(min=lo, max=hi))
      } else {
        None
      }
    }
    _ => None
  }
}

///|
fn pref_str_array(j : @json.Json) -> Array[String]? {
  match j {
    @json.Array(items) => {
      let out : Array[String] = []
      for it in items {
        match it {
          @json.String(s) if s != "" => out.push(s)
          _ => ()
        }
      }
      Some(out)
    }
    _ => None
  }
}

///|
/// 凭据编码：写盘前统一用 DPAPI 加密（`dpapi1:<hex>`）。
/// 加密失败（极少见：策略禁用了 DPAPI）时回落明文，并把位置记在
/// `g_pref_secret_fallback`，由 save 侧额外写一个 `api_key_plain` 标记。
let g_pref_secret_fallback : Ref[Bool] = Ref(false)

///|
fn pref_secret_encode(plain : String) -> String {
  if plain == "" {
    return ""
  }
  if @mooncoder.secret_is_sealed(plain) {
    return plain
  }
  let enc = @mooncoder.secret_protect(plain)
  if enc == "" {
    g_pref_secret_fallback.val = true
    plain
  } else {
    enc
  }
}

///|
/// 权限模式归一：只有 "full" 是完全权限，其余一律收敛为工作区模式。
fn desktop_permission_mode_normalize(mode : String) -> String {
  if mode == "full" {
    "full"
  } else {
    "workspace"
  }
}

///|
/// 输入区权限胶囊的显示文案。
fn desktop_permission_mode_label(mode : String) -> String {
  if desktop_permission_mode_normalize(mode) == "full" {
    "完全权限"
  } else {
    "工作区内修改"
  }
}

///|
/// 输入区权限胶囊的说明（下拉里第二行小字）。
fn desktop_permission_mode_hint(mode : String) -> String {
  if desktop_permission_mode_normalize(mode) == "full" {
    "可读写任意路径、免确认执行命令"
  } else {
    "只能访问当前工作区，越界操作会被拒绝"
  }
}

///|
/// ui.json 的一级分区，按写盘顺序排列（顺序稳定，diff 好读）。
pub fn desktop_pref_sections() -> Array[String] {
  ["", "permissions", "collaboration", "plugins"]
}

///|
/// 全部字段声明。加字段 = 加一行。
pub fn desktop_pref_specs() -> Array[PrefSpec] {
  [
    {
      section: "",
      key: "theme",
      encode: fn(p) { pref_json_str(p.theme) },
      apply: fn(p, j) {
        match pref_str(j) {
          Some(s) if s != "" => { ..p, theme: s }
          _ => p
        }
      },
    },
    {
      section: "",
      key: "base_url",
      encode: fn(p) { pref_json_str(p.base_url) },
      apply: fn(p, j) {
        match pref_str(j) {
          Some(s) if s != "" => { ..p, base_url: s }
          _ => p
        }
      },
    },
    {
      section: "",
      key: "model",
      encode: fn(p) { pref_json_str(p.model) },
      apply: fn(p, j) {
        match pref_str(j) {
          Some(s) if s != "" => { ..p, model: s }
          _ => p
        }
      },
    },
    {
      section: "",
      key: "api_key_enc",
      encode: fn(p) { pref_json_str(pref_secret_encode(p.api_key)) },
      apply: fn(p, j) {
        match pref_str(j) {
          Some(s) if s != "" => { ..p, api_key: @mooncoder.secret_unprotect(s) }
          _ => p
        }
      },
    },
    {
      section: "",
      key: "models",
      // 条目里的 api_key 也在落盘前封起来（内存里保持明文，读侧统一解密）
      encode: fn(p) {
        let out : Array[String] = []
        for m in p.models {
          out.push(desktop_model_seal(m))
        }
        pref_json_str_array(out)
      },
      apply: fn(p, j) {
        match pref_str_array(j) {
          Some(a) =>
            if a.length() > 0 {
              { ..p, models: a }
            } else {
              p
            }
          None => p
        }
      },
    },
    {
      section: "",
      key: "workdir",
      encode: fn(p) { pref_json_str(p.workdir) },
      apply: fn(p, j) {
        match pref_str(j) {
          Some(s) => { ..p, workdir: s }
          _ => p
        }
      },
    },
    {
      section: "",
      key: "debug_log",
      encode: fn(p) { pref_json_bool(p.debug_log) },
      apply: fn(p, j) {
        match pref_bool(j) {
          Some(b) => { ..p, debug_log: b }
          None => p
        }
      },
    },
    {
      section: "permissions",
      key: "dangerous",
      encode: fn(p) { pref_json_str_array(p.dangerous) },
      apply: fn(p, j) {
        match pref_str_array(j) {
          // 允许清空（全部免确认），所以空数组也要接受
          Some(a) => { ..p, dangerous: a }
          None => p
        }
      },
    },
    {
      section: "permissions",
      key: "mode",
      encode: fn(p) { pref_json_str(desktop_permission_mode_normalize(p.permission_mode)) },
      apply: fn(p, j) {
        match pref_str(j) {
          Some(s) => { ..p, permission_mode: desktop_permission_mode_normalize(s) }
          None => p
        }
      },
    },
    {
      section: "permissions",
      key: "rules",
      encode: fn(p) { pref_json_str_array(p.permission_rules) },
      apply: fn(p, j) {
        match pref_str_array(j) {
          // 允许清空规则；空数组也要接受
          Some(a) => { ..p, permission_rules: a }
          None => p
        }
      },
    },
    {
      section: "collaboration",
      key: "multi_agent",
      encode: fn(p) { pref_json_bool(p.multi_agent) },
      apply: fn(p, j) {
        match pref_bool(j) {
          Some(b) => { ..p, multi_agent: b }
          None => p
        }
      },
    },
    {
      section: "collaboration",
      key: "auto_verify",
      encode: fn(p) { pref_json_bool(p.auto_verify) },
      apply: fn(p, j) {
        match pref_bool(j) {
          Some(b) => { ..p, auto_verify: b }
          None => p
        }
      },
    },
    {
      section: "collaboration",
      key: "executors",
      encode: fn(p) { p.executors.clamp(min=1, max=8).to_string() },
      apply: fn(p, j) {
        match pref_int(j, 1, 8) {
          Some(v) => { ..p, executors: v }
          None => p
        }
      },
    },
    {
      section: "collaboration",
      key: "max_fix_rounds",
      encode: fn(p) { p.max_fix_rounds.clamp(min=0, max=5).to_string() },
      apply: fn(p, j) {
        match pref_int(j, 0, 5) {
          Some(v) => { ..p, max_fix_rounds: v }
          None => p
        }
      },
    },
    {
      section: "collaboration",
      key: "planner_tool_rounds",
      encode: fn(p) { p.planner_tool_rounds.clamp(min=0, max=200).to_string() },
      apply: fn(p, j) {
        match pref_int(j, 0, 200) {
          Some(v) => { ..p, planner_tool_rounds: v }
          None => p
        }
      },
    },
    {
      section: "collaboration",
      key: "tool_rounds",
      encode: fn(p) { p.tool_rounds.clamp(min=0, max=200).to_string() },
      apply: fn(p, j) {
        match pref_int(j, 0, 200) {
          Some(v) => { ..p, tool_rounds: v }
          None => p
        }
      },
    },
    {
      section: "plugins",
      key: "disabled",
      encode: fn(p) { pref_json_str_array(p.plugin_disabled) },
      apply: fn(p, j) {
        match pref_str_array(j) {
          Some(a) => { ..p, plugin_disabled: a }
          None => p
        }
      },
    },
  ]
}

///|
/// 按表写一个分区（调用方负责包裹 `{}` 与逗号）。
fn desktop_pref_write_section(
  sb : StringBuilder,
  prefs : UiPrefs,
  section : String,
  leading_comma : Bool,
) -> Unit {
  // 顶层分区紧跟在 `{"schema_version":3` 之后，首字段也要带逗号；
  // 子分区则是 `,{...` 已经带过逗号，首字段不能再带。
  let mut first = !leading_comma
  for spec in desktop_pref_specs() {
    if spec.section != section {
      continue
    }
    if !first {
      sb.write_string(",")
    }
    first = false
    sb.write_string(@mooncoder.json_escape(spec.key))
    sb.write_string(":")
    sb.write_string((spec.encode)(prefs))
  }
}

///|
/// 按表读一个分区。表里没有的键自动忽略（旧版本残留字段不会混进来）。
fn desktop_pref_apply_section(
  prefs : UiPrefs,
  map : Map[String, @json.Json],
  section : String,
) -> UiPrefs {
  let mut p = prefs
  for spec in desktop_pref_specs() {
    if spec.section != section {
      continue
    }
    match map.get(spec.key) {
      Some(j) => p = (spec.apply)(p, j)
      None => ()
    }
  }
  p
}
