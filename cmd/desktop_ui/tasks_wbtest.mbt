// 自动化任务的纯函数护栏：日期进位 / 时区换算 / 默认草稿。
// 调度器「重启即加载」「忽略 exec_idx/ws_idx」依赖运行期状态，这里只覆盖
// 可独立验证的时间计算部分（审计 P1-2）。

///|
test "任务日期计算：跨月 / 跨年 / 闰年" {
  assert_eq(desktop_tasks_days_in_month(2024, 2), 29)
  assert_eq(desktop_tasks_days_in_month(2026, 2), 28)
  assert_eq(desktop_tasks_days_in_month(2026, 4), 30)
  assert_eq(desktop_tasks_days_in_month(2026, 12), 31)
  let (y1, m1, d1) = desktop_tasks_add_days(2026, 12, 31, 1)
  assert_eq(y1, 2027)
  assert_eq(m1, 1)
  assert_eq(d1, 1)
  let (y2, m2, d2) = desktop_tasks_add_days(2024, 2, 28, 1)
  assert_eq(y2, 2024)
  assert_eq(m2, 2)
  assert_eq(d2, 29)
  let (y3, m3, d3) = desktop_tasks_add_days(2026, 12, 31, 7)
  assert_eq(y3, 2027)
  assert_eq(m3, 1)
  assert_eq(d3, 7)
}

///|
test "任务时间：按时区偏移换算 epoch" {
  // 1970-01-01 08:00（UTC+8）就是 epoch 0。
  assert_eq(desktop_tasks_next_run("1970/1/1", "08:00:00", 0), 0.0)
  assert_eq(desktop_tasks_next_run("1970/1/1", "00:00:00", 2), 0.0)
  // 同一本地时刻：UTC+8 的 08:00 比 UTC-5 的 08:00 早 13 小时。
  let cst = desktop_tasks_next_run("2026/12/13", "08:00:00", 0)
  let est = desktop_tasks_next_run("2026/12/13", "08:00:00", 3)
  assert_eq((est - cst).to_int(), 13 * 3600 * 1000)
  assert_eq((desktop_tasks_next_run("2026/12/13", "08:00:00", 2) - cst).to_int(), 8 * 3600 * 1000)
  // 非法输入返回 0（不会误触发）。
  assert_eq(desktop_tasks_next_run("2026/13/1", "08:00:00", 0), 0.0)
  assert_eq(desktop_tasks_next_run("2026/12/13", "24:00:00", 0), 0.0)
  assert_eq(desktop_tasks_next_run("", "", 0), 0.0)
}

///|
test "任务默认草稿：+5 分钟后且一定在未来" {
  let d = desktop_tasks_default_draft()
  let nr = desktop_tasks_next_run(d.date, d.time, d.tz_idx)
  let now = @mooncoder.js_now_ms()
  assert_true(nr > now)
  // 默认值是「当前分钟 + 5 分钟、秒归零」，最多提前不到 1 分钟。
  assert_true(nr < now + 6.0 * 60.0 * 1000.0)
}
