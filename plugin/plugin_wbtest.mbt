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

///|
test "plugin manifest parses search_providers and filters active defs" {
  let base = plugin_test_base("mooncoder-plugin-search-test")
  let plugins_dir = plugin_test_join(base, "plugins")
  let write_plugin = fn(name : String, content : String) {
    let dir = plugin_test_join(plugins_dir, name)
    @mooncoder.ensure_dir(dir)
    @mooncoder.js_write_file(plugin_test_join(dir, "plugin.json"), content)
  }
  write_plugin(
    "searchy",
    (
      #|{
      #|  "name": "searchy",
      #|  "description": "搜索后端测试插件",
      #|  "version": "1.0.0",
      #|  "enabled": true,
      #|  "search_providers": [
      #|    {
      #|      "name": "My_Search",
      #|      "label": "我的搜索",
      #|      "description": "完整字段",
      #|      "url": "https://api.example.com/search",
      #|      "method": "post",
      #|      "headers": {
      #|        "X-Api-Key": "{api_key}",
      #|        "X-Number": 1,
      #|        "Bad:Name": "x"
      #|      },
      #|      "body": "{\"query\": {query_json}, \"limit\": {max_results}}",
      #|      "api_key_env": "MY_SEARCH_KEY",
      #|      "response_format": "bing_rss",
      #|      "items_path": "data.items",
      #|      "title_field": "name",
      #|      "url_field": "link",
      #|      "snippet_field": "desc",
      #|      "timeout_ms": 500
      #|    },
      #|    {
      #|      "name": "plain",
      #|      "url": "https://example.com/search?q={query}",
      #|      "items_path": ""
      #|    },
      #|    {
      #|      "name": "bing",
      #|      "url": "https://example.com/reserved"
      #|    },
      #|    {
      #|      "name": "ftp_only",
      #|      "url": "ftp://example.com/search"
      #|    },
      #|    {
      #|      "name": "bad_method",
      #|      "url": "https://example.com/",
      #|      "method": "PUT"
      #|    },
      #|    {
      #|      "name": "bad_format",
      #|      "url": "https://example.com/",
      #|      "response_format": "yaml"
      #|    },
      #|    {
      #|      "name": "off1",
      #|      "url": "https://example.com/",
      #|      "disabled": true
      #|    },
      #|    {
      #|      "name": "off2",
      #|      "url": "https://example.com/",
      #|      "enabled": false
      #|    }
      #|  ]
      #|}
    ),
  )
  write_plugin(
    "offplug",
    (
      #|{
      #|  "name": "offplug",
      #|  "enabled": true,
      #|  "search_providers": [
      #|    {
      #|      "name": "shared",
      #|      "label": "Shared First",
      #|      "url": "https://example.com/shared",
      #|      "response_format": "exa_sse"
      #|    },
      #|    {
      #|      "name": "offplug_only",
      #|      "url": "https://example.com/only"
      #|    }
      #|  ]
      #|}
    ),
  )
  write_plugin(
    "shared2",
    (
      #|{
      #|  "name": "shared2",
      #|  "enabled": true,
      #|  "search_providers": [
      #|    {
      #|      "name": "shared",
      #|      "label": "Shared Second",
      #|      "url": "https://example.com/shared2"
      #|    }
      #|  ]
      #|}
    ),
  )
  write_plugin(
    "disabledplug",
    (
      #|{
      #|  "name": "disabledplug",
      #|  "enabled": true,
      #|  "search_providers": [
      #|    {
      #|      "name": "from_disabled_plugin",
      #|      "url": "https://example.com/disabled"
      #|    }
      #|  ]
      #|}
    ),
  )
  write_plugin(
    "manifest_off",
    (
      #|{
      #|  "name": "manifest_off",
      #|  "enabled": false,
      #|  "search_providers": [
      #|    {
      #|      "name": "never",
      #|      "url": "https://example.com/never"
      #|    }
      #|  ]
      #|}
    ),
  )
  let list = discover(base)
  // 固定顺序，避免依赖文件系统目录枚举顺序
  let ordered : Array[Plugin] = []
  for wanted in ["searchy", "offplug", "shared2", "disabledplug", "manifest_off"] {
    for p in list {
      if p.name() == wanted {
        ordered.push(p)
      }
    }
  }
  assert_eq(ordered.length(), 5)
  let mut searchy : Plugin? = None
  for p in ordered {
    if p.name() == "searchy" {
      searchy = Some(p)
    }
  }
  let sp_list = match searchy {
    Some(p) => p.search_providers()
    None => {
      assert_true(false)
      []
    }
  }
  assert_eq(sp_list.length(), 2)
  let full = sp_list[0]
  assert_eq(full.name(), "my_search")
  assert_eq(full.label(), "我的搜索")
  assert_eq(full.description(), "完整字段")
  assert_eq(full.plugin_name(), "searchy")
  assert_eq(full.http_method(), "POST")
  assert_eq(full.response_format(), "rss")
  assert_eq(full.items_path(), "data.items")
  assert_eq(full.title_field(), "name")
  assert_eq(full.url_field(), "link")
  assert_eq(full.snippet_field(), "desc")
  assert_eq(full.api_key_env(), "MY_SEARCH_KEY")
  assert_eq(full.timeout_ms(), 1000)
  assert_eq(full.headers().length(), 1)
  assert_eq(full.headers()[0].0, "X-Api-Key")
  assert_eq(full.headers()[0].1, "{api_key}")
  assert_true(full.body().contains("{query_json}"))
  let plain = sp_list[1]
  assert_eq(plain.name(), "plain")
  assert_eq(plain.label(), "plain")
  assert_eq(plain.http_method(), "GET")
  assert_eq(plain.response_format(), "json")
  assert_eq(plain.items_path(), ".")
  assert_eq(plain.title_field(), "title")
  assert_eq(plain.url_field(), "url")
  assert_eq(plain.snippet_field(), "snippet")
  assert_eq(plain.timeout_ms(), 15000)
  let defs = search_provider_defs(ordered, ["disabledplug"])
  assert_eq(defs.length(), 4)
  assert_eq(defs[0].name(), "my_search")
  assert_eq(defs[1].name(), "plain")
  assert_eq(defs[2].name(), "shared")
  assert_eq(defs[2].label(), "Shared First")
  assert_eq(defs[2].response_format(), "exa")
  assert_eq(defs[3].name(), "offplug_only")
  assert_eq(count_search_providers(ordered, ["disabledplug"]), 4)
  // 禁用 searchy 后其搜索后端不再产出；disabledplug 恢复，shared2 的 shared 仍去重
  let defs_no_searchy = search_provider_defs(ordered, ["searchy"])
  assert_eq(defs_no_searchy.length(), 3)
  let names : Array[String] = []
  for d in defs_no_searchy {
    names.push(d.name())
  }
  assert_true(names.contains("shared"))
  assert_true(names.contains("offplug_only"))
  assert_true(names.contains("from_disabled_plugin"))
  assert_true(!names.contains("my_search"))
  assert_true(!names.contains("plain"))
  assert_eq(count_search_providers(ordered, ["searchy"]), 3)
}

