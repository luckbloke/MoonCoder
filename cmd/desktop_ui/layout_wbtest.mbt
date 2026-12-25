// 场景布局（layout.mbt）的护栏测试。
//
// 审计 P0 的教训：几何 panic 只能靠「手动把窗口拖窄」发现，代价是整进程
// 崩溃且没有任何日志。布局现在是纯函数，这里直接把极端尺寸、面板组合、
// 滚动位置全扫一遍：以后只要几何不变量被破坏，`moon test` 就会失败，
// 不需要真的去拖窗口。

///|
fn layout_test_rect_ok(r : @primitives.Rect) -> Bool {
  let w = r.size().width()
  let h = r.size().height()
  !w.is_nan() && !h.is_nan() && w >= 0.0 && h >= 0.0
}

///|
fn layout_test_metrics(
  width : Double,
  height : Double,
  sidebar : Bool,
  workspace : Bool,
) -> SceneLayout {
  desktop_layout_metrics(width, height, sidebar, workspace, false, 76.0)
}

///|
/// 所有尺寸下都必须成立的不变量。
fn layout_test_assert_invariants(l : SceneLayout) -> Unit raise {
  assert_true(layout_test_rect_ok(l.box_rect))
  assert_true(layout_test_rect_ok(l.send_rect))
  assert_true(layout_test_rect_ok(l.msgs_rect))
  assert_true(layout_test_rect_ok(l.track_rect))
  assert_true(layout_test_rect_ok(l.thumb_rect))
  // 横向永远留得出 1px：content_right 是「钉住」的下界
  assert_true(l.content_right >= l.content_left + 1.0)
  assert_true(l.ch_w >= 1.0)
  if l.send_visible {
    assert_true(l.input_w >= MIN_INPUT_W)
    // 审计 P2：发送按钮与输入框永远不许横向重叠
    assert_true(l.send_rect.left() >= l.box_rect.right())
  } else {
    // 隐藏发送按钮时它是零矩形（pt_in 恒假），输入框占满内容区
    assert_true(l.input_w >= 1.0)
    assert_eq(l.send_rect.size().width(), 0.0)
    assert_eq(l.send_rect.size().height(), 0.0)
  }
  // 滚动量非负，且 scroll 被钳进 [0, max_scroll]
  assert_true(l.max_scroll >= 0)
  assert_true(l.scroll >= 0)
  assert_true(l.scroll <= l.max_scroll)
  // thumb 不越出轨道
  assert_true(l.thumb_h >= 0.0)
  assert_true(l.thumb_h <= l.track_h + 0.0001)
  assert_true(l.thumb_top >= l.track_rect.top() - 0.0001)
  assert_true(l.thumb_top <= l.track_rect.bottom() + 0.0001)
  // 输入区在聊天区之下（矮窗口允许重叠，但不允许出现 NaN 尺寸）
  assert_true(!l.input_top.is_nan())
  assert_true(l.transcript_top >= l.toolbar_top)
  // 排队消息面板夹在文稿区与输入框之间，互不覆盖
  assert_true(layout_test_rect_ok(l.queue_rect))
  assert_true(l.queue_h >= 0.0)
  assert_true(l.queue_rect.bottom() <= l.box_rect.top() + 0.0001)
  assert_true(l.msgs_rect.bottom() <= l.queue_rect.top() + 0.0001)
}

///|
test "layout: 常规窗口的几何数值" {
  let l = layout_test_metrics(1180.0, 780.0, false, false)
  assert_eq(l.sidebar_w, 0.0)
  assert_eq(l.content_left, 16.0)
  assert_eq(l.content_right, 1150.0)
  assert_eq(l.ch_top, 86.0)
  assert_eq(l.ch_h, 46.0)
  assert_eq(l.ch_w, 1134.0)
  assert_eq(l.transcript_top, 140.0)
  // 输入框：send 在最右，宽度 = send_x - 8 - content_left
  assert_eq(l.send_x, 1068.0)
  assert_eq(l.input_w, 1044.0)
  assert_eq(l.input_top, 780.0 - 26.0 - 76.0 - 12.0)
  assert_eq(l.msgs_rect.size().width(), 1134.0)
  layout_test_assert_invariants(l)
}

///|
test "layout: 面板开合只改变横向可用宽度" {
  let none = layout_test_metrics(1180.0, 780.0, false, false)
  let side = layout_test_metrics(1180.0, 780.0, true, false)
  let both = layout_test_metrics(1180.0, 780.0, true, true)
  assert_eq(side.sidebar_w, SIDEBAR_W)
  assert_eq(both.workspace_w, WORKSPACE_W)
  assert_true(side.content_left > none.content_left)
  assert_true(both.content_right < side.content_right)
  assert_true(both.ch_w < side.ch_w)
  // 纵向不受面板影响
  assert_eq(side.transcript_top, none.transcript_top)
  assert_eq(both.input_top, none.input_top)
  layout_test_assert_invariants(side)
  layout_test_assert_invariants(both)
}

///|
test "layout: 极端尺寸不产生负尺寸 / NaN" {
  for width in [1180.0, 900.0, 480.0, 300.0, 280.0, 240.0, 200.0, 60.0, 1.0] {
    for height in [780.0, 500.0, 300.0, 200.0, 150.0, 40.0, 1.0] {
      for sidebar in [false, true] {
        for workspace in [false, true] {
          layout_test_assert_invariants(
            layout_test_metrics(width, height, sidebar, workspace),
          )
        }
      }
    }
  }
}

///|
test "layout: 扫参（宽 0..1400 / 高 0..900）恒满足不变量" {
  for wi in 0..<201 {
    let width = wi.to_double() * 7.0
    for hi in 0..<70 {
      let height = hi.to_double() * 13.0
      layout_test_assert_invariants(
        layout_test_metrics(width, height, wi % 2 == 0, hi % 3 == 0),
      )
    }
  }
}

///|
test "layout: 无消息时 thumb 占满轨道并贴底" {
  let base = layout_test_metrics(1180.0, 780.0, false, false)
  let l = desktop_layout_with_lines(base, 0, 0)
  assert_eq(l.max_scroll, 0)
  assert_eq(l.thumb_h, l.track_h)
  assert_eq(l.thumb_top, l.track_rect.top())
  layout_test_assert_invariants(l)
}

///|
test "layout: 长会话时 thumb 有最小高度且 scroll 被钳制" {
  let base = layout_test_metrics(1180.0, 780.0, false, false)
  // total_lines 远超可见行：thumb 最小值 28px
  let l = desktop_layout_with_lines(base, 100000, 0)
  assert_true(l.max_scroll > 0)
  assert_eq(l.thumb_h, 28.0)
  // scroll=0（最新）→ thumb 贴底
  assert_eq(l.thumb_top, l.track_rect.top() + l.track_h - l.thumb_h)
  // 越界的 scroll 被钳到 max_scroll，负值被钳到 0
  let over = desktop_layout_with_lines(base, 100000, 999999)
  assert_eq(over.scroll, over.max_scroll)
  let under = desktop_layout_with_lines(base, 100000, -7)
  assert_eq(under.scroll, 0)
  layout_test_assert_invariants(over)
  layout_test_assert_invariants(under)
}

///|
test "layout: 输入框变高只压缩聊天区，不出现负高度" {
  for input_h in [38.0, 76.0, 164.0, 400.0] {
    let l = desktop_layout_metrics(1180.0, 780.0, false, false, false, input_h)
    assert_eq(l.input_height, input_h)
    assert_true(l.msgs_rect.size().height() >= 0.0)
    layout_test_assert_invariants(l)
  }
}

///|
test "layout: 排队消息面板预留高度，输入框仍贴底" {
  let base = desktop_layout_metrics(1180.0, 780.0, false, false, false, 76.0)
  let l = desktop_layout_metrics(1180.0, 780.0, false, false, false, 76.0, queue_h=100.0)
  assert_eq(l.queue_h, 100.0)
  assert_eq(l.queue_rect.size().height(), 100.0)
  // 输入框始终贴底：队列只占用输入框上方的空间，不把输入框整体往上顶。
  assert_true(l.input_top + l.input_height <= 780.0 - STATUS_H + 0.0001)
  assert_eq(l.input_top, base.input_top)
  assert_eq(l.queue_rect.top(), base.input_top - 108.0)
  assert_true(l.msgs_rect.size().height() < base.msgs_rect.size().height())
  layout_test_assert_invariants(l)
}

///|
test "layout: 矮窗口下 msgs 区退化为 0 高而不是 panic" {
  let l = desktop_layout_metrics(1180.0, 120.0, false, false, false, 400.0)
  assert_eq(l.msgs_rect.size().height(), 0.0)
  layout_test_assert_invariants(l)
}

///|
test "layout: 输入区永远不会顶到文稿区上方（极小窗口）" {
  // 360x320 + 多行输入：input_top 必须落在 transcript_top 之下
  let l = desktop_layout_metrics(360.0, 320.0, true, false, true, 180.0)
  assert_true(l.input_top >= l.transcript_top + 2.0)
  assert_eq(l.msgs_rect.size().height(), 0.0)
  assert_true(l.visible >= 0)
  layout_test_assert_invariants(l)
}

///|
test "layout: 窄窗口放不下发送按钮时整体隐藏，输入框占满内容区" {
  // 实测 344 宽 + 侧栏：send_x(=232) 落在 content_left(=248) 左侧，
  // 旧算法里输入框退到 80px 下界后反过来盖住发送按钮。
  let l = desktop_layout_metrics(344.0, 281.0, true, false, true, 59.0)
  assert_true(!l.send_visible)
  assert_eq(l.send_rect.size().width(), 0.0)
  assert_true(l.input_w >= 1.0)
  assert_true(l.box_rect.right() <= l.content_right + 0.0001)
  // 输入区仍不越过状态栏
  assert_true(l.input_top + l.input_height <= 281.0 - STATUS_H + 0.0001 ||
    l.input_top >= l.transcript_top + 2.0)
  layout_test_assert_invariants(l)
}

///|
test "layout: 发送按钮可见时与输入框不重叠（扫参）" {
  for wi in 0..<201 {
    let width = wi.to_double() * 7.0
    for hi in 0..<70 {
      let height = hi.to_double() * 13.0
      for sidebar in [false, true] {
        for workspace in [false, true] {
          let l = desktop_layout_metrics(width, height, sidebar, workspace, false, 76.0)
          if l.send_visible {
            assert_true(l.send_rect.left() >= l.box_rect.right())
          } else {
            assert_eq(l.send_rect.size().width(), 0.0)
          }
        }
      }
    }
  }
}

///|
test "chips 折行：行宽不超过给定宽度，且不丢项" {
  let widths : Array[Double] = [100.0, 120.0, 80.0, 60.0]
  let rows = desktop_pack_chips(widths, 8.0, 250.0)
  // 100+8+120 = 228 <= 250，第三个 228+8+80 超了 → 两行
  assert_eq(rows.length(), 2)
  let (a0, b0, w0) = rows[0]
  assert_eq(a0, 0)
  assert_eq(b0, 2)
  assert_true(w0 <= 250.0)
  let (a1, b1, w1) = rows[1]
  assert_eq(a1, 2)
  assert_eq(b1, 4)
  assert_true(w1 <= 250.0)
  // 每项都出现过一次，顺序不变
  assert_eq(b0, a1)
  assert_eq(b1, widths.length())
}

///|
test "chips 折行：单个超宽项自占一行（不越界丢项）" {
  let rows = desktop_pack_chips([400.0, 60.0], 8.0, 200.0)
  assert_eq(rows.length(), 2)
  let (_, _, w0) = rows[0]
  assert_eq(w0, 400.0)
  // 空输入不产生行
  assert_eq(desktop_pack_chips([], 8.0, 100.0).length(), 0)
}

///|
test "chips 折行：宽度足够时只有一行" {
  let rows = desktop_pack_chips([50.0, 50.0, 50.0], 10.0, 1000.0)
  assert_eq(rows.length(), 1)
  let (_, _, w) = rows[0]
  assert_eq(w, 170.0)
}

///|
test "工作区宽度：默认 / 上下限 / 非法值收敛" {
  // 常规窗口：默认宽度不变
  assert_eq(desktop_workspace_width_resolve(1180.0, false, WORKSPACE_W), WORKSPACE_W)
  // 低于最小值钳到 WORKSPACE_MIN_W
  assert_eq(desktop_workspace_width_resolve(1180.0, false, 10.0), WORKSPACE_MIN_W)
  // 拖得过宽：给会话区保留 MIN_CHAT_W
  let max_open = 1180.0 - MARGIN * 2.0 - 14.0 - MIN_CHAT_W
  assert_eq(desktop_workspace_width_resolve(1180.0, false, 5000.0), max_open)
  let both = desktop_workspace_width_resolve(1180.0, true, 5000.0)
  assert_eq(both, 1180.0 - SIDEBAR_W - MARGIN * 2.0 - 14.0 - MIN_CHAT_W)
  // 放不下最小宽度时仍返回 WORKSPACE_MIN_W（布局自身再兜底 1px）
  assert_eq(desktop_workspace_width_resolve(480.0, true, 300.0), WORKSPACE_MIN_W)
  // 非法输入回落到默认宽度（但不超过上限）
  assert_eq(desktop_workspace_width_resolve(1180.0, false, 0.0), WORKSPACE_W)
  assert_eq(desktop_workspace_width_resolve(1180.0, false, -5.0), WORKSPACE_W)
  let zero = 1180.0 - 1180.0
  assert_eq(desktop_workspace_width_resolve(1180.0, false, zero / zero), WORKSPACE_W)
}

///|
test "工作区宽度：动态宽度驱动会话区/输入区/滚动条重排" {
  let base = desktop_layout_metrics(1180.0, 780.0, false, true, false, 76.0)
  let wide = desktop_layout_metrics(
    1180.0,
    780.0,
    false,
    true,
    false,
    76.0,
    workspace_w=420.0,
  )
  assert_eq(wide.workspace_w, 420.0)
  assert_eq(wide.text_w, base.text_w - 180.0)
  assert_eq(wide.msgs_rect.size().width(), wide.text_w)
  assert_eq(wide.input_w, base.input_w - 180.0)
  assert_eq(wide.box_rect.size().width(), wide.input_w)
  assert_eq(wide.track_rect.left(), base.track_rect.left() - 180.0)
  assert_true(wide.text_w >= MIN_CHAT_W)
  layout_test_assert_invariants(wide)
  // 关闭工作区时传入的宽度不生效
  let none = desktop_layout_metrics(1180.0, 780.0, false, false, false, 76.0)
  let closed = desktop_layout_metrics(
    1180.0,
    780.0,
    false,
    false,
    false,
    76.0,
    workspace_w=420.0,
  )
  assert_eq(closed.workspace_w, 0.0)
  assert_eq(closed.text_w, none.text_w)
}

///|
test "工作区宽度：任意拖动宽度下布局不变量成立且不挤压会话区" {
  let requests : Array[Double] = [0.0, 50.0, 180.0, 240.0, 400.0, 800.0, 5000.0]
  for width in [480.0, 700.0, 900.0, 1180.0, 1600.0] {
    for sidebar in [false, true] {
      for requested in requests {
        let ws_w = desktop_workspace_width_resolve(width, sidebar, requested)
        assert_true(ws_w >= WORKSPACE_MIN_W)
        let l = desktop_layout_metrics(
          width,
          780.0,
          sidebar,
          true,
          false,
          76.0,
          workspace_w=ws_w,
        )
        assert_eq(l.workspace_w, ws_w)
        layout_test_assert_invariants(l)
        // 窗口足够放下最小工作区 + MIN_CHAT_W 时，会话正文宽度不低于 MIN_CHAT_W
        let room = width - (if sidebar { SIDEBAR_W } else { 0.0 }) -
          MARGIN * 2.0 - 14.0 - WORKSPACE_MIN_W
        if room >= MIN_CHAT_W {
          assert_true(l.text_w >= MIN_CHAT_W)
        }
      }
    }
  }
}
