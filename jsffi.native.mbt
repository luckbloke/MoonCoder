// libc / Win32 FFI bindings (native backend).

// ---- low-level libc / Win32 ----


#borrow(buf)
extern "C" fn c_fread(buf : FixedArray[Byte], esize : Int, n : Int, f : Int64) -> Int = "fread"

#borrow(buf)
extern "C" fn c_fwrite(buf : FixedArray[Byte], esize : Int, n : Int, f : Int64) -> Int = "fwrite"

extern "C" fn c_fclose(f : Int64) -> Int = "fclose"

extern "C" fn c_fseek(f : Int64, off : Int64, origin : Int) -> Int = "fseek"

extern "C" fn c_ftell(f : Int64) -> Int64 = "ftell"

#borrow(dst)
extern "C" fn c_memcpy(dst : FixedArray[Byte], src : Int64, n : Int) -> Int64 = "memcpy"


extern "C" fn c_getchar() -> Int = "getchar"

// ---- console control (UTF-8 code page + ANSI VT + UTF-16 line input) ----

extern "C" fn c_get_std_handle(which : Int) -> Int64 = "GetStdHandle"

///|
#borrow(mode)
extern "C" fn c_get_console_mode(h : Int64, mode : FixedArray[Byte]) -> Int = "GetConsoleMode"

extern "C" fn c_set_console_mode(h : Int64, mode : Int) -> Int = "SetConsoleMode"

extern "C" fn c_set_console_output_cp(cp : Int) -> Int = "SetConsoleOutputCP"

extern "C" fn c_set_console_cp(cp : Int) -> Int = "SetConsoleCP"

///|
#borrow(title)
extern "C" fn c_set_console_title_w(title : FixedArray[Byte]) -> Int = "SetConsoleTitleW"

///|
#borrow(buf, readbuf)
extern "C" fn c_read_console_w(
  h : Int64,
  buf : FixedArray[Byte],
  nchars : Int,
  readbuf : FixedArray[Byte],
  reserved : Int64,
) -> Int = "ReadConsoleW"

extern "C" fn c_get_command_line_w() -> Int64 = "GetCommandLineW"

extern "C" fn c_wcslen(p : Int64) -> Int = "wcslen"


#borrow(path)
extern "C" fn c_get_file_attributes_w(path : FixedArray[Byte]) -> Int = "GetFileAttributesW"

#borrow(path)
extern "C" fn c_delete_file_w(path : FixedArray[Byte]) -> Int = "DeleteFileW"

///|
#borrow(path)
extern "C" fn c_create_directory_w(path : FixedArray[Byte], sa : Int64) -> Int = "CreateDirectoryW"

#borrow(path, mode)
extern "C" fn c_wfopen(path : FixedArray[Byte], mode : FixedArray[Byte]) -> Int64 = "_wfopen"

#borrow(path)
extern "C" fn c_set_current_directory_w(path : FixedArray[Byte]) -> Int = "SetCurrentDirectoryW"

///|
/// 二进制读取整个文件（供图片附件 base64 编码用）。失败返回 None。
pub fn js_read_file_bytes(path : String) -> Bytes? {
  let f = c_wfopen(utf8_path_to_wide(path), utf16_cstr("rb"))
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
  let buf : FixedArray[Byte] = FixedArray::make(size.to_int(), b'\x00')
  let _ = c_fread(buf, 1, size.to_int(), f)
  let _ = c_fclose(f)
  Some(Bytes::from_array(buf))
}

#borrow(src, dst)
extern "C" fn c_move_file_ex_w(src : FixedArray[Byte], dst : FixedArray[Byte], flags : Int) -> Int = "MoveFileExW"

#borrow(src, dst)
extern "C" fn c_mb_to_wide(
  codepage : Int,
  flags : Int,
  src : FixedArray[Byte],
  srclen : Int,
  dst : FixedArray[Byte],
  dstlen : Int,
) -> Int = "MultiByteToWideChar"

extern "C" fn c_iob(index : Int) -> Int64 = "__acrt_iob_func"

#borrow(s)
extern "C" fn c_fputs(s : Bytes, f : Int64) -> Int = "fputs"

extern "C" fn c_fflush(f : Int64) -> Int = "fflush"

#borrow(buf)
extern "C" fn c_get_temp_path_a(n : Int, buf : FixedArray[Byte]) -> Int = "GetTempPathA"

#borrow(buf)
extern "C" fn c_get_current_directory_a(n : Int, buf : FixedArray[Byte]) -> Int = "GetCurrentDirectoryA"

#borrow(buf)
extern "C" fn c_get_current_directory_w(n : Int, buf : FixedArray[Byte]) -> Int = "GetCurrentDirectoryW"

#borrow(name, buf)
extern "C" fn c_get_environment_variable_w(
  name : FixedArray[Byte],
  buf : FixedArray[Byte],
  n : Int,
) -> Int = "GetEnvironmentVariableW"

// ---- directory enumeration (FindFirstFileW, no cmd subprocess) ----

#borrow(pattern, data)
extern "C" fn c_find_first_file_w(pattern : FixedArray[Byte], data : FixedArray[Byte]) -> Int64 = "FindFirstFileW"

#borrow(data)
extern "C" fn c_find_next_file_w(h : Int64, data : FixedArray[Byte]) -> Int = "FindNextFileW"

extern "C" fn c_find_close(h : Int64) -> Int = "FindClose"


extern "C" fn c_get_tick_count64() -> Int64 = "GetTickCount64"

/// FILETIME（100ns，自 1601-01-01）写入 8 字节缓冲区。
#borrow(out)
extern "C" fn c_get_system_time_as_file_time(out : FixedArray[Byte]) -> Unit = "GetSystemTimeAsFileTime"

// CreateProcessW：GUI 进程里替代 system()，CREATE_NO_WINDOW 不闪黑控制台窗
#borrow(cmdline, si, pi)
extern "C" fn c_create_process_w(
  app : Int64,
  cmdline : FixedArray[Byte],
  proc_attrs : Int64,
  thread_attrs : Int64,
  inherit_handles : Int,
  creation_flags : Int,
  env_block : Int64,
  curdir : Int64,
  si : FixedArray[Byte],
  pi : FixedArray[Byte],
) -> Int = "CreateProcessW"

extern "C" fn c_wait_for_single_object(handle : Int64, ms : Int) -> Int = "WaitForSingleObject"

extern "C" fn c_close_handle(h : Int64) -> Int = "CloseHandle"

#borrow(hwnd, op, file, params)
extern "C" fn c_shell_execute_w(
  hwnd : Int64,
  op : FixedArray[Byte],
  file : FixedArray[Byte],
  params : FixedArray[Byte],
  dir : Int64,
  show : Int,
) -> Int64 = "ShellExecuteW"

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

// ---- helpers ----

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

/// Decode a NUL-padded byte buffer (Win32 API out buffers) up to the first NUL.
fn bytes_to_string_stop(buf : FixedArray[Byte]) -> String {
  let mut n = 0
  while n < buf.length() && buf[n].to_int() != 0 {
    n += 1
  }
  bytes_to_string(bytes_from_prefix(buf, n))
}

fn u16_at(buf : FixedArray[Byte], off : Int) -> Int {
  buf[off].to_int() | (buf[off + 1].to_int() << 8)
}

/// Decode a NUL-terminated UTF-16LE buffer starting at `off` (surrogate pairs
/// merged into real code points).
fn utf16_at(buf : FixedArray[Byte], off : Int, max_chars : Int) -> String {
  let mut n = 0
  while n < max_chars && u16_at(buf, off + n * 2) != 0 {
    n += 1
  }
  let sb = StringBuilder()
  let mut i = 0
  while i < n {
    let code = u16_at(buf, off + i * 2)
    if code >= 0xD800 && code <= 0xDBFF && i + 1 < n {
      let code2 = u16_at(buf, off + (i + 1) * 2)
      if code2 >= 0xDC00 && code2 <= 0xDFFF {
        let cp = 0x10000 + ((code - 0xD800) << 10) + (code2 - 0xDC00)
        sb.write_char(cp.unsafe_to_char())
        i += 2
        continue
      }
    }
    sb.write_char(code.unsafe_to_char())
    i += 1
  }
  sb.to_string()
}

fn bytes_to_string(b : Bytes) -> String {
  try @utf8.decode(b.exact_view()) catch {
    _ => ""
  }
}

fn read_whole_file(path : String) -> String? {
  let f = c_wfopen(utf8_path_to_wide(path), utf16_cstr("rb"))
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
  let src = @utf8.encode(s).to_fixedarray()
  let wlen = c_mb_to_wide(65001, 0, src, src.length(), probe_buf, 0)
  let wide : FixedArray[Byte] = FixedArray::make(wlen * 2, b'\x00')
  let _ = c_mb_to_wide(65001, 0, src, src.length(), wide, wlen * 2)
  Bytes::from_array(wide)
}

/// UTF-8 字符串转 UTF-16LE（双零终止）宽字符缓冲，供 CreateProcessW 等 W API 使用。
fn utf16_cstr(s : String) -> FixedArray[Byte] {
  let b = @utf8.encode(s)
  let src = b.to_fixedarray()
  let wlen = c_mb_to_wide(65001, 0, src, src.length(), probe_buf, 0)
  let wide : FixedArray[Byte] = FixedArray::make(wlen * 2 + 2, b'\x00')
  let _ = c_mb_to_wide(65001, 0, src, src.length(), wide, wlen * 2)
  wide
}

/// 隐藏窗口执行命令并等待完成（替代 system()，不闪黑控制台窗）。
/// 命令经 cmd /c 执行，输出重定向由调用方写入命令行。
fn run_process_hidden(cmdline : String) -> Unit {
  let cmd_w = utf16_cstr(cmdline)
  // STARTUPINFOW x64 = 104 字节；cb=104、dwFlags=STARTF_USESHOWWINDOW(1)、wShowWindow=SW_HIDE(0)
  let si : FixedArray[Byte] = FixedArray::make(104, b'\x00')
  si[0] = b'\x68' // cb = 104
  si[1] = b'\x00'
  si[2] = b'\x00'
  si[3] = b'\x00'
  // STARTUPINFO (x64)：dwFlags 在 60，wShowWindow 在 64。
  // 旧代码写 si[44]（实际是 dwYSize），STARTF_USESHOWWINDOW 从未生效（审计 P2-2）。
  si[60] = b'\x01' // dwFlags = STARTF_USESHOWWINDOW
  si[64] = b'\x00' // wShowWindow = SW_HIDE（低字节）
  let pi : FixedArray[Byte] = FixedArray::make(24, b'\x00')
  let ok = c_create_process_w(
    0L, cmd_w, 0L, 0L, 0, 0x08000000, 0L, 0L, si, pi,
  )
  if ok != 0 {
    let hprocess = pi[0].to_int().to_int64().lor(pi[1].to_int().to_int64() << 8).lor(pi[2].to_int().to_int64() << 16).lor(pi[3].to_int().to_int64() << 24)
    let hthread = pi[8].to_int().to_int64().lor(pi[9].to_int().to_int64() << 8).lor(pi[10].to_int().to_int64() << 16).lor(pi[11].to_int().to_int64() << 24)
    let _ = c_wait_for_single_object(hprocess, 0xFFFFFFFF)
    let _ = c_close_handle(hthread)
    let _ = c_close_handle(hprocess)
  }
}

///|
/// 每调用唯一的临时文件名（审计 P2-1）：时间戳 + 进程内序号 + 随机数，
/// 避免并发任务互相覆盖 `%TEMP%` 下的固定文件。
let g_native_tmp_seq : Ref[Int] = Ref(0)

///|
fn native_tmp_file(prefix : String, ext : String) -> String {
  let tmpbuf : FixedArray[Byte] = FixedArray::make(260, b'\x00')
  let _ = c_get_temp_path_a(260, tmpbuf)
  let tmpdir = bytes_to_string_stop(tmpbuf)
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
  let tmp = native_tmp_file("mooncoder-tmp-output-", ".txt")
  let cmdline = "cmd /c chcp 65001 >nul & " + cmd + " > \"" + tmp + "\" 2>&1"
  run_process_hidden(cmdline)
  let out = match read_whole_file(tmp) {
    Some(s) => s
    None => ""
  }
  let _ = c_delete_file_w(utf8_path_to_wide(tmp))
  out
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
#borrow(cmdline, cwd, out_path, err_path, exit_out)
extern "C" fn c_exec_capture(
  cmdline : FixedArray[Byte],
  cwd : FixedArray[Byte],
  timeout_ms : Int,
  out_path : FixedArray[Byte],
  err_path : FixedArray[Byte],
  exit_out : FixedArray[Byte],
) -> Int = "mc_exec_capture"

///|
/// 同步执行一条完整命令行（CreateProcessW + 文件重定向），带超时。
/// 仅供 CLI / 测试的同步路径使用；桌面异步路径走 @process。
pub fn js_exec_sync(
  cmdline : String,
  cwd : String,
  timeout_ms : Int,
) -> SyncExecRaw {
  let out_path = native_tmp_file("mooncoder-tmp-stdout-", ".txt")
  let err_path = native_tmp_file("mooncoder-tmp-stderr-", ".txt")
  let empty_wide : FixedArray[Byte] = FixedArray::make(2, b'\x00')
  let cwd_w = if cwd == "" { empty_wide } else { utf8_path_to_wide(cwd) }
  let out_w = utf8_path_to_wide(out_path)
  let err_w = utf8_path_to_wide(err_path)
  let exit_buf : FixedArray[Byte] = FixedArray::make(4, b'\x00')
  let status = c_exec_capture(
    utf16_cstr(cmdline),
    cwd_w,
    timeout_ms,
    out_w,
    err_w,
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
  let _ = c_delete_file_w(out_w)
  let _ = c_delete_file_w(err_w)
  let code = exit_buf[0].to_int() | (exit_buf[1].to_int() << 8) |
    (exit_buf[2].to_int() << 16) |
    (exit_buf[3].to_int() << 24)
  if status < 0 {
    { exit_code: -1, timed_out: false, spawn_error: "Win32 错误 " + (-status).to_string(), stdout: "", stderr: "" }
  } else {
    { exit_code: code, timed_out: status == 1, spawn_error: "", stdout, stderr }
  }
}

/// 同 run_capture，但不设置 STARTF_USESHOWWINDOW/SW_HIDE。
/// Windows 会把启动信息里的 SW_HIDE 应用到进程创建的「第一个顶层窗口」，
/// 若该窗口恰是我们要弹出的对话框（目录选择框），对话框就会被隐藏。
/// CREATE_NO_WINDOW 只抑制控制台窗口，不影响后续窗体的显示。
fn run_process_no_window(cmdline : String) -> Unit {
  let cmd_w = utf16_cstr(cmdline)
  let si : FixedArray[Byte] = FixedArray::make(104, b'\x00')
  si[0] = b'\x68' // cb = 104
  si[1] = b'\x00'
  si[2] = b'\x00'
  si[3] = b'\x00'
  let pi : FixedArray[Byte] = FixedArray::make(24, b'\x00')
  let ok = c_create_process_w(0L, cmd_w, 0L, 0L, 0, 0x08000000, 0L, 0L, si, pi)
  if ok != 0 {
    let hprocess = pi[0].to_int().to_int64().lor(pi[1].to_int().to_int64() << 8).lor(pi[2].to_int().to_int64() << 16).lor(pi[3].to_int().to_int64() << 24)
    let hthread = pi[8].to_int().to_int64().lor(pi[9].to_int().to_int64() << 8).lor(pi[10].to_int().to_int64() << 16).lor(pi[11].to_int().to_int64() << 24)
    let _ = c_wait_for_single_object(hprocess, 0xFFFFFFFF)
    let _ = c_close_handle(hthread)
    let _ = c_close_handle(hprocess)
  }
}

// ---- public API (matches jsffi.js.mbt) ----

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

/// UTF-16 码元 → 字符：代理对（高 surrogate + 低 surrogate）合并为真实码点，
/// 非 BMP 字符（emoji 等）不再拆成乱码。
fn wide_bytes_to_string(raw : FixedArray[Byte], nchars : Int) -> String {
  let sb = StringBuilder()
  let mut i = 0
  while i < nchars {
    let lo = raw[i * 2].to_int()
    let hi = raw[i * 2 + 1].to_int()
    let code = lo | (hi << 8)
    if code >= 0xD800 && code <= 0xDBFF && i + 1 < nchars {
      let lo2 = raw[(i + 1) * 2].to_int()
      let hi2 = raw[(i + 1) * 2 + 1].to_int()
      let code2 = lo2 | (hi2 << 8)
      if code2 >= 0xDC00 && code2 <= 0xDFFF {
        let cp = 0x10000 + ((code - 0xD800) << 10) + (code2 - 0xDC00)
        sb.write_char(cp.unsafe_to_char())
        i += 2
        continue
      }
    }
    sb.write_char(code.unsafe_to_char())
    i += 1
  }
  sb.to_string()
}

pub fn physical_argv() -> FixedArray[String] {
  // Use the wide (UTF-16) command line so non-ASCII arguments survive.
  let p = c_get_command_line_w()
  if p == 0L {
    return FixedArray::make(0, "")
  }
  let nchars = c_wcslen(p)
  if nchars <= 0 {
    return FixedArray::make(0, "")
  }
  let raw : FixedArray[Byte] = FixedArray::make(nchars * 2, b'\x00')
  let _ = c_memcpy(raw, p, nchars * 2)
  let args = split_command_line(wide_bytes_to_string(raw, nchars))
  let out : FixedArray[String] = FixedArray::make(args.length(), "")
  for i, a in args {
    out[i] = a
  }
  out
}

#borrow(buf)
extern "C" fn c_get_module_file_name_w(
  hmod : Int64,
  buf : FixedArray[Byte],
  cap : Int,
) -> Int = "GetModuleFileNameW"

///|
/// 运行中 exe 所在目录（无尾部分隔符）。
///
/// 日志与崩溃现场都要落在用户能看到的地方：exe 旁边最直观。取不到时回落 "."
/// （= 进程 cwd），至少不会写到一个不存在的路径里。
pub fn exe_dir() -> String {
  let chars = 2048
  let raw : FixedArray[Byte] = FixedArray::make(chars * 2, b'\x00')
  let n = c_get_module_file_name_w(0L, raw, chars)
  if n <= 0 || n >= chars {
    return "."
  }
  let full = wide_bytes_to_string(raw, n)
  let mut cut = -1
  let mut i = 0
  for ch in full {
    if ch == '\\' || ch == '/' {
      cut = i
    }
    i += 1
  }
  if cut <= 0 {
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
  sb.to_string()
}

/// Current process working directory (diagnostics / plugin discovery base).
/// 用宽字符 API 读取：中文/非 ASCII 路径用 A 版会解码失败或被截断。
pub fn js_get_cwd() -> String {
  let buf : FixedArray[Byte] = FixedArray::make(2048, b'\x00')
  let n = c_get_current_directory_w(1024, buf)
  if n <= 0 {
    // 极端情况下回退到 ANSI 版本
    let abuf : FixedArray[Byte] = FixedArray::make(1024, b'\x00')
    let an = c_get_current_directory_a(1024, abuf)
    if an <= 0 {
      ""
    } else {
      bytes_to_string(bytes_from_prefix(abuf, an))
    }
  } else {
    // GetCurrentDirectoryW 返回字符数（不含结尾 NUL），不能减 1，否则路径被截断末尾字符。
    utf16_at(buf, 0, n)
  }
}

pub fn js_env_get(name : String) -> String {
  // 用 Win32 宽字符 API 读取环境变量，避免与 CRT 的 `getenv` 符号冲突
  // （MSVC 生成的 C 里 extern "getenv" 声明与 <stdlib.h> 不兼容）。
  let name_w = utf8_path_to_wide(name)
  let buf : FixedArray[Byte] = FixedArray::make(65536, b'\x00')
  let n = c_get_environment_variable_w(name_w, buf, 32767)
  if n <= 0 {
    ""
  } else {
    utf16_at(buf, 0, n)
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
  sb.to_string()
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
///
/// 密钥文件候选顺序（先命中先用）：
///   1. `%MOONCODER_SECRETS_DIR%\zai_key.txt`
///   2. `<cwd>\secrets\zai_key.txt`
///   3. `<cwd>\zai_key.txt`
///   4. `<exe目录>\secrets\zai_key.txt`
///   5. `<exe目录>\zai_key.txt`
///   6. `<exe目录>\..\secrets\zai_key.txt`（dist/ 与源码根同级部署时）
///   7. `<exe目录>\..\zai_key.txt`
/// 之前只查 `<cwd>\secrets`，在 `dist` 目录里直接启动就找不到上一级的密钥。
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
    Some(d) if d != "" => {
      cands.push(if d.has_suffix("\\") || d.has_suffix("/") {
        d + "zai_key.txt"
      } else {
        d + "\\zai_key.txt"
      })
    }
    _ => ()
  }
  cands.push(cwd + "\\secrets\\zai_key.txt")
  cands.push(cwd + "\\zai_key.txt")
  if exe != "" && exe != "." {
    cands.push(exe + "\\secrets\\zai_key.txt")
    cands.push(exe + "\\zai_key.txt")
  }
  if up != "" {
    cands.push(up + "\\secrets\\zai_key.txt")
    cands.push(up + "\\zai_key.txt")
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

pub fn js_write_file(path : String, content : String) -> Unit {
  let f = c_wfopen(utf8_path_to_wide(path), utf16_cstr("wb"))
  if f == 0L {
    log_append("js_write_file 打开失败: " + path)
    return
  }
  let data = @utf8.encode(content)
  let buf = data.to_fixedarray()
  let mut ok = data.length() == 0
  if data.length() > 0 {
    let written = c_fwrite(buf, 1, data.length(), f)
    ok = written == data.length()
  }
  let _ = c_fclose(f)
  if !ok {
    log_append("js_write_file 写入失败: " + path)
  }
}

///|
/// 原子写：先写同目录 tmp 文件，再 MoveFileExW(REPLACE_EXISTING) 覆盖目标。
/// 写中途崩溃只会损坏 tmp，不会破坏目标文件（sessions.json 等）。
pub fn js_write_file_atomic(path : String, content : String) -> Unit {
  js_write_file(path + ".tmp", content)
  let src_w = utf8_path_to_wide(path + ".tmp")
  let dst_w = utf8_path_to_wide(path)
  // MOVEFILE_REPLACE_EXISTING = 1
  let moved = c_move_file_ex_w(src_w, dst_w, 1)
  if moved == 0 {
    // rename 失败（极少见）：回退直接覆盖写
    log_append("atomic rename 失败，回退覆盖写: " + path)
    js_write_file(path, content)
  }
}

///|
/// 删除文件（不存在视为成功）。仅用于临时文件 / 测试清理。
pub fn js_delete_file(path : String) -> Bool {
  if !js_path_exists(path) {
    return true
  }
  c_delete_file_w(utf8_path_to_wide(path)) != 0
}

pub fn js_path_exists(path : String) -> Bool {
  // fopen cannot open directories on Windows; use GetFileAttributesA instead
  c_get_file_attributes_w(utf8_path_to_wide(path)) != -1
}

/// 路径是否为目录（FILE_ATTRIBUTE_DIRECTORY = 0x10）。
pub fn js_is_dir(path : String) -> Bool {
  let attr = c_get_file_attributes_w(utf8_path_to_wide(path))
  attr != -1 && attr.land(0x10) != 0
}

pub fn js_list_dir(path : String) -> String {
  // Native FindFirstFileW enumeration: deterministic, instant, no cmd window.
  let pattern = if path.has_suffix("\\") || path.has_suffix("/") {
    path + "*"
  } else {
    path + "\\*"
  }
  let wpattern = utf16_cstr(pattern)
  // WIN32_FIND_DATAW (x64): cFileName WCHAR[260] at offset 44; total 592 bytes.
  let data : FixedArray[Byte] = FixedArray::make(592, b'\x00')
  let h = c_find_first_file_w(wpattern, data)
  if h == -1L {
    return "ERROR: 目录不存在或无法读取: " + path
  }
  let sb = StringBuilder()
  let mut first = true
  while true {
    let name = utf16_at(data, 44, 260)
    if name != "" && name != "." && name != ".." {
      if !first {
        sb.write_string("\n")
      }
      sb.write_string(name)
      first = false
    }
    if c_find_next_file_w(h, data) == 0 {
      break
    }
  }
  let _ = c_find_close(h)
  sb.to_string()
}

/// 在指定目录执行命令（同步路径）。cwd 为空时沿用进程级 tool_cwd。
/// 注意：SetCurrentDirectoryW 是进程级状态，仅适用于串行 CLI 路径；
/// 桌面 / 并行执行者走 @process.run 的 cwd 参数（每次调用独立，不会串目录）。
pub fn js_run_command_in(cmd : String, cwd : String) -> String {
  let dir = if cwd != "" { cwd } else { g_tool_cwd_cell.val }
  if dir != "" {
    let _ = c_set_current_directory_w(utf8_path_to_wide(dir))
  }
  run_capture("cmd /c chcp 65001 >nul & " + cmd)
}

pub fn js_run_command(cmd : String) -> String {
  // 工作目录用 SetCurrentDirectoryW（宽字符）设置——避免 cmd /d "中文路径"
  // 引号嵌套/双反斜杠解析问题；命令行不再拼接 cd 前缀。
  let cwd = g_tool_cwd_cell.val
  if cwd != "" {
    let _ = c_set_current_directory_w(utf8_path_to_wide(cwd))
  }
  run_capture("cmd /c chcp 65001 >nul & " + cmd)
}

///|
/// 弹出系统“选择文件夹”对话框（资源管理器样式：地址栏、返回/向上、左侧导航，
/// 可跳到任意父级 / 其他盘目录），返回所选目录（取消返回 ""）。
/// 以 CREATE_NO_WINDOW 启动 PowerShell（控制台不弹），但不用 STARTF_USESHOWWINDOW/SW_HIDE
/// （那会把第一个顶层窗口——对话框——也隐藏）。不设 owner（owner 线程正阻塞等待时
/// 设置 owner 会死锁）；对话框脚本用 IFileOpenDialog 实现（见 scripts/folder-picker.ps1）。
/// 选择结果以 UTF-8 写回临时文件后读取。
pub fn js_pick_folder(initial : String) -> String {
  let scratch = picker_scratch_dir()
  let result_file = scratch + "mooncoder-pick-folder.txt"
  let _ = c_delete_file_w(utf8_path_to_wide(result_file))
  let script = folder_picker_script_template
    .replace(old="__TITLE__", new="选择工作区目录")
    .replace(old="__INITIAL__", new=ps_single_quote_escape(initial))
    .replace(old="__RESULT__", new=ps_single_quote_escape(result_file))
    .replace(old="__SCRATCH__", new=ps_single_quote_escape(scratch))
  // -EncodedCommand 以 base64(UTF-16LE) 传脚本，彻底避免引号/中文转义问题。
  let encoded = @base64.encode(utf16le_bytes(script).exact_view())
  run_process_no_window("powershell -NoProfile -STA -EncodedCommand " + encoded)
  let out = match read_whole_file(result_file) {
    Some(s) => s.trim().to_owned()
    None => ""
  }
  if out.has_prefix("ERR:") {
    log_append("目录选择失败: " + out)
    let _ = c_delete_file_w(utf8_path_to_wide(result_file))
    return ""
  }
  let _ = c_delete_file_w(utf8_path_to_wide(result_file))
  out
}

///|
/// 为选择框脚本挑选一个可写临时目录：系统 TEMP → TEMP\Low → 当前工作目录。
/// 低完整性进程无法写系统 TEMP，Add-Type 编译会失败，因此先写探针文件验证。
fn picker_scratch_dir() -> String {
  let tmpbuf : FixedArray[Byte] = FixedArray::make(260, b'\x00')
  let _ = c_get_temp_path_a(260, tmpbuf)
  let tmpdir = bytes_to_string_stop(tmpbuf)
  let cands : Array[String] = []
  if tmpdir != "" {
    cands.push(tmpdir)
    cands.push(tmpdir + "Low")
  }
  let cwd = js_get_cwd()
  if cwd != "" {
    cands.push(cwd)
  }
  for d in cands {
    let base = if d.has_suffix("\\") || d.has_suffix("/") {
      d
    } else {
      d + "\\"
    }
    let probe = base + "mooncoder-pick-probe.txt"
    let probe_w = utf8_path_to_wide(probe)
    let f = c_wfopen(probe_w, utf16_cstr("wb"))
    if f != 0L {
      let _ = c_fclose(f)
      let _ = c_delete_file_w(probe_w)
      return base
    }
  }
  js_get_cwd() + "\\"
}

///|
/// 转义 PowerShell 单引号字符串内容（' → ''）。
fn ps_single_quote_escape(s : String) -> String {
  s.replace(old="'", new="''")
}

pub fn js_http_post(url : String, body : String, api_key : String) -> String {
  // body 经系统 %TEMP% 下的临时文件传给 curl（避免命令行长度/引号问题）。
  // 文件名必须每次唯一，否则并发请求会互相覆盖（审计 P2-1）。
  let body_file = native_tmp_file("mooncoder-body-", ".json")
  js_write_file(body_file, body)
  // 允许空 token：api_key 为空时不发 Authorization 头（如 kilo 免费模型）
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
  let _ = c_delete_file_w(utf8_path_to_wide(body_file))
  out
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

// ---- console setup: UTF-8 output, ANSI, UTF-16 line input ----

let g_console_ready : Ref[Bool] = Ref(false)

let g_console_in : Ref[Bool] = Ref(false)

let g_console_out : Ref[Bool] = Ref(false)

let g_console_ansi : Ref[Bool] = Ref(false)

/// stdout 控制台是否能渲染 emoji（Windows Terminal / VS Code 终端可以，
/// 传统 conhost 只会画缺字方框）。
let g_console_pictographs_ok : Ref[Bool] = Ref(false)

fn u32_le(buf : FixedArray[Byte]) -> Int {
  buf[0].to_int()
  | (buf[1].to_int() << 8)
  | (buf[2].to_int() << 16)
  | (buf[3].to_int() << 24)
}

/// One-time console setup (native CLI):
/// - stdout is a real console → switch code page to 65001 (UTF-8) and enable
///   ENABLE_VIRTUAL_TERMINAL_PROCESSING so ANSI colors work.
/// - stdin is a real console → switch input code page to 65001 and remember it;
///   lines are then read with ReadConsoleW (UTF-16), which fixes the old bug
///   where GBK console input failed UTF-8 decoding and produced an empty line.
/// All failures are non-fatal (redirected pipes, CI, etc.).
pub fn console_init() -> Unit {
  if g_console_ready.val {
    return
  }
  g_console_ready.val = true
  let out_h = c_get_std_handle(-11) // STD_OUTPUT_HANDLE
  let mode_buf : FixedArray[Byte] = FixedArray::make(4, b'\x00')
  if c_get_console_mode(out_h, mode_buf) != 0 {
    g_console_out.val = true
    let _ = c_set_console_output_cp(65001)
    let _ = c_set_console_title_w(utf16_cstr("mooncoder"))
    // ENABLE_VIRTUAL_TERMINAL_PROCESSING = 0x0004
    if c_set_console_mode(out_h, u32_le(mode_buf) | 0x0004) != 0 {
      g_console_ansi.val = true
    }
    // conhost 的字库不含 emoji，写了只会显示缺字方框（看起来像乱码）；
    // Windows Terminal / VS Code 的内置终端可以正常渲染，保持原样。
    g_console_pictographs_ok.val = js_env_get("WT_SESSION") != "" ||
      js_env_get("TERM_PROGRAM") == "vscode"
  }
  let in_h = c_get_std_handle(-10) // STD_INPUT_HANDLE
  let in_mode : FixedArray[Byte] = FixedArray::make(4, b'\x00')
  if c_get_console_mode(in_h, in_mode) != 0 {
    let _ = c_set_console_cp(65001)
    g_console_in.val = true
  }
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

/// Read one line from stdin. Returns None only on EOF (stdin closed / Ctrl+Z).
/// On a real console the line is read as UTF-16, so GBK/Chinese input works;
/// on a pipe it is read as bytes (UTF-8 first, GBK fallback).
pub fn read_line_opt() -> Option[String] {
  console_init()
  if g_console_in.val {
    let h = c_get_std_handle(-10)
    let buf : FixedArray[Byte] = FixedArray::make(65536, b'\x00')
    let nread : FixedArray[Byte] = FixedArray::make(4, b'\x00')
    let ok = c_read_console_w(h, buf, 32767, nread, 0L)
    if ok != 0 {
      let n = u32_le(nread)
      if n > 0 {
        return Some(utf16_at(buf, 0, n).trim_end(chars="\r\n").to_owned())
      }
      return None
    }
    // ReadConsoleW failed (e.g. stdin got redirected after init) → byte path.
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
  // Clamp like JS String.prototype.substr: never let a bad index / length hit
  // String::substring, whose guard! failure aborts the process (0xc0000409).
  // Indices are UTF-16 code units, matching String::length().
  let n = s.length()
  if len <= 0 || n == 0 {
    return ""
  }
  let st = start.clamp(min=0, max=n)
  let en = (st + len).clamp(min=st, max=n)
s[st:en].to_owned()
}

/// 墙钟毫秒（Unix epoch）。会话 created、忙碌计时等需要跨进程重启保持一致：
/// GetTickCount64 是开机计时，重启后旧记录会变成「未来时间」而恒显示「刚刚」。
/// FILETIME 为 100ns 计数（1601-01-01 起），减 epoch 差值得到 Unix 毫秒。
pub fn js_now_ms() -> Double {
  let buf : FixedArray[Byte] = FixedArray::make(8, b'\x00')
  c_get_system_time_as_file_time(buf)
  let mut ticks : Int64 = 0L
  let mut i = 7
  while i >= 0 {
    ticks = (ticks << 8) | buf[i].to_int().to_int64()
    i = i - 1
  }
  if ticks <= 0L {
    return c_get_tick_count64().to_double() // FFI 异常：退回开机计时，至少单调
  }
  (ticks / 10000L - 11644473600000L).to_double()
}

/// 单调毫秒（仅用于超时/节流，不落盘）。
pub fn js_uptime_ms() -> Double {
  c_get_tick_count64().to_double()
}

///|
/// Double 毫秒 → 十进制字符串（落盘 / 日志用）。
/// 不能用 `.to_int()`：Int 是 32 位，墙钟毫秒（约 1.3e13）会饱和成
/// 2147483647，写进 sessions.json 后所有会话时间都变成「很久以前」。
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

/// Set the working directory used by js_run_command / execute_tool (desktop
/// workspace switching). Purely advisory for the sync path: it prefixes a
/// `cd /d` to the command line.
pub fn set_tool_cwd(dir : String) -> Unit {
  g_tool_cwd_cell.val = dir
}

let g_tool_cwd_cell : Ref[String] = Ref("")

pub fn tool_cwd() -> String {
  g_tool_cwd_cell.val
}

/// 日志目录（由 `log_init` 传入 exe 目录）。
///
/// 审计 P2-3：以前日志只在 `MOONCODER_DEBUG` 下写死到
/// `D:\mooncoder\temp\desktop-dbg.log` —— 那是开发机的路径，用户机器上
/// 等于零现场。现在默认落在 exe 旁边：
///   - `MOONCODER_LOG=0` 关闭；
///   - `MOONCODER_LOG=1` 默认路径（`<exe 目录>\mooncoder.log`）；
///   - `MOONCODER_LOG=<路径>` 指定文件；
///   - 超过 2 MB 轮转到 `<path>.1`，保留上一份便于事后取证。
/// 只记生命周期 / 错误 / 决策，不含请求与响应正文。
let g_log_dir : Ref[String] = Ref("")

///|
/// 初始化日志目录（在 `main` 最前面调用，传 exe 所在目录）。
pub fn log_init(dir : String) -> Unit {
  g_log_dir.val = dir
}

///|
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
  g_log_dir.val + "\\mooncoder.log"
}

///|
/// exe 目录不可写时的回落目录（Program Files 之类只读位置）。
fn log_fallback_dir() -> String {
  let base = js_env_get("LOCALAPPDATA")
  if base == "" {
    ""
  } else {
    base + "\\mooncoder"
  }
}

/// 调试日志开关（-1 未知 / 0 关 / 1 开）：高频路径（每帧 dispatch）只在这里写。
let g_log_debug_on : Ref[Int] = Ref(-1)

///|
/// 高频调试日志：只有 `MOONCODER_DEBUG` 非空才落盘。日志默认开启后，
/// 逐帧日志必须先过这层，否则正常使用也会一直写盘（60 行/秒）。
pub fn log_debug(line : String) -> Unit {
  let mut on = g_log_debug_on.val
  if on < 0 {
    on = if js_env_get("MOONCODER_DEBUG") == "" { 0 } else { 1 }
    g_log_debug_on.val = on
  }
  if on == 0 {
    return
  }
  log_append(line)
}

///|
/// 日志保留份数（`mooncoder.log` + `.1` … `.5`，共 5 份轮转 + 1 份当前）。
/// 审计 P3：以前只留一份 `.log.1`，两次崩溃就能把第一次的现场覆盖掉。
const LOG_KEEP : Int = 5

///|
/// 单份日志上限；超过就整体后移一位（`path.4 → path.5`，`path → path.1`）。
fn log_rotate(path : String) -> Unit {
  let _ = c_delete_file_w(utf8_path_to_wide(path + "." + LOG_KEEP.to_string()))
  let mut i = LOG_KEEP - 1
  while i >= 1 {
    let from = path + "." + i.to_string()
    if js_path_exists(from) {
      let _ = c_move_file_ex_w(
        utf8_path_to_wide(from),
        utf8_path_to_wide(path + "." + (i + 1).to_string()),
        1,
      )
    }
    i = i - 1
  }
  let _ = c_move_file_ex_w(utf8_path_to_wide(path), utf8_path_to_wide(path + ".1"), 1)
}

///|
pub fn log_append(line : String) -> Unit {
  let path = log_path()
  if path == "" {
    return
  }
  if js_path_exists(path) && js_path_size(path) > 2000000 {
    log_rotate(path)
  }
  let mut f = c_wfopen(utf8_path_to_wide(path), utf16_cstr("ab"))
  if f == 0L {
    // 安装目录常是只读的：回落到 %LOCALAPPDATA%\mooncoder\mooncoder.log
    let alt = log_fallback_dir()
    if alt == "" {
      return
    }
    let _ = c_create_directory_w(utf8_path_to_wide(alt), 0L)
    f = c_wfopen(utf8_path_to_wide(alt + "\\mooncoder.log"), utf16_cstr("ab"))
    if f == 0L {
      return
    }
  }
  let stamped = "[\{log_time_stamp()}] \{line}\n"
  let data = @utf8.encode(stamped)
  let buf = data.to_fixedarray()
  if data.length() > 0 {
    let _ = c_fwrite(buf, 1, data.length(), f)
  }
  let _ = c_fclose(f)
}

pub fn js_path_size(path : String) -> Int {
  let f = c_wfopen(utf8_path_to_wide(path), utf16_cstr("rb"))
  if f == 0L {
    return -1
  }
  let _ = c_fseek(f, 0L, 2)
  let size = c_ftell(f).to_int()
  let _ = c_fclose(f)
  size
}

///|
/// 追加写（在文件末尾，不动已有内容）。会话增量日志用它：每次只写几行，
/// 而不是把整个 sessions.json 重新序列化一遍。
/// 文件不存在时自动创建；失败返回 false（调用方据此回落全量写）。
pub fn js_append_file(path : String, content : String) -> Bool {
  if content.length() == 0 {
    return true
  }
  let f = c_wfopen(utf8_path_to_wide(path), utf16_cstr("ab"))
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

// ---- shell open (帮助弹窗「打开配置文件」) ----

let probe_buf : FixedArray[Byte] = FixedArray::make(2, b'\x00')

/// UTF-8 路径转 UTF-16LE 宽字符（双零终止），供 W 系列 API 使用。
/// MultiByteToWideChar 失败（wlen<=0）时返回仅含双零终止的空串并记日志。
fn utf8_path_to_wide(s : String) -> FixedArray[Byte] {
  let b = @utf8.encode(s)
  let src = b.to_fixedarray()
  let empty = FixedArray::make(2, b'\x00')
  let wlen = c_mb_to_wide(65001, 0, src, src.length(), probe_buf, 0)
  if wlen <= 0 {
    log_append("utf8_path_to_wide 转换失败 wlen=\{wlen}: " + s)
    return empty
  }
  let wide : FixedArray[Byte] = FixedArray::make(wlen * 2 + 2, b'\x00')
  let written = c_mb_to_wide(65001, 0, src, src.length(), wide, wlen * 2)
  if written <= 0 {
    log_append("utf8_path_to_wide 二次转换失败: " + s)
    return empty
  }
  wide
}

/// 打开一个路径（「打开配置文件」/「打开目录」等按钮）。
/// - 目录：ShellExecuteW("open", "explorer.exe", 目录) —— 直接对目录用
///   open/explore 动词在部分环境（受限令牌/策略）会返回 5 拒绝，
///   explorer.exe + 路径参数则稳定可靠（实测 42）。
/// - 文件：先按系统文件关联打开（.json/.txt 等用默认编辑器）；
///   关联失败再回退 notepad.exe。全部参数为 UTF-16 宽字符（65001 转换，
///   含双零终止），无 cmd 字符串拼接（无注入面）。
pub fn js_shell_open(path : String) -> Unit {
  log_append("shell_open 进入: " + path)
  let op_w = utf8_path_to_wide("open")
  let wide = utf8_path_to_wide(path)
  let zero_params : FixedArray[Byte] = FixedArray::make(2, b'\x00')
  if js_is_dir(path) {
    // 目录：多级回退。管理员/普通权限下 open 动词通常可用；
    // 受限环境 open/explore 可能返回 5，最终回退 explorer.exe 参数方式。
    let explore_w = utf8_path_to_wide("explore")
    let result = c_shell_execute_w(0L, op_w, wide, zero_params, 0L, 1)
    log_append("shell_open 目录 open 返回 " + result.to_int().to_string())
    if result.to_int() <= 32 {
      let result_e = c_shell_execute_w(0L, explore_w, wide, zero_params, 0L, 1)
      log_append("shell_open 目录 explore 返回 " + result_e.to_int().to_string())
      if result_e.to_int() <= 32 {
        let explorer_w = utf8_path_to_wide("C:\\Windows\\explorer.exe")
        let result_x = c_shell_execute_w(0L, op_w, explorer_w, wide, 0L, 1)
        log_append("shell_open 目录 explorer.exe 返回 " + result_x.to_int().to_string())
      }
    }
    log_append("shell_open 完成")
    return
  }
  // 文件：系统关联打开（用户默认编辑器）
  let result = c_shell_execute_w(0L, op_w, wide, zero_params, 0L, 1)
  log_append("shell_open 关联打开返回 " + result.to_int().to_string())
  if result.to_int() <= 32 {
    // 回退：记事本直接打开该文件
    log_append("shell_open 回退记事本打开")
    let notepad_w = utf8_path_to_wide("notepad.exe")
    let result2 = c_shell_execute_w(0L, op_w, notepad_w, wide, 0L, 1)
    log_append("shell_open 记事本打开返回 " + result2.to_int().to_string())
  }
  log_append("shell_open 完成")
}


// ---- 崩溃现场（审计 P3）----

///|
/// 安装崩溃处理器：panic/abort 与 SEH 异常都会在日志末尾留一行说明，并
/// 在日志同目录写一份 minidump（`stub.c`）。重复调用无副作用。
extern "C" fn c_crash_install() -> Unit = "mc_crash_install"

#borrow(out)
extern "C" fn c_local_time(out : FixedArray[Byte], cap : Int) -> Int = "mc_local_time"

///|
/// 日志时间戳（本地时间 `YYYY-MM-DD HH:MM:SS`）。
/// 用户把 `mooncoder.log` 发回来时，第一列必须是人能直接读的墙钟时间。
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

///|
/// 自检：直接写一份当前进程的 dump，返回是否成功（不触发崩溃）。
extern "C" fn c_crash_selftest() -> Int = "mc_crash_selftest"

extern "C" fn c_crash_test_av() -> Unit = "mc_crash_test_av"

///|
/// 自检用：真的触发一次访问违例，验证「异常 → 过滤器 → dump + 日志」链路。
/// 调用后进程必定退出，只用于 `--crash-test`。
pub fn crash_test_av() -> Unit {
  c_crash_test_av()
}

///|
pub fn crash_install() -> Unit {
  c_crash_install()
}

///|
pub fn crash_selftest() -> Bool {
  c_crash_selftest() == 1
}


// ---- 凭据加密（Windows DPAPI，见 stub.c）----

///|
/// 明文 → `dpapi1:<hex>`；失败返回空串（调用方据此回落明文并记日志）。
#borrow(plain, out)
extern "C" fn c_secret_protect(
  plain : FixedArray[Byte],
  plen : Int,
  out : FixedArray[Byte],
  cap : Int,
) -> Int = "mc_secret_protect"

///|
/// `dpapi1:<hex>` → 明文；换机器 / 换用户 / 数据坏时返回空串。
#borrow(cipher, out)
extern "C" fn c_secret_unprotect(
  cipher : FixedArray[Byte],
  clen : Int,
  out : FixedArray[Byte],
  cap : Int,
) -> Int = "mc_secret_unprotect"

///|
/// 是否已经是加密形态（避免重复加密，也让读侧知道要不要解密）。
pub fn secret_is_sealed(s : String) -> Bool {
  s.has_prefix("dpapi1:")
}

///|
/// 加密凭据。返回空串表示系统拒绝（极少数策略环境），调用方决定回落策略。
pub fn secret_protect(plain : String) -> String {
  if plain == "" {
    return ""
  }
  let data = @utf8.encode(plain)
  let inp = data.to_fixedarray()
  // DPAPI 密文 = 明文 + 头部；hex 后最坏约 2 倍，再留 1KB 余量
  let cap = data.length() * 2 + 1024
  let out : FixedArray[Byte] = FixedArray::make(cap, b'\x00')
  let n = c_secret_protect(inp, data.length(), out, cap)
  if n <= 0 {
    ""
  } else {
    bytes_to_string(bytes_from_prefix(out, n))
  }
}

///|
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
