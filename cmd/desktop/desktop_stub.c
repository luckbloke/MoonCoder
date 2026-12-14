// desktop native stubs: file-open dialog via dynamically loaded comdlg32
#include <windows.h>
#include <stdint.h>

// 图标/窗口消息用的 Win32 API 位于 user32，显式让链接器带上该库
#pragma comment(lib, "user32.lib")

// ---- 互斥（集成事件队列 / 集成历史）----
//
// 当前运行时是**单线程协作式**（moonbitlang/core/async，见 README「Runtime
// model」）：设了 external event loop 之后，async 任务与 UI 主循环在同一根
// 线程上，只在 poll 之间被调度，所以这两把锁**不是**防数据竞争的必需品。
// 保留的理由是边界清晰、代价接近零：库内部为 IO 等待起的 OS 线程会调唤醒
// 回调，将来若换多线程运行时，这里的临界区就是现成的正确性保障。
//   g_event_lock : 集成事件队列（投递 / 取走整批）
//   g_hist_lock  : 集成会话历史（按会话键的 Map）
static SRWLOCK g_event_lock = SRWLOCK_INIT;
static SRWLOCK g_hist_lock = SRWLOCK_INIT;

void mc_event_lock(void) { AcquireSRWLockExclusive(&g_event_lock); }
void mc_event_unlock(void) { ReleaseSRWLockExclusive(&g_event_lock); }
void mc_hist_lock(void) { AcquireSRWLockExclusive(&g_hist_lock); }
void mc_hist_unlock(void) { ReleaseSRWLockExclusive(&g_hist_lock); }

// ---- UI 唤醒（审计 P1-1）----
//
// `moonbitlang/async` 的 ExternalEventLoop 契约写得很死：跨线程唤醒回调
// 「MUST NOT do anything other than invoking a C FFI function directly」，
// 且被调的 FFI 「MUST NOT perform any MoonBit reference counting」。
// 之前的实现是 `() => match g_wake_host.val { Some(host) => host.wake() }`：
// 读全局 Ref、取 Option 里的 Host、构造 Result（错误对象要分配）——三处
// 都在专用线程里做了 MoonBit RC，属真实的堆破坏风险。
//
// 现在把「目标线程」记在 C 侧静态变量里，回调只做一次 PostThreadMessageW：
// 不碰任何 MoonBit 对象，也不依赖 gpui 的 Host 实例（顺便去掉了跨线程读
// Host 的全局引用）。WM_NULL 只是让消息泵从 MsgWaitForMultipleObjects
// 里醒来；gpui 的 dispatch 循环对未知消息走 Translate/Dispatch（hwnd 为
// NULL 时是空操作），处理完队列即返回，不会吞掉任何真实事件。
static volatile LONG g_ui_thread_id = 0;

void mc_ui_bind_wake(void) {
  // 必须在 UI 线程（Host::start + create_window 所在线程）调用一次。
  g_ui_thread_id = (LONG)GetCurrentThreadId();
}

void mc_ui_wake(void) {
  LONG tid = g_ui_thread_id;
  if (tid != 0) {
    PostThreadMessageW((DWORD)tid, WM_NULL, 0, 0);
  }
}


typedef int (__stdcall *GetOpenFileNameW_fn)(void*);

int32_t desktop_open_file_dialog(uint16_t* out, int32_t out_chars) {
  HMODULE m = LoadLibraryW(L"comdlg32.dll");
  if (!m) return 0;
  GetOpenFileNameW_fn fn =
    (GetOpenFileNameW_fn)(void*)GetProcAddress(m, "GetOpenFileNameW");
  if (!fn) return 0;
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
  if (!fn(&ofn)) return 0;
  int32_t i = 0;
  while (i + 1 < out_chars && file[i]) { out[i] = (uint16_t)file[i]; i++; }
  out[i] = 0;
  return 1;
}

// ---- IME candidate/composition window positioning via imm32 (dynamically
// loaded; no link-time dependency). x/y are CLIENT coordinates. ----

typedef HIMC(WINAPI *ImmGetContext_fn)(HWND);
typedef BOOL(WINAPI *ImmSetCompositionWindow_fn)(HIMC, void*);
typedef BOOL(WINAPI *ImmSetCandidateWindow_fn)(HIMC, void*);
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
    if (!imm) return -1;
    get_ctx = (ImmGetContext_fn)(void*)GetProcAddress(imm, "ImmGetContext");
    set_comp = (ImmSetCompositionWindow_fn)(void*)GetProcAddress(imm, "ImmSetCompositionWindow");
    set_cand = (ImmSetCandidateWindow_fn)(void*)GetProcAddress(imm, "ImmSetCandidateWindow");
    release_ctx = (ImmReleaseContext_fn)(void*)GetProcAddress(imm, "ImmReleaseContext");
    if (!get_ctx || !set_comp || !set_cand || !release_ctx) return -1;
  }
  if (!hwnd || !get_ctx || !set_comp || !set_cand || !release_ctx) return -1;
  HIMC himc = get_ctx((HWND)(uintptr_t)hwnd);
  if (!himc) return 0; // no IME context right now (English layout etc.)
  // COMPOSITIONFORM: dwStyle=CFS_POINT(2), pt, rcArea(RECT)
  uint32_t comp[4];
  comp[0] = 2;                                   // dwStyle = CFS_POINT
  comp[1] = (uint32_t)x;                         // pt.x
  comp[2] = (uint32_t)y;                         // pt.y
  comp[3] = 0;                                   // (rc padding)
  int32_t ok1 = set_comp(himc, comp);
  // CANDIDATEFORM: dwIndex=0, dwStyle=CFS_CANDIDATEPOS(2), pt, rcArea
  uint32_t cand[6];
  cand[0] = 0;                                   // dwIndex
  cand[1] = 2;                                   // dwStyle = CFS_CANDIDATEPOS
  cand[2] = (uint32_t)x;
  cand[3] = (uint32_t)y;
  cand[4] = 0;
  cand[5] = 0;
  int32_t ok2 = set_cand(himc, cand);
  release_ctx((HWND)(uintptr_t)hwnd, himc);
  return (ok1 && ok2) ? 1 : 0;
}
