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
