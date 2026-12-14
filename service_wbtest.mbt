// 白盒测试：本地服务的 token 鉴权（审计 P1-2）。
// tools/call 能执行命令、写文件，因此除 GET /health 外都必须带 token。

test "service auth accepts bearer and x-mooncoder-token" {
  let head = "POST / HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer abc123\r\nContent-Length: 2\r\n"
  assert_true(request_authorized(head, "abc123"))
  assert_true(request_authorized(head, "ABC123")) // token 比较大小写无关
  assert_true(!request_authorized(head, "abc124"))
  assert_true(!request_authorized(head, ""))
  let head2 = "POST / HTTP/1.1\r\nX-MoonCoder-Token:  deadbeef \r\n"
  assert_true(request_authorized(head2, "deadbeef"))
  assert_true(!request_authorized("POST / HTTP/1.1\r\n", "deadbeef"))
}

test "service token generation is hex and correct length" {
  let t = random_hex_chars(32)
  assert_eq(t.length(), 32)
  for ch in t {
    let ok = (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f')
    assert_true(ok)
  }
  // 两次生成不相同（碰撞概率可忽略）
  assert_true(random_hex_chars(32) != t)
}
