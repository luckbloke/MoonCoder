# finalize-desktop.ps1 — 为 mooncoder 桌面 exe 去控制台窗口并嵌入图标（BMP RT_ICON）
# 用法: powershell -NoProfile -ExecutionPolicy Bypass -File finalize-desktop.ps1 -Source <exe> -Target <exe>
param(
  [Parameter(Mandatory=$true)][string]$Source,
  [Parameter(Mandatory=$true)][string]$Target
)
$ErrorActionPreference = 'Stop'

# ---------- 1. 绘制 64x64 图标 ----------
Add-Type -AssemblyName System.Drawing
$bmp = New-Object System.Drawing.Bitmap 64, 64, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = 'AntiAlias'
$g.TextRenderingHint = 'AntiAlias'
$g.Clear([System.Drawing.Color]::Transparent)
$bg = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 28, 34, 48))
$path = New-Object System.Drawing.Drawing2D.GraphicsPath
$r = 14
$path.AddArc(1, 1, $r, $r, 180, 90)
$path.AddArc(63-$r, 1, $r, $r, 270, 90)
$path.AddArc(63-$r, 63-$r, $r, $r, 0, 90)
$path.AddArc(1, 63-$r, $r, $r, 90, 90)
$path.CloseFigure()
$g.FillPath($bg, $path)
$font = New-Object System.Drawing.Font('Segoe UI', 30, [System.Drawing.FontStyle]::Bold)
$sz = $g.MeasureString('M', $font)
$g.DrawString('M', $font, [System.Drawing.Brushes]::White, (64 - $sz.Width) / 2, (64 - $sz.Height) / 2 - 2)
$g.Dispose()

# ---------- 2. 转成 BMP 格式图标数据（LoadImageW 不支持 PNG 资源） ----------
$rect = New-Object System.Drawing.Rectangle(0,0,64,64)
$data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$rowBytes = 64*4
$xor = New-Object byte[] (64*$rowBytes)
for ($y = 0; $y -lt 64; $y++) {
  $dst = (63-$y)*$rowBytes
  $srcAddr = [IntPtr]([Int64]$data.Scan0 + $data.Stride * $y)
  [System.Runtime.InteropServices.Marshal]::Copy($srcAddr, $xor, $dst, $rowBytes)
}
$bmp.UnlockBits($data)
$bmp.Dispose()
$and = New-Object byte[] (64*8)

$iconData = New-Object System.Collections.Generic.List[byte]
$iconData.AddRange([BitConverter]::GetBytes([uint32]40))            # BITMAPINFOHEADER size
$iconData.AddRange([BitConverter]::GetBytes([int32]64))             # width
$iconData.AddRange([BitConverter]::GetBytes([int32]128))            # height (2x)
$iconData.AddRange([byte[]]@(1,0))                                   # planes
$iconData.AddRange([byte[]]@(32,0))                                  # bpp
$iconData.AddRange([BitConverter]::GetBytes([uint32]0))             # compression
$iconData.AddRange([BitConverter]::GetBytes([uint32]$xor.Length))   # image size
$iconData.AddRange([BitConverter]::GetBytes([int32]0))              # ppm
$iconData.AddRange([BitConverter]::GetBytes([int32]0))
$iconData.AddRange([BitConverter]::GetBytes([uint32]0))             # colors
$iconData.AddRange([BitConverter]::GetBytes([uint32]0))             # important
$iconData.AddRange($xor)
$iconData.AddRange($and)

# ---------- 3. 复制并打 Subsystem 补丁 ----------
if ($Source -ne $Target) {
  Copy-Item $Source $Target -Force
  # 刚复制出的 exe 可能被文件系统/安全软件短暂占用，稍等再打开
  Start-Sleep -Milliseconds 800
}
$fs = $null
for ($try = 0; $try -lt 10 -and $null -eq $fs; $try++) {
  try {
    $fs = [IO.File]::Open($Target, 'Open', 'ReadWrite')
  } catch {
    Start-Sleep -Milliseconds 500
  }
}
if ($null -eq $fs) { throw "无法打开目标 exe 写入: $Target" }
$br = New-Object IO.BinaryReader $fs
$br.BaseStream.Seek(0x3C, 'Begin') | Out-Null
$peOff = $br.ReadInt32()
$optOff = $peOff + 4 + 20
$br.BaseStream.Seek($optOff, 'Begin') | Out-Null
$magic = $br.ReadUInt16()
$subOff = $optOff + 68
$br.BaseStream.Seek($subOff, 'Begin') | Out-Null
$sub = $br.ReadUInt16()
if ($sub -eq 3) {
  $br.BaseStream.Seek($subOff, 'Begin') | Out-Null
  $bwr = New-Object IO.BinaryWriter $fs
  $bwr.Write([UInt16]2)  # IMAGE_SUBSYSTEM_WINDOWS_GUI
  $bwr.Flush()
  Write-Host "subsystem: console -> windows"
} else {
  Write-Host "subsystem already $sub"
}
$fs.Close()

# ---------- 4. 嵌入图标 (UpdateResource, RT_ICON + RT_GROUP_ICON, id=1) ----------
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class Res {
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
  public static extern IntPtr BeginUpdateResource(string p, bool del);
  [DllImport("kernel32.dll", SetLastError=true)]
  public static extern bool UpdateResource(IntPtr h, IntPtr type, IntPtr name, ushort lang, byte[] data, uint size);
  [DllImport("kernel32.dll", SetLastError=true)]
  public static extern bool EndUpdateResource(IntPtr h, bool discard);
}
'@
$h = [Res]::BeginUpdateResource($Target, $false)
if ($h -eq [IntPtr]::Zero) { throw "BeginUpdateResource failed: $([Runtime.InteropServices.Marshal]::GetLastWin32Error())" }
if (-not [Res]::UpdateResource($h, [IntPtr]3, [IntPtr]1, 1033, $iconData.ToArray(), $iconData.Count)) { throw "UpdateResource RT_ICON failed: $([Runtime.InteropServices.Marshal]::GetLastWin32Error())" }
$grp = New-Object System.IO.MemoryStream
$gw = New-Object System.IO.BinaryWriter $grp
$gw.Write([UInt16]0); $gw.Write([UInt16]1); $gw.Write([UInt16]1)
$gw.Write([Byte]64); $gw.Write([Byte]64); $gw.Write([Byte]0); $gw.Write([Byte]0)
$gw.Write([UInt16]1); $gw.Write([UInt16]32)
$gw.Write([UInt32]$iconData.Count); $gw.Write([UInt16]1)
$gw.Flush()
if (-not [Res]::UpdateResource($h, [IntPtr]14, [IntPtr]1, 1033, $grp.ToArray(), $grp.Length)) { throw "UpdateResource RT_GROUP_ICON failed: $([Runtime.InteropServices.Marshal]::GetLastWin32Error())" }
if (-not [Res]::EndUpdateResource($h, $false)) { throw "EndUpdateResource failed: $([Runtime.InteropServices.Marshal]::GetLastWin32Error())" }
Write-Host "icon embedded (BMP 64x64 32bpp), done: $Target"
