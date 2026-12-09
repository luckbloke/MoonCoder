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
}

///|
pub fn PipelineOptions::make(verify : Bool, max_fix_rounds : Int) -> PipelineOptions {
  { verify, max_fix_rounds }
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
let planner_system : String =
  #|你是 mooncoder 多 Agent 协作中的「规划者」。
  #|你的职责：理解用户目标，先用只读工具（read_file / list_dir / path_exists）调研代码库，
  #|然后输出一份可执行的编号计划：要改哪些文件、每一步做什么、如何验证。
  #|不要写入文件，不要执行会改变系统状态的命令。最终只输出计划本身，不要客套话。
  #|如果用户目标只是问候、致谢或闲聊，无需查看代码或做任何改动，请直接用一句话回应，
  #|不要调用任何工具，也不要输出执行计划或步骤分析。
  #|

///|
let executor_system : String =
  #|你是 mooncoder 多 Agent 协作中的「执行者」。
  #|你的职责：严格按照计划修改代码、运行命令并自我验证，直到任务完成。
  #|优先使用工具获取事实；每次写入后尽量读取/运行验证。谨慎执行破坏性命令。
  #|完成后用简短条目总结改动、验证方式与遗留风险，使用用户的语言。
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
  )
  result.val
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
  confirm~ : async (String, String) -> Bool = async fn(_, _) { true },
  dangerous~ : Array[String] = ["run_command", "write_file"],
  should_stop~ : () -> Bool = fn() { false },
  on_done~ : (Result[String, String]) -> Unit,
  workdir~ : String = "",
) -> Unit {
  if workdir != "" {
    @mooncoder.set_tool_cwd(workdir)
  }
  // 停止优先：一旦用户请求停止，不再启动任何阶段（避免停止后仍逐阶段发请求）。
  if should_stop() {
    on_done(Ok(""))
    return
  }
  // ---- 1. 规划 ----
  on_stage("规划", "分析目标与代码库，制定执行计划")
  let plan_prompt =
    "用户目标：\n" + goal +
    "\n\n若目标需要改动代码，请先调研代码库，再输出编号执行计划（不要修改文件）；" +
    "若目标只是问候或无需改动，请直接一句话回应。"
  let plan = match agent_turn(
    cfg,
    planner_system,
    plan_prompt,
    history~,
    on_delta~,
    on_reasoning~,
    on_tool~,
    on_tool_result~,
    confirm~,
    dangerous~,
    should_stop~,
    workdir~,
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

  // ---- 2. 执行 ----
  on_stage("执行", "按计划实现并自测")
  let exec_prompt =
    "用户目标：\n" + goal +
    "\n\n规划者给出的计划：\n" + plan +
    "\n\n请直接完成实现，并在关键步骤后用工具验证。"
  let mut exec_summary = match agent_turn(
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
  ) {
    Ok(s) => s
    Err(e) => {
      on_done(Err("执行阶段失败: " + e))
      return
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
    if workdir != "" {
      @mooncoder.set_tool_cwd(workdir)
    }
    let vplan = @verify.detect_project(@mooncoder.tool_cwd())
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
  ) {
    Ok(s) => on_done(Ok(s))
    Err(e) => on_done(Err("审查阶段失败: " + e))
  }
}
