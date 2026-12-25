// web_fetch 白盒测试：HTML 提取、实体解码、URL 校验（SSRF/字符集）与离线安全边界。

///|
fn wf_rejected(url : String) -> Bool {
  match web_fetch_url_problem(url) {
    Some(_) => true
    None => false
  }
}

///|
test "web_fetch extracts title and cleans html to text" {
  let html = "<html><head><title>测试 &amp; 标题</title><style>.x{color:red}</style><script>var a = 1 < 2;</script></head><body><!-- hidden comment --><h1>今日热榜</h1><p>第一条&nbsp;内容 &lt;news&gt; &#39;引号&#39; &#x4E2D;</p><div>第二段<br/>换行</div><noscript>请开启JS</noscript></body></html>"
  let (title, text) = web_fetch_extract_page(html, 4000)
  assert_eq(title, "测试 & 标题")
  assert_true(!text.contains("var a"))
  assert_true(!text.contains("color:red"))
  assert_true(!text.contains("hidden comment"))
  assert_true(!text.contains("请开启JS"))
  assert_true(text.contains("今日热榜"))
  assert_true(text.contains("第一条 内容 <news> '引号' 中"))
  assert_true(text.contains("第二段"))
  assert_true(text.contains("换行"))
}

///|
test "web_fetch skips hidden elements and collapses blank lines" {
  let html = "<html><head><title>正文页</title></head><body><section aria-hidden=\"true\"><table><tr><th>A</th><th>B</th></tr><tr><td>12</td><td>13</td></tr></table></section><div aria-hidden=\"true\">隐藏内容</div><div style=\"display: none\">也不可见</div><div style=\"display:none\"><span>嵌套隐藏</span></div><p>可见正文</p><div class=\"hidden-like\">类名不是隐藏</div><div hidden>动态正文</div></body></html>"
  let (title, text) = web_fetch_extract_page(html, 4000)
  assert_eq(title, "正文页")
  assert_true(!text.contains("隐藏内容"))
  assert_true(!text.contains("也不可见"))
  assert_true(!text.contains("嵌套隐藏"))
  assert_true(!text.contains("\n12\n"))
  assert_true(text.contains("可见正文"))
  assert_true(text.contains("类名不是隐藏"))
  assert_true(text.contains("动态正文"))
  assert_true(!text.contains("\n\n"))
  // 关闭标签不产生空行
  let compact = web_fetch_extract_page(
    "<body><table><tr><th>A</th><th>B</th></tr></table><p>X</p><p>Y</p></body>",
    4000,
  )
  assert_eq(compact.1, "A\nB\nX\nY")
}

///|
test "web_fetch clips long text and decodes entities" {
  let mut body = ""
  for _i in 0..<300 {
    body = body + "字"
  }
  let (_, clipped) = web_fetch_extract_page("<p>" + body + "</p>", 50)
  assert_true(clipped.contains("…"))
  assert_true(!clipped.contains(body))
  let decoded = web_fetch_decode_entities(
    "a &amp; b &lt;c&gt; &#65; &#x42; &unknown; &nbsp;x",
  )
  assert_eq(decoded, "a & b <c> A B &unknown;  x")
  // 非法数字实体保留原样
  assert_eq(web_fetch_decode_entities("&#0; &#x110000;"), "&#0; &#x110000;")
}

///|
test "web_fetch validates urls and blocks private hosts" {
  // 允许公网 http/https
  assert_true(!wf_rejected("https://example.com/news"))
  assert_true(!wf_rejected("http://8.8.8.8/path?q=1&b=2#frag"))
  assert_true(!wf_rejected("https://news.qq.com/a/20261223/index.shtml"))
  // scheme/格式
  assert_true(wf_rejected(""))
  assert_true(wf_rejected("   "))
  assert_true(wf_rejected("ftp://example.com/x"))
  assert_true(wf_rejected("file:///etc/passwd"))
  assert_true(wf_rejected("https://example.com/a b"))
  assert_true(wf_rejected("https://example.com/\"x\""))
  assert_true(wf_rejected("https://example.com/a`b"))
  assert_true(wf_rejected("https://example.com/$x"))
  assert_true(wf_rejected("https://example.com/a\\b"))
  assert_true(wf_rejected("https://example.com/中文"))
  // 本机/内网/保留地址
  assert_true(wf_rejected("http://localhost:8080/"))
  assert_true(wf_rejected("http://127.0.0.1/"))
  assert_true(wf_rejected("http://0.0.0.0/"))
  assert_true(wf_rejected("http://10.0.0.1/"))
  assert_true(wf_rejected("http://172.16.0.1/"))
  assert_true(wf_rejected("http://192.168.1.1/"))
  assert_true(wf_rejected("http://169.254.169.254/latest/meta-data/"))
  assert_true(wf_rejected("http://[::1]/"))
  assert_true(wf_rejected("http://[fe80::1]/"))
  assert_true(wf_rejected("http://2130706433/"))
  assert_true(wf_rejected("http://127.1/"))
  assert_true(wf_rejected("http://foo.local/"))
  assert_true(wf_rejected("http://intranet/"))
}

///|
test "web_fetch formats errors and page output" {
  let http404 = web_fetch_format_result(
    "https://example.com/x",
    404,
    "not found",
    4000,
  )
  assert_true(http404.contains("HTTP 404"))
  let net_err = web_fetch_format_result("https://example.com/x", 0, "timeout", 4000)
  assert_true(net_err.contains("网络错误"))
  let pdf = web_fetch_format_result("https://example.com/a.pdf", 200, "%PDF-1.4", 4000)
  assert_true(pdf.contains("二进制"))
  let page = web_fetch_format_result(
    "https://example.com/x",
    200,
    "<html><title>标题</title><body><p>正文内容</p></body></html>",
    4000,
  )
  assert_true(page.contains("网页内容"))
  assert_true(page.contains("外部不可信数据"))
  assert_true(page.contains("URL: https://example.com/x"))
  assert_true(page.contains("标题: 标题"))
  assert_true(page.contains("正文内容"))
}

///|
test "web_fetch schema is exposed and offline guards work" {
  let mut found = false
  for t in builtin_tools() {
    if t.name == "web_fetch" {
      found = true
      assert_true(t.description.contains("外部不可信数据"))
      assert_true(t.parameters_schema.contains("\"url\""))
      assert_true(t.parameters_schema.contains("max_chars"))
    }
  }
  assert_true(found)
  assert_true(is_parallel_readonly_tool("web_fetch"))
  assert_true(system_prompt.contains("web_fetch"))
  // 白名单拒绝
  let blocked = execute_tool(
    ToolCall::make("wf1", "web_fetch", "{\"url\":\"https://example.com/\"}"),
    allowed_tools=["read_file"],
    sandbox_paths=false,
  )
  assert_true(blocked.contains("不允许使用工具 web_fetch"))
  // 权限规则 deny 在联网前拒绝
  let denied = execute_tool(
    ToolCall::make("wf2", "web_fetch", "{\"url\":\"https://example.com/\"}"),
    sandbox_paths=false,
    rules=[PermissionRule::make("deny", "web_fetch", "*")],
  )
  assert_true(denied.contains("权限规则拒绝执行"))
  // 参数与 URL 校验不触发网络
  let no_url = execute_tool(
    ToolCall::make("wf3", "web_fetch", "{}"),
    sandbox_paths=false,
  )
  assert_true(no_url.contains("缺少参数 url"))
  let bad_scheme = execute_tool(
    ToolCall::make("wf4", "web_fetch", "{\"url\":\"ftp://example.com/x\"}"),
    sandbox_paths=false,
  )
  assert_true(bad_scheme.contains("只支持 http/https URL"))
  let private_host = execute_tool(
    ToolCall::make("wf5", "web_fetch", "{\"url\":\"http://127.0.0.1:8080/\"}"),
    sandbox_paths=false,
  )
  assert_true(private_host.contains("拒绝抓取本机或内网地址"))
}

///|
async test "web_fetch async offline guards and cancellation" {
  let denied = execute_tool_async(
    ToolCall::make("wfa1", "web_fetch", "{\"url\":\"https://example.com/\"}"),
    dangerous=[],
    workdir="",
    sandbox_paths=false,
    rules=[PermissionRule::make("deny", "web_fetch", "*")],
  )
  assert_true(denied.contains("权限规则拒绝执行"))
  let no_url = execute_tool_async(
    ToolCall::make("wfa2", "web_fetch", "{}"),
    dangerous=[],
    workdir="",
    sandbox_paths=false,
  )
  assert_true(no_url.contains("缺少参数 url"))
  let private_host = execute_tool_async(
    ToolCall::make("wfa3", "web_fetch", "{\"url\":\"http://10.0.0.1/\"}"),
    dangerous=[],
    workdir="",
    sandbox_paths=false,
  )
  assert_true(private_host.contains("拒绝抓取本机或内网地址"))
}
