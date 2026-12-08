$root = 'D:\mooncoder\mooncoder'
Get-ChildItem -Path $root -Recurse -Include *.mbt | Where-Object { $_.FullName -notmatch '_build' } | ForEach-Object {
  $lines = (Get-Content $_.FullName | Measure-Object -Line).Lines
  '{0,6} 行  {1}' -f $lines, $_.FullName.Replace($root + '\', '')
}
Write-Output '---- desktop 入口符号 ----'
Select-String -Path (Join-Path $root 'cmd\desktop\*.mbt') -Pattern '^(pub )?(async )?(fn|struct|enum) ' | Select-Object -First 80 | ForEach-Object { $_.Line }
