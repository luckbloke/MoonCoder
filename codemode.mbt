// 受控 Code Mode：模型用 JSON 计划编排已注册工具。
// code_mode 自身没有文件系统 / 进程访问权限，所有实际操作都通过
// execute_tool / execute_tool_async 走原有工具层与权限流（白名单、沙箱、
// 危险确认、权限规则全部继承）。支持 `{{step_id}}` 变量替换与停止策略。

///|
/// 默认单计划最多步数（可用参数 max_steps 在硬上限内调整）。
const CODE_MODE_DEFAULT_MAX_STEPS : Int = 50

///|
/// 硬上限：无论 max_steps 传什么都不得超过。
const CODE_MODE_HARD_MAX_STEPS : Int = 200

///|
const CODE_MODE_MAX_OUTPUT : Int = 4000

///|
priv struct CodeStep {
  id : String
  tool : String
  args_json : String
}

///|
priv struct CodeStepResult {
  id : String
  tool : String
  output : String
}

///|
fn parse_code_plan(
  args_json : String,
) -> Result[(Array[CodeStep], Bool), String] {
  let parsed = parse_args(args_json)
  let args_obj = match parsed {
    @json.Object(o) => o
    _ => return Err("参数必须是 JSON 对象")
  }
  let steps_json = match args_obj.get("steps") {
    Some(@json.Array(items)) => items
    _ => return Err("缺少参数 steps（应为步骤数组）")
  }
  if steps_json.length() == 0 {
    return Err("steps 不能为空")
  }
  let max_steps = match args_obj.get("max_steps") {
    None => CODE_MODE_DEFAULT_MAX_STEPS
    Some(@json.Number(n, ..)) => {
      let v = n.to_int()
      if n != v.to_double() || v < 1 || v > CODE_MODE_HARD_MAX_STEPS {
        return Err(
          "max_steps 必须是 1..\{CODE_MODE_HARD_MAX_STEPS} 的整数（默认 \{CODE_MODE_DEFAULT_MAX_STEPS}）",
        )
      }
      v
    }
    Some(_) =>
      return Err(
        "max_steps 必须是 1..\{CODE_MODE_HARD_MAX_STEPS} 的整数（默认 \{CODE_MODE_DEFAULT_MAX_STEPS}）",
      )
  }
  if steps_json.length() > max_steps {
    return Err(
      "steps 数量超过上限（当前上限 \{max_steps} 步；默认 \{CODE_MODE_DEFAULT_MAX_STEPS} 步，可用 max_steps 调整到最多 \{CODE_MODE_HARD_MAX_STEPS} 步）",
    )
  }
  let stop_on_error = match args_obj.get("stop_on_error") {
    Some(@json.False) => false
    _ => true
  }
  let steps : Array[CodeStep] = []
  let mut idx = 0
  for item in steps_json {
    let (id_raw, tool, args_json_step) = match item {
      @json.Object(o) => {
        let id = match o.get("id") {
          Some(@json.String(s)) if s.trim() != "" => s.trim().to_owned()
          _ => "step" + idx.to_string()
        }
        let tool = match o.get("tool") {
          Some(@json.String(s)) => s.trim().to_owned()
          _ => ""
        }
        let args_str = match o.get("arguments") {
          Some(v) => v.stringify()
          None =>
            match o.get("arguments_json") {
              Some(@json.String(s)) => s
              _ => "{}"
            }
        }
        (id, tool, args_str)
      }
      _ => ("", "", "{}")
    }
    if tool == "" {
      return Err("第 \{idx} 步缺少 tool")
    }
    if tool == "code_mode" {
      return Err("code_mode 不允许嵌套调用自身")
    }
    steps.push({ id: id_raw, tool, args_json: args_json_step })
    idx += 1
  }
  Ok((steps, stop_on_error))
}

///|
/// 去掉 json_escape 两侧引号，得到可嵌入 JSON 字符串内部的转义内容。
fn json_escape_content(s : String) -> String {
  let q = json_escape(s)
  if q.length() >= 2 {
    q[1:q.length() - 1].to_owned()
  } else {
    ""
  }
}

///|
/// 替换一个变量：占位符在 JSON 字符串内部时插入转义后的内容（不带引号），
/// 在字符串外部时插入完整的 JSON 字符串（带引号）。两种写法都保持 JSON 合法。
fn substitute_one_code_var(
  text : String,
  placeholder : String,
  value : String,
) -> String {
  if placeholder == "" || !text.contains(placeholder) {
    return text
  }
  let inside_rep = json_escape_content(value)
  let outside_rep = json_escape(value)
  let sb = StringBuilder()
  let n = text.length()
  let plen = placeholder.length()
  let mut i = 0
  let mut in_string = false
  let mut esc = false
  while i < n {
    if !esc && i + plen <= n && text[i:i + plen] == placeholder {
      sb.write_string(if in_string { inside_rep } else { outside_rep })
      i += plen
    } else {
      let cu = text.code_unit_at(i)
      let c = cu.to_int()
      sb.write_char(cu.unsafe_to_char())
      if in_string {
        if esc {
          esc = false
        } else if c == 0x5C {
          esc = true
        } else if c == 0x22 {
          in_string = false
        }
      } else if c == 0x22 {
        in_string = true
      }
      i += 1
    }
  }
  sb.to_string()
}

///|
fn substitute_code_vars(
  text : String,
  vars : Array[(String, String)],
) -> String {
  let mut out = text
  for pair in vars {
    let (key, value) = pair
    if key != "" {
      out = substitute_one_code_var(out, "{{" + key + "}}", value)
    }
  }
  out
}

///|
fn clip_code_output(s : String, max_chars : Int) -> String {
  if max_chars <= 0 || s.length() <= max_chars {
    s
  } else {
    substr_by_code(s, 0, max_chars) +
    "\n…（输出已截断，共 \{s.length()} 字符）"
  }
}

///|
fn render_code_mode_output(
  results : Array[CodeStepResult],
  stopped_early : Bool,
) -> String {
  let sb = StringBuilder()
  sb.write_string("[code_mode] steps=\{results.length()}")
  if stopped_early {
    sb.write_string(" stopped_early=true")
  }
  sb.write_char('\n')
  for r in results {
    sb.write_string(
      "--- step \{r.id} (tool=\{r.tool}) ---\n",
    )
    sb.write_string(clip_code_output(r.output.trim().to_owned(), CODE_MODE_MAX_OUTPUT))
    sb.write_char('\n')
  }
  sb.to_string()
}

///|
fn execute_code_mode_sync(
  args_json : String,
  cwd : String,
  sandbox_paths~ : Bool,
  allowed_tools~ : Array[String] = [],
  dangerous~ : Array[String] = [],
  confirm~ : (String, String) -> Bool = fn(_, _) { true },
  rules~ : Array[PermissionRule] = [],
  policy_rules~ : Array[PermissionRule] = [],
) -> String {
  match parse_code_plan(args_json) {
    Err(msg) => "ERROR: " + msg
    Ok((steps, stop_on_error)) => {
      let vars : Array[(String, String)] = []
      let results : Array[CodeStepResult] = []
      let mut stopped = false
      let mut idx = 0
      for step in steps {
        if stopped {
          break
        }
        let args_sub = substitute_code_vars(step.args_json, vars)
        let call = ToolCall::make(
          "cm-" + idx.to_string(),
          step.tool,
          args_sub,
        )
        let out = execute_tool(
          call,
          workdir=cwd,
          sandbox_paths~,
          allowed_tools~,
          dangerous~,
          confirm~,
          rules~,
          policy_rules~,
        )
        vars.push((step.id, out))
        results.push({ id: step.id, tool: step.tool, output: out })
        if stop_on_error && out.has_prefix("ERROR") {
          stopped = true
        }
        idx += 1
      }
      render_code_mode_output(results, stopped)
    }
  }
}

///|
async fn execute_code_mode_async(
  args_json : String,
  confirm~ : async (String, String) -> Bool,
  dangerous~ : Array[String],
  workdir~ : String,
  allowed_tools~ : Array[String],
  sandbox_paths~ : Bool,
  rules~ : Array[PermissionRule],
  policy_rules~ : Array[PermissionRule],
  should_stop~ : () -> Bool = fn() { false },
) -> String {
  match parse_code_plan(args_json) {
    Err(msg) => "ERROR: " + msg
    Ok((steps, stop_on_error)) => {
      let vars : Array[(String, String)] = []
      let results : Array[CodeStepResult] = []
      let mut stopped = false
      let mut idx = 0
      for step in steps {
        if stopped {
          break
        }
        if should_stop() {
          results.push({
            id: step.id,
            tool: step.tool,
            output: "ERROR: 用户已请求停止，已跳过该步骤",
          })
          stopped = true
          break
        }
        let args_sub = substitute_code_vars(step.args_json, vars)
        let call = ToolCall::make(
          "cm-" + idx.to_string(),
          step.tool,
          args_sub,
        )
        let out = try execute_tool_async(
          call,
          confirm~,
          dangerous~,
          workdir~,
          allowed_tools~,
          sandbox_paths~,
          rules~,
          policy_rules~,
          should_stop~,
        ) catch {
          e => "ERROR: 步骤执行异常: \{e}"
        }
        vars.push((step.id, out))
        results.push({ id: step.id, tool: step.tool, output: out })
        if stop_on_error && out.has_prefix("ERROR") {
          stopped = true
        }
        idx += 1
      }
      render_code_mode_output(results, stopped)
    }
  }
}
