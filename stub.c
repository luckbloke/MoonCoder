// mooncoder root package native stub: crash handling, process control,
// filesystem/console helpers, secrets and sockets. Works on Windows (Win32)
// and POSIX/Linux.

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <wincrypt.h>
#include <shellapi.h>
#include <io.h>
#include <direct.h>
#include <process.h>
#pragma comment(lib, "ws2_32.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "user32.lib")
#pragma comment(lib, "advapi32.lib")
#else
#define _POSIX_C_SOURCE 200809L
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE
#endif
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <dirent.h>
#include <limits.h>
#include <stdlib.h>
#include <time.h>
#include <pwd.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <execinfo.h>
#endif
#include <stdlib.h>
#include <stdint.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <stdarg.h>
#include <wchar.h>

#ifdef _WIN32
// ===========================================================================
// Windows helpers
// ===========================================================================

static wchar_t *mc_u8_to_wide(const char *s) {
  if (!s) s = "";
  int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0);
  if (n <= 0) {
    wchar_t *empty = (wchar_t *)malloc(sizeof(wchar_t));
    if (empty) empty[0] = 0;
    return empty;
  }
  wchar_t *w = (wchar_t *)malloc((size_t)n * sizeof(wchar_t));
  if (!w) return NULL;
  MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n);
  return w;
}

static int mc_wide_to_u8_buf(const wchar_t *w, int wlen, char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  out[0] = 0;
  if (wlen < 0) wlen = (int)wcslen(w);
  int need = WideCharToMultiByte(CP_UTF8, 0, w, wlen, NULL, 0, NULL, NULL);
  if (need < 0) return -1;
  if (need + 1 > (int)cap) return -1;
  int n = WideCharToMultiByte(CP_UTF8, 0, w, wlen, out, (int)cap - 1, NULL, NULL);
  if (n < 0) return -1;
  out[n] = 0;
  return n;
}

static int mc_attrs_win(const char *path) {
  wchar_t *w = mc_u8_to_wide(path);
  if (!w) return -1;
  DWORD a = GetFileAttributesW(w);
  free(w);
  if (a == INVALID_FILE_ATTRIBUTES) return -1;
  return (int)a;
}

int32_t mc_is_windows(void) { return 1; }

int32_t mc_file_exists(const char *path) {
  return mc_attrs_win(path) != -1 ? 1 : 0;
}

int32_t mc_is_dir(const char *path) {
  int a = mc_attrs_win(path);
  return (a != -1 && (a & FILE_ATTRIBUTE_DIRECTORY)) ? 1 : 0;
}

int32_t mc_delete_file(const char *path) {
  wchar_t *w = mc_u8_to_wide(path);
  if (!w) return 0;
  int ok = DeleteFileW(w) ? 1 : 0;
  free(w);
  return ok;
}

int32_t mc_create_dir(const char *path) {
  wchar_t *w = mc_u8_to_wide(path);
  if (!w) return 0;
  int ok = CreateDirectoryW(w, NULL) ? 1 : 0;
  free(w);
  return ok;
}

int32_t mc_move_file_replace(const char *src, const char *dst) {
  wchar_t *ws = mc_u8_to_wide(src);
  wchar_t *wd = mc_u8_to_wide(dst);
  if (!ws || !wd) {
    free(ws);
    free(wd);
    return 0;
  }
  int ok = MoveFileExW(ws, wd, MOVEFILE_REPLACE_EXISTING) ? 1 : 0;
  free(ws);
  free(wd);
  return ok;
}

int64_t mc_fopen(const char *path, const char *mode) {
  wchar_t *wp = mc_u8_to_wide(path);
  wchar_t *wm = mc_u8_to_wide(mode);
  if (!wp || !wm) {
    free(wp);
    free(wm);
    return 0;
  }
  FILE *f = _wfopen(wp, wm);
  free(wp);
  free(wm);
  return (int64_t)(intptr_t)f;
}

int32_t mc_list_dir(const char *path, char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  out[0] = 0;
  size_t plen = strlen(path);
  char *pattern = (char *)malloc(plen + 4);
  if (!pattern) return -1;
  memcpy(pattern, path, plen);
  size_t n = plen;
  if (n > 0 && pattern[n - 1] != '\\' && pattern[n - 1] != '/') {
    pattern[n++] = '\\';
  }
  pattern[n++] = '*';
  pattern[n] = 0;
  wchar_t *wp = mc_u8_to_wide(pattern);
  free(pattern);
  if (!wp) return -1;
  WIN32_FIND_DATAW data;
  HANDLE h = FindFirstFileW(wp, &data);
  free(wp);
  if (h == INVALID_HANDLE_VALUE) return -1;
  int32_t pos = 0;
  int first = 1;
  char tmp[4096];
  do {
    const wchar_t *nm = data.cFileName;
    if (wcscmp(nm, L".") == 0 || wcscmp(nm, L"..") == 0) continue;
    int len = mc_wide_to_u8_buf(nm, -1, tmp, sizeof(tmp));
    if (len < 0) continue;
    int need = len + (first ? 0 : 1);
    if (pos + need + 1 > cap) break;
    if (!first) out[pos++] = '\n';
    memcpy(out + pos, tmp, (size_t)len);
    pos += len;
    first = 0;
  } while (FindNextFileW(h, &data));
  FindClose(h);
  out[pos] = 0;
  return pos;
}

int32_t mc_get_cwd(char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  DWORD need = GetCurrentDirectoryW(0, NULL);
  if (need == 0) return -1;
  wchar_t *w = (wchar_t *)malloc((size_t)need * sizeof(wchar_t));
  if (!w) return -1;
  DWORD n = GetCurrentDirectoryW(need, w);
  int r = n > 0 ? mc_wide_to_u8_buf(w, (int)n, out, cap) : -1;
  free(w);
  return r;
}

int32_t mc_chdir(const char *path) {
  wchar_t *w = mc_u8_to_wide(path);
  if (!w) return -1;
  int ok = SetCurrentDirectoryW(w) ? 0 : -1;
  free(w);
  return ok;
}

int32_t mc_env_get(const char *name, char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  out[0] = 0;
  wchar_t *wn = mc_u8_to_wide(name);
  if (!wn) return -1;
  DWORD need = GetEnvironmentVariableW(wn, NULL, 0);
  if (need == 0) {
    free(wn);
    return -1;
  }
  wchar_t *wv = (wchar_t *)malloc((size_t)need * sizeof(wchar_t));
  if (!wv) {
    free(wn);
    return -1;
  }
  DWORD n = GetEnvironmentVariableW(wn, wv, need);
  free(wn);
  int r = n > 0 ? mc_wide_to_u8_buf(wv, (int)n, out, cap) : -1;
  free(wv);
  return r;
}

int32_t mc_get_temp_dir(char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  wchar_t *w = (wchar_t *)malloc(32768 * sizeof(wchar_t));
  if (!w) return -1;
  DWORD n = GetTempPathW(32768, w);
  int r = n > 0 ? mc_wide_to_u8_buf(w, (int)n, out, cap) : -1;
  free(w);
  if (r >= 0) {
    int len = (int)strlen(out);
    if (len > 0 && out[len - 1] != '\\' && out[len - 1] != '/') {
      if (len + 2 > cap) return -1;
      out[len] = '\\';
      out[len + 1] = 0;
      r = len + 1;
    }
  }
  return r;
}

int32_t mc_get_exe_path(char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  out[0] = 0;
  DWORD size = 1024;
  for (int tries = 0; tries < 4; tries++) {
    wchar_t *w = (wchar_t *)malloc((size_t)size * sizeof(wchar_t));
    if (!w) return -1;
    DWORD n = GetModuleFileNameW(NULL, w, size);
    if (n > 0 && n < size) {
      int r = mc_wide_to_u8_buf(w, (int)n, out, cap);
      free(w);
      return r;
    }
    free(w);
    size *= 2;
    if (size > 65536) break;
  }
  return -1;
}

int64_t mc_iob(int32_t index) {
  if (index < 0 || index > 2) index = 1;
  return (int64_t)(intptr_t)__acrt_iob_func((unsigned)index);
}

int32_t mc_console_prepare(void) {
  int32_t flags = 0;
  HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
  DWORD mode = 0;
  if (out && out != INVALID_HANDLE_VALUE && GetConsoleMode(out, &mode)) {
    flags |= 1; // stdout is a console
    SetConsoleOutputCP(65001);
    SetConsoleTitleW(L"mooncoder");
    if (SetConsoleMode(out, mode | 0x0004)) flags |= 4; // ANSI VT
    wchar_t tmp[64];
    if (GetEnvironmentVariableW(L"WT_SESSION", tmp, 64) > 0) {
      flags |= 8;
    } else if (GetEnvironmentVariableW(L"TERM_PROGRAM", tmp, 64) > 0 &&
               wcscmp(tmp, L"vscode") == 0) {
      flags |= 8;
    }
  }
  HANDLE in = GetStdHandle(STD_INPUT_HANDLE);
  DWORD in_mode = 0;
  if (in && in != INVALID_HANDLE_VALUE && GetConsoleMode(in, &in_mode)) {
    flags |= 2; // stdin is a console
    SetConsoleCP(65001);
  }
  return flags;
}

// Returns >= 0 bytes written (may be 0 for an empty line), -2 on EOF,
// -1 when the console path is unavailable (caller falls back to byte reads).
int32_t mc_read_console_line(char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  HANDLE h = GetStdHandle(STD_INPUT_HANDLE);
  if (!h || h == INVALID_HANDLE_VALUE) return -1;
  wchar_t wbuf[32768];
  DWORD nread = 0;
  if (!ReadConsoleW(h, wbuf, 32767, &nread, NULL)) return -1;
  if (nread == 0) return -2;
  while (nread > 0 && (wbuf[nread - 1] == L'\n' || wbuf[nread - 1] == L'\r')) {
    nread--;
  }
  return mc_wide_to_u8_buf(wbuf, (int)nread, out, cap);
}

int32_t mc_gbk_decode(const uint8_t *in, int32_t len, char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  if (len <= 0) {
    out[0] = 0;
    return 0;
  }
  int wlen = MultiByteToWideChar(936, 0, (const char *)in, (int)len, NULL, 0);
  if (wlen <= 0) return -1;
  wchar_t *w = (wchar_t *)malloc((size_t)wlen * sizeof(wchar_t));
  if (!w) return -1;
  MultiByteToWideChar(936, 0, (const char *)in, (int)len, w, wlen);
  int n = WideCharToMultiByte(CP_UTF8, 0, w, wlen, out, (int)cap - 1, NULL, NULL);
  free(w);
  if (n < 0) return -1;
  out[n] = 0;
  return n;
}

int32_t mc_get_cmdline(char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  wchar_t *w = GetCommandLineW();
  if (!w) return -1;
  return mc_wide_to_u8_buf(w, -1, out, cap);
}

int32_t mc_argc(void) { return 0; }
int32_t mc_argv_get(int32_t idx, char *out, int32_t cap) {
  (void)idx;
  if (out && cap > 0) out[0] = 0;
  return -1;
}

int64_t mc_now_ms(void) {
  FILETIME ft;
  GetSystemTimeAsFileTime(&ft);
  uint64_t ticks = ((uint64_t)ft.dwHighDateTime << 32) | (uint64_t)ft.dwLowDateTime;
  if (ticks == 0) return (int64_t)GetTickCount64();
  return (int64_t)(ticks / 10000ULL) - 11644473600000LL;
}

int64_t mc_uptime_ms(void) { return (int64_t)GetTickCount64(); }

void mc_run_process_hidden(const char *cmdline_utf8) {
  wchar_t *w = mc_u8_to_wide(cmdline_utf8);
  if (!w) return;
  STARTUPINFOW si;
  ZeroMemory(&si, sizeof(si));
  si.cb = (DWORD)sizeof(si);
  si.dwFlags = STARTF_USESHOWWINDOW;
  si.wShowWindow = SW_HIDE;
  PROCESS_INFORMATION pi;
  ZeroMemory(&pi, sizeof(pi));
  BOOL ok = CreateProcessW(NULL, w, NULL, NULL, TRUE, CREATE_NO_WINDOW, NULL, NULL,
                           &si, &pi);
  free(w);
  if (ok) {
    WaitForSingleObject(pi.hProcess, INFINITE);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
  }
}

void mc_run_process_no_window(const char *cmdline_utf8) {
  wchar_t *w = mc_u8_to_wide(cmdline_utf8);
  if (!w) return;
  STARTUPINFOW si;
  ZeroMemory(&si, sizeof(si));
  si.cb = (DWORD)sizeof(si);
  PROCESS_INFORMATION pi;
  ZeroMemory(&pi, sizeof(pi));
  BOOL ok = CreateProcessW(NULL, w, NULL, NULL, TRUE, CREATE_NO_WINDOW, NULL, NULL,
                           &si, &pi);
  free(w);
  if (ok) {
    WaitForSingleObject(pi.hProcess, INFINITE);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
  }
}

void mc_shell_open(const char *path_utf8) {
  wchar_t *wp = mc_u8_to_wide(path_utf8);
  if (!wp) return;
  int isdir = mc_is_dir(path_utf8);
  SHELLEXECUTEINFOW sei;
  ZeroMemory(&sei, sizeof(sei));
  sei.cbSize = sizeof(sei);
  sei.nShow = SW_SHOWNORMAL;
  sei.lpVerb = L"open";
  sei.lpFile = wp;
  if (isdir) {
    ShellExecuteExW(&sei);
    if ((INT_PTR)sei.hInstApp <= 32) {
      ZeroMemory(&sei, sizeof(sei));
      sei.cbSize = sizeof(sei);
      sei.nShow = SW_SHOWNORMAL;
      sei.lpVerb = L"explore";
      sei.lpFile = wp;
      ShellExecuteExW(&sei);
      if ((INT_PTR)sei.hInstApp <= 32) {
        ZeroMemory(&sei, sizeof(sei));
        sei.cbSize = sizeof(sei);
        sei.nShow = SW_SHOWNORMAL;
        sei.lpVerb = L"open";
        sei.lpFile = L"C:\\Windows\\explorer.exe";
        sei.lpParameters = wp;
        ShellExecuteExW(&sei);
      }
    }
  } else {
    ShellExecuteExW(&sei);
    if ((INT_PTR)sei.hInstApp <= 32) {
      ZeroMemory(&sei, sizeof(sei));
      sei.cbSize = sizeof(sei);
      sei.nShow = SW_SHOWNORMAL;
      sei.lpVerb = L"open";
      sei.lpFile = L"notepad.exe";
      sei.lpParameters = wp;
      ShellExecuteExW(&sei);
    }
  }
  free(wp);
}

int32_t mc_pick_folder(const char *title, const char *initial, char *out, int32_t cap) {
  (void)title;
  (void)initial;
  if (out && cap > 0) out[0] = 0;
  return -2; // Windows uses the PowerShell folder picker in MoonBit.
}

// ---- crash handling (Windows) ----

static wchar_t g_crash_dir[512];
static wchar_t g_crash_log[600];
static volatile LONG g_crash_active = 0;
static volatile LONG g_crash_installed = 0;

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

typedef struct {
  DWORD ThreadId;
  DWORD pad0;
  void *ExceptionPointers;
  int32_t ClientPointers;
  int32_t pad1;
} mc_minidump_ei;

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
  BOOL ok = fn(GetCurrentProcess(), GetCurrentProcessId(), f, 0,
               ep ? (void *)&mei : NULL, NULL, NULL);
  CloseHandle(f);
  FreeLibrary(dbg);
  return ok ? 1 : 0;
}

static void crash_signal_handler(int sig) {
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
  return EXCEPTION_EXECUTE_HANDLER;
}

void mc_crash_install(void) {
  if (InterlockedExchange(&g_crash_installed, 1) != 0) return;
  crash_resolve_dir();
  signal(SIGABRT, crash_signal_handler);
  signal(SIGSEGV, crash_signal_handler);
  signal(SIGFPE, crash_signal_handler);
  signal(SIGILL, crash_signal_handler);
  SetUnhandledExceptionFilter(crash_filter);
}

int32_t mc_crash_selftest(void) {
  crash_resolve_dir();
  int ok = crash_write_dump(NULL);
  return ok ? 1 : 0;
}

void mc_crash_test_av(void) {
  RaiseException(0xC0000005u, EXCEPTION_NONCONTINUABLE, 0, NULL);
}

// ---- local time ----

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

// ---- secret protection (DPAPI) ----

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

// ---- synchronous captured execution ----

int32_t mc_exec_capture(const char *cmdline, const char *cwd, int32_t timeout_ms,
                        const char *out_path, const char *err_path, uint8_t *exit_out) {
  wchar_t *wcmd = mc_u8_to_wide(cmdline);
  wchar_t *wcwd = (cwd && cwd[0]) ? mc_u8_to_wide(cwd) : NULL;
  wchar_t *wout = mc_u8_to_wide(out_path);
  wchar_t *werr = mc_u8_to_wide(err_path);
  if (!wcmd || !wout || !werr) {
    free(wcmd);
    free(wcwd);
    free(wout);
    free(werr);
    return -1;
  }
  SECURITY_ATTRIBUTES sa;
  sa.nLength = (DWORD)sizeof(sa);
  sa.lpSecurityDescriptor = NULL;
  sa.bInheritHandle = TRUE;
  HANDLE hOut = CreateFileW(wout, GENERIC_WRITE,
                            FILE_SHARE_READ | FILE_SHARE_WRITE, &sa,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
  if (hOut == INVALID_HANDLE_VALUE) {
    int32_t e = -(int32_t)GetLastError();
    free(wcmd); free(wcwd); free(wout); free(werr);
    return e;
  }
  HANDLE hErr = CreateFileW(werr, GENERIC_WRITE,
                            FILE_SHARE_READ | FILE_SHARE_WRITE, &sa,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
  if (hErr == INVALID_HANDLE_VALUE) {
    int32_t e = -(int32_t)GetLastError();
    CloseHandle(hOut);
    free(wcmd); free(wcwd); free(wout); free(werr);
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
  BOOL ok = CreateProcessW(NULL, wcmd, NULL, NULL, TRUE, CREATE_NO_WINDOW, NULL,
                           wcwd, &si, &pi);
  DWORD err = GetLastError();
  CloseHandle(hOut);
  CloseHandle(hErr);
  if (hIn != INVALID_HANDLE_VALUE) CloseHandle(hIn);
  free(wcmd); free(wcwd); free(wout); free(werr);
  if (!ok) return -(int32_t)err;
  DWORD wait = WaitForSingleObject(pi.hProcess, timeout_ms > 0 ? (DWORD)timeout_ms : INFINITE);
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

// ---- background jobs ----

#define MC_BG_MAX 32
typedef struct {
  int used;
  int finished;
  HANDLE h;
  DWORD pid;
  DWORD exit_code;
} mc_bg_entry;
static mc_bg_entry g_bg[MC_BG_MAX];

int64_t mc_bg_spawn(const char *cmdline, const char *cwd, const char *out_path,
                    const char *err_path) {
  int slot = -1;
  for (int i = 0; i < MC_BG_MAX; i++) {
    if (!g_bg[i].used) { slot = i; break; }
  }
  if (slot < 0) return -(int64_t)ERROR_TOO_MANY_OPEN_FILES;
  wchar_t *wcmd = mc_u8_to_wide(cmdline);
  wchar_t *wcwd = (cwd && cwd[0]) ? mc_u8_to_wide(cwd) : NULL;
  wchar_t *wout = mc_u8_to_wide(out_path);
  wchar_t *werr = mc_u8_to_wide(err_path);
  if (!wcmd || !wout || !werr) {
    free(wcmd); free(wcwd); free(wout); free(werr);
    return -(int64_t)ERROR_NOT_ENOUGH_MEMORY;
  }
  SECURITY_ATTRIBUTES sa;
  sa.nLength = (DWORD)sizeof(sa);
  sa.lpSecurityDescriptor = NULL;
  sa.bInheritHandle = TRUE;
  HANDLE hOut = CreateFileW(wout, GENERIC_WRITE,
                            FILE_SHARE_READ | FILE_SHARE_WRITE, &sa,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
  if (hOut == INVALID_HANDLE_VALUE) {
    int64_t e = -(int64_t)GetLastError();
    free(wcmd); free(wcwd); free(wout); free(werr);
    return e;
  }
  HANDLE hErr = CreateFileW(werr, GENERIC_WRITE,
                            FILE_SHARE_READ | FILE_SHARE_WRITE, &sa,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
  if (hErr == INVALID_HANDLE_VALUE) {
    int64_t e = -(int64_t)GetLastError();
    CloseHandle(hOut);
    free(wcmd); free(wcwd); free(wout); free(werr);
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
  BOOL ok = CreateProcessW(NULL, wcmd, NULL, NULL, TRUE, CREATE_NO_WINDOW, NULL,
                           wcwd, &si, &pi);
  DWORD err = GetLastError();
  CloseHandle(hOut);
  CloseHandle(hErr);
  if (hIn != INVALID_HANDLE_VALUE) CloseHandle(hIn);
  free(wcmd); free(wcwd); free(wout); free(werr);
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

// ---- sockets (Winsock2) ----

int32_t mc_ws_startup(void) {
  WSADATA wsa;
  return WSAStartup(MAKEWORD(2, 2), &wsa);
}

int64_t mc_ws_socket(int32_t af, int32_t kind, int32_t proto) {
  return (int64_t)socket(af, kind, proto);
}

int32_t mc_ws_bind(int64_t s, const uint8_t *addr, int32_t len) {
  return bind((SOCKET)s, (const struct sockaddr *)addr, len);
}

int32_t mc_ws_listen(int64_t s, int32_t backlog) {
  return listen((SOCKET)s, backlog);
}

int64_t mc_ws_accept(int64_t s, uint8_t *addr, uint8_t *len_ptr) {
  struct sockaddr_storage ss;
  int sl = sizeof(ss);
  SOCKET c = accept((SOCKET)s, (struct sockaddr *)&ss, &sl);
  if (c != INVALID_SOCKET) {
    if (addr) memcpy(addr, &ss, sl < 16 ? (size_t)sl : 16);
    if (len_ptr) {
      int32_t v = (int32_t)sl;
      memcpy(len_ptr, &v, 4);
    }
  }
  return (int64_t)c;
}

int32_t mc_ws_recv(int64_t s, uint8_t *buf, int32_t len, int32_t flags) {
  return recv((SOCKET)s, (char *)buf, len, flags);
}

int32_t mc_ws_send(int64_t s, const uint8_t *buf, int32_t len, int32_t flags) {
  return send((SOCKET)s, (const char *)buf, len, flags);
}

int32_t mc_ws_close(int64_t s) {
  return closesocket((SOCKET)s);
}

#else
// ===========================================================================
// POSIX / Linux implementation
// ===========================================================================

int32_t mc_is_windows(void) { return 0; }

int32_t mc_file_exists(const char *path) {
  struct stat st;
  return stat(path, &st) == 0 ? 1 : 0;
}

int32_t mc_is_dir(const char *path) {
  struct stat st;
  return (stat(path, &st) == 0 && S_ISDIR(st.st_mode)) ? 1 : 0;
}

int32_t mc_delete_file(const char *path) {
  if (unlink(path) == 0) return 1;
  return errno == ENOENT ? 1 : 0;
}

int32_t mc_create_dir(const char *path) {
  if (mkdir(path, 0755) == 0) return 1;
  return errno == EEXIST ? 1 : 0;
}

int32_t mc_move_file_replace(const char *src, const char *dst) {
  return rename(src, dst) == 0 ? 1 : 0;
}

int64_t mc_fopen(const char *path, const char *mode) {
  FILE *f = fopen(path, mode);
  return (int64_t)(intptr_t)f;
}

int32_t mc_list_dir(const char *path, char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  out[0] = 0;
  DIR *d = opendir(path);
  if (!d) return -1;
  int32_t pos = 0;
  int first = 1;
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    const char *nm = ent->d_name;
    if (strcmp(nm, ".") == 0 || strcmp(nm, "..") == 0) continue;
    int len = (int)strlen(nm);
    int need = len + (first ? 0 : 1);
    if (pos + need + 1 > cap) break;
    if (!first) out[pos++] = '\n';
    memcpy(out + pos, nm, (size_t)len);
    pos += len;
    first = 0;
  }
  closedir(d);
  out[pos] = 0;
  return pos;
}

int32_t mc_get_cwd(char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  if (!getcwd(out, (size_t)cap)) return -1;
  return (int32_t)strlen(out);
}

int32_t mc_chdir(const char *path) {
  return chdir(path) == 0 ? 0 : -1;
}

int32_t mc_env_get(const char *name, char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  out[0] = 0;
  const char *v = getenv(name);
  if (!v) return -1;
  int len = (int)strlen(v);
  if (len + 1 > (int)cap) return -1;
  memcpy(out, v, (size_t)len + 1);
  return len;
}

int32_t mc_get_temp_dir(char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  const char *t = getenv("TMPDIR");
  if (!t || !t[0]) t = "/tmp";
  int len = (int)strlen(t);
  if (len + 2 > (int)cap) return -1;
  memcpy(out, t, (size_t)len);
  if (len == 0 || out[len - 1] != '/') {
    out[len++] = '/';
  }
  out[len] = 0;
  return len;
}

int32_t mc_get_exe_path(char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  ssize_t n = readlink("/proc/self/exe", out, (size_t)cap - 1);
  if (n <= 0) return -1;
  out[n] = 0;
  return (int32_t)n;
}

int64_t mc_iob(int32_t index) {
  if (index == 0) return (int64_t)(intptr_t)stdin;
  if (index == 2) return (int64_t)(intptr_t)stderr;
  return (int64_t)(intptr_t)stdout;
}

static int locale_is_utf8(void) {
  const char *vars[] = {"LC_ALL", "LC_CTYPE", "LANG"};
  for (int i = 0; i < 3; i++) {
    const char *v = getenv(vars[i]);
    if (v && v[0]) {
      if (strstr(v, "UTF-8") || strstr(v, "utf8") || strstr(v, "UTF8") ||
          strstr(v, "utf-8")) {
        return 1;
      }
      if (strcmp(v, "C") == 0 || strcmp(v, "POSIX") == 0) return 0;
    }
  }
  return 0;
}

int32_t mc_console_prepare(void) {
  int32_t flags = 0;
  if (isatty(STDOUT_FILENO)) {
    flags |= 1;
    const char *term = getenv("TERM");
    if (term && term[0] && strcmp(term, "dumb") != 0) flags |= 4;
    if (locale_is_utf8()) flags |= 8;
  }
  if (isatty(STDIN_FILENO)) flags |= 2;
  return flags;
}

int32_t mc_read_console_line(char *out, int32_t cap) {
  (void)out;
  (void)cap;
  return -1; // Always use the byte-based reader on POSIX.
}

int32_t mc_gbk_decode(const uint8_t *in, int32_t len, char *out, int32_t cap) {
  (void)in;
  (void)len;
  (void)out;
  (void)cap;
  return -1;
}

int32_t mc_get_cmdline(char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  out[0] = 0;
  return 0;
}

// /proc/self/cmdline cache for physical_argv.
static char *g_proc_cmdline = NULL;
static int g_proc_argc = 0;
static int *g_proc_off = NULL;
static int g_proc_off_cap = 0;

static void mc_load_cmdline(void) {
  if (g_proc_cmdline) return;
  int fd = open("/proc/self/cmdline", O_RDONLY);
  if (fd < 0) {
    g_proc_cmdline = (char *)calloc(1, 1);
    return;
  }
  size_t cap = 8192, len = 0;
  char *buf = (char *)malloc(cap);
  if (!buf) {
    close(fd);
    g_proc_cmdline = (char *)calloc(1, 1);
    return;
  }
  for (;;) {
    if (len + 4096 > cap) {
      size_t ncap = cap * 2;
      char *nb = (char *)realloc(buf, ncap);
      if (!nb) break;
      buf = nb;
      cap = ncap;
    }
    ssize_t n = read(fd, buf + len, cap - len);
    if (n <= 0) break;
    len += (size_t)n;
  }
  close(fd);
  g_proc_cmdline = buf;
  int argc = 0;
  for (size_t i = 0; i < len; i++) {
    if (buf[i] == 0) argc++;
  }
  if (len > 0 && buf[len - 1] != 0) argc++;
  g_proc_argc = argc;
  g_proc_off = (int *)malloc(sizeof(int) * (argc > 0 ? argc : 1));
  g_proc_off_cap = argc;
  int idx = 0;
  size_t start = 0;
  for (size_t i = 0; i < len && idx < argc; i++) {
    if (buf[i] == 0) {
      g_proc_off[idx++] = (int)start;
      start = i + 1;
    }
  }
  if (idx < argc && start < len) g_proc_off[idx++] = (int)start;
}

int32_t mc_argc(void) {
  mc_load_cmdline();
  return g_proc_argc;
}

int32_t mc_argv_get(int32_t idx, char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  out[0] = 0;
  mc_load_cmdline();
  if (idx < 0 || idx >= g_proc_argc || idx >= g_proc_off_cap) return -1;
  const char *s = g_proc_cmdline + g_proc_off[idx];
  int len = (int)strlen(s);
  if (len + 1 > (int)cap) len = (int)cap - 1;
  memcpy(out, s, (size_t)len);
  out[len] = 0;
  return len;
}

int64_t mc_now_ms(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_REALTIME, &ts) != 0) return 0;
  return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000L);
}

int64_t mc_uptime_ms(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
  return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000L);
}

static void wait_child_simple(pid_t pid) {
  int st = 0;
  while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
}

static void run_shell_sync(const char *cmdline_utf8) {
  pid_t pid = fork();
  if (pid < 0) return;
  if (pid == 0) {
    setsid();
    int dn = open("/dev/null", O_RDWR);
    if (dn >= 0) {
      dup2(dn, 0);
      dup2(dn, 1);
      dup2(dn, 2);
      if (dn > 2) close(dn);
    }
    execl("/bin/sh", "sh", "-c", cmdline_utf8 ? cmdline_utf8 : "", (char *)NULL);
    _exit(127);
  }
  wait_child_simple(pid);
}

void mc_run_process_hidden(const char *cmdline_utf8) { run_shell_sync(cmdline_utf8); }
void mc_run_process_no_window(const char *cmdline_utf8) { run_shell_sync(cmdline_utf8); }

void mc_shell_open(const char *path_utf8) {
  if (!path_utf8) return;
  pid_t pid = fork();
  if (pid < 0) return;
  if (pid == 0) {
    int dn = open("/dev/null", O_RDWR);
    if (dn >= 0) {
      dup2(dn, 0);
      dup2(dn, 1);
      dup2(dn, 2);
      if (dn > 2) close(dn);
    }
    execlp("xdg-open", "xdg-open", path_utf8, (char *)NULL);
    execlp("gio", "gio", "open", path_utf8, (char *)NULL);
    _exit(127);
  }
  wait_child_simple(pid);
}

// Run argv with stdout captured into out; returns status via *status_out.
// Returns captured byte count (>=0) or -1.
static int run_argv_capture(char *const argv[], char *out, int32_t cap, int *status_out) {
  int pipefd[2];
  if (pipe(pipefd) != 0) return -1;
  pid_t pid = fork();
  if (pid < 0) {
    close(pipefd[0]);
    close(pipefd[1]);
    return -1;
  }
  if (pid == 0) {
    close(pipefd[0]);
    dup2(pipefd[1], STDOUT_FILENO);
    close(pipefd[1]);
    int dn = open("/dev/null", O_RDWR);
    if (dn >= 0) {
      dup2(dn, STDIN_FILENO);
      dup2(dn, STDERR_FILENO);
      if (dn > 2) close(dn);
    }
    execvp(argv[0], argv);
    _exit(127);
  }
  close(pipefd[1]);
  int pos = 0;
  char tmp[1024];
  while (pos < cap - 1) {
    ssize_t n = read(pipefd[0], tmp, sizeof(tmp));
    if (n < 0 && errno == EINTR) continue;
    if (n <= 0) break;
    int take = (int)n;
    if (pos + take > cap - 1) take = cap - 1 - pos;
    memcpy(out + pos, tmp, (size_t)take);
    pos += take;
  }
  close(pipefd[0]);
  int st = 0;
  while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
  if (status_out) *status_out = st;
  out[pos] = 0;
  while (pos > 0 && (out[pos - 1] == '\n' || out[pos - 1] == '\r')) out[--pos] = 0;
  return pos;
}

int32_t mc_pick_folder(const char *title, const char *initial, char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  out[0] = 0;
  if (!title) title = "选择目录";
  if (!initial) initial = "";
  char filename_arg[4096];
  if (initial[0]) {
    snprintf(filename_arg, sizeof(filename_arg), "--filename=%s", initial);
  } else {
    filename_arg[0] = 0;
  }
  char *zargv[8];
  int zi = 0;
  zargv[zi++] = "zenity";
  zargv[zi++] = "--file-selection";
  zargv[zi++] = "--directory";
  zargv[zi++] = "--title";
  zargv[zi++] = (char *)title;
  if (filename_arg[0]) zargv[zi++] = filename_arg;
  zargv[zi] = NULL;
  int st = 0;
  int n = run_argv_capture(zargv, out, cap, &st);
  if (n > 0) return 1;
  if (st != 0 && WIFEXITED(st) && WEXITSTATUS(st) == 1) return 0; // cancelled in zenity
  // Try kdialog if zenity was unavailable.
  char *kargv[8];
  int ki = 0;
  kargv[ki++] = "kdialog";
  kargv[ki++] = "--getexistingdirectory";
  kargv[ki++] = (char *)(initial[0] ? initial : ".");
  kargv[ki++] = "--title";
  kargv[ki++] = (char *)title;
  kargv[ki] = NULL;
  st = 0;
  n = run_argv_capture(kargv, out, cap, &st);
  if (n > 0) return 1;
  out[0] = 0;
  return 0;
}

int32_t mc_exec_capture(const char *cmdline, const char *cwd, int32_t timeout_ms,
                        const char *out_path, const char *err_path, uint8_t *exit_out) {
  pid_t pid = fork();
  if (pid < 0) return -errno;
  if (pid == 0) {
    setsid();
    int dn = open("/dev/null", O_RDONLY);
    if (dn >= 0) {
      dup2(dn, 0);
      if (dn > 2) close(dn);
    }
    int fo = open(out_path, O_WRONLY | O_CREAT | O_TRUNC, 0666);
    if (fo < 0) _exit(127);
    dup2(fo, 1);
    if (fo > 2) close(fo);
    int fe = open(err_path, O_WRONLY | O_CREAT | O_TRUNC, 0666);
    if (fe < 0) _exit(127);
    dup2(fe, 2);
    if (fe > 2) close(fe);
    if (cwd && cwd[0]) {
      if (chdir(cwd) != 0) _exit(127);
    }
    execl("/bin/sh", "sh", "-c", cmdline ? cmdline : "", (char *)NULL);
    _exit(127);
  }
  int status = 0;
  int timed_out = 0;
  if (timeout_ms <= 0) {
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
  } else {
    struct timespec start, now;
    clock_gettime(CLOCK_MONOTONIC, &start);
    for (;;) {
      pid_t w = waitpid(pid, &status, WNOHANG);
      if (w == pid) break;
      if (w < 0 && errno != EINTR) break;
      clock_gettime(CLOCK_MONOTONIC, &now);
      long long elapsed = (long long)(now.tv_sec - start.tv_sec) * 1000LL +
                          (long long)(now.tv_nsec - start.tv_nsec) / 1000000LL;
      if (elapsed >= timeout_ms) {
        kill(-pid, SIGKILL);
        kill(pid, SIGKILL);
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
        timed_out = 1;
        break;
      }
      struct timespec ts;
      ts.tv_sec = 0;
      ts.tv_nsec = 5 * 1000000L;
      nanosleep(&ts, NULL);
    }
  }
  int code = 1;
  if (WIFEXITED(status)) code = WEXITSTATUS(status);
  else if (WIFSIGNALED(status)) code = 128 + WTERMSIG(status);
  exit_out[0] = (uint8_t)(code & 0xFF);
  exit_out[1] = (uint8_t)((code >> 8) & 0xFF);
  exit_out[2] = (uint8_t)((code >> 16) & 0xFF);
  exit_out[3] = (uint8_t)((code >> 24) & 0xFF);
  return timed_out ? 1 : 0;
}

// ---- background jobs (POSIX) ----

#define MC_BG_MAX 32
typedef struct {
  int used;
  int finished;
  pid_t pid;
  int exit_code;
} mc_bg_entry;
static mc_bg_entry g_bg[MC_BG_MAX];

#define MC_ORPHAN_MAX 64
static pid_t g_orphans[MC_ORPHAN_MAX];
static int g_orphan_count = 0;

static void reap_orphans(void) {
  for (int i = 0; i < g_orphan_count;) {
    int st = 0;
    pid_t r = waitpid(g_orphans[i], &st, WNOHANG);
    if (r == g_orphans[i] || (r < 0 && errno == ECHILD)) {
      g_orphans[i] = g_orphans[g_orphan_count - 1];
      g_orphan_count--;
    } else {
      i++;
    }
  }
}

int64_t mc_bg_spawn(const char *cmdline, const char *cwd, const char *out_path,
                    const char *err_path) {
  reap_orphans();
  int slot = -1;
  for (int i = 0; i < MC_BG_MAX; i++) {
    if (!g_bg[i].used) { slot = i; break; }
  }
  if (slot < 0) return -(int64_t)EMFILE;
  pid_t pid = fork();
  if (pid < 0) return -(int64_t)errno;
  if (pid == 0) {
    setsid();
    int dn = open("/dev/null", O_RDONLY);
    if (dn >= 0) {
      dup2(dn, 0);
      if (dn > 2) close(dn);
    }
    int fo = open(out_path, O_WRONLY | O_CREAT | O_TRUNC, 0666);
    if (fo < 0) _exit(127);
    dup2(fo, 1);
    if (fo > 2) close(fo);
    int fe = open(err_path, O_WRONLY | O_CREAT | O_TRUNC, 0666);
    if (fe < 0) _exit(127);
    dup2(fe, 2);
    if (fe > 2) close(fe);
    if (cwd && cwd[0]) {
      if (chdir(cwd) != 0) _exit(127);
    }
    execl("/bin/sh", "sh", "-c", cmdline ? cmdline : "", (char *)NULL);
    _exit(127);
  }
  g_bg[slot].used = 1;
  g_bg[slot].finished = 0;
  g_bg[slot].pid = pid;
  g_bg[slot].exit_code = 0;
  return (int64_t)(slot + 1);
}

int32_t mc_bg_pid(int64_t slot) {
  if (slot < 1 || slot > MC_BG_MAX) return -1;
  mc_bg_entry *e = &g_bg[slot - 1];
  if (!e->used) return -1;
  return (int32_t)e->pid;
}

int32_t mc_bg_poll(int64_t slot) {
  reap_orphans();
  if (slot < 1 || slot > MC_BG_MAX) return -2147483647;
  mc_bg_entry *e = &g_bg[slot - 1];
  if (!e->used) return -2147483647;
  if (e->finished) return e->exit_code;
  int st = 0;
  pid_t r = waitpid(e->pid, &st, WNOHANG);
  if (r == 0) return -2147483647;
  if (r < 0) {
    e->finished = 1;
    e->exit_code = -1;
    return -1;
  }
  int code = 1;
  if (WIFEXITED(st)) code = WEXITSTATUS(st);
  else if (WIFSIGNALED(st)) code = 128 + WTERMSIG(st);
  e->finished = 1;
  e->exit_code = code;
  return code;
}

int32_t mc_bg_kill(int64_t slot) {
  if (slot < 1 || slot > MC_BG_MAX) return -1;
  mc_bg_entry *e = &g_bg[slot - 1];
  if (!e->used) return -1;
  if (!e->finished) {
    kill(-e->pid, SIGKILL);
    kill(e->pid, SIGKILL);
    int st = 0;
    while (waitpid(e->pid, &st, 0) < 0 && errno == EINTR) {}
    e->finished = 1;
    e->exit_code = 1;
  }
  return 0;
}

int32_t mc_bg_close(int64_t slot) {
  if (slot < 1 || slot > MC_BG_MAX) return -1;
  mc_bg_entry *e = &g_bg[slot - 1];
  if (!e->used) return -1;
  if (!e->finished) {
    int st = 0;
    if (waitpid(e->pid, &st, WNOHANG) == 0 && g_orphan_count < MC_ORPHAN_MAX) {
      g_orphans[g_orphan_count++] = e->pid;
    }
  }
  memset(e, 0, sizeof(*e));
  return 0;
}

int32_t mc_sleep_ms(int32_t ms) {
  if (ms > 0) {
    struct timespec ts;
    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (long)(ms % 1000) * 1000000L;
    while (nanosleep(&ts, &ts) < 0 && errno == EINTR) {}
  }
  return 0;
}

// ---- crash handling (POSIX) ----

static char g_crash_dir[1024];
static char g_crash_log[1200];
static volatile sig_atomic_t g_crash_active = 0;
static int g_crash_installed = 0;

static void put_num_posix(char *out, int *pos, int cap, unsigned v, int width) {
  char rev[16];
  int n = 0;
  if (v == 0) rev[n++] = '0';
  while (v > 0 && n < 16) {
    rev[n++] = (char)('0' + (int)(v % 10u));
    v /= 10u;
  }
  for (int i = n; i < width && *pos < cap - 1; i++) out[(*pos)++] = '0';
  while (n > 0 && *pos < cap - 1) out[(*pos)++] = rev[--n];
}

static void crash_format_time(char *buf, int cap) {
  time_t t = time(NULL);
  struct tm tmv;
  localtime_r(&t, &tmv);
  int p = 0;
  put_num_posix(buf, &p, cap, (unsigned)(tmv.tm_year + 1900), 4);
  if (p < cap - 1) buf[p++] = '-';
  put_num_posix(buf, &p, cap, (unsigned)(tmv.tm_mon + 1), 2);
  if (p < cap - 1) buf[p++] = '-';
  put_num_posix(buf, &p, cap, (unsigned)tmv.tm_mday, 2);
  if (p < cap - 1) buf[p++] = ' ';
  put_num_posix(buf, &p, cap, (unsigned)tmv.tm_hour, 2);
  if (p < cap - 1) buf[p++] = ':';
  put_num_posix(buf, &p, cap, (unsigned)tmv.tm_min, 2);
  if (p < cap - 1) buf[p++] = ':';
  put_num_posix(buf, &p, cap, (unsigned)tmv.tm_sec, 2);
  buf[p] = 0;
}

static void crash_join(const char *dir, const char *name, char *out, int cap) {
  int i = 0;
  for (; i < cap - 1 && dir[i]; i++) out[i] = dir[i];
  if (i > 0 && out[i - 1] != '/') out[i++] = '/';
  for (int j = 0; name[j] && i < cap - 1; j++) out[i++] = name[j];
  out[i] = 0;
}

static int dir_writable_posix(const char *dir) {
  char probe[1200];
  crash_join(dir, "mooncoder.log", probe, sizeof(probe));
  int fd = open(probe, O_WRONLY | O_CREAT | O_APPEND, 0644);
  if (fd < 0) return 0;
  close(fd);
  return 1;
}

static void crash_resolve_dir_posix(void) {
  if (g_crash_dir[0]) return;
  char exe[1024];
  ssize_t n = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
  if (n > 0) {
    exe[n] = 0;
    int cut = -1;
    for (int i = 0; i < (int)n; i++) {
      if (exe[i] == '/') cut = i;
    }
    if (cut > 0) {
      char dir[1024];
      int len = cut < (int)sizeof(dir) - 1 ? cut : (int)sizeof(dir) - 1;
      memcpy(dir, exe, (size_t)len);
      dir[len] = 0;
      if (dir_writable_posix(dir)) {
        strncpy(g_crash_dir, dir, sizeof(g_crash_dir) - 1);
      }
    }
  }
  if (!g_crash_dir[0]) {
    const char *home = getenv("HOME");
    if (home && home[0]) {
      char alt[1024];
      crash_join(home, ".mooncoder", alt, sizeof(alt));
      mkdir(alt, 0755);
      if (dir_writable_posix(alt)) {
        strncpy(g_crash_dir, alt, sizeof(g_crash_dir) - 1);
      }
    }
  }
  if (!g_crash_dir[0]) {
    const char *tmp = getenv("TMPDIR");
    if (!tmp || !tmp[0]) tmp = "/tmp";
    char alt[1024];
    crash_join(tmp, "mooncoder", alt, sizeof(alt));
    mkdir(alt, 0755);
    strncpy(g_crash_dir, alt, sizeof(g_crash_dir) - 1);
  }
  if (g_crash_dir[0]) {
    crash_join(g_crash_dir, "mooncoder.log", g_crash_log, sizeof(g_crash_log));
  }
}

static void crash_note_posix(const char *kind, int sig) {
  crash_resolve_dir_posix();
  if (!g_crash_log[0]) return;
  int fd = open(g_crash_log, O_WRONLY | O_CREAT | O_APPEND, 0644);
  if (fd < 0) return;
  char ts[32];
  crash_format_time(ts, sizeof(ts));
  char line[400];
  int n = snprintf(line, sizeof(line),
                   "[%s] !!! 崩溃 kind=%s code=0x%02X pid=%d\n",
                   ts, kind, (unsigned)(sig & 0xFF), (int)getpid());
  if (n > 0) {
    ssize_t ignored = write(fd, line, (size_t)n);
    (void)ignored;
  }
  close(fd);
}

static void crash_write_report_posix(int sig, const char *label) {
  crash_resolve_dir_posix();
  if (!g_crash_dir[0]) return;
  char ts[32];
  crash_format_time(ts, sizeof(ts));
  char name[128];
  char safe_ts[32];
  int k = 0;
  for (int i = 0; ts[i] && k < (int)sizeof(safe_ts) - 1; i++) {
    char c = ts[i];
    if ((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) {
      safe_ts[k++] = c;
    } else if (k > 0 && safe_ts[k - 1] != '-') {
      safe_ts[k++] = '-';
    }
  }
  safe_ts[k] = 0;
  snprintf(name, sizeof(name), "mooncoder-crash-%s-%d.txt", safe_ts, (int)getpid());
  char path[1400];
  crash_join(g_crash_dir, name, path, sizeof(path));
  int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
  if (fd < 0) return;
  char header[400];
  int n = snprintf(header, sizeof(header),
                   "mooncoder crash report\nlabel=%s\nsignal=%d\ntime=%s\npid=%d\n",
                   label ? label : "crash", sig, ts, (int)getpid());
  if (n > 0) {
    ssize_t ignored = write(fd, header, (size_t)n);
    (void)ignored;
  }
  if (sig != 0) {
    void *bt[64];
    int cnt = backtrace(bt, 64);
    if (cnt > 0) backtrace_symbols_fd(bt, cnt, fd);
  }
  close(fd);
}

static void crash_signal_handler(int sig) {
  if (g_crash_active) _exit(128 + sig);
  g_crash_active = 1;
  const char *kind = "signal";
  switch (sig) {
    case SIGABRT: kind = "abort"; break;
    case SIGSEGV: kind = "segv"; break;
    case SIGFPE: kind = "fpe"; break;
    case SIGILL: kind = "ill"; break;
    case SIGBUS: kind = "bus"; break;
    default: break;
  }
  crash_note_posix(kind, sig);
  crash_write_report_posix(sig, kind);
  _exit(128 + sig);
}

void mc_crash_install(void) {
  if (g_crash_installed) return;
  g_crash_installed = 1;
  crash_resolve_dir_posix();
  struct sigaction sa;
  memset(&sa, 0, sizeof(sa));
  sa.sa_handler = crash_signal_handler;
  sigemptyset(&sa.sa_mask);
  sa.sa_flags = SA_RESETHAND;
  sigaction(SIGABRT, &sa, NULL);
  sigaction(SIGSEGV, &sa, NULL);
  sigaction(SIGFPE, &sa, NULL);
  sigaction(SIGILL, &sa, NULL);
  sigaction(SIGBUS, &sa, NULL);
}

int32_t mc_crash_selftest(void) {
  crash_resolve_dir_posix();
  if (!g_crash_dir[0]) return 0;
  crash_write_report_posix(0, "selftest");
  return 1;
}

void mc_crash_test_av(void) {
  raise(SIGSEGV);
}

// ---- local time ----

int32_t mc_local_time(char *out, int32_t cap) {
  if (!out || cap < 24) return -1;
  time_t t = time(NULL);
  struct tm tmv;
  localtime_r(&t, &tmv);
  int p = 0;
  put_num_posix(out, &p, cap, (unsigned)(tmv.tm_year + 1900), 4);
  if (p < cap - 1) out[p++] = '-';
  put_num_posix(out, &p, cap, (unsigned)(tmv.tm_mon + 1), 2);
  if (p < cap - 1) out[p++] = '-';
  put_num_posix(out, &p, cap, (unsigned)tmv.tm_mday, 2);
  if (p < cap - 1) out[p++] = ' ';
  put_num_posix(out, &p, cap, (unsigned)tmv.tm_hour, 2);
  if (p < cap - 1) out[p++] = ':';
  put_num_posix(out, &p, cap, (unsigned)tmv.tm_min, 2);
  if (p < cap - 1) out[p++] = ':';
  put_num_posix(out, &p, cap, (unsigned)tmv.tm_sec, 2);
  out[p] = 0;
  return p;
}

// ---- secrets (POSIX obfuscation bound to machine + user) ----

static const char MC_HEX[] = "0123456789abcdef";
#define MC_SECRET_PREFIX "dpapi1:"

static int mc_hexval(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

static uint64_t mc_fnv(uint64_t h, const void *data, size_t n) {
  const uint8_t *p = (const uint8_t *)data;
  for (size_t i = 0; i < n; i++) {
    h ^= (uint64_t)p[i];
    h *= 1099511628211ULL;
  }
  return h;
}

static uint64_t mc_splitmix(uint64_t *x) {
  uint64_t z = (*x += 0x9E3779B97F4A7C15ULL);
  z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
  z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
  return z ^ (z >> 31);
}

static void mc_secret_key(uint8_t key[32]) {
  uint64_t h = 1469598103934665603ULL;
  const char *salt = "mooncoder-posix-secret-v1";
  h = mc_fnv(h, salt, strlen(salt));
  char mid[256];
  int n = 0;
  FILE *f = fopen("/etc/machine-id", "rb");
  if (!f) f = fopen("/var/lib/dbus/machine-id", "rb");
  if (f) {
    n = (int)fread(mid, 1, sizeof(mid) - 1, f);
    fclose(f);
  }
  if (n <= 0) {
    const char *host = getenv("HOSTNAME");
    if (!host) host = "localhost";
    n = (int)strlen(host);
    if (n > (int)sizeof(mid) - 1) n = (int)sizeof(mid) - 1;
    memcpy(mid, host, (size_t)n);
  }
  while (n > 0 && (mid[n - 1] == '\n' || mid[n - 1] == '\r')) n--;
  h = mc_fnv(h, mid, (size_t)n);
  h = mc_fnv(h, &(uid_t){getuid()}, sizeof(uid_t));
  h = mc_fnv(h, &(gid_t){getgid()}, sizeof(gid_t));
  for (int i = 0; i < 32; i++) {
    uint64_t x = h ^ ((uint64_t)i * 0x9E3779B97F4A7C15ULL);
    uint64_t v = mc_splitmix(&x);
    key[i] = (uint8_t)((v >> 24) & 0xFF);
    h = mc_fnv(h, &v, sizeof(v));
  }
}

static uint8_t mc_secret_ks(const uint8_t key[32], uint32_t idx) {
  uint64_t x = 0xD1B54A32D192ED03ULL ^ ((uint64_t)(idx / 8) * 0x9E3779B97F4A7C15ULL);
  for (int i = 0; i < 32; i++) {
    x ^= key[i];
    x *= 1099511628211ULL;
    x ^= x >> 29;
  }
  x = mc_splitmix(&x);
  return (uint8_t)((x >> ((idx % 8) * 8)) & 0xFF);
}

int32_t mc_secret_protect(const uint8_t *plain, int32_t plen, char *out, int32_t cap) {
  if (plen <= 0 || cap <= 0) return -1;
  uint8_t key[32];
  mc_secret_key(key);
  uint64_t h = 1469598103934665603ULL;
  h = mc_fnv(h, key, 32);
  h = mc_fnv(h, plain, (size_t)plen);
  uint32_t check = (uint32_t)(h ^ (h >> 32));
  int32_t prefix = (int32_t)strlen(MC_SECRET_PREFIX);
  int32_t payload = 4 + plen;
  int32_t need = prefix + payload * 2 + 1;
  if (need > cap) return -1;
  memcpy(out, MC_SECRET_PREFIX, (size_t)prefix);
  int32_t k = prefix;
  for (int i = 0; i < 4; i++) {
    uint8_t b = (uint8_t)((check >> (8 * i)) & 0xFF);
    out[k++] = MC_HEX[(b >> 4) & 0xF];
    out[k++] = MC_HEX[b & 0xF];
  }
  for (int32_t i = 0; i < plen; i++) {
    uint8_t b = (uint8_t)(plain[i] ^ mc_secret_ks(key, (uint32_t)i));
    out[k++] = MC_HEX[(b >> 4) & 0xF];
    out[k++] = MC_HEX[b & 0xF];
  }
  out[k] = 0;
  return k;
}

int32_t mc_secret_unprotect(const char *hex, int32_t hlen, char *out, int32_t cap) {
  if (hlen <= 0 || cap <= 0) return -1;
  int32_t prefix = (int32_t)strlen(MC_SECRET_PREFIX);
  if (hlen <= prefix) return -1;
  if (memcmp(hex, MC_SECRET_PREFIX, (size_t)prefix) != 0) return -1;
  int32_t nbytes = (hlen - prefix) / 2;
  if (nbytes < 5) return -1;
  uint8_t *buf = (uint8_t *)malloc((size_t)nbytes);
  if (!buf) return -1;
  for (int32_t i = 0; i < nbytes; i++) {
    int hi = mc_hexval(hex[prefix + i * 2]);
    int lo = mc_hexval(hex[prefix + i * 2 + 1]);
    if (hi < 0 || lo < 0) {
      free(buf);
      return -1;
    }
    buf[i] = (uint8_t)((hi << 4) | lo);
  }
  int32_t plen = nbytes - 4;
  if (plen + 1 > cap) {
    free(buf);
    return -1;
  }
  uint8_t *plain = (uint8_t *)malloc((size_t)plen);
  if (!plain) {
    free(buf);
    return -1;
  }
  uint8_t key[32];
  mc_secret_key(key);
  for (int32_t i = 0; i < plen; i++) {
    plain[i] = (uint8_t)(buf[4 + i] ^ mc_secret_ks(key, (uint32_t)i));
  }
  uint32_t stored = (uint32_t)buf[0] | ((uint32_t)buf[1] << 8) |
                    ((uint32_t)buf[2] << 16) | ((uint32_t)buf[3] << 24);
  uint64_t h = 1469598103934665603ULL;
  h = mc_fnv(h, key, 32);
  h = mc_fnv(h, plain, (size_t)plen);
  uint32_t check = (uint32_t)(h ^ (h >> 32));
  free(buf);
  if (check != stored) {
    free(plain);
    return -1;
  }
  memcpy(out, plain, (size_t)plen);
  out[plen] = 0;
  free(plain);
  return plen;
}

// ---- sockets (POSIX) ----

int32_t mc_ws_startup(void) {
  signal(SIGPIPE, SIG_IGN);
  return 0;
}

int64_t mc_ws_socket(int32_t af, int32_t kind, int32_t proto) {
  return (int64_t)socket(af, kind, proto);
}

int32_t mc_ws_bind(int64_t s, const uint8_t *addr, int32_t len) {
  return bind((int)s, (const struct sockaddr *)addr, (socklen_t)len);
}

int32_t mc_ws_listen(int64_t s, int32_t backlog) {
  return listen((int)s, backlog);
}

int64_t mc_ws_accept(int64_t s, uint8_t *addr, uint8_t *len_ptr) {
  struct sockaddr_storage ss;
  socklen_t sl = sizeof(ss);
  int c = accept((int)s, (struct sockaddr *)&ss, &sl);
  if (c >= 0) {
    if (addr) memcpy(addr, &ss, sl < 16 ? (size_t)sl : 16);
    if (len_ptr) {
      int32_t v = (int32_t)sl;
      memcpy(len_ptr, &v, 4);
    }
  }
  return (int64_t)c;
}

int32_t mc_ws_recv(int64_t s, uint8_t *buf, int32_t len, int32_t flags) {
  return (int32_t)recv((int)s, buf, (size_t)len, flags);
}

int32_t mc_ws_send(int64_t s, const uint8_t *buf, int32_t len, int32_t flags) {
  return (int32_t)send((int)s, buf, (size_t)len, flags);
}

int32_t mc_ws_close(int64_t s) {
  return close((int)s);
}

#endif
