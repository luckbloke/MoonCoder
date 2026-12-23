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
