// 会话压缩：模型摘要（一次非流式请求）。
//
// 桌面端决定"何时压缩、折叠哪些消息"，这里只负责把一段较早的对话交给模型
// 压成摘要。失败（网络 / 协议 / 空内容）一律返回 Err，由调用方回落到确定性
// 抽取式摘要——压缩是不可跳过的维护动作，不能因为模型不可用而卡住。

///|
/// 从非流式响应里取 `choices[0].message.content`。
fn summary_extract_content(resp : @json.Json) -> Result[String, String] {
  match resp {
    @json.Object(map) => {
      match map.get("error") {
        Some(@json.Object(em)) =>
          match em.get("message") {
            Some(@json.String(s)) => return Err("接口错误: " + s)
            _ => return Err("接口返回错误（无详情）")
          }
        _ => ()
      }
      match map.get("choices") {
        Some(@json.Array(items)) =>
          if items.length() == 0 {
            Err("响应中没有 choices")
          } else {
            match items[0] {
              @json.Object(cm) =>
                match cm.get("message") {
                  Some(@json.Object(mm)) =>
                    match mm.get("content") {
                      Some(@json.String(s)) =>
                        if s.trim() == "" {
                          Err("模型返回了空摘要")
                        } else {
                          Ok(s.trim().to_owned())
                        }
                      _ => Err("响应缺少 content")
                    }
                  _ => Err("响应缺少 message")
                }
              _ => Err("choices 格式异常")
            }
          }
        _ => Err("响应缺少 choices 字段")
      }
    }
    _ => Err("响应不是 JSON 对象")
  }
}

///|
/// 请求模型生成一段摘要。`system` / `user` 由调用方拼好（便于单测与调参）。
pub async fn model_summary_once(
  cfg : Config,
  system : String,
  user : String,
) -> Result[String, String] {
  let body = "{\"model\":" +
    json_escape(cfg.model) +
    ",\"messages\":[{\"role\":\"system\",\"content\":" +
    json_escape(system) +
    "},{\"role\":\"user\",\"content\":" +
    json_escape(user) +
    "}],\"temperature\":0.2,\"stream\":false}"
  let text = try native_http_post(cfg, body) catch {
    e => return Err("请求失败: " + e.to_string())
  }
  let parsed : @json.Json = try @json.parse(text) catch {
    _ => return Err("响应不是合法 JSON")
  }
  summary_extract_content(parsed)
}
