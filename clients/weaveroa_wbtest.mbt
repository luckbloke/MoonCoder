// Tests for SCRAM-SHA-1, XML helpers and Weaver OA stanza parsing.

test "scram-sha-1 RFC 5802 vector" {
  let scram = ScramClient::new("user", "pencil", "fyko+d2lbbFgONRv9qkxdawL")
  inspect(scram.client_first(), content="n,,n=user,r=fyko+d2lbbFgONRv9qkxdawL")
  let server_first = "r=fyko+d2lbbFgONRv9qkxdawL3rfcNHYJY1ZVvWVs7j,s=QSXCR+Q6sek8bf92,i=4096"
  inspect(
    scram.client_final(server_first),
    content="c=biws,r=fyko+d2lbbFgONRv9qkxdawL3rfcNHYJY1ZVvWVs7j,p=v0X8v3Bz2T0CJGbJQyF0X+HI4Ts=",
  )
}

test "scram username escaping" {
  let scram = ScramClient::new("a=b,c", "p", "nonce")
  inspect(scram.client_first(), content="n,,n=a=3Db=2Cc,r=nonce")
}

test "xml attribute and body parsing" {
  let stanza = "<message xmlns=\"jabber:client\" id=\"m1\" to=\"1|a@weaver/pc\" type=\"chat\" from=\"2|a@weaver/mobile\"><body>{\"content\":\"hello &amp; bye\",\"objectName\":\"RC:TxtMsg\"}</body><thread>m0</thread></message>"
  inspect(xml_attr(stanza, "from"), content="2|a@weaver/mobile")
  inspect(xml_attr(stanza, "to"), content="1|a@weaver/pc")
  inspect(xml_attr(stanza, "id"), content="m1")
  inspect(xml_element_text(stanza, "body"),
    content="{\"content\":\"hello & bye\",\"objectName\":\"RC:TxtMsg\"}")
  inspect(xml_element_text(stanza, "thread"), content="m0")
}

test "xml numeric entities" {
  inspect(xml_unescape("A&#65;&#x42;"), content="AAB")
  inspect(xml_escape_text("a<b&c>"), content="a&lt;b&amp;c&gt;")
}

test "weaver parse text message" {
  let stanza = "<message xmlns=\"jabber:client\" id=\"m9\" from=\"88|a@weaver/mobile\" to=\"99|a@weaver/pc\" type=\"chat\"><body>{\"content\":\"你好\",\"objectName\":\"RC:TxtMsg\"}</body></message>"
  match weaver_parse_message(stanza, "99|a@weaver/pc") {
    Some(msg) => {
      inspect(msg.platform, content="weaveroa")
      inspect(msg.conversation_id, content="88|a@weaver/mobile")
      inspect(msg.text, content="你好")
      inspect(msg.msg_id, content="m9")
    }
    None => fail("expected a message")
  }
}

test "weaver ignores own messages and non-text objects" {
  let own = "<message from=\"99|a@weaver/pc\" id=\"m1\"><body>{\"content\":\"x\",\"objectName\":\"RC:TxtMsg\"}</body></message>"
  inspect(weaver_parse_message(own, "99|a@weaver/pc") is None, content="true")
  let other = "<message from=\"88|a@weaver/mobile\" id=\"m2\"><body>{\"objectName\":\"RC:ImgMsg\"}</body></message>"
  inspect(weaver_parse_message(other, "99|a@weaver/pc") is None, content="true")
}

test "weaver drops uid placeholder body" {
  let stanza = "<message xmlns=\"jabber:client\" id=\"m3\" from=\"88|a@weaver/mobile\" to=\"99|a@weaver/pc\"><body>{\"content\":\"99|a\",\"objectName\":\"RC:TxtMsg\"}</body></message>"
  inspect(weaver_parse_message(stanza, "99|a@weaver/pc") is None, content="true")
}

test "weaver filter uid falls back to login account" {
  // 配置了 user_id 就用它
  inspect(weaver_filter_uid("88", "99"), content="88")
  // 留空则回落到登录账号（参考实现：from_user_id 为空时取 base_user_id）
  inspect(weaver_filter_uid("", "99"), content="99")
  inspect(weaver_filter_uid("", ""), content="")
}

test "weaver sender filter: empty uid rejects everything" {
  // 没有任何身份配置时谁都不回
  inspect(weaver_sender_allowed("88|a@weaver/mobile", "", ""), content="false")
  // 只有 account_id 时，切换后的账号仍被视为本人
  inspect(weaver_sender_allowed("88|a@weaver/mobile", "", "88"), content="true")
  inspect(weaver_sender_allowed("77|a@weaver/mobile", "", "88"), content="false")
}

test "weaver sender filter: user_id only accepts that mobile" {
  inspect(weaver_sender_allowed("88|a@weaver/mobile", "88", ""), content="true")
  inspect(weaver_sender_allowed("77|a@weaver/mobile", "88", ""), content="false")
  // 未配置 account_id 时不放宽到其它资源
  inspect(weaver_sender_allowed("88|a@weaver/pc", "88", ""), content="false")
}

test "weaver sender filter: account_id widens to any resource" {
  inspect(weaver_sender_allowed("88|a@weaver/pc", "88", "99"), content="true")
  inspect(weaver_sender_allowed("88|a@weaver/mobile", "88", "99"), content="true")
  inspect(weaver_sender_allowed("77|a@weaver/pc", "88", "99"), content="false")
  // 切换后的账号本人也接受（手机端可能已切到该账号）
  inspect(weaver_sender_allowed("99|a@weaver/mobile", "88", "99"), content="true")
  inspect(weaver_sender_allowed("99|a@weaver/pad", "88", "99"), content="true")
  // 前缀必须按完整用户 ID 匹配，不能被 199 命中 99
  inspect(weaver_sender_allowed("199|a@weaver/mobile", "88", "99"), content="false")
  // user_id == account_id 时同样接受
  inspect(weaver_sender_allowed("88|a@weaver/pc", "88", "88"), content="true")
}

test "weaveroa provider exposes user_id / account_id" {
  let p = match integration_provider("weaveroa") {
    Some(p) => p
    None => fail("weaveroa provider missing")
  }
  let mut has_user = false
  let mut has_account = false
  for f in p.fields {
    if f.key == "user_id" {
      has_user = true
    }
    if f.key == "account_id" {
      has_account = true
    }
  }
  inspect(has_user, content="true")
  inspect(has_account, content="true")
}

