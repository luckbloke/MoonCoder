// Temporary smoke test: connect the Feishu long connection with credentials
// from the environment and report the connection status for ~20 seconds.

///|
async fn main {
  let app_id = @mooncoder.js_env_get("FEISHU_APP_ID")
  let app_secret = @mooncoder.js_env_get("FEISHU_APP_SECRET")
  if app_id == "" || app_secret == "" {
    println("[ERROR] FEISHU_APP_ID / FEISHU_APP_SECRET not set")
    return
  }
  let client = @clients.FeishuClient::new(
    @clients.FeishuConfig::make(app_id, app_secret),
  )
  let seconds = @string.parse_int(@mooncoder.js_env_get("FEISHU_SMOKE_SECONDS")) catch {
    _ => 30
  }
  let count = Ref(0)
  @async.with_task_group(tg => {
    tg.spawn_bg(
      () => client.listen(fn(msg) {
        count.val = count.val + 1
        println(
          "[MSG] platform=\{msg.platform} chat=\{msg.conversation_id} sender=\{msg.sender_id} text=\{msg.text}",
        )
      }),
      no_wait=true,
      allow_failure=true,
    )
    for i = 0; i < seconds; i = i + 1 {
      @async.sleep(1000)
      println("[STATUS] \{i + 1}s: \{client.status().label()}")
    }
  })
  println("[DONE] messages=\{count.val}")
}
