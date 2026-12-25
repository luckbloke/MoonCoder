// 会话内文件改动追踪：桌面端在 write_file / edit 工具执行前后读取文件内容，
// 计算类似 OpenCode 的逐行 diff，并随消息一起持久化、在文稿区折叠展示。
//
// 数据与算法都放在这里（纯函数为主，便于白盒测试），渲染和工具回调只调用
// 这里的辅助函数。

///|
/// diff 中的一行：context（未变）/ add（新增）/ del（删除）/ meta（省略标记）。
priv struct DiffLine {
  kind : String
  old_no : Int
  new_no : Int
  text : String
}

///|
/// 一次工具调用产生的文件改动。
priv struct FileDiff {
  path : String // 相对工作区的展示路径（统一 / 分隔）
  abs_path : String // 绝对路径（用于刷新已打开的文件预览）
  tool : String // write_file / edit
  additions : Int
  deletions : Int
  expanded : Bool // 默认折叠，点击头部展开
  lines : Array[DiffLine]
}

///|
/// 工具执行前暂存的文件快照，等工具返回成功后计算 diff。
priv struct PendingFileEdit {
  abs_path : String
  display_path : String
  tool : String
  before : String
  existed : Bool
}

///|
const DIFF_MAX_LCS_CELLS : Int = 400000
const DIFF_MAX_INPUT_LINES : Int = 4000
const DIFF_CONTEXT_LINES : Int = 3
const DIFF_MAX_LINES : Int = 400
const DIFF_LINE_PERSIST_CAP : Int = 1200
const DIFF_MAX_PER_MSG : Int = 40

///|
fn desktop_diff_split_lines(text : String) -> Array[String] {
  let lines : Array[String] = []
  let sb = StringBuilder()
  for ch in text {
    if ch == '\n' {
      lines.push(sb.to_string())
      sb.reset()
    } else if ch != '\r' {
      sb.write_char(ch)
    }
  }
  let last = sb.to_string()
  if last != "" {
    lines.push(last)
  } else if text.length() > 0 && !text.has_suffix("\n") {
    lines.push("")
  }
  lines
}

///|
fn desktop_diff_pad_no(n : Int) -> String {
  if n <= 0 {
    return "    "
  }
  let s = n.to_string()
  if s.length() >= 4 {
    s
  } else {
    let mut out = s
    let mut k = s.length()
    while k < 4 {
      out = " " + out
      k += 1
    }
    out
  }
}

///|
/// diff 行在文稿中的纯文本表示：旧行号 / 新行号 + 增删符号 + 原文。
fn desktop_diff_line_display(line : DiffLine) -> String {
  match line.kind {
    "add" =>
      desktop_diff_pad_no(line.old_no) +
      " " +
      desktop_diff_pad_no(line.new_no) +
      " +" +
      line.text
    "del" =>
      desktop_diff_pad_no(line.old_no) +
      " " +
      desktop_diff_pad_no(line.new_no) +
      " -" +
      line.text
    "meta" => line.text
    _ =>
      desktop_diff_pad_no(line.old_no) +
      " " +
      desktop_diff_pad_no(line.new_no) +
      "  " +
      line.text
  }
}

///|
fn desktop_diff_raw_line(kind : String, old_no : Int, new_no : Int, text : String) -> DiffLine {
  DiffLine::{ kind, old_no, new_no, text }
}

///|
/// 通用 LCS 行 diff；输入过大时退化为「公共前后缀 + 中间整段删/增」，
/// 保证大文件也不会卡住 UI。
fn desktop_diff_build_lines(
  old_lines : Array[String],
  new_lines : Array[String],
) -> (Array[DiffLine], Int, Int) {
  let n = old_lines.length()
  let m = new_lines.length()
  let ops : Array[DiffLine] = []
  let mut additions = 0
  let mut deletions = 0
  let use_lcs = n <= DIFF_MAX_INPUT_LINES && m <= DIFF_MAX_INPUT_LINES &&
    n * m <= DIFF_MAX_LCS_CELLS
  if use_lcs {
    let dp : Array[Array[Int]] = []
    for _ in 0..<(n + 1) {
      dp.push(Array::make(m + 1, 0))
    }
    let mut i = n - 1
    while i >= 0 {
      let mut j = m - 1
      while j >= 0 {
        if old_lines[i] == new_lines[j] {
          dp[i][j] = dp[i + 1][j + 1] + 1
        } else {
          let a = dp[i + 1][j]
          let b = dp[i][j + 1]
          dp[i][j] = if a >= b { a } else { b }
        }
        j -= 1
      }
      i -= 1
    }
    let mut oi = 0
    let mut ni = 0
    while oi < n || ni < m {
      if oi < n && ni < m && old_lines[oi] == new_lines[ni] {
        ops.push(desktop_diff_raw_line("ctx", oi + 1, ni + 1, old_lines[oi]))
        oi += 1
        ni += 1
      } else if oi < n && (ni >= m || dp[oi + 1][ni] >= dp[oi][ni + 1]) {
        ops.push(desktop_diff_raw_line("del", oi + 1, 0, old_lines[oi]))
        deletions += 1
        oi += 1
      } else {
        ops.push(desktop_diff_raw_line("add", 0, ni + 1, new_lines[ni]))
        additions += 1
        ni += 1
      }
    }
  } else {
    let mut prefix = 0
    while prefix < n && prefix < m && old_lines[prefix] == new_lines[prefix] {
      ops.push(desktop_diff_raw_line("ctx", prefix + 1, prefix + 1, old_lines[prefix]))
      prefix += 1
    }
    let mut suffix = 0
    while suffix < n - prefix && suffix < m - prefix &&
      old_lines[n - 1 - suffix] == new_lines[m - 1 - suffix] {
      suffix += 1
    }
    let old_end = n - suffix
    let new_end = m - suffix
    let mut oi = prefix
    while oi < old_end {
      ops.push(desktop_diff_raw_line("del", oi + 1, 0, old_lines[oi]))
      deletions += 1
      oi += 1
    }
    let mut ni = prefix
    while ni < new_end {
      ops.push(desktop_diff_raw_line("add", 0, ni + 1, new_lines[ni]))
      additions += 1
      ni += 1
    }
    let mut k = 0
    while k < suffix {
      let oi2 = old_end + k
      let ni2 = new_end + k
      ops.push(desktop_diff_raw_line("ctx", oi2 + 1, ni2 + 1, old_lines[oi2]))
      k += 1
    }
  }
  // 只保留改动附近若干行上下文；远离改动的区段折叠为一行「…」。
  let keep = Array::make(ops.length(), false)
  let mut idx = 0
  while idx < ops.length() {
    if ops[idx].kind != "ctx" {
      let lo = (idx - DIFF_CONTEXT_LINES).clamp(min=0, max=ops.length() - 1)
      let hi = (idx + DIFF_CONTEXT_LINES).clamp(min=0, max=ops.length() - 1)
      let mut k = lo
      while k <= hi {
        keep[k] = true
        k += 1
      }
    }
    idx += 1
  }
  let pruned : Array[DiffLine] = []
  let mut skipped = false
  let mut seen_kept = false
  idx = 0
  while idx < ops.length() {
    if keep[idx] {
      if skipped && seen_kept {
        pruned.push(desktop_diff_raw_line("meta", 0, 0, "…"))
      }
      skipped = false
      seen_kept = true
      pruned.push(ops[idx])
    } else {
      skipped = true
    }
    idx += 1
  }
  if pruned.length() > DIFF_MAX_LINES {
    let cut = pruned[:DIFF_MAX_LINES].to_owned()
    cut.push(desktop_diff_raw_line("meta", 0, 0, "…（diff 已截断）"))
    (cut, additions, deletions)
  } else {
    (pruned, additions, deletions)
  }
}

///|
/// 纯函数：计算 old_text -> new_text 的行级 diff。无变化时 lines 为空。
fn desktop_diff_compute(
  old_text : String,
  new_text : String,
) -> (Array[DiffLine], Int, Int) {
  if old_text == new_text {
    return ([], 0, 0)
  }
  let old_lines = desktop_diff_split_lines(old_text)
  let new_lines = desktop_diff_split_lines(new_text)
  desktop_diff_build_lines(old_lines, new_lines)
}

///|
fn desktop_diff_truncate_line(s : String) -> String {
  if s.length() <= DIFF_LINE_PERSIST_CAP {
    s
  } else {
    @mooncoder.js_substr(s, 0, DIFF_LINE_PERSIST_CAP) + "…"
  }
}

///|
/// 序列化一条 diff（不含 expanded；展开状态仅内存）。落盘时限制行数。
fn desktop_diff_write_json(sb : StringBuilder, d : FileDiff) -> Unit {
  sb.write_string("{\"path\":")
  sb.write_string(@mooncoder.json_escape(d.path))
  sb.write_string(",\"abs\":")
  sb.write_string(@mooncoder.json_escape(d.abs_path))
  sb.write_string(",\"tool\":")
  sb.write_string(@mooncoder.json_escape(d.tool))
  sb.write_string(",\"add\":")
  sb.write_string(d.additions.to_string())
  sb.write_string(",\"del\":")
  sb.write_string(d.deletions.to_string())
  sb.write_string(",\"lines\":[")
  let limit = if d.lines.length() > DIFF_MAX_LINES {
    DIFF_MAX_LINES
  } else {
    d.lines.length()
  }
  let mut i = 0
  while i < limit {
    let ln = d.lines[i]
    if i > 0 {
      sb.write_string(",")
    }
    sb.write_string("{\"k\":")
    sb.write_string(@mooncoder.json_escape(ln.kind))
    if ln.old_no > 0 {
      sb.write_string(",\"o\":")
      sb.write_string(ln.old_no.to_string())
    }
    if ln.new_no > 0 {
      sb.write_string(",\"n\":")
      sb.write_string(ln.new_no.to_string())
    }
    sb.write_string(",\"t\":")
    sb.write_string(@mooncoder.json_escape(desktop_diff_truncate_line(ln.text)))
    sb.write_string("}")
    i += 1
  }
  sb.write_string("]}")
}

///|
/// 反序列化一条 diff；字段不合法时返回 None（丢弃这一条，不影响整条消息）。
fn desktop_diff_from_json(j : @json.Json) -> FileDiff? {
  match j {
    @json.Object(m) => {
      let mut path = ""
      match m.get("path") {
        Some(@json.String(s)) => path = s
        _ => ()
      }
      let mut abs_path = ""
      match m.get("abs") {
        Some(@json.String(s)) => abs_path = s
        _ => ()
      }
      let mut tool = ""
      match m.get("tool") {
        Some(@json.String(s)) => tool = s
        _ => ()
      }
      let mut additions = 0
      match m.get("add") {
        Some(@json.Number(n, ..)) =>
          if n >= 0.0 && n <= 1000000.0 {
            additions = n.to_int()
          }
        _ => ()
      }
      let mut deletions = 0
      match m.get("del") {
        Some(@json.Number(n, ..)) =>
          if n >= 0.0 && n <= 1000000.0 {
            deletions = n.to_int()
          }
        _ => ()
      }
      let lines : Array[DiffLine] = []
      match m.get("lines") {
        Some(@json.Array(items)) =>
          for it in items {
            if lines.length() >= DIFF_MAX_LINES {
              break
            }
            match it {
              @json.Object(lm) => {
                let mut kind = "ctx"
                match lm.get("k") {
                  Some(@json.String(s)) => kind = s
                  _ => ()
                }
                let mut old_no = 0
                match lm.get("o") {
                  Some(@json.Number(n, ..)) =>
                    if n >= 0.0 && n <= 1000000.0 {
                      old_no = n.to_int()
                    }
                  _ => ()
                }
                let mut new_no = 0
                match lm.get("n") {
                  Some(@json.Number(n, ..)) =>
                    if n >= 0.0 && n <= 1000000.0 {
                      new_no = n.to_int()
                    }
                  _ => ()
                }
                let mut text = ""
                match lm.get("t") {
                  Some(@json.String(s)) => text = s
                  _ => ()
                }
                lines.push(DiffLine::{ kind, old_no, new_no, text })
              }
              _ => ()
            }
          }
        _ => ()
      }
      if path == "" || lines.length() == 0 {
        None
      } else {
        Some(FileDiff::{
          path,
          abs_path,
          tool,
          additions,
          deletions,
          expanded: false,
          lines,
        })
      }
    }
    _ => None
  }
}

///|
/// 消息的 diffs 序列化（用于持久化与影子指纹）。
fn desktop_msg_diffs_json(diffs : Array[FileDiff]) -> String {
  let sb = StringBuilder()
  sb.write_string("[")
  let mut i = 0
  while i < diffs.length() && i < DIFF_MAX_PER_MSG {
    if i > 0 {
      sb.write_string(",")
    }
    desktop_diff_write_json(sb, diffs[i])
    i += 1
  }
  sb.write_string("]")
  sb.to_string()
}

///|
fn desktop_diff_fingerprint(diffs : Array[FileDiff]) -> Int {
  Hash::hash(desktop_msg_diffs_json(diffs)).to_int()
}

///|
/// JSON 参数里取字符串值。
fn desktop_diff_arg_string(args : String, key : String) -> String? {
  let parsed : @json.Json? = try {
    Some(@json.parse(args))
  } catch {
    _ => None
  }
  match parsed {
    Some(@json.Object(m)) =>
      match m.get(key) {
        Some(@json.String(s)) => Some(s)
        _ => None
      }
    _ => None
  }
}

///|
fn desktop_diff_ascii_letter(s : String) -> Bool {
  let mut ok = false
  for ch in s {
    let c = ch.to_int()
    if (c >= 65 && c <= 90) || (c >= 97 && c <= 122) {
      ok = true
    }
  }
  ok
}

///|
fn desktop_diff_is_abs_path(p : String) -> Bool {
  if p.length() == 0 {
    return false
  }
  if p.has_prefix("/") || p.has_prefix("\\") {
    return true
  }
  p.length() >= 2 &&
  @mooncoder.js_substr(p, 1, 1) == ":" &&
  desktop_diff_ascii_letter(@mooncoder.js_substr(p, 0, 1))
}

///|
fn desktop_diff_norm_sep(p : String) -> String {
  p.replace_all(old="\\", new="/")
}

///|
fn desktop_diff_relative_path(abs : String, workdir : String) -> String {
  let a = desktop_diff_norm_sep(abs)
  let w = desktop_diff_norm_sep(workdir.trim().to_owned())
  if w == "" || w == "." {
    return a
  }
  let mut base = w
  while base.length() > 1 && base.has_suffix("/") {
    base = @mooncoder.js_substr(base, 0, base.length() - 1)
  }
  let la = desktop_ascii_lower(a)
  let lb = desktop_ascii_lower(base)
  if la == lb {
    return ""
  }
  if la.has_prefix(lb + "/") {
    @mooncoder.js_substr(a, base.length() + 1, a.length() - base.length() - 1)
  } else {
    a
  }
}

///|
/// 工具调用前读取旧内容；只跟踪 write_file / edit。
fn desktop_diff_prepare(
  workdir : String,
  tool : String,
  args : String,
) -> PendingFileEdit? {
  if tool != "write_file" && tool != "edit" {
    return None
  }
  let path = match desktop_diff_arg_string(args, "path") {
    Some(p) => p.trim().to_owned()
    None => return None
  }
  if path == "" {
    return None
  }
  let abs = if desktop_diff_is_abs_path(path) {
    path
  } else if workdir != "" {
    desktop_join_path(workdir, path)
  } else {
    path
  }
  let existed = @mooncoder.js_path_exists(abs) && !@mooncoder.js_is_dir(abs)
  let before = if existed { @mooncoder.js_read_file(abs) } else { "" }
  // js_read_file 失败时返回以 ERROR 开头的伪内容：不把错误文本当文件内容比较。
  if existed && before.has_prefix("ERROR") {
    return None
  }
  Some(PendingFileEdit::{
    abs_path: abs,
    display_path: desktop_diff_relative_path(abs, workdir),
    tool,
    before,
    existed,
  })
}

///|
/// 工具执行后读取新内容并生成 diff；失败 / 无变化返回 None。
fn desktop_diff_finish(pending : PendingFileEdit, result : String) -> FileDiff? {
  if !result.has_prefix("OK") {
    return None
  }
  let exists = @mooncoder.js_path_exists(pending.abs_path) &&
    !@mooncoder.js_is_dir(pending.abs_path)
  if !exists {
    return None
  }
  let after = @mooncoder.js_read_file(pending.abs_path)
  if after.has_prefix("ERROR") {
    return None
  }
  if !pending.existed && after == "" {
    return None
  }
  if after == pending.before {
    return None
  }
  let (lines, additions, deletions) = desktop_diff_compute(pending.before, after)
  if lines.length() == 0 {
    return None
  }
  Some(FileDiff::{
    path: pending.display_path,
    abs_path: pending.abs_path,
    tool: pending.tool,
    additions,
    deletions,
    expanded: false,
    lines,
  })
}

///|
/// 往消息上挂一条 diff：同文件同工具的最新改动直接替换旧的（避免同一轮里
/// 反复写同一文件刷屏），最多保留 DIFF_MAX_PER_MSG 条。
fn desktop_msg_push_diff(msg : ChatMsg, diff : FileDiff) -> Unit {
  let mut i = 0
  while i < msg.diffs.length() {
    if msg.diffs[i].abs_path == diff.abs_path && msg.diffs[i].tool == diff.tool {
      let keep = msg.diffs[i].expanded
      msg.diffs[i] = FileDiff::{
        path: diff.path,
        abs_path: diff.abs_path,
        tool: diff.tool,
        additions: diff.additions,
        deletions: diff.deletions,
        expanded: keep,
        lines: diff.lines,
      }
      return
    }
    i += 1
  }
  if msg.diffs.length() >= DIFF_MAX_PER_MSG {
    ignore(msg.diffs.remove(0))
  }
  msg.diffs.push(diff)
}
