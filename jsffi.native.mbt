// libc / Win32 FFI bindings (native backend).

// ---- low-level libc / Win32 ----

#borrow(path, mode)
extern "C" fn c_fopen(path : Bytes, mode : Bytes) -> Int64 = "fopen"

#borrow(buf)
extern "C" fn c_fread(buf : FixedArray[Byte], esize : Int, n : Int, f : Int64) -> Int = "fread"

#borrow(buf)
extern "C" fn c_fwrite(buf : FixedArray[Byte], esize : Int, n : Int, f : Int64) -> Int = "fwrite"

extern "C" fn c_fclose(f : Int64) -> Int = "fclose"

extern "C" fn c_fseek(f : Int64, off : Int64, origin : Int) -> Int = "fseek"

extern "C" fn c_ftell(f : Int64) -> Int64 = "ftell"

#borrow(name)
extern "C" fn c_getenv(name : Bytes) -> Int64 = "getenv"

extern "C" fn c_strlen(p : Int64) -> Int = "strlen"

#borrow(dst)
extern "C" fn c_memcpy(dst : FixedArray[Byte], src : Int64, n : Int) -> Int64 = "memcpy"

#borrow(cmd)
extern "C" fn c_system(cmd : Bytes) -> Int = "system"

#borrow(path)
extern "C" fn c_remove(path : Bytes) -> Int = "remove"

extern "C" fn c_getchar() -> Int = "getchar"

extern "C" fn c_get_command_line_w() -> Int64 = "GetCommandLineW"

extern "C" fn c_wcslen(p : Int64) -> Int = "wcslen"

#borrow(path)
extern "C" fn c_get_file_attributes(path : Bytes) -> Int = "GetFileAttributesA"

#borrow(path)
extern "C" fn c_get_file_attributes_w(path : FixedArray[Byte]) -> Int = "GetFileAttributesW"

#borrow(path)
extern "C" fn c_delete_file_w(path : FixedArray[Byte]) -> Int = "DeleteFileW"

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
    return Some(Bytes::new(0))
  }
  let buf : FixedArray[Byte] = FixedArray::make(size.to_int(), b'\x00')
  let _ = c_fread(buf, 1, size.to_int(), f)
  let _ = c_fclose(f)
  Some(Bytes::from_fixedarray(buf))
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

// ---- directory enumeration (FindFirstFileW, no cmd subprocess) ----

#borrow(pattern, data)
extern "C" fn c_find_first_file_w(pattern : FixedArray[Byte], data : FixedArray[Byte]) -> Int64 = "FindFirstFileW"

#borrow(data)
extern "C" fn c_find_next_file_w(h : Int64, data : FixedArray[Byte]) -> Int = "FindNextFileW"

extern "C" fn c_find_close(h : Int64) -> Int = "FindClose"

extern "C" fn c_get_current_process_id() -> Int = "GetCurrentProcessId"

extern "C" fn c_get_tick_count64() -> Int64 = "GetTickCount64"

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
  let f = c_iob(1)
  let _ = c_fputs(cstr(s), f)
  let _ = c_fflush(f)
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
  si[44] = b'\x01' // dwFlags = STARTF_USESHOWWINDOW
  // wShowWindow 在偏移 48（WORD），已为 0 = SW_HIDE
  let pi : FixedArray[Byte] = FixedArray::make(24, b'\x00')
  let ok = c_create_process_w(
    0L, cmd_w, 0L, 0L, 0, 0x08000000, 0L, 0L, si, pi,
  )
  if ok != 0 {
    let hprocess = pi[0].to_int().to_int64().lor(pi[1].to_int().to_int64().lsl(8)).lor(pi[2].to_int().to_int64().lsl(16)).lor(pi[3].to_int().to_int64().lsl(24))
    let hthread = pi[8].to_int().to_int64().lor(pi[9].to_int().to_int64().lsl(8)).lor(pi[10].to_int().to_int64().lsl(16)).lor(pi[11].to_int().to_int64().lsl(24))
    let _ = c_wait_for_single_object(hprocess, 0xFFFFFFFF)
    let _ = c_close_handle(hthread)
    let _ = c_close_handle(hprocess)
  }
}

fn run_capture(cmd : String) -> String {
  let tmpbuf : FixedArray[Byte] = FixedArray::make(260, b'\x00')
  let _ = c_get_temp_path_a(260, tmpbuf)
  let tmpdir = bytes_to_string_stop(tmpbuf)
  let tmp = tmpdir + "mooncoder-tmp-output.txt"
  let cmdline = "cmd /c chcp 65001 >nul & " + cmd + " > \"" + tmp + "\" 2>&1"
  run_process_hidden(cmdline)
  let out = match read_whole_file(tmp) {
    Some(s) => s
    None => ""
  }
  let _ = c_delete_file_w(utf8_path_to_wide(tmp))
  out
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
    let hprocess = pi[0].to_int().to_int64().lor(pi[1].to_int().to_int64().lsl(8)).lor(pi[2].to_int().to_int64().lsl(16)).lor(pi[3].to_int().to_int64().lsl(24))
    let hthread = pi[8].to_int().to_int64().lor(pi[9].to_int().to_int64().lsl(8)).lor(pi[10].to_int().to_int64().lsl(16)).lor(pi[11].to_int().to_int64().lsl(24))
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
  let line = StringBuilder()
  // UTF-16 码元 → 字符：代理对（高 surrogate + 低 surrogate）合并为真实
  // 码点，非 BMP 字符（emoji 等）不再拆成乱码。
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
        line.write_char(cp.unsafe_to_char())
        i += 2
        continue
      }
    }
    line.write_char(code.unsafe_to_char())
    i += 1
  }
  let args = split_command_line(line.to_string())
  let out : FixedArray[String] = FixedArray::make(args.length(), "")
  for i, a in args {
    out[i] = a
  }
  out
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
  let p = c_getenv(cstr(name))
  if p == 0L {
    return ""
  }
  let n = c_strlen(p)
  let buf : FixedArray[Byte] = FixedArray::make(n + 1, b'\x00')
  let _ = c_memcpy(buf, p, n)
  bytes_to_string(bytes_from_prefix(buf, n))
}

pub fn env_get(name : String) -> Option[String] {
  let v = js_env_get(name)
  if v == "" {
    None
  } else {
    Some(v)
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
  if js_path_exists("D:\\mooncoder\\secrets\\zai_key.txt") {
    let k = js_read_file("D:\\mooncoder\\secrets\\zai_key.txt").trim().to_owned()
    if k != "" {
      return Some(k)
    }
  }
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
  // body 经系统 %TEMP% 下的临时文件传给 curl（避免命令行长度/引号问题）
  let tmpbuf : FixedArray[Byte] = FixedArray::make(260, b'\x00')
  let _ = c_get_temp_path_a(260, tmpbuf)
  let tmpdir = bytes_to_string_stop(tmpbuf)
  let body_file = tmpdir + "mooncoder-body.json"
  js_write_file(body_file, body)
  // 允许空 token：api_key 为空时不发 Authorization 头（如 kilo 免费模型）
  let auth = if api_key == "" {
    ""
  } else {
    "-H \"Authorization: Bearer " + api_key + "\" "
  }
  run_capture(
    "curl -sS --max-time 300 -X POST -H \"Content-Type: application/json\" " +
    auth +
    "--data-binary @\"" +
    body_file +
    "\" " +
    url,
  )
}

pub fn js_read_line() -> String {
  let raw : Array[Byte] = []
  while true {
    let c = c_getchar()
    if c == -1 || c == 10 {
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
  bytes_to_string(bytes_from_prefix(arr, raw.length()))
}

pub fn read_line_trim() -> String {
  js_read_line().trim().to_owned()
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
  s.substring(start=st, end=en)
}

/// Monotonic wall-clock milliseconds (desktop busy timer).
pub fn js_now_ms() -> Double {
  c_get_tick_count64().to_double()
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

/// Debug file log: enabled only when MOONCODER_DEBUG is set; capped at 2 MB
/// with simple rotation. Never logs request/response bodies.
pub fn log_append(line : String) -> Unit {
  if js_env_get("MOONCODER_DEBUG") == "" {
    return
  }
  let path = "D:\\mooncoder\\temp\\desktop-dbg.log"
  if js_path_exists(path) && js_path_size(path) > 2000000 {
    let _ = c_delete_file_w(utf8_path_to_wide(path))
  }
  let f = c_wfopen(utf8_path_to_wide(path), utf16_cstr("ab"))
  if f == 0L {
    return
  }
  let stamped = "[\{js_now_ms().to_int()}] \{line}\n"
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

/// 打开一个路径（"打开配置文件"按钮）。
/// ShellExecuteW 参数全部为 UTF-16 宽字符（verb/file/params 都经
/// MultiByteToWideChar 65001 转换，含双零终止），无 ANSI 乱码、无 cmd
/// 字符串拼接（无注入面）。失败时改用系统文件关联直接打开该文件。
pub fn js_shell_open(path : String) -> Unit {
  log_append("shell_open 进入: " + path)
  let op_w = utf8_path_to_wide("open")
  let file_w = utf8_path_to_wide("notepad.exe")
  let wide = utf8_path_to_wide(path)
  let zero_params : FixedArray[Byte] = FixedArray::make(2, b'\x00')
  let result = c_shell_execute_w(0L, op_w, file_w, wide, 0L, 1)
  log_append("shell_open ShellExecuteW 返回 " + result.to_int().to_string())
  if result.to_int() <= 32 {
    // 回退：不用 cmd 拼接（注入面），改为系统关联直接打开目标文件
    log_append("shell_open 回退系统关联打开")
    let result2 = c_shell_execute_w(0L, op_w, wide, zero_params, 0L, 1)
    log_append("shell_open 关联打开返回 " + result2.to_int().to_string())
  }
  log_append("shell_open 完成")
}
