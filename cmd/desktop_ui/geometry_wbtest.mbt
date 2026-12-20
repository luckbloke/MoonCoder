// 布局几何的护栏：`Rect::new` 与 `clamp` 在极端尺寸下都**不能 panic**。
//
// 背景（审计 P0）：窗口被拖窄 / 拖矮时，布局里的 `a - b`、`clamp(min=左,
// max=右)` 会出现负数尺寸和空区间。原来的 `Rect::new(..).unwrap()` 与
// `Double::clamp(min>max)` 都会 abort 整个进程（退出码 0xC0000409）：
// 实测把窗口从 1180×780 拖到 280×780 必崩。现在统一走 desktop_rect /
// desktop_clamp，退化语义固定下来，这里把语义钉死。

///|
fn geometry_wbtest_rect(x : Double, y : Double, w : Double, h : Double) -> @primitives.Rect {
  desktop_rect(x, y, w, h)
}

///|
test "desktop_rect: 合法矩形原样返回" {
  let r = geometry_wbtest_rect(10.0, 20.0, 30.0, 40.0)
  assert_eq(r.left(), 10.0)
  assert_eq(r.top(), 20.0)
  assert_eq(r.size().width(), 30.0)
  assert_eq(r.size().height(), 40.0)
}

///|
test "desktop_rect: 负宽 / 负高收敛为 0（原来会 panic）" {
  // 窄窗口下 `ch_w - 240.0` 这类表达式就是负数
  let wide = geometry_wbtest_rect(248.0, 86.0, -160.0, 22.0)
  assert_eq(wide.size().width(), 0.0)
  assert_eq(wide.size().height(), 22.0)
  let tall = geometry_wbtest_rect(248.0, 86.0, 120.0, -8.0)
  assert_eq(tall.size().height(), 0.0)
  let both = geometry_wbtest_rect(0.0, 0.0, -1.0, -1.0)
  assert_eq(both.size().width(), 0.0)
  assert_eq(both.size().height(), 0.0)
}

///|
test "desktop_rect: NaN 尺寸收敛为 0" {
  let r = geometry_wbtest_rect(0.0, 0.0, 0.0 / 0.0, 10.0)
  assert_eq(r.size().width(), 0.0)
  assert_eq(r.size().height(), 10.0)
}

///|
test "desktop_clamp: 正常区间取中值" {
  assert_eq(desktop_clamp(5.0, 0.0, 10.0), 5.0)
  assert_eq(desktop_clamp(-5.0, 0.0, 10.0), 0.0)
  assert_eq(desktop_clamp(50.0, 0.0, 10.0), 10.0)
}

///|
test "desktop_clamp: 空区间（min > max）返回下界而不是 panic" {
  // 这是 280 宽窗口的现场值：content_left=248 / content_right=234
  assert_eq(desktop_clamp(300.0, 248.0, 234.0), 248.0)
  assert_eq(desktop_clamp(0.0, 28.0, 0.0), 28.0)
  // 边界：上下界相等时正常收敛
  assert_eq(desktop_clamp(9.0, 3.0, 3.0), 3.0)
}

///|
test "desktop_clamp: NaN 值返回下界" {
  let nan = 0.0 / 0.0
  assert_eq(desktop_clamp(nan, 4.0, 40.0), 4.0)
}
