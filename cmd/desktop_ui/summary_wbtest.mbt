// 会话压缩相关纯函数单测（模型摘要提示词、摘要收尾、摘要方式归一化）。
// 这些函数不依赖窗口与网络，是压缩链路里最容易回归的部分。

///|
/// 单测用的最小 UiPrefs：其余字段虽然用不到，但结构体要求全部给出。
let summary_test_prefs : UiPrefs = {
  theme: "default",
  base_url: "",
  model: "",
  api_key: "",
  models: [],
  workdir: "",
  dangerous: [],
  permission_rules: [],
  multi_agent: false,
  auto_verify: false,
  executors: 1,
  max_fix_rounds: 0,
  planner_tool_rounds: 0,
  tool_rounds: 0,
  plugin_disabled: [],
  integration_enabled: Map([]),
  integration_mirror: Map([]),
  integration_values: Map([]),
  permission_mode: "workspace",
  context: desktop_context_defaults(),
  debug_log: false,
}

///|
/// 改一个会话设置后的 UiPrefs（表驱动存储，键见 settings_spec.mbt）。
fn summary_prefs_with(key : String, value : String) -> UiPrefs {
  let context = desktop_clone_str_map(summary_test_prefs.context)
  context.set(key, value)
  { ..summary_test_prefs, context }
}

///|
test "desktop_fit_summary 截断到上限并保留头部" {
  let sb = StringBuilder()
  sb.write_string("开头很重要。")
  let mut i = 0
  while i < 200 {
    sb.write_string("中间填充")
    i = i + 1
  }
  sb.write_string("结尾。")
  let out = desktop_fit_summary(sb.to_string(), 600)
  // 上限 600：截断后 600 字符 + 一个省略号
  assert_eq(desktop_char_count(out), 601)
  assert_true(out.has_prefix("开头很重要。"))
  assert_true(out.has_suffix("…"))
}

///|
test "desktop_fit_summary 短文本原样保留并去空白" {
  let out = desktop_fit_summary("  短摘要  ", 1000)
  assert_eq(out, "短摘要")
}

///|
test "desktop_fit_summary 对过小的上限钳制到 500" {
  let sb = StringBuilder()
  let mut i = 0
  while i < 800 {
    sb.write_string("字")
    i = i + 1
  }
  let out = desktop_fit_summary(sb.to_string(), 1)
  assert_eq(desktop_char_count(out), 501)
}

///|
test "desktop_model_summary_prompt 首轮压缩不带已有摘要" {
  let (system, user) = desktop_model_summary_prompt("", "用户: 你好", 1200)
  assert_true(system.has_suffix("1200 字。"))
  assert_eq(user, "【需要压缩的对话】\n用户: 你好")
}

///|
test "desktop_model_summary_prompt 增量压缩带上已有摘要" {
  let (system, user) = desktop_model_summary_prompt("旧摘要内容", "用户: 继续", 800)
  assert_true(system.has_suffix("800 字。"))
  assert_true(user.has_prefix("【已有摘要（更早的对话）】\n旧摘要内容"))
  assert_true(user.has_suffix("【需要压缩的对话】\n用户: 继续"))
}

///|
test "desktop_summary_mode 只认 model，其余一律本地" {
  assert_eq(desktop_summary_mode(summary_prefs_with("summary_mode", "model")), "model")
  assert_eq(desktop_summary_mode(summary_prefs_with("summary_mode", "local")), "local")
  assert_eq(desktop_summary_mode(summary_prefs_with("summary_mode", "")), "local")
  assert_eq(desktop_summary_mode(summary_prefs_with("summary_mode", "MODEL")), "local")
}

// 白盒测试：created 迁移兜底（旧版写的是 GetTickCount64 开机毫秒）。
test "desktop_sanitize_created repairs legacy tick and future values" {
  let now = @mooncoder.js_now_ms()
  let fallback = 42.0
  // 开机计时（几小时）= 远小于 2020 → 回退
  assert_eq(desktop_sanitize_created(3_600_000.0, fallback), fallback)
  assert_eq(desktop_sanitize_created(0.0, fallback), fallback)
  // 未来时间（时钟回拨 / 旧 tick 大于当前墙钟）→ 回退
  assert_eq(desktop_sanitize_created(now + 3_600_000.0, fallback), fallback)
  // 合法墙钟原样保留
  let ok = now - 60_000.0
  assert_eq(desktop_sanitize_created(ok, fallback), ok)
  assert_eq(desktop_sanitize_created(4102444800000.0, fallback), fallback) // 2100 之后
}
