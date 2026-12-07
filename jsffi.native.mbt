// libc FFI bindings (native backend).

// ---- low-level libc ----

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

#borrow(src)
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

extern "C" fn c_get_current_process_id() -> Int = "GetCurrentProcessId"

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

fn bytes_to_string(b : Bytes) -> String {
  try @utf8.decode(b.exact_view()) catch {
    _ => ""
  }
}

fn read_whole_file(path : String) -> String? {
  let f = c_fopen(cstr(path), cstr("rb"))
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
  Some(bytes_to_string(bytes_from_prefix(buf, size.to_int())))
}

fn run_capture(cmd : String) -> String {
  let tmp = "mooncoder-tmp-output.txt"
  let cmdline = cmd + " > " + tmp + " 2>&1"
  let _ = c_system(cstr(cmdline))
  let out = match read_whole_file(tmp) {
    Some(s) => s
    None => ""
  }
  let _ = c_remove(cstr(tmp))
  out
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
  for i in 0..<nchars {
    let lo = raw[i * 2].to_int()
    let hi = raw[i * 2 + 1].to_int()
    let code = lo | (hi << 8)
    line.write_char(code.unsafe_to_char())
  }
  let args = split_command_line(line.to_string())
  let out : FixedArray[String] = FixedArray::make(args.length(), "")
  for i, a in args {
    out[i] = a
  }
  out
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
    None => "ERROR: 鏃犳硶璇诲彇鏂囦欢: " + path
  }
}

pub fn js_write_file(path : String, content : String) -> Unit {
  let f = c_fopen(cstr(path), cstr("wb"))
  if f == 0L {
    return
  }
  let data = @utf8.encode(content)
  let buf = data.to_fixedarray()
  if data.length() > 0 {
    let _ = c_fwrite(buf, 1, data.length(), f)
  }
  let _ = c_fclose(f)
}

pub fn js_path_exists(path : String) -> Bool {
  // fopen cannot open directories on Windows; use GetFileAttributesA instead
  c_get_file_attributes(cstr(path)) != -1
}

pub fn js_list_dir(path : String) -> String {
  let quoted = "\"" + path + "\""
  run_capture("cmd /c chcp 65001 >nul & dir /b " + quoted)
}

pub fn js_run_command(cmd : String) -> String {
  let cwd = g_tool_cwd_cell.val
  let prefix = if cwd == "" {
    ""
  } else {
    "cd /d \"" + cwd + "\" >nul & "
  }
  run_capture("cmd /c chcp 65001 >nul & " + prefix + cmd)
}

pub fn js_http_post(url : String, body : String, api_key : String) -> String {
  // body 经系统 %TEMP% 下的临时文件传给 curl（避免命令行长度/引号问题）
  let tmpbuf : FixedArray[Byte] = FixedArray::make(260, b'\x00')
  let _ = c_get_temp_path_a(260, tmpbuf)
  let tmpdir = bytes_to_string(bytes_from_prefix(tmpbuf, 260))
  let body_file = tmpdir + "mooncoder-body.json"
  js_write_file(body_file, body)
  run_capture(
    "curl -sS --max-time 300 -X POST -H \"Content-Type: application/json\" -H \"Authorization: Bearer " +
    api_key +
    "\" --data-binary @\"" +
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
  s.substring(start=start, end=start + len)
}

///|
extern "C" fn c_get_tick_count64() -> Int64 = "GetTickCount64"

///|
/// Monotonic wall-clock milliseconds (desktop busy timer).
pub fn js_now_ms() -> Double {
  c_get_tick_count64().to_double()
}

///|
/// Public wrapper around the directory listing (desktop workspace panel).
pub fn list_dir_public(path : String) -> String {
  js_list_dir(path)
}

// ---- debug file log + tool working directory ----

///|
/// Set the working directory used by js_run_command / execute_tool (desktop
/// workspace switching). Purely advisory for the sync path: it prefixes a
/// `cd /d` to the command line.
pub fn set_tool_cwd(dir : String) -> Unit {
  g_tool_cwd_cell.val = dir
}

///|
let g_tool_cwd_cell : Ref[String] = Ref("")

///|
pub fn tool_cwd() -> String {
  g_tool_cwd_cell.val
}

///|
/// Append one line to the desktop debug log (best-effort, never raises).
/// Debug log: enabled only when MOONCODER_DEBUG is set; capped at 2 MB with
/// simple rotation. Never logs request/response bodies.
pub fn log_append(line : String) -> Unit {
  if js_env_get("MOONCODER_DEBUG") == "" {
    return
  }
  let path = "D:\\mooncoder\\temp\\desktop-dbg.log"
  if js_path_exists(path) && js_path_size(path) > 2000000 {
    let _ = c_remove(cstr(path))
  }
  let f = c_fopen(cstr(path), cstr("ab"))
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
  let f = c_fopen(cstr(path), cstr("rb"))
  if f == 0L {
    return -1
  }
  let _ = c_fseek(f, 0L, 2)
  let size = c_ftell(f).to_int()
  let _ = c_fclose(f)
  size
}
