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
- `enabled`：默认 `true`；写 `"disabled": true` 也可。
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

## 管理

- 设置 → 插件：查看插件、启停、重新扫描、打开目录、创建示例。
- `/plugins`：在对话里查看插件与工具列表。
- 插件启停状态保存在 `mooncoder-ui.json` 的 `plugins.disabled` 数组。
- 修改清单或新增插件后，点「重新扫描」或重启应用即可生效。
