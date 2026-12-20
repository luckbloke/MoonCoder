// Cross-platform desktop native stubs for shared UI.
//
// Windows: Win32 locks / wake message / comdlg32 file dialog / imm32 caret /
//          icon setup on the main window.
// POSIX:   pthread mutex locks, no-op wake (dispatch polls with a 16ms cap),
//          zenity/kdialog file picker, no IME caret, no-op icon setup.

#ifdef _WIN32

#include <windows.h>
#include <stdint.h>
#include <string.h>

#pragma comment(lib, "user32.lib")

// ---- Locks (integration event queue / integration history) ----
static SRWLOCK g_event_lock = SRWLOCK_INIT;
static SRWLOCK g_hist_lock = SRWLOCK_INIT;

void mc_event_lock(void) { AcquireSRWLockExclusive(&g_event_lock); }
void mc_event_unlock(void) { ReleaseSRWLockExclusive(&g_event_lock); }
void mc_hist_lock(void) { AcquireSRWLockExclusive(&g_hist_lock); }
void mc_hist_unlock(void) { ReleaseSRWLockExclusive(&g_hist_lock); }

// ---- UI wake ----
static volatile LONG g_ui_thread_id = 0;

void mc_ui_bind_wake(void) {
  g_ui_thread_id = (LONG)GetCurrentThreadId();
}

void mc_ui_wake(void) {
  LONG tid = g_ui_thread_id;
  if (tid != 0) {
    PostThreadMessageW((DWORD)tid, WM_NULL, 0, 0);
  }
}

// ---- File picker dialog via dynamically loaded comdlg32 ----
typedef int(__stdcall *GetOpenFileNameW_fn)(void *);

int32_t desktop_open_file_dialog(uint16_t *out, int32_t out_chars) {
  HMODULE m = LoadLibraryW(L"comdlg32.dll");
  if (!m)
    return 0;
  GetOpenFileNameW_fn fn =
      (GetOpenFileNameW_fn)(void *)GetProcAddress(m, "GetOpenFileNameW");
  if (!fn)
    return 0;
  static wchar_t file[2048];
  file[0] = 0;
  static wchar_t filter[] = L"All Files\0*.*\0\0";
  OPENFILENAMEW ofn;
  memset(&ofn, 0, sizeof(ofn));
  ofn.lStructSize = sizeof(ofn);
  ofn.hwndOwner = NULL;
  ofn.lpstrFilter = filter;
  ofn.lpstrFile = file;
  ofn.nMaxFile = 2048;
  ofn.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_HIDEREADONLY;
  if (!fn(&ofn))
    return 0;
  int32_t i = 0;
  while (i + 1 < out_chars && file[i]) {
    out[i] = (uint16_t)file[i];
    i++;
  }
  out[i] = 0;
  return 1;
}

// ---- IME candidate/composition window positioning via imm32 ----
typedef HIMC(WINAPI *ImmGetContext_fn)(HWND);
typedef BOOL(WINAPI *ImmSetCompositionWindow_fn)(HIMC, void *);
typedef BOOL(WINAPI *ImmSetCandidateWindow_fn)(HIMC, void *);
typedef BOOL(WINAPI *ImmReleaseContext_fn)(HWND, HIMC);

int32_t desktop_ime_set_caret(int64_t hwnd, int32_t x, int32_t y) {
  static HMODULE imm = NULL;
  static int32_t tried = 0;
  static ImmGetContext_fn get_ctx = NULL;
  static ImmSetCompositionWindow_fn set_comp = NULL;
  static ImmSetCandidateWindow_fn set_cand = NULL;
  static ImmReleaseContext_fn release_ctx = NULL;
  if (!tried) {
    tried = 1;
    imm = LoadLibraryW(L"imm32.dll");
    if (!imm)
      return -1;
    get_ctx = (ImmGetContext_fn)(void *)GetProcAddress(imm, "ImmGetContext");
    set_comp = (ImmSetCompositionWindow_fn)(void *)GetProcAddress(
        imm, "ImmSetCompositionWindow");
    set_cand = (ImmSetCandidateWindow_fn)(void *)GetProcAddress(
        imm, "ImmSetCandidateWindow");
    release_ctx = (ImmReleaseContext_fn)(void *)GetProcAddress(
        imm, "ImmReleaseContext");
    if (!get_ctx || !set_comp || !set_cand || !release_ctx)
      return -1;
  }
  if (!hwnd || !get_ctx || !set_comp || !set_cand || !release_ctx)
    return -1;
  HIMC himc = get_ctx((HWND)(uintptr_t)hwnd);
  if (!himc)
    return 0;
  uint32_t comp[4];
  comp[0] = 2;             // dwStyle = CFS_POINT
  comp[1] = (uint32_t)x;   // pt.x
  comp[2] = (uint32_t)y;   // pt.y
  comp[3] = 0;
  int32_t ok1 = set_comp(himc, comp);
  uint32_t cand[6];
  cand[0] = 0;             // dwIndex
  cand[1] = 2;             // dwStyle = CFS_CANDIDATEPOS
  cand[2] = (uint32_t)x;
  cand[3] = (uint32_t)y;
  cand[4] = 0;
  cand[5] = 0;
  int32_t ok2 = set_cand(himc, cand);
  release_ctx((HWND)(uintptr_t)hwnd, himc);
  return (ok1 && ok2) ? 1 : 0;
}

// ---- Window/taskbar icon application ----
static int64_t g_desktop_hwnd = 0;

int32_t mc_desktop_apply_icon(void) {
  HWND hwnd = FindWindowW(NULL, L"mooncoder desktop");
  if (!hwnd)
    return 0;
  g_desktop_hwnd = (int64_t)(uintptr_t)hwnd;
  HINSTANCE hinst = GetModuleHandleW(NULL);
  HICON hbig = (HICON)LoadImageW(hinst, (LPCWSTR)1, IMAGE_ICON, 32, 32,
                                 LR_DEFAULTSIZE);
  HICON hsmall = (HICON)LoadImageW(hinst, (LPCWSTR)1, IMAGE_ICON, 16, 16,
                                   LR_DEFAULTSIZE);
  if (!hbig && !hsmall)
    return 1;
  if (hbig)
    SendMessageW(hwnd, WM_SETICON, ICON_BIG, (LPARAM)hbig);
  if (hsmall)
    SendMessageW(hwnd, WM_SETICON, ICON_SMALL, (LPARAM)hsmall);
  return 1;
}

int64_t mc_desktop_current_hwnd(void) { return g_desktop_hwnd; }

#else /* POSIX */

#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// ---- Locks ----
static pthread_mutex_t g_event_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_hist_lock = PTHREAD_MUTEX_INITIALIZER;

void mc_event_lock(void) { pthread_mutex_lock(&g_event_lock); }
void mc_event_unlock(void) { pthread_mutex_unlock(&g_event_lock); }
void mc_hist_lock(void) { pthread_mutex_lock(&g_hist_lock); }
void mc_hist_unlock(void) { pthread_mutex_unlock(&g_hist_lock); }

// ---- UI wake ----
// The gpui x11 host requires wake calls from its owner thread, while the
// runtime invokes this callback from its waiter thread. The shared loop caps
// dispatch waits at 16ms on POSIX, so wake is intentionally a no-op.
void mc_ui_bind_wake(void) {}
void mc_ui_wake(void) {}

// ---- File picker dialog via zenity or kdialog ----
static int32_t utf8_to_utf16le(const char *src, uint16_t *out,
                               int32_t out_chars) {
  int32_t n = 0;
  const unsigned char *p = (const unsigned char *)src;
  while (*p) {
    uint32_t cp;
    if (*p < 0x80) {
      cp = *p++;
    } else if ((*p & 0xE0) == 0xC0 && (p[1] & 0xC0) == 0x80) {
      cp = ((uint32_t)(p[0] & 0x1F) << 6) | (uint32_t)(p[1] & 0x3F);
      p += 2;
    } else if ((*p & 0xF0) == 0xE0 && (p[1] & 0xC0) == 0x80 &&
               (p[2] & 0xC0) == 0x80) {
      cp = ((uint32_t)(p[0] & 0x0F) << 12) |
           ((uint32_t)(p[1] & 0x3F) << 6) | (uint32_t)(p[2] & 0x3F);
      p += 3;
    } else if ((*p & 0xF8) == 0xF0 && (p[1] & 0xC0) == 0x80 &&
               (p[2] & 0xC0) == 0x80 && (p[3] & 0xC0) == 0x80) {
      cp = ((uint32_t)(p[0] & 0x07) << 18) |
           ((uint32_t)(p[1] & 0x3F) << 12) |
           ((uint32_t)(p[2] & 0x3F) << 6) | (uint32_t)(p[3] & 0x3F);
      p += 4;
    } else {
      cp = 0xFFFD;
      p++;
    }
    if (cp <= 0xFFFF) {
      if (n + 1 >= out_chars)
        return 0;
      out[n++] = (uint16_t)cp;
    } else {
      if (n + 2 >= out_chars)
        return 0;
      cp -= 0x10000;
      out[n++] = (uint16_t)(0xD800 + (cp >> 10));
      out[n++] = (uint16_t)(0xDC00 + (cp & 0x3FF));
    }
  }
  out[n] = 0;
  return n;
}

static int32_t run_picker(const char *cmd, uint16_t *out, int32_t out_chars) {
  FILE *fp = popen(cmd, "r");
  if (!fp)
    return 0;
  char buf[4096];
  size_t n = 0;
  while (n + 1 < sizeof(buf)) {
    int c = fgetc(fp);
    if (c == EOF || c == '\n')
      break;
    buf[n++] = (char)c;
  }
  buf[n] = 0;
  int status = pclose(fp);
  if (status != 0 || n == 0)
    return 0;
  return utf8_to_utf16le(buf, out, out_chars) > 0 ? 1 : 0;
}

int32_t desktop_open_file_dialog(uint16_t *out, int32_t out_chars) {
  if (!out || out_chars <= 0)
    return 0;
  const char *zenity = "zenity --file-selection --title=\"Select File\" 2>/dev/null";
  const char *kdialog = "kdialog --getopenfilename \"$HOME\" 2>/dev/null";
  if (access("/usr/bin/zenity", X_OK) == 0 || access("/bin/zenity", X_OK) == 0)
    return run_picker(zenity, out, out_chars);
  if (access("/usr/bin/kdialog", X_OK) == 0 ||
      access("/bin/kdialog", X_OK) == 0)
    return run_picker(kdialog, out, out_chars);
  return 0;
}

int32_t desktop_ime_set_caret(int64_t hwnd, int32_t x, int32_t y) {
  (void)hwnd;
  (void)x;
  (void)y;
  return -1;
}

int32_t mc_desktop_apply_icon(void) { return 1; }

int64_t mc_desktop_current_hwnd(void) { return 0; }

#endif
