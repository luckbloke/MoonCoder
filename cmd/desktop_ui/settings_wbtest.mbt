// 设置表驱动的护栏（settings_spec.mbt）。
//
// 目标：新增一个会话设置只改表里一行，读写 / 默认 / 收敛全部自动生效。
// 这组测试等价于「表完整性检查」——如果哪天有人只加了结构字段、漏了表，
// 或者表里的键在 JSON 往返中丢失，这里会立刻失败。

///|
/// 走一遍 存 -> 读 的 JSON 往返（与 ui.json 里 context 段的行为一致）。
fn settings_round_trip(m : Map[String, String]) -> Map[String, String] {
  let parsed : @json.Json = try {
    @json.parse("{" + desktop_context_to_json(m) + "}")
  } catch {
    _ => abort("context 序列化结果不是合法 JSON")
  }
  match parsed {
    @json.Object(obj) => desktop_context_from_json(obj)
    _ => abort("context 不是 JSON 对象")
  }
}

///|
test "表完整性：每个设置项都有默认值且都能 JSON 往返" {
  let specs = desktop_context_specs()
  assert_true(specs.length() > 0)
  let m = desktop_context_defaults()
  let back = settings_round_trip(m)
  for spec in specs {
    // 默认值必须写进了 map（漏掉就是 desktop_context_defaults 没走表）
    match m.get(spec.key) {
      Some(v) => assert_eq(v, spec.default)
      None => abort("设置项没有默认值: " + spec.key)
    }
    // 往返后取值不变（漏改 load/save 会在这里暴露）
    assert_eq(desktop_ctx_raw(back, spec.key), desktop_ctx_raw(m, spec.key))
  }
  // 多余键不应出现：表外的键在往返后被丢弃
  m.set("不存在的键", "1")
  match settings_round_trip(m).get("不存在的键") {
    Some(_) => abort("表外键不应被持久化")
    None => ()
  }
}

///|
test "数值项：越界值在写入与读入两侧都被收敛" {
  let m = desktop_context_defaults()
  m.set("threshold", "999999")
  // 写盘按表里的上限收敛
  assert_eq(desktop_ctx_int(settings_round_trip(m), "threshold"), 64000)
  m.set("threshold", "-5")
  assert_eq(desktop_ctx_int(settings_round_trip(m), "threshold"), 4000)
  // 非数字回落 0 再由下限收敛
  m.set("recent_msgs", "很多")
  assert_eq(desktop_ctx_int(settings_round_trip(m), "recent_msgs"), 0)
}

///|
test "开关项：只有 true 为真，脏值归一化为 false" {
  let m = desktop_context_defaults()
  assert_true(desktop_ctx_bool(m, "auto_compress"))
  m.set("auto_compress", "false")
  assert_true(!desktop_ctx_bool(settings_round_trip(m), "auto_compress"))
  m.set("auto_compress", "yes")
  // 旧版语义：只要不是显式 true 就是关
  assert_true(!desktop_ctx_bool(settings_round_trip(m), "auto_compress"))
}

///|
test "选项项：未知取值回落默认（与旧版只认 model 一致）" {
  let m = desktop_context_defaults()
  assert_eq(desktop_ctx_raw(m, "summary_mode"), "local")
  m.set("summary_mode", "model")
  assert_eq(desktop_ctx_raw(settings_round_trip(m), "summary_mode"), "model")
  m.set("summary_mode", "随便填")
  assert_eq(desktop_ctx_raw(settings_round_trip(m), "summary_mode"), "local")
  m.set("summary_mode", "MODEL")
  assert_eq(desktop_ctx_raw(settings_round_trip(m), "summary_mode"), "local")
}

///|
test "步进器：按表里的步长调整并在上下限停住" {
  let m = desktop_context_defaults()
  assert_true(desktop_ctx_adjust(m, "threshold", 1))
  assert_eq(desktop_ctx_int(m, "threshold"), 20000)
  let mut i = 0
  while i < 20 {
    ignore(desktop_ctx_adjust(m, "threshold", 1))
    i = i + 1
  }
  assert_eq(desktop_ctx_int(m, "threshold"), 64000)
  // 0 = 不限的两项：减到 0 后显示 ∞，底层值就是 0
  ignore(desktop_ctx_adjust(m, "recent_msgs", -4))
  assert_eq(desktop_ctx_int(m, "recent_msgs"), 0)
  ignore(desktop_ctx_adjust(m, "recent_msgs", -1))
  assert_eq(desktop_ctx_int(m, "recent_msgs"), 0)
  // 非数值项 / 未知键：不生效
  assert_true(!desktop_ctx_adjust(m, "summary_mode", 1))
  assert_true(!desktop_ctx_adjust(m, "auto_compress", 1))
  assert_true(!desktop_ctx_adjust(m, "不存在的键", 1))
}

///|
test "十进制解析器" {
  assert_eq(desktop_context_parse_int("16000"), 16000)
  assert_eq(desktop_context_parse_int("0"), 0)
  assert_eq(desktop_context_parse_int("-40"), -40)
  assert_eq(desktop_context_parse_int(""), 0)
  assert_eq(desktop_context_parse_int("12a"), 0)
  assert_eq(desktop_context_parse_int(" "), 0)
}

// ---------------------------------------------------------------- ui.json 表

///|
/// 测试用的基准 UiPrefs（与 desktop_load_ui 的默认值保持一致）。
fn settings_test_prefs() -> UiPrefs {
  UiPrefs::{
    theme: "default",
    base_url: "https://example.invalid/v1",
    model: "m1",
    api_key: "sk-secret",
    models: ["m1", "{\"name\":\"m2\",\"api_key\":\"sk-2\"}", "m3"],
    workdir: "D://work",
    dangerous: ["run_command"],
    permission_rules: ["deny run_command rd /s"],
    multi_agent: true,
    auto_verify: false,
    executors: 3,
    max_fix_rounds: 1,
    planner_tool_rounds: 7,
    tool_rounds: 9,
    plugin_disabled: ["p1"],
    integration_enabled: Map([]),
    integration_mirror: Map([]),
    integration_values: Map([]),
    permission_mode: "workspace",
    context: desktop_context_defaults(),
    debug_log: false,
  }
}

///|
/// 真实的序列化器（`desktop_ui_document`）——测试不再自己拼串。
/// 自己拼的版本曾经和 save 的 bug 一模一样（非法 JSON），结果照样通过。
fn settings_test_json(p : UiPrefs) -> String {
  desktop_ui_document(p)
}

///|
fn settings_test_apply(p : UiPrefs, json : String) -> UiPrefs {
  let parsed : @json.Json = try @json.parse(json) catch {
    _ => @json.null
  }
  match parsed {
    @json.Object(m) => {
      let mut out = desktop_pref_apply_section(p, m, "")
      match m.get("permissions") {
        Some(@json.Object(pm)) =>
          out = desktop_pref_apply_section(out, pm, "permissions")
        _ => ()
      }
      match m.get("collaboration") {
        Some(@json.Object(cm)) =>
          out = desktop_pref_apply_section(out, cm, "collaboration")
        _ => ()
      }
      match m.get("plugins") {
        Some(@json.Object(pm)) =>
          out = desktop_pref_apply_section(out, pm, "plugins")
        _ => ()
      }
      out
    }
    _ => p
  }
}

///|
test "ui.json 表：四个分区写读往返后字段全部一致" {
  let p = settings_test_prefs()
  let back = settings_test_apply(settings_test_prefs(), settings_test_json(p))
  assert_eq(back.theme, p.theme)
  assert_eq(back.base_url, p.base_url)
  assert_eq(back.model, p.model)
  assert_eq(back.workdir, p.workdir)
  assert_eq(back.executors, p.executors)
  assert_eq(back.max_fix_rounds, p.max_fix_rounds)
  assert_eq(back.planner_tool_rounds, p.planner_tool_rounds)
  assert_eq(back.tool_rounds, p.tool_rounds)
  assert_eq(back.multi_agent, p.multi_agent)
  assert_eq(back.auto_verify, p.auto_verify)
  assert_eq(back.dangerous.length(), 1)
  assert_eq(back.permission_rules.length(), 1)
  assert_eq(back.plugin_disabled.length(), 1)
  assert_eq(back.models.length(), 3)
  assert_eq(back.debug_log, p.debug_log)
}

///|
test "ui.json 表：调试日志开关写读往返（默认关闭，可开启）" {
  let on = { ..settings_test_prefs(), debug_log: true }
  let json_on = settings_test_json(on)
  assert_true(json_on.contains("\"debug_log\":true"))
  assert_true(settings_test_apply(settings_test_prefs(), json_on).debug_log)
  let off = { ..settings_test_prefs(), debug_log: false }
  let json_off = settings_test_json(off)
  assert_true(json_off.contains("\"debug_log\":false"))
  assert_true(!settings_test_apply(on, json_off).debug_log)
  // 缺字段 / 脏值保持原值（与其它表项一致）
  assert_true(settings_test_apply(on, "{}").debug_log)
  assert_true(settings_test_apply(off, "{\"debug_log\":\"yes\"}").debug_log == false)
}

///|
test "ui.json 表：凭据不以明文落盘（DPAPI 可用时）" {
  let p = settings_test_prefs()
  let json = settings_test_json(p)
  // 顶层 key 与模型条目里的 key 都不应出现明文
  assert_true(!json.contains("sk-secret"))
  assert_true(!json.contains("sk-2"))
  let back = settings_test_apply(settings_test_prefs(), json)
  if @mooncoder.secret_protect("x") == "" {
    // 组策略禁用 DPAPI 的环境：回落明文（有 api_key_plain 标记），这里跳过断言
    return
  }
  assert_eq(back.api_key, "sk-secret")
  assert_eq(desktop_model_field(back.models[1], "api_key"), "sk-2")
}

///|
test "ui.json 表：脏值与越界在读入侧收敛，未知键被忽略" {
  let p = settings_test_prefs()
  let json = "{\"theme\":\"\",\"collaboration\":{\"executors\":999," +
    "\"tool_rounds\":\"abc\",\"multi_agent\":\"yes\"},\"unknown\":1," +
    "\"permissions\":{\"dangerous\":[],\"rules\":[]}}"
  let back = settings_test_apply(p, json)
  // theme 空串不覆盖（避免一次异常写入把主题清空）
  assert_eq(back.theme, p.theme)
  // executors 收敛到上限；字符串数字按十进制解析；非数字保持原值
  assert_eq(back.executors, 8)
  assert_eq(back.tool_rounds, p.tool_rounds)
  // 非布尔脏值不覆盖
  assert_eq(back.multi_agent, p.multi_agent)
  // 危险工具允许清空（全部免确认）
  assert_eq(back.dangerous.length(), 0)
  // 权限规则数组允许清空
  assert_eq(back.permission_rules.length(), 0)
}

///|
test "集成字段 user_id / account_id 写读往返（真实文件）" {
  // 泛微 OA 的两个可选参数曾经完全缺失：既没有输入框，也没有落盘键。
  // 走真实的 save / load（表驱动 → providers 驱动），避免只测手拼的串。
  let dir = "."
  let path = desktop_ui_config_write_path(dir)
  let p = desktop_load_ui(dir)
  p.integration_enabled.set("weaveroa", true)
  p.integration_values.set("weaveroa/user_id", "1898")
  p.integration_values.set("weaveroa/account_id", "2048")
  desktop_save_ui(dir, p)
  let back = desktop_load_ui(dir)
  assert_true(desktop_ui_integration_enabled(back, "weaveroa"))
  assert_eq(desktop_ui_integration_value(back, "weaveroa", "user_id"), "1898")
  assert_eq(
    desktop_ui_integration_value(back, "weaveroa", "account_id"),
    "2048",
  )
  ignore(@mooncoder.js_delete_file(path))
}

///|
test "旧版 integrations 平铺字段迁移到 user_id / account_id" {
  let legacy = "{\"weaver_user_id\":\"1898\",\"weaver_corp_id\":\"2048\"," +
    "\"weaver_account_id\":\"4096\"}"
  let im : Map[String, @json.Json] = match @json.parse(legacy) {
    @json.Object(m) => m
    _ => Map([])
  }
  let p = settings_test_prefs()
  desktop_load_legacy_integrations(p, im)
  assert_eq(desktop_ui_integration_value(p, "weaveroa", "user_id"), "1898")
  // 新键 weaver_account_id 覆盖旧键 weaver_corp_id
  assert_eq(
    desktop_ui_integration_value(p, "weaveroa", "account_id"),
    "4096",
  )
}

///|
test "集成分区高度在默认窗口内不溢出（字段变多时要走两列）" {
  // 设置面板没有内部滚动，panel_h 上限 = 窗口高 - 40（默认 1180x780）。
  // 泛微补上 user_id / account_id 后共 6 个字段，单列会把镜像开关顶出面板，
  // 因此 emit 侧改成两列；这里用同一份高度函数兜住回归。
  let panel_w = 760.0
  let content_w = panel_w - 170.0 - 48.0
  let content_h = 78.0 + desktop_integration_section_height(content_w) + 66.0
  assert_true(content_h <= 780.0 - 40.0)
}

///|
test "设置正文滚动量：默认窗口不需要滚，窗口变矮才出现滚动" {
  // 集成分区（6 字段两列）在 1180x780 下刚好放得下
  let section_h = desktop_integration_section_height(542.0)
  let panel_h = desktop_settings_panel_height(780.0, section_h)
  assert_eq(panel_h, 78.0 + section_h + 66.0)
  assert_eq(desktop_settings_scroll_max(section_h, panel_h), 0.0)
  // 窗口矮到 520：面板被压到 480，正文溢出必须被算出来（否则滚不动 / 盖底栏）
  let small = desktop_settings_panel_height(520.0, section_h)
  assert_eq(small, 480.0)
  let overflow = desktop_settings_scroll_max(section_h, small)
  assert_eq(overflow, 78.0 + section_h - (small - 66.0))
  assert_true(overflow > 0.0)
  // 更低的最小高度（420）也要给出正确的滚动量
  let tiny = desktop_settings_panel_height(400.0, section_h)
  assert_eq(tiny, 420.0)
  assert_true(desktop_settings_scroll_max(section_h, tiny) > overflow)
}

///|
test "集成分区高度：飞书 3 字段 + 泛微 6 字段按两列算 = 498" {
  // feishu 3 字段(2 行) + weaveroa 6 字段(3 行) + 底部说明/镜像行
  assert_eq(desktop_integration_section_height(542.0), 498.0)
  // 窄面板退化成单列，高度变大（这就是需要内部滚动的原因）
  assert_true(desktop_integration_section_height(400.0) > 498.0)
}

///|
test "搜索分区高度：空列表与插件后端行数一致" {
  assert_eq(desktop_search_section_height([]), 304.0)
  let def = @mooncoder.SearchProviderDef::make(
    "demo",
    "p",
    "https://example.com/?q={query}",
  )
  let p = @plugin.Plugin::make(
    "p",
    "",
    "1.0.0",
    true,
    "",
    "",
    [],
    search_providers=[def],
  )
  let plugins = [p]
  assert_eq(desktop_search_provider_rows(plugins).length(), 1)
  assert_eq(desktop_search_section_height(plugins), 294.0)
  let panel_h = desktop_settings_panel_height(780.0, 294.0)
  assert_eq(desktop_settings_scroll_max(294.0, panel_h), 0.0)
}

///|
test "ui.json：真实序列化器产出的是合法 JSON（回归：曾拼出非法文档）" {
  // 审计 P2-5 引入表驱动后，save 曾把分区名拼成 `,""permissions":{`
  // （json_escape 自带引号）且顶层首字段漏逗号——写出去的配置下次启动解析失败，
  // 全部设置静默回落默认值，而当时自己拼串的往返测试照样通过。
  let json = settings_test_json(settings_test_prefs())
  let parsed : @json.Json = try @json.parse(json) catch {
    _ => abort("ui.json 不是合法 JSON：\{json}")
  }
  match parsed {
    @json.Object(m) => {
      assert_true(m.get("schema_version") is Some(_))
      assert_true(m.get("theme") is Some(_))
      assert_true(m.get("permissions") is Some(_))
      assert_true(m.get("collaboration") is Some(_))
      assert_true(m.get("plugins") is Some(_))
      assert_true(m.get("integrations") is Some(_))
      assert_true(m.get("context") is Some(_))
    }
    _ => abort("ui.json 顶层不是对象")
  }
}

///|
test "工作区继承判定：空 / 旧运行时默认 / 旧持久化默认都算继承（P1-4）" {
  // 显式绑定过别的目录的会话不能被设置里的改动作覆盖。
  assert_false(desktop_wd_inherits_default("C://other", "D://old", "D://old"))
  // 从未绑定（空）= 继承。
  assert_true(desktop_wd_inherits_default("", "D://old", "D://old"))
  // 等于运行时全局值 = 继承。
  assert_true(desktop_wd_inherits_default("D://old", "D://old", "D://old"))
  // 重启后运行时全局被某个会话的 workdir 覆盖，ui.json 的旧默认仍要算继承，
  // 否则这批会话在「保存设置」后仍指向旧目录。
  assert_true(
    desktop_wd_inherits_default("D://persisted", "D://session-bound", "D://persisted"),
  )
  // 旧默认值为空时不参与匹配（避免空串误判成继承）。
  assert_false(desktop_wd_inherits_default("D://x", "D://y", ""))
}

///|
test "解不开的凭据：读入保留原文、保存不覆盖、红字标记不丢" {
  // 回归：以前读盘时把解不开的密文替换成空串存进 UiPrefs，保存时又原样写回，
  // 于是「点一次保存」就把原始密文清掉，设置面板的“无法解密，请重新输入”
  // 也一起消失 —— 用户看到的是“配置莫名丢了”。
  let dir = "."
  let path = desktop_ui_config_write_path(dir)
  ignore(@mooncoder.js_delete_file(path))
  // 格式合法但解不开（模拟换机器 / 换 Windows 账户后的 DPAPI 密文）
  let fake = "dpapi1:00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
  let p = desktop_load_ui(dir)
  p.integration_values.set("weaveroa/password", fake)
  desktop_save_ui(dir, p)
  // 1. 读回来仍是原文，没有被解成空串
  let back = desktop_load_ui(dir)
  assert_eq(desktop_ui_integration_value(back, "weaveroa", "password"), fake)
  // 2. 面板知道这个字段解不开（emit 据此把标签标红）
  assert_eq(desktop_integration_broken_fields("weaveroa"), "password")
  // 3. 什么都没改就保存：密文原样写回，不被空串覆盖
  let sd = desktop_settings_draft(back)
  let saved = desktop_trim_integration_values(sd, back)
  assert_eq(saved.get("weaveroa/password"), Some(fake))
  // 4. 设置面板里该字段读成空（留空 = 不修改），不会把密文展示在输入框
  assert_eq(desktop_draft_integration_value(sd, "weaveroa", "password"), "")
  // 5. 重新输入明文后才覆盖，并清掉失败标记
  let fidx = desktop_integration_field_index("weaveroa", "password")
  let sd2 = desktop_settings_with_field(sd, fidx, "new-pass")
  let saved2 = desktop_trim_integration_values(sd2, back)
  match saved2.get("weaveroa/password") {
    Some(v) => assert_true(v != fake && v != "")
    None => abort("重填后应有值")
  }
  assert_eq(desktop_integration_broken_fields("weaveroa"), "")
  ignore(@mooncoder.js_delete_file(path))
}

///|
test "权限规则草稿：复制 UiPrefs、输入字段可编辑、高度随规则数增长" {
  let p = settings_test_prefs()
  let sd = desktop_settings_draft(p)
  assert_eq(sd.permission_rules.length(), 1)
  assert_eq(sd.permission_rules[0], "deny run_command rd /s")
  assert_eq(desktop_settings_field_value(sd, 4), "")
  let sd2 = desktop_settings_with_field(sd, 4, "allow run_command git status")
  assert_eq(sd2.permission_rule_input, "allow run_command git status")
  assert_eq(desktop_settings_field_value(sd2, 4), "allow run_command git status")
  // 草稿数组与原始 UiPrefs 不共享，取消不会污染已保存配置
  sd.permission_rules.push("ask write_file *")
  assert_eq(p.permission_rules.length(), 1)
  // 校验器接受紧凑格式、拒绝非法 effect / 缺少 tool
  assert_true(@mooncoder.parse_permission_rule("allow write_file *") is Some(_))
  assert_true(@mooncoder.parse_permission_rule("deny run_command") is Some(_))
  assert_true(@mooncoder.parse_permission_rule("allow") is None)
  assert_true(@mooncoder.parse_permission_rule("maybe write_file *") is None)
  // 高度：空态按一行算，每多一条规则增加一行 stride 34
  assert_eq(
    desktop_permission_section_height(0),
    desktop_permission_section_height(1),
  )
  assert_eq(
    desktop_permission_section_height(2) - desktop_permission_section_height(1),
    34.0,
  )
}

///|
test "获取可用模型：解析 data[].id/name 并按 id 去重" {
  let text =
    "{\"object\":\"list\",\"data\":[{\"id\":\"spark-x2.6\",\"name\":\"Spark X2.6\"},{\"id\":\"GLM-5.3-Flash\"},{\"id\":\"spark-x2.6\",\"name\":\"重复\"}]}"
  let rows = desktop_settings_parse_models(text)
  assert_eq(rows.length(), 2)
  assert_eq(rows[0].0, "spark-x2.6")
  assert_eq(rows[0].1, "Spark X2.6")
  assert_eq(rows[1].0, "GLM-5.3-Flash")
  assert_eq(rows[1].1, "GLM-5.3-Flash")
}

///|
test "获取可用模型：失败响应提取 error.message" {
  let body =
    "{\"error\":{\"message\":\"HTTP 401: invalid api key\"}}"
  assert_eq(desktop_settings_api_error_text(body), "HTTP 401: invalid api key")
  assert_eq(desktop_settings_api_error_text("not json"), "not json")
}

///|
test "设置模型供应商分组：按 provider 聚合且保持原有顺序" {
  let models = [
    "gpt-4o",
    "{\"name\":\"DeepSeek Chat\",\"provider\":\"DeepSeek\",\"model\":\"deepseek-chat\"}",
    "{\"name\":\"GLM Flash\",\"provider\":\"Z.ai\",\"model\":\"glm-5.3-flash\"}",
    "{\"name\":\"DeepSeek Reasoner\",\"provider\":\"DeepSeek\",\"model\":\"deepseek-reasoner\"}",
  ]
  let groups = desktop_provider_groups(models)
  assert_eq(groups.length(), 3)
  assert_eq(groups[0].name, "OpenAI")
  assert_eq(groups[0].indices.length(), 1)
  assert_eq(groups[0].indices[0], 0)
  assert_eq(groups[1].name, "DeepSeek")
  assert_eq(groups[1].indices.length(), 2)
  assert_eq(groups[1].indices[0], 1)
  assert_eq(groups[1].indices[1], 3)
  assert_eq(groups[2].name, "Z.ai")
  assert_eq(groups[2].indices[0], 2)
}

///|
test "设置模型分区高度：供应商卡片与内嵌获取面板" {
  // 单模型无获取面板：8 + 34 + 30 + 32 + 50 + 8 = 162
  assert_eq(desktop_provider_card_height(1, false, 0), 162.0)
  // 获取结果面板：40 + 行数(1..8)*32 + 44
  assert_eq(desktop_settings_fetch_panel_height(0), 116.0)
  assert_eq(desktop_settings_fetch_panel_height(3), 180.0)
  assert_eq(desktop_settings_fetch_panel_height(12), 340.0)
  // 两模型 + 内嵌获取面板（3 行）
  assert_eq(
    desktop_provider_card_height(2, true, 3),
    8.0 + 34.0 + 30.0 + 32.0 + 100.0 + 12.0 + 180.0 + 8.0,
  )
  // 分区总高：顶部 36 + 两张卡片(+间距 10) + 底部提示 24
  let models = [
    "gpt-4o",
    "{\"name\":\"DeepSeek Chat\",\"provider\":\"DeepSeek\",\"model\":\"deepseek-chat\"}",
  ]
  let h = desktop_settings_models_height(models, true, "DeepSeek", 3)
  let expect = 36.0 + desktop_provider_card_height(1, false, 0) + 10.0 +
    desktop_provider_card_height(1, true, 3) + 10.0 + 24.0
  assert_eq(h, expect)
  // 空列表：只有提示占位 44
  assert_eq(desktop_settings_models_height([], false, "", 0), 36.0 + 44.0 + 24.0)
}

///|
test "编辑/添加表单高度：含内嵌获取可用模型结果面板" {
  // 基础表单：编辑 402 / 添加 494（预设区 16 + 2 行*34 + 8）
  assert_eq(desktop_settings_form_height(false, false, 0), 402.0)
  assert_eq(desktop_settings_form_height(true, false, 0), 494.0)
  // 展开获取面板：基础 + 8 + 面板高度（40 + 行数(1..8)*32 + 44）
  assert_eq(
    desktop_settings_form_height(false, true, 3),
    402.0 + 8.0 + 180.0,
  )
  assert_eq(
    desktop_settings_form_height(true, true, 0),
    494.0 + 8.0 + 116.0,
  )
  assert_eq(
    desktop_settings_form_height(true, true, 12),
    494.0 + 8.0 + 340.0,
  )
}

///|
test "表单点选可用模型：自动填显示名且不覆盖用户手改的名字" {
  // 添加表单：显示名为空 → 用接口显示名，并记为自动值
  assert_eq(
    desktop_settings_form_pick_fields("", "", "", "spark-x2.6", "Spark X2.6"),
    ("spark-x2.6", "Spark X2.6", "Spark X2.6"),
  )
  // 接口没给显示名 → 回落到模型 ID
  assert_eq(
    desktop_settings_form_pick_fields("", "", "", "custom-id", ""),
    ("custom-id", "custom-id", "custom-id"),
  )
  // 仍是自动值 → 换模型时跟着更新
  assert_eq(
    desktop_settings_form_pick_fields(
      "spark-x2.6",
      "Spark X2.6",
      "Spark X2.6",
      "glm-5.3-flash",
      "GLM Flash",
    ),
    ("glm-5.3-flash", "GLM Flash", "GLM Flash"),
  )
  // 用户手改了显示名（auto 已被清空）→ 换模型也保留
  assert_eq(
    desktop_settings_form_pick_fields("spark-x2.6", "我的常用模型", "", "glm-5.3-flash", "GLM Flash"),
    ("glm-5.3-flash", "我的常用模型", ""),
  )
  // 编辑已有条目：原显示名与模型 ID 不同 → 保留
  assert_eq(
    desktop_settings_form_pick_fields("glm-5.3-flash", "GLM Flash", "", "glm-4.7", "GLM-4.7"),
    ("glm-4.7", "GLM Flash", ""),
  )
  // 原显示名等于模型 ID → 视为未命名，跟随新模型的显示名
  assert_eq(
    desktop_settings_form_pick_fields("gpt-4o", "gpt-4o", "", "deepseek-chat", "DeepSeek Chat"),
    ("deepseek-chat", "DeepSeek Chat", "DeepSeek Chat"),
  )
  // 只有空白的显示名同样视为未命名
  assert_eq(
    desktop_settings_form_pick_fields("", "   ", "", "glm-5.3-flash", ""),
    ("glm-5.3-flash", "glm-5.3-flash", "glm-5.3-flash"),
  )
}

///|
test "模型下拉搜索：按供应商/显示名/模型 ID 过滤并提示无匹配" {
  let models = [
    "gpt-4o",
    "{\"name\":\"DeepSeek Chat\",\"provider\":\"DeepSeek\",\"model\":\"deepseek-chat\"}",
    "{\"name\":\"DeepSeek Reasoner\",\"provider\":\"DeepSeek\",\"model\":\"deepseek-reasoner\"}",
    "{\"name\":\"GLM Flash\",\"provider\":\"Z.ai\",\"model\":\"glm-5.3-flash\"}",
  ]
  // 空搜索：3 个分组头 + 4 个模型 + 管理入口
  let all = desktop_model_menu_rows(models, "gpt-4o", true)
  assert_eq(all.length(), 8)
  assert_eq(all[0].kind, 0)
  assert_eq(all[0].label, "OpenAI")
  assert_true(all[1].selected)
  // 按供应商名过滤（大小写不敏感）：只留 DeepSeek
  let ds = desktop_model_menu_rows(models, "gpt-4o", true, query="deepseek")
  assert_eq(ds.length(), 4)
  assert_eq(ds[0].label, "DeepSeek")
  assert_eq(ds[0].sub, "2 个模型")
  assert_false(ds[1].selected)
  // 按显示名（含空格、大小写）过滤
  let reason = desktop_model_menu_rows(models, "gpt-4o", true, query=" REASONER ")
  assert_eq(reason.length(), 3)
  assert_eq(reason[1].label, "DeepSeek Reasoner")
  // 按模型 ID 过滤
  let glm = desktop_model_menu_rows(models, "gpt-4o", true, query="5.3-flash")
  assert_eq(glm.length(), 3)
  assert_eq(glm[0].label, "Z.ai")
  // 无匹配：仅无匹配提示 + 管理入口
  let none = desktop_model_menu_rows(models, "gpt-4o", true, query="zzz")
  assert_eq(none.length(), 2)
  assert_eq(none[0].kind, 3)
  assert_eq(none[0].label, "没有匹配的模型")
  assert_eq(none[1].kind, 2)
  // 下拉高度包含顶部搜索框 44 + 行高 + 底部 8
  assert_eq(desktop_model_menu_height(none), 44.0 + 34.0 + 30.0 + 8.0)
}
