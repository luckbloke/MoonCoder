// Node.js FFI bindings (JS backend).
// On the native route these become extern "C"/async bindings (ZSeanYves/http).

// command line arguments
pub extern "js" fn physical_argv() -> FixedArray[String] =
  #|(() => globalThis.process.argv.slice(2))

// read an environment variable
extern "js" fn js_env_get(name : String) -> String =
  #|((name) => { const v = globalThis.process.env[name]; return v === undefined ? "" : v })

/// Read a UTF-8 file (Node fs).
extern "js" fn js_read_file(path : String) -> String =
  #|((path) => globalThis.process.getBuiltinModule("fs").readFileSync(path, "utf8"))

/// Write a UTF-8 file (Node fs).
extern "js" fn js_write_file(path : String, content : String) -> Unit =
  #|((path, content) => globalThis.process.getBuiltinModule("fs").writeFileSync(path, content, "utf8"))

/// Append UTF-8 text to a file (Node fs). 会话增量日志用。
extern "js" fn js_append_file(path : String, content : String) -> Bool =
  #|((path, content) => { try { globalThis.process.getBuiltinModule("fs").appendFileSync(path, content, "utf8"); return true } catch (e) { return false } })

/// Check whether a path exists.
extern "js" fn js_path_exists(path : String) -> Bool =
  #|((path) => globalThis.process.getBuiltinModule("fs").existsSync(path))

/// Check whether a path is a directory (JS backend).
pub fn js_is_dir(path : String) -> Bool =
  #|((path) => { try { return globalThis.process.getBuiltinModule("fs").statSync(path).isDirectory() } catch { return false } })

/// Read a whole file as raw bytes (Node fs; for image attachment base64).
pub fn js_read_file_bytes(path : String) -> Bytes? {
  try {
    let b = extern_read_file_bytes(path)
    Some(b)
  } catch {
    _ => None
  }
}

extern "js" fn extern_read_file_bytes(path : String) -> Bytes =
  #|((path) => globalThis.process.getBuiltinModule("fs").readFileSync(path))

/// List directory entries as newline-separated names.
extern "js" fn js_list_dir(path : String) -> String =
  #|((path) => globalThis.process.getBuiltinModule("fs").readdirSync(path).join("\n"))

/// Run a shell command, capture stdout+stderr (Node child_process).
extern "js" fn js_run_command(cmd : String) -> String =
  #|((cmd) => { const cp = globalThis.process.getBuiltinModule("child_process");
  #| try { return cp.execSync(cmd, { encoding: "utf8", stdio: ["ignore","pipe","pipe"], timeout: 120000 }).toString(); }
  #| catch (e) { return "ERROR: " + String(e.stdout || "") + String(e.stderr || e.message || e); } })

/// Pick a directory with the OS dialog (JS backend: not supported).
pub fn js_pick_folder(initial : String) -> String {
  let _ = initial
  ""
}

/// Synchronous HTTP POST via curl (args array avoids shell quoting issues).
extern "js" fn js_http_post(url : String, body : String, api_key : String) -> String =
  #|((url, body, api_key) => { const cp = globalThis.process.getBuiltinModule("child_process");
  #| try {
  #|   return cp.execFileSync("curl", ["-sS","--max-time","300","-X","POST","-H","Content-Type: application/json","-H","Authorization: Bearer " + api_key,"--data-binary",body,url], { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 });
  #| } catch (e) { return JSON.stringify({ error: { message: "curl failed: " + String(e.stderr || e.message || e) } }); } })

/// Read one line from stdin.
extern "js" fn js_read_line() -> String =
  #|(() => { const fs = globalThis.process.getBuiltinModule("fs"); const buf = Buffer.alloc(1024 * 1024);
  #| const n = fs.readSync(0, buf, 0, buf.length); return buf.toString("utf8", 0, n) })

/// Exit the process with a code.
pub extern "js" fn quit_code(code : Int) -> Unit =
  #|(globalThis.process.exit)

/// Unbuffered stdout write (streaming output).
pub extern "js" fn print_str(s : String) -> Unit =
  #|((s) => globalThis.process.stdout.write(s))

/// Console setup is a no-op on the JS backend.
pub fn console_init() -> Unit {
  ()
}

/// Node stdout is not a Windows console; ANSI VT setup is unnecessary.
pub fn console_ansi() -> Bool {
  false
}

/// Whether stdout is a terminal (JS backend: false).
pub fn console_tty() -> Bool {
  false
}

/// Read one line (JS backend: one read chunk; empty chunk is treated as EOF).
pub fn read_line_opt() -> Option[String] {
  let s = js_read_line()
  if s == "" {
    None
  } else {
    Some(s)
  }
}

/// Substring by UTF-16 code units (safe for JS backend).
extern "js" fn js_substr(s : String, start : Int, len : Int) -> String =
  #|((s, start, len) => s.substr(start, len))

/// Monotonic wall-clock milliseconds (desktop busy timer).
extern "js" fn js_date_now() -> Double =
  #|(() => Date.now())

pub fn js_now_ms() -> Double {
  js_date_now()
}

/// Public wrapper around the directory listing (desktop workspace panel).
pub fn list_dir_public(path : String) -> String {
  js_list_dir(path)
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
  // 与 native 后端保持同一套候选顺序，避免写死本机绝对路径。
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
  cands.push("secrets\\zai_key.txt")
  cands.push("zai_key.txt")
  cands.push("..\\secrets\\zai_key.txt")
  cands.push("..\\zai_key.txt")
  for p in cands {
    if js_path_exists(p) {
      let k = js_read_file(p).trim().to_owned()
      if k != "" && !k.has_prefix("ERROR:") {
        return Some(k)
      }
    }
  }
  None
}

pub fn read_line_trim() -> String {
  js_read_line().trim().to_owned()
}

// ---- debug file log + tool working directory (JS backend mirrors) ----

///|
let g_tool_cwd_cell : Ref[String] = Ref("")

///|
pub fn set_tool_cwd(dir : String) -> Unit {
  g_tool_cwd_cell.val = dir
}

///|
pub fn tool_cwd() -> String {
  g_tool_cwd_cell.val
}

///|
pub fn js_get_cwd() -> String {
  ""
}

///|
pub fn js_shell_open(path : String) -> Unit {
  let _ = js_run_command("start \"\" \"" + path + "\"")
}

///|
pub fn log_append(line : String) -> Unit {
  let stamped = "[\{js_now_ms().to_int()}] [INFO] \{line}\n"
  let old = js_read_file("D:\\mooncoder\\temp\\desktop-dbg.log")
  let merged = if old.has_prefix("ERROR") { stamped } else { old + stamped }
  js_write_file("D:\\mooncoder\\temp\\desktop-dbg.log", merged)
}

///|
pub fn log_info(line : String) -> Unit {
  log_append(line)
}

///|
pub fn log_set_debug(_on : Bool) -> Unit {
  ()
}

///|
pub fn log_debug_enabled() -> Bool {
  false
}

///|
pub fn log_debug(_line : String) -> Unit {
  ()
}
