# mooncoder

用 [MoonBit](https://www.moonbitlang.com) 编写的 AI Agent 桌面客户端 —— DeepSeek Harness 风格聊天界面的 MoonBit 原生实现。

- **agent 循环**：多轮工具调用（list_dir / read_file / write_file / path_exists / run_command），危险操作弹窗授权
- **插件系统**：`plugins/<name>/plugin.json` 声明式接入自定义工具，支持启停、重扫与示例脚手架（见 [docs/PLUGINS.md](docs/PLUGINS.md)）
- **多 Agent 协同**：规划 → 执行 → 验证/修复 → 审查，各阶段独立系统提示，流式展示
- **测试验证闭环**：自动识别 MoonBit / Node / Rust / Go / Python / CMake 等项目，运行构建与测试，失败回灌执行者自动修复；`/verify` 可手动触发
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
  "permissions": { "dangerous": ["run_command", "write_file"] },
  "collaboration": { "multi_agent": false, "auto_verify": true },
  "plugins": { "disabled": [] }
}
```

API key 优先级：ui json → 环境变量 `ZAI_CODING_CN_API_KEY` / `DEEPSEEK_API_KEY` → 同目录 `zai_key.txt`。

## 使用

设置（`Ctrl+,` 或菜单「设置」）分五个分区：

- **通用**：界面主题、API 端点、API Key、工作目录
- **模型**：多提供商卡片（名称 / 模型 ID / 端点 / Key 独立配置），支持添加、编辑、删除
- **权限**：危险工具执行前是否弹窗确认
- **插件**：查看/启停已发现插件、重新扫描、打开插件目录、创建示例插件
- **协作**：多 Agent 协同与自动测试验证开关

斜杠命令：

| 命令 | 作用 |
| --- | --- |
| `/verify` | 对当前工作目录运行构建与测试（自动识别项目类型，读取真实退出码） |
| `/plugins` | 列出已发现插件及其工具 |
| `/collab on\|off` | 切换多 Agent 协同（规划 → 执行 → 验证/修复 → 审查） |
| `/agents` | 说明各协作角色与当前状态 |
| `/settings` `/model` `/url` `/key` `/theme` `/themes` `/config` | 原有配置命令 |

多 Agent 协同默认关闭；开启后输入框提交会依次执行规划、执行、验证/修复（最多 2 轮）与审查，各阶段以横幅分隔并流式展示。

## 测试

```powershell
moon test --target native            # 全部包
moon test --target native plugin     # 插件发现 / 命名 / 启停
moon test --target native verify     # 项目识别 / 报告
moon test --target native .          # 插件工具派发
```

## 目录结构

```
cmd/desktop/         桌面入口（gpui.mbt 窗口、事件循环、场景绘制、交互命中）
plugin/              插件发现 / 清单解析 / 工具命名 / 示例脚手架
orchestrator/        多 Agent 流水线（规划 → 执行 → 验证/修复 → 审查）
verify/              项目类型检测、构建/测试执行、报告与失败回灌
agent.mbt            agent/tool 循环（流式 SSE、reasoning、多轮工具）
provider.mbt         provider protocol（native 异步 HTTP/SSE + sync curl 双传输）
tools.mbt            内置工具与执行（同步 libc / 异步 core-async 双路径）
runtime.mbt          运行时扩展工具注册、插件命令执行、带退出码的 shell
config.mbt           配置与消息模型（JSON 编码）
jsffi.*.mbt          FFI（.js = Node 调试后端 / .native = Win32 libc）
mcp_stdio.mbt        MCP stdio 服务
service.mbt          HTTP JSON-RPC 服务（async 版）
winsock_service.mbt  HTTP JSON-RPC 服务（同步 winsock 版）
docs/                插件等专题文档
```

## 归档

`../archive/`：早期 CLI 入口（cmd-main-cli）、验证 harness（cmd-repro）等已移除的入口。
