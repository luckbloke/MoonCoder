// 工具执行前共享闸门：白名单、沙箱路径、权限规则与危险工具判定。
// 同步 `execute_tool` 与异步 `execute_tool_async` 共用同一套判定顺序，只在
// 「如何确认危险操作」上保留薄适配层（同步 fail-closed / 异步 await confirm）。

///|
/// 沙箱路径检查结果（与提示文案解耦，便于同步/异步各自格式化）。
priv enum SandboxViolation {
  NoWorkspace
  Outside(String, String) // (cwd, resolved_path)
}

///|
/// 共享工具的「放行上下文」：通过闸门后，由适配层决定如何执行与确认。
priv struct ToolPreflight {
  cwd : String
  plugin : PluginToolDef?
  user_rules : Array[PermissionRule]
  policy_rules : Array[PermissionRule]
  decision : String
  reason : String
  is_dangerous : Bool
  // 透传给嵌套工具执行（code_mode 的步骤必须继承同一套限制）。
  allowed_tools : Array[String]
  dangerous : Array[String]
}

///|
priv enum ToolGate {
  Proceed(ToolPreflight)
  Reject(String)
}

///|
/// 生效的权限规则：显式传入（含空但想覆盖全局？）时用传入值，否则回退全局规则。
/// 规则：只有 user 与 policy 都为空才回退全局，避免调用方显式传空意欲收紧时被绕过。
fn effective_permission_rule_sets(
  rules : Array[PermissionRule],
  policy_rules : Array[PermissionRule],
) -> (Array[PermissionRule], Array[PermissionRule]) {
  let use_global = rules.length() == 0 && policy_rules.length() == 0
  if use_global {
    (current_user_rules(), current_policy_rules())
  } else {
    (rules, policy_rules)
  }
}

///|
/// 需要做工作区边界检查的工具及其路径参数（grep/glob 缺省搜索 `"."`，同样受限）。
fn sandbox_checked_path(call : ToolCall) -> String? {
  let pre_args = parse_args(call.arguments)
  let maybe_path = match call.name {
    "read_file"
    | "write_file"
    | "edit"
    | "grep"
    | "glob"
    | "run_script"
    | "list_dir"
    | "path_exists"
    | "read_office_document"
    | "integration_send_file"
    | "feishu_send_file" => string_arg(pre_args, "path")
    _ => None
  }
  if maybe_path is None && (call.name == "grep" || call.name == "glob") {
    Some(".")
  } else {
    maybe_path
  }
}

///|
/// 受限模式下的路径边界检查：返回越界路径；允许时返回 None。
/// `cwd == ""` 时 `path_within_root` 按旧同步语义视为不限（旧同步路径在未
/// 配置工作区时放行路径工具）；异步路径的空工作区拒绝由 `require_workspace`
/// 在闸门入口统一处理，避免两套语义混淆。
fn sandbox_call_violation(call : ToolCall, cwd : String) -> SandboxViolation? {
  if cwd == "" {
    return None
  }
  match sandbox_checked_path(call) {
    Some(p) => {
      let rp = resolve_tool_path_in(p, cwd)
      if !path_within_root(cwd, rp) {
        Some(SandboxViolation::Outside(cwd, rp))
      } else {
        None
      }
    }
    None => None
  }
}

///|
/// 沙箱拒绝文案。同步路径沿用各工具既有文案（历史测试与 CLI 输出依赖）；
/// 异步受限模式（集成/多 Agent）统一为「受限模式只允许访问工作区内的路径」。
fn sandbox_violation_message(
  call_name : String,
  violation : SandboxViolation,
  sync_tool_specific : Bool,
) -> String {
  match violation {
    NoWorkspace => "ERROR: 受限模式未配置工作区，拒绝文件访问"
    Outside(cwd, rp) =>
      if !sync_tool_specific {
        "ERROR: 受限模式只允许访问工作区内的路径: " + rp
      } else {
        match call_name {
          "edit" =>
            "ERROR: 拒绝修改工作区之外的路径（工作区 " + cwd + "）: " + rp
          "write_file" =>
            "ERROR: 拒绝写入工作区之外的路径（工作区 " + cwd + "）: " + rp
          "grep" | "glob" =>
            "ERROR: 拒绝搜索工作区之外的路径（工作区 " + cwd + "）: " + rp
          "run_script" =>
            "ERROR: 拒绝运行工作区之外的脚本（工作区 " + cwd + "）: " + rp
          _ => "ERROR: 受限模式只允许访问工作区内的路径: " + rp
        }
      }
  }
}

///|
/// 共享工具闸门：白名单 → 沙箱 → 权限规则 → 插件/危险工具判定。
/// `deny` 直接拒绝；`ask` 由适配层处理（同步 fail-closed，异步走 confirm）；
/// `allow` 清除默认危险标记（规则显式放行不再要求确认）。
/// `require_workspace` 为 true 时（异步受限模式/集成入口），任何工具的沙箱
/// 检查都要求已配置工作区，空 cwd 直接拒绝；同步路径为 false，保留旧语义
/// （未配置工作区时不做边界拒绝）。
fn preflight_tool(
  call : ToolCall,
  workdir : String,
  allowed_tools : Array[String],
  sandbox_paths : Bool,
  dangerous : Array[String],
  rules : Array[PermissionRule],
  policy_rules : Array[PermissionRule],
  sync_sandbox_messages : Bool,
  require_workspace : Bool,
) -> ToolGate {
  let cwd = pick_cwd(workdir)
  // 集成/无人值守入口：先做工具白名单，再做路径边界（审计 P0-1）。
  if !tool_allowed(allowed_tools, call.name) {
    log_append("tool \{call.name} 不在允许列表，已拒绝")
    return ToolGate::Reject("ERROR: 当前受限模式不允许使用工具 " + call.name)
  }
  if sandbox_paths && require_workspace && cwd == "" {
    let msg = sandbox_violation_message(
      call.name,
      SandboxViolation::NoWorkspace,
      sync_sandbox_messages,
    )
    log_append("tool \{call.name} 未配置工作区，已拒绝: \{msg}")
    return ToolGate::Reject(msg)
  }
  if sandbox_paths {
    match sandbox_call_violation(call, cwd) {
      Some(violation) => {
        let msg = sandbox_violation_message(
          call.name,
          violation,
          sync_sandbox_messages,
        )
        if call.name == "run_script" {
          log_append("tool \{call.name} 工作区边界拒绝: \{msg}")
        } else {
          log_append("tool \{call.name} 越界访问被拒绝: \{msg}")
        }
        return ToolGate::Reject(msg)
      }
      None => ()
    }
  }
  // 权限规则：用户规则 + 组织 Policies（Policies 只收紧）。
  let (eff_rules, eff_policy) = effective_permission_rule_sets(rules, policy_rules)
  let perm_eval = evaluate_permission(
    call.name,
    call.arguments,
    cwd,
    eff_rules,
    eff_policy,
  )
  if perm_eval.decision == "deny" {
    log_append("tool \{call.name} 被权限规则拒绝: \{perm_eval.reason}")
    return ToolGate::Reject(permission_denied_message(call.name, perm_eval))
  }
  let plugin = find_plugin_tool(call.name)
  // 插件工具都是外部命令：默认按危险工具处理，必须走确认（审计 P1-7）。
  // computer-use 会操作真实桌面（点击/输入），run_script 会执行脚本，
  // 二者同样始终按危险工具处理（完全权限模式下由确认回调直接放行）。
  let mut is_dangerous = match plugin {
    Some(_) => true
    None => is_computer_tool(call.name) || call.name == "run_script"
  }
  for d in dangerous {
    if call.name == d || (call.name == "edit" && d == "write_file") {
      is_dangerous = true
    }
  }
  // 规则覆盖默认危险判定：allow 跳过确认；ask 强制确认；deny 已在上方拒绝。
  if perm_eval.decision == "allow" {
    is_dangerous = false
  } else if perm_eval.decision == "ask" {
    is_dangerous = true
  }
  ToolGate::Proceed({
    cwd,
    plugin,
    user_rules: eff_rules,
    policy_rules: eff_policy,
    decision: perm_eval.decision,
    reason: perm_eval.reason,
    is_dangerous,
    allowed_tools,
    dangerous,
  })
}
