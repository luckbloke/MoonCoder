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
