// 白盒测试：manifest 结构化入口（entry / interpreter / args）解析，
// 与旧版 command 字符串兼容，缺少入口的工具被跳过，tool_defs 透传字段。
// 使用独立临时目录，避免影响上面的示例插件（hello 工具数 = 1）断言。

///|
fn plugin_test_base(name : String) -> String {
  let win = @mooncoder.is_windows()
  let tmp = if win {
    @mooncoder.js_env_get("TEMP")
  } else {
    let t = @mooncoder.js_env_get("TMPDIR")
    if t == "" {
      "/tmp"
    } else {
      t
    }
  }
  let base = if tmp == "" {
    if win {
      "D:\\mooncoder\\temp\\" + name
    } else {
      "/tmp/" + name
    }
  } else if win {
    tmp + "\\" + name
  } else {
    tmp + "/" + name
  }
  @mooncoder.ensure_dir(base)
  base
}

///|
fn plugin_test_join(dir : String, child : String) -> String {
  if @mooncoder.is_windows() {
    dir + "\\" + child
  } else {
    dir + "/" + child
  }
}

///|
fn plugin_test_manifest_tool(
  tools : Array[PluginTool],
  name : String,
) -> PluginTool? {
  for t in tools {
    if t.name() == name {
      return Some(t)
    }
  }
  None
}

///|
test "structured plugin manifest entry interpreter args and legacy command" {
  let base = plugin_test_base("mooncoder-plugin-structured-test")
  let plugin_dir = plugin_test_join(plugin_test_join(base, "plugins"), "structured")
  @mooncoder.ensure_dir(plugin_dir)
  let manifest = plugin_test_join(plugin_dir, "plugin.json")
  @mooncoder.js_write_file(
    manifest,
    (
      #|{
    #|  "name": "structured",
    #|  "description": "结构化入口测试插件",
    #|  "version": "2.0.0",
    #|  "enabled": true,
    #|  "tools": [
    #|    {
    #|      "name": "runpy",
    #|      "description": "python 入口",
    #|      "parameters": {"type":"object","properties":{"text":{"type":"string"}}},
    #|      "entry": "tool.py",
    #|      "interpreter": "python",
    #|      "args": ["--mode", "fast", "{args_file}"]
    #|    },
    #|    {
    #|      "name": "legacy",
    #|      "description": "旧版 command 字符串",
    #|      "command": "\"{plugin_dir}\\legacy.cmd\""
    #|    },
    #|    {
    #|      "name": "native",
    #|      "description": "原生可执行文件入口",
    #|      "entry": "C:\\Windows\\System32\\findstr.exe",
    #|      "interpreter": "direct",
    #|      "args": ["/R", ".*", "{args_file}"]
    #|    },
    #|    {
    #|      "name": "broken",
    #|      "description": "既无 command 也无 entry，应被跳过"
    #|    }
    #|  ]
    #|}
    ),
  )
  let p = match load_manifest(manifest) {
    Some(p) => p
    None => abort("structured plugin manifest failed to load")
  }
  assert_eq(p.name(), "structured")
  assert_eq(p.version(), "2.0.0")
  assert_true(p.enabled())
  // broken 被跳过，只保留 3 个有效工具
  assert_eq(p.tools().length(), 3)
  let runpy = match plugin_test_manifest_tool(p.tools(), "runpy") {
    Some(t) => t
    None => abort("runpy tool missing")
  }
  assert_eq(runpy.entry(), "tool.py")
  assert_eq(runpy.interpreter(), "python")
  assert_eq(runpy.extra_args().length(), 3)
  assert_eq(runpy.extra_args()[0], "--mode")
  assert_eq(runpy.extra_args()[2], "{args_file}")
  let legacy = match plugin_test_manifest_tool(p.tools(), "legacy") {
    Some(t) => t
    None => abort("legacy tool missing")
  }
  assert_true(legacy.command().contains("legacy.cmd"))
  assert_eq(legacy.entry(), "")
  assert_eq(legacy.interpreter(), "")
  let native = match plugin_test_manifest_tool(p.tools(), "native") {
    Some(t) => t
    None => abort("native tool missing")
  }
  assert_eq(native.interpreter(), "direct")
  assert_true(native.entry().contains("findstr.exe"))
  // discover + tool_defs 透传结构化字段
  let list = discover(base)
  let mut found : Plugin? = None
  for x in list {
    if x.name() == "structured" {
      found = Some(x)
    }
  }
  assert_true(found is Some(_))
  let defs = tool_defs(list, [])
  let mut runpy_def : @mooncoder.PluginToolDef? = None
  for d in defs {
    if d.name() == "plugin_structured_runpy" {
      runpy_def = Some(d)
    }
  }
  match runpy_def {
    Some(d) => {
      assert_eq(d.entry(), "tool.py")
      assert_eq(d.interpreter(), "python")
      assert_eq(d.extra_args().length(), 3)
      assert_eq(d.extra_args()[1], "fast")
      assert_true(d.plugin_dir().has_suffix("structured"))
    }
    None => abort("plugin_structured_runpy def missing")
  }
  // 禁用插件后不再产出工具
  assert_eq(tool_defs(list, ["structured"]).length(), 0)
}
