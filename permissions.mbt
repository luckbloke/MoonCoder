// 权限规则引擎：基于子命令 / 外部目录的 allow / ask / deny 规则。
//
// 用户规则来自：
//   - mooncoder-ui.json 的 permissions.rules（字符串数组）
//   - <workdir>\.mooncoder\permissions.json
// 组织级 Policies 来自：
//   - <exe_dir>\mooncoder-policies.json
//   - <workdir>\.mooncoder\policies.json
// Policies 只能收紧：其中的 allow 规则会被忽略，只会追加 ask / deny。
// 多条规则按顺序求值，最后一条命中的规则生效。

///|
pub struct PermissionRule {
  effect : String // allow / ask / deny
  tool : String // run_command / run_script / path / 其它工具名 / *
  pattern : String
}

///|
pub fn PermissionRule::make(
  effect : String,
  tool : String,
  pattern : String,
) -> PermissionRule {
  { effect, tool, pattern }
}

///|
pub struct PermissionEval {
  decision : String // "" / allow / ask / deny
  reason : String
}

///|
fn perm_lower(s : String) -> String {
  lower_ascii_string(s)
}

///|
fn perm_trim(s : String) -> String {
  s.trim().to_owned()
}

///|
fn perm_split_ws(s : String) -> Array[String] {
  let out : Array[String] = []
  let n = s.length()
  let sb = StringBuilder()
  let mut has = false
  let mut i = 0
  while i < n {
    let c = s.code_unit_at(i).to_int()
    if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D {
      if has {
        out.push(sb.to_string())
        sb.reset()
        has = false
      }
    } else {
      sb.write_char(s.code_unit_at(i).unsafe_to_char())
      has = true
    }
    i += 1
  }
  if has {
    out.push(sb.to_string())
  }
  out
}

///|
/// 解析一条紧凑规则字符串：`"<effect> <tool> <pattern...>"`。
/// 例：`"deny run_command rm -rf"`、`"ask path outside"`、`"allow run_script scripts\\"`。
pub fn parse_permission_rule(s : String) -> PermissionRule? {
  let parts = perm_split_ws(perm_trim(s))
  if parts.length() < 2 {
    return None
  }
  let effect = perm_lower(parts[0])
  if effect != "allow" && effect != "ask" && effect != "deny" {
    return None
  }
  let tool = perm_lower(parts[1])
  if tool == "" {
    return None
  }
  let pattern = if parts.length() >= 3 {
    let sb = StringBuilder()
    let mut i = 2
    while i < parts.length() {
      if i > 2 {
        sb.write_char(' ')
      }
      sb.write_string(parts[i])
      i += 1
    }
    sb.to_string()
  } else {
    "*"
  }
  Some(PermissionRule::make(effect, tool, pattern))
}

///|
pub fn parse_permission_rule_strings(lines : Array[String]) -> Array[PermissionRule] {
  let out : Array[PermissionRule] = []
  for line in lines {
    match parse_permission_rule(line) {
      Some(r) => out.push(r)
      None => ()
    }
  }
  out
}

///|
fn parse_rule_json_value(v : @json.Json) -> PermissionRule? {
  match v {
    @json.String(s) => parse_permission_rule(s)
    @json.Object(o) =>
      {
        let effect = match o.get("effect") {
          Some(@json.String(s)) => perm_lower(perm_trim(s))
          _ => ""
        }
        let tool = match o.get("tool") {
          Some(@json.String(s)) => perm_lower(perm_trim(s))
          _ => ""
        }
        let pattern = match o.get("pattern") {
          Some(@json.String(s)) => perm_trim(s)
          _ => "*"
        }
        if (effect == "allow" || effect == "ask" || effect == "deny") &&
          tool != "" {
          Some(PermissionRule::make(effect, tool, pattern))
        } else {
          None
        }
      }
    _ => None
  }
}

///|
/// 解析规则 JSON：支持 `{"rules":[...]}` 或顶层数组；元素可以是字符串或对象。
pub fn parse_permission_rules_json(
  content : String,
  is_policy~ : Bool = false,
) -> Array[PermissionRule] {
  let out : Array[PermissionRule] = []
  let trimmed = content.trim().to_owned()
  if trimmed == "" || trimmed.has_prefix("ERROR") {
    return out
  }
  let parsed : @json.Json = try @json.parse(trimmed) catch { _ => return out }
  let items : Array[@json.Json] = match parsed {
    @json.Array(a) => a
    @json.Object(o) =>
      match o.get("rules") {
        Some(@json.Array(a)) => a
        _ => []
      }
    _ => []
  }
  for item in items {
    match parse_rule_json_value(item) {
      Some(r) =>
        // Policies 只收紧：丢弃 allow。
        if !(is_policy && r.effect == "allow") {
          out.push(r)
        }
      None => ()
    }
  }
  out
}

///|
pub fn load_permission_rules_file(
  path : String,
  is_policy~ : Bool = false,
) -> Array[PermissionRule] {
  if path == "" || !js_path_exists(path) {
    return []
  }
  parse_permission_rules_json(js_read_file(path), is_policy~)
}

// ---- 命令扫描器 ----

///|
pub struct CommandScan {
  segments : Array[String]
  paths : Array[String]
}

///|
fn scan_segments_into(cmd : String, out : Array[String], depth : Int) -> Unit {
  if depth > 2 {
    return
  }
  let n = cmd.length()
  let sb = StringBuilder()
  let mut quote = 0
  let flush = fn() {
    let seg = sb.to_string().trim().to_owned()
    sb.reset()
    if seg == "" {
      return
    }
    let mut clean = seg
    if clean.has_prefix("@") {
      clean = clean[1:].to_owned()
    }
    out.push(clean)
    let low = perm_lower(clean)
    if low.has_prefix("cmd /c ") {
      scan_segments_into(clean[7:].to_owned(), out, depth + 1)
    } else if low.has_prefix("cmd.exe /c ") {
      scan_segments_into(clean[11:].to_owned(), out, depth + 1)
    } else if low.has_prefix("cmd /d /c ") {
      scan_segments_into(clean[10:].to_owned(), out, depth + 1)
    }
  }
  let mut i = 0
  while i < n {
    let cu = cmd.code_unit_at(i)
    let c = cu.to_int()
    if c == 0x22 {
      quote = 1 - quote
      sb.write_char(cu.unsafe_to_char())
    } else if quote == 0 &&
      (c == 0x26 || c == 0x7C || c == 0x0A || c == 0x0D || c == 0x3B) {
      flush()
    } else {
      sb.write_char(cu.unsafe_to_char())
    }
    i += 1
  }
  flush()
}

///|
fn looks_like_path_token(tok : String) -> Bool {
  let t = tok.trim().to_owned()
  if t == "" {
    return false
  }
  let n = t.length()
  if n >= 3 {
    let c0 = t.code_unit_at(0).to_int()
    let c1 = t.code_unit_at(1).to_int()
    let alpha = (c0 >= 0x41 && c0 <= 0x5A) || (c0 >= 0x61 && c0 <= 0x7A)
    if alpha && c1 == 0x3A && (t.code_unit_at(2).to_int() == 0x5C ||
      t.code_unit_at(2).to_int() == 0x2F) {
      return true
    }
  }
  t == ".." || t == "." || t.has_prefix("\\\\") || t.has_prefix("\\") ||
  t.has_prefix("/") || t.has_prefix("./") || t.has_prefix(".\\") ||
  t.has_prefix("..\\") || t.has_prefix("../") || t.contains("..\\") ||
  t.contains("../")
}

///|
/// 按空白拆 token，双引号内的内容保持为一个 token（去掉引号字符）。
fn split_cmd_tokens(s : String) -> Array[String] {
  let out : Array[String] = []
  let sb = StringBuilder()
  let mut has = false
  let mut quote = false
  let n = s.length()
  let mut i = 0
  while i < n {
    let cu = s.code_unit_at(i)
    let c = cu.to_int()
    if c == 0x22 {
      quote = !quote
      has = true
    } else if !quote && (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) {
      if has {
        out.push(sb.to_string())
        sb.reset()
        has = false
      }
    } else {
      sb.write_char(cu.unsafe_to_char())
      has = true
    }
    i += 1
  }
  if has {
    out.push(sb.to_string())
  }
  out
}

///|
fn token_path_candidates(tok : String, out : Array[String]) -> Unit {
  let t = tok.trim().to_owned()
  if t == "" {
    return
  }
  let mut clean = t
  // 去重定向前缀：>file、>>file、<file、2>file、1>>file
  let mut strip = true
  while strip {
    strip = false
    for pfx in [">>", "2>>", "1>>", ">", "<", "2>", "1>"] {
      if clean.has_prefix(pfx) {
        clean = clean[pfx.length():].to_owned()
        strip = true
      }
    }
  }
  if clean.length() >= 2 && clean.has_prefix("\"") && clean.has_suffix("\"") {
    clean = clean[1:clean.length() - 1].to_owned()
  }
  if looks_like_path_token(clean) {
    out.push(clean)
  }
  // --dir=D:\foo 这类参数：取 = 后面的部分
  let eq = clean.find("=")
  match eq {
    Some(idx) =>
      if idx + 1 < clean.length() {
        let tail = clean[idx + 1:].to_owned()
        if looks_like_path_token(tail) {
          out.push(tail)
        }
      }
    None => ()
  }
}

///|
fn scan_paths_into(segments : Array[String], out : Array[String]) -> Unit {
  for seg in segments {
    let tokens = split_cmd_tokens(seg)
    for tok in tokens {
      token_path_candidates(tok, out)
    }
  }
}

///|
/// 扫描一条 shell 命令：拆出子命令段（& | && || 换行 ; 以及 cmd /c 内层）
/// 与像路径的 token（绝对路径 / 根路径 / 含 ..）。
pub fn scan_command(cmd : String) -> CommandScan {
  let segments : Array[String] = []
  scan_segments_into(cmd, segments, 0)
  let paths : Array[String] = []
  scan_paths_into(segments, paths)
  { segments, paths }
}

///|
fn scan_command_text(cmd : String) -> Array[String] {
  let out : Array[String] = []
  let scan = scan_command(cmd)
  for seg in scan.segments {
    out.push(seg)
  }
  out
}

// ---- 规则匹配 ----

///|
fn perm_pattern_lower(pattern : String) -> String {
  let p = if is_windows() {
    perm_trim(pattern).replace_all(old="/", new="\\")
  } else {
    perm_trim(pattern)
  }
  if is_windows() { perm_lower(p) } else { p }
}

///|
fn norm_path_key(p : String) -> String {
  let n = norm_path(p)
  if is_windows() { perm_lower(n) } else { n }
}

///|
fn cmd_prefix_match(segment : String, pattern : String) -> Bool {
  let seg = if is_windows() {
    perm_lower(perm_trim(segment).replace_all(old="/", new="\\"))
  } else {
    perm_trim(segment)
  }
  let pat = perm_pattern_lower(pattern)
  if pat == "*" || pat == "" {
    return true
  }
  if seg == pat {
    return true
  }
  if seg.has_prefix(pat) && seg.length() > pat.length() {
    let next = seg.code_unit_at(pat.length()).to_int()
    if next == 0x20 || next == 0x09 {
      return true
    }
  }
  false
}

///|
fn path_prefix_match(candidate : String, pattern : String, cwd : String) -> Bool {
  let pat_raw = perm_trim(pattern)
  if pat_raw == "*" || pat_raw == "" {
    return true
  }
  if perm_lower(pat_raw) == "outside" {
    return cwd != "" && !path_within_root(cwd, candidate)
  }
  let pat_resolved = resolve_tool_path_in(pat_raw, cwd)
  let c = norm_path_key(candidate)
  let p = norm_path_key(pat_resolved)
  if c == p {
    return true
  }
  let sep = if is_windows() { "\\" } else { "/" }
  if p.has_suffix("\\") || p.has_suffix("/") {
    c.has_prefix(p)
  } else {
    c.has_prefix(p + sep)
  }
}

///|
fn tool_name_matches(rule_tool : String, name : String) -> Bool {
  rule_tool == "*" || rule_tool == name
}

///|
fn args_path_candidates(name : String, args_json : String, cwd : String) -> Array[String] {
  let out : Array[String] = []
  let args = parse_args(args_json)
  match name {
    "run_command" =>
      match string_arg(args, "command") {
        Some(cmd) => {
          let scan = scan_command(cmd)
          for tok in scan.paths {
            out.push(resolve_tool_path_in(tok, cwd))
          }
        }
        None => ()
      }
    "run_script" =>
      match string_arg(args, "path") {
        Some(p) => {
          out.push(resolve_tool_path_in(p, cwd))
          match parse_string_array_arg(args, "args") {
            Ok(xs) =>
              for x in xs {
                if looks_like_path_token(x) {
                  out.push(resolve_tool_path_in(x, cwd))
                }
              }
            Err(_) => ()
          }
        }
        None => ()
      }
    "grep" | "glob" => {
      let p = match string_arg(args, "path") {
        Some(v) => v
        None => "."
      }
      out.push(resolve_tool_path_in(p, cwd))
    }
    _ =>
      match string_arg(args, "path") {
        Some(p) => out.push(resolve_tool_path_in(p, cwd))
        None => ()
      }
  }
  out
}

///|
fn rule_matches(
  rule : PermissionRule,
  name : String,
  args_json : String,
  cwd : String,
  candidates : Array[String],
) -> Bool {
  if rule.tool == "path" {
    for c in candidates {
      if path_prefix_match(c, rule.pattern, cwd) {
        return true
      }
    }
    return false
  }
  if !tool_name_matches(rule.tool, name) {
    return false
  }
  if perm_trim(rule.pattern) == "*" {
    return true
  }
  let args = parse_args(args_json)
  match name {
    "run_command" =>
      match string_arg(args, "command") {
        Some(cmd) => {
          for seg in scan_command_text(cmd) {
            if cmd_prefix_match(seg, rule.pattern) {
              return true
            }
          }
          // 也允许直接匹配完整命令
          cmd_prefix_match(cmd, rule.pattern)
        }
        None => false
      }
    "run_script" =>
      match string_arg(args, "path") {
        Some(p) => {
          let rp = resolve_tool_path_in(p, cwd)
          path_prefix_match(rp, rule.pattern, cwd) ||
          cmd_prefix_match(rp, rule.pattern) ||
          cmd_prefix_match(script_interpreter_label(rp), rule.pattern)
        }
        None => false
      }
    _ => {
      let path_opt = match name {
        "grep" | "glob" =>
          Some(
            match string_arg(args, "path") {
              Some(v) => v
              None => "."
            },
          )
        _ => string_arg(args, "path")
      }
      match path_opt {
        Some(p) => {
          let rp = resolve_tool_path_in(p, cwd)
          path_prefix_match(rp, rule.pattern, cwd)
        }
        None =>
          match string_arg(args, "command") {
            Some(c) => cmd_prefix_match(c, rule.pattern)
            None => false
          }
      }
    }
  }
}

///|
fn eval_rule_list(
  rules : Array[PermissionRule],
  name : String,
  args_json : String,
  cwd : String,
  candidates : Array[String],
) -> PermissionEval {
  let mut decision = ""
  let mut reason = ""
  for r in rules {
    if r.effect == "allow" && rule_matches(r, name, args_json, cwd, candidates) {
      decision = "allow"
      reason = "\{r.effect} \{r.tool} \{r.pattern}"
    } else if rule_matches(r, name, args_json, cwd, candidates) {
      decision = r.effect
      reason = "\{r.effect} \{r.tool} \{r.pattern}"
    }
  }
  { decision, reason }
}

///|
/// 求值权限：用户规则与 Policies 分别按「最后命中生效」，再合并：
/// Policy deny 永远优先；Policy ask 至少为 ask（即使 user allow）；Policy allow 不生效。
pub fn evaluate_permission(
  name : String,
  args_json : String,
  cwd : String,
  user_rules : Array[PermissionRule],
  policy_rules : Array[PermissionRule],
) -> PermissionEval {
  let candidates = args_path_candidates(name, args_json, cwd)
  let user = eval_rule_list(user_rules, name, args_json, cwd, candidates)
  // Policies 只收紧：其中的 allow 永不参与求值（即使调用方直接传入）。
  let mut policy_tight = ""
  let mut policy_reason = ""
  for r in policy_rules {
    if r.effect != "allow" &&
      rule_matches(r, name, args_json, cwd, candidates) {
      policy_tight = r.effect
      policy_reason = "\{r.effect} \{r.tool} \{r.pattern}"
    }
  }
  if policy_tight == "deny" {
    { decision: "deny", reason: "Policies: " + policy_reason }
  } else if user.decision == "deny" {
    { decision: "deny", reason: "规则: " + user.reason }
  } else if policy_tight == "ask" {
    { decision: "ask", reason: "Policies: " + policy_reason }
  } else if user.decision != "" {
    { decision: user.decision, reason: "规则: " + user.reason }
  } else {
    { decision: "", reason: "" }
  }
}

// ---- 全局规则（CLI 同步路径 / 未显式传参时兜底）----

///|
let g_user_rules : Ref[Array[PermissionRule]] = Ref([])

///|
let g_policy_rules : Ref[Array[PermissionRule]] = Ref([])

///|
pub fn set_permission_rules(
  user : Array[PermissionRule],
  policy : Array[PermissionRule],
) -> Unit {
  // Policies 只收紧：防御性过滤 allow
  let tight : Array[PermissionRule] = []
  for r in policy {
    if r.effect != "allow" {
      tight.push(r)
    }
  }
  g_user_rules.val = user
  g_policy_rules.val = tight
}

///|
pub fn current_user_rules() -> Array[PermissionRule] {
  g_user_rules.val
}

///|
pub fn current_policy_rules() -> Array[PermissionRule] {
  g_policy_rules.val
}

///|
/// 从工作区与程序目录加载规则文件：(user, policy)。
pub fn load_permission_rules_for_dirs(
  workdir : String,
  exe_dir : String,
) -> (Array[PermissionRule], Array[PermissionRule]) {
  let user : Array[PermissionRule] = []
  if workdir != "" {
    for r in load_permission_rules_file(
      join_path(join_path(workdir, ".mooncoder"), "permissions.json"),
    ) {
      user.push(r)
    }
  }
  if exe_dir != "" {
    for r in load_permission_rules_file(join_path(exe_dir, "permissions.json")) {
      user.push(r)
    }
  }
  let policy : Array[PermissionRule] = []
  if exe_dir != "" {
    for r in load_permission_rules_file(
      join_path(exe_dir, "mooncoder-policies.json"),
      is_policy=true,
    ) {
      policy.push(r)
    }
  }
  if workdir != "" {
    for r in load_permission_rules_file(
      join_path(join_path(workdir, ".mooncoder"), "policies.json"),
      is_policy=true,
    ) {
      policy.push(r)
    }
  }
  (user, policy)
}

///|
/// 合并用户配置字符串规则与目录规则并写入全局规则。
pub fn load_permission_rules_into_global(
  workdir : String,
  exe_dir : String,
  extra_user : Array[String],
) -> Unit {
  let (file_user, policy) = load_permission_rules_for_dirs(workdir, exe_dir)
  let user : Array[PermissionRule] = []
  for r in parse_permission_rule_strings(extra_user) {
    user.push(r)
  }
  for r in file_user {
    user.push(r)
  }
  set_permission_rules(user, policy)
}

///|
/// 把权限判定渲染成给模型看的拒绝/确认原因。
pub fn permission_denied_message(name : String, eval : PermissionEval) -> String {
  if eval.reason == "" {
    "ERROR: 权限规则拒绝执行 \{name}"
  } else {
    "ERROR: 权限规则拒绝执行 \{name}（\{eval.reason}）"
  }
}
