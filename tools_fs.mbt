// Built-in tools: path resolution, file read/edit, glob and grep.

///|
/// 把模型传入的相对路径解析到当前工作目录（tool_cwd）。绝对路径原样返回。
/// 以前 list_dir(".") / read_file("src/x.mbt") 直接相对进程 cwd，
/// 启动目录与工作区不一致时会列出盘符根或错误目录。
fn resolve_tool_path(p : String) -> String {
  resolve_tool_path_in(p, tool_cwd())
}

///|
/// 有效工作目录：显式 workdir 优先，否则进程级 tool_cwd（仅 CLI 兜底）。
fn pick_cwd(workdir : String) -> String {
  if workdir != "" {
    workdir
  } else {
    tool_cwd()
  }
}

///|
/// 路径规范化（仅用于边界比较）：统一分隔符、消解 . / ..、忽略尾分隔符。
/// 手写扫描而不用 split：split 返回 StringView，跨临时字符串使用时内容不可靠。
fn norm_path(p : String) -> String {
  let segs : Array[String] = []
  let n = p.length()
  let mut start = 0
  let mut i = 0
  while i <= n {
    let is_sep = if i == n {
      true
    } else {
      let cu = p.code_unit_at(i).to_int()
      cu == 0x5C || cu == 0x2F // '\\' 或 '/'
    }
    if is_sep {
      if i > start {
        let seg = js_substr(p, start, i - start).trim().to_owned()
        if seg == ".." {
          if segs.length() > 0 {
            let _ = segs.pop()
          }
        } else if seg != "." && seg != "" {
          segs.push(seg)
        }
      }
      start = i + 1
    }
    i = i + 1
  }
  let sb = StringBuilder()
  let sep = if is_windows() { '\u{5C}' } else { '/' }
  for idx, seg in segs {
    if idx > 0 {
      sb.write_char(sep)
    }
    sb.write_string(seg)
  }
  sb.to_string()
}

///|
/// 工作区边界：解析后的路径必须落在 root 之内（root 为空表示不限）。
/// 用于 write_file 等写操作，防止模型用 .. 或绝对路径越界写盘（审计 P1-3）。
fn path_within_root(root : String, path : String) -> Bool {
  if root == "" {
    return true
  }
  let win = is_windows()
  let sep = if win { "\\" } else { "/" }
  let r = norm_path(root)
  let r = if win { r.to_lower() } else { r }
  if r == "" {
    return true
  }
  let p = norm_path(path)
  let p = if win { p.to_lower() } else { p }
  p == r || p.has_prefix(r + sep)
}

///|
/// 同上，但接收未解析的原始路径。
pub fn path_allowed(workdir : String, p : String) -> Bool {
  let root = pick_cwd(workdir)
  if root == "" {
    return true
  }
  path_within_root(root, resolve_tool_path_in(p, root))
}

///|
fn resolve_tool_path_in(p : String, cwd : String) -> String {
  // cwd 为空表示“未显式指定”：退回进程级 tool_cwd（CLI 兜底），
  // 避免桌面并行执行者与 CLI 行为分叉。
  let dir = if cwd != "" { cwd } else { tool_cwd() }
  let path = p.trim().to_owned()
  if path == "" || path == "." {
    return if dir == "" { path } else { dir }
  }
  let n = path.length()
  let mut is_abs = false
  if is_windows() && n >= 2 {
    let c0 = path.code_unit_at(0).to_int()
    let c1 = path.code_unit_at(1).to_int()
    let alpha = (c0 >= 0x41 && c0 <= 0x5A) || (c0 >= 0x61 && c0 <= 0x7A)
    if alpha && c1 == 0x3A {
      is_abs = true
    }
  }
  if is_windows() {
    if path.has_prefix("\\\\") || path.has_prefix("\\") || path.has_prefix("/") {
      is_abs = true
    }
  } else if path.has_prefix("/") {
    is_abs = true
  }
  if is_abs || dir == "" {
    path
  } else if dir.has_suffix("\\") || dir.has_suffix("/") {
    dir + path
  } else if is_windows() {
    dir + "\\" + path
  } else {
    dir + "/" + path
  }
}

///|
/// 参数解析：可选整数（缺省/类型不符返回 None）。
fn int_arg_opt(args : @json.Json, key : String) -> Int? {
  match args {
    @json.Object(map) =>
      match map.get(key) {
        Some(@json.Number(n, ..)) => Some(n.to_int())
        _ => None
      }
    _ => None
  }
}

///|
/// 展示用路径：位于工作区内时转为相对路径（统一 / 分隔），否则原样规范化。
fn display_tool_path(p : String, cwd : String) -> String {
  let np = norm_path(p)
  let nc = norm_path(cwd)
  let rel = if nc != "" && path_within_root(cwd, p) {
    let sep = if is_windows() { "\\" } else { "/" }
    if np == nc {
      ""
    } else {
      let base = if nc.has_suffix(sep) { nc } else { nc + sep }
      if is_windows() {
        if np.to_lower().has_prefix(base.to_lower()) {
          np[base.length():].to_owned()
        } else {
          np
        }
      } else if np.has_prefix(base) {
        np[base.length():].to_owned()
      } else {
        np
      }
    }
  } else {
    np
  }
  rel.replace_all(old="\\", new="/")
}

///|
/// 按行拆分文本（去掉行尾 \r；末尾换行不产生额外空行）。
fn split_text_lines(text : String) -> Array[String] {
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
  if last != "" || (text.length() > 0 && !text.has_suffix("\n")) {
    lines.push(last)
  }
  lines
}

///|
/// 读取文本文件；offset/limit 均未指定时返回原文，否则按行号切片返回。
fn read_file_lines(
  path : String,
  offset_opt : Int?,
  limit_opt : Int?,
) -> String {
  if !js_path_exists(path) {
    return "ERROR: 文件不存在: " + path
  }
  if js_is_dir(path) {
    return "ERROR: 路径是目录: " + path
  }
  let content = js_read_file(path)
  if offset_opt is None && limit_opt is None {
    return content
  }
  let lines = split_text_lines(content)
  let total = lines.length()
  if total == 0 {
    return "（空文件）"
  }
  let start = match offset_opt {
    Some(v) => if v < 1 { 1 } else { v }
    None => 1
  }
  let limit = match limit_opt {
    Some(v) => v.clamp(min=1, max=2000)
    None => 200
  }
  if start > total {
    return "ERROR: offset \{start} 超过文件总行数 \{total}"
  }
  let end = (start + limit - 1).clamp(min=start, max=total)
  let sb = StringBuilder()
  sb.write_string("[\{path} 行 \{start}-\{end} / 共 \{total} 行]\n")
  let mut i = start - 1
  while i < end {
    sb.write_string((i + 1).to_string())
    sb.write_string(": ")
    sb.write_string(lines[i])
    sb.write_char('\n')
    i += 1
  }
  if end < total {
    sb.write_string("…（还有 \{total - end} 行，可用 offset=\{end + 1} 继续读取）")
  }
  sb.to_string()
}

///|
fn count_text_occurrences(text : String, needle : String) -> Int {
  if needle == "" {
    return 0
  }
  let n = text.length()
  let m = needle.length()
  let mut count = 0
  let mut i = 0
  while i + m <= n {
    if text[i:i + m] == needle {
      count += 1
      i += m
    } else {
      i += 1
    }
  }
  count
}

///|
/// 替换字面量匹配；返回 (新文本, 替换次数)。
fn replace_text_occurrences(
  text : String,
  old_s : String,
  new_s : String,
  all : Bool,
) -> (String, Int) {
  let sb = StringBuilder()
  let n = text.length()
  let m = old_s.length()
  let mut pos = 0
  let mut search = 0
  let mut count = 0
  while search + m <= n {
    if text[search:search + m] == old_s {
      if pos < search {
        sb.write_string(text[pos:search].to_owned())
      }
      sb.write_string(new_s)
      search += m
      pos = search
      count += 1
      if !all {
        break
      }
    } else {
      search += 1
    }
  }
  if pos < n {
    sb.write_string(text[pos:n].to_owned())
  }
  (sb.to_string(), count)
}

///|
fn edit_file_impl(
  path : String,
  old_s : String,
  new_s : String,
  replace_all : Bool,
) -> String {
  if old_s == "" {
    return "ERROR: old_string 不能为空"
  }
  if !js_path_exists(path) {
    return "ERROR: 文件不存在: " + path
  }
  if js_is_dir(path) {
    return "ERROR: 路径是目录: " + path
  }
  let content = js_read_file(path)
  if content.has_prefix("ERROR: 无法读取文件") {
    return content
  }
  let mut old_use = old_s
  let mut new_use = new_s
  let mut count = count_text_occurrences(content, old_use)
  // Windows 文件常见 CRLF，而模型从 read_file 行切片看到的是 LF。
  // 精确匹配失败时按文件行尾回退一次，替换文本也保持相同行尾。
  if count == 0 && old_s.contains("\n") && !old_s.contains("\r\n") &&
    content.contains("\r\n") {
    let alt_old = old_s.replace_all(old="\n", new="\r\n")
    let alt_count = count_text_occurrences(content, alt_old)
    if alt_count > 0 {
      old_use = alt_old
      new_use = new_s
        .replace_all(old="\r\n", new="\n")
        .replace_all(old="\n", new="\r\n")
      count = alt_count
    }
  }
  if count == 0 {
    return "ERROR: 未找到 old_string（请先用 read_file 确认原文，包含空白与换行）"
  }
  if count > 1 && !replace_all {
    return "ERROR: old_string 在文件中出现 \{count} 次，请提供更多上下文使其唯一，或设置 replace_all=true"
  }
  let (updated, replaced) = replace_text_occurrences(content, old_use, new_use, replace_all)
  if !js_write_file_ok(path, updated) {
    return "ERROR: 写入失败: " + path
  }
  "OK: 已修改 \{path}（替换 \{replaced} 处）"
}

///|
fn basename_of_path(p : String) -> String {
  let n = p.length()
  let mut start = 0
  let mut i = 0
  while i < n {
    let c = p.code_unit_at(i).to_int()
    if c == 0x2F || c == 0x5C {
      start = i + 1
    }
    i += 1
  }
  if start < n {
    p[start:n].to_owned()
  } else {
    p
  }
}

///|
fn normalize_glob_pattern(pattern : String) -> String {
  let mut p = pattern.trim().to_owned().replace_all(old="\\", new="/")
  while p.has_prefix("./") {
    p = p[2:].to_owned()
  }
  p
}

///|
fn is_regex_meta_code(c : Int) -> Bool {
  c == 0x5C || // \
  c == 0x2E || // .
  c == 0x2B || // +
  c == 0x28 || // (
  c == 0x29 || // )
  c == 0x7C || // |
  c == 0x5E || // ^
  c == 0x24 || // $
  c == 0x5B || // [
  c == 0x5D || // ]
  c == 0x7D // }
}

///|
/// 把 glob 片段转换为正则表达式源码（支持 *、?、**、{a,b}）。
fn glob_fragment_to_regex(pat : String) -> String {
  let sb = StringBuilder()
  let n = pat.length()
  let mut i = 0
  while i < n {
    let c = pat.code_unit_at(i).to_int()
    if c == 0x2A {
      // '*'
      if i + 1 < n && pat.code_unit_at(i + 1).to_int() == 0x2A {
        // '**'
        if i + 2 < n && pat.code_unit_at(i + 2).to_int() == 0x2F {
          sb.write_string("(?:.*/)?")
          i += 3
        } else {
          sb.write_string(".*")
          i += 2
        }
      } else {
        sb.write_string("[^/]*")
        i += 1
      }
    } else if c == 0x3F {
      // '?'
      sb.write_string("[^/]")
      i += 1
    } else if c == 0x7B {
      // '{a,b}'
      let mut depth = 1
      let mut j = i + 1
      let mut found = -1
      while j < n {
        let cj = pat.code_unit_at(j).to_int()
        if cj == 0x7B {
          depth += 1
        } else if cj == 0x7D {
          depth -= 1
          if depth == 0 {
            found = j
            break
          }
        }
        j += 1
      }
      if found >= 0 {
        let inner = pat[i + 1:found].to_owned()
        let alts : Array[String] = []
        let ab = StringBuilder()
        let mut ad = 0
        let mut k = 0
        let in_len = inner.length()
        while k < in_len {
          let ck = inner.code_unit_at(k).to_int()
          if ck == 0x7B {
            ad += 1
            ab.write_char('{')
          } else if ck == 0x7D {
            ad -= 1
            ab.write_char('}')
          } else if ck == 0x2C && ad == 0 {
            alts.push(ab.to_string())
            ab.reset()
          } else {
            ab.write_char(inner.code_unit_at(k).unsafe_to_char())
          }
          k += 1
        }
        alts.push(ab.to_string())
        sb.write_string("(?:")
        for idx, alt in alts {
          if idx > 0 {
            sb.write_char('|')
          }
          sb.write_string(glob_fragment_to_regex(alt))
        }
        sb.write_char(')')
        i = found + 1
      } else {
        sb.write_string("\\{")
        i += 1
      }
    } else if is_regex_meta_code(c) {
      sb.write_char('\\')
      sb.write_char(pat.code_unit_at(i).unsafe_to_char())
      i += 1
    } else {
      sb.write_char(pat.code_unit_at(i).unsafe_to_char())
      i += 1
    }
  }
  sb.to_string()
}

///|
/// 编译 glob 模式；返回 (正则, 是否只匹配文件名)。模式无 / 时只匹配 basename。
fn compile_glob(pattern : String) -> (@string.Regex?, Bool) {
  let pat = normalize_glob_pattern(pattern)
  let basename_only = !pat.contains("/")
  let src = "^(?:" + glob_fragment_to_regex(pat) + ")$"
  let rx = try @string.Regex::Regex(src[:]) catch {
    _ => return (None, basename_only)
  }
  (Some(rx), basename_only)
}

///|
fn is_ignored_dir_name(name : String) -> Bool {
  match name.to_lower() {
    ".git"
    | ".hg"
    | ".svn"
    | ".mooncakes"
    | ".mooncoder"
    | "node_modules"
    | "__pycache__"
    | ".venv"
    | "venv"
    | "target"
    | "dist"
    | "build"
    | "_build"
    | ".next"
    | ".cache"
    | "vendor" => true
    _ => false
  }
}

///|
/// 递归收集文件相对路径（/ 分隔）；跳过常见依赖/构建目录，带深度与数量上限。
fn collect_files(root : String, max_files : Int) -> Array[String] {
  let out : Array[String] = []
  let stack_abs : Array[String] = [root]
  let stack_rel : Array[String] = [""]
  let stack_depth : Array[Int] = [0]
  while stack_abs.length() > 0 && out.length() < max_files {
    let idx = stack_abs.length() - 1
    let dir = stack_abs[idx]
    let rel = stack_rel[idx]
    let depth = stack_depth[idx]
    ignore(stack_abs.pop())
    ignore(stack_rel.pop())
    ignore(stack_depth.pop())
    let listing = js_list_dir(dir)
    if listing.has_prefix("ERROR: 目录不存在或无法读取") {
      continue
    }
    for entry in listing.split("\n") {
      let name = entry.to_owned().trim().to_owned()
      if name == "" || name == "." || name == ".." {
        continue
      }
      let full = join_path(dir, name)
      let rel_path = if rel == "" { name } else { rel + "/" + name }
      if js_is_dir(full) {
        if depth < 20 && !is_ignored_dir_name(name) {
          stack_abs.push(full)
          stack_rel.push(rel_path)
          stack_depth.push(depth + 1)
        }
      } else {
        out.push(rel_path)
        if out.length() >= max_files {
          break
        }
      }
    }
  }
  out
}

///|
fn glob_impl(
  pattern : String,
  search_path : String,
  max_results : Int,
  cwd : String,
) -> String {
  if pattern.trim() == "" {
    return "ERROR: 缺少参数 pattern"
  }
  let root = resolve_tool_path_in(search_path, cwd)
  if !js_path_exists(root) {
    return "ERROR: 路径不存在: " + root
  }
  if !js_is_dir(root) {
    return "ERROR: 路径不是目录: " + root
  }
  let (rx_opt, basename_only) = compile_glob(pattern)
  let rx = match rx_opt {
    Some(r) => r
    None => return "ERROR: glob 模式无效: " + pattern
  }
  let files = collect_files(root, 20000)
  let matches : Array[String] = []
  let mut total = 0
  for rel in files {
    let target = if basename_only { basename_of_path(rel) } else { rel }
    if rx.execute(target[:]) is Some(_) {
      total += 1
      if matches.length() < max_results {
        matches.push(display_tool_path(join_path(root, rel), cwd))
      }
    }
  }
  if matches.length() == 0 {
    return "未找到匹配文件（模式 \{pattern}）"
  }
  let sb = StringBuilder()
  for idx, m in matches {
    if idx > 0 {
      sb.write_char('\n')
    }
    sb.write_string(m)
  }
  if total > matches.length() {
    sb.write_string(
      "\n…（共找到 \{total} 个，仅显示前 \{matches.length()} 个，可用 max_results 调整）",
    )
  }
  sb.to_string()
}

///|
/// 把常见 PCRE 简写（\w \W \d \D \s \S）翻译为 MoonBit POSIX 正则支持的写法。
/// 保留 \n/\t 等其他转义以及已转义的 \\w；字符类内部的简写只展开为字符集片段，
/// 取反简写 \W/\D/\S 在字符类内不具备可移植写法，保留原样交给编译器报错。
fn normalize_pcre_shorthands(pattern : String) -> String {
  let sb = StringBuilder()
  let n = pattern.length()
  let mut i = 0
  let mut in_class = false
  while i < n {
    let c = pattern.code_unit_at(i).to_int()
    if c == 0x5C && i + 1 < n {
      let nxt = pattern.code_unit_at(i + 1).to_int()
      if nxt == 0x77 {
        // \w
        if in_class { sb.write_string("A-Za-z0-9_") } else { sb.write_string("[A-Za-z0-9_]") }
        i += 2
      } else if nxt == 0x64 {
        // \d
        if in_class { sb.write_string("0-9") } else { sb.write_string("[0-9]") }
        i += 2
      } else if nxt == 0x73 {
        // \s
        if in_class { sb.write_string("[:space:]") } else { sb.write_string("[[:space:]]") }
        i += 2
      } else if nxt == 0x57 && !in_class {
        // \W
        sb.write_string("[^A-Za-z0-9_]")
        i += 2
      } else if nxt == 0x44 && !in_class {
        // \D
        sb.write_string("[^0-9]")
        i += 2
      } else if nxt == 0x53 && !in_class {
        // \S
        sb.write_string("[^[:space:]]")
        i += 2
      } else {
        sb.write_char('\\')
        sb.write_char(pattern.code_unit_at(i + 1).unsafe_to_char())
        i += 2
      }
    } else if c == 0x5B {
      // '['：字符类内部出现的 POSIX 类 [:name:] 整体跳过，避免误判内层 ']'。
      if in_class && i + 1 < n && pattern.code_unit_at(i + 1).to_int() == 0x3A {
        sb.write_char('[')
        i += 1
        while i < n {
          let ci = pattern.code_unit_at(i).to_int()
          sb.write_char(pattern.code_unit_at(i).unsafe_to_char())
          i += 1
          if ci == 0x5D && i >= 2 &&
            pattern.code_unit_at(i - 2).to_int() == 0x3A {
            break
          }
        }
      } else {
        in_class = true
        sb.write_char('[')
        i += 1
      }
    } else if c == 0x5D && in_class {
      in_class = false
      sb.write_char(']')
      i += 1
    } else {
      sb.write_char(pattern.code_unit_at(i).unsafe_to_char())
      i += 1
    }
  }
  sb.to_string()
}

///|
fn grep_impl(
  pattern : String,
  search_path : String,
  include_glob : String,
  literal : Bool,
  case_insensitive : Bool,
  max_results : Int,
  cwd : String,
) -> String {
  if pattern == "" {
    return "ERROR: 缺少参数 pattern"
  }
  let mut regex_opt : @string.Regex? = None
  if !literal {
    let normalized = normalize_pcre_shorthands(pattern)
    let pat_expr = if case_insensitive { "(?i:" + normalized + ")" } else { normalized }
    let compiled : Result[@string.Regex, String] = try {
      Ok(@string.Regex::Regex(pat_expr[:]))
    } catch {
      e => Err("\{e}")
    }
    match compiled {
      Ok(r) => regex_opt = Some(r)
      Err(msg) =>
        return "ERROR: 正则表达式无效: " + msg +
        "。提示：grep 使用 POSIX 正则（\\w/\\d/\\s 等会自动转换）；其余不支持的语法请改用 POSIX 字符类，或设置 literal:true 按字面量搜索。"
    }
  }
  let line_match : (String) -> Bool = if literal {
    if case_insensitive {
      let lp = pattern.to_lower()
      fn(line) { line.to_lower().contains(lp) }
    } else {
      let p0 = pattern
      fn(line) { line.contains(p0) }
    }
  } else {
    let rx = match regex_opt {
      Some(r) => r
      None => return "ERROR: 正则表达式无效"
    }
    fn(line) { rx.execute(line[:]) is Some(_) }
  }
  let inc_pat = include_glob.trim().to_owned()
  let mut include_rx : @string.Regex? = None
  let mut include_basename = false
  if inc_pat != "" {
    let (rx_opt, basename_only) = compile_glob(inc_pat)
    include_basename = basename_only
    include_rx = match rx_opt {
      Some(r) => Some(r)
      None => return "ERROR: include glob 模式无效: " + include_glob
    }
  }
  let include_ok = fn(rel_path : String) -> Bool {
    match include_rx {
      None => true
      Some(rx) => {
        let target = if include_basename {
          basename_of_path(rel_path)
        } else {
          rel_path
        }
        rx.execute(target[:]) is Some(_)
      }
    }
  }
  let target = resolve_tool_path_in(search_path, cwd)
  if !js_path_exists(target) {
    return "ERROR: 路径不存在: " + target
  }
  let full_files : Array[String] = []
  if js_is_dir(target) {
    for rel in collect_files(target, 5000) {
      if include_ok(rel) {
        full_files.push(join_path(target, rel))
      }
    }
  } else if include_ok(basename_of_path(target)) {
    full_files.push(target)
  }
  let results : Array[String] = []
  let mut hit_limit = false
  for full in full_files {
    if results.length() >= max_results {
      hit_limit = true
      break
    }
    if js_path_size(full) > 2 * 1024 * 1024 {
      continue
    }
    let content = js_read_file(full)
    if content == "" || content.has_prefix("ERROR: 无法读取文件") ||
      content.contains("\u{0000}") {
      continue
    }
    let shown = display_tool_path(full, cwd)
    let lines = split_text_lines(content)
    let mut line_idx = 0
    for line in lines {
      line_idx += 1
      if line_match(line) {
        if results.length() >= max_results {
          hit_limit = true
          break
        }
        let clipped = if line.length() > 400 {
          substr_by_code(line, 0, 400) + "…"
        } else {
          line
        }
        results.push(shown + ":" + line_idx.to_string() + ": " + clipped)
      }
    }
    if hit_limit {
      break
    }
  }
  if results.length() == 0 {
    return "未找到匹配项（模式 \{pattern}）"
  }
  let sb = StringBuilder()
  for idx, r in results {
    if idx > 0 {
      sb.write_char('\n')
    }
    sb.write_string(r)
  }
  if hit_limit {
    sb.write_string(
      "\n…（结果已达到 max_results=\{max_results} 上限，可能还有更多匹配）",
    )
  }
  sb.to_string()
}
