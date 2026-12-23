// 白盒测试：后台作业启动 / 输出 / 等待 / 终止 / 超时 / 完成通知。

///|
fn jobs_test_workdir() -> String {
  test_tmp_base("mooncoder-jobs-test")
}

///|
fn jobs_test_id(started : String) -> String {
  match started.find("job_id=") {
    Some(i) => {
      let rest = started[i + 7:].to_owned()
      let end = match rest.find("\n") {
        Some(j) => j
        None => rest.length()
      }
      rest[0:end].trim().to_owned()
    }
    None => ""
  }
}

///|
fn jobs_test_has_note(notes : Array[String], needle : String) -> Bool {
  for n in notes {
    if n.contains(needle) {
      return true
    }
  }
  false
}

///|
fn jobs_test_call(id : String, name : String, args : String) -> String {
  execute_tool(ToolCall::make(id, name, args), workdir=jobs_test_workdir())
}

///|
test "background job lifecycle output wait list and notifications" {
  let base = jobs_test_workdir()
  let cmd = if is_windows() {
    "Write-Output 'hello-bg'; [Console]::Error.WriteLine('err-bg')"
  } else {
    "echo hello-bg; echo err-bg 1>&2"
  }
  let started = execute_tool(
    ToolCall::make(
      "j1",
      "run_command",
      "{\"command\":" + json_escape(cmd) + ",\"background\":true}",
    ),
    workdir=base,
  )
  assert_true(started.contains("job_id=job-"))
  let id = jobs_test_id(started)
  assert_true(id != "")
  let waited = jobs_test_call(
    "j2",
    "job_wait",
    "{\"id\":" + json_escape(id) + ",\"timeout_ms\":15000}",
  )
  assert_true(waited.contains("status=exited (exit_code=0)"))
  assert_true(waited.contains("hello-bg"))
  assert_true(waited.contains("--- stderr ---"))
  assert_true(waited.contains("err-bg"))
  let listed = jobs_test_call("j3", "job_list", "{}")
  assert_true(listed.contains(id))
  let notes = poll_job_notifications()
  assert_true(jobs_test_has_note(notes, id))
  // 每个作业只通知一次
  let notes2 = poll_job_notifications()
  assert_true(!jobs_test_has_note(notes2, id))
}

///|
test "background job kill and timeout" {
  let base = jobs_test_workdir()
  let slow = if is_windows() {
    "Start-Sleep -Seconds 30"
  } else {
    "sleep 30"
  }
  let started = execute_tool(
    ToolCall::make(
      "k1",
      "run_command",
      "{\"command\":" + json_escape(slow) + ",\"background\":true}",
    ),
    workdir=base,
  )
  let id = jobs_test_id(started)
  assert_true(id != "")
  let killed = jobs_test_call(
    "k2",
    "job_kill",
    "{\"id\":" + json_escape(id) + "}",
  )
  assert_true(killed.contains("已终止作业"))
  let out = jobs_test_call("k3", "job_output", "{\"id\":" + json_escape(id) + "}")
  assert_true(out.contains("status=killed"))
  // 后台作业超时：自动终止并标记 timed_out
  let started_t = execute_tool(
    ToolCall::make(
      "t1",
      "run_command",
      "{\"command\":" + json_escape(slow) +
      ",\"timeout_ms\":1000,\"background\":true}",
    ),
    workdir=base,
  )
  let tid = jobs_test_id(started_t)
  assert_true(tid != "")
  let waited = jobs_test_call(
    "t2",
    "job_wait",
    "{\"id\":" + json_escape(tid) + ",\"timeout_ms\":5000}",
  )
  assert_true(waited.contains("timed_out"))
  // 不存在作业的错误提示
  let missing = jobs_test_call("m1", "job_output", "{\"id\":\"job-999999\"}")
  assert_true(missing.contains("作业不存在"))
}

///|
test "background run_script starts program without shell and completes" {
  let base = jobs_test_workdir()
  let (name, content) = if is_windows() {
    (
      "bg-script.cmd",
      "@echo off\r\nchcp 65001 >nul\r\necho script-bg-%~1\r\n",
    )
  } else {
    ("bg-script.sh", "#!/bin/sh\necho \"script-bg-$1\"\n")
  }
  js_write_file(
    base + (if is_windows() { "\\" } else { "/" }) + name,
    content,
  )
  let started = execute_tool(
    ToolCall::make(
      "s1",
      "run_script",
      "{\"path\":" + json_escape(name) + ",\"args\":[\"hi\"],\"background\":true}",
    ),
    workdir=base,
  )
  assert_true(started.contains("job_id=job-"))
  let id = jobs_test_id(started)
  let waited = jobs_test_call(
    "s2",
    "job_wait",
    "{\"id\":" + json_escape(id) + ",\"timeout_ms\":10000}",
  )
  assert_true(waited.contains("script-bg-hi"))
  assert_true(waited.contains("exit_code=0"))
}

///|
async test "async background job start wait and output" {
  set_permission_rules([], [])
  let base = jobs_test_workdir()
  let started = execute_tool_async(
    ToolCall::make(
      "ab1",
      "run_command",
      "{\"command\":\"echo async-bg-ok\",\"background\":true}",
    ),
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir=base,
  )
  let id = jobs_test_id(started)
  assert_true(id != "")
  let waited = execute_tool_async(
    ToolCall::make(
      "ab2",
      "job_wait",
      "{\"id\":" + json_escape(id) + ",\"timeout_ms\":10000}",
    ),
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir=base,
  )
  assert_true(waited.contains("async-bg-ok"))
  assert_true(waited.contains("exit_code=0"))
}

///|
test "job_wait stops waiting when should_stop is true" {
  let base = jobs_test_workdir()
  let slow = if is_windows() {
    "Start-Sleep -Seconds 30"
  } else {
    "sleep 30"
  }
  let started = execute_tool(
    ToolCall::make(
      "sc1",
      "run_command",
      "{\"command\":" + json_escape(slow) + ",\"background\":true}",
    ),
    workdir=base,
  )
  let id = jobs_test_id(started)
  assert_true(id != "")
  let t0 = js_uptime_ms()
  let waited = job_wait_text_sync(
    id,
    timeout_ms=10000,
    should_stop=fn() { true },
  )
  let elapsed = js_uptime_ms() - t0
  assert_true(waited.contains("已请求停止"))
  assert_true(elapsed < 3000.0)
  let killed = jobs_test_call(
    "sc2",
    "job_kill",
    "{\"id\":" + json_escape(id) + "}",
  )
  assert_true(killed.contains("已终止作业"))
}
