/// mooncoder CLI — interactive terminal agent (native).
///
/// Features:
///   - UTF-8 console output + ANSI colors (SetConsoleOutputCP + VT mode)
///   - UTF-16 line input (ReadConsoleW), so Chinese/IME input is never lost
///   - streaming answer, dim reasoning, compact tool activity
///   - multi-turn history + slash commands (/help /model /clear ...)

let esc : String = "\u{1B}["

// 版本号唯一真源在 mooncoder/version.mbt（桌面端 / MCP 共用）。
let version : String = @mooncoder.app_version

///|
/// 加载插件（工具与声明式搜索后端）：扫描工作目录与 exe 旁的 plugins/，
/// 禁用名单取自 mooncoder-ui.json 的 plugins.disabled。
fn load_cli_plugins(exe_dir : String) -> Unit {
  let list = @plugin.merge(
    @plugin.discover(@mooncoder.js_get_cwd()),
    @plugin.discover(exe_dir),
  )
  let ui_path = @mooncoder.ui_json_path()
  let ui_json = if ui_path == "" {
    ""
  } else {
    @mooncoder.js_read_file(ui_path)
  }
  let disabled = @mooncoder.ui_prefs_plugin_disabled(ui_json)
  @mooncoder.set_plugin_tools(@plugin.tool_defs(list, disabled))
  @mooncoder.set_plugin_search_providers(
    @plugin.search_provider_defs(list, disabled),
  )
  @mooncoder.log_append(
    "cli: 插件 " +
    list.length().to_string() +
    " 个 · 工具 " +
    @plugin.count_tools(list, disabled).to_string() +
    " 个 · 搜索后端 " +
    @plugin.count_search_providers(list, disabled).to_string() +
    " 个",
  )
}

fn color_enabled() -> Bool {
  @mooncoder.console_ansi()
}

fn paint(code : String, s : String) -> String {
  if color_enabled() {
    esc + code + "m" + s + esc + "0m"
  } else {
    s
  }
}

fn bold(s : String) -> String {
  paint("1", s)
}

fn dim(s : String) -> String {
  paint("2", s)
}

fn cyan(s : String) -> String {
  paint("36", s)
}

fn bold_cyan(s : String) -> String {
  paint("1;36", s)
}

fn yellow(s : String) -> String {
  paint("33", s)
}

fn red(s : String) -> String {
  paint("31", s)
}

fn green(s : String) -> String {
  paint("32", s)
}

fn out(s : String) -> Unit {
  @mooncoder.print_str(s + "\n")
}

/// Keep one-line tool arguments readable in the terminal.
fn short_args(args : String) -> String {
  let one = args
    .replace(old="\r", new=" ")
    .replace(old="\n", new=" ")
    .replace(old="\t", new=" ")
  if one.length() > 120 {
    @mooncoder.js_substr(one, 0, 120) + "…"
  } else {
    one
  }
}

fn fmt_elapsed(ms : Int) -> String {
  if ms < 1000 {
    "\{ms}ms"
  } else {
    let tenths = (ms + 50) / 100
    "\{tenths / 10}.\{tenths % 10}s"
  }
}

fn mask_key(k : String) -> String {
  if k == "" {
    "(未设置)"
  } else if k.length() <= 8 {
    "****"
  } else {
    @mooncoder.js_substr(k, 0, 4) + "…" + @mooncoder.js_substr(k, k.length() - 4, 4)
  }
}

fn print_banner(model : String, base_url : String) -> Unit {
  out("")
  out("  " + bold_cyan("mooncoder") + "  " + dim("MoonBit AI Agent · CLI v\{version}"))
  out("  " + dim("────────────────────────────────────────────"))
  out("  " + dim("模型  ") + cyan(model))
  out("  " + dim("端点  ") + dim(base_url))
  out("  " + dim("目录  ") + dim(@mooncoder.js_get_cwd()))
  out("  " + dim("/help 查看命令 · /exit 退出"))
  out("")
}

fn print_prompt() -> Unit {
  @mooncoder.print_str("\n" + bold_cyan("» "))
}

fn print_help() -> Unit {
  out("")
  out("  " + bold("交互命令"))
  out("  " + cyan("/help") + "           显示本帮助")
  out("  " + cyan("/exit") + "  " + cyan("/quit") + "      退出")
  out("  " + cyan("/clear") + "  " + cyan("/new") + "      清空上下文（开始新对话）")
  out("  " + cyan("/model") + " [编号|名称] 列出 / 切换模型（端点、凭据一起切）")
  out("  " + cyan("/url") + " [url]       查看 / 切换 API 端点")
  out("  " + cyan("/key") + " [key]       查看 / 设置 API key")
  out("  " + cyan("/think") + "           开 / 关思考过程显示")
  out("  " + cyan("/config") + "          显示当前配置")
  out("")
  out("  " + dim("直接输入文字开始对话；Ctrl+C 退出，Ctrl+Z 回车结束输入。"))
  out("  " + dim("写文件 / 执行命令等危险工具会先询问确认；启动加 --yes (-y) 可跳过确认。"))
}

fn print_usage() -> Unit {
  out("")
  out("  " + bold_cyan("mooncoder") + "  " + dim("MoonBit AI Agent · 命令行"))
  out("")
  out("  " + bold("用法"))
  out("  mooncoder-cli                 " + dim("交互式对话"))
  out("  mooncoder-cli -p \"问题\"        " + dim("单轮提问，只输出回答"))
  out("  mooncoder-cli --selftest      " + dim("离线自检"))
  out("  mooncoder-cli --serve [端口]   " + dim("HTTP 服务模式（默认 8800）"))
  out("  mooncoder-cli --mcp           " + dim("MCP stdio 服务"))
  out("")
  out("  " + bold("选项"))
  out("  --model <id>      " + dim("指定模型"))
  out("  --url <base-url>  " + dim("指定 API 端点"))
  out("  --key <api-key>   " + dim("指定 API key（默认读环境变量 / secrets 文件）"))
  out("  --no-think        " + dim("不显示思考过程"))
  out("  -y, --yes         " + dim("跳过危险工具确认（非交互终端必须显式传入）"))
  out("  -h, --help        " + dim("显示帮助"))
  out("  -v, --version     " + dim("显示版本"))
  out("")
  out("  " + dim("环境变量: MOONCODER_BASE_URL / MOONCODER_MODEL / ZAI_CODING_CN_API_KEY"))
  out("")
}

/// 危险工具确认回调：--yes 直接放行；交互终端提示 y/N（y/yes/是 视为同意）；
/// 非交互终端且未传 --yes 时默认拒绝（fail closed）并往 stderr 输出原因。
async fn confirm_tool_call(
  name : String,
  args : String,
  auto_confirm : Bool,
  tty : Bool,
) -> Bool {
  if auto_confirm {
    return true
  }
  // 保持回调真正异步（让出事件循环），避免 async 标注空转告警。
  @async.sleep(0)
  if !tty || !@mooncoder.console_tty() {
    @mooncoder.print_err_str(
      "已拒绝危险工具调用（非交互终端且未传 --yes）: " + name + "\n",
    )
    return false
  }
  @mooncoder.print_str(
    "\n" +
    yellow("⚠ 需要确认执行工具: ") +
    bold(name) +
    "\n" +
    @mooncoder.describe_tool_call(name, args) +
    "\n" +
    bold("允许执行？[y/N] "),
  )
  match @mooncoder.read_line_opt() {
    Some(line) => {
      let answer = line.trim().to_lower()
      answer == "y" || answer == "yes" || answer == "是"
    }
    None => false
  }
}

/// One user turn: stream reasoning / answer / tools, update history.
/// 返回 `Some(错误文本)` = 这一轮失败（调用方据此补一句下一步提示）。
async fn run_turn(
  cfg : @mooncoder.Config,
  line : String,
  history : Ref[Array[@mooncoder.Msg]],
  show_reasoning : Bool,
  tty : Bool,
  auto_confirm : Bool,
) -> String? {
  let ansi = @mooncoder.console_ansi()
  let t0 = @mooncoder.js_now_ms()
  // 0 = at line start, 1 = inside reasoning, 2 = inside answer
  let mode : Ref[Int] = Ref(0)
  let spinner : Ref[Bool] = Ref(false)
  let err : Ref[String] = Ref("")
  let clear_spinner = fn() {
    if spinner.val {
      if ansi {
        @mooncoder.print_str("\r\u{1B}[2K")
      }
      spinner.val = false
    }
  }
  if ansi {
    @mooncoder.print_str(dim("· 正在思考…"))
    spinner.val = true
  }
  @mooncoder.run_once_stream_with_callback(
    cfg,
    line,
    history=history.val,
    on_reasoning=fn(s) {
      if show_reasoning && s != "" {
        clear_spinner()
        if mode.val != 1 {
          if mode.val != 0 {
            @mooncoder.print_str("\n")
          }
          @mooncoder.print_str(dim("· "))
          mode.val = 1
        }
        @mooncoder.print_str(dim(s))
      }
    },
    on_delta=fn(s) {
      clear_spinner()
      if s != "" {
        if mode.val != 2 {
          if mode.val != 0 {
            @mooncoder.print_str("\n")
          }
          mode.val = 2
        }
        @mooncoder.print_str(s)
      }
    },
    on_tool=fn(name, args) {
      clear_spinner()
      if mode.val != 0 {
        @mooncoder.print_str("\n")
        mode.val = 0
      }
      if tty {
        @mooncoder.print_str(yellow("▶ " + name) + " " + dim(short_args(args)) + "\n")
      }
    },
    on_tool_result=fn(result) {
      if tty {
        @mooncoder.print_str(dim("  ✓ " + "\{result.length()} 字符") + "\n")
      }
    },
    on_retry=fn(n, total) {
      clear_spinner()
      if tty {
        @mooncoder.print_str(dim("  • 网络波动，重试 \{n}/\{total}") + "\n")
      }
    },
    confirm=async fn(name, args) {
      confirm_tool_call(name, args, auto_confirm, tty)
    },
    on_done=fn(result) {
      clear_spinner()
      if mode.val != 0 {
        @mooncoder.print_str("\n")
      }
      let had_content = mode.val == 2
      mode.val = 0
      match result {
        Ok(reply) => {
          // 非流式降级路径下内容可能只从 on_done 返回
          if !had_content && reply != "" {
            @mooncoder.print_str(reply + "\n")
          }
          history.val.push(@mooncoder.Msg::User(line))
          history.val.push(@mooncoder.Msg::Assistant(reply))
          let excess = history.val.length() - 40
          if excess > 0 {
            for _ in 0..<excess {
              ignore(history.val.remove(0))
            }
          }
          if tty {
            let ms = (@mooncoder.js_now_ms() - t0).to_int()
            @mooncoder.print_str(dim("  · 完成 · " + fmt_elapsed(ms)) + "\n")
          }
        }
        Err(e) => {
          err.val = e
          @mooncoder.print_str(red("  × 错误: " + e) + "\n")
        }
      }
    },
  )
  if err.val == "" {
    None
  } else {
    Some(err.val)
  }
}

/// Split "/cmd arg" into (cmd, arg), trimming the argument.
fn split_command(line : String) -> (String, String) {
  match line.split_once(" ") {
    Some((c, rest)) => (c.to_owned(), rest.trim().to_owned())
    None => (line.trim().to_owned(), "")
  }
}

// ---- 模型切换 ----
//
// CLI 不能只认「一个模型字符串」：模型可能属于另一个端点（自带 base_url）
// 甚至不需要 token。切模型必须把 模型 ID / 端点 / 凭据 一起切，否则就会拼出
// 「模型 kilo-auto/free + 端点 api.z.ai」这种必然 400 的组合。

///|
/// 读到的模型注册表 + 各配置文件的落点（构造一次，全程复用）。
struct CliRegistry {
  models : Array[@mooncoder.ModelEntry]
  ui_path : String // mooncoder-ui.json 位置（"" = 没找到）
  ui_base : String // ui.json 的全局端点（纯 ID 条目的端点来源）
  ui_model : String // ui.json 里桌面端选中的模型（可能是显示名）
  prefs_path : String // CLI 自己的选择记忆文件
  global_key : String // 环境变量 / secrets 解析出的全局凭据（纯 ID 条目用）
}

///|
fn registry_load() -> CliRegistry {
  let ui_path = @mooncoder.ui_json_path()
  let ui_text = if ui_path == "" {
    ""
  } else {
    @mooncoder.js_read_file(ui_path)
  }
  {
    models: @mooncoder.model_registry_parse(ui_text),
    ui_path,
    ui_base: @mooncoder.ui_prefs_base_url(ui_text),
    ui_model: @mooncoder.ui_prefs_model(ui_text),
    prefs_path: @mooncoder.cli_prefs_path(),
    global_key: match @mooncoder.resolve_api_key() {
      Some(k) => k
      None => ""
    },
  }
}

///|
/// 上次的选择：(model, base_url)，没记忆时都是空串。
fn registry_saved(reg : CliRegistry) -> (String, String) {
  let text = if reg.prefs_path != "" && @mooncoder.js_path_exists(reg.prefs_path) {
    @mooncoder.js_read_file(reg.prefs_path)
  } else {
    ""
  }
  @mooncoder.cli_prefs_decode(text)
}

///|
/// 记住这次的选择（只记模型 + 端点，凭据不落盘）。
fn registry_remember(reg : CliRegistry, model : String, base_url : String) -> Unit {
  if reg.prefs_path == "" {
    return
  }
  @mooncoder.js_write_file_atomic(
    reg.prefs_path,
    @mooncoder.cli_prefs_encode(model, base_url),
  )
}

///|
/// 凭据状态：JSON 条目自带凭据（空 = 免 token），纯 ID 条目继承全局。
fn key_label(e : @mooncoder.ModelEntry, global_key : String) -> String {
  if e.self_contained {
    if @mooncoder.model_entry_secret(e) == "" {
      yellow("免 token")
    } else {
      green("key ✓")
    }
  } else if global_key != "" {
    green("继承全局 key")
  } else {
    dim("继承全局 key（未设置）")
  }
}

///|
fn print_models(
  reg : CliRegistry,
  model : String,
  base_url : String,
  global_key : String,
) -> Unit {
  out("")
  if reg.models.length() == 0 {
    out("  " + yellow("!") + " 没读到模型注册表（mooncoder-ui.json 的 models 段）")
    out("  " + dim("可直接 /model <模型ID> 指定；或 /url <端点> 换服务商。"))
    out("")
    return
  }
  let src = if reg.ui_path == "" { "内置推断" } else { reg.ui_path }
  out("  " + bold("可选模型") + dim("  ·  \{reg.models.length()} 个 · " + src))
  for i, e in reg.models {
    // 纯 ID 条目的端点来自 ui.json 全局 base_url，不是「当前」端点 ——
    // 列表必须按条目自己的归属显示，否则切过去才发现打错地方。
    let entry_host = if e.base_url != "" {
      e.base_url
    } else if reg.ui_base != "" {
      reg.ui_base
    } else {
      base_url
    }
    let is_cur = e.id == model && @mooncoder.url_host(entry_host) == @mooncoder.url_host(base_url)
    let mark = if is_cur { green("*") } else { " " }
    let id_hint = if e.display != e.id { dim("  " + e.id) } else { "" }
    out("  " + mark + " " + (i + 1).to_string() + "  " + cyan(e.display) + id_hint)
    let provider = if e.provider != "" { dim(" · " + e.provider) } else { "" }
    out("       " + dim(@mooncoder.url_host(entry_host)) + " · " + key_label(e, global_key) + provider)
  }
  out("")
  out("  " + dim("/model <编号|名称> 切换（端点与凭据跟着一起切，并记住）"))
  out("")
}

///|
/// 切换模型：注册表命中 → 模型 ID / 端点 / 凭据 一起换；
/// 未命中 → 只改模型 ID 并说明端点没动（这正是 Unknown Model 的来源）。
fn switch_model(
  reg : CliRegistry,
  sel : String,
  fallback_key : String,
  model : Ref[String],
  base_url : Ref[String],
  api_key : Ref[String],
  key_optional : Ref[Bool],
) -> String {
  match @mooncoder.model_registry_find_index(reg.models, sel) {
    Some(i) => {
      let e = reg.models[i]
      model.val = e.id
      if e.self_contained {
        // 自带端点/凭据：严格用条目自己的值（空 key = 免 token，不回落全局）
        if e.base_url != "" {
          base_url.val = e.base_url
        }
        let k = @mooncoder.model_entry_secret(e)
        api_key.val = k
        key_optional.val = k == ""
      } else {
        // 纯 ID 条目：端点与凭据继承全局。凭据要重新装一次 —— 上一个
        // 免 token 条目会把 key 清成空，不还原就会「切回去却发不出请求」。
        if reg.ui_base != "" {
          base_url.val = reg.ui_base
        }
        api_key.val = fallback_key
        key_optional.val = false
      }
      let ks = if key_optional.val {
        yellow("免 token")
      } else if api_key.val == "" {
        red("缺 key（/key <key> 设置）")
      } else {
        green("key ✓")
      }
      let shown = if e.display != e.id {
        cyan(e.display) + dim("  " + e.id)
      } else {
        cyan(e.id)
      }
      "  " + green("✓") + " 已切换到 " + shown + dim(
        "  · " + @mooncoder.url_host(base_url.val) + " · ",
      ) + ks
    }
    None => {
      model.val = sel
      key_optional.val = false
      "  " + yellow("!") + " 注册表里没有 " + cyan(sel) + "，只换了模型 ID，端点仍是 " +
      dim(base_url.val) + "\n" + "  " +
      dim("若提示 Unknown Model，说明这个模型不属于该端点：/model 选一个注册表里的条目。")
    }
  }
}

async fn repl(
  model : Ref[String],
  base_url : Ref[String],
  api_key : Ref[String],
  show_reasoning : Ref[Bool],
  key_optional : Ref[Bool],
  reg : CliRegistry,
  fallback_key : String,
  auto_confirm : Bool,
) -> Unit {
  let tty = @mooncoder.console_tty()
  let history : Ref[Array[@mooncoder.Msg]] = Ref([])
  print_banner(model.val, base_url.val)
  while true {
    print_prompt()
    let line = match @mooncoder.read_line_opt() {
      Some(s) => s.trim().to_owned()
      None => {
        out(dim("(输入结束，再见)"))
        return
      }
    }
    if line == "" {
      continue
    }
    if line.has_prefix("/") {
      let (cmd, arg) = split_command(line)
      match cmd {
        "/exit" | "/quit" => {
          out(dim("再见。"))
          return
        }
        "/help" | "/?" => print_help()
        "/clear" | "/new" => {
          history.val = []
          out(dim("上下文已清空，开始新对话。"))
        }
        "/model" | "/models" =>
          if arg == "" || arg == "list" || arg == "ls" {
            print_models(reg, model.val, base_url.val, fallback_key)
          } else {
            out(switch_model(reg, arg, fallback_key, model, base_url, api_key, key_optional))
            registry_remember(reg, model.val, base_url.val)
            out("  " + dim("已记住，下次启动沿用（" + reg.prefs_path + "）"))
          }
        "/url" =>
          if arg == "" {
            out("  " + dim("当前端点: ") + dim(base_url.val))
          } else {
            base_url.val = arg
            registry_remember(reg, model.val, base_url.val)
            out("  " + green("✓") + " 端点已切换为 " + dim(base_url.val))
          }
        "/key" =>
          if arg == "" {
            out("  " + dim("当前 key: ") + mask_key(api_key.val))
          } else {
            api_key.val = arg
            out("  " + green("✓") + " API key 已更新（" + mask_key(api_key.val) + "）")
          }
        "/think" => {
          show_reasoning.val = !show_reasoning.val
          let state = if show_reasoning.val { "开启" } else { "关闭" }
          out("  " + green("✓") + " 思考过程显示已" + state)
        }
        "/config" => {
          out("")
          out("  " + dim("模型: ") + cyan(model.val))
          out("  " + dim("端点: ") + dim(base_url.val))
          out("  " + dim("Key : ") + mask_key(api_key.val) + (if key_optional.val {
            dim("（免 token 端点）")
          } else {
            ""
          }))
          out("  " + dim("注册表: ") + dim(if reg.ui_path == "" {
            "未找到 mooncoder-ui.json（/model <模型ID> 仍可用）"
          } else {
            reg.ui_path + "  ·  \{reg.models.length()} 个模型"
          }))
          if reg.ui_model != "" && reg.ui_model != model.val {
            out("  " + dim("桌面端选的是: ") + dim(reg.ui_model))
          }
          out("  " + dim("记忆: ") + dim(reg.prefs_path))
          out("  " + dim("目录: ") + dim(@mooncoder.js_get_cwd()))
          out("  " + dim("上下文: ") + "\{history.val.length()} 条消息")
          out("  " + dim("思考: ") + (if show_reasoning.val { "开" } else { "关" }))
          out("  " + dim("终端: ") + (if tty {
            if @mooncoder.console_ansi() { "彩色" } else { "纯文本" }
          } else {
            "非控制台（管道/重定向）"
          }))
          out("")
        }
        _ => out(dim("未知命令: " + cmd + "（/help 查看帮助）"))
      }
      continue
    }
    if api_key.val == "" && !key_optional.val {
      out(red("  × 未找到 API key：请设置环境变量 ZAI_CODING_CN_API_KEY / DEEPSEEK_API_KEY，"))
      out(red("    或用 /key <key> 设置，或写入 secrets\\zai_key.txt（当前目录、exe 目录或上一级）。"))
      continue
    }
    let cfg = @mooncoder.Config::make(api_key.val, base_url.val, model.val)
    match run_turn(
      cfg,
      line,
      history,
      show_reasoning.val && tty,
      tty,
      auto_confirm,
    ) {
      Some(e) => {
        // 模型不属于当前端点 / 凭据不对，都在这里给出可执行的下一步
        let hint = @mooncoder.model_error_hint(e, model.val, base_url.val)
        if hint != "" {
          out("  " + dim(hint))
        }
      }
      None => ()
    }
  }
}

async fn main {
  // 审计 P2-3/P3：CLI 也要有现场。日志与崩溃转储都落 exe 旁，
  // 必须在任何 log_append / 业务逻辑之前装好（早期崩溃才留得下痕迹）。
  //
  // 每一步都留一行：用户报「启动崩溃」时，日志停在哪一行就知道死在哪一步
  // （console_init / exe_dir / crash_install 是最容易出环境差异的三步）。
  let dir = @mooncoder.exe_dir()
  @mooncoder.log_init(dir)
  @mooncoder.log_append("=== cli 启动: exe_dir=\{dir} cwd=\{@mooncoder.js_get_cwd()} ===")
  @mooncoder.crash_install()
  @mooncoder.log_append("cli: crash_install 完成")
  @mooncoder.console_init()
  @mooncoder.log_append("cli: console_init 完成")
  // 让系统提示里的「当前工作目录」与工具实际执行目录一致（进程 cwd）。
  @mooncoder.set_tool_cwd(@mooncoder.js_get_cwd())
  // 加载权限规则与组织 Policies（工作区 .mooncoder 与 exe 旁文件），供同步工具路径使用。
  @mooncoder.load_permission_rules_into_global(@mooncoder.js_get_cwd(), dir, [])
  let args : FixedArray[String] = @mooncoder.physical_argv()
  let mut prompt : String = ""
  let mut selftest = false
  let mut crash_test = false
  let mut serve_port : UInt16 = 0
  let mut mcp_stdio = false
  let mut show_help = false
  let mut show_version = false
  let mut model_override : String = ""
  let mut url_override : String = ""
  let mut key_override : String = ""
  let mut no_think = false
  let mut auto_confirm = false
  let mut i = 0
  while i < args.length() {
    let a = args[i]
    if a == "--prompt" || a == "-p" {
      if i + 1 < args.length() {
        prompt = args[i + 1]
        i = i + 2
      } else {
        i = i + 1
      }
    } else if a == "--selftest" {
      selftest = true
      i = i + 1
    } else if a == "--crash-test" {
      crash_test = true
      i = i + 1
    } else if a == "--serve" {
      serve_port = 8800
      i = i + 1
      if i < args.length() {
        match @mooncoder.parse_port(args[i]) {
          Some(p) => {
            serve_port = p
            i = i + 1
          }
          None => i = i + 1
        }
      }
    } else if a == "--mcp" {
      mcp_stdio = true
      i = i + 1
    } else if a == "--model" && i + 1 < args.length() {
      model_override = args[i + 1]
      i = i + 2
    } else if (a == "--url" || a == "--base-url") && i + 1 < args.length() {
      url_override = args[i + 1]
      i = i + 2
    } else if a == "--key" && i + 1 < args.length() {
      key_override = args[i + 1]
      i = i + 2
    } else if a == "--no-think" {
      no_think = true
      i = i + 1
    } else if a == "--yes" || a == "-y" {
      auto_confirm = true
      i = i + 1
    } else if a == "--help" || a == "-h" {
      show_help = true
      i = i + 1
    } else if a == "--version" || a == "-v" {
      show_version = true
      i = i + 1
    } else if !a.has_prefix("-") && prompt == "" {
      // 允许 `mooncoder 你好` 这种直接提问
      prompt = a
      i = i + 1
    } else {
      i = i + 1
    }
  }
  if show_help {
    print_usage()
    return
  }
  if show_version {
    out("mooncoder v\{version}")
    return
  }
  load_cli_plugins(dir)
  // ---- 模型选择 ----
  // 优先级：命令行 > 环境变量 > 上次记忆（mooncoder-cli.json）> 桌面端选中项 > 内置默认。
  // 任何一步只要在注册表里命中，就按条目的「模型 ID + 端点 + 凭据」整体生效，
  // 避免出现「模型换了、端点没换」→ HTTP 400 Unknown Model。
  let reg = registry_load()
  let (saved_model, saved_base) = registry_saved(reg)
  let env_base = match @mooncoder.env_get("MOONCODER_BASE_URL") {
    Some(b) if b != "" => b
    _ => ""
  }
  let env_model = match @mooncoder.env_get("MOONCODER_MODEL") {
    Some(m) if m != "" => m
    _ => ""
  }
  let base_url : Ref[String] = Ref("")
  let model : Ref[String] = Ref("")
  // 全局凭据：命令行显式给的优先，否则用环境变量 / secrets 的解析结果。
  // 纯 ID 条目用它，自带凭据的条目用自己的。
  let fallback_key = if key_override != "" { key_override } else { reg.global_key }
  let key : Ref[String] = Ref(fallback_key)
  let key_optional : Ref[Bool] = Ref(false)
  let explicit_base = url_override != "" || env_base != ""
  base_url.val = if url_override != "" {
    url_override
  } else if env_base != "" {
    env_base
  } else if saved_base != "" {
    saved_base
  } else if reg.ui_base != "" {
    reg.ui_base
  } else {
    "https://api.z.ai/api/coding/paas/v4"
  }
  let sel = if model_override != "" {
    model_override
  } else if env_model != "" {
    env_model
  } else if saved_model != "" {
    saved_model
  } else {
    reg.ui_model
  }
  if sel == "" {
    model.val = "glm-5.3-flash"
  } else {
    match @mooncoder.model_registry_find_index(reg.models, sel) {
      Some(i) => {
        let e = reg.models[i]
        model.val = e.id
        if !explicit_base && e.base_url != "" {
          base_url.val = e.base_url
        }
        if e.self_contained && key_override == "" {
          let k = @mooncoder.model_entry_secret(e)
          key.val = k
          key_optional.val = k == ""
        }
      }
      None => model.val = sel
    }
  }
  @mooncoder.log_append(
    "cli 模型选择: model=\{model.val} base=\{base_url.val} 注册表=\{reg.ui_path} 条目=\{reg.models.length()} 记忆=\{reg.prefs_path}",
  )
  if mcp_stdio {
    @mooncoder.mcp_stdio_main(@mooncoder.Config::make(key.val, base_url.val, model.val))
    return
  }
  if serve_port > 0 {
    out("mooncoder 服务模式: http://127.0.0.1:\{serve_port}")
    @mooncoder.serve_sync(
      @mooncoder.Config::make(key.val, base_url.val, model.val),
      serve_port.to_int(),
    )
    return
  }
  if selftest {
    @mooncoder.selftest()
    return
  }
  // 隐藏开关：验证崩溃现场链路（日志末尾一行 + minidump）。进程会直接死。
  if crash_test {
    @mooncoder.log_append("crash-test: 主动触发访问违例，接下来应看到 dump 文件")
    @mooncoder.crash_test_av()
    return
  }
  if key.val == "" && !key_optional.val && prompt == "" {
    print_banner(model.val, base_url.val)
    out(red("  × 未找到 API key。"))
    out("  " + dim("设置环境变量 ZAI_CODING_CN_API_KEY / DEEPSEEK_API_KEY，"))
    out("  " + dim("或写入 secrets\\zai_key.txt（当前目录、exe 目录或上一级），"))
    out("  " + dim("也可用 MOONCODER_SECRETS_DIR 指定密钥目录。"))
    return
  }
  if prompt != "" {
    let cfg = @mooncoder.Config::make(key.val, base_url.val, model.val)
    let history : Ref[Array[@mooncoder.Msg]] = Ref([])
    // In single-shot mode keep stdout clean for pipes/scripts: only the
    // final answer unless we are on a real console.
    let show_reasoning = !no_think && @mooncoder.console_tty()
    let failed = match run_turn(
      cfg,
      prompt,
      history,
      show_reasoning,
      @mooncoder.console_tty(),
      auto_confirm,
    ) {
      Some(e) => {
        let hint = @mooncoder.model_error_hint(e, model.val, base_url.val)
        if hint != "" {
          out("  " + dim(hint))
        }
        true
      }
      None => false
    }
    if failed {
      @mooncoder.quit_code(1)
    }
    return
  }
  repl(
    model,
    base_url,
    key,
    Ref(!no_think),
    key_optional,
    reg,
    fallback_key,
    auto_confirm,
  )
}
