// 模型注册表解析 / 选择解析的离线用例。
// 这里固定住「切模型必须连端点一起切」的约定：JSON 条目自带 base_url，
// 纯 ID 条目继承全局 base_url —— CLI 与桌面端发送路径必须一致。

///|
fn test_ui_json() -> String {
  "{\"schema_version\":3,\"base_url\":\"https://api.z.ai/api/coding/paas/v4\"," +
  "\"model\":\"kilo-free\",\"models\":[\"glm-5.3-flash\"," +
  "\"{\\\"name\\\":\\\"kilo-free\\\",\\\"provider\\\":\\\"本地模型\\\"," +
  "\\\"model\\\":\\\"kilo-auto/free\\\",\\\"base_url\\\":\\\"https://api.kilo.ai/api/gateway\\\"," +
  "\\\"api_key\\\":\\\"\\\"}\"]}"
}

///|
test "model_entry: 纯 ID 条目继承全局端点" {
  let e = model_entry_parse("glm-5.3-flash")
  assert_eq(e.display, "glm-5.3-flash")
  assert_eq(e.id, "glm-5.3-flash")
  assert_eq(e.base_url, "")
  assert_false(e.self_contained)
}

///|
test "model_entry: JSON 条目自带端点与凭据语义" {
  let raw = "{\"name\":\"kilo-free\",\"provider\":\"本地模型\",\"model\":\"kilo-auto/free\",\"base_url\":\"https://api.kilo.ai/api/gateway\",\"api_key\":\"\"}"
  let e = model_entry_parse(raw)
  assert_eq(e.display, "kilo-free")
  assert_eq(e.id, "kilo-auto/free")
  assert_eq(e.provider, "本地模型")
  assert_eq(e.base_url, "https://api.kilo.ai/api/gateway")
  assert_eq(e.api_key, "")
  assert_true(e.self_contained)
}

///|
test "model_entry: 缺 name 时 display 回落 model" {
  let e = model_entry_parse("{\"model\":\"glm-4.7\"}")
  assert_eq(e.display, "glm-4.7")
  assert_eq(e.id, "glm-4.7")
  assert_true(e.self_contained)
}

///|
test "model_registry_parse: 顺序保留、混合形态都能读" {
  let rows = model_registry_parse(test_ui_json())
  assert_eq(rows.length(), 2)
  assert_eq(rows[0].id, "glm-5.3-flash")
  assert_false(rows[0].self_contained)
  assert_eq(rows[1].display, "kilo-free")
  assert_eq(rows[1].id, "kilo-auto/free")
  assert_eq(rows[1].base_url, "https://api.kilo.ai/api/gateway")
}

///|
test "model_registry_parse: 坏 JSON / 空文本不 panic" {
  assert_eq(model_registry_parse("").length(), 0)
  assert_eq(model_registry_parse("ERROR: 无法读取文件").length(), 0)
  assert_eq(model_registry_parse("{不是 json").length(), 0)
  assert_eq(model_registry_parse("{\"models\":[]}").length(), 0)
}

///|
test "ui.json: 读出选中的模型与全局端点" {
  let ui = test_ui_json()
  assert_eq(ui_prefs_model(ui), "kilo-free")
  assert_eq(ui_prefs_base_url(ui), "https://api.z.ai/api/coding/paas/v4")
  assert_eq(ui_prefs_model(""), "")
  assert_eq(ui_prefs_base_url("ERROR: x"), "")
}

///|
test "ui.json: 读出被禁用的插件名单" {
  let ui = "{\"plugins\":{\"disabled\":[\"hello\",\"other\",1,\"\"]}}"
  let names = ui_prefs_plugin_disabled(ui)
  assert_eq(names.length(), 2)
  assert_eq(names[0], "hello")
  assert_eq(names[1], "other")
  assert_eq(ui_prefs_plugin_disabled("{\"plugins\":{}}").length(), 0)
  assert_eq(ui_prefs_plugin_disabled("").length(), 0)
  assert_eq(ui_prefs_plugin_disabled("ERROR: x").length(), 0)
  assert_eq(ui_prefs_plugin_disabled("{bad").length(), 0)
}

///|
test "model_registry_find_index: 编号 / 名字 / 模型 ID" {
  let rows = model_registry_parse(test_ui_json())
  assert_eq(model_registry_find_index(rows, "1"), Some(0))
  assert_eq(model_registry_find_index(rows, "2"), Some(1))
  assert_eq(model_registry_find_index(rows, "kilo-free"), Some(1))
  assert_eq(model_registry_find_index(rows, "KILO-AUTO/FREE"), Some(1))
  assert_eq(model_registry_find_index(rows, "glm-5.3-flash"), Some(0))
}

///|
test "model_registry_find_index: 越界编号与未知名字返回 None" {
  let rows = model_registry_parse(test_ui_json())
  assert_eq(model_registry_find_index(rows, "9"), None)
  assert_eq(model_registry_find_index(rows, "0"), None)
  assert_eq(model_registry_find_index(rows, ""), None)
  assert_eq(model_registry_find_index(rows, "glm-9"), None)
}

///|
test "model_registry_find_index: 前缀匹配只在前缀唯一时生效" {
  let entries : Array[ModelEntry] = [
    model_entry_parse("glm-5.3-flash"),
    model_entry_parse("glm-5.3-pro"),
    model_entry_parse("deepseek-chat"),
  ]
  // glm-5 命中两条 → 交给用户改用编号
  assert_eq(model_registry_find_index(entries, "glm-5"), None)
  // deep 只命中一条 → 可以直接用
  assert_eq(model_registry_find_index(entries, "deep"), Some(2))
}

///|
test "cli prefs: 写读往返" {
  let text = cli_prefs_encode("kilo-auto/free", "https://api.kilo.ai/api/gateway")
  let (m, b) = cli_prefs_decode(text)
  assert_eq(m, "kilo-auto/free")
  assert_eq(b, "https://api.kilo.ai/api/gateway")
  assert_true(text.contains("\"updated\""))
}

///|
test "cli prefs: 缺失 / 损坏视为没记住" {
  let (m, b) = cli_prefs_decode("")
  assert_eq(m, "")
  assert_eq(b, "")
  let (m2, b2) = cli_prefs_decode("ERROR: 无法读取文件")
  assert_eq(m2, "")
  assert_eq(b2, "")
}

///|
test "url_host: 去掉协议与路径" {
  assert_eq(url_host("https://api.z.ai/api/coding/paas/v4"), "api.z.ai")
  assert_eq(url_host("http://127.0.0.1:8800"), "127.0.0.1:8800")
  assert_eq(url_host(""), "")
}

///|
test "model_error_hint: Unknown Model 指向 /model" {
  let err = "HTTP 400: {\"error\":{\"code\":\"1211\",\"message\":\"Unknown Model, please check the model code.\"}}"
  let hint = model_error_hint(err, "kilo-auto/free", "https://api.z.ai/api/coding/paas/v4")
  assert_true(hint.contains("/model"))
  assert_true(hint.contains("kilo-auto/free"))
  assert_true(hint.contains("api.z.ai"))
}

///|
test "model_error_hint: 401 指向 /key，其他错误不插话" {
  let auth = model_error_hint("HTTP 401: invalid api key", "glm-4.7", "https://api.z.ai")
  assert_true(auth.contains("/key"))
  assert_eq(model_error_hint("HTTP 500: internal error", "glm-4.7", "https://x"), "")
  assert_eq(model_error_hint("SSE timeout: 60 秒无数据", "glm-4.7", "https://x"), "")
}

///|
test "model_error_hint: 429/额度限制指向换模型条目" {
  let err = "HTTP 429: {\"error\":{\"code\":\"1310\",\"message\":\"You have reached the 7-day usage limit.\"}}"
  let hint = model_error_hint(err, "glm-5.3-flash", "https://api.z.ai/api/coding/paas/v4")
  assert_true(hint.contains("额度"))
  assert_true(hint.contains("/model"))
}
