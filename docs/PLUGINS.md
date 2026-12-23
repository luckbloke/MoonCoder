# 插件系统

mooncoder 的插件是「清单 + 命令」：无需重新编译，把插件目录放到工作目录（或 exe 同目录）的 `plugins/` 下即可接入自定义工具。

## 目录结构

```
plugins/
  hello/
    plugin.json
    hello.cmd
```

也支持单文件清单：`plugins/hello.json`。

## 清单字段

```json
{
  "name": "hello",
  "description": "示例插件",
  "version": "1.0.0",
  "enabled": true,
  "tools": [
    {
      "name": "echo",
      "description": "回显参数",
      "parameters": {
        "type": "object",
        "properties": { "text": { "type": "string" } }
      },
      "command": "\"{plugin_dir}\\hello.cmd\""
    }
  ]
}
```

- `name`：插件唯一名；对外工具名会自动变成 `plugin_<插件名>_<工具名>`。
- `enabled`：安全默认关闭，需显式写 `"enabled": true` 才启用（未写或写 `"disabled": true` 均不加载）。
- `parameters`：JSON Schema 对象或字符串，直接传给 provider 的 tools 定义。
- `command`：通过 `cmd /c` 执行，可包含：
  - `{plugin_dir}`：清单所在目录
  - `{args_file}`：模型参数 JSON 的临时文件路径（带引号）
  - 若命令中没有 `{args_file}`，该路径会自动追加为最后一个参数。

### 结构化入口（推荐）

除 `command` 外，每个工具也可以声明结构化入口，由 mooncoder 直接构造 argv 执行（不经过手写引号）：

```json
{
  "name": "hello",
  "description": "示例插件",
  "version": "1.0.0",
  "tools": [
    {
      "name": "echo",
      "description": "回显参数",
      "parameters": { "type": "object", "properties": {} },
      "entry": "hello.cmd",
      "interpreter": "cmd",
      "args": ["--mode", "fast", "{args_file}"]
    }
  ]
}
```

- `entry`：相对插件目录的脚本或可执行文件路径（支持 `{plugin_dir}` 占位符）。
- `interpreter`：`python` / `node` / `powershell` / `cmd` / `bash` / `direct`（空 = 按扩展名推断；`direct` 直接运行原生可执行文件）。
- `args`：固定参数数组，支持 `{plugin_dir}` 与 `{args_file}` 占位符（展开后再校验 / 执行）；若未出现 `{args_file}` 会自动追加参数文件路径。
- 经 `cmd`（包括显式 `interpreter: "cmd"`、推断为 `.cmd` / `.bat`）执行时，入口路径与展开占位符后的每个参数都不允许包含 `"` `&` `|` `<` `>` `^` `%` 或换行；命中会在启动进程前返回「不安全字符」错误，同步与异步（桌面）路径一致。需要复杂 shell 语法时请改用 `command` 或内置 `run_command`，并自行承担清单可信度。

## 调用协议

模型发起工具调用时，mooncoder：

1. 把工具参数原样写入 `%TEMP%` 下本插件专用的临时 JSON 文件；
2. 展开 `{plugin_dir}` / `{args_file}` 占位符（结构化入口同时校验 cmd 不安全字符）；
3. 在工具工作目录执行命令（结构化入口固定在插件目录；`command` 模式在 agent 当前工作目录）；
4. 把 stdout + stderr 作为工具结果返回给模型。

示例 `hello.cmd`：

```bat
@echo off
chcp 65001 >nul
echo [hello plugin] args:
type "%~1"
```

## 搜索后端插件（`search_providers`）

插件清单可以声明零个或多个声明式 HTTP 搜索后端。启用插件后，后端会注册进核心 `web_search` 工具：默认 `auto` 在免费后端链 `Bing RSS → Firecrawl → Exa MCP` 之后按插件发现顺序追加（按名去重）；也可用 `web_search` 的 `provider` 参数或环境变量 `MOONCODER_SEARCH_PROVIDER=<后端名>` 单独指定。无需重新编译。

```json
{
  "name": "search-example",
  "description": "示例搜索插件",
  "version": "1.0.0",
  "enabled": true,
  "search_providers": [
    {
      "name": "my_search",
      "label": "我的搜索",
      "description": "示例 HTTP 搜索后端",
      "url": "https://api.example.com/search?q={query}&limit={max_results}",
      "method": "GET",
      "headers": { "Authorization": "Bearer {api_key}" },
      "body": "{\"query\": {query_json}, \"limit\": {max_results}}",
      "api_key_env": "MY_SEARCH_API_KEY",
      "response_format": "json",
      "items_path": "data.results",
      "title_field": "title",
      "url_field": "url",
      "snippet_field": "snippet",
      "timeout_ms": 15000
    }
  ]
}
```

字段说明：

- `name`：后端名（必填），归一化为小写，仅允许 `a-z0-9_-`；不能使用保留名 `auto` / `off` / `none` / `disabled` / `bing` / `bing_rss` / `bing-rss` / `firecrawl` / `exa`。
- `label` / `description`：显示标签与说明（`label` 默认等于 `name`）。
- `url`：必填，必须以 `http://` 或 `https://` 开头，支持占位符。
- `method`：`GET`（默认）或 `POST`；`headers`：请求头对象（值为字符串）；`body`：请求体模板（仅 POST 发送）。
- `api_key_env`：密钥环境变量名；模板中可使用 `{api_key}` / `{api_key_json}`。配置了该字段但环境变量缺失/为空会返回明确错误；模板使用密钥占位符但未配置 `api_key_env` 也会报错。
- `response_format`：`json`（默认）/ `rss` / `firecrawl` / `exa`（兼容别名 `bing_rss`/`bing-rss` → `rss`、`exa_sse`/`exa-sse` → `exa`）。
- `items_path`：结果数组所在的点号路径，默认 `results`；`.` 或 `$` 表示根，响应根直接是数组时也支持。
- `title_field` / `url_field` / `snippet_field`：结果项字段名（支持点号路径），默认 `title` / `url` / `snippet`；非 `http(s)` 链接会被忽略，标题为空时用 URL 兜底。
- `timeout_ms`：1000..60000，默认 15000。
- 后端级开关：`enabled` 默认 true，`"disabled": true` 可关闭该后端。
- 清单解析时非法条目（保留名、非 http(s) URL、非法 method/format、被禁用）会被跳过。

模板占位符：

| 占位符 | URL 中 | headers / body 中 |
| --- | --- | --- |
| `{query}` | UTF-8 百分号编码 | 原始查询 |
| `{query_json}` | 百分号编码的 JSON 字符串 | 带引号 JSON 字符串（含转义） |
| `{api_key}` | UTF-8 百分号编码 | 原始密钥 |
| `{api_key_json}` | 百分号编码的 JSON 字符串 | 带引号 JSON 字符串 |
| `{max_results}` | 数字 | 数字 |

请求头名必须是合法 token，值会自动清除 CR/LF/NUL 防注入；未提供 `User-Agent` 时自动附加 `mooncoder/0.2 web_search`，POST 且 body 非空时若未指定 `Content-Type` 自动补 `application/json`。

行为与内置后端一致：每次查询按 `auto` 回退链依次尝试，单个后端失败/空结果进入 60 秒冷却；输出仍带「外部不可信数据」声明，显示标签为 `<label>（搜索插件 <插件名>）`；权限规则 `allow|ask|deny web_search ...` 与并行只读语义保持不变。同步（curl）与异步（core/async/http）路径都支持插件后端。

点击 设置 → 插件 → 创建示例 会生成 `plugins/search-example/plugin.json`（默认禁用，以 Bing RSS 演示 `response_format: "rss"`；在 设置 → 插件 中启用后可用 `provider=bing_plugin_example` 单独指定，或追加到 `auto` 链尾。按上面的 JSON 示例改写 `url` / `response_format` / 字段映射即可接入自己的搜索服务）。

## 管理

- 设置 → 搜索：查看 `web_search` 当前 auto 回退链（内置 + 已启用插件后端）、环境变量 `MOONCODER_SEARCH_PROVIDER`、所有插件声明的搜索后端，并可直接启停对应插件或创建搜索示例。
- 设置 → 插件：查看插件、启停、重新扫描、打开目录、创建示例。
- `/plugins`：在对话里查看插件、工具与搜索后端列表。
- 插件启停状态保存在 `mooncoder-ui.json` 的 `plugins.disabled` 数组；桌面端与 CLI 均按该名单加载插件（CLI 扫描工作目录与 exe 旁的 `plugins/`）。
- 修改清单或新增插件后，点「重新扫描」或重启应用即可生效。
