# folder-picker.ps1 — 原生“选择文件夹”对话框（IFileOpenDialog）
# 该文件是模板：标题 / 初始目录 / 结果路径 / 临时目录 四个占位符由桌面端替换后经
# -EncodedCommand 交给 PowerShell -STA 执行。使用现代资源管理器式对话框，
# 支持地址栏、返回/向上、左侧导航栏，可跳到任意盘符与父级目录。
$ErrorActionPreference = 'Stop'

# Add-Type 编译 C# 需要可写的临时目录；某些环境（低完整性进程）无法写系统 TEMP，
# 因此由桌面端探测一个可写目录后通过占位符传入。
$env:TEMP = '__SCRATCH__'
$env:TMP = $env:TEMP

$code = @'
using System;
using System.Runtime.InteropServices;

[ComImport, Guid("DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7")]
class FileOpenDialogRCW { }

[ComImport, Guid("d57c7288-d4ad-4768-be02-9d969532d960"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IFileOpenDialog {
  [PreserveSig] int Show(IntPtr parent);
  void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
  void SetFileTypeIndex(uint iFileType);
  uint GetFileTypeIndex();
  uint Advise(IntPtr pfde);
  void Unadvise(uint dwCookie);
  void SetOptions(uint fos);
  uint GetOptions();
  void SetDefaultFolder(IShellItem psi);
  void SetFolder(IShellItem psi);
  void GetFolder(out IShellItem ppsi);
  void GetCurrentSelection(out IShellItem ppsi);
  void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
  void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out IntPtr pszName);
  void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
  void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
  void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
  void GetResult(out IShellItem ppsi);
  uint AddPlace(IShellItem psi, uint fdap);
  void SetDefaultExtension([MarshalAs(UnmanagedType.LPWStr)] string pszDefaultExtension);
  void Close(int hr);
  void SetClientGuid(ref Guid guid);
  void ClearClientData();
  void SetFilter(IntPtr pFilter);
}

[ComImport, Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IShellItem {
  void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
  void GetParent(out IShellItem ppsi);
  void GetDisplayName(uint sigdnName, out IntPtr ppszName);
  void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
  void Compare(IShellItem psi, uint hint, out int piOrder);
}

public static class DirPick {
  [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }

  [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
  static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out IShellItem ppv);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  static extern IntPtr FindWindow(string cls, string title);
  [DllImport("user32.dll")]
  static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")]
  static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")]
  static extern int GetSystemMetrics(int index);
  [DllImport("user32.dll")]
  static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")]
  static extern IntPtr SetTimer(IntPtr hWnd, IntPtr nIDEvent, uint uElapse, TimerProc cb);
  [DllImport("user32.dll")]
  static extern bool KillTimer(IntPtr hWnd, IntPtr uIDEvent);

  public delegate void TimerProc(IntPtr hWnd, uint msg, IntPtr id, IntPtr time);

  public static string Initial = "";
  public static string Title = "";
  static bool centered = false;
  static TimerProc timerProc; // 保持委托引用，避免被回收

  // 无 owner 弹窗时系统默认放在 (0,0)；定时器在对话框模态循环中触发，
  // 找到窗口后居中并置前。
  static void OnTimer(IntPtr hWnd, uint msg, IntPtr id, IntPtr time) {
    if (centered) { return; }
    IntPtr h = FindWindow(null, Title);
    if (h == IntPtr.Zero) { return; }
    RECT r;
    if (!GetWindowRect(h, out r)) { return; }
    int w = r.R - r.L;
    int ht = r.B - r.T;
    if (w <= 0 || ht <= 0) { return; }
    int sw = GetSystemMetrics(0);
    int sh = GetSystemMetrics(1);
    if (sw <= 0 || sh <= 0) { return; }
    int x = (sw - w) / 2;
    int y = (sh - ht) / 2;
    if (x < 0) { x = 0; }
    if (y < 0) { y = 0; }
    SetWindowPos(h, IntPtr.Zero, x, y, 0, 0, 0x0001u | 0x0004u); // NOSIZE | NOZORDER
    SetForegroundWindow(h);
    centered = true;
  }

  public static string Run() {
    var dlg = (IFileOpenDialog)new FileOpenDialogRCW();
    // FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST
    dlg.SetOptions(0x20u | 0x40u | 0x800u);
    if (Title != "") { try { dlg.SetTitle(Title); } catch {} }
    if (Initial != "") {
      try {
        Guid iid = new Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe");
        IShellItem item;
        SHCreateItemFromParsingName(Initial, IntPtr.Zero, ref iid, out item);
        dlg.SetFolder(item);
        if (item != null) { Marshal.ReleaseComObject(item); }
      } catch {}
    }
    timerProc = OnTimer;
    IntPtr timer = SetTimer(IntPtr.Zero, IntPtr.Zero, 100, timerProc);
    int hr = dlg.Show(IntPtr.Zero);
    if (timer != IntPtr.Zero) { KillTimer(IntPtr.Zero, timer); }
    if (hr != 0) { return ""; }
    IShellItem res;
    dlg.GetResult(out res);
    IntPtr namePtr;
    res.GetDisplayName(0x80058000u, out namePtr);
    string path = Marshal.PtrToStringUni(namePtr);
    Marshal.FreeCoTaskMem(namePtr);
    Marshal.ReleaseComObject(res);
    Marshal.ReleaseComObject(dlg);
    if (path == null) { return ""; }
    return path;
  }
}
'@

$picked = ''
try {
  Add-Type -TypeDefinition $code
  [DirPick]::Initial = '__INITIAL__'
  [DirPick]::Title = '__TITLE__'
  $picked = [DirPick]::Run()
} catch {
  $picked = 'ERR:' + $_.Exception.ToString()
}
[IO.File]::WriteAllText('__RESULT__', $picked, (New-Object System.Text.UTF8Encoding($false)))
