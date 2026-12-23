// 白盒测试：同步/异步共享核心的一致性（agent_step、execute_tool、shell 计划、错误恢复）。

///|
fn parity_step_label(r : Result[StepResult, String]) -> String {
  match r {
    Ok(Continue) => "continue"
    Ok(Final(s)) => "final:" + s
    Err(e) => "err:" + e
  }
}

///|
async test "agent_step parity: response classification and empty-content fallback" {
  set_permission_rules([], [])
  let cfg = Config::make("", "http://127.0.0.1:1/v1", "mock")
  let cases : Array[String] = [
    "{\"error\":{\"message\":\"bad key\"}}",
    "",
    "not json",
    "{\"choices\":[]}",
    "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"hello parity\"}}]}",
    "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"  \"}}]}",
  ]
  for resp in cases {
    let ws : Array[Msg] = []
    let wa : Array[Msg] = []
    let s = parity_step_label(
      agent_step(cfg, ws, resp, on_tool=fn(_, _) { () }, on_tool_result=fn(_) {
        ()
      }),
    )
    let a = parity_step_label(
      agent_step_async(cfg, wa, resp, on_tool=fn(_, _) { () }, on_tool_result=fn(_) {
        ()
      }),
    )
    assert_eq(s, a)
    assert_eq(encode_message_items(ws), encode_message_items(wa))
  }
  // 空内容且没有工具历史：两边都明确报错，而不是静默空回复
  let empty = "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"\"}}]}"
  let ws : Array[Msg] = []
  let wa : Array[Msg] = []
  let s = parity_step_label(
    agent_step(cfg, ws, empty, on_tool=fn(_, _) { () }, on_tool_result=fn(_) {
      ()
    }),
  )
  let a = parity_step_label(
    agent_step_async(cfg, wa, empty, on_tool=fn(_, _) { () }, on_tool_result=fn(_) {
      ()
    }),
  )
  assert_eq(s, a)
  assert_true(s.has_prefix("err:"))
  assert_true(s.contains("模型返回了空内容"))
  // 工具轮之后模型没给文字总结：两边都生成完成摘要
  let prior : Array[Msg] = [
    Msg::ToolResult("t1", "read_file", "ok"),
    Msg::ToolResult("t2", "glob", "x"),
  ]
  let s2 = parity_step_label(
    agent_step(cfg, prior.copy(), empty, on_tool=fn(_, _) { () }, on_tool_result=fn(_) {
      ()
    }),
  )
  let a2 = parity_step_label(
    agent_step_async(cfg, prior.copy(), empty, on_tool=fn(_, _) { () }, on_tool_result=fn(_) {
      ()
    }),
  )
  assert_eq(s2, a2)
  assert_eq(
    s2,
    "final:已完成 2 次工具操作，模型未返回文字总结。可在上方查看工具输出。",
  )
}

///|
async test "agent_step parity: tool calls, dedupe and history shape" {
  set_permission_rules([], [])
  let base = test_tmp_base("mooncoder-parity-step")
  let p = test_path([base, "a.txt"])
  js_write_file(p, "PARITY-CONTENT")
  let cfg = Config::make("", "http://127.0.0.1:1/v1", "mock")
  let calls : Array[ToolCall] = [
    ToolCall::make("c1", "read_file", "{\"path\":\"a.txt\"}"),
    ToolCall::make("c2", "read_file", "{\"path\":\"a.txt\"}"),
  ]
  let resp = parallel_test_response(calls)
  let ws : Array[Msg] = []
  let wa : Array[Msg] = []
  let sync_events : Array[String] = []
  let async_events : Array[String] = []
  let sres = agent_step(
    cfg,
    ws,
    resp,
    on_tool=fn(n, _) { sync_events.push(n) },
    on_tool_result=fn(_) { () },
    workdir=base,
    sandbox_paths=true,
  )
  let ares = agent_step_async(
    cfg,
    wa,
    resp,
    on_tool=fn(n, _) { async_events.push(n) },
    on_tool_result=fn(_) { () },
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir=base,
    sandbox_paths=true,
  )
  assert_eq(parity_step_label(sres), "continue")
  assert_eq(parity_step_label(ares), "continue")
  // 相同签名只执行一次
  assert_eq(sync_events.length(), 1)
  assert_eq(async_events.length(), 1)
  assert_eq(sync_events[0], async_events[0])
  let hs = encode_message_items(ws)
  let ha = encode_message_items(wa)
  assert_eq(hs, ha)
  assert_true(hs.contains("PARITY-CONTENT"))
  assert_true(hs.contains("重复调用，已复用上一条结果"))
  // 历史首条必须是带 tool_calls 的 assistant 回显（否则下一轮请求会缺配对）
  match ws[0] {
    Msg::AssistantTools(_, tcs) => assert_eq(tcs.length(), 2)
    _ => fail("sync history missing AssistantTools")
  }
  match wa[0] {
    Msg::AssistantTools(_, tcs) => assert_eq(tcs.length(), 2)
    _ => fail("async history missing AssistantTools")
  }
  let _ = js_delete_file(p)
}

///|
async test "execute_tool parity: whitelist, deny, allow and dangerous confirm" {
  set_permission_rules([], [])
  let base = test_tmp_base("mooncoder-parity-perm")
  let write_call = ToolCall::make(
    "p1",
    "write_file",
    "{\"path\":\"a.txt\",\"content\":\"x\"}",
  )
  // deny：同步/异步返回完全相同的拒绝文案，且不落盘
  let deny = [PermissionRule::make("deny", "write_file", "*")]
  let s = execute_tool(
    write_call,
    workdir=base,
    allowed_tools=[],
    dangerous=[],
    confirm=fn(_, _) { true },
    rules=deny,
  )
  let a = execute_tool_async(
    write_call,
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir=base,
    allowed_tools=[],
    rules=deny,
  )
  assert_eq(s, a)
  assert_true(s.contains("权限规则拒绝执行"))
  assert_true(!js_path_exists(test_path([base, "a.txt"])))
  // 白名单拒绝
  let s2 = execute_tool(
    write_call,
    workdir=base,
    allowed_tools=["read_file"],
    dangerous=[],
    rules=[],
  )
  let a2 = execute_tool_async(
    write_call,
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir=base,
    allowed_tools=["read_file"],
    rules=[],
  )
  assert_eq(s2, a2)
  assert_eq(s2, "ERROR: 当前受限模式不允许使用工具 write_file")
  // 危险工具 + 拒绝确认：两边都不执行，确认回调各调用一次
  let deny_cmd = ToolCall::make(
    "p3",
    "run_command",
    "{\"command\":\"echo parity-denied\"}",
  )
  let sc = Ref(0)
  let ac = Ref(0)
  let s3 = execute_tool(
    deny_cmd,
    workdir=base,
    dangerous=["run_command"],
    confirm=fn(_, _) {
      sc.val += 1
      false
    },
    rules=[],
  )
  let a3 = execute_tool_async(
    deny_cmd,
    confirm=fn(_, _) {
      ac.val += 1
      false
    },
    dangerous=["run_command"],
    workdir=base,
    rules=[],
  )
  assert_eq(s3, a3)
  assert_eq(s3, "ERROR: 用户拒绝了该操作（权限不足）")
  assert_eq(sc.val, 1)
  assert_eq(ac.val, 1)
  // allow 规则覆盖默认危险标记：两边都跳过确认并成功执行
  let allow = [PermissionRule::make("allow", "run_command", "*")]
  let ok_cmd = ToolCall::make(
    "p4",
    "run_command",
    "{\"command\":\"echo parity-ok\"}",
  )
  let sc2 = Ref(0)
  let ac2 = Ref(0)
  let s4 = execute_tool(
    ok_cmd,
    workdir=base,
    dangerous=["run_command"],
    confirm=fn(_, _) {
      sc2.val += 1
      true
    },
    rules=allow,
  )
  let a4 = execute_tool_async(
    ok_cmd,
    confirm=fn(_, _) {
      ac2.val += 1
      true
    },
    dangerous=["run_command"],
    workdir=base,
    rules=allow,
  )
  assert_eq(sc2.val, 0)
  assert_eq(ac2.val, 0)
  assert_true(s4.contains("parity-ok"))
  assert_true(a4.contains("parity-ok"))
  assert_true(s4.contains("exit_code=0"))
  assert_true(a4.contains("exit_code=0"))
  // 规则 ask：同步路径 fail-closed（不弹确认），异步路径交给 confirm 适配层
  let ask = [PermissionRule::make("ask", "run_command", "*")]
  let ask_cmd = ToolCall::make(
    "p5",
    "run_command",
    "{\"command\":\"echo parity-ask\"}",
  )
  let sc3 = Ref(0)
  let s5 = execute_tool(
    ask_cmd,
    workdir=base,
    dangerous=[],
    confirm=fn(_, _) {
      sc3.val += 1
      true
    },
    rules=ask,
  )
  assert_true(s5.contains("需要用户确认"))
  assert_eq(sc3.val, 0)
  let ac3 = Ref(0)
  let a5 = execute_tool_async(
    ask_cmd,
    confirm=fn(_, _) {
      ac3.val += 1
      true
    },
    dangerous=[],
    workdir=base,
    rules=ask,
  )
  assert_eq(ac3.val, 1)
  assert_true(a5.contains("parity-ask"))
  set_permission_rules([], [])
}

///|
async test "execute_tool parity: sandbox rejects paths outside workspace" {
  set_permission_rules([], [])
  let base = test_tmp_base("mooncoder-parity-sandbox")
  let outside = test_path([base, "..", "mooncoder-parity-outside.txt"])
  let _ = js_delete_file(outside)
  let call = ToolCall::make(
    "w1",
    "write_file",
    "{\"path\":" + json_escape(outside) + ",\"content\":\"x\"}",
  )
  let s = execute_tool(
    call,
    workdir=base,
    sandbox_paths=true,
    dangerous=[],
    rules=[],
  )
  let a = execute_tool_async(
    call,
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir=base,
    sandbox_paths=true,
    rules=[],
  )
  assert_true(s.has_prefix("ERROR:"))
  assert_true(a.has_prefix("ERROR:"))
  // 适配层保留各自历史文案（同步按工具细分，异步统一受限模式文案）
  assert_true(s.contains("拒绝写入工作区之外的路径"))
  assert_true(a.contains("受限模式只允许访问工作区内的路径"))
  assert_true(s.contains("mooncoder-parity-outside.txt"))
  assert_true(a.contains("mooncoder-parity-outside.txt"))
  assert_true(!js_path_exists(outside))
  // 工作区内读取：两边返回一致内容
  let inside = test_path([base, "inside.txt"])
  js_write_file(inside, "inside-ok")
  let rcall = ToolCall::make("r1", "read_file", "{\"path\":\"inside.txt\"}")
  let rs = execute_tool(
    rcall,
    workdir=base,
    sandbox_paths=true,
    dangerous=[],
    rules=[],
  )
  let ra = execute_tool_async(
    rcall,
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir=base,
    sandbox_paths=true,
    rules=[],
  )
  assert_eq(rs, ra)
  assert_eq(rs, "inside-ok")
  let _ = js_delete_file(inside)
  let _ = js_delete_file(outside)
}

///|
async test "execute_tool parity: empty workspace fails closed only on async sandbox" {
  set_permission_rules([], [])
  let prev = tool_cwd()
  set_tool_cwd("")
  // 异步受限模式：无论工具是否访问路径，空工作区一律拒绝（保持旧语义）
  let cmd = ToolCall::make("e1", "run_command", "{\"command\":\"echo empty-ws\"}")
  let a_cmd = execute_tool_async(
    cmd,
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir="",
    sandbox_paths=true,
    rules=[],
  )
  assert_eq(a_cmd, "ERROR: 受限模式未配置工作区，拒绝文件访问")
  let read = ToolCall::make("e2", "read_file", "{\"path\":\"moon.mod\"}")
  let a_read = execute_tool_async(
    read,
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir="",
    sandbox_paths=true,
    rules=[],
  )
  assert_eq(a_read, "ERROR: 受限模式未配置工作区，拒绝文件访问")
  // 同步路径旧语义：空工作区不做沙箱拒绝，路径工具照常可用
  let pe = ToolCall::make("e3", "path_exists", "{\"path\":\"moon.mod\"}")
  let s_pe = execute_tool(pe, workdir="", sandbox_paths=true, dangerous=[], rules=[])
  assert_eq(s_pe, "true")
  // 异步非受限模式不受影响
  let a_pe = execute_tool_async(
    pe,
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir="",
    sandbox_paths=false,
    rules=[],
  )
  assert_eq(a_pe, "true")
  set_tool_cwd(prev)
}

///|
test "shell plan resolves cmd, powershell and sh consistently" {
  if is_windows() {
    match plan_shell_command("echo hi", "cmd") {
      Ok(ShellPlan::Cmd(body)) => assert_eq(body, "chcp 65001 >nul & echo hi")
      _ => fail("windows cmd plan must be Cmd")
    }
    match plan_shell_command("echo hi", "cmd.exe") {
      Ok(ShellPlan::Cmd(_)) => ()
      _ => fail("cmd.exe alias must resolve to Cmd")
    }
    match plan_shell_command("echo hi", "auto") {
      Ok(ShellPlan::PowerShell(script)) => {
        assert_true(script.contains("echo hi"))
        assert_eq(script, powershell_shell_script("echo hi"))
      }
      _ => fail("windows auto plan must be PowerShell")
    }
    match plan_shell_command("echo hi", "pwsh") {
      Ok(ShellPlan::PowerShell(_)) => ()
      _ => fail("pwsh alias must resolve to PowerShell")
    }
    match plan_shell_command("echo hi", "bogus") {
      Err(msg) => assert_true(msg.contains("不支持的 shell 参数"))
      _ => fail("invalid shell must be rejected")
    }
  } else {
    match plan_shell_command("echo hi", "cmd") {
      Err(msg) => assert_true(msg.contains("不支持的 shell 参数"))
      _ => fail("posix cmd plan must be rejected")
    }
    match plan_shell_command("echo hi", "auto") {
      Ok(ShellPlan::Sh(body)) => assert_eq(body, "echo hi")
      _ => fail("posix auto plan must be Sh")
    }
    match plan_shell_command("echo hi", "sh") {
      Ok(ShellPlan::Sh(body)) => assert_eq(body, "echo hi")
      _ => fail("posix sh plan must be Sh")
    }
  }
}

///|
async test "exec_shell parity: sync and async produce same stdout and exit code" {
  let shell = if is_windows() { "cmd" } else { "auto" }
  let s = exec_shell_sync("echo parity-shell", timeout_ms=30000, shell=shell)
  let a = try exec_shell_async("echo parity-shell", timeout_ms=30000, shell=shell) catch {
    e => fail("async exec_shell raised: \{e}")
  }
  assert_eq(s.exit_code, 0)
  assert_eq(a.exit_code, 0)
  assert_true(!s.timed_out)
  assert_true(!a.timed_out)
  assert_eq(s.stdout.trim(), "parity-shell")
  assert_eq(a.stdout.trim(), "parity-shell")
  // 非法 shell：两边都在启动前返回同一条 spawn_error
  let bad_s = exec_shell_sync("echo hi", timeout_ms=30000, shell="bogus-shell")
  let bad_a = try exec_shell_async("echo hi", timeout_ms=30000, shell="bogus-shell") catch {
    e => fail("async exec_shell raised on invalid shell: \{e}")
  }
  assert_eq(bad_s.exit_code, -1)
  assert_eq(bad_a.exit_code, -1)
  assert_eq(bad_s.spawn_error, bad_a.spawn_error)
  assert_true(bad_s.spawn_error.contains("不支持的 shell 参数"))
}

///|
test "error recovery classification matches shared retry policy" {
  assert_eq(transient_retry_wait_ms(false, 1), 1000)
  assert_eq(transient_retry_wait_ms(false, 2), 2000)
  assert_eq(transient_retry_wait_ms(false, 3), 4000)
  assert_eq(transient_retry_wait_ms(true, 1), 3000)
  assert_eq(transient_retry_wait_ms(true, 4), 24000)
  // 上下文超限：在预算内压缩重试，用尽后失败
  match classify_error_recovery("API 错误: context length exceeded", 0, 0) {
    ErrorRecovery::ShrinkContext => ()
    _ => fail("context length error must shrink context")
  }
  match classify_error_recovery(
    "API 错误: context length exceeded",
    MAX_CONTEXT_SHRINK_RETRIES,
    0,
  ) {
    ErrorRecovery::Fatal => ()
    _ => fail("shrink retries exhausted must be fatal")
  }
  // 普通瞬时错误：最多 3 次，1s/2s/4s
  match classify_error_recovery("API 错误: HTTP 503 service unavailable", 0, 0) {
    ErrorRecovery::RetryTransient(attempt, max_attempts, wait) => {
      assert_eq(attempt, 1)
      assert_eq(max_attempts, 3)
      assert_eq(wait, 1000)
    }
    _ => fail("503 must retry once")
  }
  match classify_error_recovery("API 错误: HTTP 503 service unavailable", 0, 2) {
    ErrorRecovery::RetryTransient(attempt, max_attempts, wait) => {
      assert_eq(attempt, 3)
      assert_eq(max_attempts, 3)
      assert_eq(wait, 4000)
    }
    _ => fail("third transient retry must wait 4s")
  }
  match classify_error_recovery("API 错误: HTTP 503 service unavailable", 0, 3) {
    ErrorRecovery::Fatal => ()
    _ => fail("transient retries exhausted must be fatal")
  }
  // 上游账号池故障：退避更长，最多 4 次
  match classify_error_recovery(
    "API 错误: HTTP 502 上游账号池失败 / all accounts failed",
    0,
    0,
  ) {
    ErrorRecovery::RetryTransient(attempt, max_attempts, wait) => {
      assert_eq(attempt, 1)
      assert_eq(max_attempts, 4)
      assert_eq(wait, 3000)
    }
    _ => fail("upstream pool error must retry with pool backoff")
  }
  match classify_error_recovery("API 错误: HTTP 400 invalid request", 0, 0) {
    ErrorRecovery::Fatal => ()
    _ => fail("deterministic 400 must be fatal")
  }
}
