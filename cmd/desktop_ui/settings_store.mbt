// UI 设置与持久化：UiPrefs / SettingsDraft / 集成配置 / mooncoder-ui.json 读写（从 main.mbt 拆出）。
///|
struct UiPrefs {
  theme : String
  base_url : String
  model : String
  api_key : String
  models : Array[String]
  workdir : String
  dangerous : Array[String] // 需要确认的危险工具名单（permissions.dangerous）
  permission_rules : Array[String] // 权限规则（permissions.rules）
  multi_agent : Bool // 多 Agent 协同（规划→执行→验证→审查）
  auto_verify : Bool // 协同流程中自动运行项目构建/测试
  executors : Int // 执行者数量上限（1-8，默认 CPU 逻辑核数；实际人数由任务数决定）
  max_fix_rounds : Int // 验证失败后的自动修复轮数
  planner_tool_rounds : Int // 规划阶段允许的工具调用轮次
  tool_rounds : Int // 单 Agent / 执行阶段单回合工具轮次上限
  plugin_disabled : Array[String] // 用户禁用的插件名
  // 外部平台集成（设置 → 集成）：按 provider id 存开关/镜像/字段值，
  // 新增集成无需再改 UiPrefs 结构。
  integration_enabled : Map[String, Bool] // id -> 是否启用
  integration_mirror : Map[String, Bool] // id -> 是否镜像到会话列表
  integration_values : Map[String, String] // "id/field" -> 配置值
  // 输入区权限：workspace = 仅允许在工作区内修改；full = 完全权限。
  permission_mode : String
  // 会话（上下文压缩）设置：表驱动（见 settings_spec.mbt）。
  // 键 -> 字符串值；新增一项只需在 desktop_context_specs() 里加一行。
  context : Map[String, String]
  // 调试日志开关（mooncoder-ui.json 顶层 debug_log，默认 false = 只记 INFO）。
  debug_log : Bool
}

///|
/// 面板高度：按内容自适应，窗口内留 40px 边距，最小 420。
fn desktop_settings_panel_height(state_h : Double, section_h : Double) -> Double {
  desktop_clamp(78.0 + section_h + 66.0, 420.0, state_h - 40.0)
}

///|
/// 正文最大滚动量：内容底（py+78+section_h）超出正文视口底（py+panel_h-66）
/// 的像素数。0 = 不需要滚动（默认窗口下各分区都放得下）。
fn desktop_settings_scroll_max(section_h : Double, panel_h : Double) -> Double {
  ((78.0 + section_h) - (panel_h - 66.0)).clamp(min=0.0, max=100000.0)
}

///|
/// 设置弹窗几何：面板尺寸 + 正文可视区 + 最大滚动量。
/// emit（绘制）、滚轮（滚动量）与 scene（裁剪链）共用这一份，避免三处各算
/// 一套导致「滚不到底 / 内容盖住底栏」。
priv struct SettingsMetrics {
  panel_w : Double
  panel_h : Double
  px : Double
  py : Double
  nav_w : Double
  body_top : Double
  body_bottom : Double
  max_scroll : Double
}

///|
/// 设置「模型」分区里按供应商聚合的模型下标（保持模型原有顺序）。
priv struct ProviderGroup {
  name : String
  indices : Array[Int]
}

///|
fn desktop_provider_groups(models : Array[String]) -> Array[ProviderGroup] {
  let groups : Array[ProviderGroup] = []
  for i, m in models {
    let p = desktop_model_provider(m)
    let mut found = false
    for g in groups {
      if g.name == p {
        g.indices.push(i)
        found = true
      }
    }
    if !found {
      groups.push(ProviderGroup::{ name: p, indices: [i] })
    }
  }
  groups
}

///|
/// 「获取可用模型」结果面板高度（与 emit 的绘制保持一致）。
fn desktop_settings_fetch_panel_height(rows_total : Int) -> Double {
  let rows_visible = rows_total.clamp(min=1, max=8)
  40.0 + rows_visible.to_double() * 32.0 + 44.0
}

///|
/// 供应商卡片高度：头部(34) + API 密钥行(30) + 模型列表头(32) + 模型行(50×N)
/// + 可选的内嵌获取结果面板 + 上下内边距(8+8)。
fn desktop_provider_card_height(
  model_count : Int,
  fetch_here : Bool,
  fetch_rows : Int,
) -> Double {
  let fetch_block = if fetch_here {
    12.0 + desktop_settings_fetch_panel_height(fetch_rows)
  } else {
    0.0
  }
  8.0 + 34.0 + 30.0 + 32.0 + model_count.to_double() * 50.0 + fetch_block + 8.0
}

///|
/// 设置「模型」分区正文总高度（顶部标题/按钮 36 + 各供应商卡片 + 底部提示 24）。
fn desktop_settings_models_height(
  models : Array[String],
  fetch_open : Bool,
  fetch_provider : String,
  fetch_rows : Int,
) -> Double {
  let groups = desktop_provider_groups(models)
  let mut h = 36.0
  if groups.length() == 0 {
    h += 44.0
  } else {
    for g in groups {
      let fetch_here = fetch_open && g.name == fetch_provider
      h += desktop_provider_card_height(
        g.indices.length(),
        fetch_here,
        if fetch_here { fetch_rows } else { 0 },
      ) + 10.0
    }
  }
  h + 24.0
}

///|
/// 编辑/添加表单高度（基础表单 + 可选的内嵌获取可用模型结果面板）。
fn desktop_settings_form_height(
  form_new : Bool,
  fetch_open : Bool,
  fetch_rows : Int,
) -> Double {
  let base = if form_new { 494.0 } else { 402.0 }
  let extra = if fetch_open {
    8.0 + desktop_settings_fetch_panel_height(fetch_rows)
  } else {
    0.0
  }
  base + extra
}

///|
/// 「搜索」分区里所有插件声明的搜索后端（插件下标, 后端定义），按发现顺序排列。
fn desktop_search_provider_rows(
  plugins : Array[@plugin.Plugin],
) -> Array[(Int, @mooncoder.SearchProviderDef)] {
  let rows : Array[(Int, @mooncoder.SearchProviderDef)] = []
  for pi, p in plugins {
    for sp in p.search_providers() {
      rows.push((pi, sp))
    }
  }
  rows
}

///|
/// 设置「搜索」分区正文高度（与 emit_settings 的 cy 累加保持一致）。
fn desktop_search_section_height(plugins : Array[@plugin.Plugin]) -> Double {
  let rows = desktop_search_provider_rows(plugins).length()
  let list_h = if rows == 0 { 62.0 } else { rows.to_double() * 52.0 }
  42.0 + 40.0 + 22.0 + 20.0 + 24.0 + 18.0 + 26.0 + 22.0 + list_h + 8.0 +
  20.0
}

///|
fn desktop_settings_metrics(ctx : DesktopCtx) -> SettingsMetrics {
  let state = ctx.state.val
  let sd = ctx.settings.val
  let panel_w = (state.width - 64.0).clamp(min=640.0, max=760.0)
  let nav_w = 170.0
  // --- DSH 风格：左侧分区导航 + 右侧内容区，高度按分区内容自适应 ---
  let themes0 = desktop_themes()
  let chip_w0 = 92.0
  let chip_gap0 = 8.0
  let cw0 = panel_w - nav_w - 48.0
  let per_row = ((cw0 + chip_gap0) / (chip_w0 + chip_gap0)).to_int().clamp(min=1, max=10)
  let theme_rows0 = (themes0.length() + per_row - 1) / per_row
  let form_open0 = sd.edit_idx >= 0 || sd.form_new
  let visible_plugins0 = ctx.plugins.val.length().clamp(min=1, max=6)
  let section_h = match sd.section {
    0 =>
      20.0 +
      theme_rows0.to_double() * 36.0 + 8.0 +
      (16.0 + 16.0 + 36.0 + 12.0) + // 工作目录
      (16.0 + 16.0 + 36.0 + 12.0) + // 全局端点
      (16.0 + 16.0 + 36.0 + 12.0) + // 全局 Key
      52.0 + // 调试日志开关
      26.0 // 危险操作说明
    1 =>
      if form_open0 {
        // 表单模式：列表让位给完整表单，避免列表 + 表单把底栏顶掉。
        desktop_settings_form_height(
          sd.form_new,
          sd.fetch_open,
          sd.fetch_ids.length(),
        )
      } else {
        desktop_settings_models_height(
          sd.models,
          sd.fetch_open,
          sd.fetch_provider,
          sd.fetch_ids.length(),
        )
      }
    3 => 30.0 + 42.0 + visible_plugins0.to_double() * 56.0 + 52.0
    4 => 368.0
    // 集成分区：按 provider 数量与字段数动态计算
    5 => desktop_integration_section_height(cw0)
    // 会话分区：高度同样由设置表推导（新增一项不再改这里）
    6 => desktop_context_section_height()
    // 搜索分区：内置链 + 插件搜索后端列表
    7 => desktop_search_section_height(ctx.plugins.val)
    _ => desktop_permission_section_height(sd.permission_rules.length())
  }
  let panel_h = desktop_settings_panel_height(state.height, section_h)
  let px = ((state.width - panel_w) * 0.5).clamp(min=0.0, max=100000.0)
  let py = ((state.height - panel_h) * 0.5).clamp(min=0.0, max=100000.0)
  // 正文可视区：头部 72 / 底栏 66 之内（底栏有分隔线，固定不随滚动移动）
  let body_top = py + 72.0
  let body_bottom = py + panel_h - 66.0
  let max_scroll = desktop_settings_scroll_max(section_h, panel_h)
  {
    panel_w,
    panel_h,
    px,
    py,
    nav_w,
    body_top,
    body_bottom,
    max_scroll,
  }
}

///|
/// 权限分区高度：危险开关两行 + 权限规则列表（空态占一行）+ 输入行 + 提示。
/// 与 emit 侧布局共用同一份公式，规则增删后正文滚动量会立即跟着变。
fn desktop_permission_section_height(rule_count : Int) -> Double {
  let rows = rule_count.clamp(min=1, max=10000)
  34.0 + 2.0 * 36.0 + 14.0 + 52.0 + rows.to_double() * 34.0 + 44.0 + 18.0 + 16.0
}

///|
fn desktop_settings_body_rect(m : SettingsMetrics) -> @primitives.Rect {
  desktop_rect(
    m.px + m.nav_w + 1.0,
    m.body_top,
    m.panel_w - m.nav_w - 2.0,
    (m.body_bottom - m.body_top).clamp(min=0.0, max=100000.0),
  )
}

///|
/// Editable copy of the UI preferences while the settings dialog is open.
priv struct SettingsDraft {
  theme : String
  base_url : String
  api_key : String
  model : String
  models : Array[String]
  new_model : String
  field : Int // -1 none / 0 base_url / 1 api_key / 2 new model / 3 workdir / 4 新权限规则 / 10..13 编辑表单
  field_caret : Int // 当前设置字段光标
  field_anchor : Int // 当前设置字段选择锚点
  list_scroll : Int
  notice : String
  section : Int // 0 通用 / 1 模型 / 2 权限
  workdir : String
  dangerous : Array[String]
  permission_rules : Array[String] // 权限规则草稿（permissions.rules）
  permission_rule_input : String // 权限分区「添加规则」输入框内容
  edit_idx : Int // -1 无 / >=0 正在编辑的模型条目下标
  form_new : Bool // true = 添加提供商表单，false = 编辑
  edit_provider : String
  edit_name : String
  edit_model : String
  edit_base : String
  edit_key : String
  form_auto_name : String // 由「获取可用模型」自动填入的显示名（用户手改后不再覆盖）
  multi_agent : Bool
  auto_verify : Bool
  executors : Int
  max_fix_rounds : Int
  planner_tool_rounds : Int
  tool_rounds : Int
  plugin_disabled : Array[String]
  integration_enabled : Map[String, Bool]
  integration_mirror : Map[String, Bool]
  integration_values : Map[String, String]
  context : Map[String, String] // 与 UiPrefs.context 同构（副本，取消不影响已保存值）
  debug_log : Bool // 调试日志开关草稿
  // 「获取可用模型」面板（只在设置草稿内有效，不落盘）
  fetch_open : Bool
  fetch_loading : Bool
  fetch_provider : String
  fetch_base : String
  fetch_key : String
  fetch_ids : Array[String]
  fetch_names : Array[String]
  fetch_checked : Array[Bool]
  fetch_note : String
}

///|
/// 旧版 integrations 段（feishu_* / weaver_* 平铺字段）迁移到通用 map，
/// 保证已有 mooncoder-ui.json 不丢配置。
fn desktop_load_legacy_integrations(
  prefs : UiPrefs,
  im : Map[String, @json.Json],
) -> Unit {
  let enabled = fn(id : String, key : String) {
    match im.get(key) {
      Some(@json.True) => prefs.integration_enabled.set(id, true)
      Some(@json.False) => prefs.integration_enabled.set(id, false)
      _ => ()
    }
  }
  let value = fn(id : String, field : String, key : String) {
    match im.get(key) {
      Some(@json.String(s)) => prefs.integration_values.set(id + "/" + field, s)
      _ => ()
    }
  }
  let mirror = fn(id : String, key : String) {
    match im.get(key) {
      Some(@json.True) => prefs.integration_mirror.set(id, true)
      Some(@json.False) => prefs.integration_mirror.set(id, false)
      _ => ()
    }
  }
  enabled("feishu", "feishu_enabled")
  value("feishu", "app_id", "feishu_app_id")
  value("feishu", "app_secret", "feishu_app_secret")
  mirror("feishu", "feishu_mirror")
  enabled("weaveroa", "weaver_enabled")
  value("weaveroa", "api_url", "weaver_api_url")
  value("weaveroa", "ws_url", "weaver_ws_url")
  value("weaveroa", "username", "weaver_username")
  value("weaveroa", "password", "weaver_password")
  value("weaveroa", "user_id", "weaver_user_id")
  // 旧的 weaver_corp_id 语义就是账号切换目标，先迁移再用新键覆盖
  value("weaveroa", "account_id", "weaver_corp_id")
  value("weaveroa", "account_id", "weaver_account_id")
  mirror("weaveroa", "weaver_mirror")
}

///|
fn desktop_clone_models(models : Array[String]) -> Array[String] {
  let out : Array[String] = []
  for m in models {
    out.push(m)
  }
  out
}

///|
fn desktop_clone_bool_map(m : Map[String, Bool]) -> Map[String, Bool] {
  let out : Map[String, Bool] = Map([])
  for k, v in m {
    out.set(k, v)
  }
  out
}

///|
fn desktop_clone_str_map(m : Map[String, String]) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  for k, v in m {
    out.set(k, v)
  }
  out
}

///|
/// 集成的默认镜像策略：新平台默认镜像到会话列表（与旧行为一致）。
fn desktop_integration_mirror_default() -> Bool {
  true
}

///|
fn desktop_ui_integration_enabled(ui : UiPrefs, id : String) -> Bool {
  match ui.integration_enabled.get(id) {
    Some(v) => v
    None => false
  }
}

///|
fn desktop_ui_integration_mirror(ui : UiPrefs, id : String) -> Bool {
  match ui.integration_mirror.get(id) {
    Some(v) => v
    None => desktop_integration_mirror_default()
  }
}

///|
fn desktop_ui_integration_value(ui : UiPrefs, id : String, key : String) -> String {
  match ui.integration_values.get(id + "/" + key) {
    Some(v) => v
    None => ""
  }
}

///|
/// 解密失败的凭据字段（`"feishu/app_secret"`）。DPAPI 密文与用户的 Windows
/// 主密钥绑定：换机器、换账户（或换完整性级别）后永远解不开，只能重填。
/// 记下来是为了在启动集成时给出一句能照着做的提示，而不是拿密文去请求接口。
let g_secret_broken : Ref[Map[String, Bool]] = Ref(Map([]))

///|
/// 集成凭据：与模型 key 共用 DPAPI 密封（`dpapi1:<hex>`）。读侧兼容历史明文。
/// 解密失败返回空串 —— 绝不能把密文当明文用（会被原样发到平台接口，
/// 表现为“连接中断”，排查时看不到真正原因）。
fn desktop_integration_secret_plain(
  id : String,
  key : String,
  v : String,
) -> String {
  if v == "" {
    return ""
  }
  if @mooncoder.secret_is_sealed(v) {
    let plain = @mooncoder.secret_unprotect(v)
    if plain != "" {
      return plain
    }
    // 换机器/换用户/数据损坏：保留密文（下次保存时原样写回，不丢原始数据），
    // 但本次运行时视该字段为空，并记录位置供启动时提示。
    let slot = id + "/" + key
    let first = g_secret_broken.val.get(slot) is None
    g_secret_broken.val.set(slot, true)
    if first {
      @mooncoder.log_append(
        "集成凭据无法解密：" + slot +
        "（DPAPI 密文属于其他电脑/账户），请在设置中重新输入后保存",
      )
    }
    ""
  } else {
    // 明文 = 用户重新输入过（或历史明文配置），清掉此前的失败标记。
    g_secret_broken.val.remove(id + "/" + key)
    v
  }
}

///|
/// 某个平台是否有解不开的凭据字段，返回逗号分隔的字段名（无 = 空串）。
fn desktop_integration_broken_fields(id : String) -> String {
  let sb = StringBuilder()
  let fields = match @clients.integration_provider(id) {
    Some(p) => p.fields
    None => []
  }
  for f in fields {
    if g_secret_broken.val.get(id + "/" + f.key) is Some(_) {
      if sb.to_string() != "" {
        sb.write_string(", ")
      }
      sb.write_string(f.key)
    }
  }
  sb.to_string()
}

///|
fn desktop_integration_secret_sealed(v : String) -> String {
  if v == "" || @mooncoder.secret_is_sealed(v) {
    return v
  }
  let enc = @mooncoder.secret_protect(v)
  if enc == "" {
    g_pref_secret_fallback.val = true
    v
  } else {
    enc
  }
}

///|
fn desktop_draft_integration_enabled(sd : SettingsDraft, id : String) -> Bool {
  match sd.integration_enabled.get(id) {
    Some(v) => v
    None => false
  }
}

///|
fn desktop_draft_integration_mirror(sd : SettingsDraft, id : String) -> Bool {
  match sd.integration_mirror.get(id) {
    Some(v) => v
    None => desktop_integration_mirror_default()
  }
}

///|
fn desktop_draft_integration_value(
  sd : SettingsDraft,
  id : String,
  key : String,
) -> String {
  match sd.integration_values.get(id + "/" + key) {
    Some(v) => v
    None => ""
  }
}

///|
/// 保存时统一 trim，避免前后空格进入凭据。
///
/// 凭据字段的「留空」= 不修改：把盘上原有密文原样写回（包括解不开的那种）。
/// 否则用户在密文解不开时随手点一次保存，密文就被空串覆盖 —— 原始数据丢了，
/// 设置面板的「无法解密，请重新输入」红字也会跟着消失，看起来像配置莫名丢失。
fn desktop_trim_integration_values(
  sd : SettingsDraft,
  prefs : UiPrefs,
) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  for p in @clients.integration_providers() {
    for f in p.fields {
      let slot = p.id + "/" + f.key
      let v = desktop_draft_integration_value(sd, p.id, f.key).trim().to_owned()
      if f.secret {
        let stored = desktop_ui_integration_value(prefs, p.id, f.key)
        if v == "" && @mooncoder.secret_is_sealed(stored) {
          out.set(slot, stored)
        } else if v == "" {
          out.set(slot, "")
        } else if @mooncoder.secret_is_sealed(v) {
          out.set(slot, v)
        } else {
          // 用户重新输入了明文：恢复成功（标记清掉），落盘前统一密封
          g_secret_broken.val.remove(slot)
          out.set(slot, desktop_integration_secret_sealed(v))
        }
      } else {
        out.set(slot, v)
      }
    }
  }
  out
}

///|
/// 某个平台当前的字段值集合（供 create() 使用）。
fn desktop_integration_values_for(
  ui : UiPrefs,
  id : String,
) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  match @clients.integration_provider(id) {
    Some(p) =>
      for f in p.fields {
        let raw = desktop_ui_integration_value(ui, id, f.key)
        out.set(
          f.key,
          if f.secret {
            // 盘上是密文，客户端要的是明文（解不开 → 空 = 视为未配置）
            desktop_integration_secret_plain(id, f.key, raw)
          } else {
            raw
          },
        )
      }
    None => ()
  }
  out
}

///|
/// 设置面板里的「可编辑值」：已密封的凭据读成空 —— 输入框里既不该出现
/// `dpapi1:` 密文，也不该把明文摊在屏幕上；留空 = 不修改。
fn desktop_editable_integration_values(prefs : UiPrefs) -> Map[String, String] {
  let out = desktop_clone_str_map(prefs.integration_values)
  for p in @clients.integration_providers() {
    for f in p.fields {
      if f.secret &&
        @mooncoder.secret_is_sealed(
          desktop_ui_integration_value(prefs, p.id, f.key),
        ) {
        out.set(p.id + "/" + f.key, "")
      }
    }
  }
  out
}

///|
/// 集成字段的全局索引（设置面板复用同一个 field 光标状态）。
/// 从 20 开始，按 provider 顺序连续分配。
fn desktop_integration_field_index(id : String, key : String) -> Int {
  let mut idx = 20
  for p in @clients.integration_providers() {
    for f in p.fields {
      if p.id == id && f.key == key {
        return idx
      }
      idx += 1
    }
  }
  -1
}

///|
/// 反查字段索引对应的 (provider id, 字段 key, 是否密钥)。
fn desktop_integration_field_target(fidx : Int) -> (String, String, Bool)? {
  let mut idx = 20
  for p in @clients.integration_providers() {
    for f in p.fields {
      if idx == fidx {
        return Some((p.id, f.key, f.secret))
      }
      idx += 1
    }
  }
  None
}

///|
/// 集成分区的动态高度：标题/开关/字段 + 说明 + 镜像行（按内容宽度自动换行）。
fn desktop_integration_section_height(content_w : Double) -> Double {
  let mut h = 0.0
  // 与 emit 侧一致：宽面板字段两列排布
  let cols = if content_w >= 520.0 { 2 } else { 1 }
  for p in @clients.integration_providers() {
    let rows = (p.fields.length() + cols - 1) / cols
    h += 30.0 + 48.0 + rows.to_double() * 54.0
  }
  // 底部说明 + 镜像开关行
  h += 38.0
  let mut rows = 1
  let mut x = 120.0
  for p in @clients.integration_providers() {
    let w = desktop_text_width(p.name, 10.0) + 34.0
    if x + w > content_w && x > 0.0 {
      rows += 1
      x = 0.0
    }
    x += w + 8.0
  }
  h + (rows - 1).to_double() * 28.0 + 34.0
}

///|
fn desktop_settings_draft(prefs : UiPrefs) -> SettingsDraft {
  SettingsDraft::{
    theme: prefs.theme,
    base_url: prefs.base_url,
    api_key: prefs.api_key,
    model: prefs.model,
    models: desktop_clone_models(prefs.models),
    new_model: "",
    field: -1,
    field_caret: 0,
    field_anchor: 0,
    list_scroll: 0,
    notice: "",
    section: 0,
    workdir: prefs.workdir,
    dangerous: desktop_clone_models(prefs.dangerous),
    permission_rules: desktop_clone_models(prefs.permission_rules),
    permission_rule_input: "",
    edit_idx: -1,
    form_new: false,
    edit_provider: "",
    edit_name: "",
    edit_model: "",
    edit_base: "",
    edit_key: "",
    form_auto_name: "",
    multi_agent: prefs.multi_agent,
    auto_verify: prefs.auto_verify,
    executors: prefs.executors,
    max_fix_rounds: prefs.max_fix_rounds,
    planner_tool_rounds: prefs.planner_tool_rounds,
    tool_rounds: prefs.tool_rounds,
    plugin_disabled: desktop_clone_models(prefs.plugin_disabled),
    integration_enabled: desktop_clone_bool_map(prefs.integration_enabled),
    integration_mirror: desktop_clone_bool_map(prefs.integration_mirror),
    integration_values: desktop_editable_integration_values(prefs),
    context: desktop_clone_str_map(prefs.context),
    debug_log: prefs.debug_log,
    fetch_open: false,
    fetch_loading: false,
    fetch_provider: "",
    fetch_base: "",
    fetch_key: "",
    fetch_ids: [],
    fetch_names: [],
    fetch_checked: [],
    fetch_note: "",
  }
}

///|
/// UI 配置读取路径：始终在 exe 旁（不再回退到某台机器上的固定绝对路径）。
fn desktop_ui_config_path(exe_dir : String) -> String {
  desktop_join_path(exe_dir, "mooncoder-ui.json")
}

///|
/// UI 配置写入路径：始终写 exe 旁（中文目录同样可写；首次运行即迁移到本目录）。
fn desktop_ui_config_write_path(exe_dir : String) -> String {
  desktop_join_path(exe_dir, "mooncoder-ui.json")
}

///|
/// Load prefs from `mooncoder-ui.json` and apply the persisted debug-log switch.
/// Every missing/malformed field falls back to defaults.
fn desktop_load_ui(exe_dir : String) -> UiPrefs {
  let prefs = desktop_load_ui_raw(exe_dir)
  @mooncoder.log_set_debug(prefs.debug_log)
  prefs
}

///|
/// Raw loader shared by `desktop_load_ui` (no global log switch side effect).
fn desktop_load_ui_raw(exe_dir : String) -> UiPrefs {
  let path = desktop_ui_config_path(exe_dir)
  // 并行执行者默认 = CPU 逻辑核数（1-8）
  let cpu_parts = desktop_tasks_scan_ints(@mooncoder.js_env_get("NUMBER_OF_PROCESSORS"))
  let ncpu = if cpu_parts.length() > 0 { cpu_parts[0] } else { 4 }
  let mut prefs = UiPrefs::{
    theme: "default",
    base_url: DEFAULT_BASE_URL,
    model: DEFAULT_MODEL,
    api_key: "",
    models: desktop_default_models(),
    workdir: "",
    dangerous: desktop_default_dangerous(),
    permission_rules: [],
    multi_agent: false,
    auto_verify: false,
    executors: ncpu.clamp(min=1, max=8),
    max_fix_rounds: 2,
    planner_tool_rounds: @mooncoder.DEFAULT_PLANNER_TOOL_ROUNDS,
    tool_rounds: @mooncoder.DEFAULT_MAX_TOOL_ROUNDS,
    plugin_disabled: [],
    integration_enabled: Map([]),
    integration_mirror: Map([]),
    integration_values: Map([]),
    permission_mode: "workspace",
    context: desktop_context_defaults(),
    debug_log: false,
  }
  let content = @mooncoder.js_read_file(path)
  if content.has_prefix("ERROR") ||
    !desktop_json_depth_ok(content, MAX_JSON_DEPTH) {
    return prefs
  }
  let parsed : @json.Json = try @json.parse(content) catch {
    _ => return prefs
  }
  match parsed {
    @json.Object(map) => {
      // 旧文件的明文 api_key 是否需要迁移（读入后立刻加密回写）
      let mut legacy_secret = false
      // 顶层标量 / 数组：表驱动（settings_spec.mbt 的 desktop_pref_specs）。
      // 新增一个字段只需在那张表里加一行，写盘 / 读盘共用同一张表。
      prefs = desktop_pref_apply_section(prefs, map, "")
      // 先应用调试日志开关，后面的 load 归一化等 debug 诊断才按新配置落盘。
      @mooncoder.log_set_debug(prefs.debug_log)
      // 旧文件兼容：schema_version <= 2 的 api_key 是明文。读入后立刻加密
      // 回写（见本函数末尾），用户不用重新输入密钥。
      if prefs.api_key == "" {
        match map.get("api_key") {
          Some(@json.String(sLegal)) if sLegal != "" => {
            prefs = { ..prefs, api_key: sLegal }
            legacy_secret = true
          }
          _ => ()
        }
      }
      // 权限：表驱动（dangerous 允许为空 = 全部免确认）
      match map.get("permissions") {
        Some(@json.Object(pm)) =>
          prefs = desktop_pref_apply_section(prefs, pm, "permissions")
        _ => ()
      }
      // 多 Agent 协同 / 自动验证：表驱动
      match map.get("collaboration") {
        Some(@json.Object(cm)) =>
          prefs = desktop_pref_apply_section(prefs, cm, "collaboration")
        _ => ()
      }
      // 插件启用覆盖（用户禁用名单）：表驱动
      match map.get("plugins") {
        Some(@json.Object(pm)) => prefs = desktop_pref_apply_section(prefs, pm, "plugins")
        _ => ()
      }
      // 外部平台集成（可插拔：旧格式兼容 + 新 clients 段）
      match map.get("integrations") {
        Some(@json.Object(im)) => {
          desktop_load_legacy_integrations(prefs, im)
          match im.get("clients") {
            Some(@json.Object(cm)) =>
              for spec in @clients.integration_providers() {
                match cm.get(spec.id) {
                  Some(@json.Object(entry)) => {
                    match entry.get("enabled") {
                      Some(@json.True) =>
                        prefs.integration_enabled.set(spec.id, true)
                      Some(@json.False) =>
                        prefs.integration_enabled.set(spec.id, false)
                      _ => ()
                    }
                    match entry.get("mirror") {
                      Some(@json.True) =>
                        prefs.integration_mirror.set(spec.id, true)
                      Some(@json.False) =>
                        prefs.integration_mirror.set(spec.id, false)
                      _ => ()
                    }
                    match entry.get("fields") {
                      Some(@json.Object(fm)) =>
                        for f in spec.fields {
                          match fm.get(f.key) {
                            Some(@json.String(s)) => {
                              // 原值原样保留（可能是 DPAPI 密文）：解不开也不能丢，
                              // 保存时要能原样写回，设置面板的红字提示也靠它。
                              prefs.integration_values.set(spec.id + "/" + f.key, s)
                              if f.secret {
                                // 只探测一次：解不开就在 g_secret_broken 留标记，
                                // 面板据此把标签标红（提示重新输入）。
                                let _ = desktop_integration_secret_plain(
                                  spec.id,
                                  f.key,
                                  s,
                                )
                              }
                            }
                            _ => ()
                          }
                        }
                      _ => ()
                    }
                  }
                  _ => ()
                }
              }
            _ => ()
          }
        }
        _ => ()
      }
      // 会话设置：表驱动解析（新增项只需改 desktop_context_specs）
      match map.get("context") {
        Some(@json.Object(cm)) =>
          prefs = { ..prefs, context: desktop_context_from_json(cm) }
        _ => ()
      }
      // 显示名归一化：同 model ID 多厂商条目各自 name 必须唯一——
      // 仅当与已见条目重名时自动追加 " #2" 后缀（选中条目不受牵连改名）
      let seen : Array[String] = []
      let fixed : Array[String] = []
      let mut model_key = prefs.model
      for m in prefs.models {
        let d = desktop_model_display(m)
        let mut dup = false
        for s in seen {
          if s == d {
            dup = true
          }
        }
        if dup {
          let u = desktop_unique_display(seen, d)
          let m2 = if m.has_prefix("{") {
            desktop_json_set_name(m, u)
          } else {
            u
          }
          if d == model_key {
            model_key = u
          }
          seen.push(u)
          fixed.push(m2)
        } else {
          seen.push(d)
          fixed.push(m)
        }
      }
      prefs = { ..prefs, models: fixed, model: model_key }
      @mooncoder.log_debug("load 归一化: model=\{prefs.model} entries=\{prefs.models.length()}")
      for m in prefs.models {
        let dm = desktop_model_display(m)
        @mooncoder.log_debug("  entry: \{dm}")
      }
      // make sure the persisted model is selectable in the dropdown
      let mut found = false
      for m in prefs.models {
        if desktop_model_display(m) == prefs.model {
          found = true
        }
      }
      if !found {
        prefs.models.push(prefs.model)
      }
      if legacy_secret {
        // 一次性迁移：立刻以 DPAPI 密文回写，下次启动文件里就没有明文了。
        desktop_save_ui(exe_dir, prefs)
        @mooncoder.log_append("ui.json: api_key 已从明文迁移为 DPAPI 加密")
      }
    }
    _ => ()
  }
  prefs
}

///|
///|
/// 整个 ui.json 的文本（不落盘）。`desktop_save_ui` 只负责原子写。
///
/// 单独抽出来是为了能在测试里直接 `@json.parse` 这份文本——审计 P2-5 引入
/// 表驱动后，这里一度把分区名拼成了 `,""permissions":{`（`json_escape` 自带
/// 引号），顶层首字段也漏了逗号，产出的是**非法 JSON**，而当时的往返测试自己
/// 拼了同样的串所以照样通过。序列化必须能被真实解析器验证。
fn desktop_ui_document(prefs : UiPrefs) -> String {
  let sb = StringBuilder()
  sb.write_string("{\"schema_version\":3")
  // 审计 P2：字段一律来自 settings_spec.mbt 的 desktop_pref_specs()。
  // 写与读共用同一张表 —— 新增设置只在表里加一行，两侧都不会漏。
  for section in desktop_pref_sections() {
    if section == "" {
      // 顶层字段紧跟在 schema_version 后面，首字段也要带逗号
      desktop_pref_write_section(sb, prefs, "", true)
    } else {
      sb.write_string(",")
      // json_escape 自带两侧引号，不能再手写一对
      sb.write_string(@mooncoder.json_escape(section))
      sb.write_string(":{")
      desktop_pref_write_section(sb, prefs, section, false)
      sb.write_string("}")
    }
  }
  // DPAPI 不可用（组策略禁掉）时的明文回落标记；正常路径不会出现这个键。
  if g_pref_secret_fallback.val {
    sb.write_string(",\"api_key_plain\":true")
  }
  // 外部平台集成：统一写 clients 段。旧的 feishu_* / weaver_* 平铺字段不再
  // 写出（读取侧仍兼容老文件），新增平台只认 clients。
  sb.write_string(",\"integrations\":{\"clients\":{")
  // 通用格式：新增平台自动落盘，无需再改这里。
  let mut first_provider = true
  for p in @clients.integration_providers() {
    if !first_provider {
      sb.write_string(",")
    }
    first_provider = false
    sb.write_string(@mooncoder.json_escape(p.id))
    sb.write_string(":{\"enabled\":")
    sb.write_string(
      if desktop_ui_integration_enabled(prefs, p.id) {
        "true"
      } else {
        "false"
      },
    )
    sb.write_string(",\"mirror\":")
    sb.write_string(
      if desktop_ui_integration_mirror(prefs, p.id) {
        "true"
      } else {
        "false"
      },
    )
    sb.write_string(",\"fields\":{")
    let mut first_field = true
    for f in p.fields {
      if !first_field {
        sb.write_string(",")
      }
      first_field = false
      sb.write_string(@mooncoder.json_escape(f.key))
      sb.write_string(":")
      let raw = desktop_ui_integration_value(prefs, p.id, f.key)
      sb.write_string(
        @mooncoder.json_escape(
          if f.secret {
            desktop_integration_secret_sealed(raw)
          } else {
            raw
          },
        ),
      )
    }
    sb.write_string("}}")
  }
  sb.write_string("}}")
  sb.write_string(",\"context\":{")
  sb.write_string(desktop_context_to_json(prefs.context))
  sb.write_string("}")
  sb.write_string("}")
  sb.to_string()
}

///|
fn desktop_save_ui(exe_dir : String, prefs : UiPrefs) -> Unit {
  let text = desktop_ui_document(prefs)
  // 原子写：含 API key，写中途崩溃不能留下半截配置（审计 P1-7）
  @mooncoder.js_write_file_atomic(desktop_ui_config_write_path(exe_dir), text)
}

