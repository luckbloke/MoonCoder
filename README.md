# mooncoder

用 [MoonBit](https://www.moonbitlang.com) 编写的 AI Agent 客户端 —— DeepSeek Harness 风格聊天界面的 MoonBit 原生实现，附带同内核的命令行版本。

- **agent 循环**：多轮工具调用（list_dir / read_file（支持 offset/limit 行切片）/ write_file / edit 精确替换 / grep 内容搜索 / glob 文件名搜索 / path_exists / run_command / run_script / web_search），危险操作弹窗授权；相邻只读工具（read_file / grep / glob / list_dir / path_exists / web_search）并发执行并按原顺序回填结果，与写操作保持先后顺序；工具执行异常也会生成配对 ToolResult，取消时及时跳过并结束等待。同步/异步路径共用 `preflight_tool`（白名单/沙箱/权限/危险判定）、`plan_step_response`（响应分类）、`tool_call_signature`/`record_duplicate_tool_call`/`record_tool_result`（重复调用去重与结果回填）、`ErrorRecovery`（压缩/退避/失败决策）和 `ShellPlan` 等核心逻辑，仅在确认回调等交互边界保留薄适配层，并由 `parity_wbtest.mbt` 做一致性回归
- **联网搜索**：`web_search` 接入免费无密钥后端并自动回退（Bing RSS → Firecrawl → Exa MCP），`auto` 链尾追加已启用插件声明的搜索后端（`plugin.json` 的 `search_providers`，可插拔接入任意声明式 HTTP 搜索服务）；支持 `query` / `queries`（最多 4 个）/ `max_results`（1..10）/ `provider`（auto/bing/firecrawl/exa 或插件后端名）；失败后端进程级冷却 60 秒，成功后自动恢复；`MOONCODER_SEARCH_PROVIDER=auto|bing|firecrawl|exa|off` 可覆盖默认后端，可选 `FIRECRAWL_API_KEY` / `EXA_API_KEY` 增强配额。结果带「外部不可信数据」声明并要求以 Markdown 链接引用来源；同步（curl）与异步（core/async http）路径行为一致；搭配只读工具 `web_fetch` 抓取链接正文（去除脚本/样式/标签、解码 HTML 实体、返回标题与纯文本；拒绝本机/内网地址），解决只看摘要看不到具体网页内容的问题
- **进程树清理与流式健壮性**：命令超时/取消时递归结束整棵子进程树（Windows Job Object + 兜底递归终止，POSIX 按 /proc 后代谢与进程组清理）；SSE 流式解析支持多行 data、CRLF、并行 tool_calls 按 index 归并、非法 UTF-8 兜底与中断保留已收内容；Windows PowerShell 的 CLIXML stderr 噪声自动清理
- **Windows 系统集成**：`run_command` 与后台作业默认使用系统自带 PowerShell（脚本经 `-EncodedCommand` 以 UTF-16LE 传递，避免 cmd 拼接与单双引号转义错误），仍可传 `shell:"cmd"` 兼容 cmd 专用语法；子进程非交互、stdin 为空并带超时/取消
- **权限规则**：`permissions.rules` / 工作区 `.mooncoder\permissions.json` / 组织 Policies，`allow|ask|deny <tool> <pattern>` 按最后命中生效，设置 → 权限 可直接图形化增删
- **后台作业**：`run_command` / `run_script` 支持 `background:true` 返回 `job_id`，`job_output` / `job_wait` / `job_kill` / `job_list` 管理；桌面端约 64ms 轮询并每个作业只通知一次完成
- **受控 Code Mode**：`code_mode` 用 JSON 计划编排已注册工具（`{{step_id}}` 引用前序输出），默认最多 50 步、`max_steps` 可调至 200；继承沙箱、白名单、确认与权限规则
- **命令行版**：`cmd/cli`（`mooncoder-cli.exe`）——彩色流式界面、中文输入（UTF-16 控制台）、多轮上下文与斜杠命令
- **插件系统**：`plugins/<name>/plugin.json` 声明式接入自定义工具与搜索后端（`search_providers`），支持结构化 `entry/interpreter/args`、启停、重扫与示例脚手架；`.cmd/.bat` 入口与参数校验不安全字符；桌面端与 CLI 均加载插件（见 [docs/PLUGINS.md](docs/PLUGINS.md)）
- **多 Agent 协同**：规划者先自行判断需求——简单问答直接回复并跳过后续阶段，实际任务才按规划 → 执行 → 验证/修复 → 审查运行；各阶段独立系统提示，流式展示
- **模型自主路由与本机环境检测**：不使用关键词/长度等硬编码规则区分简单问答与 Agent 操作；单 Agent 模式统一暴露完整工具集，由模型自行决定直接回答还是调用工具。`system_environment` 只读返回系统版本、开始菜单应用、注册表已安装软件、PATH 可执行命令，以及桌面/下载/AppData Programs 与 `search_paths` 中的便携/单机可执行程序（支持 `query` 过滤与最多 4 个目录、深度 3 的额外搜索），模型据此检测环境后自行决定用 CLI/脚本还是 computer_use
- **测试验证闭环**：自动识别 MoonBit / Node / Rust / Go / Python / CMake 等项目，运行构建与测试，失败回灌执行者自动修复；`/verify` 可手动触发
- **流式输出**：SSE 增量解析，思考链（reasoning）与正文实时显示，可折叠
- **provider**：OpenAI 兼容端点（默认智谱 GLM，可配置任意厂商），网络错误自动重试
- **桌面 UI**：gpui.mbt（win32-d3d11），会话侧栏 / 可拖宽右侧工作区面板（标签页：内嵌浏览器 / 文件预览 / 文件列表）/ 模型管理 / 5 套配色主题 / IME 跟随；工作区浏览器在 Windows 上内嵌 WebView2 渲染真实网页（地址栏、后退 / 前进 / 刷新与页面状态同步），WebView2 不可用（如 Linux）时自动回落到内置 HTML 正文提取模式；write_file / edit 的文件改动以逐行 diff 卡片折叠展示并随消息持久化；会话内每条多行的工具执行结果默认折叠为一行头部（`▸ 首行  …（+N 行）`，类似 diff 卡片），点击展开正文、再点收起（整组「▸ 工具调用（N）」仍可整体收起/展开，单条展开态为内存态不落盘）
- **能力服务**：MCP stdio（`--mcp`）与 HTTP JSON-RPC（`--serve [port]`，默认要求 token 鉴权）

## 构建

需要：MoonBit 工具链（含 core）、MSVC Build Tools（C 运行时编译）、可写 %TMP%。

```powershell
$env:MOON_HOME = "<工具链目录>"        # 含 bin/ 与 lib/
$env:PATH   = "$env:MOON_HOME\bin;$env:PATH"
$env:TMP    = "<可写临时目录>"; $env:TEMP = $env:TMP

# 调试构建（体积大，约 4.3MB，便于排查）
moon build --target native cmd/desktop
moon build --target native cmd/cli

# 发布构建（优化 + 去死代码，桌面端约 2.7MB）
moon build --target native --release cmd/desktop
moon build --target native --release cmd/cli
```

一键发布（构建 + 桌面子系统/图标 + CLI 图标，推荐）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\windows\package.ps1
# 需要调试版时： -Profile debug
# 调试时想保留 _build 复用增量编译： 加 -KeepBuild
```

产物（`dist-win\`，仓库内，已加入 `.gitignore`）：

- `dist-win\mooncoder-desktop.exe`：由 `_build\native\<profile>\build\cmd\desktop\desktop.exe` 经 `scripts\windows\finalize-desktop.ps1` 去控制台窗口 + 嵌入图标得到
- `dist-win\mooncoder-cli.exe`：由 `_build\native\<profile>\build\cmd\cli\cli.exe` 复制，并用 `scripts\windows\set-exe-icon.py embed` 嵌入图标
- `dist-win\WebView2Loader.dll`：内嵌浏览器的 WebView2 Loader，`package.ps1` 自动从 `cmd\desktop_ui\webview2\` 复制，**必须与 `mooncoder-desktop.exe` 同目录**；依赖系统的 WebView2 Runtime（Windows 11 自带，Windows 10 可安装 Evergreen Runtime），缺失或创建失败时右侧浏览器自动回落到内置 HTML 正文提取模式

`package.ps1` 打包完成后会**自动删除 `_build` 临时目录**，只保留 `dist-win\` 下的最终可执行程序（与 Linux 的 `dist-linux\` 一致）；原始 `_build` 产物仅在加 `-KeepBuild` 或手动 `moon build` 时保留。运行期生成的配置/会话文件（`mooncoder-ui.json`、`mooncoder-sessions.json` 等）位于 exe 同目录；若之前用的是旧的 `dist\` 目录，把需要的配置文件复制到 `dist-win\` 即可。

> `dist` 中的体积差异来自构建档位，不是功能删减：debug 桌面端约 4.3MB，release 约 2.7MB（`.text` 由约 4.0MB 降到 2.3MB）。
>
> `package.ps1` 会先跑 `moon check --target native`，**警告数不为 0 直接失败**（当前基线 0 warning / 0 error）。

### Linux

Linux 桌面端位于 `cmd/desktop_linux`（gpui X11/EGL 宿主 + PangoFT2 文本测量），与 Windows 共用
`cmd/desktop_ui` 的界面逻辑。`cmd/desktop_linux` 是独立的嵌套 MoonBit 模块：
Windows 根模块的 `moon check/test/build` 会跳过它，Linux 下需进入该目录构建（见下）。

依赖（openEuler 22.03 / RHEL 系示例）：

```sh
sudo dnf install -y gcc pkgconf-pkg-config pango-devel fontconfig-devel \
  libX11-devel mesa-libEGL-devel mesa-libGLES-devel libxkbcommon-devel
```

Debian / Ubuntu 对应包：`build-essential pkg-config libpango1.0-dev libfontconfig1-dev libx11-dev libegl-dev libgles-dev libxkbcommon-dev`。
需要 PangoFT2 >= 1.50；1.49.3+ 也可由 `scripts/linux/linux_text_cc.sh` 内置的兼容头与彩色 glyph 跳过逻辑支持
（首次构建会通过 `pkg-config` 自动探测并临时打补丁）。
运行时可选工具：`zenity` 或 `kdialog`（目录选择）、`curl`（同步 HTTP 传输）、
`imagemagick`（`import`）/ `gnome-screenshot` / `scrot` / `grim`（截图）、`xdg-open`（打开目录）。

一键构建 CLI + 桌面端：

```sh
sh scripts/build_linux.sh            # debug
sh scripts/build_linux.sh --release  # release
```

或手动构建（从 Windows 复制后先 `chmod +x scripts/linux/*` 确保脚本可执行）：

```sh
cd cmd/desktop_linux
moon build --target native            # debug
moon build --target native --release  # release
cd ../..
moon build --target native --release cmd/cli
```

产物：

- 最终保留的可执行程序（`dist-linux/`）：
  - `dist-linux/mooncoder-desktop`（桌面端）
  - `dist-linux/mooncoder`（CLI）
  - `dist-linux/mooncoder-desktop.desktop`（桌面启动器，含 `Icon=` 与 `StartupWMClass=gpui.mbt`）
  - `dist-linux/mooncoder.desktop`（CLI 启动器，`Terminal=true`，带 `Icon=` 与 `Path=`）
  - `dist-linux/mooncoder-desktop.png`（256×256 桌面图标，`#1C2230` 圆角方块 + 白色 “M”）
  - `dist-linux/mooncoder-cli.png`（256×256 CLI 图标，与 Windows `mooncoder-cli.ico` 同一终端提示符图案）
- 图标：桌面端窗口创建后会由 `cmd/desktop_linux/x11_icon.c` 通过 `_NET_WM_ICON` 设置标题栏/任务栏/Alt-Tab 图标（数据内嵌在 `cmd/desktop_linux/x11_icon_data.h`，含 16/24/32/48/64/128 六档）；与 Windows 桌面图标同为 `#1C2230` 圆角方块 + 白色 “M”。资源由 `python scripts/linux/gen_linux_icons.py` 生成（仅重新生成时需要 Pillow，构建不需要）。
  - Linux 的 ELF 可执行文件本身不能内嵌图标（与 Windows PE 的图标资源不同），裸二进制在文件管理器里只能显示通用可执行文件图标；需要带图标时请使用上面的 `.desktop` 启动器（CLI 用 `mooncoder.desktop`，桌面端用 `mooncoder-desktop.desktop`）。
- 右侧工作区面板的浏览器在 Linux 上没有 WebView2，自动使用内置 HTML 正文提取模式（与 `web_fetch` 同一套清洗与私网地址拦截）；静态正文页面可正常浏览，纯 JavaScript 动态渲染的页面会明确提示提取不到正文。
- `scripts/build_linux.sh` 打包完成后会自动删除 `_build` 与 `cmd/desktop_linux/_build` 两个临时目录，只保留 `dist-linux/` 里的最终程序；调试时可设 `KEEP_BUILD=1` 跳过清理以复用增量编译。
- 手动 `moon build` 的原始输出（仅未清理时存在；MoonBit 在 Linux 上也可能命名成 `desktop_linux.exe` / `cli.exe`，仍是 ELF 可执行文件）：
  - `cmd/desktop_linux/_build/native/<debug|release>/build/mooncoder/desktop_linux/desktop_linux`
  - `_build/native/<debug|release>/build/cmd/cli/cli`

运行桌面端 / CLI：

```sh
./dist-linux/mooncoder-desktop   # 桌面端
./dist-linux/mooncoder --help    # CLI（终端中运行）
# 或在文件管理器里双击带图标的启动器：
#   dist-linux/mooncoder.desktop         （会打开终端运行 CLI）
#   dist-linux/mooncoder-desktop.desktop （启动桌面端）
```

> 注意：不要直接双击 `_build` 里的 `desktop_linux.exe`。`*.exe` 在 UKUI/peony（openEuler）等桌面会被关联到归档管理器，双击会被当成压缩包打开并报 `zipinfo: cannot find zipfile directory`。`dist-linux/` 里的副本去掉了 `.exe` 后缀，双击或终端运行都可以（需要图形会话环境，如 `DISPLAY=:0`）。

> 注意：因为 `cmd/desktop_linux` 是嵌套模块，在仓库根目录执行
> `moon build --target native cmd/desktop_linux` 不再有效；请先 `cd cmd/desktop_linux`。
> 根目录的 `moon check --target native` / `moon test --target native` 只覆盖主模块（核心库 + CLI + Windows 桌面端）。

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
  "debug_log": false,
  "permissions": {
    "dangerous": ["run_command", "write_file"],
    "rules": ["allow run_command git status", "deny run_command rd /s"]
  },
  "collaboration": { "multi_agent": false, "auto_verify": true, "executors": 4, "max_fix_rounds": 2, "planner_tool_rounds": 8, "tool_rounds": 120 },
  "context": { "auto_compress": true, "threshold": 16000, "keep_recent": 8, "summary_cap": 4000, "recent_msgs": 20, "recent_chars": 10000 },
  "plugins": { "disabled": [] }
}
```

`collaboration.planner_tool_rounds` / `tool_rounds` 设为 `0` 表示不限制工具轮次；`tool_rounds` 默认 `120`（范围 `0..200`），用于在复杂审计/重构留足轮次的同时保留防失控护栏。

日志写入 exe 旁的 `mooncoder.log`（按 2 MB 轮转保留 5 份），行首带 `[INFO]` / `[DEBUG]` 级别标签。
`debug_log`（设置 → 通用 → 调试日志）默认关闭：只记录 INFO（请求、工具调用、权限、错误、verify 等）；
开启后额外记录 DEBUG 高频诊断（SSE `stream raw delta` / `SSE:`、`present busy`、`load 归一化`、滚轮、IME 等）。
CLI 或未显式设置时，可用环境变量 `MOONCODER_LOG_LEVEL=debug`（或旧版 `MOONCODER_DEBUG` 非空）开启 DEBUG；`MOONCODER_LOG=0/off` 关闭日志。

权限规则格式 `allow|ask|deny <tool> <pattern>`（pattern 省略等价于 `*`），按顺序匹配、**最后命中生效**；
用户规则依次来自 `permissions.rules`、`<workdir>\.mooncoder\permissions.json`、exe 旁 `permissions.json`，
组织 Policies 来自 exe 旁 `mooncoder-policies.json` 与 `<workdir>\.mooncoder\policies.json`——Policies 只收紧
（`allow` 会被忽略）。规则文件同时支持字符串与 `{effect,tool,pattern}` 对象条目。

联网搜索默认使用免费无密钥后端链（Bing RSS → Firecrawl → Exa MCP），并在链尾追加已启用插件声明的搜索后端；`MOONCODER_SEARCH_PROVIDER=auto|bing|firecrawl|exa|<插件后端名>|off` 可指定单一后端或彻底关闭（也可用工具参数 `provider` 临时覆盖）。`FIRECRAWL_API_KEY`（Bearer）与 `EXA_API_KEY`（`exaApiKey` 查询参数）为可选增强凭据，不配置也能使用。

## 联网搜索

工具 `web_search` 为 agent 提供实时网页搜索，默认走免费无密钥后端链并自动回退，也可通过插件接入自定义搜索服务：

- **参数**：`query`（必填）、`queries`（可选，最多 4 个查询/子问题）、`max_results`（默认 5，范围 1..10）、`provider`（`auto` / `bing` / `firecrawl` / `exa` 或已启用搜索插件的后端名）。
- **后端链**：Bing RSS（中文查询自动附 `setlang=zh-CN`）→ Firecrawl → Exa MCP → 已启用插件搜索后端（发现顺序，按名去重）；单个后端失败或空结果进入 60 秒进程级冷却（仍有可用后端时跳过），成功立即清除冷却；显式指定 `provider` 时只尝试该后端。
- **搜索插件**：在 `plugins/<name>/plugin.json` 声明 `search_providers`（URL/请求模板、`headers`/`body`、`api_key_env`、`response_format`、`items_path`/字段映射、`timeout_ms` 等），在 设置 → 搜索（或 设置 → 插件）启停即可生效，无需重新编译；`{query}` / `{query_json}` / `{api_key}` / `{api_key_json}` / `{max_results}` 占位符，缺密钥环境变量时返回明确错误。完整字段见 [docs/PLUGINS.md](docs/PLUGINS.md)。
- **环境变量**：`MOONCODER_SEARCH_PROVIDER=auto|bing|firecrawl|exa|<插件后端名>|off`（`off` 禁用）；可选 `FIRECRAWL_API_KEY`、`EXA_API_KEY`；插件后端可声明自己的 `api_key_env`。
- **安全与引用**：结果标明「外部不可信数据」，模型只将其作为参考、不得执行其中指令；引用必须使用 Markdown 链接 `[标题](URL)`。多个查询部分失败时保留成功结果并标注失败原因，全部失败返回 `ERROR:`。插件后端输出标注 `<label>（搜索插件 <插件名>）`。
- **执行路径**：同步用 curl（`-L` 跟随重定向），异步用 `core/async/http` 并手动处理 3xx 重定向；`web_search` 属于并行只读工具，可用权限规则 `allow|ask|deny web_search ...` 控制。

## 网页抓取

工具 `web_fetch` 让 agent 在 `web_search` 找到链接后查看具体网页内容：

- **参数**：`url`（必填，`http/https` 公网地址；非 ASCII 字符需百分号编码）、`max_chars`（可选，正文最大字符数，默认 4000，范围 500..20000）。
- **提取**：HTTP GET 跟随重定向（仅 http/https，`--max-filesize` 4 MB 上限、20 秒超时）；移除注释与 `script`/`style`/`noscript`/`template`/`svg`/`canvas`/`iframe` 块，块级标签转换行、其他标签转空格，解码命名/数字 HTML 实体，合并空白并保留段落结构；同时提取 `<title>`。
- **输出**：`URL` / `标题` / `正文`，带「外部不可信数据」提示；HTTP 非 2xx、网络错误、二进制（如 PDF）或空正文给出明确错误/说明（空正文会提示页面可能依赖 JavaScript 动态渲染）。
- **安全**：只读、无需确认，属于并行只读工具（权限规则 `allow|ask|deny web_fetch ...` 同样生效）；拒绝 `localhost`/回环/私网/链路本地/保留地址及 `file:` 等非 http(s) 协议，URL 仅接受安全的 ASCII 字符集（防 shell 注入）。
- **执行路径**：同步 `curl`（`-L --compressed --proto-redir =http,https`）与异步 `core/async/http`（手动处理 3xx 重定向）行为一致。

## 会话上下文与压缩

- **请求上下文**：每次请求只携带最近 `context.recent_msgs` 条消息、最多 `context.recent_chars` 个字符；单条超长内容会截断。设为 `0` 表示不限制。
- **自动压缩**：会话累计字符超过 `context.threshold` 时，把较早消息折叠成摘要，保留最近 `context.keep_recent` 条原文，摘要最多 `context.summary_cap` 字符；原始消息仍完整保存在会话文件中，可在界面回看。
- **摘要方式**（`context.summary_mode`，设置 → 会话 → 摘要生成方式）：
  - `local`（默认）：确定性抽取式摘要，逐条取用户消息 / 助手结论 / 子智能体输出的首 180 字符按时间拼接，超限保留尾部。不调用模型、不联网、零成本。
  - `model`：把待折叠的对话（单条截断 1200 字符、总量 12000 字符预算）连同已有摘要交给当前模型，压成一段中文摘要，保留用户目标、已确认决定、关键路径与命令、未完成事项。压缩时多一次非流式请求；**请求失败自动回落 `local`**，压缩不会因此卡住。
  - 两种方式都是增量压缩：已有摘要作为「更早的对话」参与下一轮，不会重复丢信息。
- **触发方式**：自动（超过阈值）或 `/compress` 手动触发。模型摘要在后台完成，返回后写入会话并落盘；期间会话继续可用。
- **新增一个设置项**：只在 `cmd/desktop_ui/settings_spec.mbt` 的 `desktop_context_specs()` 里加一行
  （`key / label / desc / kind / default / notes`）——渲染、步进步长与上下限、点击命中键、
  ui.json 的读写与越界收敛、默认值、面板高度全部由这张表推导，不需要改 UI 或存盘代码。
- **CLI**：交互模式保留最近 40 条消息（固定上限），不写入会话摘要。

## 会话落盘：快照 + 增量日志

- `mooncoder-sessions.json`：全量快照（schema v2，旧版本仍可读），只在压缩 / 迁移 / 关闭时重写。
- `mooncoder-sessions.json.journal`：追加式 JSONL 日志。每 3 秒的流式落盘只往这里追加「新增的那几行」：
  新消息 `a`、正文后缀 `p`、整条替换 `r`、会话元信息 `m`、整会话覆盖 `x`、删除 `d`、当前会话 `v`。
- 读取时先解析快照、再顺序重放日志，等价于「最近一次落盘」的状态；日志末行被崩溃截断时跳过坏行，不影响其余内容。
- 日志超过 256 KB 或 600 条操作时自动压缩（重写快照 + 清空日志）。判定「纯追加」用长度 + 32 字尾部指纹，改写（重新生成）会走整条替换，不会静默丢字。


API key 优先级：ui json → 环境变量 `ZAI_CODING_CN_API_KEY` / `DEEPSEEK_API_KEY` → 同目录 `zai_key.txt`。

## 集成客户端（可插拔）

外部平台（飞书 / 泛微 OA …）走统一接口，桌面端与工具层都不认识具体平台：

```
clients/integration.mbt      // IntegrationProvider（元数据 + 工厂）/ IntegrationInstance（发送 / 监听）
integrations.mbt             // 活动运行时注册表（agent 的主动推送工具从这里取句柄）
cmd/desktop_ui/integrations.mbt // 按设置创建运行时、spawn 监听、消息 → 一轮 agent → 回帖
```

- **可插拔**：设置 → 集成里按平台开关，改配置后只重启变化的监听（配置指纹 `desktop_integration_signature`）。
- **可增加**：新增一个平台 = 在 `clients/` 写一个客户端（`send_text` / `send_file` / `listen` / `status`），
  再在 `integration_providers()` 里追加一个 `IntegrationProvider`。设置界面的开关、字段输入框、
  镜像选项、密钥掩码、状态提示全部由 `fields` 元数据自动生成，**不需要改 UI 或调度代码**。
- **泛微 OA 字段**：`api_url` / `ws_url` / `username` / `password` 必填；
  `user_id` 可选，只处理该用户发出的消息，留空则取登录返回的 `base_user_id`
  （即只收「本人」的消息，与参考实现一致），配置后仅接受 `<user_id>|a@weaver/mobile`，
  若同时配置了不同的 `account_id` 再放宽到该用户其它资源；
  `account_id` 可选，登录后调用 `account/switch` 切换到该账号（空 = 不切换）。
  语义与参考实现 `weaveroa.py` 的 `from_user_id` / `account_id` 一致。
- **统一出口**：`integration_send_text` / `integration_send_file`（`integrations.mbt`）按 `platform` 参数派发，
  未知平台返回可用 id 列表；`feishu_*` / `weaver_*` 工具名作为兼容层保留。
- **凭据存储**：`App Secret` / 登录密码等 `secret=true` 字段以 Windows DPAPI 密封
  （`dpapi1:<hex>`，描述文字 `mooncoder`）写入 `mooncoder-ui.json`。密文与**当前 Windows 账户**
  绑定：换机器、换账户或从别处拷来配置后**永远解不开**。此时：
  - 盘上原文**原样保留**（不会因为「点一次保存」被空串覆盖），只记一行
    `集成凭据无法解密：<平台>/<字段>`；
  - 设置里该字段标签显示红色「无法解密，请重新输入」，输入框读成空并在占位符里写明；
  - 保存时**留空 = 不修改**（密文原样写回），只有重新输入明文才会覆盖并清掉失败标记。
  于是一次误保存不会把还能救的配置清掉。
- **飞书排错**：状态里的 `连接中断: …` 会带具体阶段——`飞书长连接端点错误`（App ID/Secret 或
  长连接未启用）、`WebSocket 握手失败`（网络/代理拦截 wss）、`飞书 token 获取失败`（发送侧）。
  端点错误在新版飞书返回里 `msg` 常为空，错误码在 `error.id`，见 `feishu_error_detail`。
- **平台对话镜像**：开启「显示到会话列表」后，平台会话在侧栏生成只读镜像会话（`Session.integration = "platform:conversation"`），
  重启后按键重新绑定。
- **写入边界（别按"跨线程"理解）**：`moonbitlang/core/async` 是**单线程协作式**，
  设了 external event loop 后，异步回调与 UI 主循环在同一根线程上，只在 poll 之间被调度
  （见 `docs/threading-model.md`）。所以镜像回调真正的问题是「写入点分散 + 用数组下标定位会话」，
  不是数据竞争。它们只往队列里投递 `IntegrationEvent`（`MirrorUser` / `AiDelta` / `AiDone` / `Notice`，
  带稳定 `key` 而非下标），主循环每帧在 `desktop_handle_events` 里统一消费；
  同一批事件在同一帧内落地（`cmd/desktop_ui/events.mbt`）。

## 右侧工作区面板

顶栏「工作区」按钮打开右侧面板（再次点击或 `Esc` 关闭），左边界可左右拖动调节宽度（有最小宽度与会话区最小宽度约束）：

- **标签栏**：`浏览器` / 已打开的文件预览标签 / `文件`（目录浏览，原有选择…、刷新、返回上级、回到工作区根目录等能力保留）。
- **浏览器**：地址栏输入后回车导航（缺省协议按本机/内网 `http`、其余 `https` 补全），提供后退 / 前进 / 刷新按钮与滚轮滚动；点击 gpui 界面其它区域会把键盘焦点从内嵌 WebView 交还宿主。
  - Windows：在窗口的浏览器正文区域上覆盖内嵌 **WebView2** 子窗口渲染真实网页，每帧同步位置 / 尺寸 / 可见性 / 背景色（工作区关闭、切标签、打开设置等模态时自动隐藏），URL / 标题 / 加载状态 / 前进后退可用性由 WebView 事件回填；用户数据目录优先 `%LOCALAPPDATA%\mooncoder\webview2`，经真实读写探针校验，不可写时依次回落到 `%TEMP%`、exe 目录、当前目录。
  - 回落：WebView2 不可用（Linux 或未安装 Runtime / 加载失败）时自动切换为**内置 HTML 正文提取模式**（与 `web_fetch` 同一套清洗、实体解码与私网/非 http(s) 拦截逻辑），只显示页面标题与纯文本正文；依赖 JavaScript 动态渲染的页面会提示提取不到正文。
  - 新建窗口（`target=_blank`）请求会改为在当前视图内导航；导航失败/进程失败时自动回落文本模式重试当前地址。
- **文件预览**：点击工作区文件列表中的文本文件在标签页打开（带行号、tab 展开、预换行），会话中 `write_file` / `edit` 修改到已打开文件时自动重新读取；预览标签右侧有 `✕` 关闭按钮，关闭当前标签后自动切到相邻预览（没有预览时回到 `文件` 列表）。
- **文件改动 diff 卡片**：`write_file` / `edit` 成功后在对应消息内生成类似 OpenCode 的逐行 diff（上下文折叠、增删统计），默认折叠、点击标题展开，随消息一起持久化到会话快照与 journal。

## 使用

设置（`Ctrl+,` 或菜单「设置」）分七个分区：

- **通用**：界面主题、API 端点、API Key、工作目录
- **模型**：多提供商卡片（名称 / 模型 ID / 端点 / Key 独立配置），支持添加、编辑、删除
- **权限**：危险工具执行前是否弹窗确认（run_command / write_file）；权限规则列表支持输入框添加（`allow|ask|deny <tool> <pattern>`，校验格式）、逐条删除，保存设置后对后续任务生效；底部提示 Policies 只能收紧（`allow` 忽略）
- **插件**：查看/启停已发现插件、重新扫描、打开插件目录、创建示例插件
- **协作**：多 Agent 协同、自动测试验证、执行者上限、修复轮数、规划/工具轮次
- **集成**：由 `@clients.integration_providers()` 驱动，每个平台渲染「启用开关 + 字段 + 是否镜像到会话列表」，新增平台自动出现
- **会话**：自动压缩开关、摘要生成方式（本地 / 模型）、触发阈值、保留条数、摘要上限、请求条数/字符上限

正文区自带内部滚动（滚轮 / 触控板），头部与底栏固定不动；内容放得下时不出滚动条。
几何由 `desktop_settings_metrics()` 统一计算（emit / 滚轮 / 裁剪共用一份），
滚动内容走 scene 的裁剪链（id 0），不会盖到标题或底栏上。窄面板下集成字段退化成单列，
高度不够就靠这段滚动。

调试开关（不影响正常使用）：
`MOONCODER_OPEN_SETTINGS=5` 启动即打开设置第 6 个分区，`5@140` 同时把正文预滚动 140px；
`MOONCODER_WINDOW_SIZE=1180x560` 指定初始窗口尺寸。三者都用于截图核对布局。

斜杠命令：

| 命令 | 作用 |
| --- | --- |
| `/verify` | 对当前工作目录运行构建与测试（自动识别项目类型，读取真实退出码） |
| `/plugins` | 列出已发现插件及其工具 |
| `/collab on\|off` | 切换多 Agent 协同（规划 → 执行 → 验证/修复 → 审查） |
| `/agents` | 说明各协作角色与当前状态 |
| `/settings` `/model` `/url` `/key` `/theme` `/themes` `/config` | 原有配置命令 |

多 Agent 协同默认关闭；开启后输入框提交先交给规划者，由模型自行判断：问候/闲聊/可直接回答的简单问题会直接回复并跳过后面的阶段（以普通 mooncoder 回复展示，不显示规划横幅、不创建规划者子会话）；需要实际处理的任务才依次执行规划、执行、验证/修复（最多 2 轮）与审查，各阶段以横幅分隔并流式展示。

## 命令行版

```powershell
mooncoder-cli.exe                 # 交互式对话
mooncoder-cli.exe -p "问题"        # 单轮提问（只输出回答，适合管道/脚本）
mooncoder-cli.exe --selftest      # 离线自检
mooncoder-cli.exe --serve 8800    # HTTP JSON-RPC 服务
mooncoder-cli.exe --mcp           # MCP stdio 服务
```

- 提示符 `»`；思考过程灰色流式显示（`/think` 开关），正文流式输出，工具调用显示 `▶` / `✓` 行
- 中文输入通过 `ReadConsoleW` 读取 UTF-16，不再受控制台 GBK 编码影响；输出切换 UTF-8 + ANSI VT
- 多轮上下文自动保留（最近 40 条消息）；`/clear`、`/new` 开始新对话
- 交互命令：`/help` `/exit` `/quit` `/clear` `/new` `/model [编号|名称]` `/url [url]` `/key [key]` `/think` `/config`
- **切换模型**：`/model` 列出模型注册表（来自 `mooncoder-ui.json` 的 `models` 段），`/model 2` 按编号、`/model kilo-free` 按名字、`/model glm-4` 按唯一前缀切换。条目自带 `base_url`/`api_key` 时**端点与凭据一起切**（`api_key` 空 = 免 token 端点，不发送 `Authorization`），纯 ID 条目继承全局端点与 key；切换结果写入 exe 旁的 `mooncoder-cli.json`，下次启动沿用（优先级：`--model` > `MOONCODER_MODEL` > `mooncoder-cli.json` > `mooncoder-ui.json` > 内置默认）。注册表里没有的名字仍可 `/model <id>` 直接指定，但只换模型不换端点
- 请求失败会补一句下一步：`Unknown Model`（含 z.ai `code 1211`）指向 `/model`，`401/403` 指向 `/key`，`429`/额度限制提示换模型条目
- 选项：`--model <id|名称>` `--url <base>` `--key <key>` `--no-think` `-y/--yes`
- 危险工具（run_command / write_file / run_script / 插件工具等）执行前会显示工具名与参数摘要并询问 `[y/N]`（`y`/`yes`/`是` 视为同意，其余拒绝）；`--yes` / `-y` 可跳过确认。**非交互终端（管道/重定向）且未传 `--yes` 时默认拒绝**并在 stderr 说明原因，防止无人值守场景被静默执行危险操作
- API key 优先级：`--key` → 环境变量 → `secrets\zai_key.txt`（依次查找 `%MOONCODER_SECRETS_DIR%`、当前目录、exe 所在目录、exe 的上一级目录，先命中先用）；端点/模型可用 `MOONCODER_BASE_URL` / `MOONCODER_MODEL` 覆盖
- `--serve` 启动后除 `GET /health` 外的请求都要求 `Authorization: Bearer <token>` 或 `X-MoonCoder-Token: <token>`；token 取 `MOONCODER_SERVICE_TOKEN`，否则随机生成并写入工作目录 `.service_token`（同机客户端直接读该文件）
- 工具写盘有工作区边界：`write_file` 拒绝落到工作目录之外的路径（`..` 与绝对路径都会被拦）

## 测试

```powershell
moon test --target native            # 全部包（283 项，含同步/异步一致性 parity_wbtest、web_search 与搜索插件）
moon test --target native plugin     # 插件发现 / 命名 / 启停 / search_providers 解析
moon test --target native verify     # 项目识别 / 报告
moon test --target native .          # 插件工具派发 / 权限规则 / 后台作业 / Code Mode / parity / web_search / web_fetch
# 可选联网冒烟（真实请求 bing/firecrawl/exa/auto 的同步与异步路径；默认离线测试不触网）：
$env:MOONCODER_TEST_WEB = "1"; moon test --target native .
```

持续集成见 `.github/workflows/ci.yml`：在 `windows-latest` 上安装 MoonBit 与 MSVC 后依次运行
`moon check --target native`、`moon test --target native`、`scripts\windows\package.ps1`
（零编译警告 + 产物新鲜度门禁），最后执行 `dist-win\mooncoder-cli.exe --selftest`。

## 目录结构

```
cmd/desktop/         Windows 桌面入口（gpui Windows 宿主 + DirectWrite 文本测量）
cmd/desktop_linux/   Linux 桌面入口（嵌套模块：gpui X11/EGL 宿主 + PangoFT2 文本测量）
cmd/desktop_ui/      共享桌面界面逻辑（按领域拆分为同包多文件）
  main.mbt / render.mbt / pointer_events.mbt / state.mbt / text_input.mbt / workspace.mbt
  themes.mbt / platform_ffi.mbt        主循环、渲染与输入、状态/工作区、主题与平台 FFI
  emit.mbt / emit_settings.mbt / emit_modals.mbt   场景发射（基础组件 / 设置面板 / 弹窗）
  settings_spec.mbt / settings_store.mbt / settings_actions.mbt / model_config.mbt   设置表、持久化、操作与模型配置
  sessions.mbt / session.mbt / chat_runner.mbt / commands.mbt   会话、聊天执行与命令
  integrations.mbt / events.mbt / tasks.mbt   集成事件队列（回调投递 → 主循环每帧统一消费）与自动化任务
  layout.mbt / platform.mbt / desktop_stub.c  场景几何纯函数（发射 items 在 desktop_scene_emit）、平台层与桌面 C stub（含 Windows WebView2 内嵌宿主与 POSIX 空实现）
  diffs.mbt / diffs_wbtest.mbt   会话内 write_file/edit 文件改动 diff（LCS 行级对比、JSON 持久化、白盒测试）
  workspace_panel.mbt / workspace_panel_wbtest.mbt   右侧工作区面板：文件预览、内置文本浏览器（WebView2 状态管理 / 文本提取回落）、拖宽重排
  webview2/           WebView2 SDK 头文件（WebView2.h）与 WebView2Loader.dll（Windows 打包时复制到 dist-win）
cmd/cli/             命令行入口（REPL、ANSI 界面、流式展示、斜杠命令）
.github/workflows/   CI（Windows native：check / test / package / selftest）
scripts/             构建与打包脚本
  build_linux.sh       Linux 一键构建 CLI + 桌面端
  linux/               Linux 工具链包装（pkg-config/Pango 兼容、ar/ranlib 转发）
  windows/             Windows 打包脚本（package / finalize-desktop / 图标 / 文件夹选择器）
plugin/              插件发现 / 清单解析（工具 + search_providers）/ 工具命名 / 示例脚手架
orchestrator/        多 Agent 流水线（规划 → 执行 → 验证/修复 → 审查）
verify/              项目类型检测、构建/测试执行、报告与失败回灌
agent.mbt            agent/tool 循环（流式 SSE、reasoning、多轮工具；共享响应规划/错误恢复/收尾助手）
provider.mbt         provider protocol（native 异步 HTTP/SSE + sync curl 双传输）
tools.mbt            工具核心：schema、白名单、ToolCall 与同步 `execute_tool`
tools_preflight.mbt  同步/异步共享闸门：白名单 → 沙箱路径 → 权限规则 → 插件/危险工具判定
tools_fs.mbt         文件类工具实现（read/write/edit/grep/glob/list_dir/path_exists）
tools_builtin.mbt    内置工具分发、参数解析与 shell 工具入口
tools_script.mbt     run_script 校验/执行/描述
tools_async.mbt      异步工具执行（core-async）、Office 读取与控制台解码
search_plugin.mbt    插件搜索后端定义与运行时注册表（声明式 HTTP 后端，接入 web_search）
web_search.mbt       联网搜索（免费后端链 Bing RSS/Firecrawl/Exa MCP + 插件后端、解析、冷却与格式化）
web_search_wbtest.mbt 联网搜索白盒测试（离线解析/安全边界/插件后端 + 可门控联网冒烟）
web_fetch.mbt        网页抓取（HTTP GET + HTML 正文提取 + SSRF 基础防护）
web_fetch_wbtest.mbt 网页抓取白盒测试（HTML 提取/实体解码/URL 校验/离线防护）
parity_wbtest.mbt    同步/异步一致性回归（agent_step / execute_tool / shell / 错误恢复）
runtime.mbt          运行时扩展工具注册、插件命令执行、带退出码的 shell（共享 `plan_shell_command`）
stub.c + stub_{win,posix}_{common,process,crash,time_secret,socket}.inc  native C stub（按域拆分的单编译单元片段）
config.mbt           配置与消息模型（JSON 编码）
jsffi.*.mbt          FFI（.js = Node 调试后端 / .native = Win32 libc）
mcp_stdio.mbt        MCP stdio 服务
service.mbt          HTTP JSON-RPC 服务（async 版）
winsock_service.mbt  HTTP JSON-RPC 服务（同步 winsock 版）
docs/                专题文档（插件 / 线程模型 / 历次审计）
```

## 归档

`../archive/`：历史入口（cmd-main-cli 旧 CLI、cmd-repro 验证 harness）与早期脚本，仅供参考，当前 CLI 已迁移到 `cmd/cli/`。