// desktop native stubs: file-open dialog via dynamically loaded comdlg32
#include <windows.h>
#include <stdint.h>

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
