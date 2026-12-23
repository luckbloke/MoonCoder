// 白盒测试：联网搜索的请求构造、响应解析、结果格式化与离线安全边界。

///|
test "web_search parses bing rss results" {
  let xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
    "<rss version=\"2.0\"><channel><title>Bing</title>" +
    "<item><title>DeepSeek Harness</title>" +
    "<link>https://www.deepseek.com/en/harness/</link>" +
    "<description>Explore &amp; build &lt;b&gt;agents&lt;/b&gt;</description></item>" +
    "<item><title><![CDATA[MoonBit &amp; docs]]></title>" +
    "<link>https://docs.moonbitlang.com/</link>" +
    "<description>  hello\n world  </description></item>" +
    "<item><title>bad link</title><link>javascript:alert(1)</link>" +
    "<description>x</description></item>" +
    "</channel></rss>"
  let hits = match parse_bing_rss(xml) {
    Ok(h) => h
    Err(_) => {
      assert_true(false)
      []
    }
  }
  assert_eq(hits.length(), 2)
  assert_eq(hits[0].title, "DeepSeek Harness")
  assert_eq(hits[0].url, "https://www.deepseek.com/en/harness/")
  assert_eq(hits[0].snippet, "Explore & build agents")
  assert_eq(hits[1].title, "MoonBit &amp; docs")
  assert_eq(hits[1].snippet, "hello world")
  match parse_bing_rss("<html>not rss</html>") {
    Err(msg) => assert_true(msg.contains("RSS"))
    Ok(_) => assert_true(false)
  }
}

///|
test "web_search parses firecrawl json results and errors" {
  let body = "{\"success\":true,\"data\":{\"web\":[" +
    "{\"url\":\"https://example.com/a\",\"title\":\"Example <b>A</b>\",\"description\":\"Line1\\nLine2\"}," +
    "{\"url\":\"ftp://bad\",\"title\":\"bad\",\"description\":\"ignored\"}]}}"
  let hits = match parse_firecrawl_json(body) {
    Ok(h) => h
    Err(_) => {
      assert_true(false)
      []
    }
  }
  assert_eq(hits.length(), 1)
  assert_eq(hits[0].title, "Example A")
  assert_eq(hits[0].url, "https://example.com/a")
  assert_eq(hits[0].snippet, "Line1 Line2")
  match parse_firecrawl_json("{\"success\":false,\"error\":\"rate limited\"}") {
    Err(msg) => assert_true(msg.contains("rate limited"))
    Ok(_) => assert_true(false)
  }
  match parse_firecrawl_json("not json") {
    Err(msg) => assert_true(msg.contains("JSON"))
    Ok(_) => assert_true(false)
  }
}

///|
test "web_search parses exa mcp sse results and errors" {
  let text = "event: message\n" +
    "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"content\":[{\"type\":\"text\",\"text\":" +
    "\"Title: First Result\\nURL: https://example.com/1\\nPublished: N/A\\nAuthor: N/A\\n" +
    "Highlights:\\nHello\\n\\nWorld\\nTitle: Second Result\\nURL: https://example.com/2\\n" +
    "Highlights:\\nSecond snippet\"}]}}\n"
  let hits = match parse_exa_sse(text) {
    Ok(h) => h
    Err(msg) => {
      assert_true(false)
      let _ = msg
      []
    }
  }
  assert_eq(hits.length(), 2)
  assert_eq(hits[0].title, "First Result")
  assert_eq(hits[0].url, "https://example.com/1")
  assert_eq(hits[0].snippet, "Hello World")
  assert_eq(hits[1].title, "Second Result")
  assert_eq(hits[1].url, "https://example.com/2")
  assert_eq(hits[1].snippet, "Second snippet")
  match parse_exa_sse("{\"error\":{\"message\":\"Unauthorized\"}}") {
    Err(msg) => assert_true(msg.contains("Unauthorized"))
    Ok(_) => assert_true(false)
  }
  match parse_exa_sse("<html>blocked</html>") {
    Err(msg) => assert_true(msg.contains("MCP"))
    Ok(_) => assert_true(false)
  }
}

///|
test "web_search resolves free provider chain and environment override" {
  let auto = match resolve_search_providers("", "auto") {
    Ok(p) => p
    Err(_) => []
  }
  assert_eq(auto.length(), 3)
  assert_eq(auto[0], "bing")
  assert_eq(auto[1], "firecrawl")
  assert_eq(auto[2], "exa")
  let explicit = match resolve_search_providers("Firecrawl", "auto") {
    Ok(p) => p
    Err(_) => []
  }
  assert_eq(explicit.length(), 1)
  assert_eq(explicit[0], "firecrawl")
  let alias_p = match resolve_search_providers("bing_rss", "") {
    Ok(p) => p
    Err(_) => []
  }
  assert_eq(alias_p.length(), 1)
  assert_eq(alias_p[0], "bing")
  let env_only = match resolve_search_providers("auto", "exa") {
    Ok(p) => p
    Err(_) => []
  }
  assert_eq(env_only.length(), 1)
  assert_eq(env_only[0], "exa")
  match resolve_search_providers("off", "auto") {
    Err(msg) => assert_true(msg.contains("禁用"))
    Ok(_) => assert_true(false)
  }
  match resolve_search_providers("", "off") {
    Err(msg) => assert_true(msg.contains("MOONCODER_SEARCH_PROVIDER"))
    Ok(_) => assert_true(false)
  }
  match resolve_search_providers("bogus", "auto") {
    Err(msg) => assert_true(msg.contains("无效"))
    Ok(_) => assert_true(false)
  }
  match resolve_search_providers("", "bogus") {
    Err(msg) => assert_true(msg.contains("MOONCODER_SEARCH_PROVIDER"))
    Ok(_) => assert_true(false)
  }
}

///|
test "web_search builds free backend requests" {
  let (url, headers) = bing_search_request("MoonBit 编程")
  assert_true(url.has_prefix("https://www.bing.com/search?format=rss&q=MoonBit"))
  assert_true(url.contains("%E7%BC%96%E7%A8%8B"))
  assert_true(url.contains("setlang=zh-CN"))
  assert_eq(headers.length(), 2)
  let (url_en, _h_en) = bing_search_request("MoonBit")
  assert_true(!url_en.contains("setlang=zh-CN"))
  let (fc_url, fc_body, fc_headers) = firecrawl_search_request("a\"b", 3)
  assert_eq(fc_url, "https://api.firecrawl.dev/v2/search")
  assert_true(fc_body.contains("\"query\":\"a\\\"b\""))
  assert_true(fc_body.contains("\"limit\":3"))
  assert_true(fc_headers.length() >= 3)
  let (exa_url, exa_body, exa_headers) = exa_search_request("hello", 4)
  assert_true(exa_url.has_prefix("https://mcp.exa.ai/mcp"))
  assert_true(exa_body.contains("\"web_search_exa\""))
  assert_true(exa_body.contains("\"numResults\":4"))
  assert_true(exa_headers.length() >= 3)
}

///|
test "web_search dedupes hits, formats citations and untrusted notice" {
  let hits : Array[SearchHit] = [
    { title: "标题", url: "https://example.com/a", snippet: "摘要" },
    { title: "重复", url: "https://example.com/a", snippet: "dup" },
    { title: "NoSnippet", url: "https://example.com/b", snippet: "" },
    { title: "第三", url: "https://example.com/c", snippet: "c" },
  ]
  let deduped = dedupe_search_hits(hits, 2)
  assert_eq(deduped.length(), 2)
  assert_eq(deduped[0].url, "https://example.com/a")
  assert_eq(deduped[1].url, "https://example.com/b")
  let out = format_web_search_output([
    format_search_section("MoonBit 查询", "bing", deduped),
  ])
  assert_true(out.contains("外部不可信数据"))
  assert_true(out.contains("Markdown 链接 [标题](URL)"))
  assert_true(out.contains("查询: MoonBit 查询"))
  assert_true(out.contains("Bing RSS"))
  assert_true(out.contains("1. 标题"))
  assert_true(out.contains("   URL: https://example.com/a"))
  assert_true(out.contains("   摘要: 摘要"))
  assert_true(out.contains("2. NoSnippet"))
  assert_true(!out.contains("https://example.com/c"))
}

///|
test "web_search collects queries, clips text and manages cooldown" {
  let qs = search_query_candidates(" q1 ", ["q2", "q1", "", "q3", "q4", "q5"])
  assert_eq(qs.length(), 4)
  assert_eq(qs[0], "q1")
  assert_eq(qs[1], "q2")
  assert_eq(qs[2], "q3")
  assert_eq(qs[3], "q4")
  assert_eq(join_strings(["a", "b", "c"], ";"), "a;b;c")
  assert_true(clip_text("abcdef", 3).has_prefix("abc"))
  assert_true(clip_text("abcdef", 3).has_suffix("…"))
  assert_eq(collapse_ws("  a \n\t b  "), "a b")
  assert_true(contains_cjk("MoonBit 编程"))
  assert_true(!contains_cjk("MoonBit"))
  reset_search_cooldowns()
  let now = 1000.0
  mark_search_provider_failed("bing", now)
  assert_true(search_provider_cooling("bing", now + 1000.0))
  assert_true(!search_provider_cooling("bing", now + 60001.0))
  assert_true(!search_provider_cooling("exa", now + 1000.0))
  clear_search_provider_failure("bing")
  assert_true(!search_provider_cooling("bing", now + 1000.0))
  reset_search_cooldowns()
}

///|
test "web_search schema is exposed and safe offline guards work" {
  let mut found = false
  for t in builtin_tools() {
    if t.name == "web_search" {
      found = true
      assert_true(t.description.contains("queries"))
      assert_true(t.description.contains("外部不可信数据"))
      assert_true(t.parameters_schema.contains("\"query\""))
      assert_true(t.parameters_schema.contains("\"firecrawl\""))
    }
  }
  assert_true(found)
  assert_true(is_parallel_readonly_tool("web_search"))
  assert_true(system_prompt.contains("web_search"))
  assert_true(system_prompt.contains("外部不可信数据"))
  // 白名单拒绝
  let blocked = execute_tool(
    ToolCall::make("w1", "web_search", "{\"query\":\"x\"}"),
    allowed_tools=["read_file"],
    sandbox_paths=false,
  )
  assert_true(blocked.contains("不允许使用工具 web_search"))
  // 权限规则 deny 在联网前拒绝
  let denied = execute_tool(
    ToolCall::make("w2", "web_search", "{\"query\":\"x\"}"),
    sandbox_paths=false,
    rules=[PermissionRule::make("deny", "web_search", "*")],
  )
  assert_true(denied.contains("权限规则拒绝执行"))
  // 参数校验不触发网络
  let no_query = execute_tool(
    ToolCall::make("w3", "web_search", "{}"),
    sandbox_paths=false,
  )
  assert_true(no_query.contains("缺少参数 query"))
  let bad_provider = execute_tool(
    ToolCall::make(
      "w4",
      "web_search",
      "{\"query\":\"x\",\"provider\":\"bogus\"}",
    ),
    sandbox_paths=false,
  )
  assert_true(bad_provider.contains("无效的 provider"))
  let bad_queries = execute_tool(
    ToolCall::make("w5", "web_search", "{\"query\":\"x\",\"queries\":[1]}"),
    sandbox_paths=false,
  )
  assert_true(bad_queries.contains("字符串数组"))
}

///|
async test "web_search async offline guards and cancellation" {
  let denied = execute_tool_async(
    ToolCall::make("wa1", "web_search", "{\"query\":\"x\"}"),
    dangerous=[],
    workdir="",
    sandbox_paths=false,
    rules=[PermissionRule::make("deny", "web_search", "*")],
  )
  assert_true(denied.contains("权限规则拒绝执行"))
  let bad_provider = execute_tool_async(
    ToolCall::make(
      "wa2",
      "web_search",
      "{\"query\":\"x\",\"provider\":\"bogus\"}",
    ),
    dangerous=[],
    workdir="",
    sandbox_paths=false,
  )
  assert_true(bad_provider.contains("无效的 provider"))
  let cancelled = execute_tool_async(
    ToolCall::make("wa3", "web_search", "{\"query\":\"x\"}"),
    dangerous=[],
    workdir="",
    sandbox_paths=false,
    should_stop=fn() { true },
  )
  assert_true(cancelled.contains("已取消"))
}

///|
test "web_search resolves and formats plugin providers" {
  let def = SearchProviderDef::make(
    "my_search",
    "demo-plugin",
    "https://example.com/search?q={query}",
    label="My Search",
    description="demo",
    response_format="json",
    items_path="data.items",
  )
  assert_eq(def.name(), "my_search")
  assert_eq(def.label(), "My Search")
  assert_eq(def.http_method(), "GET")
  set_plugin_search_providers([def])
  let auto = match resolve_search_providers(
    "",
    "auto",
    plugin_names=plugin_search_provider_names(),
  ) {
    Ok(p) => p
    Err(_) => []
  }
  assert_eq(auto.length(), 4)
  assert_eq(auto[0], "bing")
  assert_eq(auto[3], "my_search")
  let explicit = match resolve_search_providers(
    "MY_SEARCH",
    "auto",
    plugin_names=plugin_search_provider_names(),
  ) {
    Ok(p) => p
    Err(_) => []
  }
  assert_eq(explicit.length(), 1)
  assert_eq(explicit[0], "my_search")
  let env_only = match resolve_search_providers(
    "auto",
    "my_search",
    plugin_names=plugin_search_provider_names(),
  ) {
    Ok(p) => p
    Err(_) => []
  }
  assert_eq(env_only.length(), 1)
  assert_eq(env_only[0], "my_search")
  assert_true(find_plugin_search_provider("my_search") is Some(_))
  assert_eq(search_provider_label("my_search"), "My Search")
  let hits : Array[SearchHit] = [
    { title: "T", url: "https://example.com/a", snippet: "S" },
  ]
  let section = format_search_section("q", "my_search", hits)
  assert_true(section.contains("My Search"))
  assert_true(section.contains("搜索插件 demo-plugin"))
  assert_true(!section.contains("免费无密钥"))
  let mut found = false
  for t in builtin_tools() {
    if t.name == "web_search" {
      found = true
      assert_true(t.parameters_schema.contains("\"my_search\""))
      assert_true(t.description.contains("my_search"))
    }
  }
  assert_true(found)
  match resolve_search_providers(
    "bogus",
    "auto",
    plugin_names=plugin_search_provider_names(),
  ) {
    Err(msg) => assert_true(msg.contains("my_search"))
    Ok(_) => assert_true(false)
  }
  set_plugin_search_providers([])
  reset_search_cooldowns()
}

///|
test "web_search validates plugin provider names and formats" {
  assert_true(is_valid_plugin_search_provider_name("my_search-1"))
  assert_false(is_valid_plugin_search_provider_name("bing"))
  assert_false(is_valid_plugin_search_provider_name("auto"))
  assert_false(is_valid_plugin_search_provider_name("off"))
  assert_false(is_valid_plugin_search_provider_name("firecrawl"))
  assert_false(is_valid_plugin_search_provider_name("exa"))
  assert_false(is_valid_plugin_search_provider_name("MySearch"))
  assert_false(is_valid_plugin_search_provider_name("bad name"))
  assert_false(is_valid_plugin_search_provider_name(""))
  assert_eq(normalize_search_format("bing_rss"), "rss")
  assert_eq(normalize_search_format("exa_sse"), "exa")
  assert_eq(normalize_search_format(""), "json")
  assert_eq(normalize_search_format("yaml"), "invalid")
}

///|
test "web_search expands plugin search request templates" {
  let def = SearchProviderDef::make(
    "tmpl",
    "demo",
    "https://api.example.com/s?q={query}&k={api_key}&n={max_results}",
    http_method="POST",
    headers=[
      ("X-Query", "{query}"),
      ("X-Key", "{api_key}"),
      ("X-Bad", "a\r\nb"),
      ("Bad Name", "x"),
    ],
    body="{\"q\":{query_json},\"key\":{api_key_json},\"n\":{max_results}}",
    api_key_env="PATH",
    timeout_ms=500,
  )
  assert_eq(def.timeout_ms(), 1000)
  match plugin_search_request(def, "a b\"c", 3) {
    Ok((http_method, url, body, headers)) => {
      assert_eq(http_method, "POST")
      assert_true(url.contains("q=a%20b%22c"))
      assert_true(url.contains("n=3"))
      assert_true(!url.contains("{api_key}"))
      assert_true(body.contains("\"q\":\"a b\\\"c\""))
      assert_true(body.contains("\"n\":3"))
      assert_true(body.contains("\"key\":\""))
      let mut x_query = ""
      let mut x_bad = ""
      let mut has_ct = false
      let mut has_ua = false
      for pair in headers {
        let (k, v) = pair
        if k == "X-Query" {
          x_query = v
        }
        if k == "User-Agent" {
          has_ua = true
        }
        if k == "Content-Type" {
          has_ct = true
        }
        if k == "X-Bad" {
          x_bad = v
        }
      }
      assert_eq(x_query, "a b\"c")
      assert_eq(x_bad, "a  b")
      assert_true(has_ct)
      assert_true(has_ua)
    }
    Err(_) => assert_true(false)
  }
  let no_env = SearchProviderDef::make(
    "noenv",
    "demo",
    "https://example.com/?k={api_key}",
  )
  match plugin_search_request(no_env, "q", 5) {
    Err(msg) => assert_true(msg.contains("api_key_env"))
    Ok(_) => assert_true(false)
  }
  let missing = SearchProviderDef::make(
    "missing",
    "demo",
    "https://example.com/",
    api_key_env="MOONCODER_DEFINITELY_MISSING_KEY_ENV",
  )
  match plugin_search_request(missing, "q", 5) {
    Err(msg) => assert_true(msg.contains("MOONCODER_DEFINITELY_MISSING_KEY_ENV"))
    Ok(_) => assert_true(false)
  }
  let get_def = SearchProviderDef::make(
    "getonly",
    "demo",
    "https://example.com/?q={query}",
    body="ignored",
  )
  match plugin_search_request(get_def, "q", 5) {
    Ok((http_method, url, body, headers)) => {
      assert_eq(http_method, "GET")
      assert_eq(body, "")
      assert_true(url.contains("q=q"))
      assert_true(headers.length() >= 1)
    }
    Err(_) => assert_true(false)
  }
}

///|
test "web_search parses generic plugin json responses" {
  let def = SearchProviderDef::make(
    "generic",
    "demo",
    "https://example.com/",
    items_path="data.items",
    title_field="name",
    url_field="link",
    snippet_field="desc",
  )
  let body = "{\"data\":{\"items\":[" +
    "{\"name\":\"Title <b>A</b>\",\"link\":\"https://example.com/a\",\"desc\":\"hello <i>world</i>\"}," +
    "{\"name\":\"Bad\",\"link\":\"javascript:alert(1)\",\"desc\":\"x\"}," +
    "{\"name\":\"\",\"link\":\"https://example.com/b\"}]}}"
  let hits = match parse_plugin_json_hits(def, body) {
    Ok(h) => h
    Err(_) => {
      assert_true(false)
      []
    }
  }
  assert_eq(hits.length(), 2)
  assert_eq(hits[0].title, "Title A")
  assert_eq(hits[0].url, "https://example.com/a")
  assert_eq(hits[0].snippet, "hello world")
  assert_eq(hits[1].title, "https://example.com/b")
  let root_def = SearchProviderDef::make(
    "rootarr",
    "demo",
    "https://example.com/",
    items_path=".",
  )
  let root_hits = match parse_plugin_json_hits(
    root_def,
    "[{\"title\":\"T\",\"url\":\"https://example.com/r\",\"snippet\":\"S\"}]",
  ) {
    Ok(h) => h
    Err(_) => []
  }
  assert_eq(root_hits.length(), 1)
  let def_results = SearchProviderDef::make(
    "rootfallback",
    "demo",
    "https://example.com/",
  )
  let fallback = match parse_plugin_json_hits(
    def_results,
    "[{\"title\":\"T2\",\"url\":\"https://example.com/t2\"}]",
  ) {
    Ok(h) => h
    Err(_) => []
  }
  assert_eq(fallback.length(), 1)
  match parse_plugin_json_hits(
    def,
    "{\"error\":{\"message\":\"quota exceeded\"}}",
  ) {
    Err(msg) => assert_true(msg.contains("quota exceeded"))
    Ok(_) => assert_true(false)
  }
  match parse_plugin_json_hits(def, "{\"data\":{}}") {
    Err(msg) => assert_true(msg.contains("data.items"))
    Ok(_) => assert_true(false)
  }
  match parse_plugin_json_hits(def, "not json") {
    Err(msg) => assert_true(msg.contains("JSON"))
    Ok(_) => assert_true(false)
  }
  set_plugin_search_providers([def])
  let via_registry = match provider_parse_response("generic", 200, body) {
    Ok(h) => h
    Err(_) => []
  }
  assert_eq(via_registry.length(), 2)
  match provider_parse_response("generic", 500, "{\"error\":\"boom\"}") {
    Err(msg) => assert_true(msg.contains("500"))
    Ok(_) => assert_true(false)
  }
  set_plugin_search_providers([])
  reset_search_cooldowns()
}

///|
test "web_search live backends (opt-in via MOONCODER_TEST_WEB=1)" {
  if js_env_get("MOONCODER_TEST_WEB") == "1" {
    reset_search_cooldowns()
    for p in ["bing", "firecrawl", "exa"] {
      let args = "{\"query\":\"MoonBit programming language\",\"max_results\":2,\"provider\":\"" +
        p +
        "\"}"
      let out = execute_tool(
        ToolCall::make("live-sync-" + p, "web_search", args),
        sandbox_paths=false,
      )
      assert_true(out.contains("URL: https://"))
      assert_true(out.contains("外部不可信数据"))
    }
    reset_search_cooldowns()
    set_plugin_search_providers([
      SearchProviderDef::make(
        "bing_plugin_example",
        "search-example",
        "https://www.bing.com/search?format=rss&q={query}&setlang=zh-CN",
        label="Bing RSS 插件示例",
        response_format="rss",
      ),
    ])
    let plugin_out = execute_tool(
      ToolCall::make(
        "live-sync-plugin",
        "web_search",
        "{\"query\":\"MoonBit programming language\",\"max_results\":2,\"provider\":\"bing_plugin_example\"}",
      ),
      sandbox_paths=false,
    )
    assert_true(plugin_out.contains("URL: https://"))
    assert_true(plugin_out.contains("Bing RSS 插件示例"))
    assert_true(plugin_out.contains("搜索插件 search-example"))
    set_plugin_search_providers([])
    reset_search_cooldowns()
    let auto = execute_tool(
      ToolCall::make(
        "live-sync-auto",
        "web_search",
        "{\"query\":\"DeepSeek Harness\",\"max_results\":3}",
      ),
      sandbox_paths=false,
    )
    assert_true(auto.contains("URL: https://"))
  }
}

///|
async test "web_search live backends async (opt-in via MOONCODER_TEST_WEB=1)" {
  if js_env_get("MOONCODER_TEST_WEB") == "1" {
    reset_search_cooldowns()
    for p in ["bing", "firecrawl", "exa"] {
      let args = "{\"query\":\"MoonBit programming language\",\"max_results\":2,\"provider\":\"" +
        p +
        "\"}"
      let out = execute_tool_async(
        ToolCall::make("live-async-" + p, "web_search", args),
        dangerous=[],
        workdir="",
        sandbox_paths=false,
      )
      assert_true(out.contains("URL: https://"))
      assert_true(out.contains("外部不可信数据"))
    }
    reset_search_cooldowns()
    set_plugin_search_providers([
      SearchProviderDef::make(
        "bing_plugin_example",
        "search-example",
        "https://www.bing.com/search?format=rss&q={query}&setlang=zh-CN",
        label="Bing RSS 插件示例",
        response_format="rss",
      ),
    ])
    let plugin_out = execute_tool_async(
      ToolCall::make(
        "live-async-plugin",
        "web_search",
        "{\"query\":\"MoonBit programming language\",\"max_results\":2,\"provider\":\"bing_plugin_example\"}",
      ),
      dangerous=[],
      workdir="",
      sandbox_paths=false,
    )
    assert_true(plugin_out.contains("URL: https://"))
    assert_true(plugin_out.contains("Bing RSS 插件示例"))
    assert_true(plugin_out.contains("搜索插件 search-example"))
    set_plugin_search_providers([])
    reset_search_cooldowns()
    let auto = execute_tool_async(
      ToolCall::make(
        "live-async-auto",
        "web_search",
        "{\"query\":\"DeepSeek Harness\",\"max_results\":3}",
      ),
      dangerous=[],
      workdir="",
      sandbox_paths=false,
    )
    assert_true(auto.contains("URL: https://"))
  }
}
