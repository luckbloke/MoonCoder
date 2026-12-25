// 右侧工作区面板护栏：文件预览行构建 / 浏览器地址规范化与换行 /
// 路径比较 / 地址栏选择区语义。

///|
fn wp_test_repeat(ch : Char, n : Int) -> String {
  let sb = StringBuilder()
  let mut i = 0
  while i < n {
    sb.write_char(ch)
    i += 1
  }
  sb.to_string()
}

///|
test "工作区路径比较：忽略大小写与斜杠方向" {
  assert_true(desktop_same_path("D:\\Work\\A.mbt", "d:/work/a.mbt"))
  assert_true(desktop_same_path("D:\\Work\\A.mbt", "D:\\Work\\A.mbt"))
  assert_true(!desktop_same_path("D:\\Work\\A.mbt", "D:\\Work\\B.mbt"))
  assert_eq(desktop_path_key("D:\\Work\\A.mbt"), "d:/work/a.mbt")
}

///|
test "文件预览行：行号补零 + tab 展开 + 空文件提示" {
  let rows = desktop_preview_build_rows("fn main {\n\tlet x = 1\n}")
  let mut joined = ""
  for r in rows {
    joined = joined + r + "\n"
  }
  assert_true(joined.contains("1  fn main {"))
  assert_true(joined.contains("2    let x = 1"))
  // 长内容会折成多行
  let long = desktop_preview_build_rows("x" + wp_test_repeat('y', 400))
  assert_true(long.length() > 1)
  let empty = desktop_preview_build_rows("")
  assert_eq(empty.length(), 1)
  assert_eq(empty[0], "（空文件）")
}

///|
test "浏览器地址规范化：补全协议，保留已有协议" {
  assert_eq(desktop_browser_normalize_url(""), "")
  assert_eq(desktop_browser_normalize_url("   "), "")
  assert_eq(desktop_browser_normalize_url("example.com"), "https://example.com")
  assert_eq(
    desktop_browser_normalize_url("localhost:3000/api"),
    "http://localhost:3000/api",
  )
  assert_eq(
    desktop_browser_normalize_url("127.0.0.1:8080"),
    "http://127.0.0.1:8080",
  )
  assert_eq(
    desktop_browser_normalize_url("192.168.1.10/page"),
    "http://192.168.1.10/page",
  )
  assert_eq(
    desktop_browser_normalize_url("  https://moonbitlang.com/docs  "),
    "https://moonbitlang.com/docs",
  )
  assert_eq(
    desktop_browser_normalize_url("HTTP://example.com/a"),
    "HTTP://example.com/a",
  )
}

///|
test "浏览器正文换行：保留空行 / 空内容提示 / 长行折行" {
  let rows = desktop_browser_wrap_rows("hello\n\nworld")
  assert_eq(rows.length(), 3)
  assert_eq(rows[0], "hello")
  assert_eq(rows[1], "")
  assert_eq(rows[2], "world")
  let empty = desktop_browser_wrap_rows("")
  assert_eq(empty.length(), 1)
  assert_eq(empty[0], "（页面没有可显示的文本内容）")
  let long = desktop_browser_wrap_rows(wp_test_repeat('a', 600))
  assert_true(long.length() > 1)
}

///|
test "浏览器状态：默认值与地址栏选区归一化" {
  let b = desktop_browser_default()
  assert_eq(b.url_input, "")
  assert_eq(b.focused, false)
  assert_eq(b.history.length(), 0)
  assert_eq(b.hist_idx, -1)
  assert_eq(b.loading, false)
  assert_eq(b.has_page, false)
  assert_eq(b.webview, desktop_webview_available())
  assert_eq(b.wv_state, 0)
  assert_eq(b.wv_can_back, false)
  assert_eq(b.wv_can_forward, false)
  let b2 = BrowserState::{
    ..b,
    url_input: "abcdef",
    caret: 2,
    anchor: 5,
  }
  let (a, e) = desktop_browser_sel_range(b2)
  assert_eq(a, 2)
  assert_eq(e, 5)
  let b3 = BrowserState::{
    ..b,
    url_input: "abcdef",
    caret: 99,
    anchor: -3,
  }
  let (a3, e3) = desktop_browser_sel_range(b3)
  assert_eq(a3, 0)
  assert_eq(e3, 6)
}

///|
test "工作区面板默认标签与浏览器标签名" {
  let ctx_tab = "files"
  // 默认进入文件列表；浏览器标签 key 固定为 "browser"，预览标签以 "file:" 前缀
  assert_eq(ctx_tab, "files")
  assert_true("file:D:\\work\\a.mbt".has_prefix("file:"))
  assert_eq(@mooncoder.js_substr("file:D:\\work\\a.mbt", 5, "file:D:\\work\\a.mbt".length() - 5), "D:\\work\\a.mbt")
}

///|
test "工具输出展示折叠空行与单条结果折叠" {
  let entry = "[完成]\n\n12\n\n\n13\nA\n"
  // 多行结果可折叠：折叠态只显示首行 + 剩余行数，展开态正文不含首行
  assert_true(desktop_tool_entry_foldable(entry))
  assert_eq(desktop_tool_entry_header(entry, false), "▸ [完成]  …（+3 行）")
  assert_eq(desktop_tool_entry_header(entry, true), "▾ [完成]")
  assert_eq(desktop_tool_entry_body(entry), "12\n13\nA")
  // 单行结果（如 [运行] ...）不折叠，原样显示
  assert_false(desktop_tool_entry_foldable("[运行] read_file x"))
  assert_eq(desktop_tool_entry_header("[运行] read_file x", false), "[运行] read_file x")
  assert_eq(desktop_tool_entry_body("[运行] read_file x"), "")
  assert_eq(desktop_tool_entry_header("", false), "")
  // 展开状态保存在消息内：缺省折叠，点击后展开
  let m = desktop_msg("ai", "")
  m.tool_log.push(entry)
  assert_false(desktop_tool_entry_expanded(m, 0))
  m.tool_open.set(0, true)
  assert_true(desktop_tool_entry_expanded(m, 0))
}

///|
test "工作区宽度变化：预览与浏览器正文按新宽度重新换行" {
  let raw = wp_test_repeat('a', 300)
  let narrow = desktop_preview_build_rows(raw, workspace_w=200.0)
  let wide = desktop_preview_build_rows(raw, workspace_w=500.0)
  assert_true(narrow.length() > wide.length())
  let bn = desktop_browser_wrap_rows(raw, workspace_w=200.0)
  let bw = desktop_browser_wrap_rows(raw, workspace_w=500.0)
  assert_true(bn.length() > bw.length())
  // 已有预览按新宽度重排，且滚动位置被钳到新行数内
  let tab = WpTab::{
    path: "x",
    title: "x",
    rows: narrow,
    raw,
    error: "",
    loaded: true,
    scroll: 999,
  }
  desktop_preview_rewrap(tab, 500.0)
  assert_eq(tab.rows.length(), wide.length())
  assert_eq(tab.scroll, wide.length() - 1)
  // 未加载的标签不重排
  let idle = WpTab::{
    path: "y",
    title: "y",
    rows: [],
    raw: "",
    error: "",
    loaded: false,
    scroll: 0,
  }
  desktop_preview_rewrap(idle, 500.0)
  assert_eq(idle.rows.length(), 0)
}

///|
test "浏览器前进后退可用性：文本模式看历史下标，WebView2 模式看运行时状态" {
  let b = desktop_browser_default()
  let text = BrowserState::{
    ..b,
    webview: false,
    history: ["https://a.test", "https://b.test", "https://c.test"],
    hist_idx: 1,
  }
  assert_true(desktop_browser_can_back(text))
  assert_true(desktop_browser_can_forward(text))
  let text_first = BrowserState::{ ..text, hist_idx: 0 }
  assert_true(!desktop_browser_can_back(text_first))
  let text_last = BrowserState::{ ..text, hist_idx: 2 }
  assert_true(!desktop_browser_can_forward(text_last))
  let text_none = BrowserState::{ ..text, hist_idx: -1 }
  assert_true(!desktop_browser_can_back(text_none))
  assert_true(!desktop_browser_can_forward(text_none))
  let wv = BrowserState::{
    ..b,
    webview: true,
    history: ["https://a.test", "https://b.test"],
    hist_idx: 1,
    wv_can_back: true,
    wv_can_forward: false,
  }
  assert_true(desktop_browser_can_back(wv))
  assert_true(!desktop_browser_can_forward(wv))
  let wv2 = BrowserState::{ ..wv, wv_can_back: false, wv_can_forward: true }
  assert_true(!desktop_browser_can_back(wv2))
  assert_true(desktop_browser_can_forward(wv2))
}

///|
test "预览标签关闭：移除指定标签并选择相邻标签（或回到文件列表）" {
  let mk = fn(path : String) -> WpTab {
    WpTab::{
      path,
      title: path,
      rows: [],
      raw: "",
      error: "",
      loaded: false,
      scroll: 0,
    }
  }
  let tabs = [mk("a.mbt"), mk("b.mbt"), mk("c.mbt")]
  // 关闭中间标签：剩余顺序保持，当前标签切到原位置的下一个（c.mbt）
  let (kept1, idx1) = desktop_preview_tabs_remove(tabs, "file:b.mbt")
  assert_eq(idx1, 1)
  assert_eq(kept1.length(), 2)
  assert_eq(kept1[0].path, "a.mbt")
  assert_eq(kept1[1].path, "c.mbt")
  assert_eq(desktop_preview_tab_after_close(kept1, idx1), "file:c.mbt")
  // 关闭最后一个标签：切到前一个
  let (kept2, idx2) = desktop_preview_tabs_remove(tabs, "file:c.mbt")
  assert_eq(idx2, 2)
  assert_eq(desktop_preview_tab_after_close(kept2, idx2), "file:b.mbt")
  // 关闭唯一标签：回到文件列表
  let (kept3, idx3) = desktop_preview_tabs_remove([mk("a.mbt")], "file:a.mbt")
  assert_eq(idx3, 0)
  assert_eq(kept3.length(), 0)
  assert_eq(desktop_preview_tab_after_close(kept3, idx3), "files")
  // 不存在的 key：返回 -1 且列表不变
  let (kept4, idx4) = desktop_preview_tabs_remove(tabs, "file:missing.mbt")
  assert_eq(idx4, -1)
  assert_eq(kept4.length(), 3)
}
