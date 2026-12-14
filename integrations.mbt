// 活动集成运行时注册表。
//
// 桌面端按设置创建 `@clients.IntegrationInstance` 并注册到这里；agent 的主动
// 推送工具从这里取句柄。注册表在 core 包，clients 不依赖 mooncoder，避免循环
// 依赖；新增平台只需要在 clients 的 `integration_providers()` 里追加。

///|
let g_integration_runtimes : Ref[Map[String, @clients.IntegrationInstance]] = Ref(
  Map([]),
)

///|
/// 注册（或替换）某个平台的运行时。
pub fn register_integration(instance : @clients.IntegrationInstance) -> Unit {
  g_integration_runtimes.val.set(instance.id, instance)
}

///|
/// 注销某个平台的运行时（关闭开关 / 重启配置时调用）。
pub fn unregister_integration(id : String) -> Unit {
  g_integration_runtimes.val.remove(id)
}

///|
/// 某平台当前是否可用（已注册运行时）。
pub fn integration_ready(id : String) -> Bool {
  g_integration_runtimes.val.get(id) is Some(_)
}

///|
/// 当前所有可用平台的 id（用于状态展示）。
pub fn integration_ready_ids() -> Array[String] {
  let out : Array[String] = []
  for p in @clients.integration_providers() {
    if integration_ready(p.id) {
      out.push(p.id)
    }
  }
  out
}

///|
fn integration_unavailable(id : String) -> String {
  let name = @clients.integration_display_name(id)
  if @clients.integration_provider(id) is None {
    let sb = StringBuilder()
    let mut first = true
    for p in @clients.integration_providers() {
      if !first {
        sb.write_string(", ")
      }
      first = false
      sb.write_string(p.id)
    }
    "ERROR: 未知集成 \{id}；可用：" + sb.to_string()
  } else {
    "ERROR: \{name} 集成未启用（设置 → 集成 → 启用并保存）"
  }
}

///|
fn integration_basename(path : String) -> String {
  let mut cut = 0
  let n = path.length()
  let mut i = 0
  while i < n {
    let c = path.code_unit_at(i).to_int()
    if c == 0x5C || c == 0x2F {
      cut = i + 1
    }
    i = i + 1
  }
  if cut <= 0 || cut >= n {
    path
  } else {
    path[cut:].to_owned()
  }
}

///|
/// 主动推送文本。`reply_to` 非空时优先作为回复目标（平台支持时）。
pub async fn integration_send_text(
  platform : String,
  conversation_id : String,
  reply_to : String,
  text : String,
) -> String {
  match g_integration_runtimes.val.get(platform) {
    Some(instance) =>
      if (instance.send_text)(conversation_id, text, reply_to) {
        "已通过\{@clients.integration_display_name(platform)}发送到会话 \{conversation_id}"
      } else {
        "ERROR: \{@clients.integration_display_name(platform)} 发送失败（可能尚未连接或凭据无效）"
      }
    None => integration_unavailable(platform)
  }
}

///|
/// 主动推送本地文件。
pub async fn integration_send_file(
  platform : String,
  conversation_id : String,
  path : String,
  text : String,
) -> String {
  match g_integration_runtimes.val.get(platform) {
    Some(instance) => {
      let resolved = resolve_tool_path(path)
      match js_read_file_bytes(resolved) {
        Some(bytes) => {
          let name = integration_basename(resolved)
          if (instance.send_file)(conversation_id, name, bytes, text) {
            "已通过\{@clients.integration_display_name(platform)}发送文件 \{name}（\{bytes.length()} 字节）到会话 \{conversation_id}"
          } else {
            "ERROR: \{@clients.integration_display_name(platform)} 文件发送失败（平台可能不支持文件，或上传接口返回错误）"
          }
        }
        None => "ERROR: 无法读取文件: " + resolved
      }
    }
    None => integration_unavailable(platform)
  }
}

// ---------------------------------------------------------------------------
// 兼容层：保留原有工具名，内部统一走上面的通用接口
// ---------------------------------------------------------------------------

///|
pub async fn feishu_send_text_active(chat_id : String, text : String) -> String {
  integration_send_text("feishu", chat_id, "", text)
}

///|
pub async fn feishu_send_file_active(
  chat_id : String,
  path : String,
  text : String,
) -> String {
  integration_send_file("feishu", chat_id, path, text)
}

///|
pub async fn weaver_send_text_active(to : String, text : String) -> String {
  integration_send_text("weaveroa", to, "", text)
}
