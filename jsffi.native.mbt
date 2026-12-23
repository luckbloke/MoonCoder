// libc / platform FFI bindings (native backend, Windows + POSIX).
// All OS-specific work lives in stub.c behind mc_* wrappers taking UTF-8.

// ---- low-level libc / platform ----

#borrow(buf)
extern "C" fn c_fread(buf : FixedArray[Byte], esize : Int, n : Int, f : Int64) -> Int = "fread"

#borrow(buf)
extern "C" fn c_fwrite(buf : FixedArray[Byte], esize : Int, n : Int, f : Int64) -> Int = "fwrite"

extern "C" fn c_fclose(f : Int64) -> Int = "fclose"

extern "C" fn c_fseek(f : Int64, off : Int64, origin : Int) -> Int = "fseek"

extern "C" fn c_ftell(f : Int64) -> Int64 = "ftell"

extern "C" fn c_getchar() -> Int = "getchar"

#borrow(s)
extern "C" fn c_fputs(s : Bytes, f : Int64) -> Int = "fputs"

extern "C" fn c_fflush(f : Int64) -> Int = "fflush"

// Platform wrappers (stub.c)
extern "C" fn c_is_windows() -> Int = "mc_is_windows"

extern "C" fn c_iob(index : Int) -> Int64 = "mc_iob"

extern "C" fn c_console_prepare() -> Int = "mc_console_prepare"

#borrow(out)
extern "C" fn c_read_console_line(out : FixedArray[Byte], cap : Int) -> Int = "mc_read_console_line"

#borrow(inp, out)
extern "C" fn c_gbk_decode(inp : FixedArray[Byte], len : Int, out : FixedArray[Byte], cap : Int) -> Int = "mc_gbk_decode"

#borrow(path)
extern "C" fn c_file_exists(path : Bytes) -> Int = "mc_file_exists"

#borrow(path)
extern "C" fn c_is_dir(path : Bytes) -> Int = "mc_is_dir"

#borrow(path)
extern "C" fn c_delete_file(path : Bytes) -> Int = "mc_delete_file"

#borrow(path)
extern "C" fn c_create_dir(path : Bytes) -> Int = "mc_create_dir"

#borrow(src, dst)
extern "C" fn c_move_file_replace(src : Bytes, dst : Bytes) -> Int = "mc_move_file_replace"

#borrow(path, mode)
extern "C" fn c_fopen(path : Bytes, mode : Bytes) -> Int64 = "mc_fopen"

#borrow(path, out)
extern "C" fn c_list_dir(path : Bytes, out : FixedArray[Byte], cap : Int) -> Int = "mc_list_dir"

#borrow(out)
extern "C" fn c_get_cwd(out : FixedArray[Byte], cap : Int) -> Int = "mc_get_cwd"

#borrow(path)
extern "C" fn c_chdir(path : Bytes) -> Int = "mc_chdir"

#borrow(name, out)
extern "C" fn c_env_get(name : Bytes, out : FixedArray[Byte], cap : Int) -> Int = "mc_env_get"

#borrow(out)
extern "C" fn c_get_temp_dir(out : FixedArray[Byte], cap : Int) -> Int = "mc_get_temp_dir"

#borrow(out)
extern "C" fn c_get_exe_path(out : FixedArray[Byte], cap : Int) -> Int = "mc_get_exe_path"

#borrow(out)
extern "C" fn c_get_cmdline(out : FixedArray[Byte], cap : Int) -> Int = "mc_get_cmdline"

extern "C" fn c_argc() -> Int = "mc_argc"

#borrow(out)
extern "C" fn c_argv_get(idx : Int, out : FixedArray[Byte], cap : Int) -> Int = "mc_argv_get"

extern "C" fn c_now_ms() -> Int64 = "mc_now_ms"

extern "C" fn c_uptime_ms() -> Int64 = "mc_uptime_ms"

#borrow(cmdline)
extern "C" fn c_run_process_hidden(cmdline : Bytes) -> Unit = "mc_run_process_hidden"

#borrow(cmdline)
extern "C" fn c_run_process_no_window(cmdline : Bytes) -> Unit = "mc_run_process_no_window"

#borrow(cmdline, cwd, out_path, err_path, exit_out)
extern "C" fn c_exec_capture(
  cmdline : Bytes,
  cwd : Bytes,
  timeout_ms : Int,
  out_path : Bytes,
  err_path : Bytes,
  exit_out : FixedArray[Byte],
) -> Int = "mc_exec_capture"

extern "C" fn c_kill_tree(pid : Int) -> Int = "mc_kill_tree"

#borrow(path)
extern "C" fn c_shell_open(path : Bytes) -> Unit = "mc_shell_open"

#borrow(title, initial, out)
extern "C" fn c_pick_folder(
  title : Bytes,
  initial : Bytes,
  out : FixedArray[Byte],
  cap : Int,
) -> Int = "mc_pick_folder"

// ---- helpers ----

pub fn is_windows() -> Bool {
  c_is_windows() != 0
}

/// UTF-8 bytes with a trailing NUL, suitable as a C string argument.
fn cstr(s : String) -> Bytes {
  let b = @utf8.encode(s)
  let arr = b.to_fixedarray()
  let out : FixedArray[Byte] = FixedArray::make(arr.length() + 1, b'\x00')
  out.blit_from_bytes(0, b, 0, b.length())
  Bytes::from_array(out)
}

fn bytes_from_prefix(buf : FixedArray[Byte], n : Int) -> Bytes {
  let out : FixedArray[Byte] = FixedArray::make(n, b'\x00')
  buf.blit_to(out, len=n)
  Bytes::from_array(out)
}

/// Decode a NUL-padded byte buffer up to the first NUL.
fn bytes_to_string_stop(buf : FixedArray[Byte]) -> String {
  let mut n = 0
  while n < buf.length() && buf[n].to_int() != 0 {
    n += 1
  }
  bytes_to_string(bytes_from_prefix(buf, n))
}

fn bytes_to_string(b : Bytes) -> String {
  try @utf8.decode(b.exact_view()) catch {
    _ => ""
  }
}

fn fopen_utf8(path : String, mode : String) -> Int64 {
  c_fopen(cstr(path), cstr(mode))
}

fn join_path(dir : String, child : String) -> String {
  if dir == "" {
    return child
  }
  if dir.has_suffix("\\") || dir.has_suffix("/") {
    dir + child
  } else if is_windows() {
    dir + "\\" + child
  } else {
    dir + "/" + child
  }
}

fn ensure_trailing_sep(dir : String) -> String {
  if dir == "" {
    if is_windows() { "." } else { "/" }
  } else if dir.has_suffix("\\") || dir.has_suffix("/") {
    dir
  } else if is_windows() {
    dir + "\\"
  } else {
    dir + "/"
  }
}

// ---- console control ----

/// Unbuffered stdout write (streaming output).
pub fn print_str(s : String) -> Unit {
  // 传统 conhost 的字库没有 emoji：直接写 UTF-8 会显示成「缺字方框」，
  // 看起来像乱码。控制台不支持时丢掉这些码点；重定向到管道/文件时保持原样
  // （脚本拿到的仍是模型原文）。
  let text = if g_console_out.val && !g_console_pictographs_ok.val {
    console_strip_pictographs(s)
  } else {
    s
  }
  let f = c_iob(1)
  let _ = c_fputs(cstr(text), f)
  let _ = c_fflush(f)
}

/// Unbuffered stderr write（不污染 stdout 管道，供 CLI 拒绝/提示信息使用）。
pub fn print_err_str(s : String) -> Unit {
  let text = if g_console_out.val && !g_console_pictographs_ok.val {
    console_strip_pictographs(s)
  } else {
    s
  }
  let f = c_iob(2)
  let _ = c_fputs(cstr(text), f)
  let _ = c_fflush(f)
}

/// 控制台字库渲染不了、只会显示缺字方框的码点：
/// 彩色 emoji（U+1F000 起）、变体选择符 15/16、ZWJ、组合用 keycap、U+FFFD。
fn console_pictograph(code : Int) -> Bool {
  code >= 0x1F000 ||
  code == 0xFE0E ||
  code == 0xFE0F ||
  code == 0x200D ||
  code == 0x20E3 ||
  code == 0xFFFD
}

/// 按码点删除控制台无法显示的字符（只在「真的写进 conhost」时调用）。
fn console_strip_pictographs(s : String) -> String {
  // 绝大多数行没有 emoji：先扫一遍，避免每个流式分片都重建字符串。
  let mut dirty = false
  for ch in s {
    if console_pictograph(ch.to_int()) {
      dirty = true
      break
    }
  }
  if !dirty {
    return s
  }
  let sb = StringBuilder()
  for ch in s {
    if !console_pictograph(ch.to_int()) {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

pub extern "C" fn quit_code(code : Int) -> Unit = "exit"

// ---- files ----

/// 二进制读取整个文件（供图片附件 base64 编码用）。失败返回 None。
/// 读取整个文件的字节上限：防止损坏/异常巨大的文件一次性分配把进程拖死。
const READ_FILE_MAX_BYTES : Int64 = 134217728L // 128 MiB

pub fn js_read_file_bytes(path : String) -> Bytes? {
  let f = fopen_utf8(path, "rb")
  if f == 0L {
    return None
  }
  let _ = c_fseek(f, 0L, 2) // SEEK_END
  let size = c_ftell(f)
  let _ = c_fseek(f, 0L, 0) // SEEK_SET
  if size <= 0L {
    let _ = c_fclose(f)
    return Some(Bytes::make(0, b'\x00'))
  }
  if size > READ_FILE_MAX_BYTES {
    let _ = c_fclose(f)
    return None
  }
  let buf : FixedArray[Byte] = FixedArray::make(size.to_int(), b'\x00')
  let _ = c_fread(buf, 1, size.to_int(), f)
  let _ = c_fclose(f)
  Some(Bytes::from_array(buf))
}

fn read_whole_file(path : String) -> String? {
  let f = fopen_utf8(path, "rb")
  if f == 0L {
    return None
  }
  let _ = c_fseek(f, 0L, 2) // SEEK_END
  let size = c_ftell(f)
  let _ = c_fseek(f, 0L, 0) // SEEK_SET
  if size <= 0L {
    let _ = c_fclose(f)
    return Some("")
  }
  if size > READ_FILE_MAX_BYTES {
    let _ = c_fclose(f)
    return None
  }
  let buf : FixedArray[Byte] = FixedArray::make(size.to_int() + 1, b'\x00')
  let _ = c_fread(buf, 1, size.to_int(), f)
  let _ = c_fclose(f)
  let b = bytes_from_prefix(buf, size.to_int())
  let s = bytes_to_string(b)
  // 严格 UTF-8 解码失败（返回空）时回退 GBK(CP936)：兼容旧版在中文 Windows
  // 上写出的配置文件与命令输出，避免自定义模型等设置被静默丢弃。
  if s == "" && b.length() > 0 {
    Some(gbk_decode(b))
  } else {
    Some(s)
  }
}

/// UTF-8 字符串转 UTF-16LE 字节（无终止符），用于 PowerShell -EncodedCommand。
fn utf16le_bytes(s : String) -> Bytes {
  let out : Array[Byte] = []
  for ch in s {
    let code = ch.to_int()
    if code < 0x10000 {
      out.push((code & 0xFF).to_byte())
      out.push(((code >> 8) & 0xFF).to_byte())
    } else {
      let v = code - 0x10000
      let hi = 0xD800 + (v >> 10)
      let lo = 0xDC00 + (v & 0x3FF)
      out.push((hi & 0xFF).to_byte())
      out.push(((hi >> 8) & 0xFF).to_byte())
      out.push((lo & 0xFF).to_byte())
      out.push(((lo >> 8) & 0xFF).to_byte())
    }
  }
  let arr : FixedArray[Byte] = FixedArray::make(out.length(), b'\x00')
  for i, b in out {
    arr[i] = b
  }
  Bytes::from_array(arr)
}

///|
/// 每调用唯一的临时文件名：时间戳 + 进程内序号 + 随机数，
/// 避免并发任务互相覆盖临时目录下的固定文件。
let g_native_tmp_seq : Ref[Int] = Ref(0)

///|
fn native_tmp_file(prefix : String, ext : String) -> String {
  let tmpbuf : FixedArray[Byte] = FixedArray::make(4096, b'\x00')
  let n = c_get_temp_dir(tmpbuf, 4096)
  let raw_dir = if n > 0 {
    bytes_to_string(bytes_from_prefix(tmpbuf, n))
  } else if is_windows() {
    ".\\"
  } else {
    "/tmp/"
  }
  let tmpdir = ensure_trailing_sep(raw_dir)
  g_native_tmp_seq.val += 1
  let stamp = js_ms_to_string(js_now_ms())
  let rnd = @random.uint32(limit=1000000000).to_string()
  tmpdir +
  prefix +
  stamp +
  "-" +
  g_native_tmp_seq.val.to_string() +
  "-" +
  rnd +
  ext
}

fn run_capture(cmd : String) -> String {
  if is_windows() {
    let tmp = native_tmp_file("mooncoder-tmp-output-", ".txt")
    let cmdline = "cmd /c chcp 65001 >nul & " + cmd + " > \"" + tmp + "\" 2>&1"
    c_run_process_hidden(cstr(cmdline))
    let out = match read_whole_file(tmp) {
      Some(s) => s
      None => ""
    }
    let _ = c_delete_file(cstr(tmp))
    out
  } else {
    // POSIX: mc_exec_capture 经 /bin/sh -c 执行并捕获 stdout/stderr。
    let r = js_exec_sync(cmd, "", 0)
    if r.spawn_error != "" {
      "ERROR: " + r.spawn_error
    } else {
      r.combined()
    }
  }
}

/// 同步执行捕获结果：退出码、超时标志、启动错误、stdout/stderr（已解码）。
pub struct SyncExecRaw {
  exit_code : Int
  timed_out : Bool
  spawn_error : String
  stdout : String
  stderr : String
}

///|
pub fn SyncExecRaw::combined(self : SyncExecRaw) -> String {
  if self.stdout == "" {
    self.stderr
  } else if self.stderr == "" {
    self.stdout
  } else {
    self.stdout + "\n" + self.stderr
  }
}

/// 递归结束指定 PID 及其全部后代进程（取消/超时清理用）。
pub fn js_kill_tree(pid : Int) -> Unit {
  ignore(c_kill_tree(pid))
}

///|
/// 同步执行一条完整命令行，带超时。
/// Windows: CreateProcessW；POSIX: /bin/sh -c。
/// 仅供 CLI / 测试的同步路径使用；桌面异步路径走 @process。
pub fn js_exec_sync(
  cmdline : String,
  cwd : String,
  timeout_ms : Int,
) -> SyncExecRaw {
  let out_path = native_tmp_file("mooncoder-tmp-stdout-", ".txt")
  let err_path = native_tmp_file("mooncoder-tmp-stderr-", ".txt")
  let exit_buf : FixedArray[Byte] = FixedArray::make(4, b'\x00')
  let status = c_exec_capture(
    cstr(cmdline),
    cstr(cwd),
    timeout_ms,
    cstr(out_path),
    cstr(err_path),
    exit_buf,
  )
  let stdout = match read_whole_file(out_path) {
    Some(s) => s
    None => ""
  }
  let stderr = match read_whole_file(err_path) {
    Some(s) => s
    None => ""
  }
  let _ = c_delete_file(cstr(out_path))
  let _ = c_delete_file(cstr(err_path))
  let code = exit_buf[0].to_int() | (exit_buf[1].to_int() << 8) |
    (exit_buf[2].to_int() << 16) |
    (exit_buf[3].to_int() << 24)
  if status < 0 {
    let prefix = if is_windows() { "Win32 错误 " } else { "进程启动失败 " }
    { exit_code: -1, timed_out: false, spawn_error: prefix + (-status).to_string(), stdout: "", stderr: "" }
  } else {
    { exit_code: code, timed_out: status == 1, spawn_error: "", stdout, stderr }
  }
}

// ---- public API ----

/// Split a Windows command line (quotes-aware), first token (program path)
/// dropped to match node `process.argv.slice(2)`.
fn split_command_line(line : String) -> Array[String] {
  let out : Array[String] = []
  let buf = StringBuilder()
  let mut in_quotes = false
  let mut has_token = false
  for ch in line {
    let c : Char = ch
    if c == '"' {
      in_quotes = if in_quotes { false } else { true }
      has_token = true
    } else if c == ' ' || c == '\t' {
      if in_quotes {
        buf.write_char(c)
        has_token = true
      } else if has_token {
        out.push(buf.to_string().trim().to_owned())
        buf.reset()
        has_token = false
      }
    } else {
      buf.write_char(c)
      has_token = true
    }
  }
  if has_token {
    out.push(buf.to_string().trim().to_owned())
  }
  // drop the program name
  if out.length() > 0 {
    let _ = out.remove(0)
  }
  out
}

pub fn physical_argv() -> FixedArray[String] {
  if is_windows() {
    // Use the command line so non-ASCII arguments survive.
    let buf : FixedArray[Byte] = FixedArray::make(65536, b'\x00')
    let n = c_get_cmdline(buf, 65536)
    if n <= 0 {
      return FixedArray::make(0, "")
    }
    let line = bytes_to_string(bytes_from_prefix(buf, n))
    let args = split_command_line(line)
    let out : FixedArray[String] = FixedArray::make(args.length(), "")
    for i, a in args {
      out[i] = a
    }
    return out
  }
  let argc = c_argc()
  let args : Array[String] = []
  let buf : FixedArray[Byte] = FixedArray::make(65536, b'\x00')
  let mut i = 1
  while i < argc {
    let n = c_argv_get(i, buf, 65536)
    if n >= 0 {
      args.push(bytes_to_string(bytes_from_prefix(buf, n)))
    }
    i += 1
  }
  let out : FixedArray[String] = FixedArray::make(args.length(), "")
  for j, a in args {
    out[j] = a
  }
  out
}

///|
/// 运行中 exe 所在目录（无尾部分隔符）。
pub fn exe_dir() -> String {
  let buf : FixedArray[Byte] = FixedArray::make(4096, b'\x00')
  let n = c_get_exe_path(buf, 4096)
  if n <= 0 {
    return "."
  }
  let full = bytes_to_string(bytes_from_prefix(buf, n))
  let mut cut = -1
  let mut i = 0
  for ch in full {
    if ch == '\\' || ch == '/' {
      cut = i
    }
    i += 1
  }
  if cut <= 0 {
    if cut == 0 && !is_windows() {
      return "/"
    }
    return "."
  }
  let sb = StringBuilder()
  let mut j = 0
  for ch in full {
    if j < cut {
      sb.write_char(ch)
    }
    j += 1
  }
  let dir = sb.to_string()
  if dir == "" { "." } else { dir }
}

/// Current process working directory (diagnostics / plugin discovery base).
pub fn js_get_cwd() -> String {
  let buf : FixedArray[Byte] = FixedArray::make(32768, b'\x00')
  let n = c_get_cwd(buf, 32768)
  if n <= 0 {
    ""
  } else {
    bytes_to_string(bytes_from_prefix(buf, n))
  }
}

pub fn js_env_get(name : String) -> String {
  let buf : FixedArray[Byte] = FixedArray::make(65536, b'\x00')
  let n = c_env_get(cstr(name), buf, 65536)
  if n < 0 {
    ""
  } else if n == 0 {
    ""
  } else {
    bytes_to_string(bytes_from_prefix(buf, n))
  }
}

pub fn env_get(name : String) -> Option[String] {
  let v = js_env_get(name)
  if v == "" {
    None
  } else {
    Some(v)
  }
}

/// 取路径的上一级目录（无尾部分隔符）。没有分隔符时返回 ""。
fn parent_dir(path : String) -> String {
  let mut cut = -1
  let mut i = 0
  for ch in path {
    if ch == '\\' || ch == '/' {
      cut = i
    }
    i += 1
  }
  if cut <= 0 {
    if cut == 0 && path.has_prefix("/") {
      return "/"
    }
    return ""
  }
  let sb = StringBuilder()
  let mut j = 0
  for ch in path {
    if j < cut {
      sb.write_char(ch)
    }
    j += 1
  }
  let out = sb.to_string()
  if out == "" { "/" } else { out }
}

/// 读取密钥文件；不存在或内容为空返回 None。
fn read_key_file(path : String) -> Option[String] {
  if path == "" || !js_path_exists(path) {
    return None
  }
  let k = js_read_file(path).trim().to_owned()
  if k == "" || k.has_prefix("ERROR:") {
    None
  } else {
    Some(k)
  }
}

/// API key resolution: env vars, then the local secrets file.
pub fn resolve_api_key() -> Option[String] {
  let names = ["ZAI_CODING_CN_API_KEY", "DEEPSEEK_API_KEY"]
  for n in names {
    match env_get(n) {
      Some(k) if k != "" => return Some(k)
      _ => ()
    }
  }
  let cwd = js_get_cwd()
  let exe = exe_dir()
  let up = parent_dir(exe)
  let cands : Array[String] = []
  match env_get("MOONCODER_SECRETS_DIR") {
    Some(d) if d != "" => cands.push(join_path(d, "zai_key.txt"))
    _ => ()
  }
  cands.push(join_path(join_path(cwd, "secrets"), "zai_key.txt"))
  cands.push(join_path(cwd, "zai_key.txt"))
  if exe != "" && exe != "." {
    cands.push(join_path(join_path(exe, "secrets"), "zai_key.txt"))
    cands.push(join_path(exe, "zai_key.txt"))
  }
  if up != "" {
    cands.push(join_path(join_path(up, "secrets"), "zai_key.txt"))
    cands.push(join_path(up, "zai_key.txt"))
  }
  for p in cands {
    match read_key_file(p) {
      Some(k) => {
        log_append("resolve_api_key: 命中密钥文件 " + p)
        return Some(k)
      }
      None => ()
    }
  }
  log_append("resolve_api_key: 未找到密钥，候选 " + cands.length().to_string() + " 个")
  None
}

pub fn js_read_file(path : String) -> String {
  match read_whole_file(path) {
    Some(s) => s
    None => "ERROR: 无法读取文件: " + path
  }
}

/// 写文件并返回是否完整成功（打开 / 写入 / 关闭任一失败都返回 false）。
pub fn js_write_file_ok(path : String, content : String) -> Bool {
  let f = fopen_utf8(path, "wb")
  if f == 0L {
    log_append("js_write_file 打开失败: " + path)
    return false
  }
  let data = @utf8.encode(content)
  let buf = data.to_fixedarray()
  let mut ok = data.length() == 0
  if data.length() > 0 {
    let written = c_fwrite(buf, 1, data.length(), f)
    ok = written == data.length()
  }
  let closed = c_fclose(f)
  if closed != 0 {
    ok = false
  }
  if !ok {
    log_append("js_write_file 写入失败: " + path)
  }
  ok
}

pub fn js_write_file(path : String, content : String) -> Unit {
  ignore(js_write_file_ok(path, content))
}

///|
/// 原子写（带成功结果）：先写同目录 tmp 文件，再替换目标。
/// tmp 写失败时绝不 rename，避免把旧的有效文件覆盖成半截内容。
pub fn js_write_file_atomic_checked(path : String, content : String) -> Bool {
  if !js_write_file_ok(path + ".tmp", content) {
    return false
  }
  let moved = c_move_file_replace(cstr(path + ".tmp"), cstr(path))
  if moved != 0 {
    return true
  }
  log_append("atomic rename 失败，回退覆盖写: " + path)
  js_write_file_ok(path, content)
}

///|
/// 原子写：先写同目录 tmp 文件，再替换目标。
pub fn js_write_file_atomic(path : String, content : String) -> Unit {
  ignore(js_write_file_atomic_checked(path, content))
}

///|
/// 移动/重命名文件（覆盖目标）。用于把损坏的会话文件隔离备份。
pub fn js_rename_file(src : String, dst : String) -> Bool {
  c_move_file_replace(cstr(src), cstr(dst)) != 0
}

///|
/// 删除文件（不存在视为成功）。仅用于临时文件 / 测试清理。
pub fn js_delete_file(path : String) -> Bool {
  if !js_path_exists(path) {
    return true
  }
  c_delete_file(cstr(path)) != 0
}

pub fn js_path_exists(path : String) -> Bool {
  c_file_exists(cstr(path)) != 0
}

/// 路径是否为目录。
pub fn js_is_dir(path : String) -> Bool {
  c_is_dir(cstr(path)) != 0
}

pub fn js_list_dir(path : String) -> String {
  let cap = 1024 * 1024
  let buf : FixedArray[Byte] = FixedArray::make(cap, b'\x00')
  let n = c_list_dir(cstr(path), buf, cap)
  if n < 0 {
    return "ERROR: 目录不存在或无法读取: " + path
  }
  bytes_to_string(bytes_from_prefix(buf, n))
}

/// 在指定目录执行命令（同步路径）。cwd 为空时沿用进程级 tool_cwd。
pub fn js_run_command_in(cmd : String, cwd : String) -> String {
  let dir = if cwd != "" { cwd } else { g_tool_cwd_cell.val }
  if is_windows() {
    if dir != "" {
      let _ = c_chdir(cstr(dir))
    }
    run_capture("cmd /c chcp 65001 >nul & " + cmd)
  } else {
    let r = js_exec_sync(cmd, dir, 0)
    if r.spawn_error != "" {
      "ERROR: " + r.spawn_error
    } else {
      r.combined()
    }
  }
}

pub fn js_run_command(cmd : String) -> String {
  let cwd = g_tool_cwd_cell.val
  if is_windows() {
    if cwd != "" {
      let _ = c_chdir(cstr(cwd))
    }
    run_capture("cmd /c chcp 65001 >nul & " + cmd)
  } else {
    let r = js_exec_sync(cmd, cwd, 0)
    if r.spawn_error != "" {
      "ERROR: " + r.spawn_error
    } else {
      r.combined()
    }
  }
}

///|
/// 弹出系统“选择文件夹”对话框，返回所选目录（取消返回 ""）。
pub fn js_pick_folder(initial : String) -> String {
  if !is_windows() {
    let buf : FixedArray[Byte] = FixedArray::make(4096, b'\x00')
    let rc = c_pick_folder(cstr("选择工作区目录"), cstr(initial), buf, 4096)
    if rc == 1 {
      let picked = bytes_to_string_stop(buf)
      if picked != "" {
        return picked
      }
    }
    log_append("目录选择: 用户取消或系统无可用对话框（zenity/kdialog）")
    return ""
  }
  let scratch = picker_scratch_dir()
  let result_file = join_path(scratch, "mooncoder-pick-folder.txt")
  let _ = c_delete_file(cstr(result_file))
  let script = folder_picker_script_template
    .replace(old="__TITLE__", new="选择工作区目录")
    .replace(old="__INITIAL__", new=ps_single_quote_escape(initial))
    .replace(old="__RESULT__", new=ps_single_quote_escape(result_file))
    .replace(old="__SCRATCH__", new=ps_single_quote_escape(scratch))
  // -EncodedCommand 以 base64(UTF-16LE) 传脚本，彻底避免引号/中文转义问题。
  let encoded = @base64.encode(utf16le_bytes(script).exact_view())
  c_run_process_no_window(cstr("powershell -NoProfile -STA -EncodedCommand " + encoded))
  let out = match read_whole_file(result_file) {
    Some(s) => s.trim().to_owned()
    None => ""
  }
  if out.has_prefix("ERR:") {
    log_append("目录选择失败: " + out)
    let _ = c_delete_file(cstr(result_file))
    return ""
  }
  let _ = c_delete_file(cstr(result_file))
  out
}

///|
/// 为选择框脚本挑选一个可写临时目录：系统 TEMP → TEMP\Low → 当前工作目录。
fn picker_scratch_dir() -> String {
  let tmpbuf : FixedArray[Byte] = FixedArray::make(4096, b'\x00')
  let n = c_get_temp_dir(tmpbuf, 4096)
  let tmpdir = if n > 0 {
    ensure_trailing_sep(bytes_to_string(bytes_from_prefix(tmpbuf, n)))
  } else {
    ""
  }
  let cands : Array[String] = []
  if tmpdir != "" {
    cands.push(tmpdir)
    cands.push(join_path(tmpdir, "Low"))
  }
  let cwd = js_get_cwd()
  if cwd != "" {
    cands.push(cwd)
  }
  for d in cands {
    let base = ensure_trailing_sep(d)
    let probe = base + "mooncoder-pick-probe.txt"
    let f = fopen_utf8(probe, "wb")
    if f != 0L {
      let _ = c_fclose(f)
      let _ = c_delete_file(cstr(probe))
      return base
    }
  }
  ensure_trailing_sep(js_get_cwd())
}

///|
/// 转义 PowerShell 单引号字符串内容（' → ''）。
fn ps_single_quote_escape(s : String) -> String {
  s.replace_all(old="'", new="''")
}

pub fn js_http_post(url : String, body : String, api_key : String) -> String {
  let body_file = native_tmp_file("mooncoder-body-", ".json")
  js_write_file(body_file, body)
  let auth = if api_key == "" {
    ""
  } else {
    "-H \"Authorization: Bearer " + api_key + "\" "
  }
  let out = run_capture(
    "curl -sS --max-time 300 -X POST -H \"Content-Type: application/json\" " +
    auth +
    "--data-binary @\"" +
    body_file +
    "\" " +
    url,
  )
  let _ = c_delete_file(cstr(body_file))
  out
}

///|
/// 同步 HTTP 请求（curl）：返回 (HTTP 状态码, 响应体)。状态码 0 表示传输失败，
/// 此时响应体是 curl 的错误输出。headers 写入临时文件交给 `-H @file`，body
/// 写入临时文件经 `--data-binary @file` 发送，避免把内容拼进 shell 命令行。
pub fn js_http_fetch_text(
  http_method : String,
  url : String,
  headers : Array[(String, String)],
  body : String,
  timeout_ms : Int,
) -> (Int, String) {
  let hdr_file = native_tmp_file("mooncoder-http-hdr-", ".txt")
  let hs = StringBuilder()
  for pair in headers {
    let (k, v) = pair
    hs.write_string(k)
    hs.write_string(": ")
    hs.write_string(v)
    hs.write_string("\r\n")
  }
  js_write_file(hdr_file, hs.to_string())
  let body_file = if body != "" {
    let bf = native_tmp_file("mooncoder-http-body-", ".txt")
    js_write_file(bf, body)
    bf
  } else {
    ""
  }
  let secs = if timeout_ms <= 0 {
    20
  } else if timeout_ms > 120000 {
    120
  } else {
    (timeout_ms + 999) / 1000
  }
  let follow = if http_method == "GET" { "-L " } else { "" }
  let body_args = if body_file != "" {
    "--data-binary @\"" + body_file + "\" "
  } else {
    ""
  }
  let marker = "__MC_HTTP_STATUS__:"
  let cmd = "curl -sS " +
    follow +
    "--max-time " +
    secs.to_string() +
    " -X " +
    http_method +
    " -H \"@" +
    hdr_file +
    "\" " +
    body_args +
    "\"" +
    url +
    "\" -w \"\\n" +
    marker +
    "%{http_code}\""
  let raw = run_capture(cmd)
  let _ = c_delete_file(cstr(hdr_file))
  if body_file != "" {
    let _ = c_delete_file(cstr(body_file))
  }
  match raw.rev_find(marker) {
    Some(i) => {
      let code_text = raw[i + marker.length():].trim().to_owned()
      let status = @string.parse_int(code_text) catch { _ => 0 }
      (status, raw[:i].trim().to_owned())
    }
    None => (0, raw.trim().to_owned())
  }
}

///|
/// 网页抓取用同步 GET：跟随重定向（仅 http/https）、自动解压（--compressed）、
/// 限制超时与响应大小。返回 (HTTP 状态码, 响应文本)；状态码 0 表示传输失败。
/// 调用方须保证 url 已做字符校验（不含双引号/反引号/$/反斜杠等 shell 元字符）。
pub fn js_http_fetch_get_bounded(
  url : String,
  headers : Array[(String, String)],
  timeout_ms : Int,
  max_bytes : Int,
) -> (Int, String) {
  let hdr_file = native_tmp_file("mooncoder-fetch-hdr-", ".txt")
  let hs = StringBuilder()
  for pair in headers {
    let (k, v) = pair
    hs.write_string(k)
    hs.write_string(": ")
    hs.write_string(v)
    hs.write_string("\r\n")
  }
  js_write_file(hdr_file, hs.to_string())
  let secs = if timeout_ms <= 0 {
    20
  } else if timeout_ms > 120000 {
    120
  } else {
    (timeout_ms + 999) / 1000
  }
  let limit = if max_bytes <= 0 { 4194304 } else { max_bytes }
  let marker = "__MC_HTTP_STATUS__:"
  let cmd = "curl -sS -L --compressed --proto-redir =http,https --max-time " +
    secs.to_string() +
    " --max-filesize " +
    limit.to_string() +
    " -H \"@" +
    hdr_file +
    "\" \"" +
    url +
    "\" -w \"\\n" +
    marker +
    "%{http_code}\""
  let raw = run_capture(cmd)
  let _ = c_delete_file(cstr(hdr_file))
  match raw.rev_find(marker) {
    Some(i) => {
      let code_text = raw[i + marker.length():].trim().to_owned()
      let status = @string.parse_int(code_text) catch { _ => 0 }
      (status, raw[:i].trim().to_owned())
    }
    None => {
      let msg = raw.trim().to_owned()
      if msg.contains("Maximum file size exceeded") {
        (0, "响应内容超过大小上限（" + (limit / 1024).to_string() + " KB）")
      } else {
        (0, msg)
      }
    }
  }
}

pub fn js_read_line() -> String {
  match read_line_opt() {
    Some(s) => s
    None => ""
  }
}

pub fn read_line_trim() -> String {
  js_read_line().trim().to_owned()
}

// ---- console setup ----

let g_console_ready : Ref[Bool] = Ref(false)

let g_console_in : Ref[Bool] = Ref(false)

let g_console_out : Ref[Bool] = Ref(false)

let g_console_ansi : Ref[Bool] = Ref(false)

/// stdout 控制台是否能渲染 emoji。
let g_console_pictographs_ok : Ref[Bool] = Ref(false)

/// One-time console setup (native CLI). Never fatal.
pub fn console_init() -> Unit {
  if g_console_ready.val {
    return
  }
  g_console_ready.val = true
  let flags = c_console_prepare()
  g_console_out.val = flags.land(1) != 0
  g_console_in.val = flags.land(2) != 0
  g_console_ansi.val = flags.land(4) != 0
  g_console_pictographs_ok.val = flags.land(8) != 0
}

/// Whether ANSI escape sequences / colors are safe for the current stdout.
pub fn console_ansi() -> Bool {
  console_init()
  g_console_ansi.val
}

/// Whether stdout is attached to a real console (not a pipe/file).
pub fn console_tty() -> Bool {
  console_init()
  g_console_out.val
}

/// Read one line from stdin. Returns None only on EOF.
pub fn read_line_opt() -> Option[String] {
  console_init()
  if g_console_in.val {
    let buf : FixedArray[Byte] = FixedArray::make(262144, b'\x00')
    let n = c_read_console_line(buf, 262144)
    if n == -2 {
      return None
    }
    if n >= 0 {
      return Some(bytes_to_string(bytes_from_prefix(buf, n)))
    }
    // Console read failed/unavailable → byte path.
  }
  read_line_bytes()
}

fn read_line_bytes() -> Option[String] {
  let raw : Array[Byte] = []
  let mut got_any = false
  while true {
    let c = c_getchar()
    if c == -1 {
      if !got_any {
        return None
      }
      break
    }
    got_any = true
    if c == 10 {
      break
    }
    if c == 13 {
      continue
    }
    raw.push(c.to_byte())
  }
  let arr : FixedArray[Byte] = FixedArray::make(raw.length(), b'\x00')
  for i, b in raw {
    arr[i] = b
  }
  let b = bytes_from_prefix(arr, raw.length())
  let s = bytes_to_string(b)
  if s == "" && b.length() > 0 {
    Some(gbk_decode(b))
  } else {
    Some(s)
  }
}

pub fn js_substr(s : String, start : Int, len : Int) -> String {
  let n = s.length()
  if len <= 0 || n == 0 {
    return ""
  }
  let st = start.clamp(min=0, max=n)
  let en = (st + len).clamp(min=st, max=n)
  s[st:en].to_owned()
}

/// 墙钟毫秒（Unix epoch）。
pub fn js_now_ms() -> Double {
  c_now_ms().to_double()
}

/// 单调毫秒（仅用于超时/节流，不落盘）。
pub fn js_uptime_ms() -> Double {
  c_uptime_ms().to_double()
}

/// Double 毫秒 → 十进制字符串（落盘 / 日志用）。
pub fn js_ms_to_string(ms : Double) -> String {
  if ms <= 0.0 {
    "0"
  } else {
    ms.to_int64().to_string()
  }
}

/// Public wrapper around the directory listing (desktop workspace panel).
pub fn list_dir_public(path : String) -> String {
  js_list_dir(path)
}

// ---- debug file log + tool working directory ----

/// Set the working directory used by js_run_command / execute_tool.
pub fn set_tool_cwd(dir : String) -> Unit {
  g_tool_cwd_cell.val = dir
}

let g_tool_cwd_cell : Ref[String] = Ref("")

pub fn tool_cwd() -> String {
  g_tool_cwd_cell.val
}

let g_log_dir : Ref[String] = Ref("")

/// 初始化日志目录（在 `main` 最前面调用，传 exe 所在目录）。
pub fn log_init(dir : String) -> Unit {
  g_log_dir.val = dir
}

fn log_path() -> String {
  let env = js_env_get("MOONCODER_LOG")
  if env == "0" || env == "off" {
    return ""
  }
  if env != "" && env != "1" {
    return env
  }
  if g_log_dir.val == "" {
    return ""
  }
  join_path(g_log_dir.val, "mooncoder.log")
}

/// exe 目录不可写时的回落目录。
fn log_fallback_dir() -> String {
  if is_windows() {
    let base = js_env_get("LOCALAPPDATA")
    if base == "" {
      ""
    } else {
      join_path(base, "mooncoder")
    }
  } else {
    let state = js_env_get("XDG_STATE_HOME")
    if state != "" {
      join_path(state, "mooncoder")
    } else {
      let home = js_env_get("HOME")
      if home != "" {
        join_path(home, ".mooncoder")
      } else {
        "/tmp/mooncoder"
      }
    }
  }
}

/// 调试日志开关（-1 未初始化 / 0 info / 1 debug）。
///
/// 桌面端由设置里的「调试日志」控制（保存 ui.json 的 debug_log 并调用
/// `log_set_debug`）；CLI / 核心库未显式设置时回落到环境变量：
/// `MOONCODER_LOG_LEVEL=debug` 或旧版 `MOONCODER_DEBUG`（非空即 debug）。
let g_log_debug_on : Ref[Int] = Ref(-1)

/// 环境变量是否要求开启 debug 日志。
fn log_env_debug_on() -> Bool {
  let level = js_env_get("MOONCODER_LOG_LEVEL")
  if level != "" {
    return level == "debug" || level == "DEBUG"
  }
  js_env_get("MOONCODER_DEBUG") != ""
}

/// 设置是否输出 debug 级日志（桌面端从设置加载/保存时调用）。
pub fn log_set_debug(on : Bool) -> Unit {
  g_log_debug_on.val = if on { 1 } else { 0 }
}

/// 当前是否输出 debug 级日志。
pub fn log_debug_enabled() -> Bool {
  let mut on = g_log_debug_on.val
  if on < 0 {
    on = if log_env_debug_on() { 1 } else { 0 }
    g_log_debug_on.val = on
  }
  on == 1
}

/// 写一条带级别标签的日志（`[INFO]` / `[DEBUG]`）。
fn log_write(level : String, line : String) -> Unit {
  let path = log_path()
  if path == "" {
    return
  }
  if js_path_exists(path) && js_path_size(path) > 2000000 {
    log_rotate(path)
  }
  let mut f = fopen_utf8(path, "ab")
  if f == 0L {
    let alt = log_fallback_dir()
    if alt == "" {
      return
    }
    ensure_dir(alt)
    f = fopen_utf8(join_path(alt, "mooncoder.log"), "ab")
    if f == 0L {
      return
    }
  }
  let stamped = "[\{log_time_stamp()}] [\{level}] \{line}\n"
  let data = @utf8.encode(stamped)
  let buf = data.to_fixedarray()
  if data.length() > 0 {
    let _ = c_fwrite(buf, 1, data.length(), f)
  }
  let _ = c_fclose(f)
}

/// 日志保留份数（`mooncoder.log` + `.1` … `.5`）。
const LOG_KEEP : Int = 5

fn log_rotate(path : String) -> Unit {
  let _ = c_delete_file(cstr(path + "." + LOG_KEEP.to_string()))
  let mut i = LOG_KEEP - 1
  while i >= 1 {
    let from = path + "." + i.to_string()
    if js_path_exists(from) {
      let _ = c_move_file_replace(cstr(from), cstr(path + "." + (i + 1).to_string()))
    }
    i = i - 1
  }
  let _ = c_move_file_replace(cstr(path), cstr(path + ".1"))
}

/// 写一条 info 级日志（始终记录，除非日志被关闭）。
pub fn log_info(line : String) -> Unit {
  log_write("INFO", line)
}

/// debug 级日志：仅当设置开启 debug（或环境变量要求）时写入。
pub fn log_debug(line : String) -> Unit {
  if !log_debug_enabled() {
    return
  }
  log_write("DEBUG", line)
}

/// 兼容旧调用：默认 info 级，始终写入。
pub fn log_append(line : String) -> Unit {
  log_info(line)
}

pub fn js_path_size(path : String) -> Int {
  let f = fopen_utf8(path, "rb")
  if f == 0L {
    return -1
  }
  let _ = c_fseek(f, 0L, 2)
  let size = c_ftell(f).to_int()
  let _ = c_fclose(f)
  size
}

///|
/// 追加写（在文件末尾，不动已有内容）。
pub fn js_append_file(path : String, content : String) -> Bool {
  if content.length() == 0 {
    return true
  }
  let f = fopen_utf8(path, "ab")
  if f == 0L {
    log_append("js_append_file 打开失败: " + path)
    return false
  }
  let data = @utf8.encode(content)
  let buf = data.to_fixedarray()
  let written = c_fwrite(buf, 1, data.length(), f)
  let flushed = c_fflush(f)
  let _ = c_fclose(f)
  if written != data.length() || flushed != 0 {
    log_append("js_append_file 写入不完整: " + path)
    return false
  }
  true
}

// ---- shell open ----

/// 打开一个路径（「打开配置文件」/「打开目录」等按钮）。
pub fn js_shell_open(path : String) -> Unit {
  log_debug("shell_open 进入: " + path)
  c_shell_open(cstr(path))
  log_debug("shell_open 完成")
}

// ---- 崩溃现场 ----

extern "C" fn c_crash_install() -> Unit = "mc_crash_install"

#borrow(out)
extern "C" fn c_local_time(out : FixedArray[Byte], cap : Int) -> Int = "mc_local_time"

/// 日志时间戳（本地时间 `YYYY-MM-DD HH:MM:SS`）。
pub fn log_time_stamp() -> String {
  let buf : FixedArray[Byte] = FixedArray::make(32, b'\x00')
  let n = c_local_time(buf, 32)
  if n <= 0 {
    return js_ms_to_string(js_now_ms())
  }
  let sb = StringBuilder()
  for i in 0..<n {
    sb.write_char(buf[i].to_int().unsafe_to_char())
  }
  sb.to_string()
}

/// 自检：直接写一份当前进程的报告，返回是否成功（不触发崩溃）。
extern "C" fn c_crash_selftest() -> Int = "mc_crash_selftest"

extern "C" fn c_crash_test_av() -> Unit = "mc_crash_test_av"

/// 自检用：真的触发一次访问违例，验证「异常 → 过滤器 → dump + 日志」链路。
pub fn crash_test_av() -> Unit {
  c_crash_test_av()
}

pub fn crash_install() -> Unit {
  c_crash_install()
}

pub fn crash_selftest() -> Bool {
  c_crash_selftest() == 1
}

// ---- 凭据加密 ----

#borrow(plain, out)
extern "C" fn c_secret_protect(
  plain : FixedArray[Byte],
  plen : Int,
  out : FixedArray[Byte],
  cap : Int,
) -> Int = "mc_secret_protect"

#borrow(cipher, out)
extern "C" fn c_secret_unprotect(
  cipher : FixedArray[Byte],
  clen : Int,
  out : FixedArray[Byte],
  cap : Int,
) -> Int = "mc_secret_unprotect"

/// 是否已经是加密形态。
pub fn secret_is_sealed(s : String) -> Bool {
  s.has_prefix("dpapi1:")
}

/// 加密凭据。返回空串表示系统拒绝（极少数策略环境）。
pub fn secret_protect(plain : String) -> String {
  if plain == "" {
    return ""
  }
  let data = @utf8.encode(plain)
  let inp = data.to_fixedarray()
  let cap = data.length() * 2 + 1024
  let out : FixedArray[Byte] = FixedArray::make(cap, b'\x00')
  let n = c_secret_protect(inp, data.length(), out, cap)
  if n <= 0 {
    ""
  } else {
    bytes_to_string(bytes_from_prefix(out, n))
  }
}

/// 解密凭据。非加密形态原样返回（兼容旧配置文件）。
pub fn secret_unprotect(s : String) -> String {
  if s == "" || !secret_is_sealed(s) {
    return s
  }
  let data = @utf8.encode(s)
  let inp = data.to_fixedarray()
  let cap = s.length() + 1024
  let out : FixedArray[Byte] = FixedArray::make(cap, b'\x00')
  let n = c_secret_unprotect(inp, data.length(), out, cap)
  if n <= 0 {
    ""
  } else {
    bytes_to_string(bytes_from_prefix(out, n))
  }
}
