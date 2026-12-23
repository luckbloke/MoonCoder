// 模型配置：ui_config、密钥/模型字段解析、模型菜单与选择（从 main.mbt 拆出）。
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
