// Shared types for the platform clients (Feishu / Weaver OA).

/// A message received from an external platform, normalised for the agent.
pub struct PlatformMessage {
  platform : String
  conversation_id : String
  sender_id : String
  text : String
  msg_id : String
  /// Reply target id (message id / thread id), empty when not applicable.
  reply_to : String
  /// Original event payload (JSON text) for debugging / pass-through.
  raw : String
}

pub fn PlatformMessage::make(
  platform : String,
  conversation_id : String,
  sender_id : String,
  text : String,
  msg_id : String,
) -> PlatformMessage {
  {
    platform,
    conversation_id,
    sender_id,
    text,
    msg_id,
    reply_to: "",
    raw: "",
  }
}

/// Feishu (Lark) integration configuration.
pub struct FeishuConfig {
  app_id : String
  app_secret : String
  /// Event verification token (v1 events / HTTP callback); optional here.
  verification_token : String
  /// Encrypt key for event payloads; reserved for callback mode.
  encrypt_key : String
  /// Open API domain, e.g. https://open.feishu.cn
  domain : String
  /// 发送者白名单：逗号分隔的 open_id / chat_id；`*` = 全部允许，空 = 全部拒绝。
  /// 外部消息驱动工具代理，必须显式授权发送者（审计 P0-1）。
  allowed_senders : String
}

pub fn FeishuConfig::make(app_id : String, app_secret : String) -> FeishuConfig {
  {
    app_id,
    app_secret,
    verification_token: "",
    encrypt_key: "",
    domain: "https://open.feishu.cn",
    allowed_senders: "",
  }
}

pub fn FeishuConfig::is_ready(self : FeishuConfig) -> Bool {
  self.app_id != "" && self.app_secret != ""
}

/// Weaver OA (e-mobile XMPP bridge) integration configuration.
pub struct WeaverConfig {
  api_url : String
  ws_url : String
  username : String
  password : String
  /// 只处理该用户发出的消息（对应参考实现的 `from_user_id`）。留空则回落到
  /// 登录账号的 `base_user_id`（与参考实现一致：只收「本人」移动端的消息）。
  user_id : String
  /// 登录后切换到的目标账号（参考实现的 `account_id`）。空 = 不切换。
  account_id : String
}

pub fn WeaverConfig::make(
  api_url : String,
  ws_url : String,
  username : String,
  password : String,
) -> WeaverConfig {
  { api_url, ws_url, username, password, user_id: "", account_id: "" }
}

pub fn WeaverConfig::is_ready(self : WeaverConfig) -> Bool {
  self.api_url != "" && self.ws_url != "" && self.username != "" && self.password != ""
}

/// Connection state surfaced to the settings UI.
pub enum ClientStatus {
  Stopped
  Connecting
  Online
  Failed(String)
}

pub fn ClientStatus::label(self : ClientStatus) -> String {
  match self {
    Stopped => "未启动"
    Connecting => "连接中…"
    Online => "在线"
    Failed(reason) => "失败: " + reason
  }
}
