test "detect project kinds from marker files" {
  let tmp = @mooncoder.js_env_get("TEMP")
  let base = if tmp == "" { "D:\\mooncoder\\temp\\mooncoder-verify-test" } else { tmp + "\\mooncoder-verify-test" }
  @mooncoder.ensure_dir(base)
  let mod = base + "\\moon.mod"
  @mooncoder.js_write_file(mod, "name = \"demo\"\n")
  let plan = detect_project(base)
  println("kind=" + plan.kind() + " steps=" + plan.steps().length().to_string())
  assert_eq(plan.kind(), "MoonBit")
  assert_eq(plan.steps().length(), 2)
  assert_eq(plan.steps()[0].label(), "构建")
  assert_eq(plan.steps()[1].label(), "测试")
}

test "unknown project has no steps" {
  let tmp = @mooncoder.js_env_get("TEMP")
  let base = if tmp == "" { "D:\\mooncoder\\temp\\mooncoder-empty" } else { tmp + "\\mooncoder-empty" }
  @mooncoder.ensure_dir(base)
  let plan = detect_project(base)
  assert_eq(plan.has_steps(), false)
}

test "report helpers" {
  let ok = [
    VerifyResult::make("构建", "build", "ok", 0, true),
    VerifyResult::make("测试", "test", "ok", 0, true),
  ]
  let bad = [VerifyResult::make("构建", "build", "boom", 2, false)]
  assert_true(all_ok(ok))
  assert_true(!all_ok(bad))
  assert_true(summary_line(ok).contains("验证通过"))
  assert_true(summary_line(bad).contains("验证未通过"))
  assert_true(render(ok).contains("[构建] 通过"))
}
