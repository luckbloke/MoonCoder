// Project detection + build/test verification loop support.
//
// The desktop and the multi-agent orchestrator use this package to run a
// project's own build and test commands, capture the output, and feed failures
// back to the coding agent.

///|
pub struct VerifyStep {
  label : String
  command : String
}

///|
pub fn VerifyStep::make(label : String, command : String) -> VerifyStep {
  { label, command }
}

///|
pub fn VerifyStep::label(self : VerifyStep) -> String {
  self.label
}

///|
pub fn VerifyStep::command(self : VerifyStep) -> String {
  self.command
}

///|
pub struct ProjectPlan {
  kind : String
  steps : Array[VerifyStep]
}

///|
pub fn ProjectPlan::make(kind : String, steps : Array[VerifyStep]) -> ProjectPlan {
  { kind, steps }
}

///|
pub fn ProjectPlan::kind(self : ProjectPlan) -> String {
  self.kind
}

///|
pub fn ProjectPlan::steps(self : ProjectPlan) -> Array[VerifyStep] {
  self.steps
}

///|
pub fn ProjectPlan::has_steps(self : ProjectPlan) -> Bool {
  self.steps.length() > 0
}

///|
pub struct VerifyResult {
  label : String
  command : String
  output : String
  exit_code : Int
  ok : Bool
}

///|
pub fn VerifyResult::make(
  label : String,
  command : String,
  output : String,
  exit_code : Int,
  ok : Bool,
) -> VerifyResult {
  { label, command, output, exit_code, ok }
}

///|
pub fn VerifyResult::label(self : VerifyResult) -> String {
  self.label
}

///|
pub fn VerifyResult::command(self : VerifyResult) -> String {
  self.command
}

///|
pub fn VerifyResult::output(self : VerifyResult) -> String {
  self.output
}

///|
pub fn VerifyResult::exit_code(self : VerifyResult) -> Int {
  self.exit_code
}

///|
pub fn VerifyResult::ok(self : VerifyResult) -> Bool {
  self.ok
}

///|
fn join_path(dir : String, name : String) -> String {
  if dir == "" || dir == "." {
    name
  } else if dir.has_suffix("\\") || dir.has_suffix("/") {
    dir + name
  } else {
    dir + "\\" + name
  }
}

///|
fn has_file(dir : String, name : String) -> Bool {
  @mooncoder.js_path_exists(join_path(dir, name))
}

///|
fn has_entry_with_suffix(dir : String, suffix : String) -> Bool {
  let listing = @mooncoder.js_list_dir(dir)
  if listing.has_prefix("ERROR") {
    return false
  }
  let lower_suffix = ascii_lower(suffix)
  for raw in listing.split("\n") {
    let e = ascii_lower(raw.trim().to_owned())
    if e.has_suffix(lower_suffix) {
      return true
    }
  }
  false
}

///|
fn ascii_lower(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c : Char = ch
    let code = c.to_int()
    if code >= 65 && code <= 90 {
      sb.write_char((code + 32).unsafe_to_char())
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn plan_of(kind : String, build_cmd : String, test_cmd : String) -> ProjectPlan {
  let steps : Array[VerifyStep] = []
  if build_cmd != "" {
    steps.push(VerifyStep::make("构建", build_cmd))
  }
  if test_cmd != "" {
    steps.push(VerifyStep::make("测试", test_cmd))
  }
  ProjectPlan::make(kind, steps)
}

///|
/// Detect the project type in `dir` and return the build/test command plan.
/// An empty `steps` array means "no recognizable project".
pub fn detect_project(dir : String) -> ProjectPlan {
  if has_file(dir, "moon.mod") {
    plan_of("MoonBit", "moon check --target native", "moon test --target native")
  } else if has_file(dir, "Cargo.toml") {
    plan_of("Rust", "cargo build", "cargo test --quiet")
  } else if has_file(dir, "go.mod") {
    plan_of("Go", "go build ./...", "go test ./...")
  } else if has_file(dir, "package.json") {
    plan_of("Node.js", "npm run build --if-present", "npm test --if-present")
  } else if has_file(dir, "pyproject.toml") || has_file(dir, "setup.py") ||
    has_file(dir, "pytest.ini") || has_file(dir, "requirements.txt") {
    plan_of("Python", "python -m compileall -q .", "python -m pytest -q")
  } else if has_file(dir, "CMakeLists.txt") {
    plan_of("CMake", "cmake -S . -B build", "cmake --build build")
  } else if has_file(dir, "Makefile") || has_file(dir, "makefile") {
    plan_of("Make", "make", "make test")
  } else if has_file(dir, "pom.xml") {
    plan_of("Maven", "mvn -q -DskipTests package", "mvn -q test")
  } else if has_file(dir, "build.gradle") || has_file(dir, "build.gradle.kts") {
    plan_of("Gradle", "gradle build -x test", "gradle test")
  } else if has_entry_with_suffix(dir, ".sln") {
    plan_of("dotnet", "dotnet build --nologo", "dotnet test --nologo")
  } else if has_entry_with_suffix(dir, ".csproj") {
    plan_of("dotnet", "dotnet build --nologo", "dotnet test --nologo")
  } else if has_file(dir, "tsconfig.json") {
    plan_of("TypeScript", "npx tsc --noEmit", "")
  } else {
    ProjectPlan::make("未识别", [])
  }
}

///|
fn clip(s : String, max : Int) -> String {
  if s.length() <= max {
    s
  } else {
    @mooncoder.js_substr(s, 0, max) + "\n…(输出已截断)"
  }
}

///|
/// Run a plan sequentially in the current tool working directory. Stops after
/// the first failing step so a failed build does not trigger a long test run.
pub async fn run_plan(plan : ProjectPlan, workdir~ : String = "") -> Array[VerifyResult] {
  let out : Array[VerifyResult] = []
  for step in plan.steps {
    if workdir != "" {
      @mooncoder.set_tool_cwd(workdir)
    }
    let label = step.label
    let command = step.command
    let res = try {
      @mooncoder.run_shell_result_timeout(command, 600000)
    } catch {
      e => @mooncoder.CommandResult::make("ERROR: 无法执行命令: \{e}", -1)
    }
    let code = res.exit_code()
    let ok = code == 0
    out.push(VerifyResult::make(label, command, clip(res.output(), 4000), code, ok))
    if !ok {
      break
    }
  }
  out
}

///|
pub fn all_ok(results : Array[VerifyResult]) -> Bool {
  if results.length() == 0 {
    return false
  }
  let mut ok = true
  for r in results {
    if !r.ok {
      ok = false
    }
  }
  ok
}

///|
/// Human/agent readable verification report.
pub fn render(results : Array[VerifyResult]) -> String {
  if results.length() == 0 {
    return "（没有可执行的验证步骤）"
  }
  let buf = StringBuilder()
  for i, r in results {
    if i > 0 {
      buf.write_string("\n")
    }
    buf.write_string(
      "[\{r.label}] " +
      (if r.ok { "通过" } else { "失败" }) +
      "  (exit=\{r.exit_code})\n$ " + r.command + "\n",
    )
    if r.output != "" {
      buf.write_string(r.output)
      buf.write_string("\n")
    }
  }
  buf.to_string()
}

///|
/// Compact one-line status for UI banners.
pub fn summary_line(results : Array[VerifyResult]) -> String {
  if results.length() == 0 {
    return "未运行验证"
  }
  let buf = StringBuilder()
  for i, r in results {
    if i > 0 {
      buf.write_string(" · ")
    }
    buf.write_string(r.label)
    buf.write_string(if r.ok { " 通过" } else { " 失败" })
  }
  if all_ok(results) {
    "验证通过：" + buf.to_string()
  } else {
    "验证未通过：" + buf.to_string()
  }
}
