// Computer-use 工具（Windows）：截屏、鼠标、键盘、窗口管理。
//
// 底层走 PowerShell + user32 P/Invoke（Add-Type），脚本用 -EncodedCommand 传
// UTF-16LE base64，避免引号/中文转义问题。异步路径用 async_run_command（不阻塞
// UI 线程），CLI 同步路径用 js_run_command_in。

///|
/// 共享的 user32 / 截屏 P/Invoke 前缀。
let computer_u32 : String =
  #|$ProgressPreference='SilentlyContinue'
  #|try { Add-Type -AssemblyName System.Windows.Forms } catch {}
  #|try { Add-Type -AssemblyName System.Drawing } catch {}
  #|try {
  #|Add-Type @"
  #|using System;
  #|using System.Text;
  #|using System.Runtime.InteropServices;
  #|public class MCU {
  #|  public delegate bool EnumProc(IntPtr h, IntPtr l);
  #|  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  #|  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, int d, UIntPtr e);
  #|  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  #|  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  #|  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  #|  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  #|  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  #|  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  #|  public static IntPtr FindByTitle(string part) {
  #|    IntPtr found = IntPtr.Zero;
  #|    EnumWindows(delegate(IntPtr h, IntPtr l) {
  #|      if (!IsWindowVisible(h)) return true;
  #|      var sb = new StringBuilder(512);
  #|      GetWindowText(h, sb, 512);
  #|      if (sb.ToString().IndexOf(part, StringComparison.OrdinalIgnoreCase) >= 0) { found = h; return false; }
  #|      return true;
  #|    }, IntPtr.Zero);
  #|    return found;
  #|  }
  #|}
  #|"@ } catch {}

///|
/// 异步执行 PowerShell 脚本（返回合并输出）。直接走 powershell -EncodedCommand，
/// 不再套一层 cmd /c，避免引号二次解析。
async fn computer_run_async(script : String, cwd : String) -> String raise {
  let r = exec_powershell_async(script, cwd~, timeout_ms=120000)
  if r.timed_out {
    "ERROR: 命令执行超时（120 秒）"
  } else if r.spawn_error != "" {
    "ERROR: " + r.spawn_error
  } else {
    r.combined().trim().to_owned()
  }
}

///|
/// 同步执行 PowerShell 脚本（CLI 路径）。
fn computer_run_sync(script : String, cwd : String) -> String {
  let r = exec_powershell_sync(script, cwd~, timeout_ms=120000)
  if r.timed_out {
    "ERROR: 命令执行超时（120 秒）"
  } else if r.spawn_error != "" {
    "ERROR: " + r.spawn_error
  } else {
    r.combined().trim().to_owned()
  }
}

///|
/// 从参数 JSON 取整数（兼容数字与数字字符串）。
fn computer_int_arg(args : @json.Json, key : String, default : Int) -> Int {
  match args {
    @json.Object(map) =>
      match map.get(key) {
        Some(@json.Number(n, ..)) => n.to_int()
        Some(@json.String(s)) => {
          let t = s.trim()
          let mut neg = false
          let mut i = 0
          let mut acc = 0
          let mut ok = false
          if i < t.length() && (t[i] == '-' || t[i] == '+') {
            neg = t[i] == '-'
            i += 1
          }
          while i < t.length() {
            let c = t[i]
            if c >= '0' && c <= '9' {
              acc = acc * 10 + (c.to_int() - 48)
              ok = true
              i += 1
            } else {
              break
            }
          }
          if ok && i == t.length() {
            if neg {
              -acc
            } else {
              acc
            }
          } else {
            default
          }
        }
        _ => default
      }
    _ => default
  }
}

///|
/// 从参数 JSON 取布尔值。
fn computer_bool_arg(args : @json.Json, key : String, default : Bool) -> Bool {
  match args {
    @json.Object(map) =>
      match map.get(key) {
        Some(@json.True) => true
        Some(@json.False) => false
        Some(@json.String(s)) => s.trim().to_lower() == "true"
        _ => default
      }
    _ => default
  }
}

///|
/// 是否为 computer-use 工具名。
pub fn is_computer_tool(name : String) -> Bool {
  match name {
    "computer_screenshot"
    | "computer_click"
    | "computer_move"
    | "computer_type"
    | "computer_key"
    | "computer_scroll"
    | "computer_windows"
    | "computer_focus" => true
    _ => false
  }
}

///|
/// 生成鼠标/键盘/窗口控制脚本（含公共 P/Invoke 前缀）。
fn computer_script(body : String) -> String {
  computer_u32 + "\n" + body
}

///|
/// 把 "ctrl+shift+s" 之类的组合键转换成 SendKeys 语法。
/// 支持 ctrl/alt/shift/win 修饰键与常见命名键（enter/esc/tab/space/
/// backspace/delete/up/down/left/right/home/end/pgup/pgdn/f1..f12）。
fn computer_sendkeys_combo(key : String) -> String {
  let lower = key.trim().to_lower()
  let parts : Array[String] = []
  let cur = StringBuilder()
  for ch in lower {
    if ch == '+' {
      parts.push(cur.to_string().trim().to_owned())
      cur.reset()
    } else {
      cur.write_char(ch)
    }
  }
  parts.push(cur.to_string().trim().to_owned())
  if parts.length() == 0 {
    return ""
  }
  let sb = StringBuilder()
  let last_idx = parts.length() - 1
  for i, p in parts {
    if i < last_idx {
      match p {
        "ctrl" | "control" => sb.write_string("^")
        "alt" => sb.write_string("%")
        "shift" => sb.write_string("+")
        "win" | "meta" => sb.write_string("#")
        _ => ()
      }
    }
  }
  let k = parts[last_idx]
  match k {
    "enter" | "return" => sb.write_string("{ENTER}")
    "esc" | "escape" => sb.write_string("{ESC}")
    "tab" => sb.write_string("{TAB}")
    "space" => sb.write_string(" ")
    "backspace" | "bs" => sb.write_string("{BACKSPACE}")
    "delete" | "del" => sb.write_string("{DELETE}")
    "insert" | "ins" => sb.write_string("{INSERT}")
    "up" => sb.write_string("{UP}")
    "down" => sb.write_string("{DOWN}")
    "left" => sb.write_string("{LEFT}")
    "right" => sb.write_string("{RIGHT}")
    "home" => sb.write_string("{HOME}")
    "end" => sb.write_string("{END}")
    "pgup" | "pageup" => sb.write_string("{PGUP}")
    "pgdn" | "pagedown" => sb.write_string("{PGDN}")
    "f1" => sb.write_string("{F1}")
    "f2" => sb.write_string("{F2}")
    "f3" => sb.write_string("{F3}")
    "f4" => sb.write_string("{F4}")
    "f5" => sb.write_string("{F5}")
    "f6" => sb.write_string("{F6}")
    "f7" => sb.write_string("{F7}")
    "f8" => sb.write_string("{F8}")
    "f9" => sb.write_string("{F9}")
    "f10" => sb.write_string("{F10}")
    "f11" => sb.write_string("{F11}")
    "f12" => sb.write_string("{F12}")
    _ =>
      // 普通字符：转义 SendKeys 特殊字符
      for ch in k {
        match ch {
          '+' | '^' | '%' | '~' | '(' | ')' | '{' | '}' | '[' | ']' => {
            sb.write_char('{')
            sb.write_char(ch)
            sb.write_char('}')
          }
          _ => sb.write_char(ch)
        }
      }
  }
  sb.to_string()
}

///|
/// 构建某个 computer-use 工具的 PowerShell 脚本（execute 路径共用）。
fn computer_build_script(call : ToolCall) -> String {
  let args = parse_args(call.arguments)
  match call.name {
    "computer_screenshot" => {
      let script =
        #|$b=[System.Windows.Forms.SystemInformation]::VirtualScreen
        #|try {
        #|  $bmp=New-Object System.Drawing.Bitmap $b.Width,$b.Height
        #|  $g=[System.Drawing.Graphics]::FromImage($bmp)
        #|  $g.CopyFromScreen($b.X,$b.Y,0,0,$bmp.Size)
        #|  $dir=Join-Path $env:TEMP 'mooncoder-shots'
        #|  if (!(Test-Path $dir)) { [void](New-Item -ItemType Directory -Path $dir) }
        #|  $p=Join-Path $dir ('shot-' + [guid]::NewGuid().ToString('N') + '.png')
        #|  $bmp.Save($p,[System.Drawing.Imaging.ImageFormat]::Png)
        #|  $g.Dispose(); $bmp.Dispose()
        #|  Write-Output $p
        #|} catch { Write-Output ('ERROR: 截屏失败: ' + $_.Exception.Message) }
      computer_script(script)
    }
    "computer_click" => {
      let x = computer_int_arg(args, "x", 0)
      let y = computer_int_arg(args, "y", 0)
      let button = match string_arg(args, "button") {
        Some(b) => b.trim().to_lower()
        None => "left"
      }
      let dbl = computer_bool_arg(args, "double", false)
      let (down, up) = match button {
        "right" => (0x0008, 0x0010)
        "middle" => (0x0020, 0x0040)
        _ => (0x0002, 0x0004)
      }
      let times = if dbl { 2 } else { 1 }
      computer_script(
        "try {\n[Mcu]::SetCursorPos(\{x}, \{y}) | Out-Null\nStart-Sleep -Milliseconds 80\nfor ($i=0; $i -lt \{times}; $i++) {\n  [Mcu]::mouse_event(\{down},0,0,0,[UIntPtr]::Zero)\n  Start-Sleep -Milliseconds 40\n  [Mcu]::mouse_event(\{up},0,0,0,[UIntPtr]::Zero)\n  Start-Sleep -Milliseconds 60\n}\nWrite-Output 'OK: clicked (\{x}, \{y}) button=\{button}'\n} catch { Write-Output ('ERROR: 点击失败: ' + $_.Exception.Message) }",
      )
    }
    "computer_move" => {
      let x = computer_int_arg(args, "x", 0)
      let y = computer_int_arg(args, "y", 0)
      computer_script(
        "try {\n[Mcu]::SetCursorPos(\{x}, \{y}) | Out-Null\nWrite-Output 'OK: moved to (\{x}, \{y})'\n} catch { Write-Output ('ERROR: 移动鼠标失败: ' + $_.Exception.Message) }",
      )
    }
    "computer_type" => {
      let text = match string_arg(args, "text") {
        Some(t) => t
        None => ""
      }
      let quoted = ps_quote(text)
      computer_script(
        "try {\nSet-Clipboard -Value '\{quoted}'\nStart-Sleep -Milliseconds 120\n[System.Windows.Forms.SendKeys]::SendWait('^v')\nStart-Sleep -Milliseconds 80\nWrite-Output 'OK: typed \{text.length()} chars'\n} catch { Write-Output ('ERROR: 输入失败: ' + $_.Exception.Message) }",
      )
    }
    "computer_key" => {
      let key = match string_arg(args, "key") {
        Some(k) => k
        None => ""
      }
      let seq = computer_sendkeys_combo(key)
      let quoted = ps_quote(seq)
      computer_script(
        "try {\n[System.Windows.Forms.SendKeys]::SendWait('\{quoted}')\nStart-Sleep -Milliseconds 60\nWrite-Output 'OK: key \{ps_quote(key)}'\n} catch { Write-Output ('ERROR: 按键失败: ' + $_.Exception.Message) }",
      )
    }
    "computer_scroll" => {
      let x = computer_int_arg(args, "x", -1)
      let y = computer_int_arg(args, "y", -1)
      let amount = computer_int_arg(args, "amount", 3)
      let move_prefix = if x >= 0 && y >= 0 {
        "[Mcu]::SetCursorPos(\{x}, \{y}) | Out-Null\nStart-Sleep -Milliseconds 60\n"
      } else {
        ""
      }
      let step = if amount >= 0 { 120 } else { -120 }
      let n = if amount >= 0 { amount } else { -amount }
      computer_script(
        "try {\n\{move_prefix}for ($i=0; $i -lt \{n}; $i++) {\n  [Mcu]::mouse_event(0x0800,0,0,\{step},[UIntPtr]::Zero)\n  Start-Sleep -Milliseconds 50\n}\nWrite-Output 'OK: scrolled \{amount}'\n} catch { Write-Output ('ERROR: 滚动失败: ' + $_.Exception.Message) }",
      )
    }
    "computer_windows" => {
      let script =
        #|try {
        #|  $out=New-Object System.Text.StringBuilder
        #|  $cb=[MCU+EnumProc]{
        #|    param($h,$l)
        #|    if ([MCU]::IsWindowVisible($h)) {
        #|      $sb=New-Object System.Text.StringBuilder 512
        #|      [void][MCU]::GetWindowText($h,$sb,512)
        #|      $t=$sb.ToString().Trim()
        #|      if ($t -ne '') { [void]$out.AppendLine($t) }
        #|    }
        #|    return $true
        #|  }
        #|  [void][MCU]::EnumWindows($cb,[IntPtr]::Zero)
        #|  $s=$out.ToString().Trim()
        #|  if ($s -eq '') { Write-Output '（没有可见的顶层窗口）' } else { Write-Output $s }
        #|} catch { Write-Output ('ERROR: 枚举窗口失败: ' + $_.Exception.Message) }
      computer_script(script)
    }
    "computer_focus" => {
      let title = match string_arg(args, "title") {
        Some(t) => t
        None => ""
      }
      let quoted = ps_quote(title)
      computer_script(
        "try {\n$h=[MCU]::FindByTitle('\{quoted}')\nif ($h -eq [IntPtr]::Zero) {\n  Write-Output 'ERROR: 未找到标题包含 \"\{quoted}\" 的窗口'\n} else {\n  [void][MCU]::ShowWindow($h,9)\n  [void][MCU]::SetForegroundWindow($h)\n  Start-Sleep -Milliseconds 120\n  Write-Output 'OK: focused window'\n}\n} catch { Write-Output ('ERROR: 聚焦窗口失败: ' + $_.Exception.Message) }",
      )
    }
    _ => ""
  }
}

///|
/// 异步执行 computer-use 工具（desktop 路径）。
async fn computer_execute_async(call : ToolCall, cwd : String) -> String raise {
  if !is_windows() {
    let script = computer_linux_command(call)
    if script == "" {
      return "ERROR: 未知 computer 工具 " + call.name
    }
    log_append("computer-use(linux): \{call.name}")
    let out = async_run_command(script, cwd)
    if call.name == "computer_screenshot" && !out.has_prefix("ERROR") && out.trim() != "" {
      "截图已保存到: " + out.trim().to_owned() + "（可用附件/read 方式查看）"
    } else {
      out
    }
  } else {
  let script = computer_build_script(call)
  if script == "" {
    return "ERROR: 未知 computer 工具 " + call.name
  }
  log_append("computer-use: \{call.name}")
  let out = computer_run_async(script, cwd)
  let cut = if out.length() > 8000 { 8000 } else { out.length() }
  let trimmed = if out.length() > 8000 {
    substr_by_code(out, 0, cut) + "…"
  } else {
    out
  }
  if call.name == "computer_screenshot" && !trimmed.has_prefix("ERROR") {
    "截图已保存到: " + trimmed.trim().to_owned() + "（可用附件/read 方式查看）"
  } else {
    trimmed
  }
  }
}

///|
/// 同步执行 computer-use 工具（CLI 路径）。
fn computer_execute_sync(call : ToolCall, cwd : String) -> String {
  if !is_windows() {
    let script = computer_linux_command(call)
    if script == "" {
      return "ERROR: 未知 computer 工具 " + call.name
    }
    log_append("computer-use(linux,sync): \{call.name}")
    let out = js_run_command_in(script, cwd)
    if call.name == "computer_screenshot" && !out.has_prefix("ERROR") && out.trim() != "" {
      "截图已保存到: " + out.trim().to_owned() + "（可用附件/read 方式查看）"
    } else {
      out
    }
  } else {
  let script = computer_build_script(call)
  if script == "" {
    return "ERROR: 未知 computer 工具 " + call.name
  }
  log_append("computer-use(sync): \{call.name}")
  let out = computer_run_sync(script, cwd)
  if call.name == "computer_screenshot" && !out.has_prefix("ERROR") && out.trim() != "" {
    "截图已保存到: " + out.trim().to_owned() + "（可用附件/read 方式查看）"
  } else {
    out
  }
  }
}

///|
/// 生成 Linux（X11）computer-use 的 shell 命令；缺少 xdotool/截图工具时返回明确错误。
fn computer_linux_command(call : ToolCall) -> String {
  let args = parse_args(call.arguments)
  let need_xdotool = "command -v xdotool >/dev/null 2>&1 || { echo 'ERROR: Linux 下需要安装 xdotool'; exit 0; }; "
  match call.name {
    "computer_screenshot" => {
      let path = native_tmp_file("mooncoder-shot-", ".png")
      "p=" + sh_quote_arg(path) +
      "; if command -v import >/dev/null 2>&1; then import -window root \"$p\" >/dev/null 2>&1 && echo \"$p\" || echo 'ERROR: 截屏失败'; elif command -v gnome-screenshot >/dev/null 2>&1; then gnome-screenshot -f \"$p\" >/dev/null 2>&1 && echo \"$p\" || echo 'ERROR: 截屏失败'; elif command -v scrot >/dev/null 2>&1; then scrot -o \"$p\" >/dev/null 2>&1 && echo \"$p\" || echo 'ERROR: 截屏失败'; elif command -v grim >/dev/null 2>&1; then grim \"$p\" >/dev/null 2>&1 && echo \"$p\" || echo 'ERROR: 截屏失败'; else echo 'ERROR: 未找到截图工具（import/gnome-screenshot/scrot/grim）'; fi"
    }
    "computer_click" => {
      let x = computer_int_arg(args, "x", 0)
      let y = computer_int_arg(args, "y", 0)
      let btn = match string_arg(args, "button") {
        Some(b) => if b == "right" { 3 } else if b == "middle" { 2 } else { 1 }
        None => 1
      }
      let dbl = computer_bool_arg(args, "double", false)
      let repeat = if dbl { " --repeat 2 --delay 80" } else { "" }
      need_xdotool +
      "xdotool mousemove " +
      x.to_string() +
      " " +
      y.to_string() +
      " click" +
      repeat +
      " " +
      btn.to_string() +
      " && echo 'OK: clicked'"
    }
    "computer_move" => {
      let x = computer_int_arg(args, "x", 0)
      let y = computer_int_arg(args, "y", 0)
      need_xdotool +
      "xdotool mousemove " +
      x.to_string() +
      " " +
      y.to_string() +
      " && echo 'OK: moved'"
    }
    "computer_type" => {
      let text = match string_arg(args, "text") {
        Some(t) => t
        None => ""
      }
      need_xdotool + "xdotool type --clearmodifiers --delay 12 " + sh_quote_arg(text) + " && echo 'OK: typed'"
    }
    "computer_key" => {
      let key = match string_arg(args, "key") {
        Some(k) => k
        None => ""
      }
      let parts : Array[String] = []
      for p in key.trim().to_lower().split("+") {
        let s = p.to_owned().trim().to_owned()
        let mapped = match s {
          "esc" => "Escape"
          "enter" | "return" => "Return"
          "tab" => "Tab"
          "space" => "space"
          "backspace" => "BackSpace"
          "delete" | "del" => "Delete"
          "up" => "Up"
          "down" => "Down"
          "left" => "Left"
          "right" => "Right"
          "home" => "Home"
          "end" => "End"
          "pgup" | "pageup" => "Prior"
          "pgdn" | "pagedown" => "Next"
          "win" => "Super_L"
          "alt" => "Alt_L"
          "ctrl" | "control" => "Control_L"
          "shift" => "Shift_L"
          other => other
        }
        parts.push(mapped)
      }
      let combo_sb = StringBuilder()
      for i, s in parts {
        if i > 0 {
          combo_sb.write_char('+')
        }
        combo_sb.write_string(s)
      }
      let combo = combo_sb.to_string()
      need_xdotool + "xdotool key --clearmodifiers " + sh_quote_arg(combo) + " && echo 'OK: key'"
    }
    "computer_scroll" => {
      let has_pos = match (string_arg(args, "x"), string_arg(args, "y")) {
        (Some(_), Some(_)) => true
        _ => false
      }
      let amount = computer_int_arg(args, "amount", 3)
      let btn = if amount >= 0 { 4 } else { 5 }
      let n = if amount == 0 { 1 } else if amount < 0 { -amount } else { amount }
      let mv = if has_pos {
        "xdotool mousemove " +
        computer_int_arg(args, "x", 0).to_string() +
        " " +
        computer_int_arg(args, "y", 0).to_string() +
        " && "
      } else {
        ""
      }
      need_xdotool +
      mv +
      "xdotool click --repeat " +
      n.to_string() +
      " " +
      btn.to_string() +
      " && echo 'OK: scrolled'"
    }
    "computer_windows" =>
      need_xdotool +
      "xdotool search --onlyvisible --name '.*' 2>/dev/null | while read w; do xdotool getwindowname \"$w\" 2>/dev/null; done | awk 'NF && !seen[$0]++'"
    "computer_focus" => {
      let title = match string_arg(args, "title") {
        Some(t) => t
        None => ""
      }
      need_xdotool +
      "w=$(xdotool search --onlyvisible --name " +
      sh_quote_arg(title) +
      " 2>/dev/null | head -n1); if [ -z \"$w\" ]; then echo " +
      sh_quote_arg("ERROR: 未找到标题包含 " + title + " 的窗口") +
      "; else xdotool windowactivate --sync \"$w\" 2>/dev/null || xdotool windowactivate \"$w\" 2>/dev/null; echo 'OK: focused window'; fi"
    }
    _ => ""
  }
}

///|
/// system_environment 只读检测脚本模板：返回操作系统、当前用户、开始菜单应用、
/// 注册表卸载项中的已安装软件、PATH 中的可执行命令，以及常见目录/额外目录中的
/// 便携或单机可执行程序（.exe/.com/.cmd/.bat/.lnk）。
/// 支持可选过滤词 <QUERY> 与额外搜索目录 <EXTRA_PATHS>，供模型自行判断可用软件
/// 与是否使用 computer_use。
let system_environment_script_template : String =
  #|$ProgressPreference='SilentlyContinue'
  #|$ErrorActionPreference='SilentlyContinue'
  #|$q='<QUERY>'
  #|$extra=@(<EXTRA_PATHS>)
  #|function MatchName($s) {
  #|  if ($q -eq '') { return $true }
  #|  if ($s -eq $null) { return $false }
  #|  return ($s.ToString().IndexOf($q, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
  #|}
  #|$out=New-Object System.Text.StringBuilder
  #|try {
  #|  $os=Get-CimInstance Win32_OperatingSystem
  #|  [void]$out.AppendLine('OS: ' + $os.Caption + ' | Version: ' + $os.Version + ' | Arch: ' + $os.OSArchitecture)
  #|} catch { [void]$out.AppendLine('OS: (query failed) ' + $_.Exception.Message) }
  #|[void]$out.AppendLine('Computer: ' + $env:COMPUTERNAME + ' | User: ' + $env:USERNAME)
  #|[void]$out.AppendLine('PowerShell: ' + $PSVersionTable.PSVersion.ToString())
  #|if ($q -ne '') { [void]$out.AppendLine('Filter: ' + $q) }
  #|[void]$out.AppendLine('')
  #|[void]$out.AppendLine('Start menu apps:')
  #|try {
  #|  $apps=@(Get-StartApps | Where-Object { MatchName $_.Name } | Sort-Object Name)
  #|  [void]$out.AppendLine('  count: ' + $apps.Count)
  #|  $i=0
  #|  foreach ($a in $apps) {
  #|    if ($i -ge 80) { break }
  #|    [void]$out.AppendLine('  ' + $a.Name)
  #|    $i++
  #|  }
  #|  if ($apps.Count -gt 80) { [void]$out.AppendLine('  ... (' + ($apps.Count - 80) + ' more, use query to filter)') }
  #|} catch { [void]$out.AppendLine('  (Get-StartApps unavailable)') }
  #|[void]$out.AppendLine('')
  #|$seen=@{}
  #|$sw=New-Object System.Collections.ArrayList
  #|$keys=@(
  #|  'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
  #|  'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
  #|  'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
  #|)
  #|foreach ($k in $keys) {
  #|  Get-ItemProperty $k | Where-Object { $_.DisplayName -and -not $_.SystemComponent } | ForEach-Object {
  #|    $n=$_.DisplayName.ToString().Trim()
  #|    if ($n -ne '' -and (MatchName $n) -and -not $seen.ContainsKey($n)) {
  #|      $seen[$n]=$true
  #|      $v=if ($_.DisplayVersion) { ' ' + $_.DisplayVersion } else { '' }
  #|      [void]$sw.Add($n + $v)
  #|    }
  #|  }
  #|}
  #|[void]$out.AppendLine('Installed software (registry, ' + $sw.Count + '):')
  #|$i=0
  #|foreach ($s in ($sw | Sort-Object)) {
  #|  if ($i -ge 150) { break }
  #|  [void]$out.AppendLine('  ' + $s)
  #|  $i++
  #|}
  #|if ($sw.Count -gt 150) { [void]$out.AppendLine('  ... (' + ($sw.Count - 150) + ' more, use query to filter)') }
  #|[void]$out.AppendLine('')
  #|$cmdSeen=@{}
  #|$cmds=New-Object System.Collections.ArrayList
  #|foreach ($dir in ($env:PATH -split ';')) {
  #|  $d=$dir.Trim().Trim('"')
  #|  if ($d -eq '' -or -not (Test-Path -LiteralPath $d -PathType Container)) { continue }
  #|  try {
  #|    foreach ($f in (Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue)) {
  #|      if ($f.Extension -match '^\.(exe|com|cmd|bat)$' -and (MatchName $f.Name)) {
  #|        if (-not $cmdSeen.ContainsKey($f.Name)) {
  #|          $cmdSeen[$f.Name]=$true
  #|          [void]$cmds.Add($f.Name)
  #|        }
  #|      }
  #|    }
  #|  } catch {}
  #|}
  #|[void]$out.AppendLine('PATH commands (' + $cmds.Count + '):')
  #|$i=0
  #|foreach ($c in ($cmds | Sort-Object)) {
  #|  if ($i -ge 200) { break }
  #|  [void]$out.AppendLine('  ' + $c)
  #|  $i++
  #|}
  #|if ($cmds.Count -gt 200) { [void]$out.AppendLine('  ... (' + ($cmds.Count - 200) + ' more, use query to filter)') }
  #|[void]$out.AppendLine('')
  #|$roots=New-Object System.Collections.ArrayList
  #|$rootSeen=@{}
  #|function Add-Root($p) {
  #|  if ($p -eq $null -or $p -eq '') { return }
  #|  if (-not (Test-Path -LiteralPath $p -PathType Container)) { return }
  #|  $full=(Resolve-Path -LiteralPath $p).Path
  #|  $key=$full.ToLower()
  #|  if (-not $rootSeen.ContainsKey($key)) {
  #|    $rootSeen[$key]=$true
  #|    [void]$roots.Add($full)
  #|  }
  #|}
  #|Add-Root (Join-Path $env:USERPROFILE 'Desktop')
  #|Add-Root (Join-Path $env:USERPROFILE 'Downloads')
  #|Add-Root (Join-Path $env:USERPROFILE 'OneDrive\Desktop')
  #|Add-Root (Join-Path $env:LOCALAPPDATA 'Programs')
  #|Add-Root (Join-Path $env:USERPROFILE 'AppData\Local\Programs')
  #|foreach ($p in ($extra | Select-Object -First 4)) { Add-Root $p }
  #|$pf=@{}
  #|$portable=New-Object System.Collections.ArrayList
  #|function Scan-Tree($root) {
  #|  $queue=New-Object System.Collections.Queue
  #|  $queue.Enqueue([pscustomobject]@{ Path=$root; Depth=0 })
  #|  while ($queue.Count -gt 0 -and $portable.Count -lt 120) {
  #|    $cur=$queue.Dequeue()
  #|    try {
  #|      foreach ($f in (Get-ChildItem -LiteralPath $cur.Path -File -ErrorAction SilentlyContinue)) {
  #|        if ($portable.Count -ge 120) { break }
  #|        if ($f.Extension -match '^\.(exe|com|cmd|bat|lnk)$' -and (MatchName $f.BaseName)) {
  #|          if (-not $pf.ContainsKey($f.FullName)) {
  #|            $pf[$f.FullName]=$true
  #|            [void]$portable.Add($f.FullName)
  #|          }
  #|        }
  #|      }
  #|      if ($cur.Depth -lt 3) {
  #|        foreach ($sub in (Get-ChildItem -LiteralPath $cur.Path -Directory -ErrorAction SilentlyContinue)) {
  #|          $queue.Enqueue([pscustomobject]@{ Path=$sub.FullName; Depth=($cur.Depth + 1) })
  #|        }
  #|      }
  #|    } catch {}
  #|  }
  #|}
  #|foreach ($r in $roots) { Scan-Tree $r }
  #|[void]$out.AppendLine('Portable/standalone executables and shortcuts (Desktop/Downloads/AppData Programs + search_paths, depth<=3, ' + $portable.Count + '):')
  #|foreach ($p in ($portable | Sort-Object)) { [void]$out.AppendLine('  ' + $p) }
  #|if ($portable.Count -ge 120) { [void]$out.AppendLine('  ... (reached cap 120; use query/search_paths to narrow down)') }
  #|Write-Output $out.ToString()

///|
/// 组装 system_environment 脚本：安全转义过滤词与最多 4 个额外搜索目录。
fn system_environment_script(query : String, search_paths : Array[String]) -> String {
  let psb = StringBuilder()
  let n = if search_paths.length() > 4 { 4 } else { search_paths.length() }
  for i in 0..<n {
    if i > 0 {
      psb.write_string(",")
    }
    psb.write_string("'" + ps_quote(search_paths[i]) + "'")
  }
  system_environment_script_template
    .replace(old="<QUERY>", new=ps_quote(query))
    .replace(old="<EXTRA_PATHS>", new=psb.to_string())
}

///|
/// Linux 系统环境只读检测命令（uname、os-release、PATH 命令、已安装软件包、常见目录文件）。
fn system_environment_linux_script(
  query : String,
  search_paths : Array[String],
) -> String {
  let roots_sb = StringBuilder()
  roots_sb.write_string("\"$HOME/Desktop\" \"$HOME/Downloads\"")
  let n = if search_paths.length() > 4 { 4 } else { search_paths.length() }
  for i in 0..<n {
    roots_sb.write_char(' ')
    roots_sb.write_string(sh_quote_arg(search_paths[i]))
  }
  let tmpl = #|q=<QUERY>
  #|flt() { if [ -n "$q" ]; then grep -iF -- "$q" || true; else cat; fi; }
  #|echo "OS: $(uname -srm)"
  #|if [ -r /etc/os-release ]; then . /etc/os-release; echo "Distro: $PRETTY_NAME"; fi
  #|echo "Computer: $(hostname) | User: $(id -un)"
  #|[ -n "$q" ] && echo "Filter: $q"
  #|echo ""
  #|echo "Installed software:"
  #|if command -v rpm >/dev/null 2>&1; then rpm -qa --qf '%{NAME} %{VERSION}\n' 2>/dev/null | sort; elif command -v dpkg-query >/dev/null 2>&1; then dpkg-query -W -f='${Package} ${Version}\n' 2>/dev/null | sort; fi | flt | head -n 150
  #|echo ""
  #|echo "PATH commands:"
  #|echo "$PATH" | tr ':' '\n' | while IFS= read -r d; do [ -d "$d" ] && find "$d" -maxdepth 1 -type f -perm -u+x -printf '%f\n' 2>/dev/null; done | sort -u | flt | head -n 200
  #|echo ""
  #|echo "Portable/standalone executables and shortcuts:"
  #|for r in <ROOTS>; do if [ -d "$r" ]; then find "$r" -maxdepth 3 -type f \( -perm -u+x -o -name '*.desktop' -o -name '*.AppImage' \) 2>/dev/null; fi; done | sort -u | flt | head -n 120
  tmpl
    .replace(old="<QUERY>", new=sh_quote_arg(query))
    .replace(old="<ROOTS>", new=roots_sb.to_string())
}

///|
/// 截断 system_environment 输出，避免占用过多上下文。
fn system_environment_clip(out : String) -> String {
  if out.length() > 24000 {
    substr_by_code(out, 0, 24000) + "\n…（输出过长已截断）"
  } else {
    out.trim().to_owned()
  }
}

///|
/// 同步只读检测本机系统环境与已安装/便携软件。
fn system_environment_sync(
  cwd : String,
  query : String,
  search_paths : Array[String],
) -> String {
  if !is_windows() {
    return system_environment_clip(
      js_run_command_in(system_environment_linux_script(query, search_paths), cwd),
    )
  }
  let script = system_environment_script(query, search_paths)
  system_environment_clip(computer_run_sync(script, cwd))
}

///|
/// 异步只读检测本机系统环境与已安装/便携软件（桌面路径，不阻塞 UI 线程）。
async fn system_environment_async(
  cwd : String,
  query : String,
  search_paths : Array[String],
) -> String raise {
  if !is_windows() {
    return system_environment_clip(
      async_run_command(system_environment_linux_script(query, search_paths), cwd),
    )
  }
  let script = system_environment_script(query, search_paths)
  system_environment_clip(computer_run_async(script, cwd))
}

///|
/// computer-use 工具定义（追加到 builtin_tools）。
fn computer_tools() -> Array[Tool] {
  [
    Tool::make(
      "computer_screenshot",
      "截取整个屏幕（含多显示器虚拟桌面），返回保存的 PNG 路径。无参数。",
      "{\"type\":\"object\",\"properties\":{}}",
    ),
    Tool::make(
      "computer_click",
      "在屏幕绝对坐标 (x,y) 点击鼠标。参数: x (int), y (int), button (\"left\"|\"right\"|\"middle\"，默认 left), double (bool，默认 false)。",
      "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"integer\"},\"y\":{\"type\":\"integer\"},\"button\":{\"type\":\"string\"},\"double\":{\"type\":\"boolean\"}},\"required\":[\"x\",\"y\"]}",
    ),
    Tool::make(
      "computer_move",
      "把鼠标移动到屏幕绝对坐标 (x,y)。参数: x (int), y (int)。",
      "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"integer\"},\"y\":{\"type\":\"integer\"}},\"required\":[\"x\",\"y\"]}",
    ),
    Tool::make(
      "computer_type",
      "向当前焦点窗口输入一段文本（通过剪贴板粘贴，支持中文；会覆盖剪贴板）。参数: text (string)。",
      "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}},\"required\":[\"text\"]}",
    ),
    Tool::make(
      "computer_key",
      "发送按键或组合键，如 \"enter\"、\"ctrl+s\"、\"alt+tab\"、\"ctrl+shift+esc\"。参数: key (string)。",
      "{\"type\":\"object\",\"properties\":{\"key\":{\"type\":\"string\"}},\"required\":[\"key\"]}",
    ),
    Tool::make(
      "computer_scroll",
      "在坐标 (x,y) 滚动鼠标滚轮，amount 为正向上、负向下（单位：格）。参数: x (int, 可选), y (int, 可选), amount (int, 默认 3)。",
      "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"integer\"},\"y\":{\"type\":\"integer\"},\"amount\":{\"type\":\"integer\"}},\"required\":[\"amount\"]}",
    ),
    Tool::make(
      "computer_windows",
      "列出当前所有可见的顶层窗口标题。无参数。",
      "{\"type\":\"object\",\"properties\":{}}",
    ),
    Tool::make(
      "computer_focus",
      "把标题包含指定子串的窗口切到前台并获得焦点。参数: title (string)。",
      "{\"type\":\"object\",\"properties\":{\"title\":{\"type\":\"string\"}},\"required\":[\"title\"]}",
    ),
  ]
}
