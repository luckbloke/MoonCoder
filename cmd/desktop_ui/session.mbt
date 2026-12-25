// 会话模型与持久化。
//
// 从 main.mbt 拆出的第一步（原文件 12.6k 行）：只包含「数据」与「读写」，
// 不含任何渲染 / 事件 / 网络代码，因此可以脱离 UI 单测（见 session_wbtest.mbt）。
//
// 分工：
//   Session / ChatMsg           会话与消息模型
//   desktop_serialize_sessions  会话 -> JSON（纯函数）
//   desktop_parse_sessions      JSON -> 会话（纯函数，含旧版本迁移兜底）
//   desktop_save_sessions       序列化 + 原子写盘
//   desktop_load_sessions       读盘 + 解析 + 空会话兜底

///|
/// 会话文件路径：main 里按 exe_dir 初始化，读写同一路径（exe 旁）。
let g_sessions_path : Ref[String] = Ref("")

///|
/// 会话写入路径（与读取同路径；拆开是为了旧版 dist 迁移时能分别指定）。
let g_sessions_write_path : Ref[String] = Ref("")

///|
priv struct Session {
  mut title : String
  msgs : Array[ChatMsg]
  mut id : Int // 会话唯一标识（防御纵深：流式任务绑定发起时的会话 id）
  mut generating : Bool // 每会话独立生成状态（替代全局 busy）
  mut stop_requested : Bool // ⏹ 停止标志（流式循环检查点安全退出）
  mut parent : Int // 0 = 根会话；否则为父会话 id（多智能体子会话）
  mut agent_name : String // 子智能体名称（空 = 普通会话 / 主会话）
  mut summary : String // 早期消息压缩摘要（不丢关键信息）
  mut compressed_upto : Int // 已折叠进摘要的消息条数（前缀长度）
  created : Double // 创建时间（ms，用于侧栏“刚刚 / N 分钟前”）
  mut workdir : String // 该会话绑定的工作区（工作区跟随会话；空 = 继承全局）
  mut integration : String // 集成会话键（"feishu:<chat>" / "weaveroa:<jid>"；空 = 普通会话）
}

///|
/// 全局会话 id 计数器（加载时取已有最大值继续递增）。
let g_session_id_next : Ref[Int] = Ref(1)

///|
/// 新建会话（自动分配 id / 创建时间）。
fn desktop_session_new(title : String, parent : Int, agent_name : String, workdir : String) -> Session {
  let s = Session::{
    title,
    msgs: [],
    id: g_session_id_next.val,
    generating: false,
    stop_requested: false,
    parent,
    agent_name,
    summary: "",
    compressed_upto: 0,
    created: @mooncoder.js_now_ms(),
    workdir,
    integration: "",
  }
  g_session_id_next.val += 1
  s
}

///|
/// 集成会话镜像：把外部平台（飞书 / 泛微 OA）的某个对话映射为一个普通会话。
/// `integration` 是稳定键（platform:conversation_id），用于重启后重新绑定。
fn desktop_session_new_mirror(
  title : String,
  integration : String,
  workdir : String,
) -> Session {
  let s = Session::{
    title,
    msgs: [],
    id: g_session_id_next.val,
    generating: false,
    stop_requested: false,
    parent: 0,
    agent_name: "",
    summary: "",
    compressed_upto: 0,
    created: @mooncoder.js_now_ms(),
    workdir,
    integration,
  }
  g_session_id_next.val += 1
  s
}

///|
fn desktop_session_title(msgs : Array[ChatMsg]) -> String {
  for m in msgs {
    if m.role == "user" {
      let buf = StringBuilder()
      let mut n = 0
      for ch in m.text {
        if n >= 20 {
          break
        }
        buf.write_char(ch)
        n += 1
      }
      let s = buf.to_string().trim().to_owned()
      if s != "" {
        return s
      }
    }
  }
  "新会话"
}

///|
/// 落盘体积治理（审计 P1-8）：一条 AI 消息的思考过程可到几十 KB，
/// 会话文件全量重写时会被放大。思考过程保留首尾，工具日志只留最近若干条。
const REASONING_PERSIST_CAP : Int = 8000
const TOOL_ENTRY_PERSIST_CAP : Int = 4000
const TOOL_LOG_PERSIST_MAX : Int = 60

fn desktop_persist_truncate(s : String, cap : Int) -> String {
  if s.length() <= cap {
    return s
  }
  let head = (cap * 3) / 4
  let tail = cap - head
  let dropped = s.length() - head - tail
  @mooncoder.js_substr(s, 0, head) +
  "\n…（已截断 \{dropped} 字）…\n" +
  @mooncoder.js_substr(s, s.length() - tail, tail)
}

///|
/// 单条消息的 JSON（落盘格式的唯一真源：全量快照与增量日志共用）。
fn desktop_msg_json(sb : StringBuilder, m : ChatMsg) -> Unit {
  sb.write_string("{\"mid\":")
  sb.write_string(m.mid.to_string())
  sb.write_string(",\"role\":")
  sb.write_string(@mooncoder.json_escape(m.role))
  sb.write_string(",\"text\":")
  sb.write_string(@mooncoder.json_escape(m.text))
  if m.agent != "" {
    sb.write_string(",\"agent\":")
    sb.write_string(@mooncoder.json_escape(m.agent))
  }
  // 思考过程与工具调用也必须落盘，否则重启 / 重载会话后折叠区直接消失。
  if m.reasoning != "" {
    sb.write_string(",\"reasoning\":")
    sb.write_string(
      @mooncoder.json_escape(desktop_persist_truncate(m.reasoning, REASONING_PERSIST_CAP)),
    )
    if m.show_reasoning {
      sb.write_string(",\"show_reasoning\":true")
    }
  }
  if m.tool_log.length() > 0 {
    sb.write_string(",\"tool_log\":[")
    // 只保留最近 TOOL_LOG_PERSIST_MAX 条，且每条截断，避免文件无限膨胀
    let log_start = if m.tool_log.length() > TOOL_LOG_PERSIST_MAX {
      m.tool_log.length() - TOOL_LOG_PERSIST_MAX
    } else {
      0
    }
    for k in log_start..<m.tool_log.length() {
      if k > log_start {
        sb.write_string(",")
      }
      sb.write_string(
        @mooncoder.json_escape(
          desktop_persist_truncate(m.tool_log[k], TOOL_ENTRY_PERSIST_CAP),
        ),
      )
    }
    sb.write_string("]")
    if !m.show_tools {
      sb.write_string(",\"show_tools\":false")
    }
  }
  if m.diffs.length() > 0 {
    sb.write_string(",\"diffs\":")
    sb.write_string(desktop_msg_diffs_json(m.diffs))
  }
  sb.write_string("}")
}

///|
/// 单个会话的完整 JSON（含花括号）。快照与增量日志的 `x` 操作共用。
fn desktop_session_json(sb : StringBuilder, s : Session) -> Unit {
  sb.write_string("{\"title\":")
  sb.write_string(@mooncoder.json_escape(s.title))
  sb.write_string(",\"id\":")
  sb.write_string(s.id.to_string())
  if s.parent != 0 {
    sb.write_string(",\"parent\":")
    sb.write_string(s.parent.to_string())
  }
  if s.agent_name != "" {
    sb.write_string(",\"agent\":")
    sb.write_string(@mooncoder.json_escape(s.agent_name))
  }
  if s.summary != "" {
    sb.write_string(",\"summary\":")
    sb.write_string(@mooncoder.json_escape(s.summary))
    sb.write_string(",\"compressed_upto\":")
    sb.write_string(s.compressed_upto.to_string())
  }
  if s.created > 0.0 {
    sb.write_string(",\"created\":")
    // 毫秒必须走 js_ms_to_string（Int 32 位会饱和到 2147483647）
    sb.write_string(@mooncoder.js_ms_to_string(s.created))
  }
  if s.workdir != "" {
    sb.write_string(",\"workdir\":")
    sb.write_string(@mooncoder.json_escape(s.workdir))
  }
  if s.integration != "" {
    sb.write_string(",\"integration\":")
    sb.write_string(@mooncoder.json_escape(s.integration))
  }
  sb.write_string(",\"msgs\":[")
  for j, m in s.msgs {
    if j > 0 {
      sb.write_string(",")
    }
    desktop_msg_json(sb, m)
  }
  sb.write_string("]}")
}

///|
/// 序列化会话（纯函数，便于单测往返）。
fn desktop_serialize_sessions(
  sessions : Array[Session],
  active : Int,
  jq~ : Int = 0,
) -> String {
  let sb = StringBuilder()
  // schema_version：字段漂移时可据此做迁移（读取端目前忽略未知字段）。
  // jq：本快照已包含的日志最大序号；崩溃后重放时跳过 <= jq 的行。
  sb.write_string("{\"schema_version\":2,\"jq\":")
  sb.write_string(jq.to_string())
  sb.write_string(",\"active\":")
  sb.write_string(active.to_string())
  sb.write_string(",\"sessions\":[")
  for i, s in sessions {
    if i > 0 {
      sb.write_string(",")
    }
    desktop_session_json(sb, s)
  }
  sb.write_string("]}")
  sb.to_string()
}

///|
/// 落盘：**全量快照**（仅在压缩 / 迁移 / 关闭时调用）。
/// 原子写（tmp + MoveFileExW）保证中途崩溃不损坏 sessions.json；
/// 写完顺手清空增量日志并重置内存影子，保证「快照 + 日志」不重复计入。
fn desktop_save_sessions(sessions : Array[Session], active : Int) -> Unit {
  let path = g_sessions_write_path.val
  if path == "" {
    return
  }
  let ok = @mooncoder.js_write_file_atomic_checked(
    path,
    desktop_serialize_sessions(sessions, active, jq=g_journal_seq.val),
  )
  if !ok {
    @mooncoder.log_append("保存会话快照失败（保留原文件与增量日志）: " + path)
    return
  }
  let jp = desktop_journal_path()
  if jp != "" {
    // 用「写空」而不是删除：删除可能因文件被占用失败，一旦失败就会在重放时
    // 二次应用增量（正文重复）。写空失败也没关系：快照里的 jq 会让重放跳过旧行。
    if !@mooncoder.js_write_file_atomic_checked(jp, "") {
      @mooncoder.log_append("清空增量日志失败（下次重放会按 jq 幂等跳过）: " + jp)
    }
  }
  g_journal_ops.val = 0
  desktop_shadow_rebuild(sessions, active)
}

// ---------------------------------------------------------------------------
// 增量持久化：快照 + 追加日志
//
// 背景：以前每次落盘都把整个 sessions.json 重新序列化 + 原子替换，一条 3 万字的
// 会话聊上几十轮，每 3 秒就要重写上百 KB 并做一次 rename。改成：
//
//   mooncoder-sessions.json          全量快照（schema v2，格式不变，旧版可读）
//   mooncoder-sessions.json.journal  追加式 JSONL，一次落盘只写变化的那几行
//
// 日志操作（每行一个 JSON 对象，o = 操作码）：
//   x  整会话覆盖   {"o":"x","s":{...session...}}
//   a  追加消息     {"o":"a","s":sid,"m":{...msg...}}
//   p  追加增量     {"o":"p","s":sid,"i":mid,"t":"正文后缀","r":"思考后缀"}
//   r  整条替换     {"o":"r","s":sid,"m":{...msg...}}
//   m  会话元信息   {"o":"m","s":sid,"title":..,"wd":..,"sm":..,"cu":..,"ag":..,"pa":..,"in":..}
//   d  删除会话     {"o":"d","s":sid}
//   v  当前会话     {"o":"v","v":idx}
//
// 追加写是 O(增量)；日志超过阈值（或操作数超限）时做一次压缩：
// 重写快照 + 删日志，回到「空日志」状态。
// ---------------------------------------------------------------------------

///|
/// 落盘消息影子：只记「已经写进文件的那部分」，用于算增量。
priv struct PersistMsg {
  mid : Int
  tlen : Int // 已落盘正文长度（UTF-16 单元，与 String::length 一致）
  rlen : Int // 已落盘思考过程长度
  ttail : String // 已落盘正文的尾部指纹（检测「被改写」而非追加）
  rtail : String
  /// 正文/思考过程的 32 位内容摘要：长度与尾部都不变、只有中间被改写时，
  /// 单靠长度+尾部会漏判（审计 P1-3）。
  thash : Int
  rhash : Int
  sr : Bool
  st : Bool
  tlog : Int // 已落盘工具日志条数
  dhash : Int // 已落盘 diffs 内容指纹
}

///|
priv struct PersistSession {
  fp : String // 元信息指纹（标题/工作区/摘要/父会话/集成键；`generating` 不落盘）
  msgs : Array[PersistMsg]
}

///|
/// 已落盘状态的内存影子。加载后立即重建，之后每次增量写只更新它。
let g_persist_shadow : Ref[Map[Int, PersistSession]] = Ref(Map([]))

///|
/// 会话 id 顺序（判断是否需要重排；正常只会在末尾追加）。
let g_persist_order : Ref[Array[Int]] = Ref([])

///|
/// 上次落盘的 active 下标（-1 = 未知）。
let g_persist_active : Ref[Int] = Ref(-1)

///|
/// 当前日志里累计的操作条数（超过阈值就压缩）。
let g_journal_ops : Ref[Int] = Ref(0)

///|
/// 日志行序号（单调递增）。快照里记录已包含的最大序号 `jq`，重放时跳过
/// `q <= jq` 的行，从而让「快照写完、日志清空前崩溃」也不会重复应用增量
/// （审计 P1-3）。
let g_journal_seq : Ref[Int] = Ref(0)

///|
/// 日志超过这个字节数就压缩（约 256 KB，正常几百轮对话才会到）。
const JOURNAL_COMPACT_BYTES : Int = 262144

///|
/// 日志操作条数上限（防止小改动堆积成海量行）。
const JOURNAL_COMPACT_OPS : Int = 600

///|
/// 尾部指纹长度：够短（比对便宜）又够长（能识别改写）。
const PERSIST_TAIL_N : Int = 32

///|
fn desktop_journal_path() -> String {
  let p = g_sessions_write_path.val
  if p == "" {
    ""
  } else {
    p + ".journal"
  }
}

///|
fn desktop_persist_tail(s : String) -> String {
  let n = s.length()
  if n == 0 {
    ""
  } else if n <= PERSIST_TAIL_N {
    s
  } else {
    @mooncoder.js_substr(s, n - PERSIST_TAIL_N, PERSIST_TAIL_N)
  }
}

///|
/// 思考过程落盘时会被截断；影子长度必须按**截断后**的长度记，
/// 否则增量里的后缀会和快照语义不一致。
fn desktop_persist_reasoning(m : ChatMsg) -> String {
  if m.reasoning == "" {
    ""
  } else {
    desktop_persist_truncate(m.reasoning, REASONING_PERSIST_CAP)
  }
}

///|
fn desktop_session_meta_fp(s : Session) -> String {
  s.title +
  "\u0001" +
  s.workdir +
  "\u0001" +
  s.summary +
  "\u0001" +
  s.compressed_upto.to_string() +
  "\u0001" +
  s.agent_name +
  "\u0001" +
  s.parent.to_string() +
  "\u0001" +
  s.integration
}

///|
/// 内容摘要：用于发现「长度相同、尾部相同但中间被改写」的情况。
fn desktop_persist_digest(s : String) -> Int {
  Hash::hash(s).to_int()
}

///|
fn desktop_session_shadow(s : Session) -> PersistSession {
  let msgs : Array[PersistMsg] = []
  for m in s.msgs {
    let r = desktop_persist_reasoning(m)
    msgs.push(PersistMsg::{
      mid: m.mid,
      tlen: m.text.length(),
      rlen: r.length(),
      ttail: desktop_persist_tail(m.text),
      rtail: desktop_persist_tail(r),
      thash: desktop_persist_digest(m.text),
      rhash: desktop_persist_digest(r),
      sr: m.show_reasoning,
      st: m.show_tools,
      tlog: m.tool_log.length(),
      dhash: desktop_diff_fingerprint(m.diffs),
    })
  }
  PersistSession::{ fp: desktop_session_meta_fp(s), msgs }
}

///|
fn desktop_shadow_rebuild(sessions : Array[Session], active : Int) -> Unit {
  let m : Map[Int, PersistSession] = Map([])
  let ids : Array[Int] = []
  for s in sessions {
    m.set(s.id, desktop_session_shadow(s))
    ids.push(s.id)
  }
  g_persist_shadow.val = m
  g_persist_order.val = ids
  g_persist_active.val = active
}

///|
/// 只更新影子里的单个会话（增量写成功后调用，避免整轮重建）。
fn desktop_shadow_update(sessions : Array[Session], active : Int) -> Unit {
  let m = g_persist_shadow.val
  let ids : Array[Int] = []
  for s in sessions {
    m.set(s.id, desktop_session_shadow(s))
    ids.push(s.id)
  }
  // 被删掉的会话从影子里移除
  let stale : Array[Int] = []
  for k, _ in m {
    let mut alive = false
    for s in sessions {
      if s.id == k {
        alive = true
      }
    }
    if !alive {
      stale.push(k)
    }
  }
  for k in stale {
    m.remove(k)
  }
  g_persist_order.val = ids
  g_persist_active.val = active
}

///|
fn desktop_ids_prefix_ok(order : Array[Int], ids : Array[Int]) -> Bool {
  if order.length() > ids.length() {
    return false
  }
  let mut i = 0
  let mut ok = true
  while i < order.length() && ok {
    if order[i] != ids[i] {
      ok = false
    }
    i += 1
  }
  ok
}

///|
/// 写入本行的序号字段（调用方已写好对象主体，这里补 `,"q":N}` + 换行）。
fn desktop_journal_write_q(sb : StringBuilder) -> Unit {
  g_journal_seq.val += 1
  sb.write_string(",\"q\":")
  sb.write_string(g_journal_seq.val.to_string())
  sb.write_string("}\n")
}

///|
fn desktop_journal_write_x(sb : StringBuilder, s : Session) -> Unit {
  sb.write_string("{\"o\":\"x\",\"s\":")
  desktop_session_json(sb, s)
  desktop_journal_write_q(sb)
}

///|
fn desktop_journal_write_a(sb : StringBuilder, s : Session, m : ChatMsg) -> Unit {
  sb.write_string("{\"o\":\"a\",\"s\":")
  sb.write_string(s.id.to_string())
  sb.write_string(",\"m\":")
  desktop_msg_json(sb, m)
  desktop_journal_write_q(sb)
}

///|
fn desktop_journal_write_r(sb : StringBuilder, s : Session, m : ChatMsg) -> Unit {
  sb.write_string("{\"o\":\"r\",\"s\":")
  sb.write_string(s.id.to_string())
  sb.write_string(",\"m\":")
  desktop_msg_json(sb, m)
  desktop_journal_write_q(sb)
}

///|
fn desktop_journal_write_m(sb : StringBuilder, s : Session) -> Unit {
  sb.write_string("{\"o\":\"m\",\"s\":")
  sb.write_string(s.id.to_string())
  sb.write_string(",\"title\":")
  sb.write_string(@mooncoder.json_escape(s.title))
  sb.write_string(",\"wd\":")
  sb.write_string(@mooncoder.json_escape(s.workdir))
  sb.write_string(",\"sm\":")
  sb.write_string(@mooncoder.json_escape(s.summary))
  sb.write_string(",\"cu\":")
  sb.write_string(s.compressed_upto.to_string())
  sb.write_string(",\"ag\":")
  sb.write_string(@mooncoder.json_escape(s.agent_name))
  sb.write_string(",\"pa\":")
  sb.write_string(s.parent.to_string())
  sb.write_string(",\"in\":")
  sb.write_string(@mooncoder.json_escape(s.integration))
  desktop_journal_write_q(sb)
}

///|
fn desktop_journal_write_p(
  sb : StringBuilder,
  s : Session,
  m : ChatMsg,
  ps : PersistMsg,
) -> Unit {
  let r = desktop_persist_reasoning(m)
  sb.write_string("{\"o\":\"p\",\"s\":")
  sb.write_string(s.id.to_string())
  sb.write_string(",\"i\":")
  sb.write_string(m.mid.to_string())
  if m.text.length() > ps.tlen {
    sb.write_string(",\"t\":")
    sb.write_string(
      @mooncoder.json_escape(
        @mooncoder.js_substr(m.text, ps.tlen, m.text.length() - ps.tlen),
      ),
    )
  }
  if r.length() > ps.rlen {
    sb.write_string(",\"r\":")
    sb.write_string(
      @mooncoder.json_escape(@mooncoder.js_substr(r, ps.rlen, r.length() - ps.rlen)),
    )
  }
  if m.show_reasoning != ps.sr {
    sb.write_string(if m.show_reasoning { ",\"sr\":true" } else { ",\"sr\":false" })
  }
  if m.show_tools != ps.st {
    sb.write_string(if m.show_tools { ",\"st\":true" } else { ",\"st\":false" })
  }
  desktop_journal_write_q(sb)
}

///|
/// 增量落盘：只把「相对上次快照/日志的变化」追加到日志尾部。
///
/// 判据（任一不满足就退回整条 / 整会话重写，宁可多写几行也不能写错）：
/// 正文与思考过程都是**纯追加**（长度变长且尾部指纹一致）。
fn desktop_persist_incremental(sessions : Array[Session], active : Int) -> Unit {
  let jp = desktop_journal_path()
  if jp == "" {
    return
  }
  let ids : Array[Int] = []
  for s in sessions {
    ids.push(s.id)
  }
  // 第一次落盘 / 顺序被打乱：直接写快照，日志从零开始
  if g_persist_order.val.length() == 0 || !desktop_ids_prefix_ok(g_persist_order.val, ids) {
    desktop_save_sessions(sessions, active)
    return
  }
  let shadow = g_persist_shadow.val
  let sb = StringBuilder()
  let mut ops = 0
  for s in sessions {
    match shadow.get(s.id) {
      None => {
        desktop_journal_write_x(sb, s)
        ops += 1
      }
      Some(sh) => {
        if desktop_session_meta_fp(s) != sh.fp {
          desktop_journal_write_m(sb, s)
          ops += 1
        }
        // 消息条数变少 / 顺序变了（压缩、删除）→ 整会话重写
        let mut structural = s.msgs.length() < sh.msgs.length()
        if !structural {
          let mut i = 0
          while i < sh.msgs.length() && !structural {
            if i < s.msgs.length() && sh.msgs[i].mid != s.msgs[i].mid {
              structural = true
            }
            i += 1
          }
        }
        if structural {
          desktop_journal_write_x(sb, s)
          ops += 1
        } else {
          let mut j = 0
          while j < s.msgs.length() {
            let m = s.msgs[j]
            if j >= sh.msgs.length() {
              desktop_journal_write_a(sb, s, m)
              ops += 1
            } else {
              let ps = sh.msgs[j]
              let r = desktop_persist_reasoning(m)
              let tail_text = desktop_persist_tail(m.text)
              let tail_reason = desktop_persist_tail(r)
              let hash_text = desktop_persist_digest(m.text)
              let hash_reason = desktop_persist_digest(r)
              // 「可增量」= 内容原样不变，或真的只是尾部追加。
              // 长度相同但摘要不同（中间被改写）必须整条替换（审计 P1-3），
              // 否则 `p` 行没有后缀可写，改动会被静默丢弃。
              let text_ok = if m.text.length() == ps.tlen {
                hash_text == ps.thash
              } else {
                m.text.length() > ps.tlen && tail_text == ps.ttail
              }
              let reason_ok = if r.length() == ps.rlen {
                hash_reason == ps.rhash
              } else {
                r.length() > ps.rlen && tail_reason == ps.rtail
              }
              let dhash = desktop_diff_fingerprint(m.diffs)
              let tool_log_same = m.tool_log.length() == ps.tlog
              let diffs_same = dhash == ps.dhash
              let same_flags = m.show_reasoning == ps.sr &&
                m.show_tools == ps.st &&
                tool_log_same &&
                diffs_same
              // 长度相同但内容被换掉（重新生成 / 中间改写）也必须算变化，
              // 否则这条更新会静默丢失。内容摘要能覆盖「长度与尾部都不变、
              // 只有中间被改」的情况（审计 P1-3）。
              let changed = m.text.length() != ps.tlen ||
                r.length() != ps.rlen ||
                hash_text != ps.thash ||
                hash_reason != ps.rhash ||
                !same_flags
              if changed {
                // `p` 增量行不携带 tool_log / diffs：这两者变化时必须整条替换，
                // 否则重启重放后折叠区与 diff 卡片会丢失。
                if text_ok && reason_ok && tool_log_same && diffs_same {
                  desktop_journal_write_p(sb, s, m, ps)
                } else {
                  desktop_journal_write_r(sb, s, m)
                }
                ops += 1
              }
            }
            j += 1
          }
        }
      }
    }
  }
  // 删除的会话
  for sid in g_persist_order.val {
    let mut alive = false
    for s in sessions {
      if s.id == sid {
        alive = true
      }
    }
    if !alive {
      sb.write_string("{\"o\":\"d\",\"s\":")
      sb.write_string(sid.to_string())
      desktop_journal_write_q(sb)
      ops += 1
    }
  }
  // 当前会话
  if active != g_persist_active.val {
    sb.write_string("{\"o\":\"v\",\"v\":")
    sb.write_string(active.to_string())
    desktop_journal_write_q(sb)
    ops += 1
  }
  if ops == 0 {
    return
  }
  if !@mooncoder.js_append_file(jp, sb.to_string()) {
    // 追加失败（磁盘满 / 文件被占）：退回全量快照，至少不丢数据
    desktop_save_sessions(sessions, active)
    return
  }
  g_journal_ops.val += ops
  desktop_shadow_update(sessions, active)
  let size = @mooncoder.js_path_size(jp)
  if g_journal_ops.val >= JOURNAL_COMPACT_OPS || size > JOURNAL_COMPACT_BYTES {
    desktop_save_sessions(sessions, active)
  }
}

///|
/// 从 JSON 对象里读一个受范围约束的整数。
/// 损坏文件里的 id/active 可能是 1e300、负数或 NaN 边界值，直接 to_int 会
/// 饱和/溢出，后续下标或自增就可能越界；统一走这里做有限性 + 范围校验。
fn desktop_json_int_in(
  mm : Map[String, @json.Json],
  key : String,
  default : Int,
  min : Int,
  max : Int,
) -> Int {
  match mm.get(key) {
    Some(@json.Number(n, ..)) =>
      if n >= min.to_double() && n <= max.to_double() {
        n.to_int()
      } else {
        default
      }
    _ => default
  }
}

///|
/// 限制最大嵌套深度的轻量预检：@json.parse 递归下降，损坏文件里几千层
/// `[[[[...` 会直接栈溢出把进程带走，进解析器前先拦掉。
fn desktop_json_depth_ok(content : String, max_depth : Int) -> Bool {
  let mut depth = 0
  let mut in_str = false
  let mut escaped = false
  for ch in content {
    let c = ch.to_int()
    if in_str {
      if escaped {
        escaped = false
      } else if c == 0x5C {
        escaped = true
      } else if c == 0x22 {
        in_str = false
      }
    } else if c == 0x22 {
      in_str = true
    } else if c == 0x7B || c == 0x5B {
      depth += 1
      if depth > max_depth {
        return false
      }
    } else if c == 0x7D || c == 0x5D {
      if depth > 0 {
        depth -= 1
      }
    }
  }
  true
}

///|
/// 损坏文件防护上限（防御性兜底，正常会话远达不到）：
/// 超大文件 / 超多会话 / 单会话超多消息 / 异常 id。
const MAX_SESSIONS_FILE_BYTES : Int = 64 * 1024 * 1024
const MAX_JOURNAL_FILE_BYTES : Int = 32 * 1024 * 1024
const MAX_SESSIONS_LOAD : Int = 2000
const MAX_MSGS_PER_SESSION_LOAD : Int = 20000
const MAX_SESSION_ID : Int = 2000000000
const MAX_JSON_DEPTH : Int = 200

///|
fn desktop_map_has_int(m : Map[Int, Bool], key : Int) -> Bool {
  match m.get(key) {
    Some(_) => true
    None => false
  }
}

///|
/// 校验并修复会话数组必须满足的图不变量（加载快照 / 重放日志之后都调用）：
///   - 会话 id 必须是正数且唯一（重复 / 非法 id 重新发号）
///   - 消息 mid 在会话内唯一且为正
///   - parent 必须指向存在的会话、不能指向自己、不能成环
///   - compressed_upto 必须落在 [0, msgs.length()]
/// 损坏的 sessions.json 一旦带出自环/环/重复 id，侧栏树递归会无限递归，
/// 启动阶段直接卡死在首帧之前（表现为窗口黑屏、程序僵死）。
fn desktop_sanitize_sessions(sessions : Array[Session]) -> Bool {
  let mut changed = false
  // 1) 先找最大合法 id，保证新分配的 id 不与已有合法 id 冲突。
  let mut max_id = 0
  for s in sessions {
    if s.id > max_id && s.id <= MAX_SESSION_ID {
      max_id = s.id
    }
  }
  if g_session_id_next.val <= max_id || g_session_id_next.val <= 0 ||
    g_session_id_next.val > MAX_SESSION_ID {
    g_session_id_next.val = if max_id < MAX_SESSION_ID { max_id + 1 } else { 1 }
  }
  // 2) 非法 / 重复 id 重新发号，并保证发号器始终大于所有已用 id。
  let seen : Map[Int, Bool] = Map([])
  for s in sessions {
    let bad_id = s.id <= 0 || s.id > MAX_SESSION_ID || desktop_map_has_int(seen, s.id)
    if bad_id {
      let mut nid = g_session_id_next.val
      let mut tries = 0
      while (nid <= 0 || nid > MAX_SESSION_ID || desktop_map_has_int(seen, nid)) &&
        tries < 1000000 {
        nid += 1
        if nid > MAX_SESSION_ID {
          nid = 1
        }
        tries += 1
      }
      s.id = nid
      changed = true
    }
    seen.set(s.id, true)
    if s.id >= g_session_id_next.val && s.id < MAX_SESSION_ID {
      g_session_id_next.val = s.id + 1
    }
  }
  // 保证后续 desktop_session_new 发出的 id 一定未被占用（含 id 恰好为上限的情况）。
  let mut next_id = g_session_id_next.val
  if next_id <= 0 || next_id > MAX_SESSION_ID {
    next_id = 1
  }
  let mut id_tries = 0
  while desktop_map_has_int(seen, next_id) && id_tries < 1000000 {
    next_id += 1
    if next_id > MAX_SESSION_ID {
      next_id = 1
    }
    id_tries += 1
  }
  g_session_id_next.val = next_id
  // 3) parent 指向不存在的会话 / 自己 → 归零。
  for s in sessions {
    if s.parent != 0 && (s.parent == s.id || !desktop_map_has_int(seen, s.parent)) {
      s.parent = 0
      changed = true
    }
  }
  // 4) 打断所有父链环：沿 parent 最多走 n 步仍到不了 0，说明所在链成环，
  //    把当前节点的 parent 归零即可打破环（后续节点再走就会正常终止）。
  let n = sessions.length()
  for s in sessions {
    if s.parent != 0 {
      let mut cur = s.parent
      let mut hops = 0
      let mut reaches_root = false
      while hops <= n {
        if cur == 0 {
          reaches_root = true
          break
        }
        match desktop_session_by_id(sessions, cur) {
          Some(p) => {
            cur = p.parent
            hops += 1
          }
          None => {
            reaches_root = true
            break
          }
        }
      }
      if !reaches_root {
        s.parent = 0
        changed = true
      }
    }
  }
  // 5) 消息 mid 去重 + compressed_upto 夹紧。
  for s in sessions {
    let seen_mid : Map[Int, Bool] = Map([])
    for m in s.msgs {
      if m.mid <= 0 || desktop_map_has_int(seen_mid, m.mid) {
        m.mid = desktop_next_mid()
        changed = true
      }
      seen_mid.set(m.mid, true)
      desktop_note_mid(m.mid)
    }
    if s.compressed_upto < 0 {
      s.compressed_upto = 0
      changed = true
    } else if s.compressed_upto > MAX_SESSION_ID {
      s.compressed_upto = MAX_SESSION_ID
      changed = true
    }
    // 工作目录会被拼进系统调用 / 显示在侧栏：异常超长或含 NUL 直接丢弃。
    if s.workdir.length() > 4096 || s.workdir.contains("\u0000") {
      s.workdir = ""
      changed = true
    }
  }
  changed
}

///|
/// 解析单条消息 JSON 对象。
///
/// **快照解析与增量日志重放共用这一份实现**——两条读取路径的字段默认值一旦
/// 分叉，重启时「刚写进去的消息」和「快照里的旧消息」就会呈现不同结果。
fn desktop_msg_from_map(mm : Map[String, @json.Json]) -> ChatMsg {
  let mut role = "sys"
  let mut text = ""
  // 老会话文件没有 mid：读回后补发新号（保证加载后
  // 立即可以参与稳定寻址，且不与新消息撞号）。
  let mid = desktop_json_int_in(mm, "mid", 0, 1, MAX_SESSION_ID)
  if mid > 0 {
    desktop_note_mid(mid)
  }
  match mm.get("role") {
    Some(@json.String(s)) => role = s
    _ => ()
  }
  match mm.get("text") {
    Some(@json.String(s)) => text = s
    _ => ()
  }
  let mut agent = ""
  match mm.get("agent") {
    Some(@json.String(s)) => agent = s
    _ => ()
  }
  // 思考过程 / 工具调用折叠区（老会话文件没有这两个字段，
  // 缺省即为空，与旧行为一致）。
  let mut reasoning = ""
  match mm.get("reasoning") {
    Some(@json.String(s)) => reasoning = s
    _ => ()
  }
  let mut show_reasoning = false
  match mm.get("show_reasoning") {
    Some(@json.True) => show_reasoning = true
    Some(@json.Number(n, ..)) => show_reasoning = n != 0.0
    _ => ()
  }
  let tool_log : Array[String] = []
  match mm.get("tool_log") {
    Some(@json.Array(items)) =>
      for it in items {
        match it {
          @json.String(s) => tool_log.push(s)
          _ => ()
        }
      }
    _ => ()
  }
  let mut show_tools = true
  match mm.get("show_tools") {
    Some(@json.False) => show_tools = false
    Some(@json.Number(n, ..)) => show_tools = n != 0.0
    _ => ()
  }
  let diffs : Array[FileDiff] = []
  match mm.get("diffs") {
    Some(@json.Array(items)) =>
      for it in items {
        if diffs.length() >= DIFF_MAX_PER_MSG {
          break
        }
        match desktop_diff_from_json(it) {
          Some(d) => diffs.push(d)
          None => ()
        }
      }
    _ => ()
  }
  let cm = if agent != "" {
    if mid > 0 {
      desktop_msg_loaded(mid, "ai", text, agent)
    } else {
      desktop_agent_msg(agent, text)
    }
  } else if mid > 0 {
    desktop_msg_loaded(mid, role, text, "")
  } else {
    desktop_msg(role, text)
  }
  cm.reasoning = reasoning
  cm.show_reasoning = show_reasoning
  for entry in tool_log {
    cm.tool_log.push(entry)
  }
  cm.show_tools = show_tools
  for d in diffs {
    cm.diffs.push(d)
  }
  cm
}

///|
/// 解析单个会话 JSON 对象（快照里的条目 / 增量日志的 `x` 操作共用）。
/// `order_hint` 只用于 created 缺失时编造一个递增的兜底时间。
fn desktop_session_from_map(
  sm : Map[String, @json.Json],
  order_hint : Int,
) -> Session {
  let mut title = "新会话"
  match sm.get("title") {
    Some(@json.String(s)) => title = s
    _ => ()
  }
  // 会话 id：持久化以保证父子会话关系在重启后仍然有效。
  // 非法值（<=0 / 超大 / 非数字）先按新会话发号，加载末尾统一去重。
  let mut sid = 0
  match sm.get("id") {
    Some(@json.Number(n, ..)) =>
      if n >= 1.0 && n <= MAX_SESSION_ID.to_double() {
        sid = n.to_int()
      }
    _ => ()
  }
  if sid <= 0 {
    sid = g_session_id_next.val
    if sid <= 0 || sid > MAX_SESSION_ID {
      sid = 1
    }
    g_session_id_next.val = if sid < MAX_SESSION_ID { sid + 1 } else { 1 }
  } else if sid >= g_session_id_next.val && sid < MAX_SESSION_ID {
    g_session_id_next.val = sid + 1
  }
  let parent = desktop_json_int_in(sm, "parent", 0, 0, MAX_SESSION_ID)
  let mut agent_name = ""
  match sm.get("agent") {
    Some(@json.String(s)) => agent_name = s
    _ => ()
  }
  let mut summary = ""
  match sm.get("summary") {
    Some(@json.String(s)) => summary = s
    _ => ()
  }
  let compressed_upto = desktop_json_int_in(sm, "compressed_upto", 0, 0, MAX_SESSION_ID)
  let mut created = 0.0
  match sm.get("created") {
    Some(@json.Number(n, ..)) =>
      if n >= 0.0 && n <= 1.0e16 {
        created = n
      }
    _ => ()
  }
  let mut workdir = ""
  match sm.get("workdir") {
    Some(@json.String(s)) => workdir = s
    _ => ()
  }
  let mut integration = ""
  match sm.get("integration") {
    Some(@json.String(s)) => integration = s
    _ => ()
  }
  let msgs : Array[ChatMsg] = []
  match sm.get("msgs") {
    Some(@json.Array(ms)) =>
      for m in ms {
        match m {
          @json.Object(mm) => msgs.push(desktop_msg_from_map(mm))
          _ => ()
        }
      }
    _ => ()
  }
  let created_ok = desktop_sanitize_created(
    created,
    @mooncoder.js_now_ms() - (order_hint + 1).to_double() * 60000.0,
  )
  Session::{
    title,
    msgs,
    id: sid,
    generating: false,
    stop_requested: false,
    parent,
    agent_name,
    summary,
    compressed_upto,
    created: created_ok,
    workdir,
    integration,
  }
}

///|
/// 解析会话文件内容（纯函数：不做文件 I/O，便于单测往返 / 迁移）。
/// 字段缺失按默认值处理；未识别的字段忽略（向前兼容更高版本的文件）。
/// 返回 (sessions, active, valid)：valid = 顶层是合法 JSON 对象且带 sessions 数组。
fn desktop_parse_sessions_checked(
  content : String,
) -> (Array[Session], Int, Bool) {
  let sessions : Array[Session] = []
  let mut active = 0
  let mut valid = false
  // 文件版本：v1 无该字段（created 可能是开机毫秒），当前写盘 v2。
  let mut schema_version = 1
  if !content.has_prefix("ERROR") &&
    desktop_json_depth_ok(content, MAX_JSON_DEPTH) {
    let parsed : @json.Json? = try {
      Some(@json.parse(content))
    } catch {
      _ => None
    }
    match parsed {
      Some(@json.Object(map)) => {
        active = desktop_json_int_in(map, "active", 0, 0, MAX_SESSION_ID)
        // v1（无该字段）= created 可能是开机毫秒、无 reasoning/tool_log；
        // v2 = 当前格式。更高版本按当前字段尽力解析。
        schema_version = desktop_json_int_in(
          map,
          "schema_version",
          1,
          0,
          MAX_SESSION_ID,
        )
        match map.get("sessions") {
          Some(@json.Array(items)) => {
            valid = true
            for it in items {
              if sessions.length() >= MAX_SESSIONS_LOAD {
                break
              }
              match it {
                @json.Object(sm) =>
                  sessions.push(desktop_session_from_map(sm, sessions.length()))
                _ => ()
              }
            }
          }
          _ => ()
        }
      }
      _ => ()
    }
  }
  @mooncoder.log_debug(
    "parse sessions: schema_version=\{schema_version} n=\{sessions.length()} valid=\{valid}",
  )
  (sessions, active, valid)
}

///|
/// 重放增量日志：把日志行依次应用到已解析的快照上，返回最终 active 下标。
///
/// 容错优先：崩溃可能留下写了一半的末行，解析失败的行直接跳过——
/// 少一行增量远好于整个会话文件读不出来。
fn desktop_apply_journal_ex(
  content : String,
  sessions : Array[Session],
  active0 : Int,
  base~ : Int = 0,
) -> (Int, Bool) {
  let mut active = active0
  let mut applied = 0
  let mut had_bad = false
  for raw in content.split("\n") {
    let line = raw.trim().to_owned()
    if line == "" {
      continue
    }
    if !desktop_json_depth_ok(line, MAX_JSON_DEPTH) {
      had_bad = true
      continue
    }
    let parsed : @json.Json? = try {
      Some(@json.parse(line))
    } catch {
      _ => None
    }
    match parsed {
      Some(@json.Object(map)) => {
        // 序号幂等：快照已经包含的日志行不再重放（审计 P1-3）。
        let q = desktop_json_int_in(map, "q", -1, 0, MAX_SESSION_ID)
        if q >= 0 && q <= base {
          continue
        }
        if q > g_journal_seq.val {
          g_journal_seq.val = q
        }
        let mut op = ""
        match map.get("o") {
          Some(@json.String(s)) => op = s
          _ => ()
        }
        if op == "v" {
          active = desktop_json_int_in(map, "v", active, 0, MAX_SESSION_ID)
          applied += 1
        } else if op == "d" {
          let sid = desktop_json_int_in(map, "s", -1, 0, MAX_SESSION_ID)
          if sid >= 0 {
            let mut idx = -1
            for i, s in sessions {
              if s.id == sid && idx < 0 {
                idx = i
              }
            }
            if idx >= 0 {
              ignore(sessions.remove(idx))
            }
          }
          applied += 1
        } else if op == "x" {
          match map.get("s") {
            Some(@json.Object(sm)) => {
              let ns = desktop_session_from_map(sm, sessions.length())
              let mut replaced = false
              for i, old in sessions {
                if old.id == ns.id && !replaced {
                  sessions[i] = ns
                  replaced = true
                }
              }
              if !replaced && sessions.length() < MAX_SESSIONS_LOAD {
                sessions.push(ns)
              }
            }
            _ => ()
          }
          applied += 1
        } else if op == "a" || op == "r" {
          let sid = desktop_json_int_in(map, "s", -1, 0, MAX_SESSION_ID)
          match map.get("m") {
            Some(@json.Object(mm)) =>
              if sid >= 0 {
                let msg = desktop_msg_from_map(mm)
                match desktop_session_by_id(sessions, sid) {
                  Some(s) =>
                    if op == "a" {
                      if s.msgs.length() < MAX_MSGS_PER_SESSION_LOAD {
                        s.msgs.push(msg)
                      }
                    } else {
                      let mut hit = false
                      for i, old in s.msgs {
                        if old.mid == msg.mid && !hit {
                          s.msgs[i] = msg
                          hit = true
                        }
                      }
                      if !hit {
                        s.msgs.push(msg)
                      }
                    }
                  None => ()
                }
              }
            _ => ()
          }
          applied += 1
        } else if op == "p" {
          let sid = desktop_json_int_in(map, "s", -1, 0, MAX_SESSION_ID)
          let mid = desktop_json_int_in(map, "i", -1, 0, MAX_SESSION_ID)
          if sid >= 0 && mid >= 0 {
            match desktop_session_by_id(sessions, sid) {
              Some(s) =>
                for m in s.msgs {
                  if m.mid == mid {
                    match map.get("t") {
                      Some(@json.String(d)) => m.text = m.text + d
                      _ => ()
                    }
                    match map.get("r") {
                      Some(@json.String(d)) => m.reasoning = m.reasoning + d
                      _ => ()
                    }
                    match map.get("sr") {
                      Some(@json.True) => m.show_reasoning = true
                      Some(@json.False) => m.show_reasoning = false
                      _ => ()
                    }
                    match map.get("st") {
                      Some(@json.True) => m.show_tools = true
                      Some(@json.False) => m.show_tools = false
                      _ => ()
                    }
                  }
                }
              None => ()
            }
          }
          applied += 1
        } else if op == "m" {
          let sid = desktop_json_int_in(map, "s", -1, 0, MAX_SESSION_ID)
          if sid >= 0 {
            match desktop_session_by_id(sessions, sid) {
              Some(s) => {
                match map.get("title") {
                  Some(@json.String(v)) => s.title = v
                  _ => ()
                }
                match map.get("wd") {
                  Some(@json.String(v)) => s.workdir = v
                  _ => ()
                }
                match map.get("sm") {
                  Some(@json.String(v)) => s.summary = v
                  _ => ()
                }
                match map.get("cu") {
                  Some(@json.Number(n, ..)) =>
                    if n >= 0.0 && n <= MAX_SESSION_ID.to_double() {
                      s.compressed_upto = n.to_int()
                    }
                  _ => ()
                }
                match map.get("ag") {
                  Some(@json.String(v)) => s.agent_name = v
                  _ => ()
                }
                match map.get("pa") {
                  Some(@json.Number(n, ..)) =>
                    if n >= 0.0 && n <= MAX_SESSION_ID.to_double() {
                      s.parent = n.to_int()
                    }
                  _ => ()
                }
                match map.get("in") {
                  Some(@json.String(v)) => s.integration = v
                  _ => ()
                }
                s.generating = false
              }
              None => ()
            }
          }
          applied += 1
        }
      }
      _ => had_bad = true
    }
  }
  if applied > 0 {
    @mooncoder.log_debug(
      "replay journal: applied=\{applied} sessions=\{sessions.length()} active=\{active}",
    )
  }
  (active, had_bad)
}

///|
/// 从快照文本里读顶层 `"jq":N`（序列化器固定写在第二个字段）。
/// 用户文本里的 `"jq":` 会被 JSON 转义成 `\"jq\":`，不会误匹配。
fn desktop_snapshot_jq(content : String) -> Int {
  let needle = "\"jq\":"
  match content.find(needle) {
    Some(i) => {
      let rest = content[i + needle.length():]
      let mut value = 0.0
      let mut digits = 0
      for ch in rest {
        if ch >= '0' && ch <= '9' {
          if digits >= 10 {
            return MAX_SESSION_ID
          }
          value = value * 10.0 + (ch.to_int() - '0'.to_int()).to_double()
          digits = digits + 1
        } else {
          break
        }
      }
      if digits == 0 {
        0
      } else if value > MAX_SESSION_ID.to_double() {
        MAX_SESSION_ID
      } else {
        value.to_int()
      }
    }
    None => 0
  }
}

///|
/// 读取会话文件；任何异常（文件缺失 / 解析失败 / 损坏 / 超限 / 全部条目损坏）
/// 都回落为一个可用的会话，绝不崩溃或卡死。
fn desktop_load_sessions() -> (Array[Session], Int) {
  let path = g_sessions_path.val
  let sessions : Array[Session] = []
  let mut active = 0
  let mut snapshot_ok = false
  let mut snapshot_content = ""
  let mut need_repair = false
  let mut snapshot_existed = false
  if path != "" && @mooncoder.js_path_exists(path) {
    snapshot_existed = true
    let size = @mooncoder.js_path_size(path)
    if size > MAX_SESSIONS_FILE_BYTES {
      @mooncoder.log_append(
        "sessions.json 过大（\{size} 字节），按损坏处理并重建: " + path,
      )
      need_repair = true
    } else {
      let content = @mooncoder.js_read_file(path)
      if !content.has_prefix("ERROR") {
        let (ss, aa, ok) = desktop_parse_sessions_checked(content)
        if ok {
          for s in ss {
            sessions.push(s)
          }
          active = aa
          snapshot_ok = true
          snapshot_content = content
        }
      }
      if !snapshot_ok {
        @mooncoder.log_append("sessions.json 损坏或无法解析，尝试恢复/重建: " + path)
        need_repair = true
      }
    }
  }
  // 主文件损坏 / 缺失时，尝试上一次原子写残留的 .tmp（写 tmp 后、rename 前崩溃）。
  if !snapshot_ok && path != "" {
    let tmp = path + ".tmp"
    if @mooncoder.js_path_exists(tmp) &&
      @mooncoder.js_path_size(tmp) <= MAX_SESSIONS_FILE_BYTES {
      let tc = @mooncoder.js_read_file(tmp)
      if !tc.has_prefix("ERROR") {
        let (ss, aa, ok) = desktop_parse_sessions_checked(tc)
        if ok {
          for s in ss {
            sessions.push(s)
          }
          active = aa
          snapshot_ok = true
          snapshot_content = tc
          need_repair = true
          @mooncoder.log_append("已从 sessions.json.tmp 恢复会话快照")
        }
      }
    }
  }
  // 快照里已经应用过的日志序号：重放时跳过，避免崩溃窗口造成重复消息。
  let base = if snapshot_ok {
    desktop_snapshot_jq(snapshot_content)
  } else {
    0
  }
  g_journal_seq.val = base
  // 快照之后可能还有增量日志：按顺序重放，等价于「最近一次落盘」的状态。
  let jp = desktop_journal_path()
  let mut journal_exists = false
  if jp != "" && @mooncoder.js_path_exists(jp) {
    journal_exists = true
    let jsize = @mooncoder.js_path_size(jp)
    if jsize > MAX_JOURNAL_FILE_BYTES {
      @mooncoder.log_append(
        "增量日志过大（\{jsize} 字节），忽略并重建快照: " + jp,
      )
      need_repair = true
    } else {
      let journal = @mooncoder.js_read_file(jp)
      if journal.has_prefix("ERROR") {
        need_repair = true
      } else {
        let (new_active, had_bad) = desktop_apply_journal_ex(
          journal,
          sessions,
          active,
          base~,
        )
        active = new_active
        if had_bad {
          @mooncoder.log_append("增量日志含损坏行，已跳过并重建快照: " + jp)
          need_repair = true
        }
      }
    }
  }
  // 重放日志后再次修复图不变量（parent 环 / 重复 id / mid 等）。
  if desktop_sanitize_sessions(sessions) {
    need_repair = true
  }
  if sessions.length() == 0 {
    sessions.push(desktop_session_new("新会话", 0, "", ""))
    active = 0
    if snapshot_existed && !snapshot_ok {
      need_repair = true
    }
  }
  if active < 0 || active >= sessions.length() {
    active = sessions.length() - 1
  }
  // 影子必须跟着加载结果重建，否则第一次增量写会把整份数据再写一遍。
  desktop_shadow_rebuild(sessions, active)
  // 损坏的旧快照先改名隔离（保留现场），再写一份干净快照，避免下次启动重复报错。
  if need_repair && !snapshot_ok && snapshot_existed && path != "" &&
    @mooncoder.js_path_exists(path) {
    let backup = path + ".corrupt"
    if @mooncoder.js_rename_file(path, backup) {
      @mooncoder.log_append("已备份损坏的会话文件到: " + backup)
    }
  }
  // 有损坏 / 需要修复 / 只有日志还没有快照时，立刻补一份快照并清空日志。
  if need_repair || (!snapshot_ok && journal_exists && path != "") {
    desktop_save_sessions(sessions, active)
  }
  (sessions, active)
}

///|
priv struct ChatMsg {
  /// 会话内稳定的消息编号（审计 P1）。流式回调以前按数组下标写回，会话被
  /// 压缩（msgs 被重建）或消息被裁剪后下标就指向别的消息；改成 mid 寻址后
  /// 写不中就直接丢弃，永远不会写错位置。
  mut mid : Int
  role : String // "user" | "ai" | "sys"
  mut text : String
  mut reasoning : String // streaming 思考链（GLM reasoning_content）
  mut show_reasoning : Bool
  tool_log : Array[String] // 工具调用折叠区条目
  tool_open : Map[Int, Bool] // 单条工具执行结果是否展开（下标 → 展开；缺省折叠，仅内存态）
  mut show_tools : Bool
  mut agent : String // 多 Agent 协同时的子 Agent 名称（空 = 普通消息）
  diffs : Array[FileDiff] // 本轮 write_file/edit 产生的文件改动（可展开查看）
}

///|
/// 消息编号发号器：进程内单调递增，不跨会话复用，所以「会话 id + mid」
/// 全局唯一（比会话内自增更容易在日志里定位）。
let g_msg_mid_next : Ref[Int] = Ref(1)

///|
fn desktop_next_mid() -> Int {
  let v = g_msg_mid_next.val
  g_msg_mid_next.val = v + 1
  v
}

///|
/// 从持久化文件读回 mid 时把发号器推到该值之后，避免后续新建消息复用旧号。
fn desktop_note_mid(mid : Int) -> Unit {
  if mid >= g_msg_mid_next.val {
    g_msg_mid_next.val = mid + 1
  }
}

///|
/// Full-value ChatMsg constructor with defaults for old persisted data.
fn desktop_msg(role : String, text : String) -> ChatMsg {
  {
    mid: desktop_next_mid(),
    role,
    text,
    reasoning: "",
    show_reasoning: false,
    tool_log: [],
    tool_open: Map([]),
    show_tools: true,
    agent: "",
    diffs: [],
  }
}

///|
/// Message authored by one sub-agent of the collaboration pipeline. The agent
/// label is rendered above the bubble so each sub-agent transcript can be read
/// separately (planner / executor / verifier / fixer / reviewer).
fn desktop_agent_msg(agent : String, text : String) -> ChatMsg {
  {
    mid: desktop_next_mid(),
    role: "ai",
    text,
    reasoning: "",
    show_reasoning: false,
    tool_log: [],
    tool_open: Map([]),
    show_tools: true,
    agent,
    diffs: [],
  }
}

///|
/// 从持久化数据恢复消息：沿用文件里的 mid（保证重启前发起的流式写入
/// 在重启后仍能寻址到同一条消息）。
fn desktop_msg_loaded(mid : Int, role : String, text : String, agent : String) -> ChatMsg {
  {
    mid,
    role,
    text,
    reasoning: "",
    show_reasoning: false,
    tool_log: [],
    tool_open: Map([]),
    show_tools: true,
    agent,
    diffs: [],
  }
}

///|
/// 按会话 id 找会话（列表顺序会因排序 / 删除变化，不能用下标长期持有）。
fn desktop_session_by_id(sessions : Array[Session], sid : Int) -> Session? {
  for s in sessions {
    if s.id == sid {
      return Some(s)
    }
  }
  None
}

///|
/// 稳定寻址写回：找到 (sid, mid) 对应的消息后执行 `f`。
/// 找不到返回 false —— 调用方据此丢弃这次写入（会话已删、消息已被压缩掉）。
fn desktop_msg_with(
  sessions : Array[Session],
  sid : Int,
  mid : Int,
  f : (ChatMsg) -> Unit,
) -> Bool {
  match desktop_session_by_id(sessions, sid) {
    None => false
    Some(s) => {
      let mut hit = false
      for m in s.msgs {
        if m.mid == mid && !hit {
          f(m)
          hit = true
        }
      }
      hit
    }
  }
}

///|
/// 旧版本把 GetTickCount64（开机毫秒）写进 created：重启后这些值要么远小于墙钟
/// （显示成很久以前），要么大于当前墙钟（恒显示「刚刚」）。加载时统一兜底修正。
fn desktop_sanitize_created(v : Double, fallback : Double) -> Double {
  let now = @mooncoder.js_now_ms()
  // 2020-01-01 之前（含旧 tick 值 0~1e10）都不是合法墙钟；也不接受未来时间
  if v < 1577836800000.0 || v > now + 60000.0 {
    fallback
  } else {
    v
  }
}

