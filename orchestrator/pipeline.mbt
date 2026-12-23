// Multi-agent collaboration pipeline (DeepSeek Harness style):
//
//   规划 (planner) -> 执行 (executor) -> 验证/修复 (verify loop) -> 审查 (reviewer)
//
// Each role is a separate agent turn with its own system prompt, sharing the
// original goal plus the outputs of previous stages. Verification runs the
// project's real build/test commands; failures are fed back to the executor
// up to `max_fix_rounds` times before the reviewer produces the final report.

///|
pub struct PipelineOptions {
  verify : Bool
  max_fix_rounds : Int
  executors : Int // 执行者数量上限（实际人数由规划者拆出的独立任务数决定，且不超过 CPU 核数）
  planner_tool_rounds : Int // 规划阶段允许的调研轮次
  tool_rounds : Int // 执行/修复/审查阶段单回合工具轮次上限
  context_tokens : Int // 模型上下文窗口（tokens，0 = 自动）
}

///|
pub fn PipelineOptions::make(
  verify : Bool,
  max_fix_rounds : Int,
  executors~ : Int = 1,
  planner_tool_rounds~ : Int = @mooncoder.DEFAULT_PLANNER_TOOL_ROUNDS,
  tool_rounds~ : Int = @mooncoder.DEFAULT_MAX_TOOL_ROUNDS,
  context_tokens~ : Int = 0,
) -> PipelineOptions {
  { verify, max_fix_rounds, executors, planner_tool_rounds, tool_rounds, context_tokens }
}

///|
pub fn PipelineOptions::verify(self : PipelineOptions) -> Bool {
  self.verify
}

///|
pub fn PipelineOptions::max_fix_rounds(self : PipelineOptions) -> Int {
  self.max_fix_rounds
}

///|
pub fn PipelineOptions::executors(self : PipelineOptions) -> Int {
  self.executors
}

///|
pub fn PipelineOptions::planner_tool_rounds(self : PipelineOptions) -> Int {
  self.planner_tool_rounds
}

///|
pub fn PipelineOptions::tool_rounds(self : PipelineOptions) -> Int {
  self.tool_rounds
}

///|
pub fn PipelineOptions::context_tokens(self : PipelineOptions) -> Int {
  self.context_tokens
}

///|
let planner_system : String =
  #|你是 mooncoder 多 Agent 协作中的「规划者」。
  #|你的职责：先自行判断用户需求。如果只是问候、致谢、闲聊或可直接用已有知识/上下文回答的简单问题，
  #|直接用用户语言简洁回答，不要调用任何工具，不要输出编号计划或 JSON 任务清单；系统会把你的回答直接作为最终回复。
  #|如果任务需要实际查看/修改代码库或操作本机（文件、命令、软件/GUI），先用只读工具或只读查询调研：
  #|read_file（大文件用 offset/limit）/ grep / glob / list_dir / path_exists、只读 shell 查询（Windows 直接写 PowerShell 命令，不要嵌套 powershell -Command；如查看系统环境与已安装软件）、computer_windows / computer_screenshot。
  #|检测可用软件时用 system_environment（可按 query 过滤、用 search_paths 搜索额外目录），它会列出已安装软件、
  #|PATH 中的可执行命令以及桌面/下载等目录里的便携单机可执行程序，据此判断软件是否存在及用 CLI 还是 GUI。
  #|不要写入文件，不要执行会改变系统状态的命令。调研后输出一份可执行的编号计划：要改哪些文件/操作、每一步做什么、如何验证。
  #|是否使用 computer_use 由你根据调研结果决定：先检测系统环境与已安装软件，有 CLI/脚本/API 可用时优先规划用它们，只有确实需要 GUI 交互时才规划 computer_use。
  #|最终只输出计划与任务清单本身，不要客套话。
  #|调研预算（硬约束）：工具调用次数由运行时配置限定（见任务提示中的预算数字），先粗后细：先列目录，再读关键文件。
  #|达到预算后必须立即停止调研，基于已收集的信息直接输出编号计划；
  #|未覆盖的细节写入计划中作为执行者自查项，绝不要为穷尽细节而反复读文件。
  #|
  #|对于需要执行的任务，在编号计划之后必须再附一个 JSON 任务清单代码块，供调度器决定执行者数量：
  #|```json
  #|{"tasks":[{"id":1,"title":"任务描述","deps":[]},{"id":2,"title":"任务描述","deps":[1]}]}
  #|```
  #|规则：
  #|1. 先确定目标实际需要多少个独立任务，再按复杂度拆分；不要把简单任务硬拆成多份。
  #|2. id 从 1 开始连续编号；deps 写必须先完成的任务 id，没有依赖写 []。
  #|3. 互不依赖、可以并行的任务不要互相写 deps；只有真正共享修改或先后依赖的任务才关联。
  #|4. 有关联的任务（直接或间接依赖）会交给同一名执行者按顺序完成，所以依赖关系要写准确。
  #|

///|
let executor_system : String =
  #|你是 mooncoder 多 Agent 协作中的「执行者」。
  #|每次任务都会明确给你：用户目标、规划者的完整计划、以及分配给你的具体任务清单。
  #|你的职责：立即动手执行分配给你的任务（调用工具读写文件、运行命令并自我验证），直到完成。
  #|不要只复述计划、不要只说明分工或等待其他执行者；你必须在本次回复中实际完成分配给你的任务。
  #|只完成分配给你的任务；若发现依赖其他执行者的前置成果尚未就绪，先检查工作区现状并在总结中说明。
  #|涉及本机软件或 GUI 时，先自行检测系统环境和已安装/便携软件（system_environment，可用 query/search_paths、只读 shell 查询、computer_windows / computer_screenshot），
  #|再根据结果决定使用命令行/脚本还是 computer_use；不要假设某个软件已安装或界面固定。
  #|使用 computer_use 时先看清界面，再小步操作，每次点击/输入后重新截图确认。
  #|优先使用工具获取事实（修改已有文件用 edit，按内容/文件名搜索用 grep / glob，读取大文件用 read_file 的 offset/limit，Windows shell 默认 PowerShell 且不要嵌套 powershell -Command）；每次写入后尽量读取/运行验证。谨慎执行破坏性命令。
  #|完成后用简短条目总结：具体完成了哪些任务、修改了哪些文件、验证结果与遗留风险，使用用户的语言。
  #|

///|
let fixer_system : String =
  #|你是 mooncoder 多 Agent 协作中的「修复者」。
  #|你会收到用户目标、执行计划和自动验证的失败输出。请定位根因并直接修复，
  #|然后重新读取/运行相关命令确认。不要只解释，必须实际修改。最后简述修复内容。
  #|

///|
let reviewer_system : String =
  #|你是 mooncoder 多 Agent 协作中的「审查者」。
  #|你的职责：对照用户目标、执行计划、执行摘要和验证结果做最终审查。
  #|指出缺陷、遗漏、回归风险与未覆盖的测试；给出“可交付 / 不可交付”的明确结论。
  #|不要修改文件。使用用户的语言，先给结论，再给要点。
  #|

///|
/// 规划者拆分出的一个任务。deps 是必须先完成的任务 id。
priv struct PlanTask {
  id : Int
  desc : String
  deps : Array[Int]
}

///|
/// 从运行环境读取逻辑 CPU 数；读取失败时按 4 处理。
fn plan_cpu_count() -> Int {
  let raw = @mooncoder.js_env_get("NUMBER_OF_PROCESSORS")
  let mut n = 0
  let mut any = false
  for ch in raw {
    let c = ch.to_int()
    if c >= 48 && c <= 57 {
      n = n * 10 + (c - 48)
      any = true
    } else if any {
      break
    }
  }
  if any && n > 0 {
    n
  } else {
    4
  }
}

///|
/// 从 `before` 向前找最近的 `{`（用于容忍 `{ "tasks"` 这类带空格的写法）。
fn plan_rfind_brace(text : String, before : Int) -> Int {
  let mut i = before - 1
  while i >= 0 {
    let code = match text.get(i) {
      Some(c) => c.to_int()
      None => 0
    }
    if code == 123 {
      return i
    }
    i = i - 1
  }
  -1
}

///|
/// 找到计划文本里 JSON 任务清单的起始 `{`。
fn plan_json_start(text : String) -> Int {
  let mut start = -1
  match text.find("{\"tasks\"") {
    Some(i) => start = i.to_int()
    None => ()
  }
  if start < 0 {
    match text.find("```json") {
      Some(i) => {
        let after = i.to_int() + 7
        let tail =text[after:].to_owned()
        match tail.find("{") {
          Some(j) => start = after + j.to_int()
          None => ()
        }
      }
      None => ()
    }
  }
  if start < 0 {
    // 兜底：JSON 里可能有空格或换行（{ "tasks": ...）。
    match text.find("\"tasks\"") {
      Some(i) => {
        let brace = plan_rfind_brace(text, i.to_int())
        if brace >= 0 {
          start = brace
        }
      }
      None => ()
    }
  }
  start
}

///|
/// 从 `start` 处的 `{` 开始做括号配对，返回完整 JSON 片段（正确处理字符串与转义）。
fn plan_json_slice(text : String, start : Int) -> String {
  let len = text.length().to_int()
  let mut i = start
  let mut depth = 0
  let mut in_str = false
  let mut escaped = false
  while i < len {
    let code = match text.get(i) {
      Some(c) => c.to_int()
      None => 0
    }
    if in_str {
      if escaped {
        escaped = false
      } else if code == 92 {
        escaped = true
      } else if code == 34 {
        in_str = false
      }
    } else if code == 34 {
      in_str = true
    } else if code == 123 {
      depth = depth + 1
    } else if code == 125 {
      depth = depth - 1
      if depth == 0 {
return text[start:i + 1].to_owned()
      }
    }
    i = i + 1
  }
  ""
}

///|
/// 解析规划者输出末尾的 JSON 任务清单；格式不正确时返回空数组（退回单执行者）。
fn parse_plan_tasks(plan : String) -> Array[PlanTask] {
  let tasks : Array[PlanTask] = []
  let start = plan_json_start(plan)
  if start < 0 {
    return tasks
  }
  let slice = plan_json_slice(plan, start)
  if slice == "" {
    return tasks
  }
  let parsed : @json.Json? = try {
    Some(@json.parse(slice))
  } catch {
    _ => None
  }
  let doc = match parsed {
    Some(v) => v
    None => return tasks
  }
  let items = match doc {
    @json.Object(map) =>
      match map.get("tasks") {
        Some(@json.Array(arr)) => arr
        _ => return tasks
      }
    _ => return tasks
  }
  for i, item in items {
    match item {
      @json.Object(tm) => {
        let mut id = i + 1
        match tm.get("id") {
          Some(@json.Number(n, ..)) => {
            let v = n.to_int()
            if v > 0 {
              id = v
            }
          }
          _ =>
            match tm.get("task_id") {
              Some(@json.Number(n, ..)) => {
                let v = n.to_int()
                if v > 0 {
                  id = v
                }
              }
              _ => ()
            }
        }
        let mut desc = ""
        match tm.get("title") {
          Some(@json.String(s)) => desc = s
          _ => ()
        }
        if desc == "" {
          match tm.get("desc") {
            Some(@json.String(s)) => desc = s
            _ => ()
          }
        }
        if desc == "" {
          match tm.get("description") {
            Some(@json.String(s)) => desc = s
            _ => ()
          }
        }
        if desc == "" {
          match tm.get("name") {
            Some(@json.String(s)) => desc = s
            _ => ()
          }
        }
        let deps : Array[Int] = []
        let deps_json = match tm.get("deps") {
          Some(v) => Some(v)
          None =>
            match tm.get("dependencies") {
              Some(v) => Some(v)
              None => tm.get("depends_on")
            }
        }
        match deps_json {
          Some(@json.Array(ds)) =>
            for d in ds {
              match d {
                @json.Number(n, ..) => deps.push(n.to_int())
                _ => ()
              }
            }
          _ => ()
        }
        if desc == "" {
          desc = "任务 \{id}"
        }
        tasks.push({ id, desc, deps })
      }
      _ => ()
    }
  }
  tasks
}

///|
/// 并查集查找（带路径压缩）。
fn plan_find(parent : Array[Int], x : Int) -> Int {
  let mut root = x
  while parent[root] != root {
    root = parent[root]
  }
  let mut cur = x
  while parent[cur] != cur {
    let next = parent[cur]
    parent[cur] = root
    cur = next
  }
  root
}

///|
/// 给一个关联任务组排序：被依赖的任务排在前面；存在环时保持原顺序。
fn plan_order_component(comp : Array[PlanTask]) -> Array[PlanTask] {
  if comp.length() <= 1 {
    return comp.copy()
  }
  let out : Array[PlanTask] = []
  let done : Map[Int, Bool] = Map([])
  let pending : Array[PlanTask] = comp.copy()
  while pending.length() > 0 {
    let mut pick = -1
    for i, t in pending {
      let mut ready = true
      for d in t.deps {
        let mut inside = false
        for c in comp {
          if c.id == d {
            inside = true
          }
        }
        if inside && !done.contains(d) {
          ready = false
        }
      }
      if ready {
        pick = i
        break
      }
    }
    if pick < 0 {
      pick = 0
    }
    let t = pending[pick]
    out.push(t)
    done.set(t.id, true)
    let _ = pending.remove(pick)
  }
  out
}

///|
/// 按依赖关系把任务分成执行者组：直接或间接关联的任务归同一组，组内按依赖排序。
/// 组数超过 `max_groups` 时把多出来的独立组轮转并入已有执行者，确保不超过上限。
fn plan_task_groups(tasks : Array[PlanTask], max_groups : Int) -> Array[Array[PlanTask]] {
  let groups : Array[Array[PlanTask]] = []
  let n = tasks.length()
  if n == 0 {
    return groups
  }
  let parent : Array[Int] = Array::make(n, 0)
  for i in 0..<n {
    parent[i] = i
  }
  let index_of : Map[Int, Int] = Map([])
  for i, t in tasks {
    if !index_of.contains(t.id) {
      index_of.set(t.id, i)
    }
  }
  for i, t in tasks {
    for d in t.deps {
      match index_of.get(d) {
        Some(j) => {
          let ri = plan_find(parent, i)
          let rj = plan_find(parent, j)
          if ri != rj {
            parent[rj] = ri
          }
        }
        None => ()
      }
    }
  }
  // 按首次出现顺序收集每个连通分量。
  let roots : Array[Int] = []
  let comps : Map[Int, Array[Int]] = Map([])
  for i in 0..<n {
    let r = plan_find(parent, i)
    match comps.get(r) {
      Some(arr) => arr.push(i)
      None => {
        let arr : Array[Int] = [i]
        comps.set(r, arr)
        roots.push(r)
      }
    }
  }
  for r in roots {
    let comp : Array[PlanTask] = []
    match comps.get(r) {
      Some(idxs) =>
        for i in idxs {
          comp.push(tasks[i])
        }
      None => ()
    }
    groups.push(plan_order_component(comp))
  }
  let cap = max_groups.clamp(min=1, max=64)
  if groups.length() <= cap {
    return groups
  }
  // 任务组比执行者上限多：保序轮转并入，关联任务仍然只由一名执行者负责。
  let buckets : Array[Array[PlanTask]] = []
  for _ in 0..<cap {
    buckets.push([])
  }
  for gi, g in groups {
    let b = gi % cap
    for t in g {
      buckets[b].push(t)
    }
  }
  buckets
}

///|
/// 把任务列表渲染成执行者提示里的简短清单。
fn plan_task_brief(tasks : Array[PlanTask]) -> String {
  let sb = StringBuilder()
  for t in tasks {
    sb.write_string("· 任务 \{t.id}：\{t.desc}")
    if t.deps.length() > 0 {
      let dsb = StringBuilder()
      for i, d in t.deps {
        if i > 0 {
          dsb.write_string("、")
        }
        dsb.write_string(d.to_string())
      }
      sb.write_string("（依赖：任务 \{dsb.to_string()}）")
    }
    sb.write_string("\n")
  }
  sb.to_string()
}

///|
/// 渲染一组任务编号（用于执行者阶段标题）。
fn plan_task_ids(tasks : Array[PlanTask]) -> String {
  let sb = StringBuilder()
  for i, t in tasks {
    if i > 0 {
      sb.write_string("、")
    }
    sb.write_string(t.id.to_string())
  }
  sb.to_string()
}

///|
async fn agent_turn(
  cfg : @mooncoder.Config,
  system : String,
  prompt : String,
  history~ : Array[@mooncoder.Msg] = [],
  on_delta~ : (String) -> Unit,
  on_reasoning~ : (String) -> Unit,
  on_tool~ : (String, String) -> Unit,
  on_tool_result~ : (String) -> Unit,
  confirm~ : async (String, String) -> Bool,
  dangerous~ : Array[String],
  should_stop~ : () -> Bool,
  workdir~ : String = "",
  sandbox_paths~ : Bool = false,
  rules~ : Array[@mooncoder.PermissionRule] = [],
  policy_rules~ : Array[@mooncoder.PermissionRule] = [],
  max_rounds~ : Int = @mooncoder.DEFAULT_MAX_TOOL_ROUNDS,
  context_tokens~ : Int = 0,
) -> Result[String, String] {
  let result : Ref[Result[String, String]] = Ref(Err("agent 未返回结果"))
  @mooncoder.run_once_stream_with_callback(
    cfg,
    prompt,
    history~,
    on_delta~,
    on_reasoning~,
    on_tool~,
    on_tool_result~,
    on_done=fn(r) { result.val = r },
    confirm~,
    dangerous~,
    system~,
    should_stop~,
    workdir~,
    sandbox_paths~,
    rules~,
    policy_rules~,
    max_rounds~,
    context_tokens~,
  )
  result.val
}

///|
/// 规划者未调用任何工具且未输出任务清单时，视为直接回答（问候/简单问答），
/// 跳过后面的执行/验证/审查阶段，由模型自行判断需求类型。
fn plan_is_direct_answer(plan : String, used_tool : Bool) -> Bool {
  !used_tool && parse_plan_tasks(plan).length() == 0
}

///|
/// Run the full collaboration pipeline. All callbacks run on the caller's
/// thread (the gpui main thread in the desktop app).
pub async fn run_pipeline(
  cfg : @mooncoder.Config,
  goal : String,
  history~ : Array[@mooncoder.Msg] = [],
  opts : PipelineOptions,
  on_stage~ : (String, String) -> Unit,
  on_delta~ : (String) -> Unit,
  on_reasoning~ : (String) -> Unit = _ => (),
  on_tool~ : (String, String) -> Unit = fn(_, _) { () },
  on_tool_result~ : (String) -> Unit = _ => (),
  // 并行执行者专用回调（带执行者下标 0-based；单执行者路径不触发）。
  // on_executor_stage(idx, total, desc, task_brief, full_prompt)。
  on_executor_stage~ : (Int, Int, String, String, String) -> Unit = fn(_, _, _, _, _) {
    ()
  },
  on_executor_delta~ : (Int, String) -> Unit = fn(_, _) { () },
  on_executor_reasoning~ : (Int, String) -> Unit = fn(_, _) { () },
  on_executor_tool~ : (Int, String, String) -> Unit = fn(_, _, _) { () },
  on_executor_tool_result~ : (Int, String) -> Unit = fn(_, _) { () },
  confirm~ : async (String, String) -> Bool = fn(_, _) { true },
  dangerous~ : Array[String] = ["run_command", "write_file"],
  should_stop~ : () -> Bool = fn() { false },
  on_done~ : (Result[String, String]) -> Unit,
  workdir~ : String = "",
  sandbox_paths~ : Bool = false,
  rules~ : Array[@mooncoder.PermissionRule] = [],
  policy_rules~ : Array[@mooncoder.PermissionRule] = [],
) -> Unit {
  // 停止优先：一旦用户请求停止，不再启动任何阶段（避免停止后仍逐阶段发请求）。
  if should_stop() {
    on_done(Ok(""))
    return
  }
  // ---- 1. 规划 ----
  let planner_rounds = opts.planner_tool_rounds().clamp(min=0, max=200) // 0 = 不限制
  on_stage("规划", "分析目标与代码库，制定执行计划")
  let plan_prompt =
    "用户目标：\n" + goal +
    "\n\n请自行判断目标：若只是问候、感谢、闲聊或可直接用已有知识/上下文回答的简单问题，" +
    "直接用用户语言简洁回答，不要调用任何工具，也不要输出编号计划或 JSON 任务清单；" +
    "若需要查看/修改代码库或操作本机，请先用只读方式调研（包括用 system_environment 或只读命令检测系统环境与已安装软件），" +
    "再输出编号执行计划与 JSON 任务清单，不要修改文件。" +
    "\n\n调研预算：最多进行 \{planner_rounds} 次工具调用（每次响应算一轮）。" +
    "达到预算后必须停止调研，直接基于已获得的信息输出编号执行计划与 JSON 任务清单，不要再调用工具。"
  let planner_system_dynamic =
    planner_system +
    "\n工具调用硬约束：本次规划最多允许 \{planner_rounds} 轮工具调用；" +
    "达到上限后必须立即停止调研并输出计划，禁止继续调用工具。"
  let planner_used_tool = Ref(false)
  let planner_on_tool = fn(name : String, args : String) {
    planner_used_tool.val = true
    on_tool(name, args)
  }
  let plan = match agent_turn(
    cfg,
    planner_system_dynamic,
    plan_prompt,
    history~,
    on_delta~,
    on_reasoning~,
    on_tool=planner_on_tool,
    on_tool_result~,
    confirm~,
    dangerous~,
    should_stop~,
    workdir~,
    sandbox_paths~,
    rules~,
    policy_rules~,
    max_rounds=planner_rounds,
    context_tokens=opts.context_tokens(),
  ) {
    Ok(s) => s
    Err(e) => {
      on_done(Err("规划阶段失败: " + e))
      return
    }
  }

  if should_stop() {
    on_done(Ok(""))
    return
  }

  let plan_tasks = parse_plan_tasks(plan)
  if plan_is_direct_answer(plan, planner_used_tool.val) {
    @mooncoder.log_append("规划者判定为直接回答，跳过多 Agent 后续阶段")
    on_done(Ok(plan.trim().to_owned()))
    return
  }

  // ---- 2. 执行（先由规划者确定任务数，再按依赖关系分配执行者）----
  // 执行者数量 = min(独立任务组数, 执行者上限, CPU 核数)：
  // 互不依赖的任务各自派一名执行者；有关联（直接/间接依赖）的任务归同一名执行者按顺序完成。
  let cpu_cap = plan_cpu_count().clamp(min=1, max=64)
  let max_exec = opts.executors().clamp(min=1, max=cpu_cap)
  let groups = plan_task_groups(plan_tasks, max_exec)
  let n_exec = if groups.length() > 0 { groups.length() } else { 1 }
  @mooncoder.log_append(
    "执行者分配: 规划任务 \{plan_tasks.length()} 个，独立任务组 \{groups.length()} 个，实际执行者 \{n_exec} 名（上限 \{max_exec}，CPU \{cpu_cap}）",
  )
  let mut exec_summary = ""
  if n_exec > 1 {
    // 不在这里调用 on_stage：并行执行者各自会创建独立子会话/消息，
    // 否则会额外生成一个没有任何输出的占位「执行者」子会话。
    let parts : Array[String] = Array::make(n_exec, "")
    let errs : Array[String] = []
    @async.with_task_group(tg => {
      for i in 0..<n_exec {
        let idx = i
        let assigned = groups[idx]
        let assigned_brief = plan_task_brief(assigned)
        let assigned_ids = plan_task_ids(assigned)
        tg.spawn_bg(() => {
          let prompt_i =
            "用户目标：\n" + goal +
            "\n\n规划者给出的计划：\n" + plan +
            "\n\n规划者共拆分出 \{plan_tasks.length()} 个任务，按依赖关系分给 \{n_exec} 名执行者。" +
            "你是第 \{idx + 1} 名执行者。" +
            "\n分配给你的任务（按顺序完成，前置任务完成后再做后续任务）：\n" + assigned_brief +
            "\n只完成分配给你的任务；不要重复完成其他执行者的内容。" +
            "先确认上述任务清单，然后立即调用工具开始实施；不要只回复分工说明或等待其他执行者。" +
            "动手前先读取相关文件确认分工边界，避免与其他执行者修改同一文件；" +
            "如发现跨执行者依赖冲突，请在总结中说明而不是强行修改。"
          on_executor_stage(
            idx,
            n_exec,
            "负责任务 " + assigned_ids,
            assigned_brief,
            prompt_i,
          )
          let had_delta : Ref[Bool] = Ref(false)
          match
            agent_turn(
              cfg,
              executor_system,
              prompt_i,
              history~,
              on_delta=fn(s) {
                if s != "" {
                  had_delta.val = true
                  on_executor_delta(idx, s)
                }
              },
              on_reasoning=fn(s) { on_executor_reasoning(idx, s) },
              on_tool=fn(n, a) { on_executor_tool(idx, n, a) },
              on_tool_result=fn(r) { on_executor_tool_result(idx, r) },
              confirm~,
              dangerous~,
              should_stop~,
              workdir~,
              sandbox_paths~,
              rules~,
              policy_rules~,
              max_rounds=opts.tool_rounds(),
              context_tokens=opts.context_tokens(),
            ) {
            Ok(s) => {
              if !had_delta.val && s.trim().to_owned() != "" {
                on_executor_delta(idx, s)
              }
              parts[idx] = s
            }
            Err(e) => {
              on_executor_delta(idx, "\n\n（执行失败：\{e}）")
              errs.push("执行者\{idx + 1}: \{e}")
            }
          }
        })
      }
    })
    let mut ok_parts = 0
    let sb = StringBuilder()
    for i in 0..<n_exec {
      if parts[i] != "" {
        ok_parts = ok_parts + 1
        sb.write_string("[执行者 \{i + 1} · 任务 \{plan_task_ids(groups[i])}]\n")
        sb.write_string(parts[i])
        sb.write_string("\n\n")
      }
    }
    if ok_parts == 0 && errs.length() > 0 {
      let esb = StringBuilder()
      for i, e in errs {
        if i > 0 {
          esb.write_string("\n")
        }
        esb.write_string(e)
      }
      on_done(Err(esb.to_string()))
      return
    }
    if errs.length() > 0 {
      sb.write_string("[失败]\n")
      for i, e in errs {
        if i > 0 {
          sb.write_string("\n")
        }
        sb.write_string(e)
      }
      sb.write_string("\n")
    }
    exec_summary = sb.to_string()
  } else {
    let task_section = if plan_tasks.length() > 0 {
      "\n\n规划者拆分出的任务清单（按依赖顺序逐项完成）：\n" + plan_task_brief(plan_tasks)
    } else {
      ""
    }
    let exec_desc = if plan_tasks.length() > 1 {
      "单执行者按依赖顺序完成 \{plan_tasks.length()} 个关联任务"
    } else {
      "按计划实现并自测"
    }
    on_stage("执行", exec_desc)
    let exec_prompt =
      "用户目标：\n" + goal +
      "\n\n规划者给出的计划：\n" + plan + task_section +
      "\n\n请直接完成实现，并在关键步骤后用工具验证。"
    match
      agent_turn(
        cfg,
        executor_system,
        exec_prompt,
        history~,
        on_delta~,
        on_reasoning~,
        on_tool~,
        on_tool_result~,
        confirm~,
        dangerous~,
        should_stop~,
        workdir~,
        sandbox_paths~,
        rules~,
        policy_rules~,
        max_rounds=opts.tool_rounds(),
              context_tokens=opts.context_tokens(),
      ) {
      Ok(s) => exec_summary = s
      Err(e) => {
        on_done(Err("执行阶段失败: " + e))
        return
      }
    }
  }

  if should_stop() {
    on_done(Ok(""))
    return
  }

  // ---- 3. 验证 / 修复闭环 ----
  let mut verify_report = "未启用自动验证。"
  let mut verify_ok = true
  if opts.verify {
    let verify_dir = if workdir != "" {
      workdir
    } else {
      @mooncoder.tool_cwd()
    }
    let vplan = @verify.detect_project(verify_dir)
    if !vplan.has_steps() {
      on_stage("验证", "未检测到可识别的项目类型")
      verify_report = "未检测到可识别的项目类型（moon.mod / package.json / Cargo.toml / go.mod 等），已跳过自动验证。"
      on_delta("\n" + verify_report + "\n")
    } else {
      let mut round = 0
      let mut done = false
      while !done && round <= opts.max_fix_rounds {
        if should_stop() {
          on_done(Ok(""))
          return
        }
        round = round + 1
        on_stage("验证", "第 \{round} 轮 · \{vplan.kind()}")
        let results = @verify.run_plan(vplan, workdir~)
        verify_ok = @verify.all_ok(results)
        verify_report = @verify.render(results)
        on_delta("\n" + verify_report + "\n")
        if verify_ok || round > opts.max_fix_rounds {
          done = true
        } else {
          on_stage("修复", "第 \{round} 轮 · 根据失败输出修复")
          let fix_prompt =
            "自动验证未通过。\n\n用户目标：\n" + goal +
            "\n\n执行计划：\n" + plan +
            "\n\n验证输出：\n" + verify_report +
            "\n\n请定位根因并实际修复；完成后重新运行相关验证命令。"
          match agent_turn(
            cfg,
            fixer_system,
            fix_prompt,
            history~,
            on_delta~,
            on_reasoning~,
            on_tool~,
            on_tool_result~,
            confirm~,
            dangerous~,
            should_stop~,
            workdir~,
            sandbox_paths~,
            rules~,
            policy_rules~,
            max_rounds=opts.tool_rounds(),
              context_tokens=opts.context_tokens(),
          ) {
            Ok(s) =>
              exec_summary = exec_summary + "\n\n[自动修复 round " + round.to_string() + "]\n" + s
            Err(e) => {
              on_done(Err("修复阶段失败: " + e))
              return
            }
          }
        }
      }
    }
  }

  if should_stop() {
    on_done(Ok(""))
    return
  }

  // ---- 4. 审查 ----
  on_stage("审查", "检查实现、验证结果与交付风险")
  let verify_line = if opts.verify {
    if verify_ok { "验证通过" } else { "验证仍未通过" }
  } else {
    "未启用自动验证"
  }
  let review_prompt =
    "用户目标：\n" + goal +
    "\n\n执行计划：\n" + plan +
    "\n\n执行摘要：\n" + exec_summary +
    "\n\n验证状态：" + verify_line + "\n验证输出：\n" + verify_report +
    "\n\n请做最终审查并给出结论。"
  match agent_turn(
    cfg,
    reviewer_system,
    review_prompt,
    history~,
    on_delta~,
    on_reasoning~,
    on_tool~,
    on_tool_result~,
    confirm~,
    dangerous~,
    should_stop~,
    workdir~,
    sandbox_paths~,
    rules~,
    policy_rules~,
    max_rounds=opts.tool_rounds(),
              context_tokens=opts.context_tokens(),
  ) {
    Ok(s) => on_done(Ok(s))
    Err(e) => on_done(Err("审查阶段失败: " + e))
  }
}
