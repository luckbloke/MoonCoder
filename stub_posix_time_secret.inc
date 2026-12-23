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
