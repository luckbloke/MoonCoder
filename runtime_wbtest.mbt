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
