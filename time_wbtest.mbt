// 白盒测试：js_now_ms 必须是墙钟（Unix epoch 毫秒），不能是开机计时。
// 旧实现 GetTickCount64 落盘到 Session.created 后，重启即错乱（审计 P1-1）。

test "js_now_ms is epoch milliseconds, not boot ticks" {
  let ms = js_now_ms()
  // 2023-01-01 ~ 2100-01-01 之间
  assert_true(ms > 1672531200000.0)
  assert_true(ms < 4102444800000.0)
  // 开机计时（uptime）应比 epoch 小几个数量级，二者不能混用
  assert_true(js_uptime_ms() < ms)
}
