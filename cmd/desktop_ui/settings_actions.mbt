// 设置动作：插件管理、设置弹窗开关/编辑/拉取模型/字段输入/点击与滚轮（从 main.mbt 拆出）。
///|
/// Base directory used for plugin discovery（exe 所在目录，与工作区无关）。
/// 插件是应用级扩展，不随会话工作区切换；示例/自定义插件统一放在
/// exe_dir\plugins（打包分发也始终有效）。
fn desktop_plugin_base(ctx : DesktopCtx) -> String {
  ctx.exe_dir
}

/// Rescan plugins from the working directory and the exe directory, then
/// inject enabled plugin tools into the core tool registry.
fn desktop_reload_plugins(ctx : DesktopCtx) -> Unit {
  let base = desktop_plugin_base(ctx)
  let from_cwd = @plugin.discover(base)
  let from_exe = @plugin.discover(ctx.exe_dir)
  let list = @plugin.merge(from_cwd, from_exe)
  ctx.plugins.val = list
  @mooncoder.set_plugin_tools(@plugin.tool_defs(list, ctx.ui.val.plugin_disabled))
  @mooncoder.set_plugin_search_providers(
    @plugin.search_provider_defs(list, ctx.ui.val.plugin_disabled),
  )
  @mooncoder.log_debug(
    "插件扫描: base=\{base} cwd=\{@mooncoder.js_get_cwd()} exe=\{ctx.exe_dir} exists=\{@mooncoder.js_path_exists(desktop_join_path(base, "plugins"))} count=\{list.length()} tools=\{@plugin.count_tools(list, ctx.ui.val.plugin_disabled)} search_providers=\{@plugin.count_search_providers(list, ctx.ui.val.plugin_disabled)}",
  )
}

/// Toggle a plugin on/off in the settings draft (applied on save).
fn desktop_settings_toggle_plugin(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  if idx < 0 || idx >= ctx.plugins.val.length() {
    return
  }
  let name = ctx.plugins.val[idx].name()
  let next : Array[String] = []
  let mut was_off = false
  for d in sd.plugin_disabled {
    if d == name {
      was_off = true
    } else {
      next.push(d)
    }
  }
  if !was_off {
    next.push(name)
  }
  ctx.settings.val = {
    ..sd,
    plugin_disabled: next,
    notice: if was_off { "已启用插件 \{name}（保存后生效）" } else { "已禁用插件 \{name}（保存后生效）" },
  }
  desktop_repaint(ctx)
}

/// Rescan plugin manifests.
fn desktop_settings_reload_plugins(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  // 先用草稿中的禁用名单计算工具注入，保证提示与开关一致。
  let base = desktop_plugin_base(ctx)
  let list = @plugin.merge(@plugin.discover(base), @plugin.discover(ctx.exe_dir))
  ctx.plugins.val = list
  ctx.settings.val = {
    ..sd,
    list_scroll: 0,
    notice: "已重新扫描：\{list.length()} 个插件 · \{@plugin.count_tools(list, sd.plugin_disabled)} 个工具 · \{@plugin.count_search_providers(list, sd.plugin_disabled)} 个搜索后端",
  }
  desktop_repaint(ctx)
}

///|
/// 打开插件目录（exe_dir\plugins；不存在则先创建）。
fn desktop_open_plugins_dir(ctx : DesktopCtx) -> Unit {
  let dir = desktop_join_path(desktop_plugin_base(ctx), "plugins")
  @mooncoder.ensure_dir(dir)
  @mooncoder.js_shell_open(dir)
}

///|
/// 「更多 → 创建你的插件」：新建一个插件开发会话，
/// 预填插件标准与开发任务模板，直接进入对话迭代。
fn desktop_create_plugin_session(ctx : DesktopCtx) -> Unit {
  desktop_new_session(ctx)
  let dir = desktop_join_path(desktop_plugin_base(ctx), "plugins")
  let tpl =
    "请帮我创建一个 mooncoder 插件。功能需求：（在这里补充你想让插件做什么）\n" +
    "\n" +
    "【插件标准】\n" +
    "目录结构（放在插件目录 " + dir + " 下，自动被发现）：\n" +
    "plugins/\n" +
    "  你的插件名/\n" +
    "    plugin.json\n" +
    "    你的脚本（.cmd / .py 等）\n" +
    "\n" +
    "plugin.json 字段：\n" +
    "- name：插件唯一名（必填，建议小写字母/数字/连字符）\n" +
    "- description / version：说明与版本\n" +
    "- enabled：安全默认关闭，需显式 true 才启用；也可写 \"disabled\": true 关闭\n" +
    "- tools：工具数组，每个工具包含：\n" +
    "  - name：工具名（对外自动加 plugin_<插件名>_ 前缀）\n" +
    "  - description：给模型看的说明（何时调用、参数含义）\n" +
    "  - parameters：JSON Schema 对象或字符串（模型参数的结构）\n" +
    "  - command：要执行的命令，可含 {args_file} 与 {plugin_dir} 占位符；\n" +
    "    若命令中没有 {args_file}，参数文件路径会自动追加到命令末尾\n" +
    "- search_providers（可选）：声明式 HTTP 搜索后端数组，启用后接入核心 web_search：\n" +
    "  - name（小写字母/数字/_/-，不能与内置名冲突）、label、description、url（http/https）\n" +
    "  - method（GET/POST，默认 GET）、headers（对象）、body（模板）、api_key_env（密钥环境变量名）\n" +
    "  - response_format（json/rss/firecrawl/exa，默认 json）、items_path（默认 results，. 表示根）\n" +
    "  - title_field / url_field / snippet_field（默认 title/url/snippet）、timeout_ms（1000..60000）\n" +
    "  - 占位符：{query} {query_json} {api_key} {api_key_json} {max_results}\n" +
    "\n" +
    "调用约定：模型生成的参数 JSON 写入临时文件（{args_file} 指向它），\n" +
    "命令的 stdout/stderr 作为工具结果返回给模型。\n" +
    "参考示例：\{desktop_join_path("plugins", desktop_join_path("hello", "plugin.json"))}、\{desktop_join_path("plugins", desktop_join_path("hello", "hello.cmd"))} 与 \{desktop_join_path("plugins", desktop_join_path("search-example", "plugin.json"))}（可用 /plugins 查看已加载插件与搜索后端）。\n" +
    "\n" +
    "【要求】\n" +
    "1. 先给出插件方案与文件清单（plugin.json + 脚本），确认后写入上述目录；\n" +
    "2. 写完提示我到 设置→插件→重新扫描 加载，并说明如何调用自测。\n"
  let n = desktop_char_count(tpl)
  ctx.state.val = {
    ..ctx.state.val,
    input: tpl,
    input_focused: true,
    input_caret: n,
    input_anchor: n,
    input_view_row: 0,
    input_view_manual: false,
    input_manual_caret: n,
  }
  desktop_repaint(ctx)
}

/// Open (and create if needed) the plugins directory.
fn desktop_settings_open_plugin_dir(ctx : DesktopCtx) -> Unit {
  desktop_open_plugins_dir(ctx)
  let dir = desktop_join_path(desktop_plugin_base(ctx), "plugins")
  let sd = ctx.settings.val
  ctx.settings.val = { ..sd, notice: "插件目录：\{dir}" }
  desktop_repaint(ctx)
}

/// Scaffold the sample plugin and rescan.
fn desktop_settings_sample_plugin(ctx : DesktopCtx) -> Unit {
  let notice = @plugin.ensure_sample(desktop_plugin_base(ctx))
  let sd = ctx.settings.val
  let list = @plugin.merge(
    @plugin.discover(desktop_plugin_base(ctx)),
    @plugin.discover(ctx.exe_dir),
  )
  ctx.plugins.val = list
  ctx.settings.val = { ..sd, notice }
  desktop_repaint(ctx)
}

/// Open settings directly at a section (0 通用 / 1 模型 / 2 权限 / 3 插件 / 4 协作 / 5 集成 / 6 会话 / 7 搜索).
fn desktop_open_settings_at(ctx : DesktopCtx, section : Int) -> Unit {
  desktop_reload_plugins(ctx)
  let sd = desktop_settings_draft(ctx.ui.val)
  ctx.settings.val = { ..sd, section: section }
  ctx.settings_open.val = true
  // 每次打开都从顶部开始，避免上次滚到一半的位置带过来
  ctx.settings_scroll.val = 0.0
  ctx.dropdown_open.val = false
  ctx.panel_open.val = 0
  ctx.model_query.val = ""
  ctx.state.val = { ..ctx.state.val, input_focused: false, sidebar_search_focus: false }
  desktop_repaint(ctx)
}

///|
/// 侧栏菜单：0 插件 / 1 自动化任务 / 2 更多。
fn desktop_sidebar_menu(ctx : DesktopCtx, kind : Int) -> Unit {
  match kind {
    0 => desktop_open_settings_at(ctx, 3)
    1 => desktop_open_tasks(ctx)
    _ => desktop_open_help(ctx)
  }
}

///|
/// Open the help modal (菜单「帮助」).
fn desktop_open_help(ctx : DesktopCtx) -> Unit {
  ctx.help_open.val = true
  ctx.dropdown_open.val = false
  ctx.panel_open.val = 0
  ctx.model_query.val = ""
  ctx.state.val = { ..ctx.state.val, input_focused: false, sidebar_search_focus: false }
  desktop_repaint(ctx)
}

///|
fn desktop_close_help(ctx : DesktopCtx) -> Unit {
  ctx.help_open.val = false
  ctx.state.val = { ..ctx.state.val, input_focused: true }
  desktop_repaint(ctx)
}

///|
/// 会话工作区是否「继承全局默认」：空（从未绑定）或等于某个旧的全局默认值。
///
/// 为什么要认两个旧默认：切换工作区（工作区面板）会把 ui.json 的默认值改掉，
/// 而启动恢复又可能被某个会话自带的 workdir 覆盖运行时全局值，两者会短时间
/// 分叉。只认一个会让另一批「其实在继承默认」的会话保留旧路径（审计 P1-4）。
fn desktop_wd_inherits_default(wd : String, old_runtime : String, old_persisted : String) -> Bool {
  wd == "" || wd == old_runtime || (old_persisted != "" && wd == old_persisted)
}

///|
/// Close the dialog. Cancel restores the previously saved theme so the live
/// preview does not leak out.
fn desktop_close_settings(ctx : DesktopCtx, save : Bool) -> Unit {
  if save && (ctx.settings.val.edit_idx >= 0 || ctx.settings.val.form_new) {
    // 表单未提交时点「保存设置」：先落库，失败则保持表单并提示。
    if !desktop_settings_save_edit(ctx) {
      return
    }
  }
  if save {
    let sd = ctx.settings.val
    let mut base_url = sd.base_url.trim().to_owned()
    let api_key = sd.api_key.trim().to_owned()
    let mut model = sd.model.trim().to_owned()
    let models : Array[String] = []
    // 去重按显示名（name 唯一键）；重名条目自动追加 " #2" 后缀而非丢弃
    for m in sd.models {
      let mut t = m.trim().to_owned()
      if t == "" {
        continue
      }
      let t_display = desktop_model_display(t)
      let mut dup = t_display == model
      if !dup {
        for kept in models {
          if desktop_model_display(kept) == t_display {
            dup = true
          }
        }
      }
      if dup {
        let u = desktop_unique_display(models, t_display)
        t = if t.has_prefix("{") {
          desktop_json_set_name(t, u)
        } else {
          u
        }
      }
      models.push(t)
    }
    if base_url == "" {
      base_url = DEFAULT_BASE_URL
    }
    if model == "" {
      model = if models.length() > 0 { desktop_model_display(models[0]) } else { DEFAULT_MODEL }
    }
    // 确保选中的模型在列表里（按显示名匹配；匹配不到才追加纯 ID）
    let mut selected_present = false
    for m in models {
      if desktop_model_display(m) == model {
        selected_present = true
      }
    }
    if !selected_present {
      models.push(model)
    }
    let theme = desktop_ascii_lower(sd.theme)
    // 工作目录应用 + 持久化（空 / "." / 盘符根目录 → 回落到 exe 目录，
    // 避免工作区列出整盘根部的系统文件）
    let wd = sd.workdir.trim().to_owned()
    let wd2 = if wd == "" || wd == "." || desktop_is_drive_root(wd) ||
      !@mooncoder.js_path_exists(wd) {
      ctx.exe_dir
    } else {
      wd
    }
    // 工作区隔断：保存设置时同步写回会话，否则切换会话/重启会被会话的旧
    // workdir 覆盖（审计 P1-4）。规则：
    //   · 当前会话总是跟随新设置；
    //   · 其它「继承默认工作区」的会话（空 / 等于旧运行时工作区 / 等于
    //     ui.json 里持久化的旧默认）一并更新；
    //   · 显式绑定过其它工作区的会话保持不动。
    let old_default = ctx.workspace_path.val
    let old_persisted = ctx.ui.val.workdir
    let st_ws = ctx.state.val
    for i, s in st_ws.sessions {
      if i == st_ws.active_session ||
        desktop_wd_inherits_default(s.workdir, old_default, old_persisted) {
        s.workdir = wd2
      }
    }
    desktop_persist_sessions(ctx)
    @mooncoder.set_tool_cwd(wd2)
    ctx.workspace_path.val = wd2
    ctx.workspace_browse_path.val = wd2
    desktop_refresh_workspace(ctx)
    desktop_refresh_ws_dirs(ctx)
    ctx.ui.val = {
      theme,
      base_url,
      api_key,
      model,
      models,
      workdir: wd2,
      dangerous: desktop_clone_models(sd.dangerous),
      permission_rules: desktop_clone_models(sd.permission_rules),
      multi_agent: sd.multi_agent,
      auto_verify: sd.auto_verify,
      executors: sd.executors,
      max_fix_rounds: sd.max_fix_rounds,
      planner_tool_rounds: sd.planner_tool_rounds,
      tool_rounds: sd.tool_rounds,
      plugin_disabled: desktop_clone_models(sd.plugin_disabled),
      integration_enabled: desktop_clone_bool_map(sd.integration_enabled),
      integration_mirror: desktop_clone_bool_map(sd.integration_mirror),
      integration_values: desktop_trim_integration_values(sd, ctx.ui.val),
      permission_mode: desktop_permission_mode_normalize(ctx.ui.val.permission_mode),
      context: desktop_clone_str_map(sd.context),
      debug_log: sd.debug_log,
    }
    ctx.state.val = { ..ctx.state.val, theme: desktop_theme_by_name(theme) }
    desktop_save_ui(ctx.exe_dir, ctx.ui.val)
    @mooncoder.log_set_debug(ctx.ui.val.debug_log)
    @mooncoder.log_info(
      "设置已保存: debug_log=\{ctx.ui.val.debug_log} theme=\{theme} model=\{model}",
    )
    desktop_reload_plugins(ctx)
    desktop_restart_integrations(ctx)
    ctx.settings_open.val = false
    ctx.settings.val = { ..sd, field: -1, notice: "" }
    desktop_sys_msg(
      ctx,
      "设置已保存 · 模型 \{model}" +
      (if sd.multi_agent { " · 多 Agent 已开启" } else { "" }) +
      (if sd.auto_verify { " · 自动验证已开启" } else { "" }),
    )
  } else {
    ctx.state.val = { ..ctx.state.val, theme: desktop_theme_by_name(ctx.ui.val.theme) }
    ctx.settings_open.val = false
    ctx.settings.val = { ..ctx.settings.val, field: -1 }
    desktop_repaint(ctx)
  }
}

///|
/// 进入某条模型条目的原位编辑表单。
fn desktop_settings_start_edit(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  if idx < 0 || idx >= sd.models.length() {
    return
  }
  let m = sd.models[idx]
  let base = desktop_model_field(m, "base_url")
  let key = desktop_model_field(m, "api_key")
  let mid = desktop_model_field(m, "model")
  let provider = desktop_model_provider(m)
  let edit_model = if mid != "" { mid } else { m }
  ctx.settings.val = {
    ..sd,
    edit_idx: idx,
    form_new: false,
    edit_provider: provider,
    edit_name: desktop_model_display(m),
    edit_model,
    edit_base: base,
    edit_key: key,
    form_auto_name: "",
    field: -1,
    field_caret: 0,
    field_anchor: 0,
    fetch_open: false,
    fetch_loading: false,
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
    notice: "",
  }
  desktop_repaint(ctx)
}

///|
/// 打开“添加提供商”表单：预填全局端点，字段全部为空，不再要求用户输入 JSON。
fn desktop_settings_start_add(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  let global_base = ctx.ui.val.base_url
  let preset_base = if global_base == "" { DEFAULT_BASE_URL } else { global_base }
  ctx.settings.val = {
    ..sd,
    edit_idx: -1,
    form_new: true,
    edit_provider: desktop_model_provider("{\"base_url\":" + @mooncoder.json_escape(preset_base) + "}"),
    edit_name: "",
    edit_model: "",
    edit_base: preset_base,
    edit_key: "",
    form_auto_name: "",
    field: -1,
    field_caret: 0,
    field_anchor: 0,
    fetch_open: false,
    fetch_loading: false,
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
    notice: "选择预设可快速填写 API 地址，再点「获取可用模型」选择模型",
  }
  desktop_repaint(ctx)
}

///|
/// 点击预设：只覆盖提供商与端点，已填写的模型 ID / Key 保留。
fn desktop_settings_apply_preset(ctx : DesktopCtx, idx : Int) -> Unit {
  let presets = desktop_provider_presets()
  if idx < 0 || idx >= presets.length() {
    return
  }
  let (name, base) = presets[idx]
  let sd = ctx.settings.val
  let new_base = if base == "" { sd.edit_base } else { base }
  ctx.settings.val = {
    ..sd,
    edit_provider: name,
    edit_base: new_base,
    form_auto_name: "",
    fetch_open: false,
    fetch_loading: false,
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
    notice: "已填入 \{name} 预设，可点「获取可用模型」选择模型",
  }
  desktop_repaint(ctx)
}

///|
/// 保存编辑表单：写回 sd.models[edit_idx] 并更新当前选中名。
fn desktop_settings_save_edit(ctx : DesktopCtx) -> Bool {
  let sd = ctx.settings.val
  let name = sd.edit_name.trim().to_owned()
  let model = sd.edit_model.trim().to_owned()
  let provider = sd.edit_provider.trim().to_owned()
  let base = sd.edit_base.trim().to_owned()
  let key = sd.edit_key.trim().to_owned()
  if model == "" {
    ctx.settings.val = { ..sd, notice: "请先点「获取可用模型」并选择模型" }
    desktop_repaint(ctx)
    return false
  }
  let mut display = if name != "" { name } else { model }
  // 编辑时不允许和其他条目重名；新增时自动追加 #2 后缀，避免保存失败。
  for i, m in sd.models {
    if i != sd.edit_idx && desktop_model_display(m) == display {
      if sd.form_new {
        display = desktop_unique_display(sd.models, display)
      } else {
        ctx.settings.val = { ..sd, notice: "显示名与其他条目重复，请修改" }
        desktop_repaint(ctx)
        return false
      }
    }
  }
  // 组装条目：纯 ID（无任何自定义字段且 name==model）或 JSON 对象
  let entry = if base == "" && key == "" && provider == "" && (name == "" || name == model) {
    model
  } else {
    "{\"name\":" +
    @mooncoder.json_escape(display) +
    ",\"provider\":" +
    @mooncoder.json_escape(provider) +
    ",\"model\":" +
    @mooncoder.json_escape(model) +
    ",\"base_url\":" +
    @mooncoder.json_escape(base) +
    ",\"api_key\":" +
    @mooncoder.json_escape(key) +
    "}"
  }
  let models = desktop_clone_models(sd.models)
  if sd.form_new {
    models.push(entry)
  } else if sd.edit_idx >= 0 && sd.edit_idx < models.length() {
    models[sd.edit_idx] = entry
  }
  let scroll = if sd.form_new {
    (models.length() - 6).clamp(min=0, max=10000)
  } else {
    sd.list_scroll
  }
  // M1: 仅当被编辑条目本来就是当前选中时才更新当前选择，否则保持
  let old_display = if !sd.form_new && sd.edit_idx >= 0 && sd.edit_idx < sd.models.length() {
    desktop_model_display(sd.models[sd.edit_idx])
  } else {
    ""
  }
  let new_selected = if sd.form_new {
    display
  } else if sd.model == old_display {
    display
  } else {
    sd.model
  }
  ctx.settings.val = {
    ..sd,
    models,
    model: new_selected,
    edit_idx: -1,
    form_new: false,
    form_auto_name: "",
    field: -1,
    list_scroll: scroll,
    fetch_open: false,
    fetch_loading: false,
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
    notice: if sd.form_new { "已添加模型 \{display}" } else { "已更新模型 \{display}" },
  }
  desktop_repaint(ctx)
  true
}

///|
/// 权限分区：切换危险工具确认开关（写回草稿，保存时持久化）。
fn desktop_settings_toggle_dangerous(ctx : DesktopCtx, tool : String) -> Unit {
  let sd = ctx.settings.val
  let dangerous : Array[String] = []
  let mut was_on = false
  for d in sd.dangerous {
    if d == tool {
      was_on = true
    } else {
      dangerous.push(d)
    }
  }
  if !was_on {
    dangerous.push(tool)
  }
  ctx.settings.val = { ..sd, dangerous, notice: "" }
  desktop_repaint(ctx)
}

///|
/// 上下文压缩步进器：步长与上下限来自设置表（见 settings_spec.mbt）。
fn desktop_settings_adjust_context(ctx : DesktopCtx, key : String, delta : Int) -> Unit {
  let sd = ctx.settings.val
  if !desktop_ctx_adjust(sd.context, key, delta) {
    return
  }
  ctx.settings.val = { ..sd, notice: "" }
  ctx.dirty.val = true
  desktop_update_cursor(ctx)
}

///|
/// 会话分区的点击处理（表驱动）。返回是否命中：
///   Toggle 项：key 精确匹配 → 翻转
///   Choice 项：key 形如 "<项>:<取值>" → 设为该取值
fn desktop_settings_click_context(ctx : DesktopCtx, key : String) -> Bool {
  let sd = ctx.settings.val
  match desktop_context_spec(key) {
    Some(spec) =>
      match spec.kind {
        Toggle => {
          let was_on = desktop_ctx_bool(sd.context, spec.key)
          sd.context.set(spec.key, if was_on { "false" } else { "true" })
          let idx = if was_on { 1 } else { 0 }
          let note = if idx < spec.notes.length() {
            spec.notes[idx]
          } else {
            spec.label + (if was_on { "：已关闭（保存后生效）" } else { "：已开启（保存后生效）" })
          }
          ctx.settings.val = { ..sd, notice: note }
          ctx.dirty.val = true
          return true
        }
        _ => ()
      }
    None => ()
  }
  // 分段控件：不引入 split（StringView 惰性迭代容易踩生命周期），直接比对前缀
  for spec in desktop_context_specs() {
    match spec.kind {
      Choice(options~, ..) => {
        let prefix = spec.key + ":"
        if key.has_prefix(prefix) {
          let want = key[prefix.length():].to_owned()
          let mut known = false
          for o in options {
            if o == want {
              known = true
            }
          }
          if known {
            sd.context.set(spec.key, want)
            let mut note = spec.label + "：" + want
            for k, o in options {
              if o == want && k < spec.notes.length() {
                note = spec.notes[k]
              }
            }
            ctx.settings.val = { ..sd, notice: note }
            ctx.dirty.val = true
            return true
          }
        }
      }
      _ => ()
    }
  }
  false
}

/// Toggle a collaboration mode switch in the draft (saved with 设置).
fn desktop_settings_toggle_mode(ctx : DesktopCtx, key : String) -> Unit {
  let sd = ctx.settings.val
  if key == "multi_agent" {
    ctx.settings.val = {
      ..sd,
      multi_agent: !sd.multi_agent,
      notice: if sd.multi_agent { "已关闭多 Agent 协同" } else { "已开启多 Agent 协同（保存后生效）" },
    }
  } else if key == "auto_verify" {
    ctx.settings.val = {
      ..sd,
      auto_verify: !sd.auto_verify,
      notice: if sd.auto_verify { "已关闭自动验证" } else { "已开启自动验证（保存后生效）" },
    }
  } else if key == "debug_log" {
    ctx.settings.val = {
      ..sd,
      debug_log: !sd.debug_log,
      notice: if sd.debug_log {
        "已关闭调试日志（保存后生效）"
      } else {
        "已开启调试日志（保存后生效）"
      },
    }
  } else if desktop_settings_click_context(ctx, key) {
    // 会话分区：表驱动的开关 / 分段控件（settings_spec.mbt），命中即返回
  } else if key.has_prefix("integration_enabled:") {
    let id = key[20:].to_owned()
    let was_on = desktop_draft_integration_enabled(sd, id)
    sd.integration_enabled.set(id, !was_on)
    let name = @clients.integration_display_name(id)
    ctx.settings.val = {
      ..sd,
      notice: if was_on {
        "已关闭 \{name}"
      } else {
        "已开启 \{name}（保存后连接）"
      },
    }
  } else if key.has_prefix("integration_mirror:") {
    let id = key[19:].to_owned()
    let was_on = desktop_draft_integration_mirror(sd, id)
    sd.integration_mirror.set(id, !was_on)
    let name = @clients.integration_display_name(id)
    ctx.settings.val = {
      ..sd,
      notice: if was_on {
        "\{name}会话不再显示到会话列表"
      } else {
        "\{name}会话将显示到会话列表（保存后生效）"
      },
    }
  }
  desktop_repaint(ctx)
}

///|
/// Add the text in the “new model” field to the draft model list.
fn desktop_settings_add_model(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  let name = sd.new_model.trim().to_owned()
  if name == "" {
    ctx.settings.val = { ..sd, notice: "请输入模型 ID 再添加" }
    return
  }
  // JSON 条目（自定义端点/凭据）先校验合法性与必要字段
  if name.has_prefix("{") {
    let parsed : @json.Json = try @json.parse(name) catch {
      _ => @json.null
    }
    let mut ok = false
    match parsed {
      @json.Object(_) => ok = true
      _ => ()
    }
    if !ok {
      ctx.settings.val = { ..sd, notice: "JSON 格式无效，示例：{\"id\":\"kimi\",\"base_url\":\"https://…/v1\",\"api_key\":\"sk-…\"}" }
      desktop_repaint(ctx)
      return
    }
  }
  let models = desktop_clone_models(sd.models)
  // 显示名重复 → 自动追加 " #2" 后缀（JSON 条目同步改写其 name 字段）
  let new_display = desktop_model_display(name)
  let mut added = name
  let mut notice_text = "已添加模型 \{new_display}"
  let mut dup = false
  for m in models {
    if desktop_model_display(m) == new_display {
      dup = true
    }
  }
  if dup {
    let u = desktop_unique_display(models, new_display)
    added = if name.has_prefix("{") {
      desktop_json_set_name(name, u)
    } else {
      u
    }
    notice_text = "显示名重复，已自动命名为 \{u}"
  }
  models.push(added)
  ctx.settings.val = {
    ..sd,
    models,
    model: desktop_model_display(added),
    new_model: "",
    notice: notice_text,
  }
  desktop_repaint(ctx)
}

///|
/// Remove a model from the draft; keep at least one selectable model.
fn desktop_settings_remove_model(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  if idx < 0 || idx >= sd.models.length() {
    return
  }
  if sd.models.length() <= 1 {
    ctx.settings.val = { ..sd, notice: "至少保留一个模型" }
    return
  }
  let models : Array[String] = []
  for i, m in sd.models {
    if i != idx {
      models.push(m)
    }
  }
  let model = if sd.model == desktop_model_display(sd.models[idx]) {
    desktop_model_display(models[0])
  } else {
    sd.model
  }
  let scroll = sd.list_scroll.clamp(
    min=0,
    max=(models.length() - 6).clamp(min=0, max=10000),
  )
  ctx.settings.val = {
    ..sd,
    models,
    model,
    list_scroll: scroll,
    notice: "已移除模型",
  }
  desktop_repaint(ctx)
}

///|
/// Add the permission rule typed in the input field to the draft rules list.
fn desktop_settings_add_rule(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  let text = sd.permission_rule_input.trim().to_owned()
  if text == "" {
    ctx.settings.val = {
      ..sd,
      notice: "请输入权限规则再添加，例如：deny run_command rd /s",
    }
    desktop_repaint(ctx)
    return
  }
  match @mooncoder.parse_permission_rule(text) {
    None => {
      ctx.settings.val = {
        ..sd,
        notice: "规则格式无效（应为 allow|ask|deny <tool> <pattern>）",
      }
      desktop_repaint(ctx)
      return
    }
    Some(_) => ()
  }
  let rules = desktop_clone_models(sd.permission_rules)
  rules.push(text)
  ctx.settings.val = {
    ..sd,
    permission_rules: rules,
    permission_rule_input: "",
    field_caret: 0,
    field_anchor: 0,
    notice: "已添加权限规则（保存后生效）",
  }
  desktop_repaint(ctx)
}

///|
/// Remove one permission rule from the draft list.
fn desktop_settings_remove_rule(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  if idx < 0 || idx >= sd.permission_rules.length() {
    return
  }
  let rules : Array[String] = []
  for i, r in sd.permission_rules {
    if i != idx {
      rules.push(r)
    }
  }
  ctx.settings.val = {
    ..sd,
    permission_rules: rules,
    notice: "已删除权限规则（保存后生效）",
  }
  desktop_repaint(ctx)
}

///|
/// Select the model used by the draft configuration.
fn desktop_settings_select_model(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  if idx < 0 || idx >= sd.models.length() {
    return
  }
  ctx.settings.val = { ..sd, model: desktop_model_display(sd.models[idx]), notice: "" }
  desktop_repaint(ctx)
}

///|
/// 「获取可用模型」目标（按供应商卡片）：取该供应商组内当前选中的模型条目
/// （否则取组内第一条）的端点与 Key；纯 ID 条目回落全局配置，JSON 条目
/// api_key 为空表示免 token。
fn desktop_settings_fetch_target(
  ctx : DesktopCtx,
  provider : String,
) -> (String, String, String) {
  let sd = ctx.settings.val
  let target_provider = if provider == "" { "默认供应商" } else { provider }
  let mut base = ctx.ui.val.base_url
  let mut key = desktop_effective_key(ctx)
  let mut chosen = -1
  for i, m in sd.models {
    if desktop_model_provider(m) == target_provider {
      if chosen < 0 {
        chosen = i
      }
      if desktop_model_display(m) == sd.model {
        chosen = i
      }
    }
  }
  if chosen >= 0 {
    let m = sd.models[chosen]
    let b = desktop_model_field(m, "base_url")
    if b != "" {
      base = b
    }
    if m.has_prefix("{") {
      key = desktop_model_field(m, "api_key")
    }
  }
  (target_provider, base, key)
}

///|
/// 解析 OpenAI 兼容 `GET /models` 响应里的 `data[].id` / `data[].name`，按 id 去重。
fn desktop_settings_parse_models(text : String) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  let parsed : @json.Json = try @json.parse(text) catch { _ => @json.null }
  match parsed {
    @json.Object(map) =>
      match map.get("data") {
        Some(@json.Array(items)) =>
          for item in items {
            match item {
              @json.Object(m) => {
                let id = match m.get("id") {
                  Some(@json.String(s)) => s
                  _ => ""
                }
                let nm = match m.get("name") {
                  Some(@json.String(s)) => s
                  _ => ""
                }
                if id != "" {
                  let mut dup = false
                  for existing in out {
                    if existing.0 == id {
                      dup = true
                    }
                  }
                  if !dup {
                    out.push((id, if nm != "" { nm } else { id }))
                  }
                }
              }
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  out
}

///|
/// 从失败响应里提取可读错误信息（`{error:{message}}` 或原始文本片段）。
fn desktop_settings_api_error_text(text : String) -> String {
  let parsed : @json.Json = try @json.parse(text) catch { _ => @json.null }
  let mut msg = ""
  match parsed {
    @json.Object(map) =>
      match map.get("error") {
        Some(@json.Object(em)) =>
          match em.get("message") {
            Some(@json.String(s)) => msg = s
            _ => ()
          }
        Some(@json.String(s)) => msg = s
        _ => ()
      }
    _ => ()
  }
  if msg == "" {
    let t = text.trim().to_owned()
    msg = if t.length() > 160 {
      @mooncoder.js_substr(t, 0, 160) + "…"
    } else {
      t
    }
  }
  msg
}

///|
/// 删除某个供应商卡片（该 provider 组内全部模型）；至少保留一个模型。
fn desktop_settings_remove_provider(ctx : DesktopCtx, provider : String) -> Unit {
  let sd = ctx.settings.val
  let models : Array[String] = []
  let mut removed = 0
  for m in sd.models {
    if desktop_model_provider(m) == provider {
      removed += 1
    } else {
      models.push(m)
    }
  }
  if removed == 0 {
    return
  }
  if models.length() == 0 {
    ctx.settings.val = { ..sd, notice: "至少保留一个模型" }
    desktop_repaint(ctx)
    return
  }
  let mut model = sd.model
  let mut still = false
  for m in models {
    if desktop_model_display(m) == model {
      still = true
    }
  }
  if !still {
    model = desktop_model_display(models[0])
  }
  let close_fetch = sd.fetch_open && sd.fetch_provider == provider
  ctx.settings.val = {
    ..sd,
    models,
    model,
    fetch_open: if close_fetch { false } else { sd.fetch_open },
    fetch_loading: if close_fetch { false } else { sd.fetch_loading },
    fetch_ids: if close_fetch { [] } else { sd.fetch_ids },
    fetch_names: if close_fetch { [] } else { sd.fetch_names },
    fetch_checked: if close_fetch { [] } else { sd.fetch_checked },
    fetch_note: if close_fetch { "" } else { sd.fetch_note },
    notice: "已删除供应商「\{provider}」的 \{removed} 个模型",
  }
  desktop_repaint(ctx)
}

///|
/// 发起 `GET /models` 并进入加载态（卡片与编辑表单共用）。
fn desktop_settings_fetch_begin(
  ctx : DesktopCtx,
  provider : String,
  base : String,
  key : String,
) -> Unit {
  let sd = ctx.settings.val
  if sd.fetch_loading {
    return
  }
  let tg = match ctx.tg {
    Some(t) => t
    None => {
      ctx.settings.val = { ..sd, notice: "内部错误：任务组未就绪" }
      desktop_repaint(ctx)
      return
    }
  }
  ctx.settings.val = {
    ..sd,
    fetch_open: true,
    fetch_loading: true,
    fetch_provider: provider,
    fetch_base: base,
    fetch_key: key,
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
    notice: "正在从 \{base}/models 获取可用模型…",
  }
  desktop_repaint(ctx)
  tg.spawn_bg(() => {
    desktop_settings_fetch_run(ctx, provider, base, key)
  })
}

///|
/// 「获取可用模型」：异步请求指定供应商卡片的 `GET /models`，结果写入草稿供勾选。
fn desktop_settings_fetch_start(ctx : DesktopCtx, provider : String) -> Unit {
  let sd = ctx.settings.val
  if sd.fetch_loading {
    return
  }
  let (provider, base, key) = desktop_settings_fetch_target(ctx, provider)
  if base.trim() == "" {
    ctx.settings.val = {
      ..sd,
      notice: "供应商「\{provider}」没有 API 地址：请先编辑模型填写 base_url",
    }
    desktop_repaint(ctx)
    return
  }
  desktop_settings_fetch_begin(ctx, provider, base, key)
}

///|
/// 编辑/添加表单里的「获取可用模型」：用表单当前填写的端点 / Key / 名称请求。
fn desktop_settings_form_fetch_start(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  if sd.fetch_loading {
    return
  }
  let base0 = sd.edit_base.trim().to_owned()
  let base = if base0 != "" {
    base0
  } else if ctx.ui.val.base_url.trim() != "" {
    ctx.ui.val.base_url.trim().to_owned()
  } else {
    DEFAULT_BASE_URL
  }
  let key = sd.edit_key.trim().to_owned()
  let provider = if sd.edit_provider.trim() != "" {
    sd.edit_provider.trim().to_owned()
  } else {
    "当前提供商"
  }
  desktop_settings_fetch_begin(ctx, provider, base, key)
}

///|
/// 表单点选可用模型后的字段更新：返回 (edit_model, edit_name, form_auto_name)。
/// 显示名为空、仍是上次自动填入值或等于原模型 ID 时，跟随所选模型的显示名；
/// 用户手改过的显示名保持不变（之后换模型也不再覆盖）。
fn desktop_settings_form_pick_fields(
  edit_model : String,
  edit_name : String,
  form_auto_name : String,
  fetched_id : String,
  fetched_name : String,
) -> (String, String, String) {
  if edit_name.trim() == "" || edit_name == form_auto_name || edit_name == edit_model {
    let dname = if fetched_name != "" { fetched_name } else { fetched_id }
    (fetched_id, dname, dname)
  } else {
    (fetched_id, edit_name, "")
  }
}

///|
/// 在表单的可用模型列表里点选模型：填入模型 ID；显示名为空 / 仍是自动填入值时
/// 同步成接口返回的显示名（用户手动改过的显示名保持不变）。
fn desktop_settings_form_pick_model(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  if idx < 0 || idx >= sd.fetch_ids.length() {
    return
  }
  let id = sd.fetch_ids[idx]
  let fetched_name = if idx < sd.fetch_names.length() {
    sd.fetch_names[idx]
  } else {
    ""
  }
  let (new_model, new_name, new_auto) = desktop_settings_form_pick_fields(
    sd.edit_model,
    sd.edit_name,
    sd.form_auto_name,
    id,
    fetched_name,
  )
  ctx.settings.val = {
    ..sd,
    edit_model: new_model,
    edit_name: new_name,
    form_auto_name: new_auto,
    notice: "已选择模型 \{id}",
  }
  desktop_repaint(ctx)
}

///|
/// 后台执行模型列表请求；回到主线程后写回草稿并重绘。
async fn desktop_settings_fetch_run(
  ctx : DesktopCtx,
  provider : String,
  base : String,
  key : String,
) -> Unit {
  let mut url_base = base.trim().to_owned()
  while url_base.length() > 0 && url_base.has_suffix("/") {
    url_base = @mooncoder.js_substr(url_base, 0, url_base.length() - 1)
  }
  let result : Result[String, String] = try {
    let cfg = @mooncoder.Config::make(key, url_base, "")
    Ok(@mooncoder.native_http_get(cfg, "/models"))
  } catch {
    e => Err("网络错误: \{e}")
  }
  let current = ctx.settings.val
  // 面板已关闭或目标已切换：丢弃过期结果
  if !current.fetch_open || current.fetch_base != base ||
    current.fetch_provider != provider {
    return
  }
  match result {
    Err(e) => {
      ctx.settings.val = {
        ..current,
        fetch_loading: false,
        fetch_ids: [],
        fetch_names: [],
        fetch_checked: [],
        fetch_note: e,
        notice: "获取可用模型失败: " + @mooncoder.js_substr(e, 0, 120),
      }
      @mooncoder.log_append("获取可用模型失败 (\{provider}): \{e}")
      desktop_repaint(ctx)
    }
    Ok(text) => {
      let rows = desktop_settings_parse_models(text)
      if rows.length() == 0 {
        let err = desktop_settings_api_error_text(text)
        let note = if err == "" { "接口未返回任何模型" } else { err }
        ctx.settings.val = {
          ..current,
          fetch_loading: false,
          fetch_ids: [],
          fetch_names: [],
          fetch_checked: [],
          fetch_note: note,
          notice: "获取可用模型失败: " + @mooncoder.js_substr(note, 0, 120),
        }
        @mooncoder.log_append("获取可用模型为空 (\{provider}): \{note}")
        desktop_repaint(ctx)
      } else {
        let ids : Array[String] = []
        let names : Array[String] = []
        let checked : Array[Bool] = []
        for r in rows {
          ids.push(r.0)
          names.push(r.1)
          checked.push(true)
        }
        ctx.settings.val = {
          ..current,
          fetch_loading: false,
          fetch_ids: ids,
          fetch_names: names,
          fetch_checked: checked,
          fetch_note: "",
          notice: "已获取 \{ids.length()} 个可用模型（\{provider}）",
        }
        @mooncoder.log_append("获取可用模型成功: \{provider} \{ids.length()} 个")
        desktop_repaint(ctx)
      }
    }
  }
}

///|
/// 勾选/取消勾选某条获取到的模型。
fn desktop_settings_fetch_toggle(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  if idx < 0 || idx >= sd.fetch_checked.length() {
    return
  }
  let checked : Array[Bool] = []
  for i, v in sd.fetch_checked {
    checked.push(if i == idx { !v } else { v })
  }
  ctx.settings.val = { ..sd, fetch_checked: checked, notice: "" }
  desktop_repaint(ctx)
}

///|
/// 把勾选的模型批量写入草稿：同一供应商/端点/Key，显示名自动去重。
fn desktop_settings_fetch_add(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  let models = desktop_clone_models(sd.models)
  let mut added = 0
  let mut skipped = 0
  let mut first_name = ""
  for i, id in sd.fetch_ids {
    let on = i < sd.fetch_checked.length() && sd.fetch_checked[i]
    if !on {
      continue
    }
    let mut exists = false
    for m in models {
      if desktop_model_field(m, "model") == id &&
        desktop_model_provider(m) == sd.fetch_provider {
        exists = true
      }
    }
    if exists {
      skipped += 1
      continue
    }
    let raw_name = if i < sd.fetch_names.length() && sd.fetch_names[i] != "" {
      sd.fetch_names[i]
    } else {
      id
    }
    let display = desktop_unique_display(models, raw_name)
    let entry = "{\"name\":" +
      @mooncoder.json_escape(display) +
      ",\"provider\":" +
      @mooncoder.json_escape(sd.fetch_provider) +
      ",\"model\":" +
      @mooncoder.json_escape(id) +
      ",\"base_url\":" +
      @mooncoder.json_escape(sd.fetch_base) +
      ",\"api_key\":" +
      @mooncoder.json_escape(sd.fetch_key) +
      "}"
    models.push(entry)
    if first_name == "" {
      first_name = display
    }
    added += 1
  }
  if added == 0 {
    ctx.settings.val = {
      ..sd,
      notice: if skipped > 0 {
        "所选模型都已存在（跳过 \{skipped} 个）"
      } else {
        "请先勾选要添加的模型"
      },
    }
    desktop_repaint(ctx)
    return
  }
  ctx.settings.val = {
    ..sd,
    models,
    model: if first_name != "" { first_name } else { sd.model },
    fetch_open: false,
    fetch_loading: false,
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
    notice: "已添加 \{added} 个模型" +
      (if skipped > 0 { "，跳过 \{skipped} 个已存在条目" } else { "" }),
  }
  desktop_repaint(ctx)
}

///|
/// 关闭「获取可用模型」结果面板。
fn desktop_settings_fetch_close(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  ctx.settings.val = {
    ..sd,
    fetch_open: false,
    fetch_loading: false,
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
    notice: "",
  }
  desktop_repaint(ctx)
}

///|
/// Apply a theme as a live preview while the settings dialog is open.
fn desktop_settings_select_theme(ctx : DesktopCtx, idx : Int) -> Unit {
  let sd = ctx.settings.val
  let themes = desktop_themes()
  if idx < 0 || idx >= themes.length() {
    return
  }
  let name = themes[idx].name
  ctx.settings.val = { ..sd, theme: name, notice: "" }
  ctx.state.val = { ..ctx.state.val, theme: desktop_theme_by_name(name) }
  desktop_repaint(ctx)
}

///|
/// Current editable value of a settings field ("" for unknown ids).
fn desktop_settings_field_value(sd : SettingsDraft, fidx : Int) -> String {
  match fidx {
    0 => sd.base_url
    1 => sd.api_key
    2 => sd.new_model
    3 => sd.workdir
    4 => sd.permission_rule_input
    10 => sd.edit_name
    11 => sd.edit_model
    12 => sd.edit_base
    13 => sd.edit_key
    14 => sd.edit_provider
    _ =>
      match desktop_integration_field_target(fidx) {
        Some((id, key, _)) => desktop_draft_integration_value(sd, id, key)
        None => ""
      }
  }
}

///|
/// Return a copy of the draft with one field replaced.
fn desktop_settings_with_field(
  sd : SettingsDraft,
  fidx : Int,
  value : String,
) -> SettingsDraft {
  match fidx {
    0 => { ..sd, base_url: value, notice: "" }
    1 => { ..sd, api_key: value, notice: "" }
    2 => { ..sd, new_model: value, notice: "" }
    3 => { ..sd, workdir: value, notice: "" }
    4 => { ..sd, permission_rule_input: value, notice: "" }
    10 => { ..sd, edit_name: value, form_auto_name: "", notice: "" }
    11 => { ..sd, edit_model: value, notice: "" }
    12 =>
      {
        ..sd,
        edit_base: value,
        fetch_open: false,
        fetch_loading: false,
        fetch_ids: [],
        fetch_names: [],
        fetch_checked: [],
        fetch_note: "",
        notice: "",
      }
    13 =>
      {
        ..sd,
        edit_key: value,
        fetch_open: false,
        fetch_loading: false,
        fetch_ids: [],
        fetch_names: [],
        fetch_checked: [],
        fetch_note: "",
        notice: "",
      }
    14 =>
      {
        ..sd,
        edit_provider: value,
        fetch_open: false,
        fetch_loading: false,
        fetch_ids: [],
        fetch_names: [],
        fetch_checked: [],
        fetch_note: "",
        notice: "",
      }
    _ =>
      match desktop_integration_field_target(fidx) {
        Some((id, key, _)) => {
          sd.integration_values.set(id + "/" + key, value)
          { ..sd, notice: "" }
        }
        None => sd
      }
  }
}

///|
/// Sorted selection range inside the focused settings field.
fn desktop_settings_sel_range(sd : SettingsDraft) -> (Int, Int) {
  let text = desktop_settings_field_value(sd, sd.field)
  let a = desktop_clamp_index(text, sd.field_anchor)
  let b = desktop_clamp_index(text, sd.field_caret)
  if a <= b {
    (a, b)
  } else {
    (b, a)
  }
}

///|
/// Focus a settings field and place its caret at `caret` (code units).
fn desktop_settings_focus(ctx : DesktopCtx, fidx : Int, caret : Int) -> Unit {
  let sd = ctx.settings.val
  let text = desktop_settings_field_value(sd, fidx)
  let pos = desktop_clamp_index(text, caret)
  ctx.settings.val = { ..sd, field: fidx, field_caret: pos, field_anchor: pos }
  ctx.dirty.val = true
}

///|
/// Insert typed text at the focused settings field caret.
fn desktop_settings_append(ctx : DesktopCtx, text : String) -> Unit {
  let sd = ctx.settings.val
  if text == "" || text == "\r" || sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  let (a, b) = desktop_settings_sel_range(sd)
  let next = desktop_splice_text(value, a, b, text)
  let caret = a + text.length()
  ctx.settings.val = {
    ..desktop_settings_with_field(sd, sd.field, next),
    field_caret: caret,
    field_anchor: caret,
  }
  desktop_repaint(ctx)
}

///|
/// Backspace in the focused settings field.
fn desktop_settings_backspace(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  if sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  let (a, b) = desktop_settings_sel_range(sd)
  if a != b {
    let next = desktop_splice_text(value, a, b, "")
    ctx.settings.val = {
      ..desktop_settings_with_field(sd, sd.field, next),
      field_caret: a,
      field_anchor: a,
    }
  } else if a > 0 {
    let next = desktop_splice_text(value, a - 1, a, "")
    ctx.settings.val = {
      ..desktop_settings_with_field(sd, sd.field, next),
      field_caret: a - 1,
      field_anchor: a - 1,
    }
  }
  desktop_repaint(ctx)
}

///|
/// Delete key in the focused settings field.
fn desktop_settings_delete(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  if sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  let (a, b) = desktop_settings_sel_range(sd)
  if a != b {
    let next = desktop_splice_text(value, a, b, "")
    ctx.settings.val = {
      ..desktop_settings_with_field(sd, sd.field, next),
      field_caret: a,
      field_anchor: a,
    }
  } else if b < value.length() {
    let next = desktop_splice_text(value, b, b + 1, "")
    ctx.settings.val = {
      ..desktop_settings_with_field(sd, sd.field, next),
      field_caret: b,
      field_anchor: b,
    }
  }
  desktop_repaint(ctx)
}

///|
/// Left/right caret movement inside the focused settings field.
fn desktop_settings_move(ctx : DesktopCtx, delta : Int, selecting : Bool) -> Unit {
  let sd = ctx.settings.val
  if sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  let (a, b) = desktop_settings_sel_range(sd)
  let mut caret = desktop_clamp_index(value, sd.field_caret)
  if !selecting && a != b {
    caret = if delta < 0 { a } else { b }
    ctx.settings.val = { ..sd, field_caret: caret, field_anchor: caret }
    ctx.dirty.val = true
    return
  }
  caret = desktop_clamp_index(value, caret + delta)
  let anchor = if selecting { sd.field_anchor } else { caret }
  ctx.settings.val = { ..sd, field_caret: caret, field_anchor: anchor }
  ctx.dirty.val = true
}

///|
/// Home / End inside the focused settings field.
fn desktop_settings_home_end(ctx : DesktopCtx, end : Bool, selecting : Bool) -> Unit {
  let sd = ctx.settings.val
  if sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  let caret = if end { value.length() } else { 0 }
  let anchor = if selecting { sd.field_anchor } else { caret }
  ctx.settings.val = { ..sd, field_caret: caret, field_anchor: anchor }
  ctx.dirty.val = true
}

///|
/// Ctrl+A inside the focused settings field.
fn desktop_settings_select_all(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  if sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  ctx.settings.val = { ..sd, field_anchor: 0, field_caret: value.length() }
  ctx.dirty.val = true
}

///|
/// Ctrl+C inside the focused settings field.
fn desktop_settings_copy(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  if sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  let (a, b) = desktop_settings_sel_range(sd)
  let text = if a != b {
    @mooncoder.js_substr(value, a, b - a)
  } else {
    value // 无选区时复制整个字段
  }
  if text != "" {
    let _ = ctx.host.write_clipboard(text)
  }
}

///|
/// Ctrl+X inside the focused settings field.
fn desktop_settings_cut(ctx : DesktopCtx) -> Unit {
  let sd = ctx.settings.val
  if sd.field < 0 {
    return
  }
  let value = desktop_settings_field_value(sd, sd.field)
  let (a, b) = desktop_settings_sel_range(sd)
  if a != b {
    let text = @mooncoder.js_substr(value, a, b - a)
    match ctx.host.write_clipboard(text) {
      Ok(_) => {
        let next = desktop_splice_text(value, a, b, "")
        ctx.settings.val = {
          ..desktop_settings_with_field(sd, sd.field, next),
          field_caret: a,
          field_anchor: a,
        }
        desktop_repaint(ctx)
      }
      Err(_) => ()
    }
  }
}

///|
/// Ctrl+V: paste clipboard text into the focused settings field at the caret.
fn desktop_settings_paste(ctx : DesktopCtx) -> Unit {
  match ctx.host.read_clipboard() {
    Ok(text) =>
      if text != "" {
        desktop_settings_append(ctx, text)
      }
    Err(_) => ()
  }
}

///|
/// 确认删除生成中的会话：立即移除会话；流式任务在下个检查点发现
/// 发起会话已不存在（origin_alive 失败）→ 安全退出（写入自然丢弃）。
fn desktop_confirm_delete_generating(ctx : DesktopCtx) -> Unit {
  let idx = ctx.delete_gen_pending.val
  ctx.delete_gen_pending.val = -1
  let st0 = ctx.state.val
  if idx < 0 || idx >= st0.sessions.length() {
    return
  }
  // 级联删除子智能体会话。
  let doomed : Array[Int] = [st0.sessions[idx].id]
  let mut grew = true
  while grew {
    grew = false
    for s in st0.sessions {
      if doomed.contains(s.parent) && !doomed.contains(s.id) {
        doomed.push(s.id)
        grew = true
      }
    }
  }
  // 被删掉的会话不再需要排队消息 / 折叠状态。
  for did in doomed {
    desktop_queue_forget(ctx, did)
    ctx.sidebar_collapsed.val.remove(did)
  }
  let active_id = st0.sessions[st0.active_session].id
  let kept : Array[Session] = []
  for _, s in st0.sessions {
    if !doomed.contains(s.id) {
      kept.push(s)
    }
  }
  if kept.length() == 0 {
    kept.push(desktop_session_new("新会话", 0, "", ctx.workspace_path.val))
  }
  let mut new_active = -1
  for i, s in kept {
    if s.id == active_id {
      new_active = i
    }
  }
  if new_active < 0 {
    new_active = if idx < kept.length() { idx } else { kept.length() - 1 }
  }
  if new_active < 0 {
    new_active = 0
  }
  ctx.state.val = {
    ..st0,
    msgs: kept[new_active].msgs,
    sessions: kept,
    active_session: new_active,
    busy: false,
    scroll: 0,
    sidebar_search_focus: false,
    sel_msg_a: -1,
    sel_msg_b: -1,
  }
  ctx.scroll_total_cache.val = 0
  ctx.wrap_cache.val.clear()
  desktop_persist_sessions(ctx)
  desktop_sys_msg(ctx, "生成任务已停止，会话已删除。")
  desktop_repaint(ctx)
}

///|
/// Mouse click routing while the settings dialog is open.
/// 优先级：编辑表单按钮/输入框 > 卡片按钮 > 导航 > 遮罩。
fn desktop_handle_settings_click(
  ctx : DesktopCtx,
  position : @primitives.Point,
) -> Unit {
  let l = ctx.layout.val
  // 0. 分区导航（低项：切换分区前若有打开的编辑表单，先自动保存再切换）
  for _, (idx, r) in l.settings_nav_rects {
    if pt_in(r, position) {
      if idx != ctx.settings.val.section || ctx.settings.val.edit_idx >= 0 || ctx.settings.val.form_new {
        // 自动保存未落盘的编辑表单（校验失败则停留在当前分区，不静默丢弃）
        if ctx.settings.val.edit_idx >= 0 || ctx.settings.val.form_new {
          if !desktop_settings_save_edit(ctx) {
            desktop_update_cursor(ctx)
            return
          }
        }
        ctx.settings.val = {
          ..ctx.settings.val,
          section: idx,
          edit_idx: -1,
          form_new: false,
          form_auto_name: "",
          field: -1,
          fetch_open: false,
          fetch_loading: false,
          fetch_ids: [],
          fetch_names: [],
          fetch_checked: [],
          fetch_note: "",
          notice: "",
        }
        // 切分区回到顶部：不同分区高度差很大，留着旧偏移会直接滚过头
        ctx.settings_scroll.val = 0.0
        ctx.dirty.val = true
      }
      desktop_update_cursor(ctx)
      return
    }
  }
  // 1. 添加 / 编辑表单（打开时吞掉内容区点击）
  if ctx.settings.val.edit_idx >= 0 || ctx.settings.val.form_new {
    if pt_in(l.settings_edit_save_rect, position) {
      let _ = desktop_settings_save_edit(ctx)
      return
    }
    if pt_in(l.settings_edit_cancel_rect, position) {
      let sd = ctx.settings.val
      ctx.settings.val = {
        ..sd,
        edit_idx: -1,
        form_new: false,
        form_auto_name: "",
        field: -1,
        fetch_open: false,
        fetch_loading: false,
        fetch_ids: [],
        fetch_names: [],
        fetch_checked: [],
        fetch_note: "",
        notice: "",
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 底栏按钮在表单模式下也要可用：保存会先提交表单，再关闭并持久化。
    if pt_in(l.settings_form_fetch_rect, position) {
      desktop_settings_form_fetch_start(ctx)
      return
    }
    for _, (i, r) in l.settings_fetch_item_rects {
      if pt_in(r, position) {
        desktop_settings_form_pick_model(ctx, i)
        return
      }
    }
    if pt_in(l.settings_fetch_close_rect, position) {
      desktop_settings_fetch_close(ctx)
      return
    }
    if pt_in(l.settings_save_rect, position) {
      desktop_close_settings(ctx, true)
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.settings_cancel_rect, position) {
      desktop_close_settings(ctx, false)
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.settings_close_rect, position) {
      desktop_close_settings(ctx, false)
      desktop_update_cursor(ctx)
      return
    }
    for _, (pidx, r) in l.settings_preset_rects {
      if pt_in(r, position) {
        desktop_settings_apply_preset(ctx, pidx)
        return
      }
    }
    for _, (fidx, r) in l.settings_field_rects {
      if fidx >= 10 && pt_in(r, position) {
        let text = desktop_settings_field_value(ctx.settings.val, fidx)
        let caret = desktop_measured_index_at_x(text, position.x() - (r.left() + 10.0), SMALL_SIZE)
        desktop_settings_focus(ctx, fidx, caret)
        // 拖选起点：编辑表单字段与通用分区一致，按住拖动扩展选区
        ctx.settings_drag.val = true
        ctx.settings.val = { ..ctx.settings.val, notice: "" }
        desktop_update_cursor(ctx)
        return
      }
    }
    // 表单区域外的点击吞掉（模态编辑）
    ctx.dirty.val = true
    return
  }
  if pt_in(l.settings_close_rect, position) || pt_in(l.settings_cancel_rect, position) {
    desktop_close_settings(ctx, false)
    return
  }
  if pt_in(l.settings_save_rect, position) {
    desktop_close_settings(ctx, true)
    return
  }
  if pt_in(l.settings_openfile_rect, position) {
    @mooncoder.js_shell_open(desktop_ui_config_path(ctx.exe_dir))
    return
  }
  // 正文滚动后，滚出可视区的控件不能再接收点击（命中区仍是原坐标）。
  // 头部、导航、底栏按钮都在上面处理完了，这里只剩正文内容。
  if !pt_in(l.settings_body_rect, position) {
    ctx.dirty.val = true
    return
  }
  for _, (idx, r) in l.settings_field_rects {
    if pt_in(r, position) {
      let text = desktop_settings_field_value(ctx.settings.val, idx)
      let caret = desktop_measured_index_at_x(text, position.x() - (r.left() + 10.0), SMALL_SIZE)
      desktop_settings_focus(ctx, idx, caret)
      // 拖选起点：按住拖动时以该锚点扩展选区
      ctx.settings_drag.val = true
      ctx.settings.val = { ..ctx.settings.val, notice: "" }
      desktop_update_cursor(ctx)
      return
    }
  }
  // 权限规则：删除 / 添加（在字段命中之后，避免输入框聚焦被吞）
  for _, (idx, r) in l.settings_rule_del_rects {
    if pt_in(r, position) {
      desktop_settings_remove_rule(ctx, idx)
      return
    }
  }
  if pt_in(l.settings_rule_add_rect, position) {
    desktop_settings_add_rule(ctx)
    return
  }
  for _, (idx, r) in l.settings_theme_rects {
    if pt_in(r, position) {
      desktop_settings_select_theme(ctx, idx)
      return
    }
  }
  // 2. 模型卡片按钮：编辑 / 删除
  for _, (idx, r) in l.settings_card_edit_rects {
    if pt_in(r, position) {
      desktop_settings_start_edit(ctx, idx)
      return
    }
  }
  for _, (idx, r) in l.settings_model_del_rects {
    if pt_in(r, position) {
      desktop_settings_remove_model(ctx, idx)
      return
    }
  }
  for _, (idx, r) in l.settings_model_rects {
    if pt_in(r, position) {
      desktop_settings_select_model(ctx, idx)
      return
    }
  }
  for _, (idx, r) in l.settings_fetch_item_rects {
    if pt_in(r, position) {
      desktop_settings_fetch_toggle(ctx, idx)
      return
    }
  }
  if pt_in(l.settings_fetch_all_rect, position) {
    desktop_settings_fetch_add(ctx)
    return
  }
  for _, (provider, r) in l.settings_fetch_rects {
    if pt_in(r, position) {
      desktop_settings_fetch_start(ctx, provider)
      return
    }
  }
  for _, (provider, r) in l.settings_provider_del_rects {
    if pt_in(r, position) {
      desktop_settings_remove_provider(ctx, provider)
      return
    }
  }
  if pt_in(l.settings_fetch_close_rect, position) {
    desktop_settings_fetch_close(ctx)
    return
  }
  if pt_in(l.settings_add_rect, position) {
    desktop_settings_start_add(ctx)
    return
  }
  // 3. 权限开关
  for _, (tool, r) in l.settings_toggle_rects {
    if pt_in(r, position) {
      desktop_settings_toggle_dangerous(ctx, tool)
      return
    }
  }
  // 4. 插件分区
  if pt_in(l.settings_plugin_reload_rect, position) {
    desktop_settings_reload_plugins(ctx)
    return
  }
  if pt_in(l.settings_plugin_open_rect, position) {
    desktop_settings_open_plugin_dir(ctx)
    return
  }
  if pt_in(l.settings_plugin_sample_rect, position) {
    desktop_settings_sample_plugin(ctx)
    return
  }
  for _, (idx, r) in l.settings_plugin_toggle_rects {
    if pt_in(r, position) {
      desktop_settings_toggle_plugin(ctx, idx)
      return
    }
  }
  // 4b. 搜索分区
  if pt_in(l.settings_search_reload_rect, position) {
    desktop_settings_reload_plugins(ctx)
    return
  }
  if pt_in(l.settings_search_plugins_rect, position) {
    let sd = ctx.settings.val
    ctx.settings.val = { ..sd, section: 3, notice: "" }
    ctx.settings_scroll.val = 0.0
    desktop_repaint(ctx)
    return
  }
  if pt_in(l.settings_search_sample_rect, position) {
    desktop_settings_sample_plugin(ctx)
    return
  }
  for _, (idx, r) in l.settings_search_toggle_rects {
    if pt_in(r, position) {
      desktop_settings_toggle_plugin(ctx, idx)
      return
    }
  }
  // 5. 协作 / 上下文开关（共用 mode_toggle_rects）
  for _, (key, r) in l.settings_mode_toggle_rects {
    if pt_in(r, position) {
      desktop_settings_toggle_mode(ctx, key)
      return
    }
  }
  // 5a. 上下文压缩步进器
  for _, (key, delta, r) in l.settings_context_step_rects {
    if pt_in(r, position) {
      desktop_settings_adjust_context(ctx, key, delta)
      return
    }
  }
  // 5b. 协作步进器：并行执行者数 / 修复轮数
  if pt_in(l.settings_exec_minus_rect, position) {
    let sd = ctx.settings.val
    if sd.executors > 1 {
      ctx.settings.val = { ..sd, executors: sd.executors - 1, notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  if pt_in(l.settings_exec_plus_rect, position) {
    let sd = ctx.settings.val
    if sd.executors < 8 {
      ctx.settings.val = { ..sd, executors: sd.executors + 1, notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  if pt_in(l.settings_rounds_minus_rect, position) {
    let sd = ctx.settings.val
    if sd.max_fix_rounds > 0 {
      ctx.settings.val = { ..sd, max_fix_rounds: sd.max_fix_rounds - 1, notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  if pt_in(l.settings_rounds_plus_rect, position) {
    let sd = ctx.settings.val
    if sd.max_fix_rounds < 5 {
      ctx.settings.val = { ..sd, max_fix_rounds: sd.max_fix_rounds + 1, notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  if pt_in(l.settings_planner_minus_rect, position) {
    let sd = ctx.settings.val
    // 0 = 不限制（∞）
    if sd.planner_tool_rounds > 0 {
      ctx.settings.val = { ..sd, planner_tool_rounds: sd.planner_tool_rounds - 1, notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  if pt_in(l.settings_planner_plus_rect, position) {
    let sd = ctx.settings.val
    if sd.planner_tool_rounds < 64 {
      ctx.settings.val = { ..sd, planner_tool_rounds: sd.planner_tool_rounds + 1, notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  if pt_in(l.settings_tool_minus_rect, position) {
    let sd = ctx.settings.val
    // 步进 4；0 = 不限制（∞）
    if sd.tool_rounds > 0 {
      ctx.settings.val = { ..sd, tool_rounds: (sd.tool_rounds - 4).clamp(min=0, max=200), notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  if pt_in(l.settings_tool_plus_rect, position) {
    let sd = ctx.settings.val
    if sd.tool_rounds < 200 {
      ctx.settings.val = { ..sd, tool_rounds: sd.tool_rounds + 4, notice: "" }
      ctx.dirty.val = true
    }
    desktop_update_cursor(ctx)
    return
  }
  // Modal: clicks inside/outside the panel are swallowed.
  ctx.dirty.val = true
}

///|
/// Wheel scrolling inside the settings dialog：插件分区优先独立列表滚动，其余走正文滚动。
fn desktop_settings_wheel(ctx : DesktopCtx, notches : Int) -> Bool {
  if !ctx.settings_open.val || notches == 0 {
    return false
  }
  let sd = ctx.settings.val
  let (p, _) = ctx.hover_pos.val
  // 1. 插件列表独立偏移优先（表单打开时让位给正文）；模型分区改为卡片随正文整体滚动。
  if sd.edit_idx < 0 && !sd.form_new && sd.section == 3 {
    let count = ctx.plugins.val.length()
    let list_rect = ctx.layout.val.settings_list_rect
    if count > 6 && pt_in(list_rect, p) {
      let max_scroll = (count - 6).clamp(min=0, max=10000)
      let next = (sd.list_scroll - notches).clamp(min=0, max=max_scroll)
      if next != sd.list_scroll {
        ctx.settings.val = { ..sd, list_scroll: next }
        ctx.dirty.val = true
      }
      return true
    }
  }
  // 2. 正文整体滚动（指针在正文可视区内）。滚不动的分区也吃掉滚轮，
  //    否则会漏到外面的对话区，用户看到的是「设置挡住了，对话却在滚」。
  let body = ctx.layout.val.settings_body_rect
  if !pt_in(body, p) {
    return false
  }
  let m = desktop_settings_metrics(ctx)
  if m.max_scroll <= 0.0 {
    return true
  }
  let next = (ctx.settings_scroll.val - notches.to_double() * SETTINGS_SCROLL_STEP)
    .clamp(min=0.0, max=m.max_scroll)
  if next != ctx.settings_scroll.val {
    ctx.settings_scroll.val = next
    ctx.dirty.val = true
  }
  true
}
