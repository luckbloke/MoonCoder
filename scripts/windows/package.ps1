# package.ps1 — 一键打包桌面 + CLI：构建、嵌入图标、改子系统、校验尺寸
#
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\windows\package.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\windows\package.ps1 -Profile debug
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\windows\package.ps1 -KeepBuild
#
# 说明：
#   - 默认 release（约 2.7MB）；debug 约 4.3MB，仅供排查问题。
#   - CLI 图标不会随构建产物带出，必须单独 embed；本脚本已包含。
#   - moon build 即使 0 errors 也可能返回退出码 1，因此这里解析输出中的错误数。
#   - 最终可执行程序放在仓库根 dist-win\；打包完成后默认删除 _build 临时目录，
#     只保留 dist-win 下的最终程序（-KeepBuild 可保留 _build 以复用增量编译）。
param(
  [ValidateSet('release', 'debug')][string]$Profile = 'release',
  [string]$MoonHome = '',
  [switch]$KeepBuild
)
$ErrorActionPreference = 'Stop'
# 控制台与 moon 的输出都是 UTF-8，避免中文乱码
try {
  [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
  $OutputEncoding = [System.Text.Encoding]::UTF8
} catch { }
$proj = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$root = Split-Path -Parent $proj
$dist = Join-Path $proj 'dist-win'

# 工具链选择：仓库内 toolchain 可能损坏（`moon version` 直接 exit 5 且无输出）。
# 那种情况下 `moon build` 会"成功"退出、什么都不构建 —— 打包就会静默发布旧产物
# （审计 P1-4 的真实根因，本轮实踩）。所以这里逐个探测候选，只接受
# `moon version` 退出码 0 且真的打印版本号的那个。
function Resolve-MoonHome {
  $candidates = @()
  if ($MoonHome) { $candidates += $MoonHome }
  if ($env:MOON_HOME) { $candidates += $env:MOON_HOME }
  $candidates += (Join-Path $root 'toolchain')
  if ($env:USERPROFILE) { $candidates += (Join-Path $env:USERPROFILE '.moon') }
  $candidates += (Join-Path $env:LOCALAPPDATA 'moontc')
  foreach ($cand in $candidates) {
    if (-not $cand) { continue }
    $exe = Join-Path $cand 'bin\moon.exe'
    if (-not (Test-Path $exe)) { continue }
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $ver = & $exe version 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    if ($code -eq 0 -and $ver -match 'moon\s+\d') {
      Write-Host ("  · 工具链 {0}（{1}）" -f $cand, $ver.Trim())
      return $cand
    }
    Write-Host ("  ! 跳过不可用的工具链 {0}（exit {1}）" -f $cand, $code)
  }
  throw '找不到可用的 moon 工具链（试过 -MoonHome / MOON_HOME / 仓库 toolchain / %USERPROFILE%\.moon / %LOCALAPPDATA%\moontc）'
}

Write-Host '==> 选择工具链'
$env:MOON_HOME = Resolve-MoonHome
$env:PATH = (Join-Path $env:MOON_HOME 'bin') + ';' + $env:PATH

function Invoke-MoonBuild([string]$package) {
  $moonArgs = @('build', '--target', 'native')
  if ($Profile -eq 'release') { $moonArgs += '--release' }
  $moonArgs += $package
  # PowerShell 5.1 会把原生命令的 stderr 当成 ErrorRecord；配合 Stop 会直接抛异常。
  $prevEap = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $out = & moon @moonArgs 2>&1 | Out-String
  $code = $LASTEXITCODE
  $ErrorActionPreference = $prevEap
  if ($out -match '(\d+)\s+errors') {
    if ([int]$Matches[1] -ne 0) {
      Write-Host $out
      throw "构建失败：$package（$($Matches[1]) errors）"
    }
  }
  # moon 在 0 errors 时也可能返回 1，但 5 / 其它值意味着工具链或构建直接失败：
  # 这种"什么都没做"的退出必须立刻报错，否则后面会打出假的"构建完成"。
  if ($code -ne 0 -and $code -ne 1) {
    Write-Host $out
    throw "构建失败：$package（exit $code）"
  }
  if ($out.Trim() -eq '') {
    throw "构建失败：$package（moon 没有任何输出，工具链可能不可用）"
  }
  Write-Host ("  · {0} 构建完成" -f $package)
}

Push-Location $proj
try {
  # 警告即失败：审计要求零编译警告，否则真问题会被噪音淹没。
  Write-Host '==> 检查（0 warning 才算通过）'
  $prevEap = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $checkOut = & moon check --target native 2>&1 | Out-String
  $ErrorActionPreference = $prevEap
  if ($checkOut -match '(\d+)\s+warnings') {
    if ([int]$Matches[1] -ne 0) {
      Write-Host $checkOut
      throw "存在 $($Matches[1]) 条编译警告，按项目规则视为失败（先清警告再打包）"
    }
  }
  Write-Host '  · 0 警告'

  # moon 的增量构建只跟踪 native-stub 列表里的 stub.c 本身，不跟踪它 #include
  # 的 stub_*.inc 片段；只改 .inc 时 moon 会报 "no work to do" 并沿用旧产物。
  # 若 .inc 比 stub.c 新，先刷新 stub.c 的 mtime 强制重新编译 native stub。
  $stubC = Join-Path $proj 'stub.c'
  if (Test-Path $stubC) {
    $stubTime = (Get-Item $stubC).LastWriteTime
    $newestInc = Get-ChildItem -Path $proj -Filter '*.inc' -File -ErrorAction SilentlyContinue |
      Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($newestInc -and $newestInc.LastWriteTime -gt $stubTime) {
      (Get-Item $stubC).LastWriteTime = Get-Date
      Write-Host ("  · 检测到 .inc 片段更新（{0}），刷新 stub.c 时间戳以触发重编译" -f $newestInc.Name)
    }
  }

  Write-Host "==> 构建（$Profile）"
  Invoke-MoonBuild 'cmd/desktop'
  Invoke-MoonBuild 'cmd/cli'
} finally {
  Pop-Location
}

New-Item -ItemType Directory -Force $dist | Out-Null
$profileDir = if ($Profile -eq 'release') { 'release' } else { 'debug' }
$desktopBuild = Join-Path $proj "_build\native\$profileDir\build\cmd\desktop\desktop.exe"
$cliBuild = Join-Path $proj "_build\native\$profileDir\build\cmd\cli\cli.exe"
foreach ($p in @($desktopBuild, $cliBuild)) {
  if (-not (Test-Path $p)) { throw "找不到构建产物：$p" }
}

# 审计 P1-4：moon build 偶发「输出 Finished、退出码 0，但产物还是上一次的」
# （陈旧缓存 / 工具链不可用）。这会导致打包静默发布旧版本——本轮就实踩过两次：
# dist 的 md5 与修复前完全一致；以及仓库内 toolchain 的 moon 直接 exit 5。
# 这里用「产物 mtime 必须晚于它可能依赖的最新源码 mtime」做门禁，
# 宁可失败也不要默默发出旧二进制。两个 cmd 包互不依赖，按包各算各的源码集。
Write-Host '==> 校验产物新鲜度（产物 mtime > 源码 mtime）'
$srcExt = @('*.mbt', '*.c', '*.h', '*.inc')
$srcNames = @('moon.pkg', 'moon.pkg.json', 'moon.mod', 'moon.mod.json')
$allSrc = @()
foreach ($ext in $srcExt) {
  $allSrc += Get-ChildItem -Path $proj -Filter $ext -Recurse -File -ErrorAction SilentlyContinue
}
foreach ($name in $srcNames) {
  $allSrc += Get-ChildItem -Path $proj -Filter $name -Recurse -File -ErrorAction SilentlyContinue
}
$allSrc = $allSrc | Where-Object {
  $_.FullName -notmatch '\\_build\\' -and $_.FullName -notmatch '\\\.mooncakes\\'
}
if ($allSrc.Count -eq 0) { throw '找不到源码文件，无法校验产物新鲜度' }

function Assert-Fresh([string]$artifact, [string]$siblingPackage) {
  # 兄弟 cmd 包互不依赖：排除掉，否则「只改了桌面端」会误判 CLI 过期。
  $src = $allSrc | Where-Object { $_.FullName -notmatch $siblingPackage }
  $newest = ($src | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
  $built = Get-Item $artifact
  Write-Host ("  · {0}: 产物 {1} / 源码 {2}（{3}）" -f (Split-Path $artifact -Leaf), $built.LastWriteTime, $newest.LastWriteTime, $newest.Name)
  if ($built.LastWriteTime -lt $newest.LastWriteTime) {
    $msg = ('构建产物早于源码，说明 moon build 命中了陈旧缓存或工具链不可用：{0}' +
      '（产物 {1} < 源码 {2}）。请删除对应包的 _build 目录后重试。') -f $artifact, $built.LastWriteTime, $newest.LastWriteTime
    throw $msg
  }
}

Assert-Fresh $desktopBuild '\\cmd\\cli\\'
Assert-Fresh $cliBuild '\\cmd\\desktop\\'
Write-Host '  · 产物均为最新'

Write-Host '==> 打包 CLI（复制 + 嵌入图标）'
$cliDist = Join-Path $dist 'mooncoder-cli.exe'
# 刚复制出的 exe 可能被文件系统/安全软件短暂占用，UpdateResource 会以
# error 110 (ERROR_OPEN_FAILED) 失败；每次从构建产物重新复制后重试。
$iconScript = Join-Path $PSScriptRoot 'set-exe-icon.py'
$cliIcon = Join-Path $PSScriptRoot 'mooncoder-cli.ico'
$cliEmbedded = $false
for ($try = 1; $try -le 6; $try++) {
  Copy-Item $cliBuild $cliDist -Force
  Start-Sleep -Milliseconds 800
  & python $iconScript embed $cliDist $cliIcon
  if ($LASTEXITCODE -eq 0) {
    $cliEmbedded = $true
    break
  }
  Write-Host ("  · 图标嵌入失败（第 {0} 次，exit {1}），重试…" -f $try, $LASTEXITCODE)
  Start-Sleep -Milliseconds 1000
}
if (-not $cliEmbedded) { throw 'CLI 图标嵌入失败' }

Write-Host '==> 打包桌面端（复制 + 图标 + WINDOWS_GUI 子系统）'
$desktopDist = Join-Path $dist 'mooncoder-desktop.exe'
$finalizeScript = Join-Path $PSScriptRoot 'finalize-desktop.ps1'
# 与 CLI 相同：UpdateResource/EndUpdateResource 可能因杀毒软件短暂占用报
# error 110；finalize-desktop.ps1 每次都会重写子系统并重新嵌入图标，直接整体重试。
$desktopFinalized = $false
for ($try = 1; $try -le 6; $try++) {
  & powershell -NoProfile -ExecutionPolicy Bypass -File $finalizeScript -Source $desktopBuild -Target $desktopDist
  if ($LASTEXITCODE -eq 0) {
    $desktopFinalized = $true
    break
  }
  Write-Host ("  · 桌面端收尾失败（第 {0} 次，exit {1}），重试…" -f $try, $LASTEXITCODE)
  Start-Sleep -Milliseconds 1000
}
if (-not $desktopFinalized) { throw '桌面端收尾失败' }

Write-Host '==> 复制 WebView2 Loader（内嵌浏览器运行时，必须与 exe 同目录）'
$wvLoaderSrc = Join-Path $proj 'cmd\desktop_ui\webview2\WebView2Loader.dll'
if (-not (Test-Path $wvLoaderSrc)) { throw "缺少 WebView2Loader.dll：$wvLoaderSrc" }
$wvLoaderDist = Join-Path $dist 'WebView2Loader.dll'
Copy-Item $wvLoaderSrc $wvLoaderDist -Force

Write-Host '==> 产物'
Get-ChildItem $desktopDist, $cliDist, $wvLoaderDist | ForEach-Object {
  Write-Host ("  {0,-24} {1,10:N0} B   {2}" -f $_.Name, $_.Length, $_.LastWriteTime)
}

# 打包成功后清理 _build 临时目录，只保留 dist-win 下的最终程序。
# 清理失败（例如杀毒软件短暂占用）时重试，不因清理失败而掩盖已完成的打包。
if ($KeepBuild) {
  Write-Host '==> 保留 _build 临时目录（-KeepBuild）'
} else {
  Write-Host '==> 清理 _build 临时目录'
  $buildDir = Join-Path $proj '_build'
  if (Test-Path $buildDir) {
    for ($try = 0; $try -lt 5; $try++) {
      try {
        Remove-Item $buildDir -Recurse -Force -ErrorAction Stop
        break
      } catch {
        if ($try -eq 4) { Write-Warning "清理 $buildDir 失败：$($_.Exception.Message)（可手动删除）" }
        Start-Sleep -Milliseconds 800
      }
    }
  }
  if (Test-Path $buildDir) {
    Write-Warning "仍存在未清理的临时目录：$buildDir"
  } else {
    Write-Host ("  · 已删除 {0}" -f $buildDir)
  }
}
