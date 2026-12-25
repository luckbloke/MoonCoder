// 应用状态与基础几何：ConfirmReq / AppState / UiLayout / DesktopCtx / GpuiLoop（从 main.mbt 拆出）。
///|
/// 待确认的危险操作：agent 任务在 `decision` 上等待，UI 线程写入结果。
priv struct ConfirmReq {
  name : String
  args : String
  decision : Ref[Int] // 0 等待 / 1 允许 / 2 总是允许 / 3 拒绝
}

///|
priv struct AppState {
  msgs : Array[ChatMsg]
  sessions : Array[Session]
  active_session : Int
  input : String
  busy : Bool
  busy_started : Double // GetTickCount64 ms when the current request started
  notice : String
  width : Double
  height : Double
  scale : Double
  scroll : Int // 行数向上回看的偏移（0 = 最新消息）
  theme : Theme
  input_focused : Bool
  input_caret : Int // 输入框光标（UTF-16 code unit）
  input_anchor : Int // 输入框选择锚点
  sel_msg_a : Int // 消息选择锚点（-1 = 无选择）
  sel_off_a : Int
  sel_msg_b : Int // 消息选择焦点
  sel_off_b : Int
  sidebar_query : String // 侧栏会话搜索
  sidebar_search_focus : Bool
  attachments : Array[String] // 附件路径列表（不读内容，发送时按类型处理）
  input_view_row : Int // 输入框可视窗口首行（容器封顶 6 行后跟随光标/滚轮）
  input_view_manual : Bool // 用户手动滚动过输入视口（暂停自动跟随）
  input_manual_caret : Int // 手动滚动时的光标位置（光标变化才恢复自动跟随）
}

///|
/// Hit-testable regions + scrollbar geometry produced by the last scene build.
priv struct UiLayout {
  input_rect : @primitives.Rect
  input_track_rect : @primitives.Rect // 输入框滚动条轨道
  input_thumb_rect : @primitives.Rect // 输入框滚动条 thumb
  input_line_rects : Array[(Int, String, @primitives.Rect)] // 每行文本命中区（起始偏移, 行文本, rect）
  msg_line_rects : Array[(Int, Int, Int, @primitives.Rect)] // 消息内容行（msg, start, end, rect）
  send_rect : @primitives.Rect
  msgs_rect : @primitives.Rect
  track_rect : @primitives.Rect
  thumb_rect : @primitives.Rect
  scrollable : Int // total_lines - visible_lines
  dropdown_items : Array[(Int, @primitives.Rect)]
  panel_rect : @primitives.Rect
  tb_sessions_rect : @primitives.Rect
  tb_workspace_rect : @primitives.Rect
  sidebar_rect : @primitives.Rect
  sidebar_items : Array[(Int, @primitives.Rect)]
  sidebar_del_rects : Array[(Int, @primitives.Rect)] // 侧栏会话 ✕ 删除命中区
  reasoning_headers : Array[(Int, @primitives.Rect)] // 思考过程折叠头（msg 索引）
  tool_headers : Array[(Int, @primitives.Rect)] // 工具调用折叠头（msg 索引）
  tool_entry_headers : Array[(Int, Int, @primitives.Rect)] // 单条工具结果折叠头（msg 索引, tool_log 索引）
  diff_headers : Array[(Int, Int, @primitives.Rect)] // 文件 diff 卡片头（msg 索引, diff 索引）
  att_rect : @primitives.Rect // 附件按钮（输入区左侧）
  inp_ws_rect : @primitives.Rect // 工作区下拉按钮（输入区）
  inp_model_rect : @primitives.Rect // 模型下拉按钮（输入区）
  inp_perm_rect : @primitives.Rect // 权限模式按钮（输入区）
  perm_panel_items : Array[(Int, @primitives.Rect)] // 权限模式候选（0 工作区 / 1 完全）
  perm_panel_rect : @primitives.Rect
  ws_panel_items : Array[(Int, @primitives.Rect)] // 子目录候选
  ws_panel_rect : @primitives.Rect
  model_panel_items : Array[(Int, @primitives.Rect)] // 输入区模型候选
  model_panel_rect : @primitives.Rect
  model_search_rect : @primitives.Rect // 模型下拉顶部搜索框
  confirm_allow_rect : @primitives.Rect // 危险操作确认对话框按钮
  confirm_always_rect : @primitives.Rect
  confirm_deny_rect : @primitives.Rect
  exit_stop_rect : @primitives.Rect // 退出确认：停止任务并退出
  exit_cancel_rect : @primitives.Rect // 退出确认：取消
  help_panel_rect : @primitives.Rect // 帮助弹窗面板
  help_close_rect : @primitives.Rect // 帮助弹窗关闭按钮
  quick_prompts : Array[(String, @primitives.Rect)] // 空状态快捷提示胶囊（文本, 命中区）
  welcome_actions : Array[(Int, @primitives.Rect)] // 空状态快捷键胶囊（0 设置 / 1 新建 / 2 复制）
  tb_settings_rect : @primitives.Rect // 工具栏设置按钮
  menu_rects : Array[(Int, @primitives.Rect)] // 顶部菜单命中区
  sidebar_new_rect : @primitives.Rect // 侧栏新建会话
  sidebar_refresh_rect : @primitives.Rect // 侧栏刷新会话
  sidebar_search_rect : @primitives.Rect // 侧栏搜索框
  sidebar_new_ws_rect : @primitives.Rect // 侧栏新建工作区
  sidebar_search_icon_rect : @primitives.Rect // 侧栏搜索图标（聚焦搜索框）
  sidebar_ws_toggle_rects : Array[(String, @primitives.Rect)] // 工作区分组折叠
  sidebar_ws_new_rects : Array[(String, @primitives.Rect)] // 工作区头「＋」新建会话（工作区路径, 命中区）
  sidebar_menu_rects : Array[(Int, @primitives.Rect)] // 侧栏菜单（0 插件 / 1 自动化任务 / 2 更多）
  sidebar_more_rects : Array[(Int, @primitives.Rect)] // 「更多」弹出项（0 浏览更多插件 / 1 创建你的插件）
  sidebar_list_rect : @primitives.Rect // 侧栏会话列表视口
  sidebar_track_rect : @primitives.Rect // 侧栏会话列表滚动条轨道
  sidebar_thumb_rect : @primitives.Rect // 侧栏会话列表滚动条 thumb
  sidebar_scrollable : Int // 侧栏可滚动条目数
  sidebar_toggle_rects : Array[(Int, @primitives.Rect)] // 子会话折叠/展开（父会话 id）
  workspace_refresh_rect : @primitives.Rect // 工作区刷新按钮
  workspace_pick_rect : @primitives.Rect // 工作区：选择目录按钮
  workspace_back_rect : @primitives.Rect // 工作区：返回上级目录
  workspace_root_rect : @primitives.Rect // 工作区：返回代理工作区根目录
  workspace_file_rects : Array[(String, @primitives.Rect)] // 工作区文件/文件夹点击
  workspace_panel_rect : @primitives.Rect // 工作区面板整体
  workspace_resize_rect : @primitives.Rect // 工作区左边界左右拖动调节宽度命中区
  workspace_content_rect : @primitives.Rect // 工作区标签栏下方内容区（滚轮）
  workspace_tab_rects : Array[(String, @primitives.Rect)] // 工作区标签页（key, 命中区）
  workspace_tab_close_rects : Array[(String, @primitives.Rect)] // 预览标签 ✕ 关闭按钮（key, 命中区）
  browser_url_rect : @primitives.Rect // 浏览器地址栏
  browser_back_rect : @primitives.Rect // 浏览器后退
  browser_forward_rect : @primitives.Rect // 浏览器前进
  browser_reload_rect : @primitives.Rect // 浏览器刷新
  browser_body_rect : @primitives.Rect // 浏览器正文区
  preview_body_rect : @primitives.Rect // 文件预览正文区
  queue_rect : @primitives.Rect // 待发送消息队列区域（输入框上方）
  queue_remove_rects : Array[(Int, @primitives.Rect)] // 队列卡片 ✕（队列内下标）
  queue_edit_rects : Array[(Int, @primitives.Rect)] // 队列卡片 ✎ 编辑
  queue_send_rects : Array[(Int, @primitives.Rect)] // 队列卡片 ➤ 立即发送
  model_manage_rect : @primitives.Rect // 模型下拉里的“管理模型…”
  settings_nav_rects : Array[(Int, @primitives.Rect)] // 分区导航
  settings_card_edit_rects : Array[(Int, @primitives.Rect)] // 模型卡片「编辑」
  settings_provider_del_rects : Array[(String, @primitives.Rect)] // 供应商卡片「删除」（按 provider 名删除整组）
  settings_toggle_rects : Array[(String, @primitives.Rect)] // 权限开关
  settings_rule_del_rects : Array[(Int, @primitives.Rect)] // 权限规则「删除」（规则下标, 命中区）
  settings_rule_add_rect : @primitives.Rect // 权限规则「添加规则」按钮
  settings_plugin_toggle_rects : Array[(Int, @primitives.Rect)] // 插件启用开关
  settings_plugin_reload_rect : @primitives.Rect // 插件：重新扫描
  settings_plugin_open_rect : @primitives.Rect // 插件：打开插件目录
  settings_plugin_sample_rect : @primitives.Rect // 插件：创建示例插件
  settings_search_reload_rect : @primitives.Rect // 搜索：重新扫描
  settings_search_plugins_rect : @primitives.Rect // 搜索：跳转「插件」分区
  settings_search_sample_rect : @primitives.Rect // 搜索：创建搜索示例
  settings_search_toggle_rects : Array[(Int, @primitives.Rect)] // 搜索：插件启用开关（插件下标）
  settings_mode_toggle_rects : Array[(String, @primitives.Rect)] // 协作模式开关
  settings_exec_minus_rect : @primitives.Rect // 并行执行者数 −
  settings_exec_plus_rect : @primitives.Rect // 并行执行者数 ＋
  settings_rounds_minus_rect : @primitives.Rect // 修复轮数 −
  settings_rounds_plus_rect : @primitives.Rect // 修复轮数 ＋
  settings_planner_minus_rect : @primitives.Rect // 规划工具轮次 −
  settings_planner_plus_rect : @primitives.Rect // 规划工具轮次 ＋
  settings_tool_minus_rect : @primitives.Rect // 工具轮次上限 −
  settings_tool_plus_rect : @primitives.Rect // 工具轮次上限 ＋
  settings_context_step_rects : Array[(String, Int, @primitives.Rect)] // 上下文压缩步进器（键, +1/-1, 命中区）
  settings_openfile_rect : @primitives.Rect // 打开配置文件
  settings_edit_save_rect : @primitives.Rect // 编辑表单保存
  settings_edit_cancel_rect : @primitives.Rect // 编辑表单取消
  att_remove_rects : Array[(Int, @primitives.Rect)] // 附件 chip ✕ 移除命中区
  delgen_stop_rect : @primitives.Rect // 删除生成中会话确认：停止并删除
  delgen_cancel_rect : @primitives.Rect // 删除生成中会话确认：取消
  settings_preset_rects : Array[(Int, @primitives.Rect)] // 添加表单的提供商预设
  settings_list_rect : @primitives.Rect // 模型卡片列表区域（滚轮）
  settings_body_rect : @primitives.Rect // 设置正文可视区（内部滚动 + 裁剪）
  settings_close_rect : @primitives.Rect
  settings_field_rects : Array[(Int, @primitives.Rect)] // 0 端点 / 1 key / 2 新模型
  settings_theme_rects : Array[(Int, @primitives.Rect)]
  settings_model_rects : Array[(Int, @primitives.Rect)]
  settings_model_del_rects : Array[(Int, @primitives.Rect)]
  settings_add_rect : @primitives.Rect
  settings_fetch_rects : Array[(String, @primitives.Rect)] // 各供应商卡片「获取可用模型」按钮（provider, 命中区）
  settings_form_fetch_rect : @primitives.Rect // 编辑/添加表单「获取可用模型」按钮
  settings_fetch_item_rects : Array[(Int, @primitives.Rect)] // 获取结果勾选行
  settings_fetch_all_rect : @primitives.Rect // 「添加所选」按钮
  settings_fetch_close_rect : @primitives.Rect // 关闭获取结果面板
  settings_save_rect : @primitives.Rect
  settings_cancel_rect : @primitives.Rect
  tasks_panel_rect : @primitives.Rect // 自动化任务弹窗面板
  tasks_panel_close_rect : @primitives.Rect // 弹窗右上角 ✕
  tasks_tab_rects : Array[(Int, @primitives.Rect)] // 状态页签
  tasks_search_rect : @primitives.Rect // 任务搜索框
  tasks_new_rect : @primitives.Rect // 顶部「＋ 新建」
  tasks_empty_new_rect : @primitives.Rect // 空状态「新建自动化任务」
  tasks_item_rects : Array[(Int, @primitives.Rect)] // 任务卡片（可见下标 → rect）
  tasks_del_rects : Array[(Int, @primitives.Rect)] // 任务 ✕ 删除
  tasks_toggle_rects : Array[(Int, @primitives.Rect)] // 暂停/开启
  tasks_cancel_rect : @primitives.Rect // 放弃
  tasks_create_rect : @primitives.Rect // 创建
  tasks_field_rects : Array[(Int, @primitives.Rect)] // 0 名称 / 1 内容 / 2 日期 / 3 时间
  tasks_loc_rect : @primitives.Rect // 执行位置
  tasks_ws_rect : @primitives.Rect // 关联工作区
  tasks_repeat_rect : @primitives.Rect // 重复
  tasks_tz_rect : @primitives.Rect // 时区行
  tasks_dd_item_rects : Array[(Int, @primitives.Rect)] // 任务下拉选项
  tasks_list_rect : @primitives.Rect // 任务列表滚轮区
}

///|
fn desktop_default_layout() -> UiLayout {
  UiLayout::{
    input_rect: desktop_rect(0.0, 0.0, 1.0, 1.0),
    input_track_rect: desktop_rect(0.0, 0.0, 1.0, 1.0),
    input_thumb_rect: desktop_rect(0.0, 0.0, 1.0, 1.0),
    input_line_rects: [],
    msg_line_rects: [],
    send_rect: desktop_rect(0.0, 0.0, 1.0, 1.0),
    msgs_rect: desktop_rect(0.0, 0.0, 1.0, 1.0),
    track_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    thumb_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    scrollable: 0,
    dropdown_items: [],
    panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tb_sessions_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tb_workspace_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_items: [],
    sidebar_del_rects: [],
    reasoning_headers: [],
    tool_headers: [],
    tool_entry_headers: [],
    diff_headers: [],
    att_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    inp_ws_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    inp_model_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    inp_perm_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    perm_panel_items: [],
    perm_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    ws_panel_items: [],
    ws_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    model_panel_items: [],
    model_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    model_search_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    confirm_allow_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    confirm_always_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    confirm_deny_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    exit_stop_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    exit_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    help_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    help_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    quick_prompts: [],
    welcome_actions: [],
    tb_settings_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    menu_rects: [],
    sidebar_new_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_refresh_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_search_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_new_ws_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_search_icon_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_ws_toggle_rects: [],
    sidebar_ws_new_rects: [],
    sidebar_menu_rects: [],
    sidebar_more_rects: [],
    sidebar_list_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_track_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_thumb_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_scrollable: 0,
    sidebar_toggle_rects: [],
    workspace_refresh_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    workspace_pick_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    workspace_back_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    workspace_root_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    workspace_file_rects: [],
    workspace_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    workspace_resize_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    workspace_content_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    workspace_tab_rects: [],
    workspace_tab_close_rects: [],
    browser_url_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    browser_back_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    browser_forward_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    browser_reload_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    browser_body_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    preview_body_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    queue_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    queue_remove_rects: [],
    queue_edit_rects: [],
    queue_send_rects: [],
    model_manage_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_nav_rects: [],
    settings_card_edit_rects: [],
    settings_provider_del_rects: [],
    settings_toggle_rects: [],
    settings_rule_del_rects: [],
    settings_rule_add_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_plugin_toggle_rects: [],
    settings_plugin_reload_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_plugin_open_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_plugin_sample_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_search_reload_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_search_plugins_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_search_sample_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_search_toggle_rects: [],
    settings_mode_toggle_rects: [],
    settings_exec_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_exec_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_rounds_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_rounds_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_planner_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_planner_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_tool_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_tool_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_context_step_rects: [],
    settings_openfile_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_edit_save_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_edit_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    att_remove_rects: [],
    delgen_stop_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    delgen_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_preset_rects: [],
    settings_list_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_body_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_field_rects: [],
    settings_theme_rects: [],
    settings_model_rects: [],
    settings_model_del_rects: [],
    settings_add_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_fetch_rects: [],
    settings_form_fetch_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_fetch_item_rects: [],
    settings_fetch_all_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_fetch_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_save_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    settings_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_panel_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_tab_rects: [],
    tasks_search_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_new_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_empty_new_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_item_rects: [],
    tasks_del_rects: [],
    tasks_toggle_rects: [],
    tasks_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_create_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_field_rects: [],
    tasks_loc_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_ws_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_repeat_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_tz_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    tasks_dd_item_rects: [],
    tasks_list_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
  }
}

///|
/// Shared UI/loop context, mutated only from the main thread
/// (all MoonBit code runs on the main thread under the external event loop).
priv struct DesktopCtx {
  host : &DesktopHost
  window : @platform.WindowId
  state : Ref[AppState]
  dirty : Ref[Bool]
  done : Ref[Bool]
  ui : Ref[UiPrefs]
  fallback_key : String // resolved from env/secrets when json api_key is empty
  exe_dir : String
  icon_done : Ref[Bool]
  layout : Ref[UiLayout]
  hover : Ref[Bool] // any interactive element hovered (visual highlight)
  hover_pos : Ref[(@primitives.Point, Bool)] // last pointer position + inside window
  dropdown_open : Ref[Bool]
  scroll_drag : Ref[Double?] // grab offset inside the thumb while dragging
  scroll_total_cache : Ref[Int] // 上次 clamp 时的转录总行数（新行增长时补偿回看偏移）
  input_scroll_grab : Ref[Double?] // 输入框滚动条 thumb 拖拽（grab 时 thumb 内 y 偏移比例）
  wrap_cache : Ref[Map[String, WrapEntry]]
  cursor_kind : Ref[Int] // 0 arrow, 1 hand, 2 text
  sidebar_open : Ref[Bool]
  workspace_open : Ref[Bool]
  workspace_w : Ref[Double] // 工作区面板宽度（可左右拖动调节，默认 WORKSPACE_W）
  workspace_resize_drag : Ref[Bool] // 正在拖动工作区左边界调节宽度
  workspace_files : Ref[Array[String]]
  workspace_tab : Ref[String] // 当前标签："files" / "browser" / "file:<abs>"
  workspace_preview_tabs : Ref[Array[WpTab]] // 已打开的文件预览标签
  browser : Ref[BrowserState] // 内置文本浏览器状态
  workspace_path : Ref[String] // 代理工作目录（真正影响 tool cwd / list_dir）
  workspace_browse_path : Ref[String] // 工作区面板浏览路径（只读浏览，不改变 cwd）
  workspace_dirs : Ref[Array[String]] // 输入区工作区下拉的子目录候选
  panel_open : Ref[Int] // 0 关 / 1 工作区子目录下拉 / 2 输入区模型下拉 / 3 权限模式下拉
  model_query : Ref[String] // 输入区模型下拉顶部搜索词（仅面板打开时有效）
  settings_open : Ref[Bool]
  settings : Ref[SettingsDraft]
  plugins : Ref[Array[@plugin.Plugin]] // 已发现插件（工作目录 + exe 目录）
  help_open : Ref[Bool] // 帮助模态弹窗
  tasks_open : Ref[Bool] // 自动化任务模态弹窗
  tasks : Ref[Array[AutomTask]] // 自动化任务列表（懒加载）
  tasks_loaded : Ref[Bool]
  tasks_draft : Ref[AutomDraft?] // 「手动创建」表单草稿（None = 未在创建）
  tasks_tab : Ref[Int] // 0 已开启 / 1 已暂停 / 2 已结束 / 3 全部
  tasks_query : Ref[String] // 任务搜索
  tasks_scroll : Ref[Int] // 任务列表滚动（跳过条目数）
  tasks_drag : Ref[Bool] // 任务字段拖选进行中
  tasks_notice : Ref[String] // 任务表单校验提示（创建/保存失败原因）
  tasks_dd : Ref[Int] // 任务表单下拉：-1 无 / 0 执行位置 / 1 工作区 / 2 重复 / 3 时区
  tasks_search_focus : Ref[Bool] // 任务搜索框聚焦
  tasks_last_check : Ref[Double] // 到期检查节流时间戳
  more_menu_open : Ref[Bool] // 侧栏「更多」弹出菜单
  last_timer_sec : Ref[Int] // last rendered busy-seconds value
  last_wake_ms : Ref[Double] // repaint wake throttle (ms)
  poll_count : Ref[Int] // poll invocations (loop-liveness diagnostics)
  pending_confirm : Ref[ConfirmReq?] // 进行中的危险操作确认（None = 无）
  confirm_lock : Ref[Bool] // 串行化确认弹窗：并行执行者不能互相覆盖 pending_confirm
  session_allow : Ref[Map[String, Bool]] // 本会话"总是允许"名单（仅内存）
  exit_confirm_open : Ref[Bool] // busy 中点 ✕ 的退出确认对话框
  resize_pending : Ref[Bool] // Resized 风暴节流：有待应用的新尺寸
  last_resize_ms : Ref[Double] // 最近一次 Resized 时间戳
  err_dumped : Ref[Bool] // present 失败时一次性导出诊断
  present_busy_seen : Ref[Int] // 距上次打日志累计的 present busy 次数
  present_busy_last_ms : Ref[Double] // 上次记录 present busy 的时间
  present_retry_at : Ref[Double] // 非 busy present 失败后的下次重试时间（避免黑屏定格/空转）戳
  ime_logged : Ref[Bool] // IME FFI 异常返回只记一次日志
  blink_phase : Ref[Int] // 输入光标闪烁相位（驱动重绘）
  input_drag : Ref[Bool] // 输入框内拖动选择
  msg_drag : Ref[Bool] // 消息区拖动选择
  sidebar_scroll : Ref[Int] // 侧栏会话列表滚轮偏移（跳过的条目数）
  sidebar_scroll_drag : Ref[Double?] // 侧栏滚动条 thumb 拖拽内的 grab 偏移
  sidebar_collapsed : Ref[Map[Int, Bool]] // 子会话折叠状态（父会话 id → 是否收起）
  workspace_collapsed : Ref[Map[String, Bool]] // 工作区分组折叠（workdir 小写 → 是否收起）
  session_queue : Ref[Array[(Int, String)]] // 生成中排队消息（会话 id, 文本），仅内存
  last_session_save : Ref[Double] // H3: 流式节流持久化时间戳
  settings_drag : Ref[Bool] // 设置字段拖选进行中
  settings_scroll : Ref[Double] // 设置正文滚动偏移（像素，0 = 顶部）
  delete_gen_pending : Ref[Int] // 删除生成中会话的确认对话框（会话下标）
  desktop_bg_hint_shown : Ref[Bool] // 「任务已转入后台」提示仅首次
  mut tg : @async.TaskGroup?
}

///|
/// gpui host loop integration for the MoonBit async runtime.
priv struct GpuiLoop {
  ctx : DesktopCtx
}

///|
/// 唤醒 UI 消息线程（审计 P1-1）：纯 C FFI，不读全局、不分配、不做任何
/// MoonBit 引用计数——跨线程唤醒回调的契约要求如此（见 desktop_stub.c）。
extern "C" fn mc_ui_bind_wake() -> Unit = "mc_ui_bind_wake"

///|
extern "C" fn mc_ui_wake() -> Unit = "mc_ui_wake"

///|
fn[T] desktop_required(result : Result[T, @diagnostics.FrameworkError]) -> T {
  match result {
    Ok(value) => value
    Err(error) => abort("\{error.operation()}: \{error.code().label()}")
  }
}

///|
/// 构造矩形，**永不 panic**（审计 P0：窗口缩到很窄时 `Rect::new(..).unwrap()`
/// 直接 abort，退出码 0xC0000409）。
///
/// `Rect::new` 对负数尺寸 / NaN / 溢出都返回 Err，而布局里到处是
/// `a - b`、`w - 240` 这类会随窗口宽度变负的表达式：一旦用户把窗口拖窄，
/// unwrap 就变成整进程崩溃。这里把非法尺寸收敛为 0（宽高各自 clamp），
/// 退化矩形不会命中、也不会被 push_quad / emit_text 发射（它们本身也过滤
/// 非正尺寸），所以视觉上等于「这块不画」，而不是崩掉。
fn desktop_rect(x : Double, y : Double, w : Double, h : Double) -> @primitives.Rect {
  let safe_w = if w.is_nan() || w < 0.0 { 0.0 } else { w }
  let safe_h = if h.is_nan() || h < 0.0 { 0.0 } else { h }
  match @primitives.Rect::new(x, y, safe_w, safe_h) {
    Ok(rect) => rect
    // 原点非有限 / 右下边界溢出：退化成零矩形（同样不发射、不命中）
    Err(_) => @primitives.Rect::new(0.0, 0.0, 0.0, 0.0).unwrap()
  }
}

///|
/// 区间收敛，**永不 panic**（审计 P0：`clamp(min>max)` 会触发 PanicError）。
///
/// MoonBit 的 `Double::clamp` 在 `min > max` 时直接 panic。布局里到处是
/// `clamp(min=content_left, max=content_right)` 这类「上下界都来自视口尺寸」
/// 的写法：窗口被拖窄后上界会小于下界，于是整进程崩溃（实测 280×780 必崩）。
/// 这里把空区间退化为下界，语义是「挤不下就贴最小可用位置」。
fn desktop_clamp(v : Double, lo : Double, hi : Double) -> Double {
  if hi < lo {
    lo
  } else if v.is_nan() {
    lo
  } else {
    v.clamp(min=lo, max=hi)
  }
}

///|
/// 整数版区间收敛（同理：空区间退化为下界，永不 panic）。
fn desktop_clampi(v : Int, lo : Int, hi : Int) -> Int {
  if hi < lo {
    lo
  } else if v < lo {
    lo
  } else if v > hi {
    hi
  } else {
    v
  }
}

///|
/// 视口尺寸的兜底值：只在宿主报上来的尺寸非法（0 / 负数 / NaN）时使用。
const MIN_VIEW_W : Double = 480.0
const MIN_VIEW_H : Double = 380.0

///|
/// 逻辑视口尺寸 = 宿主报上来的客户区尺寸，非法值才兜底。
///
/// 审计 P2-4 第一版曾经把视口**放大**到 480×380（"最小视口"），想让小窗口
/// 里的布局仍有可用宽度。那是个陷阱：视口一旦大于真实客户区，`present`
/// 画到的是一块比窗口更大的面，窗口缩到 464 宽之后整屏就停在旧帧上不再
/// 更新（实测：resize 后截图永远是最初 1180 宽的画面被裁一角）。
/// 所以这里**不再放大**——小尺寸靠布局自身的下界兜底（P0 的 `desktop_rect`
/// / `desktop_clamp`，以及 `input_top` 的下界），视口永远等于真实客户区。
fn desktop_view_size(width : Double, height : Double) -> (Double, Double) {
  let w = if !(width > 0.0) || width.is_nan() {
    MIN_VIEW_W
  } else {
    width
  }
  let h = if !(height > 0.0) || height.is_nan() {
    MIN_VIEW_H
  } else {
    height
  }
  (w, h)
}

///|
const FONT_SIZE : Double = 15.0
const SMALL_SIZE : Double = 13.0
const LINE_HEIGHT : Double = 21.0
const MARGIN : Double = 16.0
const HEADER_H : Double = 40.0
const SEND_W : Double = 96.0
const TOOLBAR_H : Double = 46.0
const SIDEBAR_W : Double = 232.0
const WORKSPACE_W : Double = 240.0 // 工作区默认宽度
const WORKSPACE_MIN_W : Double = 180.0 // 工作区最小宽度（保证浏览器导航栏/标签仍可用）
const MIN_CHAT_W : Double = 320.0 // 拖宽工作区时给会话区/输入区保留的最小宽度
const WP_TAB_H : Double = 34.0 // 工作区面板顶部标签栏高度
/// 设置正文每格滚轮的滚动像素（略大于一个字段行距，滚动手感贴近系统列表）
const SETTINGS_SCROLL_STEP : Double = 48.0
const STATUS_H : Double = 26.0
const WELCOME_H : Double = 86.0
// 统一间距栅格（视觉对齐迭代）：4 / 8 / 12 / 16 / 24
const SP_1 : Double = 4.0
const SP_2 : Double = 8.0
const SP_3 : Double = 12.0
const SP_5 : Double = 24.0
// 消息排版
const MSG_PAD : Double = 10.0 // 消息底色块内边距
const MSG_GAP : Double = 12.0 // 消息之间的空隙
const ROLE_LABEL_H : Double = 16.0 // 角色名小字高度
