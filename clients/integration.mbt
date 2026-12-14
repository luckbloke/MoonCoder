// 可插拔集成客户端（Integration Provider）接口。
//
// 目标：桌面端、工具层都不再直接依赖具体平台（飞书 / 泛微），只依赖本文件的
// 统一结构。新增一个平台 = 新建一个客户端实现 + 在 `integration_providers()`
// 里追加一个 `IntegrationProvider`，UI 的字段、启用开关、镜像开关、主动推送
// 工具都会自动出现，无需改动设置界面或调度代码。
//
// 约定：
// - `id` 是稳定标识（写入配置文件、工具参数），不要随意改；
// - `fields` 描述配置项，桌面端据此渲染输入框与密钥掩码；
// - `create` 在字段齐备时返回运行时；字段缺失返回 None（UI 显示“未配置”）；
// - 运行时统一用 `send_text` / `send_file` / `listen`，平台差异在客户端内部消化。

///|
/// 一个集成配置字段的元数据（桌面设置面板据此渲染）。
pub struct IntegrationField {
  key : String // 配置键，如 "app_id"
  label : String // 输入框标题
  hint : String // 占位符 / 说明
  secret : Bool // true = 输入框内容默认掩码显示
}

///|
pub fn IntegrationField::make(
  key : String,
  label : String,
  hint : String,
  secret~ : Bool = false,
) -> IntegrationField {
  { key, label, hint, secret }
}

///|
/// 集成运行时：桌面端与工具层唯一依赖的发送/监听接口。
pub struct IntegrationInstance {
  id : String
  /// (conversation_id, text, reply_to) -> 是否成功
  send_text : async (String, String, String) -> Bool
  /// (conversation_id, file_name, bytes, text) -> 是否成功
  send_file : async (String, String, Bytes, String) -> Bool
  /// 长连接监听；由桌面端 spawn，收到消息回调 handler
  listen : async (async (PlatformMessage) -> Unit) -> Unit
  /// 人类可读的连接状态（用于 /integrations 与设置页）
  status : () -> String
  /// 释放资源（当前内置客户端由监听任务生命周期管理，保留扩展点）
  close : () -> Unit
}

///|
/// 集成提供者：元数据 + 构造工厂。
pub struct IntegrationProvider {
  id : String
  name : String // 展示名（设置分区标题）
  summary : String // 一句话说明
  fields : Array[IntegrationField]
  create : (Map[String, String]) -> IntegrationInstance?
}

///|
/// 读取字段值，缺失返回空串。
pub fn integration_value(values : Map[String, String], key : String) -> String {
  match values.get(key) {
    Some(v) => v
    None => ""
  }
}

///|
/// 按 id 查找提供者。
pub fn integration_provider(id : String) -> IntegrationProvider? {
  for p in integration_providers() {
    if p.id == id {
      return Some(p)
    }
  }
  None
}

///|
/// 展示名（未知 id 原样返回）。
pub fn integration_display_name(id : String) -> String {
  match integration_provider(id) {
    Some(p) => p.name
    None => id
  }
}

///|
/// 内置集成提供者列表。新增平台只需在此追加。
pub fn integration_providers() -> Array[IntegrationProvider] {
  [feishu_provider(), weaveroa_provider()]
}

///|
fn feishu_provider() -> IntegrationProvider {
  {
    id: "feishu",
    name: "飞书 / Lark",
    summary: "WebSocket 长连接接收消息，回复自动发回原会话",
    fields: [
      IntegrationField::make(
        "app_id",
        "App ID",
        "cli_xxxxxxxxxxxxxxxx",
      ),
      IntegrationField::make(
        "app_secret",
        "App Secret",
        "应用密钥（仅保存在本机）",
        secret=true,
      ),
      IntegrationField::make(
        "allowed_senders",
        "允许的发送者",
        "必填：逗号分隔的 open_id / chat_id；填 * 允许全部（默认拒绝全部）",
      ),
    ],
    create: fn(values) {
      let app_id = integration_value(values, "app_id")
      let app_secret = integration_value(values, "app_secret")
      if app_id == "" || app_secret == "" {
        return None
      }
      let client = FeishuClient::new({
        ..FeishuConfig::make(app_id, app_secret),
        allowed_senders: integration_value(values, "allowed_senders"),
      })
      Some({
        id: "feishu",
        send_text: async fn(conversation_id, text, reply_to) {
          client.send_text(conversation_id, text, reply_to=reply_to)
        },
        send_file: async fn(conversation_id, name, data, text) {
          client.send_file(conversation_id, name, data, text=text)
        },
        listen: async fn(handler) { client.listen(handler) },
        status: fn() { client.status().label() },
        close: fn() { () },
      })
    },
  }
}

///|
fn weaveroa_provider() -> IntegrationProvider {
  {
    id: "weaveroa",
    name: "泛微 OA",
    summary: "e-mobile 账号；通过 XMPP 通道收发文本消息",
    fields: [
      IntegrationField::make("api_url", "API 地址", "https://oa.example.com"),
      IntegrationField::make(
        "ws_url",
        "WebSocket 地址",
        "wss://oa.example.com/...",
      ),
      IntegrationField::make("username", "登录账号", "泛微 OA 用户名"),
      IntegrationField::make(
        "password",
        "登录密码",
        "仅保存在本机配置文件",
        secret=true,
      ),
      IntegrationField::make(
        "user_id",
        "用户 ID（user_id）",
        "可选：只处理该用户的消息；留空 = 登录账号本人",
      ),
      IntegrationField::make(
        "account_id",
        "账号 ID（account_id）",
        "可选：登录后切换到该账号；空 = 不切换",
      ),
    ],
    create: fn(values) {
      let api_url = integration_value(values, "api_url")
      let ws_url = integration_value(values, "ws_url")
      let username = integration_value(values, "username")
      let password = integration_value(values, "password")
      if api_url == "" || ws_url == "" || username == "" || password == "" {
        return None
      }
      let base = WeaverConfig::make(api_url, ws_url, username, password)
      let client = WeaverClient::new({
        ..base,
        user_id: integration_value(values, "user_id"),
        account_id: integration_value(values, "account_id"),
      })
      Some({
        id: "weaveroa",
        send_text: async fn(conversation_id, text, reply_to) {
          client.send_text(conversation_id, text, reply_to=reply_to)
        },
        // 泛微 e-mobile 通道不支持文件发送：统一返回失败，由工具层给出说明。
        send_file: fn(_, _, _, _) { false },
        listen: async fn(handler) { client.listen(handler) },
        status: fn() { client.status().label() },
        close: fn() { () },
      })
    },
  }
}
