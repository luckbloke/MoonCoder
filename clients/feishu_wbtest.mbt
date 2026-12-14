// Tests for Feishu event parsing and shared helpers.

test "feishu parse text event" {
  let payload = "{\"schema\":\"2.0\",\"header\":{\"event_id\":\"e1\",\"event_type\":\"im.message.receive_v1\",\"create_time\":\"1\",\"token\":\"t\"},\"event\":{\"sender\":{\"sender_id\":{\"open_id\":\"ou_1\"},\"sender_type\":\"user\"},\"message\":{\"message_id\":\"om_1\",\"chat_id\":\"oc_1\",\"chat_type\":\"p2p\",\"message_type\":\"text\",\"content\":\"{\\\"text\\\":\\\"你好\\\"}\"}}}"
  match feishu_parse_event(payload) {
    Some(msg) => {
      inspect(msg.platform, content="feishu")
      inspect(msg.conversation_id, content="oc_1")
      inspect(msg.sender_id, content="ou_1")
      inspect(msg.text, content="你好")
      inspect(msg.msg_id, content="om_1")
      inspect(msg.reply_to, content="om_1")
    }
    None => fail("expected a message")
  }
}

test "feishu ignores non-message events" {
  let payload = "{\"header\":{\"event_type\":\"im.chat.updated_v1\"},\"event\":{}}"
  inspect(feishu_parse_event(payload) is None, content="true")
}

test "feishu ignores bot senders" {
  let payload = "{\"header\":{\"event_type\":\"im.message.receive_v1\"},\"event\":{\"sender\":{\"sender_id\":{\"open_id\":\"ou_bot\"},\"sender_type\":\"app\"},\"message\":{\"message_id\":\"om_2\",\"chat_id\":\"oc_1\",\"message_type\":\"text\",\"content\":\"{\\\"text\\\":\\\"hi\\\"}\"}}}"
  inspect(feishu_parse_event(payload) is None, content="true")
}

test "feishu parses post content" {
  let payload = "{\"header\":{\"event_type\":\"im.message.receive_v1\"},\"event\":{\"sender\":{\"sender_id\":{\"open_id\":\"ou_1\"},\"sender_type\":\"user\"},\"message\":{\"message_id\":\"om_3\",\"chat_id\":\"oc_1\",\"message_type\":\"post\",\"content\":\"{\\\"title\\\":\\\"标题\\\",\\\"content\\\":[[{\\\"tag\\\":\\\"text\\\",\\\"text\\\":\\\"正文\\\"}]]}\"}}}"
  match feishu_parse_event(payload) {
    Some(msg) => inspect(msg.text, content="标题\n正文")
    None => fail("expected a message")
  }
}

test "feishu sender allowlist denies by default" {
  let payload = "{\"header\":{\"event_type\":\"im.message.receive_v1\"},\"event\":{\"sender\":{\"sender_id\":{\"open_id\":\"ou_1\"},\"sender_type\":\"user\"},\"message\":{\"message_id\":\"om_9\",\"chat_id\":\"oc_1\",\"message_type\":\"text\",\"content\":\"{\\\"text\\\":\\\"hi\\\"}\"}}}"
  inspect(feishu_parse_event(payload, allowed_senders="") is None, content="true")
  inspect(feishu_parse_event(payload, allowed_senders="ou_other") is None, content="true")
  match feishu_parse_event(payload, allowed_senders="ou_1") {
    Some(_) => inspect(true, content="true")
    None => fail("expected whitelisted sender to pass")
  }
  match feishu_parse_event(payload, allowed_senders="*") {
    Some(_) => inspect(true, content="true")
    None => fail("expected * to allow all")
  }
}

test "url query param" {
  let url = "wss://example.com/ws?device_id=abc&service_id=42&x=1"
  inspect(url_query_param(url, "service_id"), content="42")
  inspect(url_query_param(url, "missing"), content="")
}

test "percent encoding" {
  inspect(percent_encode("oc_1 abc"), content="oc_1%20abc")
}
