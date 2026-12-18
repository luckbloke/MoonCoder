// mooncoder 根包 native stub：崩溃现场（审计 P3）。
//
// 以前 panic / abort / 访问违例在用户侧只留下一个退出码（0xC0000409 /
// 0xC0000005），既不知道崩在哪，也不知道崩前在做什么，只能靠“复现不到”。
// 这里做三件事，全部用 Win32 + 动态加载（dbghelp），不依赖 CRT 状态：
//
//   1) SIGABRT / SIGSEGV / SIGFPE / SIGILL 处理器：
//      MoonBit 的 panic 走 abort()，CRT 的 abort 会先把信号递给已注册的
//      处理器，我们就在这里落现场（fastfail 之后就没有机会了）。
//   2) SetUnhandledExceptionFilter：兜住真正的 SEH 异常（AV / 断言）。
//   3) 现场 = 日志末尾一行说明 + 一份 minidump（栈 + 模块表，几百 KB）。
//
// 目录规则与日志保持一致：exe 所在目录；不可写则回落
// %LOCALAPPDATA%\mooncoder。文件名带本地时间，用户直接把 .dmp 发回来即可。

#include <windows.h>
#include <stdint.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>

static wchar_t g_crash_dir[512];
static wchar_t g_crash_log[600];
static volatile LONG g_crash_active = 0;
static volatile LONG g_crash_installed = 0;

// ---- 目录解析（与 jsffi.log_append 的规则一致）----

static void crash_append(const wchar_t *dir, const wchar_t *name, wchar_t *out, int cap) {
  int i = 0;
  for (; i < cap - 1 && dir[i]; i++) out[i] = dir[i];
  if (i > 0 && out[i - 1] != L'\\' && out[i - 1] != L'/') out[i++] = L'\\';
  for (int j = 0; i < cap - 1 && name[j]; j++) out[i++] = name[j];
  out[i] = 0;
}

static int dir_writable(const wchar_t *dir) {
  wchar_t probe[600];
  crash_append(dir, L"mooncoder.log", probe, 600);
  HANDLE h = CreateFileW(probe, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                         NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
  if (h == INVALID_HANDLE_VALUE) return 0;
  CloseHandle(h);
  return 1;
}

static void crash_resolve_dir(void) {
  if (g_crash_dir[0]) return;
  wchar_t exe[512];
  DWORD n = GetModuleFileNameW(NULL, exe, 511);
  exe[511] = 0;
  int cut = -1;
  for (DWORD i = 0; i < n; i++) {
    if (exe[i] == L'\\' || exe[i] == L'/') cut = (int)i;
  }
  wchar_t dir[512];
  dir[0] = 0;
  if (cut > 0) {
    int i = 0;
    for (; i < cut && i < 511; i++) dir[i] = exe[i];
    dir[i] = 0;
    if (dir_writable(dir)) {
      lstrcpynW(g_crash_dir, dir, 512);
    }
  }
  if (!g_crash_dir[0]) {
    wchar_t base[400];
    DWORD m = GetEnvironmentVariableW(L"LOCALAPPDATA", base, 400);
    if (m > 0 && m < 400) {
      wchar_t alt[512];
      crash_append(base, L"mooncoder", alt, 512);
      CreateDirectoryW(alt, NULL);
      lstrcpynW(g_crash_dir, alt, 512);
    }
  }
  if (g_crash_dir[0]) {
    crash_append(g_crash_dir, L"mooncoder.log", g_crash_log, 600);
  }
}

// ---- 现场记录 ----

static void crash_note(const char *kind, DWORD code, void *addr) {
  crash_resolve_dir();
  if (!g_crash_log[0]) return;
  HANDLE h = CreateFileW(g_crash_log, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                        NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
  if (h == INVALID_HANDLE_VALUE) return;
  SYSTEMTIME st;
  GetLocalTime(&st);
  char line[320];
  int n = snprintf(line, sizeof(line),
                   "[%04d-%02d-%02d %02d:%02d:%02d] !!! 崩溃 kind=%s code=0x%08lX addr=%p pid=%lu\n",
                   (int)st.wYear, (int)st.wMonth, (int)st.wDay,
                   (int)st.wHour, (int)st.wMinute, (int)st.wSecond,
                   kind, (unsigned long)code, addr, (unsigned long)GetCurrentProcessId());
  DWORD written = 0;
  if (n > 0) WriteFile(h, line, (DWORD)n, &written, NULL);
  CloseHandle(h);
}

typedef BOOL(WINAPI *MiniDumpWriteDump_fn)(HANDLE, DWORD, HANDLE, DWORD, void *, void *, void *);

// MINIDUMP_EXCEPTION_INFORMATION 的最小等价定义（x64 布局：4 + 4(pad) + 8 + 4 + 4(pad)）。
typedef struct {
  DWORD ThreadId;
  DWORD pad0;
  void *ExceptionPointers;
  int32_t ClientPointers;
  int32_t pad1;
} mc_minidump_ei;

// 十进制定宽右对齐（前导 0）。out 与 pos 分开传，避免指针运算写错。
static void crash_pad(wchar_t *out, int *pos, unsigned v, int width) {
  wchar_t rev[16];
  int n = 0;
  if (v == 0) rev[n++] = L'0';
  while (v > 0 && n < 16) {
    rev[n++] = (wchar_t)(L'0' + (int)(v % 10u));
    v /= 10u;
  }
  for (int i = n; i < width; i++) out[(*pos)++] = L'0';
  while (n > 0) out[(*pos)++] = rev[--n];
}

static HANDLE crash_open_dump(wchar_t *out, int cap) {
  crash_resolve_dir();
  if (!g_crash_dir[0]) return INVALID_HANDLE_VALUE;
  SYSTEMTIME st;
  GetLocalTime(&st);
  wchar_t name[128];
  // 手写格式化：不碰 wsprintfW（user32.lib，CLI 目标没链）也不碰 CRT 的
  // swprintf（MoonBit 生成的 C 会重定义 memcpy/wcslen 之类的内部函数，链接期
  // 容易踩坑）。崩在崩溃处理器里是最坏的情况，这里只用最基础的算术。
  int p = 0;
  const wchar_t *lit = L"mooncoder-crash-";
  for (int i = 0; lit[i] && p < 120; i++) name[p++] = lit[i];
  crash_pad(&name[0], &p, st.wYear, 4);
  crash_pad(&name[0], &p, st.wMonth, 2);
  crash_pad(&name[0], &p, st.wDay, 2);
  name[p++] = L'-';
  crash_pad(&name[0], &p, st.wHour, 2);
  crash_pad(&name[0], &p, st.wMinute, 2);
  crash_pad(&name[0], &p, st.wSecond, 2);
  name[p++] = L'-';
  crash_pad(&name[0], &p, GetTickCount() % 1000, 3);
  const wchar_t *tail = L".dmp";
  for (int i = 0; tail[i] && p < 126; i++) name[p++] = tail[i];
  name[p] = 0;
  crash_append(g_crash_dir, name, out, cap);
  return CreateFileW(out, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
}

// 写一份 minidump；成功返回 1。
static int crash_write_dump(EXCEPTION_POINTERS *ep) {
  HMODULE dbg = LoadLibraryW(L"dbghelp.dll");
  if (!dbg) return 0;
  MiniDumpWriteDump_fn fn =
      (MiniDumpWriteDump_fn)(void *)GetProcAddress(dbg, "MiniDumpWriteDump");
  if (!fn) {
    FreeLibrary(dbg);
    return 0;
  }
  wchar_t path[600];
  HANDLE f = crash_open_dump(path, 600);
  if (f == INVALID_HANDLE_VALUE) {
    FreeLibrary(dbg);
    return 0;
  }
  mc_minidump_ei mei;
  mei.ThreadId = GetCurrentThreadId();
  mei.pad0 = 0;
  mei.ExceptionPointers = ep;
  mei.ClientPointers = 0;
  mei.pad1 = 0;
  // 0 = MiniDumpNormal：线程栈 + 模块表 + 未处理异常，几百 KB，足够定位。
  BOOL ok = fn(GetCurrentProcess(), GetCurrentProcessId(), f, 0,
               ep ? (void *)&mei : NULL, NULL, NULL);
  CloseHandle(f);
  FreeLibrary(dbg);
  return ok ? 1 : 0;
}

// ---- 处理器 ----

static void crash_signal_handler(int sig) {
  // 同一进程只处理一次（sigsegv 里再犯错会递归）
  if (InterlockedExchange(&g_crash_active, 1) != 0) {
    TerminateProcess(GetCurrentProcess(), 3);
  }
  const char *kind = "signal";
  switch (sig) {
    case SIGABRT: kind = "abort"; break;
    case SIGSEGV: kind = "segv"; break;
    case SIGFPE: kind = "fpe"; break;
    case SIGILL: kind = "ill"; break;
    default: break;
  }
  crash_note(kind, (DWORD)sig, NULL);
  crash_write_dump(NULL);
  TerminateProcess(GetCurrentProcess(), 100 + sig);
}

static LONG WINAPI crash_filter(EXCEPTION_POINTERS *ep) {
  if (InterlockedExchange(&g_crash_active, 1) != 0) {
    return EXCEPTION_EXECUTE_HANDLER;
  }
  DWORD code = 0;
  void *addr = NULL;
  if (ep && ep->ExceptionRecord) {
    code = ep->ExceptionRecord->ExceptionCode;
    addr = ep->ExceptionRecord->ExceptionAddress;
  }
  crash_note("seh", code, addr);
  crash_write_dump(ep);
  // 交给系统收尾（不继续执行，避免坏状态跑下去）
  return EXCEPTION_EXECUTE_HANDLER;
}

// ---- 对外接口 ----

void mc_crash_install(void) {
  if (InterlockedExchange(&g_crash_installed, 1) != 0) return;
  crash_resolve_dir();
  signal(SIGABRT, crash_signal_handler);
  signal(SIGSEGV, crash_signal_handler);
  signal(SIGFPE, crash_signal_handler);
  signal(SIGILL, crash_signal_handler);
  SetUnhandledExceptionFilter(crash_filter);
}

// 自检：直接写一份当前进程的 dump，返回 1 表示链路可用（不触发崩溃）。
int32_t mc_crash_selftest(void) {
  crash_resolve_dir();
  int ok = crash_write_dump(NULL);
  return ok ? 1 : 0;
}

// 自检 2：真的走一遍「异常 → 过滤器 → dump + 日志」链路（进程会死）。
// 用 RaiseException 而不是 `*(int*)0 = 1`，是为了让这条路径可预期：异常码就是
// 访问违例，且 EXCEPTION_NONCONTINUABLE 保证不会被继续执行。
void mc_crash_test_av(void) {
  RaiseException(0xC0000005u, EXCEPTION_NONCONTINUABLE, 0, NULL);
}


// ---- 日志时间戳（审计：日志行以前是裸的 epoch 毫秒，用户看不懂）----
//
// 输出 `YYYY-MM-DD HH:MM:SS`（本地时间），与崩溃处理器那一行同格式。
// 手写数字格式化：库里没有再引 CRT 的 strftime，崩溃路径上也用同一套。
static int put_num(char *out, int pos, int cap, unsigned v, int width) {
  char rev[16];
  int n = 0;
  if (v == 0) rev[n++] = '0';
  while (v > 0 && n < 16) {
    rev[n++] = (char)('0' + (int)(v % 10u));
    v /= 10u;
  }
  for (int i = n; i < width && pos < cap; i++) out[pos++] = '0';
  while (n > 0 && pos < cap) out[pos++] = rev[--n];
  return pos;
}

// 返回写入字节数（不含终止 0），失败 -1。
int32_t mc_local_time(char *out, int32_t cap) {
  if (!out || cap < 24) return -1;
  SYSTEMTIME st;
  GetLocalTime(&st);
  int p = 0;
  p = put_num(out, p, cap, st.wYear, 4);
  out[p++] = '-';
  p = put_num(out, p, cap, st.wMonth, 2);
  out[p++] = '-';
  p = put_num(out, p, cap, st.wDay, 2);
  out[p++] = ' ';
  p = put_num(out, p, cap, st.wHour, 2);
  out[p++] = ':';
  p = put_num(out, p, cap, st.wMinute, 2);
  out[p++] = ':';
  p = put_num(out, p, cap, st.wSecond, 2);
  out[p] = 0;
  return p;
}

// ---- 凭据加密（审计 P2）----
//
// ui.json 里的 api_key 以前是明文。现在用 Windows DPAPI 按「当前用户 + 本机」
// 加密：同一台机器同一用户可以直接解密，文件被拷走则解不开。
// 输出是 `dpapi1:<hex>`，纯 ASCII，可以安全放进 JSON 字符串。
//
// 不 include <dpapi.h>、也不写 dllimport 声明：本机 SDK 的 <windows.h> 已经
// 带进了 crypt32 的声明，再声明一次是 C2375「重定义；不同的链接」。改成运行时
// 从 crypt32.dll 取地址（与 dbghelp 同一套做法），既不依赖头文件位置，也不
// 依赖导入库，签名十几年没变过。

typedef struct {
  DWORD cbData;
  BYTE *pbData;
} mc_blob;

typedef BOOL(WINAPI *mc_dpapi_fn)(mc_blob *, LPCWSTR, mc_blob *, void *, void *, DWORD,
                                  mc_blob *);

static mc_dpapi_fn mc_dpapi_sym(const char *name) {
  static HMODULE crypt = NULL;
  if (!crypt) {
    crypt = LoadLibraryW(L"crypt32.dll");
    if (!crypt) return NULL;
  }
  return (mc_dpapi_fn)GetProcAddress(crypt, name);
}

static const char MC_HEX[] = "0123456789abcdef";
#define MC_SECRET_PREFIX "dpapi1:"

static int mc_hexval(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

// 明文 → `dpapi1:<hex>`；返回写入长度，失败 -1。
int32_t mc_secret_protect(const uint8_t *plain, int32_t plen, char *out, int32_t cap) {
  if (plen <= 0 || cap <= 0) return -1;
  mc_blob in_blob;
  mc_blob out_blob;
  in_blob.cbData = (DWORD)plen;
  in_blob.pbData = (BYTE *)plain;
  out_blob.cbData = 0;
  out_blob.pbData = NULL;
  mc_dpapi_fn fn = mc_dpapi_sym("CryptProtectData");
  if (!fn) return -1;
  if (!fn(&in_blob, L"mooncoder", NULL, NULL, NULL, CRYPTPROTECT_UI_FORBIDDEN,
          &out_blob)) {
    return -1;
  }
  int prefix = (int)sizeof(MC_SECRET_PREFIX) - 1;
  int need = prefix + (int)out_blob.cbData * 2 + 1;
  if (need > cap) {
    LocalFree(out_blob.pbData);
    return -1;
  }
  memcpy(out, MC_SECRET_PREFIX, (size_t)prefix);
  int k = prefix;
  for (DWORD i = 0; i < out_blob.cbData; i++) {
    out[k++] = MC_HEX[(out_blob.pbData[i] >> 4) & 0xF];
    out[k++] = MC_HEX[out_blob.pbData[i] & 0xF];
  }
  out[k] = 0;
  LocalFree(out_blob.pbData);
  return k;
}

// `dpapi1:<hex>` → 明文；返回写入长度，失败 -1（换机器 / 换用户 / 数据坏）。
int32_t mc_secret_unprotect(const char *hex, int32_t hlen, char *out, int32_t cap) {
  if (hlen <= 0 || cap <= 0) return -1;
  int prefix = (int)sizeof(MC_SECRET_PREFIX) - 1;
  if (hlen <= prefix) return -1;
  for (int i = 0; i < prefix; i++) {
    if (hex[i] != MC_SECRET_PREFIX[i]) return -1;
  }
  int nbytes = (hlen - prefix) / 2;
  if (nbytes <= 0) return -1;
  BYTE *buf = (BYTE *)LocalAlloc(LMEM_FIXED, (SIZE_T)nbytes);
  if (!buf) return -1;
  for (int i = 0; i < nbytes; i++) {
    int hi = mc_hexval(hex[prefix + i * 2]);
    int lo = mc_hexval(hex[prefix + i * 2 + 1]);
    if (hi < 0 || lo < 0) {
      LocalFree(buf);
      return -1;
    }
    buf[i] = (BYTE)((hi << 4) | lo);
  }
  mc_blob in_blob;
  mc_blob out_blob;
  in_blob.cbData = (DWORD)nbytes;
  in_blob.pbData = buf;
  out_blob.cbData = 0;
  out_blob.pbData = NULL;
  mc_dpapi_fn fn = mc_dpapi_sym("CryptUnprotectData");
  int ok = (fn && fn(&in_blob, NULL, NULL, NULL, NULL, CRYPTPROTECT_UI_FORBIDDEN,
                     &out_blob))
             ? 1
             : 0;
  LocalFree(buf);
  if (!ok) return -1;
  int n = (int)out_blob.cbData;
  if (n + 1 > cap) {
    LocalFree(out_blob.pbData);
    return -1;
  }
  memcpy(out, out_blob.pbData, (size_t)n);
  out[n] = 0;
  LocalFree(out_blob.pbData);
  return n;
}

// ---- Synchronous captured process execution (see jsffi.native.mbt) ----
// Spawns a raw UTF-16 command line with stdout/stderr redirected to files,
// waits up to timeout_ms (<=0 means infinite), terminates on timeout and
// writes the process exit code (4 bytes, little endian) to exit_out.
// Returns 0 = completed, 1 = timed out, negative = -GetLastError().
int32_t mc_exec_capture(const uint16_t *cmdline, const uint16_t *cwd,
                        int32_t timeout_ms, const uint16_t *out_path,
                        const uint16_t *err_path, uint8_t *exit_out) {
  SECURITY_ATTRIBUTES sa;
  sa.nLength = (DWORD)sizeof(sa);
  sa.lpSecurityDescriptor = NULL;
  sa.bInheritHandle = TRUE;
  HANDLE hOut = CreateFileW((LPCWSTR)out_path, GENERIC_WRITE,
                            FILE_SHARE_READ | FILE_SHARE_WRITE, &sa,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
  if (hOut == INVALID_HANDLE_VALUE) return -(int32_t)GetLastError();
  HANDLE hErr = CreateFileW((LPCWSTR)err_path, GENERIC_WRITE,
                            FILE_SHARE_READ | FILE_SHARE_WRITE, &sa,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
  if (hErr == INVALID_HANDLE_VALUE) {
    int32_t e = -(int32_t)GetLastError();
    CloseHandle(hOut);
    return e;
  }
  HANDLE hIn = CreateFileW(L"\\\\.\\NUL", GENERIC_READ,
                           FILE_SHARE_READ | FILE_SHARE_WRITE, &sa,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
  STARTUPINFOW si;
  ZeroMemory(&si, sizeof(si));
  si.cb = (DWORD)sizeof(si);
  si.dwFlags = STARTF_USESHOWWINDOW | STARTF_USESTDHANDLES;
  si.wShowWindow = SW_HIDE;
  si.hStdInput = hIn;
  si.hStdOutput = hOut;
  si.hStdError = hErr;
  PROCESS_INFORMATION pi;
  ZeroMemory(&pi, sizeof(pi));
  size_t len = wcslen((LPCWSTR)cmdline);
  wchar_t *mut = (wchar_t *)HeapAlloc(GetProcessHeap(), 0,
                                      (len + 1) * sizeof(wchar_t));
  if (!mut) {
    CloseHandle(hOut);
    CloseHandle(hErr);
    if (hIn != INVALID_HANDLE_VALUE) CloseHandle(hIn);
    return -(int32_t)ERROR_NOT_ENOUGH_MEMORY;
  }
  memcpy(mut, cmdline, (len + 1) * sizeof(wchar_t));
  BOOL ok = CreateProcessW(NULL, mut, NULL, NULL, TRUE, CREATE_NO_WINDOW,
                           NULL,
                           (cwd && cwd[0]) ? (LPCWSTR)cwd : NULL, &si, &pi);
  DWORD err = GetLastError();
  HeapFree(GetProcessHeap(), 0, mut);
  CloseHandle(hOut);
  CloseHandle(hErr);
  if (hIn != INVALID_HANDLE_VALUE) CloseHandle(hIn);
  if (!ok) return -(int32_t)err;
  DWORD wait = WaitForSingleObject(pi.hProcess,
                                   timeout_ms > 0 ? (DWORD)timeout_ms
                                                  : INFINITE);
  int32_t status = 0;
  if (wait == WAIT_TIMEOUT) {
    TerminateProcess(pi.hProcess, 1);
    WaitForSingleObject(pi.hProcess, 5000);
    status = 1;
  }
  DWORD code = 0;
  GetExitCodeProcess(pi.hProcess, &code);
  exit_out[0] = (uint8_t)(code & 0xFF);
  exit_out[1] = (uint8_t)((code >> 8) & 0xFF);
  exit_out[2] = (uint8_t)((code >> 16) & 0xFF);
  exit_out[3] = (uint8_t)((code >> 24) & 0xFF);
  CloseHandle(pi.hThread);
  CloseHandle(pi.hProcess);
  return status;
}

// ---- Background job process management (see jobs.mbt) ----
// Keeps process handles in a fixed slot table so jobs.mbt can poll status /
// exit code and terminate jobs without re-opening handles by pid.
#define MC_BG_MAX 32
typedef struct {
  int used;
  int finished;
  HANDLE h;
  DWORD pid;
  DWORD exit_code;
} mc_bg_entry;
static mc_bg_entry g_bg[MC_BG_MAX];

int64_t mc_bg_spawn(const uint16_t *cmdline, const uint16_t *cwd,
                    const uint16_t *out_path, const uint16_t *err_path) {
  int slot = -1;
  for (int i = 0; i < MC_BG_MAX; i++) {
    if (!g_bg[i].used) {
      slot = i;
      break;
    }
  }
  if (slot < 0) return -(int64_t)ERROR_TOO_MANY_OPEN_FILES;
  SECURITY_ATTRIBUTES sa;
  sa.nLength = (DWORD)sizeof(sa);
  sa.lpSecurityDescriptor = NULL;
  sa.bInheritHandle = TRUE;
  HANDLE hOut = CreateFileW((LPCWSTR)out_path, GENERIC_WRITE,
                            FILE_SHARE_READ | FILE_SHARE_WRITE, &sa,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
  if (hOut == INVALID_HANDLE_VALUE) return -(int64_t)GetLastError();
  HANDLE hErr = CreateFileW((LPCWSTR)err_path, GENERIC_WRITE,
                            FILE_SHARE_READ | FILE_SHARE_WRITE, &sa,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
  if (hErr == INVALID_HANDLE_VALUE) {
    int64_t e = -(int64_t)GetLastError();
    CloseHandle(hOut);
    return e;
  }
  HANDLE hIn = CreateFileW(L"\\\\.\\NUL", GENERIC_READ,
                           FILE_SHARE_READ | FILE_SHARE_WRITE, &sa,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
  STARTUPINFOW si;
  ZeroMemory(&si, sizeof(si));
  si.cb = (DWORD)sizeof(si);
  si.dwFlags = STARTF_USESHOWWINDOW | STARTF_USESTDHANDLES;
  si.wShowWindow = SW_HIDE;
  si.hStdInput = hIn;
  si.hStdOutput = hOut;
  si.hStdError = hErr;
  PROCESS_INFORMATION pi;
  ZeroMemory(&pi, sizeof(pi));
  size_t len = wcslen((LPCWSTR)cmdline);
  wchar_t *mut = (wchar_t *)HeapAlloc(GetProcessHeap(), 0,
                                      (len + 1) * sizeof(wchar_t));
  if (!mut) {
    CloseHandle(hOut);
    CloseHandle(hErr);
    if (hIn != INVALID_HANDLE_VALUE) CloseHandle(hIn);
    return -(int64_t)ERROR_NOT_ENOUGH_MEMORY;
  }
  memcpy(mut, cmdline, (len + 1) * sizeof(wchar_t));
  BOOL ok = CreateProcessW(NULL, mut, NULL, NULL, TRUE, CREATE_NO_WINDOW,
                           NULL, (cwd && cwd[0]) ? (LPCWSTR)cwd : NULL, &si,
                           &pi);
  DWORD err = GetLastError();
  HeapFree(GetProcessHeap(), 0, mut);
  CloseHandle(hOut);
  CloseHandle(hErr);
  if (hIn != INVALID_HANDLE_VALUE) CloseHandle(hIn);
  if (!ok) return -(int64_t)err;
  CloseHandle(pi.hThread);
  g_bg[slot].used = 1;
  g_bg[slot].finished = 0;
  g_bg[slot].h = pi.hProcess;
  g_bg[slot].pid = pi.dwProcessId;
  g_bg[slot].exit_code = 0;
  return (int64_t)(slot + 1);
}

int32_t mc_bg_pid(int64_t slot) {
  if (slot < 1 || slot > MC_BG_MAX) return -1;
  mc_bg_entry *e = &g_bg[slot - 1];
  if (!e->used) return -1;
  return (int32_t)e->pid;
}

// Returns -2147483647 while running, otherwise the exit code.
int32_t mc_bg_poll(int64_t slot) {
  if (slot < 1 || slot > MC_BG_MAX) return -2147483647;
  mc_bg_entry *e = &g_bg[slot - 1];
  if (!e->used) return -2147483647;
  if (e->finished) return (int32_t)e->exit_code;
  DWORD w = WaitForSingleObject(e->h, 0);
  if (w == WAIT_TIMEOUT) return -2147483647;
  DWORD code = 0;
  GetExitCodeProcess(e->h, &code);
  e->finished = 1;
  e->exit_code = code;
  return (int32_t)code;
}

int32_t mc_bg_kill(int64_t slot) {
  if (slot < 1 || slot > MC_BG_MAX) return -1;
  mc_bg_entry *e = &g_bg[slot - 1];
  if (!e->used) return -1;
  if (!e->finished) {
    TerminateProcess(e->h, 1);
    WaitForSingleObject(e->h, 5000);
    e->finished = 1;
    e->exit_code = 1;
  }
  return 0;
}

int32_t mc_bg_close(int64_t slot) {
  if (slot < 1 || slot > MC_BG_MAX) return -1;
  mc_bg_entry *e = &g_bg[slot - 1];
  if (!e->used) return -1;
  if (e->h) CloseHandle(e->h);
  ZeroMemory(e, sizeof(*e));
  return 0;
}

int32_t mc_sleep_ms(int32_t ms) {
  if (ms > 0) Sleep((DWORD)ms);
  return 0;
}
