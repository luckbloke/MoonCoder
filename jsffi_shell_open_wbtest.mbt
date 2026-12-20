///|
/// 手动验证：打开插件目录的完整链路（exe_dir\plugins）。
/// 运行：moon test --target native . -f jsffi_shell_open_wbtest.mbt
test "shell_open plugins dir end-to-end" {
  let base = test_tmp_base("mooncoder-shell-open-test")
  let dir = test_path([base, "plugins"])
  log_append("=== shell_open 测试开始 ===")
  log_append("ensure_dir 前 is_dir=" + js_is_dir(dir).to_string())
  ensure_dir(dir)
  log_append("ensure_dir 后 is_dir=" + js_is_dir(dir).to_string())
  assert_true(js_is_dir(dir))
  // 嵌套目录创建验证
  let nested = test_path([base, "ensure-dir", "a", "b", "c"])
  ensure_dir(nested)
  log_append("nested is_dir=" + js_is_dir(nested).to_string())
  assert_true(js_is_dir(nested))
  // 打开目录（Windows 走 explorer.exe，Linux 走 xdg-open/gio）
  js_shell_open(dir)
  log_append("=== shell_open 测试结束 ===")
}
