/// 编码自测：打印 encode_request 产物，验证
/// 1) 单条合并 system；2) 空 token 时 auth_headers 不含 Authorization；
/// 3) flatten 历史为 user/assistant 纯文本；4) env_append=false 降级。
fn sample_history() -> Array[@mooncoder.Msg] {
  @mooncoder.test_history()
}

/// 子串出现次数（UTF-16 单位）。
fn count_occurrences(s : String, needle : String) -> Int {
  let mut count = 0
  let n = s.length()
  let k = needle.length()
  if k == 0 || n < k {
    return 0
  }
  let mut i = 0
  while i + k <= n {
    if s.substring(start=i, end=i + k) == needle {
      count += 1
      i += k
    } else {
      i += 1
    }
  }
  count
}

async fn main {
  let cfg = @mooncoder.Config::make("", "http://mock/v1", "test-model")
  // 1) 默认请求（合并单 system + tools）
  let body = @mooncoder.encode_request(cfg, sample_history())
  let system_count = count_occurrences(body, "\"role\":\"system\"")
  let env_merged = body.contains("SYS\\n\\n运行环境")
  println("[1] system 条数=\{system_count} 环境并入=\{env_merged}")
  // 2) 空 token：auth_headers 不含 Authorization（无 Bearer 值）
  let headers = @mooncoder.auth_headers("")
  let mut bearer_empty = true
  let mut bearer_count = 0
  for _k, v in headers {
    if v.contains("Bearer") {
      bearer_count += 1
      bearer_empty = false
    }
  }
  let empty_msg = if bearer_empty { "无 Bearer（正确）" } else { "存在 Bearer（错误）" }
  println("[2] 空 token: \{empty_msg} 头条数=\{bearer_count}")
  let headers2 = @mooncoder.auth_headers("sk-x")
  let mut bearer2 = ""
  for _k, v in headers2 {
    if v.contains("Bearer") {
      bearer2 = v
    }
  }
  let b2msg = if bearer2 != "" { bearer2 } else { "（无）" }
  println("[2b] 有 token Bearer=\{b2msg}（应为 Bearer sk-x）")
  // 3) 工具不支持降级：无 tools + 纯文本历史
  let body2 = @mooncoder.encode_request(
    cfg,
    @mooncoder.flatten_history_to_text(sample_history()),
    system="SYS",
    tools=false,
    env_append=false,
  )
  let has_tools = body2.contains("\"tools\"")
  let has_tool_role = body2.contains("\"role\":\"tool\"")
  let has_tool_calls = body2.contains("tool_calls")
  let flat_note = body2.contains("我调用了工具 list_dir")
  let flat_result = body2.contains("[工具 list_dir 返回结果]")
  println("[3] 降级请求 tools=\{has_tools}（应 false） tool角色=\{has_tool_role}（应 false） tool_calls=\{has_tool_calls}（应 false）")
  println("[3b] 扁平化助手文本=\{flat_note}（应 true） 结果并入user=\{flat_result}（应 true）")
  println("[样例] \{@mooncoder.js_substr(body2, 0, 400)}")
  @mooncoder.multimodal_selftest("D:\\mooncoder\\temp\\test-photo.png")
  println("[O1] docx: " + @mooncoder.test_office_extract("D:\\mooncoder\\temp\\office-test\\测试文档.docx"))
  println("[O2] xlsx: " + @mooncoder.test_office_extract("D:\\mooncoder\\temp\\office-test\\测试表格.xlsx"))
  println("[O3] pptx: " + @mooncoder.test_office_extract("D:\\mooncoder\\temp\\office-test\\测试演示.pptx"))
  println("[O4] 损坏文件: " + @mooncoder.test_office_extract("D:\\mooncoder\\temp\\desktop-dbg.log"))
}

