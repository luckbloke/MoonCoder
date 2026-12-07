# mooncoder

用 [MoonBit](https://www.moonbitlang.com) 编写的 AI Agent 桌面客户端 —— DeepSeek Harness 风格聊天界面的 MoonBit 原生实现。

- **agent 循环**：多轮工具调用（list_dir / read_file / write_file / path_exists / run_command），危险操作弹窗授权
- **流式输出**：SSE 增量解析，思考链（reasoning）与正文实时显示，可折叠
- **provider**：OpenAI 兼容端点（默认智谱 GLM，可配置任意厂商），网络错误自动重试
- **桌面 UI**：gpui.mbt（win32-d3d11），会话侧栏 / 工作区面板 / 模型管理 / 5 套配色主题 / IME 跟随
- **能力服务**：MCP stdio（`--mcp`）与 HTTP JSON-RPC（`--serve [port]`）

## 构建

需要：MoonBit 工具链（含 core）、MSVC Build Tools（C 运行时编译）、可写 %TMP%。

```powershell
$env:MOON_HOME = "<工具链目录>"        # 含 bin/ 与 lib/
$env:PATH   = "$env:MOON_HOME\bin;$env:PATH"
$env:TMP    = "<可写临时目录>"; $env:TEMP = $env:TMP

moon build --target native cmd/desktop
```

产物：`_build\native\debug\build\cmd\desktop\desktop.exe`
（可选后处理：`scripts\finalize-desktop.ps1` 去控制台窗口 + 嵌入图标）

## 配置

首次运行在 exe 同目录创建 `mooncoder-ui.json`（也可不建，用环境变量）：

```json
{
  "theme": "default",
  "base_url": "https://api.z.ai/api/coding/paas/v4",
  "model": "glm-5.3-flash",
  "api_key": "",
  "models": [
    "glm-5.3-flash",
    { "id": "deepseek-chat", "base_url": "https://api.deepseek.com", "api_key": "sk-..." }
  ],
  "workdir": "",
  "permissions": { "dangerous": ["run_command", "write_file"] }
}
```

API key 优先级：ui json → 环境变量 `ZAI_CODING_CN_API_KEY` / `DEEPSEEK_API_KEY` → 同目录 `zai_key.txt`。

## 目录结构

```
cmd/desktop/   桌面入口（gpui.mbt 窗口、事件循环、场景绘制、交互命中）
agent.mbt      agent/tool 循环（流式 SSE、reasoning、多轮工具）
provider.mbt   provider protocol（native 异步 HTTP/SSE + sync curl 双传输）
tools.mbt      内置工具与执行（同步 libc / 异步 core-async 双路径）
config.mbt     配置与消息模型（JSON 编码）
jsffi.*.mbt    FFI（.js = Node 调试后端 / .native = Win32 libc）
mcp_stdio.mbt  MCP stdio 服务
service.mbt    HTTP JSON-RPC 服务（async 版）
winsock_service.mbt  HTTP JSON-RPC 服务（同步 winsock 版）
```

## 归档

`../archive/`：早期 CLI 入口（cmd-main-cli）、验证 harness（cmd-repro）等已移除的入口。
