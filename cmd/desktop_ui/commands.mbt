// 斜杠命令、验证/协作开关、沙箱与权限规则（从 main.mbt 拆出）。
///|
/// Slash-command tokenizer (whitespace separated).
fn desktop_tokens(line : String) -> Array[String] {
  let out : Array[String] = []
  let buf = StringBuilder()
  for ch in line {
    let c : Char = ch
    if c == ' ' || c == '\t' {
      if buf.to_string() != "" {
        out.push(buf.to_string())
        buf.reset()
      }
    } else {
      buf.write_char(c)
    }
  }
  if buf.to_string() != "" {
    out.push(buf.to_string())
  }
  out
}

/// Run project build/test verification in a background task.
fn desktop_start_verify(ctx : DesktopCtx) -> Unit {
  if desktop_active_generating(ctx.state.val) {
    desktop_sys_msg(ctx, "当前会话有任务在运行，等完成后再 /verify。")
    return
  }
  let tg = match ctx.tg {
    Some(t) => t
    None => {
      desktop_sys_msg(ctx, "内部错误：任务组未就绪。")
      return
    }
  }
  // 验证在当前查看会话的工作区执行（工作区跟随会话）。
  let verify_wd = if ctx.workspace_path.val != "" && ctx.workspace_path.val != "." {
    ctx.workspace_path.val
  } else {
    @mooncoder.tool_cwd()
  }
  let plan = @verify.detect_project(verify_wd)
  if !plan.has_steps() {
    desktop_sys_msg(
      ctx,
      "未检测到可识别的项目类型（moon.mod / package.json / Cargo.toml / go.mod / pyproject.toml / CMakeLists.txt 等）。请先切换工作目录。",
    )
    return
  }
  ctx.state.val = {
    ..ctx.state.val,
    busy: true,
    busy_started: @mooncoder.js_now_ms(),
    notice: "",
  }
  // 审计 P1 同类：这里原本捕获 `msgs[idx]` 下标，等验证跑完再写回。验证期间用户
  // 切了会话，`state.msgs` 已经指向**另一个会话**的数组——结果会写进别的会话，
  // 新会话消息更少时直接越界崩溃。改成 (会话 id, 消息 mid) 稳定寻址。
  let verify_sid = if ctx.state.val.active_session >= 0 &&
    ctx.state.val.active_session < ctx.state.val.sessions.length() {
    ctx.state.val.sessions[ctx.state.val.active_session].id
  } else {
    -1
  }
  let verify_msg = desktop_msg("ai", "自动验证 · \{plan.kind()}\n")
  ctx.state.val.msgs.push(verify_msg)
  let verify_mid = verify_msg.mid
  ctx.dirty.val = true
  tg.spawn_bg(() => {
    @mooncoder.log_append("verify 开始: \{plan.kind()} @ \{verify_wd}")
    let results = @verify.run_plan(plan, workdir=verify_wd)
    let report = @verify.render(results)
    let ok = @verify.all_ok(results)
    let final_text = "自动验证 · \{plan.kind()} · " +
      (if ok { "通过" } else { "未通过" }) + "\n\n" + report
    let wrote = desktop_msg_with(
      ctx.state.val.sessions,
      verify_sid,
      verify_mid,
      fn(m) { m.text = final_text },
    )
    if !wrote {
      @mooncoder.log_append(
        "verify 结果已丢弃：会话 \{verify_sid} 的消息 #\{verify_mid} 已不存在",
      )
    } else {
      // 结论行只追加到发起会话，不污染用户后来切过去的会话
      match desktop_session_by_id(ctx.state.val.sessions, verify_sid) {
        Some(s) =>
          s.msgs.push(
            desktop_msg(
              "sys",
              @verify.summary_line(results) + "（可在设置 → 协作 开启自动修复闭环）",
            ),
          )
        None => ()
      }
    }
    @mooncoder.log_append("verify 结束: " + (if ok { "通过" } else { "失败" }))
    ctx.state.val = { ..ctx.state.val, busy: false }
    desktop_persist_sessions(ctx)
    desktop_repaint(ctx)
  })
}

/// One-line / multi-line plugin summary for `/plugins`.
fn desktop_plugins_summary(ctx : DesktopCtx) -> String {
  desktop_reload_plugins(ctx)
  let list = ctx.plugins.val
  if list.length() == 0 {
    return "尚未发现插件。打开「设置 → 插件」可创建示例插件；或把 plugin.json 放到 \{desktop_join_path("<工作目录>", "plugins")}。"
  }
  let buf = StringBuilder()
  buf.write_string("插件 · \{list.length()} 个（工具前缀 plugin_<插件>_<工具>）\n")
  for p in list {
    let on = p.enabled() && !@plugin.is_disabled(ctx.ui.val.plugin_disabled, p.name())
    let pproviders = p.search_providers()
    buf.write_string(
      (if on { "● " } else { "○ " }) + p.name() +
      (if p.version() != "" { " v" + p.version() } else { "" }) +
      " · \{p.tools().length()} 个工具" +
      (if pproviders.length() > 0 {
        " · \{pproviders.length()} 个搜索后端"
      } else {
        ""
      }) +
      (if on { "" } else { "（已禁用）" }) + "\n",
    )
    for t in p.tools() {
      buf.write_string("    - " + @plugin.tool_full_name(p.name(), t.name()) + "：")
      buf.write_string(if t.description() == "" { "（无说明）" } else { t.description() })
      buf.write_string("\n")
    }
    for sp in pproviders {
      buf.write_string(
        "    - 搜索后端 " + sp.name() +
        (if sp.label() != sp.name() { "（" + sp.label() + "）" } else { "" }) +
        " [" + sp.response_format() + "] " + sp.url() + "\n",
      )
    }
  }
  buf.to_string()
}

/// `/collab on|off` — toggle multi-agent mode outside the settings dialog.
fn desktop_set_collab(ctx : DesktopCtx, on : Bool) -> Unit {
  ctx.ui.val = { ..ctx.ui.val, multi_agent: on }
  ctx.settings.val = { ..ctx.settings.val, multi_agent: on }
  desktop_save_ui(ctx.exe_dir, ctx.ui.val)
  desktop_sys_msg(
    ctx,
    if on {
      "多 Agent 协同已开启：提交后由模型自行判断——简单问答直接回复，需要实际处理的任务再依次执行 规划 → 执行 → 验证/修复 → 审查。"
    } else {
      "多 Agent 协同已关闭，恢复单 Agent 对话。"
    },
  )
}

///|
/// Handle runtime slash commands. Returns true when the input was consumed
/// (must not be forwarded to the model).
fn desktop_handle_command(ctx : DesktopCtx, line : String) -> Bool {
  let trimmed = line.trim().to_owned()
  if !trimmed.has_prefix("/") {
    return false
  }
  let tokens = desktop_tokens(trimmed)
  let cmd = if tokens.length() > 0 { desktop_ascii_lower(tokens[0]) } else { "" }
  let arg = if tokens.length() > 1 {
    trimmed[tokens[0].length() + 1:].to_owned().trim().to_owned()
  } else {
    ""
  }
  match cmd {
    "/themes" => {
      let names = StringBuilder()
      for i, t in desktop_themes() {
        if i > 0 {
          names.write_string(", ")
        }
        names.write_string(t.name)
      }
      desktop_sys_msg(ctx, "可用配色：\{names}")
    }
    "/theme" =>
      if arg == "" {
        desktop_sys_msg(ctx, "用法：/theme <名称>（/themes 查看列表）")
      } else {
        match desktop_find_theme(desktop_ascii_lower(arg)) {
          Some(_) => {
            ctx.ui.val = { ..ctx.ui.val, theme: desktop_ascii_lower(arg) }
            ctx.state.val = { ..ctx.state.val, theme: desktop_theme_by_name(arg) }
            desktop_save_ui(ctx.exe_dir, ctx.ui.val)
            desktop_sys_msg(ctx, "配色已切换为 \{desktop_ascii_lower(arg)} 并保存。")
          }
          None =>
            desktop_sys_msg(ctx, "未知配色 \"\{arg}\"。/themes 查看可用列表。")
        }
      }
    "/model" =>
      if arg == "" {
        desktop_sys_msg(ctx, "用法：/model <name 或模型id>（当前：\{ctx.ui.val.model}）")
      } else {
        // 先按显示名（name）精确匹配；再按 model id 唯一命中
        let mut found = ""
        let mut id_hits = 0
        let mut id_name = ""
        for m in ctx.ui.val.models {
          let d = desktop_model_display(m)
          if d == arg {
            found = d
          } else if found == "" && desktop_model_field(m, "model") == arg {
            id_hits += 1
            id_name = d
          } else if found == "" && m == arg {
            id_hits += 1
            id_name = d
          }
        }
        if found != "" {
          desktop_select_model(ctx, found)
        } else if id_hits == 1 {
          desktop_select_model(ctx, id_name)
        } else if id_hits > 1 {
          desktop_sys_msg(ctx, "模型 id \{arg} 存在于多家厂商条目（\{id_hits} 个），请用显示名选择。")
        } else {
          desktop_select_model(ctx, arg)
        }
      }
    "/url" =>
      if arg == "" {
        desktop_sys_msg(ctx, "用法：/url <base_url>（当前：\{ctx.ui.val.base_url}）")
      } else {
        ctx.ui.val = { ..ctx.ui.val, base_url: arg }
        desktop_save_ui(ctx.exe_dir, ctx.ui.val)
        desktop_sys_msg(ctx, "端点已切换为 \{arg} 并保存。")
      }
    "/key" =>
      if arg == "" {
        desktop_sys_msg(ctx, "用法：/key <api_key>")
      } else {
        ctx.ui.val = { ..ctx.ui.val, api_key: arg }
        desktop_save_ui(ctx.exe_dir, ctx.ui.val)
        desktop_sys_msg(ctx, "API key 已更新并保存（\{arg.length()} 字符）。")
      }
    "/config" => {
      let key = desktop_effective_key(ctx)
      let key_desc = if key == "" { "（未设置）" } else { "（已设置 \{key.length()} 字符）" }
      desktop_sys_msg(
        ctx,
        "当前配置 → base_url: \{ctx.ui.val.base_url} | model: \{ctx.ui.val.model} | theme: \{ctx.ui.val.theme} | models: \{ctx.ui.val.models.length()} | api_key: \{key_desc}",
      )
    }
    "/compress" => {
      let st = ctx.state.val
      if st.active_session < 0 || st.active_session >= st.sessions.length() {
        desktop_sys_msg(ctx, "当前没有可压缩的会话。")
        return true
      }
      let sid = st.sessions[st.active_session].id
      // 统一入口：本地摘要同步完成；模型摘要后台排队，失败回落本地。
      let r = desktop_compress_session(ctx, sid)
      desktop_persist_sessions(ctx)
      let act = ctx.state.val.sessions[ctx.state.val.active_session]
      if r == 2 {
        // 模型摘要异步返回，此刻 compressed_upto 还没推进，不报具体条数。
        desktop_sys_msg(
          ctx,
          "已用模型开始压缩早期消息（完成后自动应用；失败自动回落本地摘要）。",
        )
      } else if r == 1 && act.summary != "" {
        desktop_sys_msg(
          ctx,
          "已压缩较早的 \{act.compressed_upto} 条消息为摘要（原始记录仍保留，历史请求会带上摘要）。",
        )
      } else {
        desktop_sys_msg(ctx, "消息较少，暂不需要压缩。")
      }
      desktop_repaint(ctx)
    }
    "/settings" => desktop_open_settings(ctx)
    "/verify" => desktop_start_verify(ctx)
    "/plugins" => desktop_sys_msg(ctx, desktop_plugins_summary(ctx))
    "/collab" =>
      if arg == "" {
        desktop_sys_msg(
          ctx,
          "多 Agent 协同：\{if ctx.ui.val.multi_agent { "开启" } else { "关闭" }} · 自动验证：\{if ctx.ui.val.auto_verify { "开启" } else { "关闭" }} · 执行者上限：\{ctx.ui.val.executors}（按任务数自动分配） · 修复轮数：\{ctx.ui.val.max_fix_rounds}。用法：/collab on|off",
        )
      } else {
        let a = desktop_ascii_lower(arg)
        if a == "on" || a == "1" || a == "true" {
          desktop_set_collab(ctx, true)
        } else if a == "off" || a == "0" || a == "false" {
          desktop_set_collab(ctx, false)
        } else {
          desktop_sys_msg(ctx, "用法：/collab on|off")
        }
      }
    "/agents" =>
      desktop_sys_msg(
        ctx,
        "多 Agent 角色：规划者（自行判断需求：简单问答直接回复并跳过后续阶段；实际任务先确定任务数并标注依赖，再给出计划）→ 执行者（按独立任务组分配，最多 \{ctx.ui.val.executors} 名，改代码 + 自测）→ 验证者（构建/测试，失败回灌修复 ≤\{ctx.ui.val.max_fix_rounds} 轮）→ 审查者（风险与交付结论）。是否使用 computer_use 由模型检测系统环境与已安装软件后自行决定。当前：\{if ctx.ui.val.multi_agent { "开启" } else { "关闭" }}（/collab on 开启，设置 → 协作 可配置执行者上限与修复轮数）。",
      )
    "/integrations" =>
      if desktop_ascii_lower(arg) == "open" {
        desktop_open_settings_at(ctx, 5)
      } else {
        let sb = StringBuilder()
        sb.write_string("集成状态")
        for p in @clients.integration_providers() {
          let enabled = desktop_ui_integration_enabled(ctx.ui.val, p.id)
          let status = match g_integrations.val.runtimes.get(p.id) {
            Some(rt) => (rt.status)()
            None => if enabled { "等待连接" } else { "未启用" }
          }
          let mirror = if desktop_ui_integration_mirror(ctx.ui.val, p.id) {
            "开"
          } else {
            "关"
          }
          sb.write_string(" · ")
          sb.write_string(p.name)
          sb.write_string("：")
          sb.write_string(status)
          sb.write_string("（镜像")
          sb.write_string(mirror)
          sb.write_string("）")
        }
        sb.write_string("。输入 /integrations open 打开「设置 → 集成」。")
        desktop_sys_msg(ctx, sb.to_string())
      }
    _ =>
      desktop_sys_msg(
        ctx,
        "未知命令 \{cmd}。可用：/settings /model /url /key /theme /themes /config /verify /plugins /collab /agents /integrations",
      )
  }
  true
}

///|
/// Human-readable sub-agent name for a pipeline stage.
fn desktop_collab_agent_label(stage : String) -> String {
  match stage {
    "规划" => "规划者"
    "执行" => "执行者"
    "验证" => "验证者"
    "修复" => "修复者"
    "审查" => "审查者"
    _ => stage
  }
}

///|
/// 当前权限模式是否只允许工作区内修改（sandbox_paths = true）。
/// 输入区「工作区内修改 / 完全权限」共用这一判定。
fn desktop_sandbox_paths(ctx : DesktopCtx) -> Bool {
  desktop_permission_mode_normalize(ctx.ui.val.permission_mode) != "full"
}

///|
/// 按工作目录计算本次任务的用户规则与组织 Policies：
/// ui.json 的 permissions.rules + `.mooncoder\permissions.json` / exe 旁 permissions.json，
/// Policies 来自 exe 旁 mooncoder-policies.json 与 `.mooncoder\policies.json`（只收紧）。
fn desktop_permission_rules_for(
  ctx : DesktopCtx,
  workdir : String,
) -> (Array[@mooncoder.PermissionRule], Array[@mooncoder.PermissionRule]) {
  let (file_user, policy) = @mooncoder.load_permission_rules_for_dirs(
    workdir,
    ctx.exe_dir,
  )
  let user : Array[@mooncoder.PermissionRule] = []
  for r in @mooncoder.parse_permission_rule_strings(ctx.ui.val.permission_rules) {
    user.push(r)
  }
  for r in file_user {
    user.push(r)
  }
  (user, policy)
}
