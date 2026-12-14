/// 产品版本号（唯一真源）。
///
/// CLI 横幅 / `--version`、桌面端「关于」、MCP `serverInfo.version` 都读这里，
/// 避免各处写死字符串后漏改（之前 CLI 显示 0.1.0 而桌面端也是 0.1.0，
/// 版本升级时容易只改一处）。
pub let app_version : String = "0.2.0"
