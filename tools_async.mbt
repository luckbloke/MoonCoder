// Built-in tools: async execution, Office document reader and console decoding.


///|
/// Async tool execution (desktop path): `run_command` and `list_dir` run via
/// core/async `process` so they never block the UI/event-loop thread; file
/// tools stay on the fast sync FFI. CLI keeps using the sync `execute_tool`.
///
/// Dangerous tools (per `dangerous~`) first ask the caller via `confirm~`
/// (an async closure so a GUI can show a dialog and let the user decide;
/// the async default simply allows everything). Returning false yields a
/// refusal result the model can see and adapt to.
pub async fn execute_tool_async(
  call : ToolCall,
  confirm~ : async (String, String) -> Bool = fn(_, _) { true },
  dangerous~ : Array[String] = ["run_command", "write_file"],
  workdir~ : String = "",
  allowed_tools~ : Array[String] = [],
  sandbox_paths~ : Bool = false,
  rules~ : Array[PermissionRule] = [],
  policy_rules~ : Array[PermissionRule] = [],
  should_stop~ : () -> Bool = fn() { false },
) -> String raise {
  let pf = match preflight_tool(
    call,
    workdir,
    allowed_tools,
    sandbox_paths,
    dangerous,
    rules,
    policy_rules,
    false,
    true,
  ) {
    ToolGate::Reject(msg) => return msg
    ToolGate::Proceed(pf) => pf
  }
  if pf.is_dangerous {
    let allowed = confirm(call.name, call.arguments)
    if !allowed {
      log_append("tool \{call.name} 被用户拒绝")
      return "ERROR: 用户拒绝了该操作（权限不足）"
    }
  }
  match pf.plugin {
    Some(def) => return async_execute_plugin_tool(def, call.arguments)
    None => ()
  }
  let cwd = pf.cwd
  let eff_rules = pf.user_rules
  let eff_policy = pf.policy_rules
  let args = parse_args(call.arguments)
  match call.name {
    "run_command" =>
      match string_arg(args, "command") {
        Some(c) => {
          let background = parse_bool_arg(args, "background", false)
          let shell_arg = match string_arg(args, "shell") {
            Some(s) => s
            None => "auto"
          }
          match resolve_shell_kind(shell_arg) {
            Err(msg) => "ERROR: " + msg
            Ok(_) =>
              match parse_timeout_arg(args, if background { 1800000 } else { 120000 }) {
                Ok(ms) =>
                  if background {
                    let jid = start_background_shell(c, cwd, ms, shell=shell_arg)
                    job_started_message(jid, c)
                  } else {
                    log_append("tool run_command 开始: \{c} (timeout=\{ms}ms, shell=\{shell_arg})")
                    let r = exec_shell_async(c, cwd~, timeout_ms=ms, shell=shell_arg)
                    log_append(
                      "tool run_command 结束 exit=\{r.exit_code} timed_out=\{r.timed_out} duration=\{r.duration_ms}ms",
                    )
                    render_exec_result(r, cwd~)
                  }
                Err(msg) => "ERROR: " + msg
              }
          }
        }
        None => "ERROR: 缺少参数 command"
      }
    "run_script" =>
      match string_arg(args, "path") {
        Some(p) => run_script_async(p, args, cwd, sandbox_paths~)
        None => "ERROR: 缺少参数 path"
      }
    "job_output" =>
      match string_arg(args, "id") {
        Some(id) => {
          let max_chars = parse_int_arg(args, "max_chars", 8000).clamp(
            min=200,
            max=60000,
          )
          job_output_text(id, max_chars~)
        }
        None => "ERROR: 缺少参数 id"
      }
    "job_wait" =>
      match string_arg(args, "id") {
        Some(id) => {
          let ms = parse_int_arg(args, "timeout_ms", 30000).clamp(
            min=0,
            max=600000,
          )
          job_wait_text_async(id, timeout_ms=ms, should_stop~)
        }
        None => "ERROR: 缺少参数 id"
      }
    "job_kill" =>
      match string_arg(args, "id") {
        Some(id) => job_kill_text(id)
        None => "ERROR: 缺少参数 id"
      }
    "job_list" => job_list_text()
    "code_mode" =>
      execute_code_mode_async(
        call.arguments,
        confirm~,
        dangerous~,
        workdir~,
        allowed_tools~,
        sandbox_paths~,
        rules=eff_rules,
        policy_rules=eff_policy,
        should_stop~,
      )
    "list_dir" =>
      match string_arg(args, "path") {
        Some(p) => {
          let rp = resolve_tool_path_in(p, cwd)
          if js_path_exists(rp) {
            async_list_dir(rp, cwd)
          } else {
            "ERROR: 目录不存在: " + rp
          }
        }
        None => "ERROR: 缺少参数 path"
      }
    "read_office_document" =>
      match string_arg(args, "path") {
        Some(p) => read_office_document_impl(resolve_tool_path_in(p, cwd), cwd)
        None => "ERROR: 缺少参数 path"
      }
    "system_environment" =>
      match parse_string_array_arg(args, "search_paths") {
        Ok(paths) => {
          let query = match string_arg(args, "query") {
            Some(q) => q
            None => ""
          }
          system_environment_async(cwd, query, paths)
        }
        Err(msg) => "ERROR: " + msg
      }
    "web_search" =>
      match parse_string_array_arg(args, "queries") {
        Err(msg) => "ERROR: " + msg
        Ok(queries) => {
          let query = match string_arg(args, "query") {
            Some(q) => q
            None => ""
          }
          let provider = match string_arg(args, "provider") {
            Some(p) => p
            None => ""
          }
          let max_results = parse_int_arg(args, "max_results", 5).clamp(
            min=1,
            max=10,
          )
          web_search_async(
            query,
            queries,
            max_results,
            provider,
            should_stop~,
          )
        }
      }
    "web_fetch" =>
      match string_arg(args, "url") {
        Some(url) => {
          let max_chars = parse_int_arg(args, "max_chars", 4000).clamp(
            min=500,
            max=20000,
          )
          web_fetch_async(url, max_chars, should_stop~)
        }
        None => "ERROR: 缺少参数 url"
      }
    "feishu_send_text" =>
      match string_arg(args, "chat_id") {
        Some(chat_id) =>
          match string_arg(args, "text") {
            Some(text) => feishu_send_text_active(chat_id, text)
            None => "ERROR: 缺少参数 text"
          }
        None => "ERROR: 缺少参数 chat_id"
      }
    "feishu_send_file" =>
      match string_arg(args, "chat_id") {
        Some(chat_id) =>
          match string_arg(args, "path") {
            Some(path) => {
              let text = match string_arg(args, "text") {
                Some(t) => t
                None => ""
              }
              feishu_send_file_active(chat_id, path, text)
            }
            None => "ERROR: 缺少参数 path"
          }
        None => "ERROR: 缺少参数 chat_id"
      }
    "weaveroa_send_text" =>
      match string_arg(args, "to") {
        Some(to) =>
          match string_arg(args, "text") {
            Some(text) => weaver_send_text_active(to, text)
            None => "ERROR: 缺少参数 text"
          }
        None => "ERROR: 缺少参数 to"
      }
    "integration_send_text" =>
      match string_arg(args, "platform") {
        Some(platform) =>
          match string_arg(args, "conversation_id") {
            Some(conversation_id) =>
              match string_arg(args, "text") {
                Some(text) => {
                  let reply_to = match string_arg(args, "reply_to") {
                    Some(v) => v
                    None => ""
                  }
                  integration_send_text(platform, conversation_id, reply_to, text)
                }
                None => "ERROR: 缺少参数 text"
              }
            None => "ERROR: 缺少参数 conversation_id"
          }
        None => "ERROR: 缺少参数 platform"
      }
    "integration_send_file" =>
      match string_arg(args, "platform") {
        Some(platform) =>
          match string_arg(args, "conversation_id") {
            Some(conversation_id) =>
              match string_arg(args, "path") {
                Some(path) => {
                  let text = match string_arg(args, "text") {
                    Some(v) => v
                    None => ""
                  }
                  integration_send_file(platform, conversation_id, path, text)
                }
                None => "ERROR: 缺少参数 path"
              }
            None => "ERROR: 缺少参数 conversation_id"
          }
        None => "ERROR: 缺少参数 platform"
      }
    // fast local FFI: no blocking syscall of consequence
    _ =>
      if is_computer_tool(call.name) {
        computer_execute_async(call, cwd)
      } else {
        // 直接走 builtin，避免再次做规则判定（规则允许不应被同步路径的 ask 拦下）。
        execute_builtin_tool(call, cwd, sandbox_paths~)
      }
  }
}

///|
/// 单引号转义（PowerShell 单引号字符串内 ' 写成 ''）。
fn ps_quote(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    if ch == '\'' {
      sb.write_string("''")
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
/// 读取 Office 文档文本（.docx/.xlsx/.pptx）：PowerShell -EncodedCommand
/// 一次性解压提取（UTF-16LE base64 传脚本，无引号转义问题）；输出 50KB 截断。
async fn read_office_document_impl(path : String, cwd : String) -> String {
  let out = if !is_windows() {
    let py = #|import sys,zipfile,re,html,os
    #|p=sys.argv[1]
    #|ext=os.path.splitext(p)[1].lower()
    #|try:
    #|  z=zipfile.ZipFile(p)
    #|  out=[]
    #|  if ext==".docx":
    #|    try: xml=z.read("word/document.xml").decode("utf-8","replace")
    #|    except KeyError:
    #|      print("ERROR: 文档缺少 word/document.xml"); sys.exit(0)
    #|    for para in xml.split("</w:p>"):
    #|      out.append(html.unescape(re.sub(r"<[^>]+>","",para)))
    #|    out="\n".join(out)
    #|  elif ext==".pptx":
    #|    names=sorted([n for n in z.namelist() if n.startswith("ppt/slides/slide") and n.endswith(".xml")])
    #|    parts=[]
    #|    for n in names:
    #|      xml=z.read(n).decode("utf-8","replace")
    #|      parts.append(" ".join(html.unescape(m) for m in re.findall(r"<a:t>(.*?)</a:t>",xml,re.S)))
    #|    out="\n".join(parts)
    #|  elif ext==".xlsx":
    #|    parts=[]
    #|    for n in z.namelist():
    #|      if n=="xl/sharedStrings.xml" or (n.startswith("xl/worksheets/sheet") and n.endswith(".xml")):
    #|        xml=z.read(n).decode("utf-8","replace")
    #|        for m in re.findall(r"<t[^>]*>(.*?)</t>",xml,re.S): parts.append(html.unescape(m))
    #|    out="\n".join(parts)
    #|  else:
    #|    print("ERROR: 不支持的 Office 格式（仅 .docx/.xlsx/.pptx）"); sys.exit(0)
    #|  z.close()
    #|  if not out.strip(): out="（文档中没有可提取的文本）"
    #|  if len(out)>50000: out=out[:50000]+"…（截断）"
    #|  print(out)
    #|except Exception as e:
    #|  print("ERROR: "+str(e))
    let b64 = @base64.encode(@utf8.encode(py).exact_view())
    let sh = "python3 -c 'import base64;" +
      "exec(base64.b64decode(\"" +
      b64 +
      "\"))' " +
      sh_quote_arg(path)
    async_run_command(sh, cwd)
  } else {
  let head = #|$ProgressPreference='SilentlyContinue'
  #|$ErrorActionPreference='Stop'
  #|try { Add-Type -AssemblyName System.IO.Compression.FileSystem } catch {}
  #|$p='<PATH>'
  #|$out=New-Object Text.StringBuilder
  #|try {
  #|  $zip=[IO.Compression.ZipFile]::OpenRead($p)
  #|  $ext=[IO.Path]::GetExtension($p).ToLower()
  #|  if ($ext -eq '.docx') {
  #|    $e=$zip.GetEntry('word/document.xml')
  #|    if ($e -eq $null) { Write-Output 'ERROR: 文档缺少 word/document.xml'; $zip.Dispose(); exit }
  #|    $r=New-Object IO.StreamReader($e.Open()); $xml=$r.ReadToEnd(); $r.Close()
  #|    $t=$xml -replace '</w:p>',"`n" -replace '<[^>]+>',''
  #|    $t=$t.Replace('&amp;','&').Replace('&lt;','<').Replace('&gt;','>').Replace('&quot;','"').Replace('&apos;',"'")
  #|    [void]$out.Append($t)
  #|  } elseif ($ext -eq '.pptx') {
  #|    foreach ($e in $zip.Entries) {
  #|      if ($e.FullName -like 'ppt/slides/slide*.xml') {
  #|        $r=New-Object IO.StreamReader($e.Open()); $xml=$r.ReadToEnd(); $r.Close()
  #|        $ms=[regex]::Matches($xml,'<a:t>(.*?)</a:t>')
  #|        foreach ($m in $ms) { [void]$out.Append($m.Groups[1].Value); [void]$out.Append(' ') }
  #|        [void]$out.Append("`n")
  #|      }
  #|    }
  #|  } elseif ($ext -eq '.xlsx') {
  #|    foreach ($e in $zip.Entries) {
  #|      if ($e.FullName -eq 'xl/sharedStrings.xml' -or $e.FullName -like 'xl/worksheets/sheet*.xml') {
  #|        $r=New-Object IO.StreamReader($e.Open()); $xml=$r.ReadToEnd(); $r.Close()
  #|        $ms=[regex]::Matches($xml,'<t[^>]*>(.*?)</t>')
  #|        foreach ($m in $ms) { [void]$out.Append($m.Groups[1].Value); [void]$out.Append("`n") }
  #|      }
  #|    }
  #|  } else {
  #|    Write-Output 'ERROR: 不支持的 Office 格式（仅 .docx/.xlsx/.pptx）'
  #|    $zip.Dispose()
  #|    exit
  #|  }
  #|  $zip.Dispose()
  #|  $t=$out.ToString()
  #|  if ($t.Trim() -eq '') { $t='（文档中没有可提取的文本）' }
  #|  if ($t.Length -gt 50000) { $t=$t.Substring(0,50000)+'…（截断）' }
  #|  Write-Output $t
  #|} catch {
  #|  Write-Output ('ERROR: ' + $_.Exception.Message)
  #|}
  let escaped = ps_quote(path)
  let script = head.replace(old="<PATH>", new=escaped)
  let r = exec_powershell_async(script, cwd~, timeout_ms=120000)
  if r.timed_out {
    "ERROR: 命令执行超时（120 秒）"
  } else if r.spawn_error != "" {
    "ERROR: " + r.spawn_error
  } else {
    r.combined().trim().to_owned()
  }
  }
  let cut = if out.length() > 50002 { 50002 } else { out.length() }
  let trimmed = if out.length() > 50002 {
    substr_by_code(out, 0, cut) + "…"
  } else {
    out
  }
  if trimmed.has_prefix("ERROR") {
    log_append("read_office_document 失败: \{path} → \{substr_by_code(trimmed, 0, 120)}")
  } else {
    log_append("read_office_document 成功: \{path} (\{trimmed.length()} 字符)")
  }
  trimmed
}

///|
/// 旧接口：返回合并后的纯文本输出（供 Office 读取 / computer-use / 插件复用），
/// 超时与失败文案保持原样；新工具路径直接用 `exec_shell_async` + `render_exec_result`。
async fn async_run_command(
  cmd : String,
  cwd : String,
  shell~ : String = "auto",
) -> String raise {
  log_append("tool 命令开始: \{cmd}")
  let r = exec_shell_async(cmd, cwd~, timeout_ms=120000, shell~)
  if r.timed_out {
    log_append("tool 命令超时(120s): \{cmd}")
    return "ERROR: 命令执行超时（120 秒）"
  }
  if r.spawn_error != "" {
    return "ERROR: " + r.spawn_error
  }
  let combined = r.combined().trim().to_owned()
  log_append("tool 命令结束 (exit=\{r.exit_code}, \{combined.length()} 字符)")
  combined
}

///|
/// Directory listing via native FindFirstFileW enumeration (no shell string,
/// so paths can never be interpreted as commands). `cwd` is unused because the
/// caller already resolved `path` to an absolute path.
fn async_list_dir(path : String, _cwd : String) -> String {
  js_list_dir(path)
}

/// Decode console output: strict UTF-8 first, GBK (CP 936) fallback for
/// Chinese-Windows OEM output, then lossy UTF-16 / ASCII salvage.
fn decode_console(b : Bytes) -> String {
  let strict = try @utf8.decode(b.exact_view()) catch {
    _ => ""
  }
  if strict != "" {
    return strict
  }
  let lossy = @utf8.decode_lossy(b.exact_view())
  if lossy != "" && lossy.contains("\u{FFFD}") == false {
    return lossy
  }
  let gbk = gbk_decode(b)
  if gbk != "" { gbk } else { lossy }
}

fn gbk_decode(b : Bytes) -> String {
  let src = b.to_fixedarray()
  if src.length() == 0 {
    return ""
  }
  let cap = src.length() * 3 + 16
  let out : FixedArray[Byte] = FixedArray::make(cap, b'\x00')
  let n = c_gbk_decode(src, src.length(), out, cap)
  if n <= 0 {
    return bytes_to_string(b)
  }
  bytes_to_string(bytes_from_prefix(out, n))
}
