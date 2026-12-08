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

## 调用协议

模型发起工具调用时，mooncoder：

1. 把工具参数原样写入 `%TEMP%\mooncoder-plugin-args.json`；
2. 展开 `{plugin_dir}` / `{args_file}` 占位符；
3. 在 agent 当前工作目录执行命令；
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
