test "sample plugin scaffold is discoverable" {
  let tmp = @mooncoder.js_env_get("TEMP")
  let base = if tmp == "" { "D:\\mooncoder\\temp\\mooncoder-plugin-test" } else { tmp + "\\mooncoder-plugin-test" }
  @mooncoder.ensure_dir(base)
  let _ = ensure_sample(base)
  let list = discover(base)
  println("discovered=" + list.length().to_string())
  let mut hello : Plugin? = None
  for p in list {
    println("  " + p.name() + " enabled=" + p.enabled().to_string() + " tools=" + p.tools().length().to_string())
    if p.name() == "hello" {
      hello = Some(p)
    }
  }
  assert_true(hello is Some(_))
  let p = match hello {
    Some(p) => p
    None => abort("hello plugin missing")
  }
  assert_eq(p.tools().length(), 1)
  assert_eq(tool_full_name(p.name(), p.tools()[0].name()), "plugin_hello_echo")
  let defs = tool_defs(list, [])
  assert_true(defs.length() >= 1)
  let defs_off = tool_defs(list, ["hello"])
  assert_eq(defs_off.length(), 0)
}
