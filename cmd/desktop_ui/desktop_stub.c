// Cross-platform desktop native stubs for shared UI.
//
// Windows: Win32 locks / wake message / comdlg32 file dialog / imm32 caret /
//          icon setup on the main window.
// POSIX:   pthread mutex locks, no-op wake (dispatch polls with a 16ms cap),
//          zenity/kdialog file picker, no IME caret, no-op icon setup.

#ifdef _WIN32

#define COBJMACROS
#include <windows.h>
#include <objbase.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>
#include "webview2/WebView2.h"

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

// ---- Horizontal resize cursor (IDC_SIZEWE = 32644) ----
// gpui's Cursor enum only maps Arrow/PointingHand/Text; the workspace panel
// splitter needs the system horizontal-resize cursor.
int32_t desktop_set_hresize_cursor(int64_t hwnd, int32_t on) {
  (void)hwnd;
  HCURSOR cur = LoadCursorW(
      NULL, on ? MAKEINTRESOURCEW(32644) : MAKEINTRESOURCEW(32512));
  if (!cur)
    return 0;
  SetCursor(cur);
  return 1;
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

// ---- Embedded WebView2 browser (overlay child HWND on the gpui window) ----
// Loader API is resolved dynamically from WebView2Loader.dll (shipped next to
// the exe) so builds still work without the runtime / SDK link libraries.

typedef HRESULT(WINAPI *WvCreateEnvWithOptions_fn)(
    PCWSTR, PCWSTR, ICoreWebView2EnvironmentOptions *,
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *);
typedef HRESULT(WINAPI *WvGetVersion_fn)(PCWSTR, LPWSTR *);
typedef void(WINAPI *WvCoTaskMemFree_fn)(LPVOID);
typedef HRESULT(WINAPI *WvCoInitializeEx_fn)(LPVOID, DWORD);

static HMODULE g_wv2_loader = NULL;
static int g_wv2_tried = 0;
static int g_wv2_available = 0;
static WvCreateEnvWithOptions_fn g_wv2_create_env = NULL;
static WvGetVersion_fn g_wv2_get_version = NULL;
static WvCoTaskMemFree_fn g_wv2_co_free = NULL;
static int g_wv_ole_init_done = 0;

static ICoreWebView2Environment *g_wv_env = NULL;
static ICoreWebView2Controller *g_wv_controller = NULL;
static ICoreWebView2 *g_wv_webview = NULL;
static int g_wv_state = 0; // 0 none, 1 creating, 2 ready, 3 failed
static int g_wv_visible = 0;
static int g_wv_loading = 0;
static int g_wv_can_back = 0;
static int g_wv_can_forward = 0;
static int g_wv_bg_rgb = 0xffffff;
static RECT g_wv_bounds_rect;
static char g_wv_url[4096];
static char g_wv_title[1024];
static char g_wv_pending_url[4096];
static int g_wv_pending_nav = 0;
static int g_wv_pending_focus = 0;
static int g_wv_applied_bounds = 0;
static RECT g_wv_applied_rect;
static int g_wv_applied_visible = -1;
static int g_wv_applied_bg = -1;
static wchar_t g_wv_user_data[1024];

static const GUID g_wv_iid_unknown = {
    0x00000000, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}};
static const GUID g_wv_iid_env_done = {
    0x4e8a3389, 0xc9d8, 0x4bd2, {0xb6, 0xb5, 0x12, 0x4f, 0xee, 0x6c, 0xc1, 0x4d}};
static const GUID g_wv_iid_ctrl_done = {
    0x6c4819f3, 0xc9b7, 0x4260, {0x81, 0x27, 0xc9, 0xf5, 0xbd, 0xe7, 0xf6, 0x8c}};
static const GUID g_wv_iid_nav_start = {
    0x9adbe429, 0xf36d, 0x432b, {0x9d, 0xdc, 0xf8, 0x88, 0x1f, 0xbd, 0x76, 0xe3}};
static const GUID g_wv_iid_nav_done = {
    0xd33a35bf, 0x1c49, 0x4f98, {0x93, 0xab, 0x00, 0x6e, 0x05, 0x33, 0xfe, 0x1c}};
static const GUID g_wv_iid_source_changed = {
    0x3c067f9f, 0x5388, 0x4772, {0x8b, 0x48, 0x79, 0xf7, 0xef, 0x1a, 0xb3, 0x7c}};
static const GUID g_wv_iid_title_changed = {
    0xf5f2b923, 0x953e, 0x4042, {0x9f, 0x95, 0xf3, 0xa1, 0x18, 0xe1, 0xaf, 0xd4}};
static const GUID g_wv_iid_history_changed = {
    0xc79a420c, 0xefd9, 0x4058, {0x92, 0x95, 0x3e, 0x8b, 0x4b, 0xca, 0xb6, 0x45}};
static const GUID g_wv_iid_new_window = {
    0xd4c185fe, 0xc81c, 0x4989, {0x97, 0xaf, 0x2d, 0x3f, 0xa7, 0xab, 0x56, 0x51}};
static const GUID g_wv_iid_process_failed = {
    0x79e0aea4, 0x990b, 0x42d9, {0xaa, 0x1d, 0x0f, 0xcc, 0x2e, 0x5b, 0xc7, 0xf1}};
static const GUID g_wv_iid_controller2 = {
    0xc979903e, 0xd4ca, 0x4228, {0x92, 0xeb, 0x47, 0xee, 0x3f, 0xa9, 0x6e, 0xab}};

typedef struct WvEnvObj {
  ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandlerVtbl *lpVtbl;
} WvEnvObj;
typedef struct WvCtrlObj {
  ICoreWebView2CreateCoreWebView2ControllerCompletedHandlerVtbl *lpVtbl;
} WvCtrlObj;
typedef struct WvNavStartObj {
  ICoreWebView2NavigationStartingEventHandlerVtbl *lpVtbl;
} WvNavStartObj;
typedef struct WvNavDoneObj {
  ICoreWebView2NavigationCompletedEventHandlerVtbl *lpVtbl;
} WvNavDoneObj;
typedef struct WvSourceObj {
  ICoreWebView2SourceChangedEventHandlerVtbl *lpVtbl;
} WvSourceObj;
typedef struct WvTitleObj {
  ICoreWebView2DocumentTitleChangedEventHandlerVtbl *lpVtbl;
} WvTitleObj;
typedef struct WvHistoryObj {
  ICoreWebView2HistoryChangedEventHandlerVtbl *lpVtbl;
} WvHistoryObj;
typedef struct WvNewWindowObj {
  ICoreWebView2NewWindowRequestedEventHandlerVtbl *lpVtbl;
} WvNewWindowObj;
typedef struct WvProcFailedObj {
  ICoreWebView2ProcessFailedEventHandlerVtbl *lpVtbl;
} WvProcFailedObj;

static WvEnvObj g_wv_env_obj;
static WvCtrlObj g_wv_ctrl_obj;
static WvNavStartObj g_wv_nav_start_obj;
static WvNavDoneObj g_wv_nav_done_obj;
static WvSourceObj g_wv_source_obj;
static WvTitleObj g_wv_title_obj;
static WvHistoryObj g_wv_history_obj;
static WvNewWindowObj g_wv_new_window_obj;
static WvProcFailedObj g_wv_proc_failed_obj;

static HMODULE wv_ole_module(void) {
  static HMODULE ole = NULL;
  static int tried = 0;
  if (!tried) {
    tried = 1;
    ole = GetModuleHandleW(L"ole32.dll");
    if (!ole)
      ole = LoadLibraryW(L"ole32.dll");
  }
  return ole;
}

static void wv_co_free(LPVOID p) {
  if (!p)
    return;
  if (!g_wv2_co_free) {
    HMODULE ole = wv_ole_module();
    if (ole)
      g_wv2_co_free = (WvCoTaskMemFree_fn)(void *)GetProcAddress(ole, "CoTaskMemFree");
  }
  if (g_wv2_co_free)
    g_wv2_co_free(p);
}

static void wv_ole_init(void) {
  if (g_wv_ole_init_done)
    return;
  g_wv_ole_init_done = 1;
  HMODULE ole = wv_ole_module();
  if (!ole)
    return;
  WvCoInitializeEx_fn init_fn =
      (WvCoInitializeEx_fn)(void *)GetProcAddress(ole, "CoInitializeEx");
  if (init_fn)
    init_fn(NULL, 0x2 /* COINIT_APARTMENTTHREADED */);
  if (!g_wv2_co_free)
    g_wv2_co_free = (WvCoTaskMemFree_fn)(void *)GetProcAddress(ole, "CoTaskMemFree");
}

static void wv_copy_wide_to_utf8(char *dst, int cap, LPCWSTR src) {
  if (!dst || cap <= 0)
    return;
  dst[0] = 0;
  if (!src || !src[0])
    return;
  int n = WideCharToMultiByte(CP_UTF8, 0, src, -1, dst, cap, NULL, NULL);
  if (n <= 0)
    dst[0] = 0;
  else
    dst[cap - 1] = 0;
}

static void wv_refresh_url(void) {
  if (!g_wv_webview)
    return;
  LPWSTR uri = NULL;
  if (SUCCEEDED(ICoreWebView2_get_Source(g_wv_webview, &uri)) && uri) {
    wv_copy_wide_to_utf8(g_wv_url, (int)sizeof(g_wv_url), uri);
    wv_co_free(uri);
  }
}

static void wv_refresh_title(void) {
  if (!g_wv_webview)
    return;
  LPWSTR title = NULL;
  if (SUCCEEDED(ICoreWebView2_get_DocumentTitle(g_wv_webview, &title)) &&
      title) {
    wv_copy_wide_to_utf8(g_wv_title, (int)sizeof(g_wv_title), title);
    wv_co_free(title);
  }
}

static void wv_refresh_nav(void) {
  if (!g_wv_webview)
    return;
  BOOL can_back = FALSE;
  BOOL can_forward = FALSE;
  if (SUCCEEDED(ICoreWebView2_get_CanGoBack(g_wv_webview, &can_back)))
    g_wv_can_back = can_back ? 1 : 0;
  if (SUCCEEDED(ICoreWebView2_get_CanGoForward(g_wv_webview, &can_forward)))
    g_wv_can_forward = can_forward ? 1 : 0;
}

static int wv_navigate_utf8(const char *url) {
  if (!url || !url[0])
    return 0;
  if (g_wv_state == 2 && g_wv_webview) {
    wchar_t wide[4096];
    int n = MultiByteToWideChar(CP_UTF8, 0, url, -1, wide, 4096);
    if (n <= 0)
      return 0;
    g_wv_loading = 1;
    ICoreWebView2_Navigate(g_wv_webview, wide);
    return 1;
  }
  size_t len = strlen(url);
  if (len >= sizeof(g_wv_pending_url))
    len = sizeof(g_wv_pending_url) - 1;
  memcpy(g_wv_pending_url, url, len);
  g_wv_pending_url[len] = 0;
  g_wv_pending_nav = 1;
  g_wv_loading = 1;
  return 0;
}

static void wv_apply_background(void) {
  if (!g_wv_controller)
    return;
  ICoreWebView2Controller2 *c2 = NULL;
  if (SUCCEEDED(ICoreWebView2Controller_QueryInterface(
          g_wv_controller, &g_wv_iid_controller2, (void **)&c2)) &&
      c2) {
    COREWEBVIEW2_COLOR col;
    col.A = 255;
    col.R = (BYTE)((g_wv_bg_rgb >> 16) & 0xFF);
    col.G = (BYTE)((g_wv_bg_rgb >> 8) & 0xFF);
    col.B = (BYTE)(g_wv_bg_rgb & 0xFF);
    ICoreWebView2Controller2_put_DefaultBackgroundColor(c2, col);
    ICoreWebView2Controller2_Release(c2);
    g_wv_applied_bg = g_wv_bg_rgb;
  }
}

static void wv_push_controller(int force) {
  if (!g_wv_controller)
    return;
  if (force || !g_wv_applied_bounds ||
      memcmp(&g_wv_applied_rect, &g_wv_bounds_rect, sizeof(RECT)) != 0) {
    ICoreWebView2Controller_put_Bounds(g_wv_controller, g_wv_bounds_rect);
    g_wv_applied_rect = g_wv_bounds_rect;
    g_wv_applied_bounds = 1;
  }
  if (force || g_wv_applied_visible != g_wv_visible) {
    if (!g_wv_visible && g_wv_applied_visible == 1) {
      HWND parent = (HWND)(uintptr_t)g_desktop_hwnd;
      HWND f = GetFocus();
      if (parent && f && f != parent && IsChild(parent, f))
        SetFocus(parent);
    }
    ICoreWebView2Controller_put_IsVisible(g_wv_controller,
                                          g_wv_visible ? TRUE : FALSE);
    g_wv_applied_visible = g_wv_visible;
  }
  if (force || g_wv_applied_bg != g_wv_bg_rgb)
    wv_apply_background();
}

// 在候选目录下创建 mooncoder\webview2 并做一次真实的读写探针：受限环境
// （受限令牌 / 重定向 / 只读安装目录）下 CreateDirectory 或锁文件会失败，
// WebView2 随后会以 ProcessSingleton 失败崩溃，因此必须选一个真正可写的目录。
static int wv_prepare_user_data(const wchar_t *base) {
  if (!base || !base[0])
    return 0;
  wchar_t dir[1024];
  lstrcpynW(dir, base, 1024);
  size_t len = wcslen(dir);
  if (len > 0 && len + 1 < 1024 && dir[len - 1] != L'\\' && dir[len - 1] != L'/') {
    dir[len] = L'\\';
    dir[len + 1] = 0;
  }
  if (lstrlenW(dir) + 64 >= 1024)
    return 0;
  lstrcatW(dir, L"mooncoder");
  CreateDirectoryW(dir, NULL);
  lstrcatW(dir, L"\\webview2");
  CreateDirectoryW(dir, NULL);
  wchar_t probe[1024];
  lstrcpynW(probe, dir, 1024);
  if (lstrlenW(probe) + 48 >= 1024)
    return 0;
  wchar_t suffix[48];
  swprintf(suffix, 48, L"\\probe_%lu.tmp", (unsigned long)GetCurrentProcessId());
  lstrcatW(probe, suffix);
  HANDLE h = CreateFileW(probe, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS,
                         FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE,
                         NULL);
  if (h == INVALID_HANDLE_VALUE)
    return 0;
  DWORD wr = 0;
  BOOL ok = WriteFile(h, "x", 1, &wr, NULL);
  CloseHandle(h);
  if (!ok || wr != 1)
    return 0;
  lstrcpynW(g_wv_user_data, dir, 1024);
  return 1;
}

static void wv_build_user_data_dir(void) {
  wchar_t cand[1024];
  int chosen = 0;
  DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", cand, 1024);
  if (n > 0 && n < 1024 && wv_prepare_user_data(cand))
    chosen = 1;
  if (!chosen) {
    n = GetTempPathW(1024, cand);
    if (n > 0 && n < 1024 && wv_prepare_user_data(cand))
      chosen = 1;
  }
  if (!chosen) {
    n = GetModuleFileNameW(NULL, cand, 1024);
    if (n > 0 && n < 1024) {
      wchar_t *slash = wcsrchr(cand, L'\\');
      if (slash) {
        slash[1] = 0;
        if (wv_prepare_user_data(cand))
          chosen = 1;
      }
    }
  }
  if (!chosen) {
    if (wv_prepare_user_data(L"."))
      chosen = 1;
  }
  if (!chosen) {
    lstrcpynW(g_wv_user_data, L"mooncoder-webview2", 1024);
  }
}

#define WV_HANDLER_BASE(Prefix, Iface, GuidVar)                              \
  static HRESULT STDMETHODCALLTYPE Prefix##_QueryInterface(                  \
      Iface *This, REFIID riid, void **ppvObject) {                          \
    (void)This;                                                              \
    if (!ppvObject)                                                          \
      return E_POINTER;                                                      \
    if (riid && (memcmp(riid, &GuidVar, sizeof(GUID)) == 0 ||                \
                 memcmp(riid, &g_wv_iid_unknown, sizeof(GUID)) == 0)) {      \
      *ppvObject = (void *)This;                                             \
      return S_OK;                                                           \
    }                                                                        \
    *ppvObject = NULL;                                                       \
    return E_NOINTERFACE;                                                    \
  }                                                                          \
  static ULONG STDMETHODCALLTYPE Prefix##_AddRef(Iface *This) {              \
    (void)This;                                                              \
    return 1;                                                                \
  }                                                                          \
  static ULONG STDMETHODCALLTYPE Prefix##_Release(Iface *This) {             \
    (void)This;                                                              \
    return 1;                                                                \
  }

WV_HANDLER_BASE(wv_env,
                ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler,
                g_wv_iid_env_done)
WV_HANDLER_BASE(wv_ctrl,
                ICoreWebView2CreateCoreWebView2ControllerCompletedHandler,
                g_wv_iid_ctrl_done)
WV_HANDLER_BASE(wv_nav_start, ICoreWebView2NavigationStartingEventHandler,
                g_wv_iid_nav_start)
WV_HANDLER_BASE(wv_nav_done, ICoreWebView2NavigationCompletedEventHandler,
                g_wv_iid_nav_done)
WV_HANDLER_BASE(wv_source, ICoreWebView2SourceChangedEventHandler,
                g_wv_iid_source_changed)
WV_HANDLER_BASE(wv_title, ICoreWebView2DocumentTitleChangedEventHandler,
                g_wv_iid_title_changed)
WV_HANDLER_BASE(wv_history, ICoreWebView2HistoryChangedEventHandler,
                g_wv_iid_history_changed)
WV_HANDLER_BASE(wv_new_window, ICoreWebView2NewWindowRequestedEventHandler,
                g_wv_iid_new_window)
WV_HANDLER_BASE(wv_proc_failed, ICoreWebView2ProcessFailedEventHandler,
                g_wv_iid_process_failed)

static HRESULT STDMETHODCALLTYPE wv_nav_start_Invoke(
    ICoreWebView2NavigationStartingEventHandler *This,
    ICoreWebView2 *sender, ICoreWebView2NavigationStartingEventArgs *args) {
  (void)This;
  (void)sender;
  g_wv_loading = 1;
  if (args) {
    LPWSTR uri = NULL;
    if (SUCCEEDED(ICoreWebView2NavigationStartingEventArgs_get_Uri(args, &uri)) &&
        uri) {
      wv_copy_wide_to_utf8(g_wv_url, (int)sizeof(g_wv_url), uri);
      wv_co_free(uri);
    }
  }
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE wv_nav_done_Invoke(
    ICoreWebView2NavigationCompletedEventHandler *This,
    ICoreWebView2 *sender, ICoreWebView2NavigationCompletedEventArgs *args) {
  (void)This;
  (void)sender;
  (void)args;
  g_wv_loading = 0;
  wv_refresh_url();
  wv_refresh_title();
  wv_refresh_nav();
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE wv_source_Invoke(
    ICoreWebView2SourceChangedEventHandler *This, ICoreWebView2 *sender,
    ICoreWebView2SourceChangedEventArgs *args) {
  (void)This;
  (void)sender;
  (void)args;
  wv_refresh_url();
  wv_refresh_nav();
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE wv_title_Invoke(
    ICoreWebView2DocumentTitleChangedEventHandler *This,
    ICoreWebView2 *sender, IUnknown *args) {
  (void)This;
  (void)sender;
  (void)args;
  wv_refresh_title();
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE wv_history_Invoke(
    ICoreWebView2HistoryChangedEventHandler *This, ICoreWebView2 *sender,
    IUnknown *args) {
  (void)This;
  (void)sender;
  (void)args;
  wv_refresh_nav();
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE wv_new_window_Invoke(
    ICoreWebView2NewWindowRequestedEventHandler *This,
    ICoreWebView2 *sender, ICoreWebView2NewWindowRequestedEventArgs *args) {
  (void)This;
  (void)sender;
  if (!args)
    return S_OK;
  LPWSTR uri = NULL;
  if (SUCCEEDED(ICoreWebView2NewWindowRequestedEventArgs_get_Uri(args, &uri)) &&
      uri) {
    if (g_wv_webview && uri[0]) {
      g_wv_loading = 1;
      ICoreWebView2_Navigate(g_wv_webview, uri);
    }
    wv_copy_wide_to_utf8(g_wv_url, (int)sizeof(g_wv_url), uri);
    wv_co_free(uri);
  }
  ICoreWebView2NewWindowRequestedEventArgs_put_Handled(args, TRUE);
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE wv_proc_failed_Invoke(
    ICoreWebView2ProcessFailedEventHandler *This,
    ICoreWebView2 *sender, ICoreWebView2ProcessFailedEventArgs *args) {
  (void)This;
  (void)sender;
  (void)args;
  g_wv_loading = 0;
  g_wv_state = 3;
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE wv_env_Invoke(
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *This,
    HRESULT errorCode, ICoreWebView2Environment *result);
static HRESULT STDMETHODCALLTYPE wv_ctrl_Invoke(
    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *This,
    HRESULT errorCode, ICoreWebView2Controller *result);

static ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandlerVtbl
    g_wv_env_vtbl = {wv_env_QueryInterface, wv_env_AddRef, wv_env_Release,
                     wv_env_Invoke};
static ICoreWebView2CreateCoreWebView2ControllerCompletedHandlerVtbl
    g_wv_ctrl_vtbl = {wv_ctrl_QueryInterface, wv_ctrl_AddRef, wv_ctrl_Release,
                      wv_ctrl_Invoke};
static ICoreWebView2NavigationStartingEventHandlerVtbl g_wv_nav_start_vtbl = {
    wv_nav_start_QueryInterface, wv_nav_start_AddRef, wv_nav_start_Release,
    wv_nav_start_Invoke};
static ICoreWebView2NavigationCompletedEventHandlerVtbl g_wv_nav_done_vtbl = {
    wv_nav_done_QueryInterface, wv_nav_done_AddRef, wv_nav_done_Release,
    wv_nav_done_Invoke};
static ICoreWebView2SourceChangedEventHandlerVtbl g_wv_source_vtbl = {
    wv_source_QueryInterface, wv_source_AddRef, wv_source_Release,
    wv_source_Invoke};
static ICoreWebView2DocumentTitleChangedEventHandlerVtbl g_wv_title_vtbl = {
    wv_title_QueryInterface, wv_title_AddRef, wv_title_Release,
    wv_title_Invoke};
static ICoreWebView2HistoryChangedEventHandlerVtbl g_wv_history_vtbl = {
    wv_history_QueryInterface, wv_history_AddRef, wv_history_Release,
    wv_history_Invoke};
static ICoreWebView2NewWindowRequestedEventHandlerVtbl g_wv_new_window_vtbl = {
    wv_new_window_QueryInterface, wv_new_window_AddRef, wv_new_window_Release,
    wv_new_window_Invoke};
static ICoreWebView2ProcessFailedEventHandlerVtbl g_wv_proc_failed_vtbl = {
    wv_proc_failed_QueryInterface, wv_proc_failed_AddRef,
    wv_proc_failed_Release, wv_proc_failed_Invoke};

static HRESULT STDMETHODCALLTYPE wv_ctrl_Invoke(
    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *This,
    HRESULT errorCode, ICoreWebView2Controller *result) {
  (void)This;
  if (g_wv_env) {
    ICoreWebView2Environment_Release(g_wv_env);
    g_wv_env = NULL;
  }
  if (FAILED(errorCode) || !result) {
    g_wv_state = 3;
    return S_OK;
  }
  g_wv_controller = result;
  ICoreWebView2Controller_AddRef(g_wv_controller);
  ICoreWebView2Controller_get_CoreWebView2(g_wv_controller, &g_wv_webview);
  if (!g_wv_webview) {
    g_wv_state = 3;
    return S_OK;
  }
  wv_apply_background();
  g_wv_applied_bounds = 0;
  g_wv_applied_visible = -1;
  wv_push_controller(1);

  EventRegistrationToken tok;
  ICoreWebView2_add_NavigationStarting(
      g_wv_webview,
      (ICoreWebView2NavigationStartingEventHandler *)&g_wv_nav_start_obj, &tok);
  ICoreWebView2_add_NavigationCompleted(
      g_wv_webview,
      (ICoreWebView2NavigationCompletedEventHandler *)&g_wv_nav_done_obj, &tok);
  ICoreWebView2_add_SourceChanged(
      g_wv_webview,
      (ICoreWebView2SourceChangedEventHandler *)&g_wv_source_obj, &tok);
  ICoreWebView2_add_DocumentTitleChanged(
      g_wv_webview,
      (ICoreWebView2DocumentTitleChangedEventHandler *)&g_wv_title_obj, &tok);
  ICoreWebView2_add_HistoryChanged(
      g_wv_webview,
      (ICoreWebView2HistoryChangedEventHandler *)&g_wv_history_obj, &tok);
  ICoreWebView2_add_NewWindowRequested(
      g_wv_webview,
      (ICoreWebView2NewWindowRequestedEventHandler *)&g_wv_new_window_obj,
      &tok);
  ICoreWebView2_add_ProcessFailed(
      g_wv_webview,
      (ICoreWebView2ProcessFailedEventHandler *)&g_wv_proc_failed_obj, &tok);

  ICoreWebView2Settings *settings = NULL;
  if (SUCCEEDED(ICoreWebView2_get_Settings(g_wv_webview, &settings)) &&
      settings) {
    ICoreWebView2Settings_put_IsStatusBarEnabled(settings, FALSE);
    ICoreWebView2Settings_put_IsZoomControlEnabled(settings, FALSE);
    ICoreWebView2Settings_Release(settings);
  }

  g_wv_state = 2;
  if (g_wv_pending_nav) {
    g_wv_pending_nav = 0;
    wv_navigate_utf8(g_wv_pending_url);
  }
  if (g_wv_pending_focus) {
    g_wv_pending_focus = 0;
    ICoreWebView2Controller_MoveFocus(
        g_wv_controller, COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
  }
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE wv_env_Invoke(
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *This,
    HRESULT errorCode, ICoreWebView2Environment *result) {
  (void)This;
  if (FAILED(errorCode) || !result) {
    g_wv_state = 3;
    return S_OK;
  }
  g_wv_env = result;
  ICoreWebView2Environment_AddRef(g_wv_env);
  HWND parent = (HWND)(uintptr_t)g_desktop_hwnd;
  if (!parent) {
    parent = FindWindowW(NULL, L"mooncoder desktop");
    if (parent)
      g_desktop_hwnd = (int64_t)(uintptr_t)parent;
  }
  HRESULT hr = E_FAIL;
  if (parent && g_wv_env) {
    hr = ICoreWebView2Environment_CreateCoreWebView2Controller(
        g_wv_env, parent,
        (ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *)
            &g_wv_ctrl_obj);
  }
  if (FAILED(hr)) {
    g_wv_state = 3;
    if (g_wv_env) {
      ICoreWebView2Environment_Release(g_wv_env);
      g_wv_env = NULL;
    }
  }
  // 环境对象保留到控制器回调完成后再释放（controller 创建期间释放环境会导致
  // 创建以 E_UNEXPECTED 失败）。
  return S_OK;
}

static void wv_init_handlers(void) {
  g_wv_env_obj.lpVtbl = &g_wv_env_vtbl;
  g_wv_ctrl_obj.lpVtbl = &g_wv_ctrl_vtbl;
  g_wv_nav_start_obj.lpVtbl = &g_wv_nav_start_vtbl;
  g_wv_nav_done_obj.lpVtbl = &g_wv_nav_done_vtbl;
  g_wv_source_obj.lpVtbl = &g_wv_source_vtbl;
  g_wv_title_obj.lpVtbl = &g_wv_title_vtbl;
  g_wv_history_obj.lpVtbl = &g_wv_history_vtbl;
  g_wv_new_window_obj.lpVtbl = &g_wv_new_window_vtbl;
  g_wv_proc_failed_obj.lpVtbl = &g_wv_proc_failed_vtbl;
}

static void wv_ensure_created(void) {
  if (g_wv_state != 0)
    return;
  if (!g_wv2_available || !g_wv2_create_env) {
    g_wv_state = 3;
    return;
  }
  wv_init_handlers();
  wv_ole_init();
  wv_build_user_data_dir();
  g_wv_state = 1;
  HRESULT hr = g_wv2_create_env(
      NULL, g_wv_user_data, NULL,
      (ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *)
          &g_wv_env_obj);
  if (FAILED(hr))
    g_wv_state = 3;
}

static void wv2_try_load(void) {
  if (g_wv2_tried)
    return;
  g_wv2_tried = 1;
  HMODULE loader = LoadLibraryW(L"WebView2Loader.dll");
  if (!loader)
    return;
  g_wv2_create_env =
      (WvCreateEnvWithOptions_fn)(void *)GetProcAddress(
          loader, "CreateCoreWebView2EnvironmentWithOptions");
  g_wv2_get_version = (WvGetVersion_fn)(void *)GetProcAddress(
      loader, "GetAvailableCoreWebView2BrowserVersionString");
  if (!g_wv2_create_env || !g_wv2_get_version)
    return;
  LPWSTR version = NULL;
  HRESULT hr = g_wv2_get_version(NULL, &version);
  int ok = version && version[0];
  if (version)
    wv_co_free(version);
  if (SUCCEEDED(hr) && ok) {
    g_wv2_loader = loader;
    g_wv2_available = 1;
  }
}

int32_t desktop_webview_available(void) {
  wv2_try_load();
  return g_wv2_available;
}

int32_t desktop_webview_sync(int32_t x, int32_t y, int32_t w, int32_t h,
                             int32_t visible, int32_t bg_rgb) {
  wv2_try_load();
  if (w < 0)
    w = 0;
  if (h < 0)
    h = 0;
  g_wv_bounds_rect.left = x;
  g_wv_bounds_rect.top = y;
  g_wv_bounds_rect.right = x + w;
  g_wv_bounds_rect.bottom = y + h;
  g_wv_bg_rgb = bg_rgb & 0xFFFFFF;
  g_wv_visible = visible ? 1 : 0;
  if (!g_desktop_hwnd) {
    HWND hw = FindWindowW(NULL, L"mooncoder desktop");
    if (hw)
      g_desktop_hwnd = (int64_t)(uintptr_t)hw;
  }
  if (g_wv_visible && g_wv_state == 0)
    wv_ensure_created();
  if (g_wv_controller)
    wv_push_controller(0);
  return g_wv_state == 2 ? 1 : 0;
}

int32_t desktop_webview_navigate(const char *url) {
  if (!g_wv2_available)
    return 0;
  return wv_navigate_utf8(url);
}

int32_t desktop_webview_reload(void) {
  if (g_wv_state == 2 && g_wv_webview) {
    g_wv_loading = 1;
    ICoreWebView2_Reload(g_wv_webview);
    return 1;
  }
  return 0;
}

int32_t desktop_webview_go_back(void) {
  if (g_wv_state == 2 && g_wv_webview && g_wv_can_back) {
    ICoreWebView2_GoBack(g_wv_webview);
    return 1;
  }
  return 0;
}

int32_t desktop_webview_go_forward(void) {
  if (g_wv_state == 2 && g_wv_webview && g_wv_can_forward) {
    ICoreWebView2_GoForward(g_wv_webview);
    return 1;
  }
  return 0;
}

int32_t desktop_webview_can_back(void) { return g_wv_can_back; }

int32_t desktop_webview_can_forward(void) { return g_wv_can_forward; }

int32_t desktop_webview_focus(void) {
  if (g_wv_state == 2 && g_wv_controller) {
    ICoreWebView2Controller_MoveFocus(
        g_wv_controller, COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
    return 1;
  }
  g_wv_pending_focus = 1;
  return 0;
}

int32_t desktop_webview_focus_parent(void) {
  HWND parent = (HWND)(uintptr_t)g_desktop_hwnd;
  if (!parent)
    return 0;
  HWND f = GetFocus();
  if (f && f != parent && IsChild(parent, f)) {
    SetFocus(parent);
    return 1;
  }
  return 0;
}

int32_t desktop_webview_get_url(char *out, int32_t cap) {
  if (!out || cap <= 0)
    return 0;
  size_t len = strlen(g_wv_url);
  if (len >= (size_t)cap)
    len = (size_t)cap - 1;
  memcpy(out, g_wv_url, len);
  out[len] = 0;
  return (int32_t)len;
}

int32_t desktop_webview_get_title(char *out, int32_t cap) {
  if (!out || cap <= 0)
    return 0;
  size_t len = strlen(g_wv_title);
  if (len >= (size_t)cap)
    len = (size_t)cap - 1;
  memcpy(out, g_wv_title, len);
  out[len] = 0;
  return (int32_t)len;
}

int32_t desktop_webview_is_loading(void) { return g_wv_loading; }

int32_t desktop_webview_state(void) { return g_wv_state; }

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

int32_t desktop_set_hresize_cursor(int64_t hwnd, int32_t on) {
  (void)hwnd;
  (void)on;
  return 0;
}

int32_t mc_desktop_apply_icon(void) { return 1; }

int64_t mc_desktop_current_hwnd(void) { return 0; }

int32_t desktop_webview_available(void) { return 0; }

int32_t desktop_webview_sync(int32_t x, int32_t y, int32_t w, int32_t h,
                             int32_t visible, int32_t bg_rgb) {
  (void)x;
  (void)y;
  (void)w;
  (void)h;
  (void)visible;
  (void)bg_rgb;
  return 0;
}

int32_t desktop_webview_navigate(const char *url) {
  (void)url;
  return 0;
}

int32_t desktop_webview_reload(void) { return 0; }

int32_t desktop_webview_go_back(void) { return 0; }

int32_t desktop_webview_go_forward(void) { return 0; }

int32_t desktop_webview_can_back(void) { return 0; }

int32_t desktop_webview_can_forward(void) { return 0; }

int32_t desktop_webview_focus(void) { return 0; }

int32_t desktop_webview_focus_parent(void) { return 0; }

int32_t desktop_webview_get_url(char *out, int32_t cap) {
  if (out && cap > 0)
    out[0] = 0;
  return 0;
}

int32_t desktop_webview_get_title(char *out, int32_t cap) {
  if (out && cap > 0)
    out[0] = 0;
  return 0;
}

int32_t desktop_webview_is_loading(void) { return 0; }

int32_t desktop_webview_state(void) { return 0; }

#endif
