// 测试公共辅助：按宿主平台拼出临时目录与路径，避免 Linux 上使用 Windows
// 分隔符导致路径失效，同时保持 Windows 行为不变。

///|
fn test_path(parts : Array[String]) -> String {
  let mut out = ""
  for part in parts {
    out = join_path(out, part)
  }
  out
}

///|
fn test_tmp_base(name : String) -> String {
  let tmp = if is_windows() {
    let t = js_env_get("TEMP")
    if t == "" {
      js_env_get("TMP")
    } else {
      t
    }
  } else {
    let t = js_env_get("TMPDIR")
    if t == "" {
      "/tmp"
    } else {
      t
    }
  }
  let root = if tmp == "" { "." } else { tmp }
  let base = join_path(root, name)
  ensure_dir(base)
  base
}
