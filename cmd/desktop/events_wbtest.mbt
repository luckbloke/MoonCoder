// 集成事件队列的护栏：FIFO 顺序、一次取空、事件载荷不丢字段。
//
// 队列本身是纯数据结构（加锁但不依赖窗口），因此可以不启动 UI 直接测；
// 真正应用事件的那半段（desktop_apply_integration_events）需要 DesktopCtx，
// 由主循环每帧调用。

///|
test "事件队列 FIFO、一次取空、取空后为空" {
  // 先清掉可能残留的事件（测试之间共享全局队列）
  ignore(int_event_drain())
  assert_eq(int_event_pending(), 0)
  int_event_push(Notice(text="第一条"))
  int_event_push(Notice(text="第二条"))
  assert_eq(int_event_pending(), 2)
  let batch = int_event_drain()
  assert_eq(batch.length(), 2)
  // 取走后队列必须为空，否则主循环会重复应用同一批事件
  assert_eq(int_event_pending(), 0)
  match batch[0] {
    Notice(text~) => assert_eq(text, "第一条")
    _ => abort("顺序错误：第一个事件不是 Notice")
  }
  match batch[1] {
    Notice(text~) => assert_eq(text, "第二条")
    _ => abort("顺序错误：第二个事件不是 Notice")
  }
  assert_eq(int_event_drain().length(), 0)
}

///|
test "事件载荷：镜像键 / 增量类型 / 最终文本都原样保留" {
  let ev = MirrorUser(key="feishu:ou_1", title="飞书 · 123456", text="你好")
  match ev {
    MirrorUser(key~, title~, text~) => {
      assert_eq(key, "feishu:ou_1")
      assert_eq(title, "飞书 · 123456")
      assert_eq(text, "你好")
    }
    _ => abort("MirrorUser 载荷丢失")
  }
  let delta = AiDelta(key="feishu:ou_1", part=Reasoning, text="思考")
  match delta {
    AiDelta(key~, part~, text~) => {
      assert_eq(key, "feishu:ou_1")
      assert_eq(text, "思考")
      match part {
        Reasoning => ()
        _ => abort("AiPart 类型错误")
      }
    }
    _ => abort("AiDelta 载荷丢失")
  }
  let done = AiDone(key="feishu:ou_1", text="")
  match done {
    AiDone(key~, text~) => {
      assert_eq(key, "feishu:ou_1")
      // 空文本原样传递：占位文案由 UI 侧补，投递方不猜测
      assert_eq(text, "")
    }
    _ => abort("AiDone 载荷丢失")
  }
}
