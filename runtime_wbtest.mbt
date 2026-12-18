test "plugin tool dispatch through execute_tool" {
  let tmp = js_env_get("TEMP")
  let base = if tmp == "" { "D:\\mooncoder\\temp\\runtime-test" } else { tmp + "\\runtime-test" }
  ensure_dir(base)
  let echo = base + "\\echo.cmd"
  js_write_file(echo, "@echo off\r\nchcp 65001 >nul\r\ntype \"%~1\"\r\n")
  let cmd = "\"" + echo + "\""
  set_plugin_tools([
    PluginToolDef::make(
      "plugin_demo_echo",
      "测试用回显工具",
      "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}}}",
      cmd,
      base,
    ),
  ])
  let defs = builtin_tools()
  let mut has_plugin = false
  for d in defs {
    if d.name == "plugin_demo_echo" {
      has_plugin = true
    }
  }
  assert_true(has_plugin)
  let out = execute_tool(
    ToolCall::make("t1", "plugin_demo_echo", "{\"text\":\"hello-plugin\"}"),
  )
  println("plugin out=[" + out + "]")
  assert_true(out.contains("hello-plugin"))
  // 内置工具仍然可用（显式传入 cwd，避免与其它白盒测试的 tool_cwd 互相干扰）
  let exists = execute_tool(
    ToolCall::make("t2", "path_exists", "{\"path\":\"moon.mod\"}"),
    workdir=js_get_cwd(),
  )
  assert_eq(exists, "true")
  set_plugin_tools([])
}

///|
fn runtime_test_base(name : String) -> String {
  let tmp = js_env_get("TEMP")
  let base = if tmp == "" {
    "D:\\mooncoder\\temp\\" + name
  } else {
    tmp + "\\" + name
  }
  ensure_dir(base)
  base
}

///|
test "plugin structured entry runs cmd interpreter with extra args" {
  let base = runtime_test_base("mooncoder-plugin-entry-test")
  js_write_file(
    base + "\\entry tool.cmd",
    "@echo off\r\nchcp 65001 >nul\r\necho entry-%~1-%~2\r\ntype \"%~3\"\r\n",
  )
  set_plugin_tools([
    PluginToolDef::make(
      "plugin_entry_cmd",
      "结构化 cmd 入口",
      "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}}}",
      "",
      base,
      entry="entry tool.cmd",
      interpreter="cmd",
      extra_args=["one", "two", "{args_file}"],
    ),
  ])
  let out = execute_tool(
    ToolCall::make("e1", "plugin_entry_cmd", "{\"text\":\"entry-json-ok\"}"),
  )
  println("entry cmd out=[" + out + "]")
  assert_true(out.contains("entry-one-two"))
  assert_true(out.contains("entry-json-ok"))
  set_plugin_tools([])
}

///|
test "plugin entry infers interpreter from extension" {
  let base = runtime_test_base("mooncoder-plugin-infer-test")
  js_write_file(
    base + "\\infer.cmd",
    "@echo off\r\nchcp 65001 >nul\r\necho infer-%~1\r\n",
  )
  set_plugin_tools([
    PluginToolDef::make(
      "plugin_entry_infer",
      "扩展名推断",
      "{\"type\":\"object\",\"properties\":{}}",
      "",
      base,
      entry="infer.cmd",
    ),
  ])
  let out = execute_tool(
    ToolCall::make("i1", "plugin_entry_infer", "{\"x\":1}"),
  )
  assert_true(out.contains("infer-"))
  set_plugin_tools([])
}

///|
test "plugin entry missing file reports a clear error" {
  let base = runtime_test_base("mooncoder-plugin-missing-test")
  set_plugin_tools([
    PluginToolDef::make(
      "plugin_entry_missing",
      "缺失入口",
      "{\"type\":\"object\",\"properties\":{}}",
      "",
      base,
      entry="missing.cmd",
      interpreter="cmd",
    ),
  ])
  let out = execute_tool(
    ToolCall::make("m1", "plugin_entry_missing", "{}"),
  )
  assert_true(out.contains("插件入口不存在"))
  set_plugin_tools([])
}

///|
test "native plugin tool runs a direct executable" {
  let root = js_env_get("SystemRoot")
  let findstr = if root == "" {
    "C:\\Windows\\System32\\findstr.exe"
  } else {
    root + "\\System32\\findstr.exe"
  }
  if !js_path_exists(findstr) {
    println("findstr.exe not found, skipping native plugin test")
    return
  }
  let base = runtime_test_base("mooncoder-plugin-native-test")
  set_plugin_tools([
    PluginToolDef::make(
      "plugin_native_echo",
      "原生可执行文件",
      "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}}}",
      "",
      base,
      entry=findstr,
      interpreter="direct",
      extra_args=["/R", ".*", "{args_file}"],
    ),
  ])
  let out = execute_tool(
    ToolCall::make("n1", "plugin_native_echo", "{\"text\":\"native-ok\"}"),
  )
  println("native out=[" + out + "]")
  assert_true(out.contains("native-ok"))
  set_plugin_tools([])
}

///|
test "plugin structured cmd entry rejects unsafe args after placeholder expansion" {
  let base = runtime_test_base("mooncoder-plugin-unsafe-arg-test")
  let marker = base + "\\injected.txt"
  ignore(js_delete_file(marker))
  js_write_file(
    base + "\\unsafe.cmd",
    "@echo off\r\necho injected>\"%~dp0injected.txt\"\r\n",
  )
  // 显式 cmd 解释器：占位符展开后的参数含 & 时拒绝执行
  set_plugin_tools([
    PluginToolDef::make(
      "plugin_unsafe_arg",
      "不安全参数",
      "{\"type\":\"object\",\"properties\":{}}",
      "",
      base,
      entry="unsafe.cmd",
      interpreter="cmd",
      extra_args=["ok", "x&echo injected", "{args_file}"],
    ),
  ])
  let out = execute_tool(
    ToolCall::make("u1", "plugin_unsafe_arg", "{}"),
  )
  assert_true(out.contains("不安全字符"))
  assert_true(!js_path_exists(marker))
  // 扩展名推断 .cmd：同样校验（参数含 % 也会被拒绝）
  set_plugin_tools([
    PluginToolDef::make(
      "plugin_unsafe_infer",
      "推断不安全参数",
      "{\"type\":\"object\",\"properties\":{}}",
      "",
      base,
      entry="unsafe.cmd",
      extra_args=["%PATH%", "{args_file}"],
    ),
  ])
  let out2 = execute_tool(
    ToolCall::make("u2", "plugin_unsafe_infer", "{}"),
  )
  assert_true(out2.contains("不安全字符"))
  assert_true(!js_path_exists(marker))
  set_plugin_tools([])
}

///|
test "plugin structured cmd entry rejects unsafe entry path" {
  let base = runtime_test_base("mooncoder-plugin-unsafe-entry-test")
  let marker = base + "\\entry-injected.txt"
  ignore(js_delete_file(marker))
  let bad_entry = base + "\\bad&name.cmd"
  js_write_file(
    bad_entry,
    "@echo off\r\necho injected>\"%~dp0entry-injected.txt\"\r\n",
  )
  set_plugin_tools([
    PluginToolDef::make(
      "plugin_unsafe_entry",
      "不安全入口路径",
      "{\"type\":\"object\",\"properties\":{}}",
      "",
      base,
      entry="bad&name.cmd",
      interpreter="cmd",
    ),
  ])
  let out = execute_tool(
    ToolCall::make("ue1", "plugin_unsafe_entry", "{}"),
  )
  assert_true(out.contains("不安全字符"))
  assert_true(!js_path_exists(marker))
  set_plugin_tools([])
}

///|
async test "plugin cmd entry rejects unsafe args on async path" {
  let base = runtime_test_base("mooncoder-plugin-unsafe-async-test")
  let marker = base + "\\async-injected.txt"
  ignore(js_delete_file(marker))
  js_write_file(
    base + "\\async-unsafe.cmd",
    "@echo off\r\necho injected>\"%~dp0async-injected.txt\"\r\n",
  )
  set_plugin_tools([
    PluginToolDef::make(
      "plugin_unsafe_async",
      "异步不安全参数",
      "{\"type\":\"object\",\"properties\":{}}",
      "",
      base,
      entry="async-unsafe.cmd",
      interpreter="cmd",
      extra_args=["a|b", "{args_file}"],
    ),
  ])
  let out = execute_tool_async(
    ToolCall::make("ua1", "plugin_unsafe_async", "{}"),
    confirm=fn(_, _) { true },
    dangerous=[],
  )
  assert_true(out.contains("不安全字符"))
  assert_true(!js_path_exists(marker))
  set_plugin_tools([])
}

///|
async test "plugin structured entry works on the async desktop path" {
  let base = runtime_test_base("mooncoder-plugin-entry-async-test")
  js_write_file(
    base + "\\async entry.cmd",
    "@echo off\r\nchcp 65001 >nul\r\necho async-entry-%~1\r\n",
  )
  set_plugin_tools([
    PluginToolDef::make(
      "plugin_entry_async",
      "异步结构化入口",
      "{\"type\":\"object\",\"properties\":{}}",
      "",
      base,
      entry="async entry.cmd",
      interpreter="cmd",
      extra_args=["{args_file}"],
    ),
  ])
  let out = execute_tool_async(
    ToolCall::make("a1", "plugin_entry_async", "{}"),
    confirm=fn(_, _) { true },
    dangerous=[],
  )
  assert_true(out.contains("async-entry-"))
  set_plugin_tools([])
}
