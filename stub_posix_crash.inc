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
