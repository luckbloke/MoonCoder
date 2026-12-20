# 环境设置；默认工作区为仓库的上一级（D:\mooncoder）。
# 用法: . .\scripts\windows\env.ps1
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$ws = Split-Path -Parent $repo
$env:MOON_HOME = Join-Path $ws 'toolchain'
$env:PATH = (Join-Path $env:MOON_HOME 'bin') + ';' + $env:PATH
# native 构建需要可写的 TMP（MSVC 调试信息写入）
$env:TMP = Join-Path $ws 'temp'
$env:TEMP = $env:TMP
Set-Location $repo
