// 右侧工作区面板：标签页（浏览器 / 文件预览 / 文件列表）、内置文本浏览器与文件预览。
//
// 所有状态都挂在 DesktopCtx 上；异步抓取用请求 id 丢弃过期结果，
// 文件预览在打开/刷新/被会话内工具修改时重新读取并预换行。

///|
/// 打开的文件预览标签页。
priv struct WpTab {
  path : String // 绝对路径
  title : String // 标签标题（文件名）
  mut rows : Array[String] // 预换行后的显示行（含行号前缀）
  mut raw : String // 最近一次读取到的原始文本
  mut error : String // 读取失败信息（空 = 正常）
  mut loaded : Bool
  mut scroll : Int // 顶部跳过的行数
}

///|
/// 内置文本浏览器状态。
priv struct BrowserState {
  mut url_input : String // 地址栏文本（可编辑）
  mut caret : Int
  mut anchor : Int
  mut focused : Bool
  mut history : Array[String] // 访问历史
  mut hist_idx : Int // 当前历史下标（-1 = 无）
  mut current_url : String // 当前页面 URL（重定向后的最终地址）
  mut title : String
  mut raw_text : String // 最近一次抓取到的正文（面板宽度变化时据此重新换行）
  mut rows : Array[String] // 预换行后的正文行
  mut loading : Bool
  mut error : String
  mut scroll : Int
  mut req_id : Int // 最新请求序号：异步结果返回时不一致就丢弃
  mut has_page : Bool
  mut webview : Bool // 是否使用内嵌 WebView2 渲染（否则为文本提取模式）
  mut wv_state : Int // WebView2 生命周期：0 未创建 / 1 创建中 / 2 就绪 / 3 失败
  mut wv_can_back : Bool
  mut wv_can_forward : Bool
}

///|
fn desktop_browser_default() -> BrowserState {
  BrowserState::{
    url_input: "",
    caret: 0,
    anchor: 0,
    focused: false,
    history: [],
    hist_idx: -1,
    current_url: "",
    title: "",
    raw_text: "",
    rows: [],
    loading: false,
    error: "",
    scroll: 0,
    req_id: 0,
    has_page: false,
    webview: desktop_webview_available(),
    wv_state: 0,
    wv_can_back: false,
    wv_can_forward: false,
  }
}

///|
fn desktop_path_key(p : String) -> String {
  desktop_ascii_lower(p.replace_all(old="\\", new="/").trim().to_owned())
}

///|
fn desktop_same_path(a : String, b : String) -> Bool {
  desktop_path_key(a) == desktop_path_key(b)
}

///|
/// 当前窗口下工作区宽度（已按最小/最大可用宽度收敛；面板关闭时也返回请求宽度，
/// 供预览/浏览器按当前宽度预换行）。
fn desktop_workspace_requested_width(ctx : DesktopCtx) -> Double {
  desktop_workspace_width_resolve(
    ctx.state.val.width,
    ctx.sidebar_open.val,
    ctx.workspace_w.val,
  )
}

///|
/// 布局使用的工作区宽度：面板关闭时为 0。
fn desktop_workspace_layout_width(ctx : DesktopCtx) -> Double {
  if ctx.workspace_open.val {
    desktop_workspace_requested_width(ctx)
  } else {
    0.0
  }
}

///|
/// 工作区内容换行宽度（面板宽度减去左右留白）。
fn desktop_workspace_content_width(workspace_w : Double) -> Double {
  (workspace_w - 24.0).clamp(min=20.0, max=100000.0)
}

///|
/// 文件预览行：按工作区内容宽度预换行，带行号前缀与 tab 展开。
fn desktop_preview_build_rows(
  raw : String,
  workspace_w~ : Double = WORKSPACE_W,
) -> Array[String] {
  let rows : Array[String] = []
  if raw == "" {
    rows.push("（空文件）")
    return rows
  }
  let width = desktop_workspace_content_width(workspace_w)
  let lines = desktop_split_lines(raw)
  let max_file_lines = 4000
  let mut n = 0
  for line in lines {
    if n >= max_file_lines {
      rows.push("…（文件过长，仅预览前 \{max_file_lines} 行）")
      break
    }
    let no = (n + 1).to_string()
    let mut num = no
    while num.length() < 4 {
      num = " " + num
    }
    let expanded = line.replace_all(old="\t", new="  ")
    let wrapped = desktop_wrap_width(num + "  " + expanded, width, 11.0)
    for w in wrapped {
      rows.push(w)
    }
    n += 1
  }
  if rows.length() == 0 {
    rows.push("（空文件）")
  }
  rows
}

///|
fn desktop_preview_clamp_scroll(tab : WpTab) -> Unit {
  let max_scroll = (tab.rows.length() - 1).clamp(min=0, max=100000)
  if tab.scroll > max_scroll {
    tab.scroll = max_scroll
  }
  if tab.scroll < 0 {
    tab.scroll = 0
  }
}

///|
/// 按新宽度重排已有文件预览（不重新读盘）。
fn desktop_preview_rewrap(tab : WpTab, workspace_w : Double) -> Unit {
  if !tab.loaded {
    return
  }
  if tab.error != "" {
    // 过大文件的行是一个固定提示；读盘错误按新宽度重排错误文本。
    if !tab.error.has_prefix("文件过大") {
      tab.rows = desktop_wrap_width(
        "无法读取文件：" + tab.error,
        desktop_workspace_content_width(workspace_w),
        11.0,
      )
    }
  } else {
    tab.rows = desktop_preview_build_rows(tab.raw, workspace_w=workspace_w)
  }
  desktop_preview_clamp_scroll(tab)
}

///|
fn desktop_preview_load(tab : WpTab, workspace_w~ : Double = WORKSPACE_W) -> Unit {
  let size = @mooncoder.js_path_size(tab.path)
  if size > 2_000_000 {
    tab.raw = ""
    tab.error = "文件过大（\{size} 字节），无法在面板内预览"
    tab.rows = ["（文件过大，无法预览：\{size} 字节）"]
    tab.loaded = true
    return
  }
  let raw = @mooncoder.js_read_file(tab.path)
  if raw.has_prefix("ERROR") {
    tab.raw = ""
    tab.error = raw
    tab.rows = desktop_wrap_width(
      "无法读取文件：" + raw,
      desktop_workspace_content_width(workspace_w),
      11.0,
    )
    tab.loaded = true
    return
  }
  tab.raw = raw
  tab.error = ""
  tab.rows = desktop_preview_build_rows(raw, workspace_w=workspace_w)
  tab.loaded = true
  desktop_preview_clamp_scroll(tab)
}

///|
/// 打开（或聚焦）一个文件预览标签页。
fn desktop_open_preview(ctx : DesktopCtx, path : String) -> Unit {
  let tabs = ctx.workspace_preview_tabs.val
  let ws_w = desktop_workspace_requested_width(ctx)
  let mut found = false
  let mut i = 0
  while i < tabs.length() {
    let tab = tabs[i]
    if desktop_same_path(tab.path, path) {
      let updated = WpTab::{
        path,
        title: desktop_basename(path),
        rows: tab.rows,
        raw: tab.raw,
        error: tab.error,
        loaded: tab.loaded,
        scroll: tab.scroll,
      }
      desktop_preview_load(updated, workspace_w=ws_w)
      tabs[i] = updated
      found = true
    }
    i += 1
  }
  if !found {
    let tab = WpTab::{
      path,
      title: desktop_basename(path),
      rows: [],
      raw: "",
      error: "",
      loaded: false,
      scroll: 0,
    }
    desktop_preview_load(tab, workspace_w=ws_w)
    tabs.push(tab)
  }
  ctx.workspace_tab.val = "file:" + path
  ctx.browser.val.focused = false
  ctx.dirty.val = true
}

///|
/// 从预览标签列表中移除指定 key（`file:<abs>`）的标签；返回剩余列表与被移除下标（-1 无匹配）。
fn desktop_preview_tabs_remove(
  tabs : Array[WpTab],
  key : String,
) -> (Array[WpTab], Int) {
  let kept : Array[WpTab] = []
  let mut removed_idx = -1
  for i, t in tabs {
    if removed_idx < 0 && "file:" + t.path == key {
      removed_idx = i
    } else {
      kept.push(t)
    }
  }
  (kept, removed_idx)
}

///|
/// 关闭当前预览标签后应切换到的标签 key：相邻预览优先，没有预览时回到文件列表。
fn desktop_preview_tab_after_close(
  kept : Array[WpTab],
  removed_idx : Int,
) -> String {
  if kept.length() == 0 {
    "files"
  } else {
    let next = if removed_idx < kept.length() {
      removed_idx
    } else {
      kept.length() - 1
    }
    "file:" + kept[next].path
  }
}

///|
/// 关闭一个文件预览标签；若关闭的是当前标签，切到相邻预览（或文件列表）。
fn desktop_workspace_close_tab(ctx : DesktopCtx, key : String) -> Unit {
  let (kept, removed_idx) = desktop_preview_tabs_remove(
    ctx.workspace_preview_tabs.val,
    key,
  )
  if removed_idx < 0 {
    return
  }
  ctx.workspace_preview_tabs.val = kept
  if ctx.workspace_tab.val == key {
    ctx.workspace_tab.val = desktop_preview_tab_after_close(kept, removed_idx)
    ctx.browser.val.focused = false
    desktop_workspace_rewrap_active(ctx)
  }
  ctx.dirty.val = true
  desktop_repaint(ctx)
}

///|
/// 工具修改文件后刷新已打开的预览（不切换当前标签）。
fn desktop_preview_on_file_changed(ctx : DesktopCtx, abs_path : String) -> Unit {
  if abs_path == "" {
    return
  }
  let tabs = ctx.workspace_preview_tabs.val
  let ws_w = desktop_workspace_requested_width(ctx)
  for i, t in tabs {
    if desktop_same_path(t.path, abs_path) {
      let tab = tabs[i]
      desktop_preview_load(tab, workspace_w=ws_w)
      tabs[i] = tab
      ctx.dirty.val = true
    }
  }
}

///|
/// 面板宽度变化后按当前宽度重排正在显示的文件预览 / 浏览器正文（不重新读盘抓取）。
fn desktop_workspace_rewrap_active(ctx : DesktopCtx) -> Unit {
  let ws_w = desktop_workspace_requested_width(ctx)
  let tab_key = ctx.workspace_tab.val
  if tab_key == "browser" {
    let b = ctx.browser.val
    if b.raw_text != "" {
      b.rows = desktop_browser_wrap_rows(b.raw_text, workspace_w=ws_w)
      let max_scroll = (b.rows.length() - 1).clamp(min=0, max=100000)
      if b.scroll > max_scroll {
        b.scroll = max_scroll
      }
      if b.scroll < 0 {
        b.scroll = 0
      }
      ctx.browser.val = b
    }
  } else if tab_key.has_prefix("file:") {
    let path = @mooncoder.js_substr(tab_key, 5, tab_key.length() - 5)
    let tabs = ctx.workspace_preview_tabs.val
    for i, t in tabs {
      if desktop_same_path(t.path, path) {
        desktop_preview_rewrap(t, ws_w)
        tabs[i] = t
      }
    }
  }
}

///|
/// 切换工作区标签页。key: "files" / "browser" / "file:<abs>"。
fn desktop_workspace_select_tab(ctx : DesktopCtx, key : String) -> Unit {
  if key == "files" || key == "browser" {
    ctx.workspace_tab.val = key
  } else if key.has_prefix("file:") {
    let path = @mooncoder.js_substr(key, 5, key.length() - 5)
    desktop_open_preview(ctx, path)
  } else {
    return
  }
  if key != "browser" {
    ctx.browser.val.focused = false
  }
  desktop_workspace_rewrap_active(ctx)
  ctx.dirty.val = true
  desktop_repaint(ctx)
}

///|
/// 当前是否处于「浏览器标签 + 地址栏聚焦」状态（键盘输入路由用）。
fn desktop_browser_editing(ctx : DesktopCtx) -> Bool {
  ctx.workspace_open.val && ctx.workspace_tab.val == "browser" &&
  ctx.browser.val.focused
}

///|
/// 地址规范化：补全缺失的协议（本机/内网默认 http，其余 https）。
fn desktop_browser_normalize_url(raw : String) -> String {
  let t = raw.trim().to_owned()
  if t == "" {
    return ""
  }
  let low = desktop_ascii_lower(t)
  if low.has_prefix("http://") || low.has_prefix("https://") {
    return t
  }
  if low.has_prefix("localhost") || low.has_prefix("127.") ||
    low.has_prefix("[::1]") || low.has_prefix("192.168.") ||
    low.has_prefix("10.") || low.has_prefix("172.") {
    "http://" + t
  } else {
    "https://" + t
  }
}

///|
/// 浏览器正文预换行。
fn desktop_browser_wrap_rows(
  text : String,
  workspace_w~ : Double = WORKSPACE_W,
) -> Array[String] {
  let rows : Array[String] = []
  if text == "" {
    rows.push("（页面没有可显示的文本内容）")
    return rows
  }
  let width = desktop_workspace_content_width(workspace_w)
  let max_rows = 3000
  for line in desktop_split_lines(text) {
    if rows.length() >= max_rows {
      rows.push("…（内容过长，已截断）")
      break
    }
    for w in desktop_wrap_width(line, width, 11.5) {
      if rows.length() >= max_rows {
        rows.push("…（内容过长，已截断）")
        break
      }
      rows.push(w)
    }
  }
  if rows.length() == 0 {
    rows.push("（页面没有可显示的文本内容）")
  }
  rows
}

///|
async fn desktop_browser_fetch_run(ctx : DesktopCtx, url : String, req_id : Int) -> Unit {
  let result = @mooncoder.web_browser_fetch(url, max_chars=30000)
  let b = ctx.browser.val
  // 已有更新的导航请求：丢弃过期结果。
  if b.req_id != req_id {
    return
  }
  match result {
    Ok(page) => {
      let (final_url, title, text) = page
      b.loading = false
      b.error = ""
      b.has_page = true
      b.current_url = final_url
      b.title = title
      b.raw_text = text
      b.rows = desktop_browser_wrap_rows(
        text,
        workspace_w=desktop_workspace_requested_width(ctx),
      )
      b.scroll = 0
      // 最终地址（可能经过重定向）回填地址栏
      b.url_input = final_url
      b.caret = final_url.length()
      b.anchor = b.caret
    }
    Err(e) => {
      b.loading = false
      b.error = e
      b.has_page = false
      b.title = ""
      b.raw_text = ""
      b.rows = []
      b.scroll = 0
    }
  }
  ctx.browser.val = b
  ctx.dirty.val = true
  desktop_repaint(ctx)
}

///|
/// 开始抓取（record_history=false 时用于后退/前进/刷新）。
fn desktop_browser_start_fetch(
  ctx : DesktopCtx,
  raw_url : String,
  record_history : Bool,
) -> Unit {
  let b = ctx.browser.val
  let url = desktop_browser_normalize_url(raw_url)
  if url == "" {
    b.error = "请输入 HTTP(S) 地址"
    b.loading = false
    b.has_page = false
    b.title = ""
    b.raw_text = ""
    b.rows = []
    b.scroll = 0
    ctx.browser.val = b
    ctx.dirty.val = true
    desktop_repaint(ctx)
    return
  }
  if record_history {
    // 截断前进历史后追加新地址（与当前地址相同则不重复追加）
    let kept : Array[String] = []
    let mut i = 0
    while i < b.history.length() && i <= b.hist_idx {
      kept.push(b.history[i])
      i += 1
    }
    if kept.length() == 0 || kept[kept.length() - 1] != url {
      kept.push(url)
    }
    b.history = kept
    b.hist_idx = kept.length() - 1
  }
  b.url_input = url
  b.caret = url.length()
  b.anchor = b.caret
  b.current_url = url
  b.title = ""
  b.raw_text = ""
  b.rows = []
  b.has_page = false
  b.loading = true
  b.error = ""
  b.scroll = 0
  b.req_id = b.req_id + 1
  if b.webview {
    // WebView2 模式：真实页面由覆盖在主窗口上的 WebView2 渲染，gpui 只负责
    // 标签栏 / 导航按钮 / 地址栏；这里不发起文本抓取。
    b.has_page = true
    b.focused = false
    ctx.browser.val = b
    desktop_webview_navigate(url)
    desktop_webview_focus()
    ctx.dirty.val = true
    desktop_repaint(ctx)
    return
  }
  let req_id = b.req_id
  match ctx.tg {
    Some(tg) => tg.spawn_bg(() => {
      desktop_browser_fetch_run(ctx, url, req_id)
    })
    None => {
      b.loading = false
      b.error = "内部错误：任务组未就绪"
      b.req_id = b.req_id + 1
    }
  }
  ctx.browser.val = b
  ctx.dirty.val = true
  desktop_repaint(ctx)
}

///|
/// 浏览器「后退」按钮是否可用。
fn desktop_browser_can_back(b : BrowserState) -> Bool {
  if b.webview {
    b.wv_can_back
  } else {
    b.hist_idx > 0
  }
}

///|
/// 浏览器「前进」按钮是否可用。
fn desktop_browser_can_forward(b : BrowserState) -> Bool {
  if b.webview {
    b.wv_can_forward
  } else {
    b.hist_idx >= 0 && b.hist_idx < b.history.length() - 1
  }
}

///|
fn desktop_browser_submit(ctx : DesktopCtx) -> Unit {
  let b = ctx.browser.val
  desktop_browser_start_fetch(ctx, b.url_input, true)
}

///|
fn desktop_browser_back(ctx : DesktopCtx) -> Unit {
  let b = ctx.browser.val
  if b.webview {
    if b.wv_can_back {
      ignore(c_desktop_webview_go_back())
      b.loading = true
      ctx.dirty.val = true
    }
    return
  }
  if b.hist_idx > 0 {
    let dest = b.history[b.hist_idx - 1]
    ctx.browser.val = { ..b, hist_idx: b.hist_idx - 1 }
    desktop_browser_start_fetch(ctx, dest, false)
  }
}

///|
fn desktop_browser_forward(ctx : DesktopCtx) -> Unit {
  let b = ctx.browser.val
  if b.webview {
    if b.wv_can_forward {
      ignore(c_desktop_webview_go_forward())
      b.loading = true
      ctx.dirty.val = true
    }
    return
  }
  if b.hist_idx >= 0 && b.hist_idx < b.history.length() - 1 {
    let dest = b.history[b.hist_idx + 1]
    ctx.browser.val = { ..b, hist_idx: b.hist_idx + 1 }
    desktop_browser_start_fetch(ctx, dest, false)
  }
}

///|
fn desktop_browser_reload(ctx : DesktopCtx) -> Unit {
  let b = ctx.browser.val
  if b.webview {
    if b.current_url != "" {
      ignore(c_desktop_webview_reload())
      b.loading = true
      ctx.dirty.val = true
    }
    return
  }
  if b.current_url != "" {
    desktop_browser_start_fetch(ctx, b.current_url, false)
  }
}

///|
/// WebView2 异步回调的每帧落地：同步 URL / 标题 / 加载状态 / 前进后退可用性；
/// WebView2 创建或进程失败（state == 3）时回落到文本抓取模式继续当前地址。
fn desktop_browser_poll(ctx : DesktopCtx) -> Unit {
  let b = ctx.browser.val
  if !b.webview {
    return
  }
  let st = desktop_webview_state()
  if st == 3 {
    b.webview = false
    b.wv_state = 3
    b.wv_can_back = false
    b.wv_can_forward = false
    b.loading = false
    ctx.browser.val = b
    ctx.dirty.val = true
    let url = b.current_url
    if url != "" {
      desktop_browser_start_fetch(ctx, url, false)
    }
    return
  }
  let mut changed = false
  if st != b.wv_state {
    b.wv_state = st
    changed = true
  }
  if st == 2 && ctx.workspace_open.val && ctx.workspace_tab.val == "browser" {
    let loading = c_desktop_webview_is_loading() != 0
    if loading != b.loading {
      b.loading = loading
      changed = true
    }
    let cb = c_desktop_webview_can_back() != 0
    if cb != b.wv_can_back {
      b.wv_can_back = cb
      changed = true
    }
    let cf = c_desktop_webview_can_forward() != 0
    if cf != b.wv_can_forward {
      b.wv_can_forward = cf
      changed = true
    }
    if !loading {
      let url = desktop_webview_read_url()
      if url != "" && url != b.current_url {
        b.current_url = url
        changed = true
        if !b.focused && url != b.url_input {
          b.url_input = url
          b.caret = url.length()
          b.anchor = b.caret
        }
      }
      let title = desktop_webview_read_title()
      if title != b.title {
        b.title = title
        changed = true
      }
    }
  }
  if changed {
    ctx.browser.val = b
    ctx.dirty.val = true
  }
}

///|
fn desktop_browser_sel_range(b : BrowserState) -> (Int, Int) {
  let caret = desktop_clamp_index(b.url_input, b.caret)
  let anchor = desktop_clamp_index(b.url_input, b.anchor)
  if anchor < caret {
    (anchor, caret)
  } else {
    (caret, anchor)
  }
}

///|
fn desktop_browser_focus_at(ctx : DesktopCtx, position : @primitives.Point) -> Unit {
  let b = ctx.browser.val
  let rect = ctx.layout.val.browser_url_rect
  let caret = desktop_measured_index_at_x(
    b.url_input,
    position.x() - (rect.left() + 10.0),
    11.0,
  )
  b.focused = true
  b.caret = caret
  b.anchor = caret
  ctx.browser.val = { ..b, focused: true, caret: caret, anchor: caret }
  let st = ctx.state.val
  if st.input_focused || st.sidebar_search_focus {
    ctx.state.val = {
      ..st,
      input_focused: false,
      sidebar_search_focus: false,
    }
  }
  ctx.dirty.val = true
}

///|
fn desktop_browser_blur(ctx : DesktopCtx) -> Unit {
  ctx.browser.val.focused = false
  ctx.dirty.val = true
}

///|
fn desktop_browser_append(ctx : DesktopCtx, text : String) -> Unit {
  let b = ctx.browser.val
  if !b.focused || text == "" || text == "\r" {
    return
  }
  let (a, e) = desktop_browser_sel_range(b)
  let next = desktop_splice_text(b.url_input, a, e, text)
  let caret = a + text.length()
  b.url_input = next
  b.caret = caret
  b.anchor = caret
  ctx.browser.val = b
  ctx.dirty.val = true
  desktop_repaint(ctx)
}

///|
fn desktop_browser_backspace(ctx : DesktopCtx) -> Unit {
  let b = ctx.browser.val
  if !b.focused {
    return
  }
  let (a, e) = desktop_browser_sel_range(b)
  if a != e {
    b.url_input = desktop_splice_text(b.url_input, a, e, "")
    b.caret = a
    b.anchor = a
  } else if a > 0 {
    b.url_input = desktop_splice_text(b.url_input, a - 1, a, "")
    b.caret = a - 1
    b.anchor = a - 1
  }
  ctx.browser.val = b
  ctx.dirty.val = true
  desktop_repaint(ctx)
}

///|
fn desktop_browser_delete(ctx : DesktopCtx) -> Unit {
  let b = ctx.browser.val
  if !b.focused {
    return
  }
  let (a, e) = desktop_browser_sel_range(b)
  if a != e {
    b.url_input = desktop_splice_text(b.url_input, a, e, "")
    b.caret = a
    b.anchor = a
  } else if e < b.url_input.length() {
    b.url_input = desktop_splice_text(b.url_input, e, e + 1, "")
    b.caret = e
    b.anchor = e
  }
  ctx.browser.val = b
  ctx.dirty.val = true
  desktop_repaint(ctx)
}

///|
fn desktop_browser_move(ctx : DesktopCtx, delta : Int, selecting : Bool) -> Unit {
  let b = ctx.browser.val
  if !b.focused {
    return
  }
  let (a, e) = desktop_browser_sel_range(b)
  let mut caret = desktop_clamp_index(b.url_input, b.caret)
  if !selecting && a != e {
    caret = if delta < 0 { a } else { e }
    b.caret = caret
    b.anchor = caret
    ctx.browser.val = b
    ctx.dirty.val = true
    return
  }
  caret = desktop_clamp_index(b.url_input, caret + delta)
  let anchor = if selecting { b.anchor } else { caret }
  b.caret = caret
  b.anchor = anchor
  ctx.browser.val = b
  ctx.dirty.val = true
}

///|
fn desktop_browser_home_end(ctx : DesktopCtx, end : Bool, selecting : Bool) -> Unit {
  let b = ctx.browser.val
  if !b.focused {
    return
  }
  let caret = if end { b.url_input.length() } else { 0 }
  let anchor = if selecting { b.anchor } else { caret }
  b.caret = desktop_clamp_index(b.url_input, caret)
  b.anchor = desktop_clamp_index(b.url_input, anchor)
  ctx.browser.val = b
  ctx.dirty.val = true
}

///|
fn desktop_browser_select_all(ctx : DesktopCtx) -> Unit {
  let b = ctx.browser.val
  if !b.focused {
    return
  }
  b.anchor = 0
  b.caret = b.url_input.length()
  ctx.browser.val = b
  ctx.dirty.val = true
}

///|
fn desktop_browser_copy(ctx : DesktopCtx) -> Unit {
  let b = ctx.browser.val
  if !b.focused {
    return
  }
  let (a, e) = desktop_browser_sel_range(b)
  let text = if a != e {
    @mooncoder.js_substr(b.url_input, a, e - a)
  } else {
    b.url_input
  }
  if text != "" {
    let _ = ctx.host.write_clipboard(text)
  }
}

///|
fn desktop_browser_cut(ctx : DesktopCtx) -> Unit {
  let b = ctx.browser.val
  if !b.focused {
    return
  }
  let (a, e) = desktop_browser_sel_range(b)
  if a != e {
    let text = @mooncoder.js_substr(b.url_input, a, e - a)
    match ctx.host.write_clipboard(text) {
      Ok(_) => {
        b.url_input = desktop_splice_text(b.url_input, a, e, "")
        b.caret = a
        b.anchor = a
        ctx.browser.val = b
        ctx.dirty.val = true
        desktop_repaint(ctx)
      }
      Err(_) => ()
    }
  }
}

///|
fn desktop_browser_paste(ctx : DesktopCtx) -> Unit {
  match ctx.host.read_clipboard() {
    Ok(text) =>
      if text != "" {
        desktop_browser_append(ctx, text)
      }
    Err(_) => ()
  }
}
