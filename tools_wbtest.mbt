// 白盒测试：工具相对路径必须锚定到当前工作目录（tool_cwd），
// 避免从盘符根启动时把 list_dir(".") 解析到整盘根目录。

test "resolve_tool_path anchors relative paths to tool cwd" {
  let prev = tool_cwd()
  if is_windows() {
    set_tool_cwd("D:\\work\\proj")
    assert_eq(resolve_tool_path("."), "D:\\work\\proj")
    assert_eq(resolve_tool_path(""), "D:\\work\\proj")
    assert_eq(resolve_tool_path("src\\main.mbt"), "D:\\work\\proj\\src\\main.mbt")
    assert_eq(resolve_tool_path("src/main.mbt"), "D:\\work\\proj\\src/main.mbt")
    // 绝对路径原样返回（不重复拼接）
    assert_eq(resolve_tool_path("D:\\other\\x.txt"), "D:\\other\\x.txt")
    assert_eq(resolve_tool_path("\\\\server\\share\\a"), "\\\\server\\share\\a")
    assert_eq(resolve_tool_path("\\rooted"), "\\rooted")
    // cwd 带尾分隔符时不产生双斜杠
    set_tool_cwd("D:\\work\\proj\\")
    assert_eq(resolve_tool_path("a.txt"), "D:\\work\\proj\\a.txt")
  } else {
    set_tool_cwd("/work/proj")
    assert_eq(resolve_tool_path("."), "/work/proj")
    assert_eq(resolve_tool_path(""), "/work/proj")
    assert_eq(resolve_tool_path("src/main.mbt"), "/work/proj/src/main.mbt")
    // 绝对路径原样返回（不重复拼接）
    assert_eq(resolve_tool_path("/other/x.txt"), "/other/x.txt")
    // cwd 带尾分隔符时不产生双斜杠
    set_tool_cwd("/work/proj/")
    assert_eq(resolve_tool_path("a.txt"), "/work/proj/a.txt")
  }
  set_tool_cwd("")
  assert_eq(resolve_tool_path("a.txt"), "a.txt")
  set_tool_cwd(prev)
}

// 白盒测试：写操作的工作区边界（审计 P1-3）。四类逃逸必须被拒绝：
// 兄弟目录同名前缀、上级目录、其它盘、.. 回溯。
test "path_within_root rejects escapes" {
  if is_windows() {
    let root = "D:\\work\\proj"
    assert_true(path_within_root(root, "D:\\work\\proj\\a.txt"))
    assert_true(path_within_root(root, "D:\\work\\proj\\sub\\b.txt"))
    // 中间段 .. 回溯回工作区内仍算在内
    assert_true(path_within_root(root, "D:\\work\\proj\\sub\\..\\c.txt"))
    // 前缀相同的兄弟目录不是工作区
    assert_true(!path_within_root(root, "D:\\work\\proj-evil\\a.txt"))
    assert_true(!path_within_root(root, "D:\\work\\a.txt"))
    assert_true(!path_within_root(root, "D:\\work\\proj\\..\\escape.txt"))
    assert_true(!path_within_root(root, "C:\\Windows\\x.txt"))
    // 未设置工作区（CLI 裸跑）时不做限制
    assert_true(path_within_root("", "C:\\anywhere\\x.txt"))
  } else {
    let root = "/work/proj"
    assert_true(path_within_root(root, "/work/proj/a.txt"))
    assert_true(path_within_root(root, "/work/proj/sub/b.txt"))
    assert_true(path_within_root(root, "/work/proj/sub/../c.txt"))
    assert_true(!path_within_root(root, "/work/proj-evil/a.txt"))
    assert_true(!path_within_root(root, "/work/a.txt"))
    assert_true(!path_within_root(root, "/work/proj/../escape.txt"))
    assert_true(!path_within_root(root, "/etc/passwd"))
    assert_true(path_within_root("", "/anywhere/x.txt"))
  }
}

// 白盒测试：显式 workdir 优先，未传时退回进程级 tool_cwd（桌面并行执行者靠这个隔离）。
test "resolve_tool_path_in prefers explicit workdir" {
  let prev = tool_cwd()
  if is_windows() {
    assert_eq(resolve_tool_path_in("a.txt", "D:\\w1"), "D:\\w1\\a.txt")
    assert_eq(resolve_tool_path_in("a.txt", "D:\\w2"), "D:\\w2\\a.txt")
    set_tool_cwd("D:\\global")
    assert_eq(resolve_tool_path_in("a.txt", "D:\\explicit"), "D:\\explicit\\a.txt")
    assert_eq(resolve_tool_path_in("a.txt", ""), "D:\\global\\a.txt")
  } else {
    assert_eq(resolve_tool_path_in("a.txt", "/w1"), "/w1/a.txt")
    assert_eq(resolve_tool_path_in("a.txt", "/w2"), "/w2/a.txt")
    set_tool_cwd("/global")
    assert_eq(resolve_tool_path_in("a.txt", "/explicit"), "/explicit/a.txt")
    assert_eq(resolve_tool_path_in("a.txt", ""), "/global/a.txt")
  }
  set_tool_cwd(prev)
}

// 白盒测试：path_allowed 同时做解析与边界判断（工具层对外的入口）。
test "path_allowed combines resolution and boundary" {
  if is_windows() {
    assert_true(!path_allowed("D:\\work\\proj", "..\\outside.txt"))
    assert_true(!path_allowed("D:\\work\\proj", "D:\\other\\x.txt"))
    assert_true(path_allowed("D:\\work\\proj", "sub\\ok.txt"))
    assert_true(path_allowed("", "D:\\other\\x.txt"))
  } else {
    assert_true(!path_allowed("/work/proj", "../outside.txt"))
    assert_true(!path_allowed("/work/proj", "/other/x.txt"))
    assert_true(path_allowed("/work/proj", "sub/ok.txt"))
    assert_true(path_allowed("", "/other/x.txt"))
  }
}

// Windows 路径大小写不敏感：大小写变体不能绕过边界；POSIX 区分大小写。
test "path_within_root case handling matches host platform" {
  if is_windows() {
    assert_true(path_within_root("D:\\Work\\Proj", "d:\\work\\proj\\a.txt"))
    assert_true(path_within_root("D:\\Work\\Proj", "D:\\WORK\\PROJ\\SUB\\b.txt"))
    assert_true(!path_within_root("D:\\Work\\Proj", "D:\\Work\\ProjEvil\\a.txt"))
  } else {
    assert_true(path_within_root("/Work/Proj", "/Work/Proj/a.txt"))
    assert_true(!path_within_root("/Work/Proj", "/work/proj/a.txt"))
    assert_true(!path_within_root("/Work/Proj", "/Work/ProjEvil/a.txt"))
  }
}

// 集成受限模式：空白名单 = 不限制；非空白名单只放行列出的工具。
test "tool allowlist filters integration tools" {
  assert_true(tool_allowed([], "read_file"))
  assert_true(tool_allowed(["read_file", "list_dir"], "list_dir"))
  assert_true(!tool_allowed(["read_file"], "write_file"))
  assert_true(!tool_allowed(["read_file"], "run_command"))
  assert_true(!tool_allowed(["read_file"], "integration_send_file"))
}

// 白盒测试：Windows 命令行参数转义（CRT 规则）。
test "win_quote_arg follows CRT quoting rules" {
  assert_eq(win_quote_arg("abc"), "abc")
  assert_eq(win_quote_arg(""), "\"\"")
  assert_eq(win_quote_arg("a b"), "\"a b\"")
  assert_eq(win_quote_arg("a\"b"), "\"a\\\"b\"")
  assert_eq(win_quote_arg("a b\\"), "\"a b\\\\\"")
  assert_eq(win_quote_arg("a\\b c"), "\"a\\b c\"")
  assert_eq(
    build_win_cmdline("python", ["C:\\a b\\x.py", "arg 1"]),
    "python \"C:\\a b\\x.py\" \"arg 1\"",
  )
}

// 白盒测试：脚本扩展名 → 解释器映射。
test "script_ext and interpreter label map extensions" {
  assert_eq(script_ext("scripts\\build.ps1"), ".ps1")
  assert_eq(script_ext("C:\\Work\\RUN.PY"), ".py")
  assert_eq(script_ext("a.b.cmd"), ".cmd")
  assert_eq(script_ext("Makefile"), "")
  assert_eq(script_ext("dir.with.dot\\file"), "")
  if is_windows() {
    assert_eq(script_interpreter_label("x.ps1"), "powershell")
    assert_eq(script_interpreter_label("x.PY"), "python")
    assert_eq(script_interpreter_label("x.bat"), "cmd.exe")
    assert_eq(script_interpreter_label("x.exe"), "直接执行")
  } else {
    assert_eq(script_interpreter_label("x.ps1"), "（不支持的扩展名）")
    assert_eq(script_interpreter_label("x.PY"), "python3")
    assert_eq(script_interpreter_label("x.bat"), "（不支持的扩展名）")
    assert_eq(script_interpreter_label("x.exe"), "（不支持的扩展名）")
  }
  assert_eq(script_interpreter_label("x.mjs"), "node")
  assert_eq(script_interpreter_label("x.sh"), "bash")
  assert_true(script_ext_supported(".js"))
  assert_true(!script_ext_supported(".rb"))
}

// 白盒测试：同步 shell 执行返回退出码，stdout / stderr 分离。
test "exec_shell_sync separates streams and keeps exit code" {
  let base = test_tmp_base("mooncoder-tools-shell")
  let cmd = if is_windows() {
    "echo hello-out & echo hello-err 1>&2 & exit /b 3"
  } else {
    "echo hello-out; echo hello-err 1>&2; exit 3"
  }
  let r = exec_shell_sync(cmd, cwd=base, timeout_ms=15000)
  assert_eq(r.exit_code, 3)
  assert_true(!r.timed_out)
  assert_true(r.spawn_error == "")
  assert_true(r.stdout.contains("hello-out"))
  assert_true(!r.stdout.contains("hello-err"))
  assert_true(r.stderr.contains("hello-err"))
  assert_true(!r.stderr.contains("hello-out"))
  assert_true(r.duration_ms >= 0)
  assert_true(!r.ok())
}

// 白盒测试：run_command 的结果协议包含退出码、分离流、耗时。
test "run_command renders structured result" {
  let base = test_tmp_base("mooncoder-tools-run")
  let cmd = if is_windows() {
    "echo out-line & echo err-line 1>&2 & exit /b 5"
  } else {
    "echo out-line; echo err-line 1>&2; exit 5"
  }
  let out = execute_tool(
    ToolCall::make(
      "r1",
      "run_command",
      "{\"command\":" + json_escape(cmd) + "}",
    ),
    workdir=base,
  )
  assert_true(out.contains("exit_code=5"))
  assert_true(out.contains("timed_out=false"))
  assert_true(out.contains("duration_ms="))
  assert_true(out.contains("--- stdout ---"))
  assert_true(out.contains("--- stderr ---"))
  assert_true(out.contains("out-line"))
  assert_true(out.contains("err-line"))
}

// 白盒测试：超时的直接进程会被终止，结果标记 timed_out。
test "exec_program_sync timeout terminates process" {
  let base = test_tmp_base("mooncoder-tools-timeout")
  let r = if is_windows() {
    exec_program_sync(
      "ping",
      ["-n", "6", "127.0.0.1"],
      cwd=base,
      timeout_ms=1000,
    )
  } else {
    exec_program_sync("sleep", ["5"], cwd=base, timeout_ms=1000)
  }
  assert_true(r.timed_out)
  assert_true(!r.ok())
  let text = render_exec_result(r, cwd=base)
  assert_true(text.contains("timed_out=true"))
  assert_true(text.contains("超时"))
}

// 白盒测试：run_command 支持 timeout_ms，并拒绝非法类型。
test "run_command accepts timeout_ms and rejects invalid value" {
  let base = test_tmp_base("mooncoder-tools-cmd-timeout")
  let bad = execute_tool(
    ToolCall::make(
      "r1",
      "run_command",
      "{\"command\":\"echo hi\",\"timeout_ms\":\"fast\"}",
    ),
    workdir=base,
  )
  assert_true(bad.has_prefix("ERROR:"))
  assert_true(bad.contains("timeout_ms"))
  let ok = execute_tool(
    ToolCall::make(
      "r2",
      "run_command",
      "{\"command\":\"echo ok-timeout\",\"timeout_ms\":15000}",
    ),
    workdir=base,
  )
  assert_true(ok.contains("exit_code=0"))
  assert_true(ok.contains("ok-timeout"))
}

// 白盒测试：run_script 自动选 cmd.exe，参数按数组传递（含空格），保留退出码。
test "run_script runs cmd script with args and exit code" {
  let base = test_tmp_base("mooncoder-tools-script")
  let (name, content) = if is_windows() {
    (
      "hello world.cmd",
      "@echo off\r\nchcp 65001 >nul\r\necho interp-cmd %~1 %~2\r\nexit /b 4\r\n",
    )
  } else {
    (
      "hello world.sh",
      "#!/bin/sh\nprintf 'interp-cmd %s %s\\n' \"$1\" \"$2\"\nexit 4\n",
    )
  }
  js_write_file(base + (if is_windows() { "\\" } else { "/" }) + name, content)
  let args_json = "{\"path\":" + json_escape(name) + ",\"args\":[\"foo\",\"bar baz\"]}"
  let out = execute_tool(
    ToolCall::make("s1", "run_script", args_json),
    workdir=base,
  )
  assert_true(out.contains("exit_code=4"))
  assert_true(out.contains("interp-cmd foo bar baz"))
}

// 白盒测试：run_script 也能直接通过 powershell 运行 .ps1。
test "run_script runs ps1 through powershell" {
  let base = test_tmp_base("mooncoder-tools-ps1")
  if is_windows() {
    js_write_file(
      base + "\\arg.ps1",
      "param([string]$a)\r\nWrite-Output \"ps=$a\"\r\nexit 2\r\n",
    )
    let out = execute_tool(
      ToolCall::make(
        "s1",
        "run_script",
        "{\"path\":\"arg.ps1\",\"args\":[\"world\"],\"timeout_ms\":30000}",
      ),
      workdir=base,
    )
    assert_true(out.contains("exit_code=2"))
    assert_true(out.contains("ps=world"))
  } else {
    js_write_file(
      base + "/arg.sh",
      "#!/bin/sh\necho \"ps=$1\"\nexit 2\n",
    )
    let out = execute_tool(
      ToolCall::make(
        "s1",
        "run_script",
        "{\"path\":\"arg.sh\",\"args\":[\"world\"],\"timeout_ms\":30000}",
      ),
      workdir=base,
    )
    assert_true(out.contains("exit_code=2"))
    assert_true(out.contains("ps=world"))
  }
}

// 白盒测试：run_script 的工作区边界、缺失脚本与不支持扩展名。
test "run_script validates paths inside workspace" {
  let base = test_tmp_base("mooncoder-tools-script-guard")
  let sep = if is_windows() { "\\" } else { "/" }
  js_write_file(base + sep + "note.txt", "not a script")
  let escape_path = if is_windows() { "..\\outside.cmd" } else { "../outside.sh" }
  let escape = execute_tool(
    ToolCall::make(
      "g1",
      "run_script",
      "{\"path\":" + json_escape(escape_path) + "}",
    ),
    workdir=base,
  )
  assert_true(escape.has_prefix("ERROR:"))
  assert_true(escape.contains("工作区之外"))
  let unsupported = execute_tool(
    ToolCall::make("g2", "run_script", "{\"path\":\"note.txt\"}"),
    workdir=base,
  )
  assert_true(unsupported.has_prefix("ERROR:"))
  assert_true(unsupported.contains("不支持的脚本扩展名"))
  let missing_path = if is_windows() { "missing.ps1" } else { "missing.sh" }
  let missing = execute_tool(
    ToolCall::make(
      "g3",
      "run_script",
      "{\"path\":" + json_escape(missing_path) + "}",
    ),
    workdir=base,
  )
  assert_true(missing.has_prefix("ERROR:"))
  assert_true(missing.contains("脚本不存在"))
  let bad_script = if is_windows() { "x.cmd" } else { "x.sh" }
  let bad_args = execute_tool(
    ToolCall::make(
      "g4",
      "run_script",
      "{\"path\":" + json_escape(bad_script) + ",\"args\":\"nope\"}",
    ),
    workdir=base,
  )
  assert_true(bad_args.has_prefix("ERROR:"))
  assert_true(bad_args.contains("字符串数组"))
}

// 白盒测试：输出截断时保留头部并把完整输出写入托管文件。
test "render_exec_result truncates and saves full output" {
  let base = test_tmp_base("mooncoder-tools-render")
  let sep = if is_windows() { "\\" } else { "/" }
  let big = StringBuilder()
  let mut i = 0
  while i < 80 {
    big.write_string("0123456789")
    i += 1
  }
  let r = ExecResult::make(big.to_string(), "oops-stderr", 7, false, 12)
  let text = render_exec_result(r, cwd=base, max_chars=100)
  assert_true(text.contains("exit_code=7"))
  assert_true(text.contains("--- stdout ---"))
  assert_true(text.contains("--- stderr ---"))
  assert_true(text.contains("输出已截断"))
  assert_true(text.contains("完整输出已保存"))
  assert_true(text.contains(".mooncoder" + sep + "output"))
  assert_true(js_path_exists(base + sep + ".mooncoder" + sep + "output"))
  let files = js_list_dir(base + sep + ".mooncoder" + sep + "output")
  assert_true(files.contains("output-"))
  let small = render_exec_result(
    ExecResult::make("tiny", "", 0, false, 3),
    cwd=base,
    max_chars=100,
  )
  assert_true(small.contains("tiny"))
  assert_true(!small.contains("输出已截断"))
}

// 白盒测试：危险确认弹窗摘要可读（命令 / 脚本 / 参数 / 超时 / 写入预览）。
test "describe_tool_call builds readable previews" {
  let cmd = describe_tool_call(
    "run_command",
    "{\"command\":\"echo hi\",\"timeout_ms\":30000}",
  )
  assert_true(cmd.contains("命令: echo hi"))
  assert_true(cmd.contains("超时: 30 秒"))
  let script_path = if is_windows() {
    "scripts\\build.ps1"
  } else {
    "scripts/build.sh"
  }
  let interpreter = if is_windows() { "powershell" } else { "bash" }
  let script = describe_tool_call(
    "run_script",
    "{\"path\":" + json_escape(script_path) +
    ",\"args\":[\"-c\",\"a b\"],\"timeout_ms\":60000}",
  )
  assert_true(script.contains("脚本: " + script_path))
  assert_true(script.contains("解释器: " + interpreter))
  assert_true(script.contains("-c \"a b\""))
  assert_true(script.contains("超时: 60 秒"))
  let wf = describe_tool_call(
    "write_file",
    "{\"path\":\"a.txt\",\"content\":\"line1\\nline2\"}",
  )
  assert_true(wf.contains("路径: a.txt"))
  assert_true(wf.contains("内容: 11 字符"))
  assert_true(wf.contains("预览: line1 ⏎ line2"))
  assert_true(!wf.contains("{\"path\""))
  let other = describe_tool_call("mystery", "{\"x\":1}")
  assert_eq(other, "{\"x\":1}")
}

test "write_file creates missing parent directories" {
  let base = test_tmp_base("mooncoder-tools-write-nested")
  let target = if is_windows() {
    base + "\\sub\\deep\\note.txt"
  } else {
    base + "/sub/deep/note.txt"
  }
  let rel = if is_windows() {
    "sub\\deep\\note.txt"
  } else {
    "sub/deep/note.txt"
  }
  ignore(js_delete_file(target))
  let out = execute_builtin_tool(
    ToolCall::make(
      "w1",
      "write_file",
      "{\"path\":" + json_escape(rel) + ",\"content\":\"hello nested\"}",
    ),
    base,
  )
  assert_true(out.contains("OK: 已创建"))
  assert_eq(js_read_file(target), "hello nested")
}

// 白盒测试：异步桌面路径同样支持 run_script 结构化结果。
async test "execute_tool_async runs script with structured result" {
  let base = test_tmp_base("mooncoder-tools-async-script")
  let (name, content) = if is_windows() {
    (
      "async test.cmd",
      "@echo off\r\nchcp 65001 >nul\r\necho async-%~1-%~2\r\necho async-err 1>&2\r\nexit /b 6\r\n",
    )
  } else {
    (
      "async test.sh",
      "#!/bin/sh\necho \"async-$1-$2\"\necho \"async-err\" 1>&2\nexit 6\n",
    )
  }
  js_write_file(base + (if is_windows() { "\\" } else { "/" }) + name, content)
  let out = execute_tool_async(
    ToolCall::make(
      "a1",
      "run_script",
      "{\"path\":" + json_escape(name) + ",\"args\":[\"ok\",\"two words\"]}",
    ),
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir=base,
  )
  assert_true(out.contains("exit_code=6"))
  assert_true(out.contains("timed_out=false"))
  assert_true(out.contains("async-ok-two words"))
  assert_true(out.contains("--- stderr ---"))
  assert_true(out.contains("async-err"))
}

// 白盒测试：run_script 始终走危险确认（即使 dangerous 为空）；拒绝后不执行。
async test "execute_tool_async requires confirm for run_script" {
  let base = test_tmp_base("mooncoder-tools-async-confirm")
  let sep = if is_windows() { "\\" } else { "/" }
  let marker = base + sep + "ran.txt"
  let _ = js_delete_file(marker)
  let name = if is_windows() { "mark.cmd" } else { "mark.sh" }
  let content = if is_windows() {
    "@echo off\r\necho ran > ran.txt\r\n"
  } else {
    "#!/bin/sh\necho ran > ran.txt\n"
  }
  js_write_file(base + sep + name, content)
  let out = execute_tool_async(
    ToolCall::make(
      "a2",
      "run_script",
      "{\"path\":" + json_escape(name) + "}",
    ),
    confirm=fn(_, _) { false },
    dangerous=[],
    workdir=base,
  )
  assert_true(out.has_prefix("ERROR:"))
  assert_true(out.contains("用户拒绝"))
  assert_true(!js_path_exists(marker))
}

// 白盒测试：异步 run_command（exec_shell_async）带超时、分离 stdout/stderr。
async test "execute_tool_async run_command timeout and exit code" {
  let base = test_tmp_base("mooncoder-tools-async-run")
  let cmd = if is_windows() {
    "echo async-out & echo async-err 1>&2 & exit /b 8"
  } else {
    "echo async-out; echo async-err 1>&2; exit 8"
  }
  let out = execute_tool_async(
    ToolCall::make(
      "a3",
      "run_command",
      "{\"command\":" + json_escape(cmd) + "}",
    ),
    confirm=fn(_, _) { true },
    dangerous=["run_command"],
    workdir=base,
  )
  assert_true(out.contains("exit_code=8"))
  assert_true(out.contains("async-out"))
  assert_true(out.contains("--- stderr ---"))
  assert_true(out.contains("async-err"))
  let slow = if is_windows() {
    "ping -n 6 127.0.0.1"
  } else {
    "sleep 5"
  }
  let timed = execute_tool_async(
    ToolCall::make(
      "a4",
      "run_command",
      "{\"command\":" + json_escape(slow) + ",\"timeout_ms\":1000}",
    ),
    confirm=fn(_, _) { true },
    dangerous=["run_command"],
    workdir=base,
  )
  assert_true(timed.contains("timed_out=true"))
  assert_true(timed.contains("超时"))
}
