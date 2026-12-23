// 后台作业管理：启动后立即返回作业 id，输出重定向到日志文件，
// 通过 job_output / job_wait 轮询、job_kill 终止、job_list 查看。
// 进程控制走 stub.c 的槽位表（句柄保留在 C 侧），同步 CLI 与异步桌面共用。

// ---- C FFI（stub.c）----

///|
#borrow(cmdline, cwd, out_path, err_path)
extern "C" fn c_bg_spawn(
  cmdline : Bytes,
  cwd : Bytes,
  out_path : Bytes,
  err_path : Bytes,
) -> Int64 = "mc_bg_spawn"

///|
extern "C" fn c_bg_pid(slot : Int64) -> Int = "mc_bg_pid"

///|
extern "C" fn c_bg_poll(slot : Int64) -> Int = "mc_bg_poll"

///|
extern "C" fn c_bg_kill(slot : Int64) -> Int = "mc_bg_kill"

///|
extern "C" fn c_bg_close(slot : Int64) -> Int = "mc_bg_close"

///|
extern "C" fn c_sleep_ms(ms : Int) -> Int = "mc_sleep_ms"

///|
let job_running_sentinel : Int = -2147483647

///|
pub struct Job {
  id : String
  label : String
  pid : Int
  slot : Int64
  stdout_path : String
  stderr_path : String
  cwd : String
  start_ms : Double
  timeout_ms : Int
  status : String // running / exited / timed_out / killed
  exit_code : Int
  notified : Bool
}

///|
let g_jobs : Map[String, Job] = Map([])

///|
let g_job_order : Array[String] = []

///|
let g_job_seq : Ref[Int] = Ref(0)

///|
fn job_dir_for(cwd : String) -> String {
  if cwd != "" {
    let d = join_path(join_path(cwd, ".mooncoder"), "jobs")
    ensure_dir(d)
    d
  } else {
    let tmp = js_env_get("TEMP")
    let tmp = if tmp == "" { js_env_get("TMPDIR") } else { tmp }
    let base = if tmp == "" { "." } else { tmp }
    let d = join_path(base, "mooncoder-jobs")
    ensure_dir(d)
    d
  }
}

///|
pub fn job_cwd(cwd : String) -> String {
  if cwd != "" {
    cwd
  } else {
    let c = js_get_cwd()
    if c == "" { "." } else { c }
  }
}

///|
fn start_job_process(
  label : String,
  cmdline : String,
  cwd : String,
  timeout_ms : Int,
) -> String {
  let workdir = job_cwd(cwd)
  let dir = job_dir_for(workdir)
  g_job_seq.val += 1
  let seq = g_job_seq.val
  let id = "job-" + seq.to_string()
  let out_path = join_path(dir, id + "-stdout.log")
  let err_path = join_path(dir, id + "-stderr.log")
  let slot = c_bg_spawn(
    cstr(cmdline),
    cstr(workdir),
    cstr(out_path),
    cstr(err_path),
  )
  if slot <= 0L {
    let code = (-slot).to_int()
    let kind = if is_windows() { "Win32 错误 " } else { "errno " }
    return "ERROR: 启动后台作业失败（\{kind}\{code}）"
  }
  let pid = c_bg_pid(slot)
  let job = Job::{
    id,
    label,
    pid,
    slot,
    stdout_path: out_path,
    stderr_path: err_path,
    cwd: workdir,
    start_ms: js_now_ms(),
    timeout_ms,
    status: "running",
    exit_code: 0,
    notified: false,
  }
  g_jobs.set(id, job)
  g_job_order.push(id)
  // 上限保护：作业过多时清理最早的已结束作业并释放 C 侧槽位。
  while g_job_order.length() > 32 {
    let mut removed = false
    let mut i = 0
    while i < g_job_order.length() && !removed {
      let old_id = g_job_order[i]
      match g_jobs.get(old_id) {
        Some(j) =>
          if j.status != "running" {
            ignore(c_bg_close(j.slot))
            ignore(g_jobs.remove(old_id))
            ignore(g_job_order.remove(i))
            removed = true
          }
        None => {
          ignore(g_job_order.remove(i))
          removed = true
        }
      }
      if !removed {
        i += 1
      }
    }
    if !removed {
      break
    }
  }
  log_append("后台作业启动: \{id} pid=\{pid} label=\{label}")
  id
}

///|
pub fn job_started_message(id : String, label : String) -> String {
  if id.has_prefix("ERROR") {
    id
  } else {
    let clipped = if label.length() > 160 {
      substr_by_code(label, 0, 160) + "…"
    } else {
      label
    }
    "job_id=\{id}\n已启动后台作业 \{id}：\{clipped}\n（用 job_output 轮询输出，job_wait 等待完成，job_kill 终止，job_list 查看全部）"
  }
}

///|
/// 以系统 shell 启动后台命令。Windows 默认 PowerShell（-EncodedCommand，避免引号拼接），
/// 可显式传 shell="cmd" 走 cmd.exe；POSIX 走 /bin/sh。
pub fn start_background_shell(
  command : String,
  cwd : String,
  timeout_ms : Int,
  shell~ : String = "auto",
) -> String {
  let wd = job_cwd(cwd)
  match resolve_shell_kind(shell) {
    Err(msg) => "ERROR: " + msg
    Ok("powershell") => {
      let cmdline = build_powershell_cmdline(powershell_shell_script(command))
      start_job_process(command, cmdline, wd, timeout_ms)
    }
    Ok("cmd") => {
      let cmdline = if is_windows() {
        "cmd /d /c chcp 65001 >nul & " + command
      } else {
        command
      }
      start_job_process(command, cmdline, wd, timeout_ms)
    }
    Ok(_) => start_job_process(command, command, wd, timeout_ms)
  }
}

///|
/// 以程序 + 参数启动后台作业（不经 shell）。
pub fn start_background_program(
  label : String,
  program : String,
  args : Array[String],
  cwd : String,
  timeout_ms : Int,
) -> String {
  let wd = job_cwd(cwd)
  let cmdline = if is_windows() {
    build_win_cmdline(program, args)
  } else {
    build_posix_cmdline(program, args)
  }
  start_job_process(label, cmdline, wd, timeout_ms)
}

///|
fn refresh_job(id : String) -> Job? {
  match g_jobs.get(id) {
    None => None
    Some(j) => {
      if j.status == "running" {
        let mut cur = j
        let code = c_bg_poll(j.slot)
        if code != job_running_sentinel {
          cur = { ..cur, status: "exited", exit_code: code }
        } else if j.timeout_ms > 0 &&
          js_now_ms() - j.start_ms > j.timeout_ms.to_double() {
          ignore(c_bg_kill(j.slot))
          cur = { ..cur, status: "timed_out", exit_code: -1 }
        }
        g_jobs.set(id, cur)
        Some(cur)
      } else {
        Some(j)
      }
    }
  }
}

///|
fn read_job_stream(path : String) -> String {
  if path != "" && js_path_exists(path) {
    js_read_file(path)
  } else {
    ""
  }
}

///|
fn clip_tail(s : String, max_chars : Int) -> String {
  let t = s.trim().to_owned()
  if max_chars <= 0 || t.length() <= max_chars {
    return t
  }
  let omitted = t.length() - max_chars
  "…（前部省略 \{omitted} 字符）\n" +
  substr_by_code(t, omitted, max_chars)
}

///|
fn job_status_text(j : Job) -> String {
  match j.status {
    "exited" => "exited (exit_code=\{j.exit_code})"
    "timed_out" => "timed_out (exit_code=\{j.exit_code})"
    "killed" => "killed (exit_code=\{j.exit_code})"
    _ => "running"
  }
}

///|
fn render_job_output(j : Job, max_chars : Int) -> String {
  let elapsed = ((js_now_ms() - j.start_ms) / 1000.0)
  let elapsed_text = if elapsed < 0.0 { "0.0" } else { elapsed.to_string() }
  let sb = StringBuilder()
  sb.write_string(
    "[job \{j.id}] status=\{job_status_text(j)} pid=\{j.pid} elapsed=\{elapsed_text}s\n",
  )
  sb.write_string("cwd: \{j.cwd}\n")
  let out = read_job_stream(j.stdout_path)
  let err = read_job_stream(j.stderr_path)
  if out.trim() == "" && err.trim() == "" {
    sb.write_string("(暂无输出)\n")
  } else {
    if out.trim() != "" {
      sb.write_string("--- stdout ---\n")
      sb.write_string(clip_tail(out, max_chars))
      sb.write_char('\n')
    }
    if err.trim() != "" {
      sb.write_string("--- stderr ---\n")
      sb.write_string(clip_tail(err, max_chars))
      sb.write_char('\n')
    }
  }
  sb.to_string()
}

///|
pub fn job_output_text(id : String, max_chars~ : Int = 8000) -> String {
  match refresh_job(id) {
    None => "ERROR: 作业不存在: " + id
    Some(j) => render_job_output(j, max_chars)
  }
}

///|
pub fn job_kill_text(id : String) -> String {
  match refresh_job(id) {
    None => "ERROR: 作业不存在: " + id
    Some(j) =>
      if j.status != "running" {
        "作业 \{id} 已结束（\{job_status_text(j)}），无需终止。"
      } else {
        ignore(c_bg_kill(j.slot))
        let done = { ..j, status: "killed", exit_code: 1 }
        g_jobs.set(id, done)
        log_append("后台作业终止: \{id} pid=\{j.pid}")
        "已终止作业 \{id}（pid=\{j.pid}）。\n" + render_job_output(done, 4000)
      }
  }
}

///|
pub fn job_list_text() -> String {
  let sb = StringBuilder()
  let mut count = 0
  for id in g_job_order {
    match refresh_job(id) {
      Some(j) => {
        if count == 0 {
          sb.write_string("[jobs]\n")
        }
        count += 1
        sb.write_string(
          "\{j.id} status=\{job_status_text(j)} pid=\{j.pid} label=\{j.label}\n",
        )
      }
      None => ()
    }
  }
  if count == 0 {
    "(没有后台作业)"
  } else {
    sb.to_string()
  }
}

///|
/// 轮询直到作业结束、超时或收到停止请求；返回是否在超时前结束。
fn wait_job_until(
  id : String,
  timeout_ms : Int,
  should_stop~ : () -> Bool = fn() { false },
) -> Bool {
  let start = js_now_ms()
  let limit = if timeout_ms < 0 { 0 } else { timeout_ms }
  while true {
    if should_stop() {
      return false
    }
    match refresh_job(id) {
      None => return false
      Some(j) =>
        if j.status != "running" {
          return true
        }
    }
    if js_now_ms() - start >= limit.to_double() {
      return false
    }
    ignore(c_sleep_ms(50))
  }
  false
}

///|
pub fn job_wait_text_sync(
  id : String,
  timeout_ms~ : Int = 30000,
  should_stop~ : () -> Bool = fn() { false },
) -> String {
  let done = wait_job_until(id, timeout_ms, should_stop~)
  let status_note = if done {
    ""
  } else if should_stop() {
    "（已请求停止，停止等待；作业仍在运行）\n"
  } else {
    "（等待超时，作业仍在运行）\n"
  }
  status_note + job_output_text(id, max_chars=8000)
}

///|
pub async fn job_wait_text_async(
  id : String,
  timeout_ms~ : Int = 30000,
  should_stop~ : () -> Bool = fn() { false },
) -> String {
  let start = js_now_ms()
  let limit = if timeout_ms < 0 { 0 } else { timeout_ms }
  let mut done = false
  let mut stopped = false
  while true {
    if should_stop() {
      stopped = true
      break
    }
    match refresh_job(id) {
      None => return "ERROR: 作业不存在: " + id
      Some(j) =>
        if j.status != "running" {
          done = true
          break
        }
    }
    if js_now_ms() - start >= limit.to_double() {
      break
    }
    @async.sleep(50)
  }
  let status_note = if done {
    ""
  } else if stopped {
    "（已请求停止，停止等待；作业仍在运行）\n"
  } else {
    "（等待超时，作业仍在运行）\n"
  }
  status_note + job_output_text(id, max_chars=8000)
}

///|
/// 桌面端完成通知：返回本次新完成的作业通知文本（每个作业只通知一次）。
pub fn poll_job_notifications() -> Array[String] {
  let out : Array[String] = []
  for id in g_job_order {
    match refresh_job(id) {
      Some(j) =>
        if j.status != "running" && !j.notified {
          g_jobs.set(id, { ..j, notified: true })
          out.push(
            "后台作业 \{j.id} 已完成（\{job_status_text(j)}）: \{j.label}",
          )
        }
      None => ()
    }
  }
  out
}

///|
/// 作业清理：终止所有运行中作业并释放句柄（测试用）。
pub fn kill_all_jobs() -> Unit {
  for id in g_job_order {
    match g_jobs.get(id) {
      Some(j) =>
        if j.status == "running" {
          ignore(c_bg_kill(j.slot))
        }
      None => ()
    }
  }
}
