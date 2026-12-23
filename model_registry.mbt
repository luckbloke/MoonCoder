// 模型注册表：解析 `mooncoder-ui.json` 的 `models` 段，并把「用户选了哪个模型」
// 解析成「模型 ID + 端点 + 凭据」三元组。
//
// 一个条目在桌面端有两种形态（一直是这个约定）：
//   1. 纯 ID：  "glm-5.3-flash"
//      → 端点/凭据继承全局 `base_url` + 有效 key
//   2. JSON：   "{\"name\":\"kilo-free\",\"provider\":\"本地模型\",
//                \"model\":\"kilo-auto/free\",\"base_url\":\"https://api.kilo.ai/api/gateway\",
//                \"api_key\":\"\"}"
//      → 自带端点/凭据；`api_key` 为空 = 免 token 端点（不发送 Authorization）
//
// 为什么需要这一层：CLI 之前只有「一个模型字符串 + 一个端点」，于是很容易拼出
// 这种组合 —— 模型 `kilo-auto/free` 配端点 `api.z.ai`，服务端直接
// `HTTP 400 code 1211 Unknown Model`。切模型必须把端点（和凭据）一起切，
// 否则用户看到的只是「模型名换了，请求还是打到老端点」。
//
// 这里只做**纯解析**（可离线测试），不碰 UI、不碰网络；CLI 负责打印与落盘。

///|
/// 一个模型条目解析后的形状。
pub struct ModelEntry {
  /// 用户看到的名字（`name`，缺失时回落 `model` / `id`）
  display : String
  /// 真正发给 API 的 `model` 字段
  id : String
  /// 提供方展示名（可为空）
  provider : String
  /// 条目自带端点；空 = 继承全局
  base_url : String
  /// 条目自带凭据**原文**（可能仍是 `dpapi1:` 密文；空 = 免 token 或继承全局）
  api_key : String
  /// 原始条目文本（纯 ID 条目就是 ID 本身）
  entry : String
  /// true = JSON 条目（自带端点/凭据语义），false = 纯 ID 条目（继承全局）
  self_contained : Bool
}

///|
fn model_json_str(map : Map[String, @json.Json], key : String) -> String {
  match map.get(key) {
    Some(@json.String(s)) => s.trim().to_owned()
    _ => ""
  }
}

///|
fn model_entry_of_map(map : Map[String, @json.Json], raw : String) -> ModelEntry {
  let mut display = model_json_str(map, "name")
  if display == "" {
    display = model_json_str(map, "model")
  }
  if display == "" {
    display = model_json_str(map, "id")
  }
  let mut id = model_json_str(map, "model")
  if id == "" {
    id = model_json_str(map, "id")
  }
  if id == "" {
    id = display
  }
  let raw_trim = raw.trim().to_owned()
  if display == "" {
    display = raw_trim
  }
  if id == "" {
    id = raw_trim
  }
  {
    display,
    id,
    provider: model_json_str(map, "provider"),
    base_url: model_json_str(map, "base_url"),
    api_key: model_json_str(map, "api_key"),
    entry: raw_trim,
    self_contained: true,
  }
}

///|
/// 解析单个条目：JSON 对象 → 自带端点/凭据；其他 → 纯 ID。
pub fn model_entry_parse(entry : String) -> ModelEntry {
  let t = entry.trim().to_owned()
  if !t.has_prefix("{") {
    return {
      display: t,
      id: t,
      provider: "",
      base_url: "",
      api_key: "",
      entry: t,
      self_contained: false,
    }
  }
  let parsed : @json.Json = try @json.parse(t) catch {
    _ => @json.null
  }
  match parsed {
    @json.Object(map) => model_entry_of_map(map, t)
    _ =>
      {
        display: t,
        id: t,
        provider: "",
        base_url: "",
        api_key: "",
        entry: t,
        self_contained: false,
      }
  }
}

///|
/// 条目自带凭据的明文：`dpapi1:` 密文解密，明文原样返回，空仍是空。
pub fn model_entry_secret(e : ModelEntry) -> String {
  if e.api_key == "" {
    ""
  } else {
    secret_unprotect(e.api_key)
  }
}

///|
/// 从 `mooncoder-ui.json` 文本读出全部模型条目（顺序 = 设置面板里的顺序）。
pub fn model_registry_parse(ui_json : String) -> Array[ModelEntry] {
  let rows : Array[ModelEntry] = []
  if ui_json == "" || ui_json.has_prefix("ERROR:") {
    return rows
  }
  let parsed : @json.Json = try @json.parse(ui_json) catch {
    _ => @json.null
  }
  match parsed {
    @json.Object(map) =>
      match map.get("models") {
        Some(@json.Array(items)) =>
          for it in items {
            match it {
              @json.String(s) =>
                if s.trim() != "" {
                  rows.push(model_entry_parse(s))
                }
              @json.Object(o) => rows.push(model_entry_of_map(o, ""))
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  rows
}

///|
/// `mooncoder-ui.json` 里选中的模型（可能是显示名，如 `kilo-free`）。
pub fn ui_prefs_model(ui_json : String) -> String {
  if ui_json == "" || ui_json.has_prefix("ERROR:") {
    return ""
  }
  let parsed : @json.Json = try @json.parse(ui_json) catch {
    _ => @json.null
  }
  match parsed {
    @json.Object(map) => model_json_str(map, "model")
    _ => ""
  }
}

///|
/// `mooncoder-ui.json` 里的全局端点（纯 ID 条目的端点来源）。
pub fn ui_prefs_base_url(ui_json : String) -> String {
  if ui_json == "" || ui_json.has_prefix("ERROR:") {
    return ""
  }
  let parsed : @json.Json = try @json.parse(ui_json) catch {
    _ => @json.null
  }
  match parsed {
    @json.Object(map) => model_json_str(map, "base_url")
    _ => ""
  }
}

///|
/// `mooncoder-ui.json` 里被禁用的插件名（`plugins.disabled`）。
pub fn ui_prefs_plugin_disabled(ui_json : String) -> Array[String] {
  let out : Array[String] = []
  if ui_json == "" || ui_json.has_prefix("ERROR:") {
    return out
  }
  let parsed : @json.Json = try @json.parse(ui_json) catch {
    _ => return out
  }
  match parsed {
    @json.Object(map) =>
      match map.get("plugins") {
        Some(@json.Object(pm)) =>
          match pm.get("disabled") {
            Some(@json.Array(items)) =>
              for item in items {
                match item {
                  @json.String(s) =>
                    if s.trim() != "" {
                      out.push(s.trim().to_owned())
                    }
                  _ => ()
                }
              }
            _ => ()
          }
        _ => ()
      }
    _ => ()
  }
  out
}

///|
/// 找 `mooncoder-ui.json`：当前目录 → exe 目录 → exe 上级（`dist/` 与源码根同级）。
pub fn ui_json_path() -> String {
  let exe = exe_dir()
  let cwd = js_get_cwd()
  let cands : Array[String] = []
  if cwd != "" {
    cands.push(join_path(cwd, "mooncoder-ui.json"))
  }
  if exe != "" && exe != "." {
    cands.push(join_path(exe, "mooncoder-ui.json"))
  }
  let up = parent_dir(exe)
  if up != "" {
    cands.push(join_path(up, "mooncoder-ui.json"))
  }
  for p in cands {
    if js_path_exists(p) {
      return p
    }
  }
  ""
}

///|
/// 纯数字 → 1 基编号（`/model 2`）。
fn model_arg_number(sel : String) -> Int? {
  if sel == "" {
    None
  } else {
    let mut value = 0
    let mut digits = 0
    for ch in sel {
      if ch >= '0' && ch <= '9' {
        value = value * 10 + (ch.to_int() - 48)
        digits += 1
      } else {
        return None
      }
    }
    if digits == 0 || value <= 0 {
      None
    } else {
      Some(value)
    }
  }
}

///|
/// 把用户输入解析成条目下标：
///   1. `2`            → 第 2 条（1 基）
///   2. 显示名 / ID 精确匹配（大小写不敏感）
///   3. 唯一前缀匹配（`/model glm-4`）
/// 多条命中且无法唯一定位时返回 None（CLI 提示用户改用编号）。
pub fn model_registry_find_index(entries : Array[ModelEntry], sel : String) -> Int? {
  let s = sel.trim().to_owned()
  if s == "" {
    return None
  }
  match model_arg_number(s) {
    Some(n) =>
      if n <= entries.length() {
        return Some(n - 1)
      } else {
        return None
      }
    None => ()
  }
  let low = ascii_lower(s)
  for i, e in entries {
    if ascii_lower(e.display) == low || ascii_lower(e.id) == low {
      return Some(i)
    }
  }
  let mut hit = -1
  let mut count = 0
  for i, e in entries {
    if ascii_lower(e.display).has_prefix(low) || ascii_lower(e.id).has_prefix(low) {
      hit = i
      count += 1
    }
  }
  if count == 1 {
    Some(hit)
  } else {
    None
  }
}

///|
/// 端点里的主机名，用于一行式展示（`https://api.z.ai/api/...` → `api.z.ai`）。
pub fn url_host(url : String) -> String {
  let mut rest = url.trim().to_owned()
  for scheme in ["https://", "http://", "wss://", "ws://"] {
    if rest.has_prefix(scheme) {
      rest = rest[scheme.length():].to_owned()
    }
  }
  let sb = StringBuilder()
  for ch in rest {
    if ch == '/' || ch == '?' {
      break
    }
    sb.write_char(ch)
  }
  let host = sb.to_string()
  if host == "" {
    url.trim().to_owned()
  } else {
    host
  }
}

///|
/// CLI 本地记忆文件（放在 exe 旁：换目录启动也认得上次的选择）。
pub fn cli_prefs_path() -> String {
  let exe = exe_dir()
  if exe == "" || exe == "." {
    join_path(js_get_cwd(), "mooncoder-cli.json")
  } else {
    join_path(exe, "mooncoder-cli.json")
  }
}

///|
/// 记忆内容只存「模型 + 端点」，**不存凭据**（凭据仍由环境变量 / secrets / ui.json 管）。
pub fn cli_prefs_encode(model : String, base_url : String) -> String {
  "{\"model\":" +
  json_escape(model) +
  ",\"base_url\":" +
  json_escape(base_url) +
  ",\"updated\":" +
  json_escape(log_time_stamp()) +
  "}"
}

///|
fn cli_prefs_field(text : String, key : String) -> String {
  if text == "" || text.has_prefix("ERROR:") {
    return ""
  }
  let parsed : @json.Json = try @json.parse(text) catch {
    _ => @json.null
  }
  match parsed {
    @json.Object(map) => model_json_str(map, key)
    _ => ""
  }
}

///|
/// 读回上次的选择：(model, base_url)。文件缺失/损坏都返回空串，调用方走默认值。
pub fn cli_prefs_decode(text : String) -> (String, String) {
  (cli_prefs_field(text, "model"), cli_prefs_field(text, "base_url"))
}

///|
/// 把 API 错误翻译成一句可执行的下一步；不认识的错误返回空串（保持原样输出）。
/// 典型场景：模型不属于当前端点（z.ai 的 1211 Unknown Model）、凭据不足。
pub fn model_error_hint(err : String, model : String, base_url : String) -> String {
  let e = ascii_lower(err)
  let host = url_host(base_url)
  let unknown = e.contains("unknown model") ||
    e.contains("\"code\":\"1211\"") ||
    e.contains("model_not_found") ||
    e.contains("invalid model") ||
    e.contains("no such model") ||
    e.contains("model not exist") ||
    e.contains("unsupported model")
  if unknown {
    return "  · 端点 " +
      host +
      " 不认识模型 " +
      model +
      "：换模型请用 /model（端点/凭据会跟着一起切），或 /url 换端点。"
  }
  let auth = e.contains("http 401") ||
    e.contains("http 403") ||
    e.contains("invalid api key") ||
    e.contains("unauthorized") ||
    e.contains("authentication")
  if auth {
    return "  · 端点 " +
      host +
      " 拒绝了当前凭据：/key <key> 重新设置，或 /model 选一个自带凭据的模型条目。"
  }
  let quota = e.contains("http 429") ||
    e.contains("usage limit") ||
    e.contains("rate limit") ||
    e.contains("\"code\":\"1310\"") ||
    e.contains("quota")
  if quota {
    return "  · 端点 " +
      host +
      " 返回额度/频率限制（不是模型名的问题）：稍后再试，或 /model 换一个模型条目（例如免 token 的免费端点）。"
  }
  ""
}
