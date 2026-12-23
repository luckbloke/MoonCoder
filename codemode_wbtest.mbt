// 白盒测试：Code Mode 的 JSON 计划解析、变量替换、停止策略，以及
// 同步 / 异步路径继承工具层白名单、沙箱、权限规则与危险确认。

///|
fn code_mode_test_base() -> String {
  test_tmp_base("mooncoder-codemode-test")
}

///|
test "code mode substitutes variables inside and outside JSON strings" {
  set_permission_rules([], [])
  let base = code_mode_test_base()
  js_write_file(test_path([base, "input.txt"]), "hello-code-mode")
  let plan =
    #|{
    #|  "steps": [
    #|    {"id":"read1","tool":"read_file","arguments":{"path":"input.txt"}},
    #|    {"id":"write1","tool":"write_file","arguments_json":"{\"path\":\"copy.txt\",\"content\":\"{{read1}}\"}"},
    #|    {"id":"read2","tool":"read_file","arguments":{"path":"copy.txt"}},
    #|    {"id":"write2","tool":"write_file","arguments_json":"{\"path\":\"outside.txt\",\"content\":{{read2}}}"},
    #|    {"id":"read3","tool":"read_file","arguments":{"path":"outside.txt"}}
    #|  ]
    #|}
  let out = execute_tool(
    ToolCall::make("cm1", "code_mode", plan),
    workdir=base,
  )
  println("code mode out=[" + out + "]")
  assert_true(out.contains("steps=5"))
  assert_true(!out.contains("stopped_early"))
  assert_eq(js_read_file(test_path([base, "copy.txt"])), "hello-code-mode")
  assert_eq(js_read_file(test_path([base, "outside.txt"])), "hello-code-mode")
}

///|
test "code mode stop_on_error stops or continues as configured" {
  set_permission_rules([], [])
  let base = code_mode_test_base()
  let plan_stop =
    #|{
    #|  "steps": [
    #|    {"id":"bad","tool":"read_file","arguments":{"path":"missing.txt"}},
    #|    {"id":"w","tool":"write_file","arguments":{"path":"should-not-exist.txt","content":"x"}}
    #|  ]
    #|}
  let out_stop = execute_tool(
    ToolCall::make("cs1", "code_mode", plan_stop),
    workdir=base,
  )
  assert_true(out_stop.contains("stopped_early=true"))
  assert_true(out_stop.contains("steps=1"))
  assert_true(!js_path_exists(test_path([base, "should-not-exist.txt"])))
  let plan_cont =
    #|{
    #|  "stop_on_error": false,
    #|  "steps": [
    #|    {"id":"bad","tool":"read_file","arguments":{"path":"missing.txt"}},
    #|    {"id":"w","tool":"write_file","arguments":{"path":"continued.txt","content":"x"}}
    #|  ]
    #|}
  let out_cont = execute_tool(
    ToolCall::make("cs2", "code_mode", plan_cont),
    workdir=base,
  )
  assert_true(out_cont.contains("steps=2"))
  assert_true(!out_cont.contains("stopped_early"))
  assert_true(js_path_exists(test_path([base, "continued.txt"])))
}

///|
test "code mode rejects nested calls and empty plans" {
  let base = code_mode_test_base()
  let nested =
    #|{"steps":[{"id":"n","tool":"code_mode","arguments":{"steps":[]}}]}
  let out_nested = execute_tool(
    ToolCall::make("cn1", "code_mode", nested),
    workdir=base,
  )
  assert_true(out_nested.contains("不允许嵌套"))
  let empty = #|{"steps":[]}
  let out_empty = execute_tool(
    ToolCall::make("ce1", "code_mode", empty),
    workdir=base,
  )
  assert_true(out_empty.contains("steps 不能为空"))
}

///|
/// 构造包含 n 个 read_file 步骤的 Code Mode 计划（extra 为附加顶层字段，空串表示无）。
fn code_mode_read_plan(n : Int, extra : String) -> String {
  let sb = StringBuilder()
  sb.write_string("{\"stop_on_error\":false")
  if extra != "" {
    sb.write_string("," + extra)
  }
  sb.write_string(",\"steps\":[")
  for i in 0..<n {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string(
      "{\"id\":\"s\{i}\",\"tool\":\"read_file\",\"arguments\":{\"path\":\"input.txt\"}}",
    )
  }
  sb.write_string("]}")
  sb.to_string()
}

///|
test "code mode step limit default 50 and tunable max_steps up to 200" {
  set_permission_rules([], [])
  let base = code_mode_test_base()
  js_write_file(test_path([base, "input.txt"]), "x")
  // 默认上限 50：51 步被拒绝，并提示 max_steps
  let over_default = execute_tool(
    ToolCall::make("cl1", "code_mode", code_mode_read_plan(51, "")),
    workdir=base,
  )
  assert_true(over_default.contains("当前上限 50 步"))
  assert_true(over_default.contains("max_steps"))
  // 恰好 50 步允许
  let at_default = execute_tool(
    ToolCall::make("cl2", "code_mode", code_mode_read_plan(50, "")),
    workdir=base,
  )
  assert_true(at_default.contains("steps=50"))
  assert_true(!at_default.has_prefix("ERROR"))
  // max_steps=55 允许 55 步
  let tuned = execute_tool(
    ToolCall::make("cl3", "code_mode", code_mode_read_plan(55, "\"max_steps\":55")),
    workdir=base,
  )
  assert_true(tuned.contains("steps=55"))
  assert_true(!tuned.has_prefix("ERROR"))
  // 硬上限 200 本身允许；201 被拒绝
  let hard = execute_tool(
    ToolCall::make("cl4", "code_mode", code_mode_read_plan(1, "\"max_steps\":200")),
    workdir=base,
  )
  assert_true(hard.contains("steps=1"))
  let too_high = execute_tool(
    ToolCall::make("cl5", "code_mode", code_mode_read_plan(1, "\"max_steps\":201")),
    workdir=base,
  )
  assert_true(too_high.contains("max_steps 必须是 1..200 的整数"))
  // 0 / 小数 / 字符串都被拒绝
  let zero = execute_tool(
    ToolCall::make("cl6", "code_mode", code_mode_read_plan(1, "\"max_steps\":0")),
    workdir=base,
  )
  assert_true(zero.contains("max_steps 必须是 1..200 的整数"))
  let frac = execute_tool(
    ToolCall::make("cl7", "code_mode", code_mode_read_plan(1, "\"max_steps\":1.5")),
    workdir=base,
  )
  assert_true(frac.contains("max_steps 必须是 1..200 的整数"))
  let as_str = execute_tool(
    ToolCall::make("cl8", "code_mode", code_mode_read_plan(1, "\"max_steps\":\"60\"")),
    workdir=base,
  )
  assert_true(as_str.contains("max_steps 必须是 1..200 的整数"))
}

///|
async test "code mode inherits allowed tools and permission rules" {
  set_permission_rules([], [])
  let base = code_mode_test_base()
  // 白名单包含 code_mode 与 read_file，但步骤里的 write_file 仍被拒绝
  let plan_write =
    #|{"steps":[{"id":"w","tool":"write_file","arguments":{"path":"denied.txt","content":"x"}}]}
  let out_allowed = execute_tool_async(
    ToolCall::make("ca1", "code_mode", plan_write),
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir=base,
    allowed_tools=["code_mode", "read_file"],
  )
  assert_true(out_allowed.contains("不允许使用工具 write_file"))
  assert_true(!js_path_exists(test_path([base, "denied.txt"])))
  // 权限规则 deny 同样作用于步骤
  let plan_cmd =
    #|{"steps":[{"id":"c","tool":"run_command","arguments":{"command":"echo secret"}}]}
  let out_denied = execute_tool_async(
    ToolCall::make("ca2", "code_mode", plan_cmd),
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir=base,
    rules=perm_test_rules(["deny run_command echo secret"]),
  )
  assert_true(out_denied.contains("权限规则拒绝执行"))
}

///|
test "code mode sync inherits allowed tools, rules, sandbox and confirm" {
  set_permission_rules([], [])
  let base = code_mode_test_base()
  // 白名单包含 code_mode 与 read_file，但步骤里的 write_file 仍被拒绝
  let plan_write =
    #|{"steps":[{"id":"w","tool":"write_file","arguments":{"path":"sync-denied.txt","content":"x"}}]}
  let out_allowed = execute_tool(
    ToolCall::make("csy1", "code_mode", plan_write),
    workdir=base,
    allowed_tools=["code_mode", "read_file"],
    dangerous=[],
    confirm=fn(_, _) { true },
    rules=[],
  )
  assert_true(out_allowed.contains("不允许使用工具 write_file"))
  assert_true(!js_path_exists(test_path([base, "sync-denied.txt"])))
  // 权限规则 deny 同样作用于同步步骤
  let plan_cmd =
    #|{"steps":[{"id":"c","tool":"run_command","arguments":{"command":"echo sync-secret"}}]}
  let out_denied = execute_tool(
    ToolCall::make("csy2", "code_mode", plan_cmd),
    workdir=base,
    dangerous=[],
    confirm=fn(_, _) { true },
    rules=perm_test_rules(["deny run_command echo sync-secret"]),
  )
  assert_true(out_denied.contains("权限规则拒绝执行"))
  // 沙箱越界写被拒绝
  let escape_rel = if is_windows() {
    "..\\sync-code-outside.txt"
  } else {
    "../sync-code-outside.txt"
  }
  let plan_escape = "{\"steps\":[{\"id\":\"w\",\"tool\":\"write_file\",\"arguments\":{\"path\":" +
    json_escape(escape_rel) +
    ",\"content\":\"x\"}}]}"
  let out_escape = execute_tool(
    ToolCall::make("csy3", "code_mode", plan_escape),
    workdir=base,
    sandbox_paths=true,
    dangerous=[],
    confirm=fn(_, _) { true },
    rules=[],
  )
  assert_true(out_escape.contains("工作区之外"))
  assert_true(!js_path_exists(test_path([base, "..", "sync-code-outside.txt"])))
  // 危险步骤必须走外层确认回调；拒绝后不执行
  let confirm_calls = Ref(0)
  let plan_step =
    #|{"steps":[{"id":"w","tool":"write_file","arguments":{"path":"sync-confirm.txt","content":"x"}}]}
  let out_refused = execute_tool(
    ToolCall::make("csy4", "code_mode", plan_step),
    workdir=base,
    dangerous=["write_file"],
    confirm=fn(_, _) {
      confirm_calls.val = confirm_calls.val + 1
      false
    },
    rules=[],
  )
  assert_eq(confirm_calls.val, 1)
  assert_true(out_refused.contains("用户拒绝"))
  assert_true(!js_path_exists(test_path([base, "sync-confirm.txt"])))
  // allow 规则跳过默认危险确认
  let confirm_calls2 = Ref(0)
  let plan_ok =
    #|{"steps":[{"id":"w","tool":"write_file","arguments":{"path":"sync-allowed.txt","content":"sync-ok"}}]}
  let out_ok = execute_tool(
    ToolCall::make("csy5", "code_mode", plan_ok),
    workdir=base,
    dangerous=["write_file"],
    confirm=fn(_, _) {
      confirm_calls2.val = confirm_calls2.val + 1
      true
    },
    rules=perm_test_rules(["allow write_file *"]),
  )
  assert_eq(confirm_calls2.val, 0)
  assert_true(out_ok.contains("OK:"))
  assert_eq(js_read_file(test_path([base, "sync-allowed.txt"])), "sync-ok")
}

///|
async test "code mode inherits sandbox and rule allow skips confirm" {
  set_permission_rules([], [])
  let base = code_mode_test_base()
  // 沙箱越界写被拒绝
  let escape_rel = if is_windows() {
    "..\\code-outside.txt"
  } else {
    "../code-outside.txt"
  }
  let plan_escape = "{\"steps\":[{\"id\":\"w\",\"tool\":\"write_file\",\"arguments\":{\"path\":" +
    json_escape(escape_rel) +
    ",\"content\":\"x\"}}]}"
  let out_escape = execute_tool_async(
    ToolCall::make("cb1", "code_mode", plan_escape),
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir=base,
    sandbox_paths=true,
  )
  assert_true(out_escape.contains("受限模式只允许访问工作区内的路径"))
  // allow 规则跳过 write_file 的默认危险确认
  let confirm_calls = Ref(0)
  let plan_ok =
    #|{"steps":[{"id":"w","tool":"write_file","arguments":{"path":"allowed.txt","content":"allowed-content"}}]}
  let out_ok = execute_tool_async(
    ToolCall::make("cb2", "code_mode", plan_ok),
    confirm=fn(_, _) {
      confirm_calls.val = confirm_calls.val + 1
      true
    },
    dangerous=["write_file"],
    workdir=base,
    sandbox_paths=true,
    rules=perm_test_rules(["allow write_file *"]),
  )
  assert_eq(confirm_calls.val, 0)
  assert_true(out_ok.contains("OK:"))
  assert_eq(js_read_file(test_path([base, "allowed.txt"])), "allowed-content")
}

///|
async test "code mode stops before executing steps when cancelled" {
  set_permission_rules([], [])
  let base = code_mode_test_base()
  let plan =
    #|{"steps":[{"id":"w","tool":"write_file","arguments":{"path":"stopped.txt","content":"x"}}]}
  let out = execute_tool_async(
    ToolCall::make("cs1", "code_mode", plan),
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir=base,
    sandbox_paths=true,
    should_stop=fn() { true },
  )
  assert_true(out.contains("已请求停止"))
  assert_true(!js_path_exists(test_path([base, "stopped.txt"])))
}
