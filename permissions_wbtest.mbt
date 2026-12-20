// 白盒测试：权限规则解析、命令扫描、最后命中与组织 Policies 只收紧。

///|
fn perm_test_rule(s : String) -> PermissionRule {
  match parse_permission_rule(s) {
    Some(r) => r
    None => abort("invalid permission rule: " + s)
  }
}

///|
fn perm_test_rules(lines : Array[String]) -> Array[PermissionRule] {
  parse_permission_rule_strings(lines)
}

///|
fn perm_test_cmd_args(command : String) -> String {
  "{\"command\":" + json_escape(command) + "}"
}

///|
fn perm_test_write_args(path : String) -> String {
  "{\"path\":" + json_escape(path) + ",\"content\":\"x\"}"
}

///|
fn perm_test_has_path(paths : Array[String], wanted : String) -> Bool {
  for p in paths {
    if p == wanted {
      return true
    }
  }
  false
}

///|
test "permission rules parse compact and JSON forms" {
  let r = perm_test_rule("  Deny  run_command  rd /s /q  ")
  assert_eq(r.effect, "deny")
  assert_eq(r.tool, "run_command")
  assert_eq(r.pattern, "rd /s /q")
  let star = perm_test_rule("allow write_file")
  assert_eq(star.effect, "allow")
  assert_eq(star.tool, "write_file")
  assert_eq(star.pattern, "*")
  assert_true(parse_permission_rule("bogus run_command x") is None)
  assert_true(parse_permission_rule("deny") is None)
  assert_true(parse_permission_rule("") is None)
  let user = parse_permission_rules_json(
    "{\"rules\":[\"allow run_command echo\",{\"effect\":\"ask\",\"tool\":\"write_file\",\"pattern\":\"outside\"}]}",
  )
  assert_eq(user.length(), 2)
  assert_eq(user[0].effect, "allow")
  assert_eq(user[1].effect, "ask")
  assert_eq(user[1].tool, "write_file")
  assert_eq(user[1].pattern, "outside")
  let top = parse_permission_rules_json("[\"deny run_command del\"]")
  assert_eq(top.length(), 1)
  assert_eq(top[0].effect, "deny")
  // Policies：allow 一律丢弃，只保留 ask / deny
  let policy = parse_permission_rules_json(
    "{\"rules\":[\"allow run_command echo\",\"ask write_file outside\",{\"effect\":\"deny\",\"tool\":\"run_command\",\"pattern\":\"format\"}]}",
    is_policy=true,
  )
  assert_eq(policy.length(), 2)
  assert_eq(policy[0].effect, "ask")
  assert_eq(policy[1].effect, "deny")
  assert_eq(parse_permission_rules_json("", is_policy=true).length(), 0)
}

///|
test "command scanner splits subcommands and extracts paths" {
  let scan = scan_command(
    "echo ok & del /q \"D:\\secret dir\\a.txt\" | cmd /c rmdir /s D:\\other > D:\\redirect\\out.txt",
  )
  assert_true(scan.segments.length() >= 4)
  assert_true(perm_test_has_path(scan.paths, "D:\\secret dir\\a.txt"))
  assert_true(perm_test_has_path(scan.paths, "D:\\other"))
  assert_true(perm_test_has_path(scan.paths, "D:\\redirect\\out.txt"))
  let s2 = scan_command("a && b || c ; d\ne")
  assert_eq(s2.segments.length(), 5)
  let s3 = scan_command("echo \"a & b\" & dir")
  assert_eq(s3.segments.length(), 2)
  // 无空格的 PowerShell 风格重定向与 --dir= 路径也应提取
  let s4 = scan_command("echo x >D:\\outside\\log.txt & tool --dir=..\\up")
  assert_true(perm_test_has_path(s4.paths, "D:\\outside\\log.txt"))
  assert_true(perm_test_has_path(s4.paths, "..\\up"))
}

///|
test "permission evaluation matches subcommands last-hit and outside paths" {
  let cwd = if is_windows() { "D:\\work\\proj" } else { "/work/proj" }
  // 子命令拆分后匹配：后半段 del /q 命中 deny
  let args = perm_test_cmd_args("echo ok & del /q tmp.txt")
  let r1 = evaluate_permission(
    "run_command",
    args,
    cwd,
    perm_test_rules(["allow run_command echo", "deny run_command del /q"]),
    [],
  )
  assert_eq(r1.decision, "deny")
  // echo 的参数里出现 del 不应误判为 del 子命令
  let args_echo = perm_test_cmd_args("echo del /q")
  let r_echo = evaluate_permission(
    "run_command",
    args_echo,
    cwd,
    perm_test_rules(["deny run_command del /q"]),
    [],
  )
  assert_eq(r_echo.decision, "")
  // 最后命中生效
  let args_del = perm_test_cmd_args("del /q tmp.txt")
  let r2 = evaluate_permission(
    "run_command",
    args_del,
    cwd,
    perm_test_rules(["deny run_command del /q", "allow run_command del /q"]),
    [],
  )
  assert_eq(r2.decision, "allow")
  let r3 = evaluate_permission(
    "run_command",
    args_del,
    cwd,
    perm_test_rules(["allow run_command del /q", "deny run_command del /q"]),
    [],
  )
  assert_eq(r3.decision, "deny")
  // 外部路径：outside 匹配工作区外，工作区内不匹配
  let outside_args = perm_test_write_args(
    if is_windows() { "..\\outside\\a.txt" } else { "../outside/a.txt" },
  )
  let r4 = evaluate_permission(
    "write_file",
    outside_args,
    cwd,
    perm_test_rules(["ask path outside"]),
    [],
  )
  assert_eq(r4.decision, "ask")
  let inside_args = perm_test_write_args(
    if is_windows() { "src\\a.txt" } else { "src/a.txt" },
  )
  let r5 = evaluate_permission(
    "write_file",
    inside_args,
    cwd,
    perm_test_rules(["ask path outside"]),
    [],
  )
  assert_eq(r5.decision, "")
  // 目录前缀
  let secret_args = perm_test_write_args(
    if is_windows() { "..\\..\\secret\\a.txt" } else { "../../secret/a.txt" },
  )
  let secret_rule = if is_windows() {
    "deny path D:\\secret"
  } else {
    "deny path /secret"
  }
  let r6 = evaluate_permission(
    "write_file",
    secret_args,
    cwd,
    perm_test_rules([secret_rule]),
    [],
  )
  assert_eq(r6.decision, "deny")
  // cmd /c 内层命令也被扫描
  let nested = perm_test_cmd_args("cmd /c del /q tmp.txt")
  let r7 = evaluate_permission(
    "run_command",
    nested,
    cwd,
    perm_test_rules(["deny run_command del /q"]),
    [],
  )
  assert_eq(r7.decision, "deny")
  // run_command 重定向到外部路径也会被 path outside 捕获
  let redir = perm_test_cmd_args(
    if is_windows() { "echo x >D:\\outside\\log.txt" } else { "echo x >/outside/log.txt" },
  )
  let r8 = evaluate_permission(
    "run_command",
    redir,
    cwd,
    perm_test_rules(["deny path outside"]),
    [],
  )
  assert_eq(r8.decision, "deny")
}

///|
test "policies only tighten and override user rules" {
  let cwd = if is_windows() { "D:\\work\\proj" } else { "/work/proj" }
  let args = perm_test_cmd_args("echo ok")
  let allow_user = perm_test_rules(["allow run_command echo"])
  let deny_user = perm_test_rules(["deny run_command echo"])
  let ask_pol = perm_test_rules(["ask run_command echo"])
  let deny_pol = perm_test_rules(["deny run_command echo"])
  let allow_pol = perm_test_rules(["allow run_command echo"])
  // policy ask 覆盖 user allow
  let r1 = evaluate_permission("run_command", args, cwd, allow_user, ask_pol)
  assert_eq(r1.decision, "ask")
  assert_true(r1.reason.contains("Policies"))
  // policy deny 覆盖 user allow
  let r2 = evaluate_permission("run_command", args, cwd, allow_user, deny_pol)
  assert_eq(r2.decision, "deny")
  assert_true(r2.reason.contains("Policies"))
  // policy allow 被忽略：不会放宽 user 的 deny
  let r3 = evaluate_permission("run_command", args, cwd, deny_user, allow_pol)
  assert_eq(r3.decision, "deny")
  // 只有 policy allow 时不产生默认判定（保持默认行为）
  let r4 = evaluate_permission("run_command", args, cwd, [], allow_pol)
  assert_eq(r4.decision, "")
  // user deny 比 policy ask 更严格
  let r5 = evaluate_permission("run_command", args, cwd, deny_user, ask_pol)
  assert_eq(r5.decision, "deny")
  assert_true(r5.reason.contains("规则"))
  // set_permission_rules 也会过滤 policy 中的 allow
  set_permission_rules(
    allow_user,
    perm_test_rules(["allow run_command *", "deny run_command del"]),
  )
  assert_eq(current_policy_rules().length(), 1)
  assert_eq(current_policy_rules()[0].effect, "deny")
  set_permission_rules([], [])
}

///|
test "permission rule files load from workdir and exe dir" {
  let base = test_tmp_base("mooncoder-perm-files-test")
  let wd = test_path([base, "work"])
  let exe = test_path([base, "exe"])
  ensure_dir(test_path([wd, ".mooncoder"]))
  ensure_dir(exe)
  js_write_file(
    test_path([wd, ".mooncoder", "permissions.json"]),
    "{\"rules\":[\"allow run_command echo\",\"deny run_command del\"]}",
  )
  js_write_file(
    test_path([wd, ".mooncoder", "policies.json"]),
    "{\"rules\":[\"allow run_command echo\",\"deny run_command format\"]}",
  )
  js_write_file(
    test_path([exe, "mooncoder-policies.json"]),
    "{\"rules\":[\"ask path outside\"]}",
  )
  js_write_file(test_path([exe, "permissions.json"]), "[\"ask write_file *\"]")
  let (user, policy) = load_permission_rules_for_dirs(wd, exe)
  assert_eq(user.length(), 3)
  assert_eq(policy.length(), 2)
  let mut has_allow = false
  for r in policy {
    if r.effect == "allow" {
      has_allow = true
    }
  }
  assert_true(!has_allow)
  load_permission_rules_into_global(wd, exe, ["deny run_script *"])
  assert_eq(current_user_rules().length(), 4)
  assert_eq(current_policy_rules().length(), 2)
  set_permission_rules([], [])
}

///|
test "execute_tool enforces rules synchronously" {
  let cwd = if is_windows() { "D:\\work\\proj" } else { "/work/proj" }
  set_permission_rules([], [])
  set_permission_rules(perm_test_rules(["deny run_command echo secret"]), [])
  let out = execute_tool(
    ToolCall::make("p1", "run_command", perm_test_cmd_args("echo secret value")),
    workdir=cwd,
  )
  assert_true(out.contains("权限规则拒绝执行"))
  set_permission_rules(perm_test_rules(["ask write_file *"]), [])
  let out2 = execute_tool(
    ToolCall::make("p2", "write_file", perm_test_write_args("a.txt")),
    workdir=cwd,
  )
  assert_true(out2.contains("需要用户确认"))
  set_permission_rules([], [])
}

///|
async test "execute_tool_async applies rules before dangerous confirm" {
  let cwd = test_tmp_base("mooncoder-perm-async-test")
  // ask 强制确认
  let confirm_calls = Ref(0)
  let out = execute_tool_async(
    ToolCall::make("a1", "run_command", perm_test_cmd_args("echo rule-ask")),
    confirm=fn(_, _) {
      confirm_calls.val = confirm_calls.val + 1
      true
    },
    dangerous=[],
    workdir=cwd,
    rules=perm_test_rules(["ask run_command echo"]),
  )
  assert_eq(confirm_calls.val, 1)
  assert_true(out.contains("rule-ask"))
  // allow 跳过默认危险确认
  let confirm_calls2 = Ref(0)
  let out2 = execute_tool_async(
    ToolCall::make("a2", "run_command", perm_test_cmd_args("echo rule-allow")),
    confirm=fn(_, _) {
      confirm_calls2.val = confirm_calls2.val + 1
      true
    },
    dangerous=["run_command"],
    workdir=cwd,
    rules=perm_test_rules(["allow run_command echo"]),
  )
  assert_eq(confirm_calls2.val, 0)
  assert_true(out2.contains("rule-allow"))
  // deny 在确认前拒绝（完全权限模式也不会执行）
  let confirm_calls3 = Ref(0)
  let out3 = execute_tool_async(
    ToolCall::make("a3", "run_command", perm_test_cmd_args("echo rule-deny")),
    confirm=fn(_, _) {
      confirm_calls3.val = confirm_calls3.val + 1
      true
    },
    dangerous=["run_command"],
    workdir=cwd,
    rules=perm_test_rules(["deny run_command echo"]),
  )
  assert_eq(confirm_calls3.val, 0)
  assert_true(out3.contains("权限规则拒绝执行"))
  // Policies 只收紧：用户 allow + policy ask 仍确认
  let confirm_calls4 = Ref(0)
  let out4 = execute_tool_async(
    ToolCall::make("a4", "run_command", perm_test_cmd_args("echo rule-policy")),
    confirm=fn(_, _) {
      confirm_calls4.val = confirm_calls4.val + 1
      true
    },
    dangerous=[],
    workdir=cwd,
    rules=perm_test_rules(["allow run_command echo"]),
    policy_rules=perm_test_rules(["allow run_command echo", "ask run_command echo"]),
  )
  assert_eq(confirm_calls4.val, 1)
  assert_true(out4.contains("rule-policy"))
}
