// 自动化任务（左侧栏菜单「⏱ 自动化任务」）：
// 数据模型 + JSON 持久化（exe 旁 mooncoder-tasks.json）+ 表单草稿 + 到期触发。
// UI 绘制在 main.mbt 的 desktop_scene 内（依赖局部 push_quad/emit_text 闭包）。

///|
/// 单条自动化任务。status: 0 已开启 / 1 已暂停 / 2 已结束。
priv struct AutomTask {
  id : Int
  name : String
  content : String
  exec_idx : Int // 0 新建会话并复用 / 1 新建会话
  ws_idx : Int // 0 默认工作区 / 1 当前工作区
  repeat_idx : Int // 0 仅一次 / 1 每天 / 2 每周
  tz_idx : Int // 0 UTC+8 中国 / 1 UTC+9 日本 / 2 UTC+0 格林尼治 / 3 UTC-5 美东
  date : String // YYYY/MM/DD（所选时区本地日期）
  time : String // HH:MM:SS
  status : Int
  created : Double
  last_run : Double
  next_run : Double // 下次触发的 epoch ms（0 = 无）
  /// 「新建会话并复用」模式下绑定的会话 id（0 = 尚未创建）。
  /// 复用只针对本任务自己创建的会话，不会追踪用户手动切换的会话。
  session_id : Int
}

///|
/// 「手动创建」表单草稿。field: -1 无 / 0 名称 / 1 内容 / 2 日期 / 3 时间。
priv struct AutomDraft {
  edit_id : Int // -1 新建 / >=0 正在编辑的任务 id
  name : String
  content : String
  field : Int
  field_caret : Int // 焦点字段光标（UTF-16 code unit）
  field_anchor : Int // 选区锚点
  exec_idx : Int
  ws_idx : Int
  repeat_idx : Int
  tz_idx : Int
  date : String
  time : String
}

///|
fn desktop_tasks_path(exe_dir : String) -> String {
  desktop_join_path(exe_dir, "mooncoder-tasks.json")
}

///|
fn desktop_tasks_load(exe_dir : String) -> Array[AutomTask] {
  let tasks : Array[AutomTask] = []
  let content = @mooncoder.js_read_file(desktop_tasks_path(exe_dir))
  if content.has_prefix("ERROR") ||
    !desktop_json_depth_ok(content, MAX_JSON_DEPTH) {
    return tasks
  }
  let parsed : @json.Json? = try {
    Some(@json.parse(content))
  } catch {
    _ => None
  }
  match parsed {
    Some(@json.Object(map)) =>
      match map.get("tasks") {
        Some(@json.Array(items)) =>
          for it in items {
            match it {
              @json.Object(tm) => {
                let mut id = 1
                match tm.get("id") {
                  Some(@json.Number(n, ..)) => id = n.to_int()
                  _ => ()
                }
                let mut name = ""
                match tm.get("name") {
                  Some(@json.String(s)) => name = s
                  _ => ()
                }
                let mut content = ""
                match tm.get("content") {
                  Some(@json.String(s)) => content = s
                  _ => ()
                }
                let mut exec_idx = 0
                match tm.get("exec") {
                  Some(@json.Number(n, ..)) => exec_idx = n.to_int()
                  _ => ()
                }
                let mut ws_idx = 0
                match tm.get("ws") {
                  Some(@json.Number(n, ..)) => ws_idx = n.to_int()
                  _ => ()
                }
                let mut repeat_idx = 0
                match tm.get("repeat") {
                  Some(@json.Number(n, ..)) => repeat_idx = n.to_int()
                  _ => ()
                }
                let mut tz_idx = 0
                match tm.get("tz") {
                  Some(@json.Number(n, ..)) => tz_idx = n.to_int()
                  _ => ()
                }
                let mut date = ""
                match tm.get("date") {
                  Some(@json.String(s)) => date = s
                  _ => ()
                }
                let mut time = ""
                match tm.get("time") {
                  Some(@json.String(s)) => time = s
                  _ => ()
                }
                let mut status = 0
                match tm.get("status") {
                  Some(@json.Number(n, ..)) => status = n.to_int()
                  _ => ()
                }
                let mut created = 0.0
                match tm.get("created") {
                  Some(@json.Number(n, ..)) => created = n
                  _ => ()
                }
                let mut last_run = 0.0
                match tm.get("last_run") {
                  Some(@json.Number(n, ..)) => last_run = n
                  _ => ()
                }
                let mut next_run = 0.0
                match tm.get("next_run") {
                  Some(@json.Number(n, ..)) => next_run = n
                  _ => ()
                }
                let mut session_id = 0
                match tm.get("sid") {
                  Some(@json.Number(n, ..)) => session_id = n.to_int()
                  _ => ()
                }
                tasks.push(
                  AutomTask::{
                    id,
                    name,
                    content,
                    exec_idx,
                    ws_idx,
                    repeat_idx,
                    tz_idx,
                    date,
                    time,
                    status,
                    created: desktop_sanitize_created(created, @mooncoder.js_now_ms()),
                    last_run,
                    next_run,
                    session_id,
                  },
                )
              }
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  tasks
}

///|
fn desktop_tasks_save(ctx : DesktopCtx) -> Unit {
  let sb = StringBuilder()
  sb.write_string("{\"schema_version\":2,\"tasks\":[")
  for i, t in ctx.tasks.val {
    if i > 0 {
      sb.write_string(",")
    }
    sb.write_string("{\"id\":")
    sb.write_string(t.id.to_string())
    sb.write_string(",\"name\":")
    sb.write_string(@mooncoder.json_escape(t.name))
    sb.write_string(",\"content\":")
    sb.write_string(@mooncoder.json_escape(t.content))
    sb.write_string(",\"exec\":")
    sb.write_string(t.exec_idx.to_string())
    sb.write_string(",\"ws\":")
    sb.write_string(t.ws_idx.to_string())
    sb.write_string(",\"repeat\":")
    sb.write_string(t.repeat_idx.to_string())
    sb.write_string(",\"tz\":")
    sb.write_string(t.tz_idx.to_string())
    sb.write_string(",\"date\":")
    sb.write_string(@mooncoder.json_escape(t.date))
    sb.write_string(",\"time\":")
    sb.write_string(@mooncoder.json_escape(t.time))
    sb.write_string(",\"status\":")
    sb.write_string(t.status.to_string())
    sb.write_string(",\"created\":")
    sb.write_string(@mooncoder.js_ms_to_string(t.created))
    sb.write_string(",\"last_run\":")
    sb.write_string(@mooncoder.js_ms_to_string(t.last_run))
    sb.write_string(",\"next_run\":")
    sb.write_string(@mooncoder.js_ms_to_string(t.next_run))
    sb.write_string(",\"sid\":")
    sb.write_string(t.session_id.to_string())
    sb.write_string("}")
  }
  sb.write_string("]}")
  @mooncoder.js_write_file_atomic(desktop_tasks_path(ctx.exe_dir), sb.to_string())
}

///|
fn desktop_tasks_next_id(tasks : Array[AutomTask]) -> Int {
  let mut mx = 0
  for t in tasks {
    if t.id > mx {
      mx = t.id
    }
  }
  mx + 1
}

///|
fn desktop_tasks_pad2(n : Int) -> String {
  if n < 10 {
    "0\{n}"
  } else {
    "\{n}"
  }
}

///|
/// 当前时间 → (y, m, d, h, mi, s)，按任务时区偏移（`tz_idx`，0 = UTC+8）。
fn desktop_tasks_now_local(tz_idx~ : Int = 0) -> (Int, Int, Int, Int, Int, Int) {
  let secs = (@mooncoder.js_now_ms() / 1000.0).to_int() +
    desktop_tasks_tz_offset(tz_idx) * 3600
  let days = secs / 86400
  let sod = secs % 86400
  // civil_from_days（Howard Hinnant 算法）
  let z = days + 719468
  let era = (if z >= 0 { z } else { z - 146096 }) / 146097
  let doe = z - era * 146097
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let mut y = yoe + era * 400
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let d = doy - (153 * mp + 2) / 5 + 1
  let m = if mp < 10 { mp + 3 } else { mp - 9 }
  if m <= 2 {
    y = y + 1
  }
  (y, m, d, sod / 3600, (sod % 3600) / 60, sod % 60)
}

///|
/// 把给定时区（UTC+offset 小时）的本地时间转换为 epoch ms。
fn desktop_tasks_epoch_tz(
  y : Int,
  m : Int,
  d : Int,
  h : Int,
  mi : Int,
  s : Int,
  tz_off : Int,
) -> Double {
  let yy = if m <= 2 { y - 1 } else { y }
  let era = (if yy >= 0 { yy } else { yy - 399 }) / 400
  let yoe = yy - era * 400
  let mp = (m + 9) % 12
  let doy = (153 * mp + 2) / 5 + d - 1
  let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
  let days = era * 146097 + doe - 719468
  days.to_double() * 86400000.0 +
  ((h - tz_off) * 3600 + mi * 60 + s).to_double() * 1000.0
}

///|
/// 是否闰年（公历）。
fn desktop_tasks_is_leap(y : Int) -> Bool {
  (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
}

///|
/// 某年某月的天数。
fn desktop_tasks_days_in_month(y : Int, m : Int) -> Int {
  match m {
    1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
    4 | 6 | 9 | 11 => 30
    2 => if desktop_tasks_is_leap(y) { 29 } else { 28 }
    _ => 30
  }
}

///|
/// 日期加 `n` 天（跨月/跨年）。
fn desktop_tasks_add_days(y : Int, m : Int, d : Int, n : Int) -> (Int, Int, Int) {
  let mut yy = y
  let mut mm = m
  let mut dd = d
  let mut left = n
  while left > 0 {
    dd = dd + 1
    if dd > desktop_tasks_days_in_month(yy, mm) {
      dd = 1
      mm = mm + 1
      if mm > 12 {
        mm = 1
        yy = yy + 1
      }
    }
    left = left - 1
  }
  (yy, mm, dd)
}

///|
/// 扫描数字组：按非数字分隔，返回每段数字值（如 "2026/12/09" → [2026,12,9]）。
fn desktop_tasks_scan_ints(s : String) -> Array[Int] {
  let out : Array[Int] = []
  let mut cur = 0
  let mut has = false
  for ch in s {
    if ch >= '0' && ch <= '9' {
      cur = cur * 10 + (ch.to_int() - 48)
      has = true
    } else if has {
      out.push(cur)
      cur = 0
      has = false
    }
  }
  if has {
    out.push(cur)
  }
  out
}

///|
/// 解析任务日期/时间文本为 epoch ms（按任务时区）；解析失败返回 0。
fn desktop_tasks_next_run(date : String, time : String, tz_idx : Int) -> Double {
  let parts = desktop_tasks_scan_ints(date)
  let tparts = desktop_tasks_scan_ints(time)
  if parts.length() < 3 || tparts.length() < 2 {
    return 0.0
  }
  let y = parts[0]
  let mo = parts[1]
  let d = parts[2]
  let h = tparts[0]
  let mi = tparts[1]
  let s = if tparts.length() > 2 { tparts[2] } else { 0 }
  if y <= 0 || mo < 1 || mo > 12 || d < 1 || d > 31 || h < 0 || h > 23 || mi < 0 || mi > 59 {
    return 0.0
  }
  desktop_tasks_epoch_tz(y, mo, d, h, mi, s, desktop_tasks_tz_offset(tz_idx))
}

///|
fn desktop_tasks_format_date(y : Int, m : Int, d : Int) -> String {
  "\{y}/\{desktop_tasks_pad2(m)}/\{desktop_tasks_pad2(d)}"
}

///|
fn desktop_tasks_format_time(h : Int, mi : Int, s : Int) -> String {
  "\{desktop_tasks_pad2(h)}:\{desktop_tasks_pad2(mi)}:\{desktop_tasks_pad2(s)}"
}

///|
fn desktop_tasks_tz_label(idx : Int) -> String {
  match idx {
    0 => "UTC+08:00 · 中国标准时间"
    1 => "UTC+09:00 · 日本标准时间"
    2 => "UTC+00:00 · 格林尼治标准时间"
    _ => "UTC-05:00 · 美国东部时间"
  }
}

///|
fn desktop_tasks_tz_offset(idx : Int) -> Int {
  match idx {
    0 => 8
    1 => 9
    2 => 0
    _ => -5
  }
}

///|
fn desktop_tasks_default_draft() -> AutomDraft {
  let (y, m, d, h, mi, _s) = desktop_tasks_now_local()
  let total = h * 60 + mi + 5
  let mut h2 = total / 60
  let mi2 = total % 60
  let mut yy = y
  let mut mm = m
  let mut dd = d
  // 跨午夜：进位到次日 00:mm，而不是把 24 点钳回 23 点（那会生成过去时间）。
  if h2 > 23 {
    h2 = h2 - 24
    let (ny, nm, nd) = desktop_tasks_add_days(y, m, d, 1)
    yy = ny
    mm = nm
    dd = nd
  }
  AutomDraft::{
    edit_id: -1,
    name: "",
    content: "",
    field: -1,
    field_caret: 0,
    field_anchor: 0,
    exec_idx: 0,
    ws_idx: 0,
    repeat_idx: 0,
    tz_idx: 0,
    date: desktop_tasks_format_date(yy, mm, dd),
    time: desktop_tasks_format_time(h2, mi2, 0),
  }
}

///|
fn desktop_open_tasks(ctx : DesktopCtx) -> Unit {
  if !ctx.tasks_loaded.val {
    ctx.tasks.val = desktop_tasks_load(ctx.exe_dir)
    ctx.tasks_loaded.val = true
  }
  ctx.tasks_open.val = true
  ctx.dropdown_open.val = false
  ctx.panel_open.val = 0
  ctx.help_open.val = false
  ctx.settings_open.val = false
  ctx.state.val = { ..ctx.state.val, input_focused: false, sidebar_search_focus: false }
  desktop_repaint(ctx)
}

///|
fn desktop_close_tasks(ctx : DesktopCtx) -> Unit {
  ctx.tasks_open.val = false
  ctx.tasks_draft.val = None
  ctx.tasks_notice.val = ""
  ctx.tasks_dd.val = -1
  ctx.state.val = { ..ctx.state.val, input_focused: true }
  desktop_repaint(ctx)
}

///|
fn desktop_tasks_tab_label(tab : Int) -> String {
  match tab {
    0 => "已开启"
    1 => "已暂停"
    2 => "已结束"
    _ => "全部"
  }
}

///|
fn desktop_tasks_status_label(status : Int) -> String {
  match status {
    0 => "已开启"
    1 => "已暂停"
    _ => "已结束"
  }
}

///|
fn desktop_tasks_repeat_label(idx : Int) -> String {
  match idx {
    0 => "仅一次"
    1 => "每天"
    2 => "每周"
    _ => "仅一次"
  }
}

///|
fn desktop_tasks_exec_label(idx : Int) -> String {
  match idx {
    0 => "新建会话并复用"
    _ => "新建会话"
  }
}

///|
/// 当前可见任务下标（按 tab 过滤 + 搜索匹配）。
fn desktop_tasks_visible(ctx : DesktopCtx) -> Array[Int] {
  let q = desktop_ascii_lower(ctx.tasks_query.val)
  let out : Array[Int] = []
  for i, t in ctx.tasks.val {
    let tab_ok = match ctx.tasks_tab.val {
      0 => t.status == 0
      1 => t.status == 1
      2 => t.status == 2
      _ => true
    }
    if !tab_ok {
      continue
    }
    if q != "" &&
      !desktop_ascii_lower(t.name).contains(q) &&
      !desktop_ascii_lower(t.content).contains(q) {
      continue
    }
    out.push(i)
  }
  out
}

///|
fn desktop_tasks_field_value(d : AutomDraft, f : Int) -> String {
  match f {
    0 => d.name
    1 => d.content
    2 => d.date
    3 => d.time
    _ => ""
  }
}

///|
fn desktop_tasks_field_set(d : AutomDraft, f : Int, v : String) -> AutomDraft {
  match f {
    0 => { ..d, name: v }
    1 => { ..d, content: v }
    2 => { ..d, date: v }
    3 => { ..d, time: v }
    _ => d
  }
}

///|
/// 选区规范化范围（a <= b），按字段文本长度截断。
fn desktop_tasks_sel_range(d : AutomDraft) -> (Int, Int) {
  let value = desktop_tasks_field_value(d, d.field)
  if d.field < 0 {
    return (0, 0)
  }
  let a = desktop_clamp_index(value, d.field_caret)
  let b = desktop_clamp_index(value, d.field_anchor)
  if a <= b {
    (a, b)
  } else {
    (b, a)
  }
}

///|
/// 聚焦字段并把光标放到 caret（截断到合法范围）。
fn desktop_tasks_focus(ctx : DesktopCtx, fidx : Int, caret : Int) -> Unit {
  if ctx.tasks_draft.val is Some(d) {
    let text = desktop_tasks_field_value(d, fidx)
    let pos = desktop_clamp_index(text, caret)
    ctx.tasks_draft.val = Some({ ..d, field: fidx, field_caret: pos, field_anchor: pos })
    ctx.dirty.val = true
  }
}

///|
/// 在焦点字段光标处插入文本（替换选区）。
/// 内容字段（field==1）允许换行（\r 归一为 \n）；单行字段剥离换行。
fn desktop_tasks_field_append(ctx : DesktopCtx, text : String) -> Unit {
  if text == "" {
    return
  }
  if ctx.tasks_draft.val is Some(d) && d.field >= 0 {
    let ins = if d.field == 1 {
      text.replace(old="\r", new="\n")
    } else {
      text.replace(old="\r", new="").replace(old="\n", new="")
    }
    if ins == "" {
      return
    }
    let value = desktop_tasks_field_value(d, d.field)
    let (a, b) = desktop_tasks_sel_range(d)
    let next = desktop_splice_text(value, a, b, ins)
    let caret = a + ins.length()
    ctx.tasks_draft.val = Some({
      ..desktop_tasks_field_set(d, d.field, next),
      field_caret: caret,
      field_anchor: caret,
    })
    ctx.tasks_notice.val = ""
    ctx.dirty.val = true
  }
}

///|
/// Backspace：先删选区，否则删光标前一字符。
fn desktop_tasks_field_backspace(ctx : DesktopCtx) -> Unit {
  if ctx.tasks_draft.val is Some(d) && d.field >= 0 {
    let value = desktop_tasks_field_value(d, d.field)
    let (a, b) = desktop_tasks_sel_range(d)
    if a != b {
      let next = desktop_splice_text(value, a, b, "")
      ctx.tasks_draft.val = Some({
        ..desktop_tasks_field_set(d, d.field, next),
        field_caret: a,
        field_anchor: a,
      })
    } else if a > 0 {
      let next = desktop_splice_text(value, a - 1, a, "")
      ctx.tasks_draft.val = Some({
        ..desktop_tasks_field_set(d, d.field, next),
        field_caret: a - 1,
        field_anchor: a - 1,
      })
    } else {
      return
    }
    ctx.tasks_notice.val = ""
    ctx.dirty.val = true
  }
}

///|
/// Delete：先删选区，否则删光标后一字符。
fn desktop_tasks_field_delete(ctx : DesktopCtx) -> Unit {
  if ctx.tasks_draft.val is Some(d) && d.field >= 0 {
    let value = desktop_tasks_field_value(d, d.field)
    let (a, b) = desktop_tasks_sel_range(d)
    if a != b {
      let next = desktop_splice_text(value, a, b, "")
      ctx.tasks_draft.val = Some({
        ..desktop_tasks_field_set(d, d.field, next),
        field_caret: a,
        field_anchor: a,
      })
    } else if b < value.length() {
      let next = desktop_splice_text(value, b, b + 1, "")
      ctx.tasks_draft.val = Some({
        ..desktop_tasks_field_set(d, d.field, next),
        field_caret: b,
        field_anchor: b,
      })
    } else {
      return
    }
    ctx.tasks_notice.val = ""
    ctx.dirty.val = true
  }
}

///|
/// Left/Right 移动光标（Shift 扩展选区）。
fn desktop_tasks_field_move(ctx : DesktopCtx, delta : Int, selecting : Bool) -> Unit {
  if ctx.tasks_draft.val is Some(d) && d.field >= 0 {
    let value = desktop_tasks_field_value(d, d.field)
    let (a, b) = desktop_tasks_sel_range(d)
    let mut caret = desktop_clamp_index(value, d.field_caret)
    if !selecting && a != b {
      caret = if delta < 0 { a } else { b }
      ctx.tasks_draft.val = Some({ ..d, field_caret: caret, field_anchor: caret })
      ctx.dirty.val = true
      return
    }
    caret = desktop_clamp_index(value, caret + delta)
    let anchor = if selecting { d.field_anchor } else { caret }
    ctx.tasks_draft.val = Some({ ..d, field_caret: caret, field_anchor: anchor })
    ctx.dirty.val = true
  }
}

///|
/// Home / End（Shift 扩展选区）。
fn desktop_tasks_field_home_end(ctx : DesktopCtx, end : Bool, selecting : Bool) -> Unit {
  if ctx.tasks_draft.val is Some(d) && d.field >= 0 {
    let value = desktop_tasks_field_value(d, d.field)
    let caret = if end { value.length() } else { 0 }
    let anchor = if selecting { d.field_anchor } else { caret }
    ctx.tasks_draft.val = Some({ ..d, field_caret: caret, field_anchor: anchor })
    ctx.dirty.val = true
  }
}

///|
/// Ctrl+A：全选焦点字段。
fn desktop_tasks_field_select_all(ctx : DesktopCtx) -> Unit {
  if ctx.tasks_draft.val is Some(d) && d.field >= 0 {
    let value = desktop_tasks_field_value(d, d.field)
    ctx.tasks_draft.val = Some({ ..d, field_caret: value.length(), field_anchor: 0 })
    ctx.dirty.val = true
  }
}

///|
/// Ctrl+C：复制选区（无选区时复制整字段）。
fn desktop_tasks_field_copy(ctx : DesktopCtx) -> Unit {
  if ctx.tasks_draft.val is Some(d) && d.field >= 0 {
    let value = desktop_tasks_field_value(d, d.field)
    let (a, b) = desktop_tasks_sel_range(d)
    let text = if a != b {
      @mooncoder.js_substr(value, a, b - a)
    } else {
      value
    }
    if text != "" {
      let _ = ctx.host.write_clipboard(text)
    }
  }
}

///|
/// Ctrl+X：剪切选区。
fn desktop_tasks_field_cut(ctx : DesktopCtx) -> Unit {
  if ctx.tasks_draft.val is Some(d) && d.field >= 0 {
    let value = desktop_tasks_field_value(d, d.field)
    let (a, b) = desktop_tasks_sel_range(d)
    if a != b {
      let text = @mooncoder.js_substr(value, a, b - a)
      match ctx.host.write_clipboard(text) {
        Ok(_) => {
          let next = desktop_splice_text(value, a, b, "")
          ctx.tasks_draft.val = Some({
            ..desktop_tasks_field_set(d, d.field, next),
            field_caret: a,
            field_anchor: a,
          })
          ctx.dirty.val = true
        }
        Err(_) => ()
      }
    }
  }
}

///|
/// Ctrl+V：粘贴到光标处（替换选区）。
fn desktop_tasks_field_paste(ctx : DesktopCtx) -> Unit {
  match ctx.host.read_clipboard() {
    Ok(text) =>
      if text != "" {
        desktop_tasks_field_append(ctx, text)
      }
    Err(_) => ()
  }
}

///|
/// 由已有任务构造编辑草稿。
fn desktop_tasks_edit_draft(t : AutomTask) -> AutomDraft {
  AutomDraft::{
    edit_id: t.id,
    name: t.name,
    content: t.content,
    field: -1,
    field_caret: 0,
    field_anchor: 0,
    exec_idx: t.exec_idx,
    ws_idx: t.ws_idx,
    repeat_idx: t.repeat_idx,
    tz_idx: t.tz_idx,
    date: t.date,
    time: t.time,
  }
}

///|
/// 提交「创建」：校验名称与运行时间后入库并持久化（edit_id >=0 时为编辑更新）。
fn desktop_tasks_create(ctx : DesktopCtx) -> Unit {
  if ctx.tasks_draft.val is Some(d) {
    let name = d.name.trim().to_owned()
    if name == "" {
      ctx.tasks_notice.val = "请填写自动化任务名称"
      ctx.dirty.val = true
      return
    }
    if desktop_tasks_next_run(d.date, d.time, d.tz_idx) <= 0.0 {
      ctx.tasks_notice.val = "日期或时间格式无效（示例：2026/12/09 与 20:46:00）"
      ctx.dirty.val = true
      return
    }
    let content = if d.content.trim().to_owned() == "" { name } else { d.content }
    let next = desktop_tasks_next_run(d.date, d.time, d.tz_idx)
    if d.edit_id >= 0 {
      // 编辑：按 id 更新对应任务（状态保留）
      for i, t in ctx.tasks.val {
        if t.id == d.edit_id {
          ctx.tasks.val[i] = {
            ..t,
            name,
            content,
            exec_idx: d.exec_idx,
            ws_idx: d.ws_idx,
            repeat_idx: d.repeat_idx,
            tz_idx: d.tz_idx,
            date: d.date,
            time: d.time,
            next_run: if t.status == 0 { next } else { 0.0 },
          }
        }
      }
    } else {
      let t = AutomTask::{
        id: desktop_tasks_next_id(ctx.tasks.val),
        name,
        content,
        exec_idx: d.exec_idx,
        ws_idx: d.ws_idx,
        repeat_idx: d.repeat_idx,
        tz_idx: d.tz_idx,
        date: d.date,
        time: d.time,
        status: 0,
        created: @mooncoder.js_now_ms(),
        last_run: 0.0,
        next_run: next,
        session_id: 0,
      }
      ctx.tasks.val.push(t)
    }
    desktop_tasks_save(ctx)
    ctx.tasks_draft.val = None
    ctx.tasks_notice.val = ""
    ctx.tasks_dd.val = -1
    ctx.dirty.val = true
  }
}

///|
fn desktop_tasks_toggle(ctx : DesktopCtx, idx : Int) -> Unit {
  if idx >= 0 && idx < ctx.tasks.val.length() {
    let t = ctx.tasks.val[idx]
    let ns = if t.status == 0 { 1 } else { 0 }
    let mut next = t.next_run
    if ns == 0 {
      next = desktop_tasks_next_run(t.date, t.time, t.tz_idx)
    }
    ctx.tasks.val[idx] = { ..t, status: ns, next_run: next }
    desktop_tasks_save(ctx)
    ctx.dirty.val = true
  }
}

///|
fn desktop_tasks_delete(ctx : DesktopCtx, idx : Int) -> Unit {
  if idx >= 0 && idx < ctx.tasks.val.length() {
    let _ = ctx.tasks.val.remove(idx)
    desktop_tasks_save(ctx)
    ctx.dirty.val = true
  }
}

///|
/// 点击弹窗内区域（模态：点击面板外关闭）。
fn desktop_tasks_click(ctx : DesktopCtx, position : @primitives.Point) -> Unit {
  let l = ctx.layout.val
  if !pt_in(l.tasks_panel_rect, position) {
    desktop_close_tasks(ctx)
    return
  }
  // 弹窗右上角 ✕：关闭整个自动化任务窗口
  if pt_in(l.tasks_panel_close_rect, position) {
    desktop_close_tasks(ctx)
    desktop_update_cursor(ctx)
    return
  }
  // 下拉展开时优先处理：选中项 → 应用并收起；点外部 → 收起
  if ctx.tasks_dd.val >= 0 {
    let mut picked = false
    for _, (oi, r) in l.tasks_dd_item_rects {
      if !picked && pt_in(r, position) {
        if ctx.tasks_draft.val is Some(d) {
          let nd = match ctx.tasks_dd.val {
            0 => { ..d, exec_idx: oi }
            1 => { ..d, ws_idx: oi }
            2 => { ..d, repeat_idx: oi }
            _ => { ..d, tz_idx: oi }
          }
          ctx.tasks_draft.val = Some(nd)
        }
        ctx.tasks_dd.val = -1
        ctx.dirty.val = true
        picked = true
      }
    }
    if picked {
      desktop_update_cursor(ctx)
      return
    }
    ctx.tasks_dd.val = -1
    ctx.dirty.val = true
  }
  // 右侧表单
  if ctx.tasks_draft.val is Some(d) {
    for _, (fidx, r) in l.tasks_field_rects {
      if pt_in(r, position) {
        let text = desktop_tasks_field_value(d, fidx)
        let caret = desktop_measured_index_at_x(
          text,
          position.x() - (r.left() + 10.0),
          SMALL_SIZE,
        )
        desktop_tasks_focus(ctx, fidx, caret)
        ctx.tasks_drag.val = true
        desktop_update_cursor(ctx)
        return
      }
    }
    if pt_in(l.tasks_tz_rect, position) {
      ctx.tasks_dd.val = if ctx.tasks_dd.val == 3 { -1 } else { 3 }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.tasks_cancel_rect, position) {
      ctx.tasks_draft.val = None
      ctx.tasks_notice.val = ""
      ctx.tasks_dd.val = -1
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.tasks_create_rect, position) {
      desktop_tasks_create(ctx)
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.tasks_loc_rect, position) {
      ctx.tasks_dd.val = if ctx.tasks_dd.val == 0 { -1 } else { 0 }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.tasks_ws_rect, position) {
      ctx.tasks_dd.val = if ctx.tasks_dd.val == 1 { -1 } else { 1 }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.tasks_repeat_rect, position) {
      ctx.tasks_dd.val = if ctx.tasks_dd.val == 2 { -1 } else { 2 }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 表单区点击空白：取消字段焦点
    ctx.tasks_draft.val = Some({ ..d, field: -1 })
    ctx.tasks_search_focus.val = false
  }
  // 左侧列表
  if pt_in(l.tasks_search_rect, position) {
    ctx.tasks_search_focus.val = true
    // 点击搜索框时让表单字段失焦
    if ctx.tasks_draft.val is Some(d) {
      ctx.tasks_draft.val = Some({ ..d, field: -1 })
    }
    ctx.dirty.val = true
    desktop_update_cursor(ctx)
    return
  }
  for _, (tabi, r) in l.tasks_tab_rects {
    if pt_in(r, position) {
      ctx.tasks_tab.val = tabi
      ctx.tasks_scroll.val = 0
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
  }
  if pt_in(l.tasks_new_rect, position) || pt_in(l.tasks_empty_new_rect, position) {
    if ctx.tasks_draft.val is None {
      ctx.tasks_draft.val = Some(desktop_tasks_default_draft())
      ctx.tasks_notice.val = ""
      ctx.tasks_dd.val = -1
    }
    ctx.dirty.val = true
    desktop_update_cursor(ctx)
    return
  }
  for _, (ti, r) in l.tasks_toggle_rects {
    if pt_in(r, position) {
      desktop_tasks_toggle(ctx, ti)
      desktop_update_cursor(ctx)
      return
    }
  }
  for _, (ti, r) in l.tasks_del_rects {
    if pt_in(r, position) {
      desktop_tasks_delete(ctx, ti)
      desktop_update_cursor(ctx)
      return
    }
  }
  // 点击任务卡片：编辑该任务（右侧展开表单）
  for _, (ti, r) in l.tasks_item_rects {
    if pt_in(r, position) {
      if ti >= 0 && ti < ctx.tasks.val.length() {
        ctx.tasks_draft.val = Some(desktop_tasks_edit_draft(ctx.tasks.val[ti]))
        ctx.tasks_notice.val = ""
        ctx.tasks_dd.val = -1
      }
      ctx.tasks_search_focus.val = false
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
  }
  ctx.tasks_search_focus.val = false
  ctx.dirty.val = true
  desktop_update_cursor(ctx)
}

///|
/// 到期检查（poll 循环每秒调用一次）：触发到期的已开启任务。
/// 首次调用即加载任务文件——不能等用户先打开任务面板，否则重启后定时任务
/// 永远不会触发（审计 P1-2）。
fn desktop_tasks_check_due(ctx : DesktopCtx) -> Unit {
  if !ctx.tasks_loaded.val {
    ctx.tasks.val = desktop_tasks_load(ctx.exe_dir)
    ctx.tasks_loaded.val = true
  }
  let now = @mooncoder.js_now_ms()
  let mut changed = false
  for i, t in ctx.tasks.val {
    if t.status != 0 || t.next_run <= 0.0 || t.next_run > now {
      continue
    }
    // busy 时顺延 60s，避免打断进行中的生成
    if ctx.state.val.busy {
      ctx.tasks.val[i] = { ..t, next_run: now + 60000.0 }
      changed = true
      continue
    }
    desktop_tasks_run(ctx, i)
    changed = true
  }
  if changed {
    desktop_tasks_save(ctx)
  }
}

///|
/// 按 '\n' 拆分行（保序，不含换行符）。
fn desktop_tasks_lines(text : String) -> Array[String] {
  let out : Array[String] = []
  let sb = StringBuilder()
  for ch in text {
    if ch == '\n' {
      out.push(sb.to_string())
      let _ = sb.reset()
    } else {
      sb.write_char(ch)
    }
  }
  out.push(sb.to_string())
  out
}

///|
/// 点击/拖拽位置 → 字段光标（内容字段按行拆分；日期/时间/名称单行）。
fn desktop_tasks_caret_at(
  text : String,
  r : @primitives.Rect,
  position : @primitives.Point,
) -> Int {
  if !text.contains("\n") {
    return desktop_measured_index_at_x(
      text,
      position.x() - (r.left() + 10.0),
      SMALL_SIZE,
    )
  }
  let lines = desktop_tasks_lines(text)
  let mut li = ((position.y() - r.top() - 8.0) / LINE_HEIGHT).to_int()
  let max_li = lines.length() - 1
  if li < 0 {
    li = 0
  }
  if li > max_li {
    li = max_li
  }
  let mut base = 0
  for i in 0..<li {
    // +1 为换行符本身
    base = base + lines[i].length() + 1
  }
  base + desktop_measured_index_at_x(lines[li], position.x() - (r.left() + 10.0), SMALL_SIZE)
}

///|
/// 字段光标 → (x, y) 屏幕坐标（相对字段矩形内部偏移已含）。
fn desktop_tasks_caret_xy(
  text : String,
  caret : Int,
  r : @primitives.Rect,
) -> (Double, Double) {
  let pos = desktop_clamp_index(text, caret)
  if !text.contains("\n") {
    let x = r.left() + 10.0 + desktop_measured_prefix_width(text, pos, SMALL_SIZE)
    return (x, r.top() + 8.0)
  }
  let lines = desktop_tasks_lines(text)
  let mut li = 0
  let mut base = 0
  for i, ln in lines {
    if pos <= base + ln.length() {
      li = i
      break
    }
    base = base + ln.length() + 1
    li = i + 1
  }
  if li > lines.length() - 1 {
    li = lines.length() - 1
    base = 0
    for i in 0..<li {
      base = base + lines[i].length() + 1
    }
  }
  let in_line = (pos - base).clamp(min=0, max=lines[li].length())
  let x = r.left() +
  10.0 +
  desktop_measured_prefix_width(lines[li], in_line, SMALL_SIZE)
  let y = r.top() + 8.0 + li.to_double() * LINE_HEIGHT
  (x, y)
}

///|
/// 任务目标工作区：
/// - ws_idx 0「默认工作区」= 设置里保存的默认工作区（不可用时回落 exe 目录）；
/// - ws_idx 1「当前工作区」= 触发时当前会话的有效工作区。
fn desktop_tasks_pick_workdir(ctx : DesktopCtx, ws_idx : Int) -> String {
  if ws_idx != 0 {
    let idx = ctx.state.val.active_session
    let wd = desktop_effective_session_workdir(ctx, idx)
    if wd != "" && wd != "." && !desktop_is_drive_root(wd) {
      return wd
    }
  }
  let def = ctx.ui.val.workdir.trim().to_owned()
  if def != "" && def != "." && !desktop_is_drive_root(def) &&
    @mooncoder.js_is_dir(def) {
    return def
  }
  ctx.exe_dir
}

///|
/// 选择任务要写入的会话，返回 (会话下标, 会话 id)。
/// exec_idx 0「新建会话并复用」：首次创建后把会话 id 记在任务里，后续复用；
/// exec_idx 1「新建会话」：每次都新建。
fn desktop_tasks_target_session(
  ctx : DesktopCtx,
  t : AutomTask,
) -> (Int, Int) {
  let st = ctx.state.val
  let mut idx = -1
  if t.exec_idx == 0 && t.session_id > 0 {
    for i, s in st.sessions {
      if s.id == t.session_id {
        idx = i
      }
    }
  }
  let wd = desktop_tasks_pick_workdir(ctx, t.ws_idx)
  if idx >= 0 {
    // 复用会话时也按本次配置重新绑定工作区。
    st.sessions[idx].workdir = wd
    return (idx, st.sessions[idx].id)
  }
  let title = if t.name.trim() == "" { "⏱ 自动化任务" } else { "⏱ " + t.name }
  let s = desktop_session_new(title, 0, "", wd)
  st.sessions.push(s)
  (st.sessions.length() - 1, s.id)
}

///|
/// 执行一条自动化任务：把任务内容作为用户消息发出。
///
/// 不打断用户当前编辑：先切到任务会话提交，再切回原会话并恢复输入框/附件/
/// 滚动位置；后续流式回调按 task_session_id 写回任务会话（与手动切换会话后
/// 后台生成完全同一条路径）。
fn desktop_tasks_run(ctx : DesktopCtx, idx : Int) -> Unit {
  let t = ctx.tasks.val[idx]
  if t.content.trim() == "" {
    return
  }
  let (target, target_id) = desktop_tasks_target_session(ctx, t)
  if target < 0 || target >= ctx.state.val.sessions.length() {
    return
  }
  // 快照当前编辑状态，提交后原样恢复。
  let st0 = ctx.state.val
  let old_idx = st0.active_session
  let old_input = st0.input
  let old_caret = st0.input_caret
  let old_anchor = st0.input_anchor
  let old_row = st0.input_view_row
  let old_manual = st0.input_view_manual
  let old_manual_caret = st0.input_manual_caret
  let old_attachments = st0.attachments
  let old_scroll = st0.scroll
  if old_idx != target {
    desktop_switch_session(ctx, target, hint=false)
  }
  ctx.state.val = {
    ..ctx.state.val,
    input: t.content,
    input_caret: t.content.length(),
    input_anchor: t.content.length(),
    attachments: [],
  }
  desktop_submit(ctx)
  // 回到用户原本的会话与编辑状态（任务在后台继续生成）。
  if old_idx >= 0 && old_idx < ctx.state.val.sessions.length() && old_idx != target {
    desktop_switch_session(ctx, old_idx, hint=false)
  }
  ctx.state.val = {
    ..ctx.state.val,
    input: old_input,
    input_caret: old_caret,
    input_anchor: old_anchor,
    input_view_row: old_row,
    input_view_manual: old_manual,
    input_manual_caret: old_manual_caret,
    attachments: old_attachments,
    scroll: old_scroll,
  }
  let now = @mooncoder.js_now_ms()
  // 重复：0 仅一次 → 已结束；1 每天 / 2 每周 → 在当前计划时间上加周期。
  // 时区偏移固定（无夏令时），epoch 直接加 24h/7d 即可保持本地时刻；
  // 应用关闭错过多个周期时跳过错过的周期，不补跑历史。
  let mut status = t.status
  let mut next = 0.0
  let period = match t.repeat_idx {
    1 => 86400000.0
    2 => 604800000.0
    _ => 0.0
  }
  if period <= 0.0 {
    status = 2
  } else {
    let base = if t.next_run > 0.0 { t.next_run } else { now }
    let mut n = base + period
    while n <= now {
      n = n + period
    }
    next = n
  }
  ctx.tasks.val[idx] = {
    ..t,
    session_id: target_id,
    status,
    last_run: now,
    next_run: next,
  }
  ctx.dirty.val = true
}
