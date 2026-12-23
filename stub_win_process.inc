// ---- process tree helpers (Windows) ----

// 创建 KILL_ON_JOB_CLOSE 作业对象：主进程退出或 job 句柄关闭时，内核自动清理
// 整棵进程树，避免 PowerShell 启动的 python/node/服务在超时或取消后残留。
static HANDLE mc_make_kill_job(void) {
  HANDLE job = CreateJobObjectW(NULL, NULL);
  if (!job) return NULL;
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION jeli;
  ZeroMemory(&jeli, sizeof(jeli));
  jeli.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
  if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation, &jeli,
                               sizeof(jeli))) {
    CloseHandle(job);
    return NULL;
  }
  return job;
}

// 递归结束 pid 及其全部后代（Job Object 不可用或按 PID 杀树时的兜底）。
static void mc_kill_tree_win(DWORD pid, int depth) {
  if (pid == 0 || depth > 32) return;
  HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snap != INVALID_HANDLE_VALUE) {
    PROCESSENTRY32W pe;
    ZeroMemory(&pe, sizeof(pe));
    pe.dwSize = (DWORD)sizeof(pe);
    if (Process32FirstW(snap, &pe)) {
      do {
        if (pe.th32ParentProcessID == pid && pe.th32ProcessID != pid) {
          mc_kill_tree_win(pe.th32ProcessID, depth + 1);
        }
      } while (Process32NextW(snap, &pe));
    }
    CloseHandle(snap);
  }
  if (pid == GetCurrentProcessId()) return;
  HANDLE h = OpenProcess(PROCESS_TERMINATE, FALSE, pid);
  if (h) {
    TerminateProcess(h, 1);
    CloseHandle(h);
  }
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
  HANDLE job = mc_make_kill_job();
  // 先挂起创建，绑定 Job 后再恢复，避免子进程在绑定前抢先派生子进程。
  BOOL ok = CreateProcessW(NULL, wcmd, NULL, NULL, TRUE,
                           CREATE_NO_WINDOW | CREATE_SUSPENDED, NULL, wcwd, &si,
                           &pi);
  DWORD err = GetLastError();
  CloseHandle(hOut);
  CloseHandle(hErr);
  if (hIn != INVALID_HANDLE_VALUE) CloseHandle(hIn);
  free(wcmd); free(wcwd); free(wout); free(werr);
  if (!ok) {
    if (job) CloseHandle(job);
    return -(int32_t)err;
  }
  if (job && !AssignProcessToJobObject(job, pi.hProcess)) {
    CloseHandle(job);
    job = NULL;
  }
  ResumeThread(pi.hThread);
  DWORD wait = WaitForSingleObject(pi.hProcess, timeout_ms > 0 ? (DWORD)timeout_ms : INFINITE);
  int32_t status = 0;
  if (wait == WAIT_TIMEOUT) {
    if (job) {
      TerminateJobObject(job, 1);
    } else {
      mc_kill_tree_win(pi.dwProcessId, 0);
    }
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
  // 正常退出后关闭 job 也会清理可能残留的子孙进程。
  if (job) CloseHandle(job);
  return status;
}

// ---- background jobs ----

#define MC_BG_MAX 32
typedef struct {
  int used;
  int finished;
  HANDLE h;
  HANDLE job;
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
  HANDLE job = mc_make_kill_job();
  BOOL ok = CreateProcessW(NULL, wcmd, NULL, NULL, TRUE,
                           CREATE_NO_WINDOW | CREATE_SUSPENDED, NULL, wcwd, &si,
                           &pi);
  DWORD err = GetLastError();
  CloseHandle(hOut);
  CloseHandle(hErr);
  if (hIn != INVALID_HANDLE_VALUE) CloseHandle(hIn);
  free(wcmd); free(wcwd); free(wout); free(werr);
  if (!ok) {
    if (job) CloseHandle(job);
    return -(int64_t)err;
  }
  if (job && !AssignProcessToJobObject(job, pi.hProcess)) {
    CloseHandle(job);
    job = NULL;
  }
  ResumeThread(pi.hThread);
  CloseHandle(pi.hThread);
  g_bg[slot].used = 1;
  g_bg[slot].finished = 0;
  g_bg[slot].h = pi.hProcess;
  g_bg[slot].job = job;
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
  // 主进程结束后关闭 job，清理仍挂在作业里的子孙进程。
  if (e->job) {
    CloseHandle(e->job);
    e->job = NULL;
  }
  return (int32_t)code;
}

int32_t mc_bg_kill(int64_t slot) {
  if (slot < 1 || slot > MC_BG_MAX) return -1;
  mc_bg_entry *e = &g_bg[slot - 1];
  if (!e->used) return -1;
  if (!e->finished) {
    if (e->job) {
      TerminateJobObject(e->job, 1);
    } else {
      mc_kill_tree_win(e->pid, 0);
    }
    TerminateProcess(e->h, 1);
    WaitForSingleObject(e->h, 5000);
    e->finished = 1;
    e->exit_code = 1;
    if (e->job) {
      CloseHandle(e->job);
      e->job = NULL;
    }
  }
  return 0;
}

int32_t mc_bg_close(int64_t slot) {
  if (slot < 1 || slot > MC_BG_MAX) return -1;
  mc_bg_entry *e = &g_bg[slot - 1];
  if (!e->used) return -1;
  // 关闭 job 会按 KILL_ON_JOB_CLOSE 结束仍存活的整个进程树。
  if (e->job) CloseHandle(e->job);
  if (e->h) CloseHandle(e->h);
  ZeroMemory(e, sizeof(*e));
  return 0;
}

// 递归结束指定 PID 及其全部后代（异步 @process 取消路径通过 FFI 调用）。
int32_t mc_kill_tree(int32_t pid) {
  if (pid <= 0) return -1;
  mc_kill_tree_win((DWORD)pid, 0);
  return 0;
}

int32_t mc_sleep_ms(int32_t ms) {
  if (ms > 0) Sleep((DWORD)ms);
  return 0;
}
