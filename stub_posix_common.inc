// ===========================================================================
// POSIX / Linux implementation
// ===========================================================================

int32_t mc_is_windows(void) { return 0; }

int32_t mc_file_exists(const char *path) {
  struct stat st;
  return stat(path, &st) == 0 ? 1 : 0;
}

int32_t mc_is_dir(const char *path) {
  struct stat st;
  return (stat(path, &st) == 0 && S_ISDIR(st.st_mode)) ? 1 : 0;
}

int32_t mc_delete_file(const char *path) {
  if (unlink(path) == 0) return 1;
  return errno == ENOENT ? 1 : 0;
}

int32_t mc_create_dir(const char *path) {
  if (mkdir(path, 0755) == 0) return 1;
  return errno == EEXIST ? 1 : 0;
}

int32_t mc_move_file_replace(const char *src, const char *dst) {
  return rename(src, dst) == 0 ? 1 : 0;
}

int64_t mc_fopen(const char *path, const char *mode) {
  FILE *f = fopen(path, mode);
  return (int64_t)(intptr_t)f;
}

int32_t mc_list_dir(const char *path, char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  out[0] = 0;
  DIR *d = opendir(path);
  if (!d) return -1;
  int32_t pos = 0;
  int first = 1;
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    const char *nm = ent->d_name;
    if (strcmp(nm, ".") == 0 || strcmp(nm, "..") == 0) continue;
    int len = (int)strlen(nm);
    int need = len + (first ? 0 : 1);
    if (pos + need + 1 > cap) break;
    if (!first) out[pos++] = '\n';
    memcpy(out + pos, nm, (size_t)len);
    pos += len;
    first = 0;
  }
  closedir(d);
  out[pos] = 0;
  return pos;
}

int32_t mc_get_cwd(char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  if (!getcwd(out, (size_t)cap)) return -1;
  return (int32_t)strlen(out);
}

int32_t mc_chdir(const char *path) {
  return chdir(path) == 0 ? 0 : -1;
}

int32_t mc_env_get(const char *name, char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  out[0] = 0;
  const char *v = getenv(name);
  if (!v) return -1;
  int len = (int)strlen(v);
  if (len + 1 > (int)cap) return -1;
  memcpy(out, v, (size_t)len + 1);
  return len;
}

int32_t mc_get_temp_dir(char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  const char *t = getenv("TMPDIR");
  if (!t || !t[0]) t = "/tmp";
  int len = (int)strlen(t);
  if (len + 2 > (int)cap) return -1;
  memcpy(out, t, (size_t)len);
  if (len == 0 || out[len - 1] != '/') {
    out[len++] = '/';
  }
  out[len] = 0;
  return len;
}

int32_t mc_get_exe_path(char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  ssize_t n = readlink("/proc/self/exe", out, (size_t)cap - 1);
  if (n <= 0) return -1;
  out[n] = 0;
  return (int32_t)n;
}

int64_t mc_iob(int32_t index) {
  if (index == 0) return (int64_t)(intptr_t)stdin;
  if (index == 2) return (int64_t)(intptr_t)stderr;
  return (int64_t)(intptr_t)stdout;
}

static int locale_is_utf8(void) {
  const char *vars[] = {"LC_ALL", "LC_CTYPE", "LANG"};
  for (int i = 0; i < 3; i++) {
    const char *v = getenv(vars[i]);
    if (v && v[0]) {
      if (strstr(v, "UTF-8") || strstr(v, "utf8") || strstr(v, "UTF8") ||
          strstr(v, "utf-8")) {
        return 1;
      }
      if (strcmp(v, "C") == 0 || strcmp(v, "POSIX") == 0) return 0;
    }
  }
  return 0;
}

int32_t mc_console_prepare(void) {
  int32_t flags = 0;
  if (isatty(STDOUT_FILENO)) {
    flags |= 1;
    const char *term = getenv("TERM");
    if (term && term[0] && strcmp(term, "dumb") != 0) flags |= 4;
    if (locale_is_utf8()) flags |= 8;
  }
  if (isatty(STDIN_FILENO)) flags |= 2;
  return flags;
}

int32_t mc_read_console_line(char *out, int32_t cap) {
  (void)out;
  (void)cap;
  return -1; // Always use the byte-based reader on POSIX.
}

int32_t mc_gbk_decode(const uint8_t *in, int32_t len, char *out, int32_t cap) {
  (void)in;
  (void)len;
  (void)out;
  (void)cap;
  return -1;
}

int32_t mc_get_cmdline(char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  out[0] = 0;
  return 0;
}

// /proc/self/cmdline cache for physical_argv.
static char *g_proc_cmdline = NULL;
static int g_proc_argc = 0;
static int *g_proc_off = NULL;
static int g_proc_off_cap = 0;

static void mc_load_cmdline(void) {
  if (g_proc_cmdline) return;
  int fd = open("/proc/self/cmdline", O_RDONLY);
  if (fd < 0) {
    g_proc_cmdline = (char *)calloc(1, 1);
    return;
  }
  size_t cap = 8192, len = 0;
  char *buf = (char *)malloc(cap);
  if (!buf) {
    close(fd);
    g_proc_cmdline = (char *)calloc(1, 1);
    return;
  }
  for (;;) {
    if (len + 4096 > cap) {
      size_t ncap = cap * 2;
      char *nb = (char *)realloc(buf, ncap);
      if (!nb) break;
      buf = nb;
      cap = ncap;
    }
    ssize_t n = read(fd, buf + len, cap - len);
    if (n <= 0) break;
    len += (size_t)n;
  }
  close(fd);
  g_proc_cmdline = buf;
  int argc = 0;
  for (size_t i = 0; i < len; i++) {
    if (buf[i] == 0) argc++;
  }
  if (len > 0 && buf[len - 1] != 0) argc++;
  g_proc_argc = argc;
  g_proc_off = (int *)malloc(sizeof(int) * (argc > 0 ? argc : 1));
  g_proc_off_cap = argc;
  int idx = 0;
  size_t start = 0;
  for (size_t i = 0; i < len && idx < argc; i++) {
    if (buf[i] == 0) {
      g_proc_off[idx++] = (int)start;
      start = i + 1;
    }
  }
  if (idx < argc && start < len) g_proc_off[idx++] = (int)start;
}

int32_t mc_argc(void) {
  mc_load_cmdline();
  return g_proc_argc;
}

int32_t mc_argv_get(int32_t idx, char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  out[0] = 0;
  mc_load_cmdline();
  if (idx < 0 || idx >= g_proc_argc || idx >= g_proc_off_cap) return -1;
  const char *s = g_proc_cmdline + g_proc_off[idx];
  int len = (int)strlen(s);
  if (len + 1 > (int)cap) len = (int)cap - 1;
  memcpy(out, s, (size_t)len);
  out[len] = 0;
  return len;
}

int64_t mc_now_ms(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_REALTIME, &ts) != 0) return 0;
  return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000L);
}

int64_t mc_uptime_ms(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
  return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000L);
}

static void wait_child_simple(pid_t pid) {
  int st = 0;
  while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
}

static void run_shell_sync(const char *cmdline_utf8) {
  pid_t pid = fork();
  if (pid < 0) return;
  if (pid == 0) {
    setsid();
    int dn = open("/dev/null", O_RDWR);
    if (dn >= 0) {
      dup2(dn, 0);
      dup2(dn, 1);
      dup2(dn, 2);
      if (dn > 2) close(dn);
    }
    execl("/bin/sh", "sh", "-c", cmdline_utf8 ? cmdline_utf8 : "", (char *)NULL);
    _exit(127);
  }
  wait_child_simple(pid);
}

void mc_run_process_hidden(const char *cmdline_utf8) { run_shell_sync(cmdline_utf8); }
void mc_run_process_no_window(const char *cmdline_utf8) { run_shell_sync(cmdline_utf8); }

void mc_shell_open(const char *path_utf8) {
  if (!path_utf8) return;
  pid_t pid = fork();
  if (pid < 0) return;
  if (pid == 0) {
    int dn = open("/dev/null", O_RDWR);
    if (dn >= 0) {
      dup2(dn, 0);
      dup2(dn, 1);
      dup2(dn, 2);
      if (dn > 2) close(dn);
    }
    execlp("xdg-open", "xdg-open", path_utf8, (char *)NULL);
    execlp("gio", "gio", "open", path_utf8, (char *)NULL);
    _exit(127);
  }
  wait_child_simple(pid);
}

// Run argv with stdout captured into out; returns status via *status_out.
// Returns captured byte count (>=0) or -1.
static int run_argv_capture(char *const argv[], char *out, int32_t cap, int *status_out) {
  int pipefd[2];
  if (pipe(pipefd) != 0) return -1;
  pid_t pid = fork();
  if (pid < 0) {
    close(pipefd[0]);
    close(pipefd[1]);
    return -1;
  }
  if (pid == 0) {
    close(pipefd[0]);
    dup2(pipefd[1], STDOUT_FILENO);
    close(pipefd[1]);
    int dn = open("/dev/null", O_RDWR);
    if (dn >= 0) {
      dup2(dn, STDIN_FILENO);
      dup2(dn, STDERR_FILENO);
      if (dn > 2) close(dn);
    }
    execvp(argv[0], argv);
    _exit(127);
  }
  close(pipefd[1]);
  int pos = 0;
  char tmp[1024];
  while (pos < cap - 1) {
    ssize_t n = read(pipefd[0], tmp, sizeof(tmp));
    if (n < 0 && errno == EINTR) continue;
    if (n <= 0) break;
    int take = (int)n;
    if (pos + take > cap - 1) take = cap - 1 - pos;
    memcpy(out + pos, tmp, (size_t)take);
    pos += take;
  }
  close(pipefd[0]);
  int st = 0;
  while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
  if (status_out) *status_out = st;
  out[pos] = 0;
  while (pos > 0 && (out[pos - 1] == '\n' || out[pos - 1] == '\r')) out[--pos] = 0;
  return pos;
}

int32_t mc_pick_folder(const char *title, const char *initial, char *out, int32_t cap) {
  if (!out || cap <= 0) return -1;
  out[0] = 0;
  if (!title) title = "选择目录";
  if (!initial) initial = "";
  char filename_arg[4096];
  if (initial[0]) {
    snprintf(filename_arg, sizeof(filename_arg), "--filename=%s", initial);
  } else {
    filename_arg[0] = 0;
  }
  char *zargv[8];
  int zi = 0;
  zargv[zi++] = "zenity";
  zargv[zi++] = "--file-selection";
  zargv[zi++] = "--directory";
  zargv[zi++] = "--title";
  zargv[zi++] = (char *)title;
  if (filename_arg[0]) zargv[zi++] = filename_arg;
  zargv[zi] = NULL;
  int st = 0;
  int n = run_argv_capture(zargv, out, cap, &st);
  if (n > 0) return 1;
  if (st != 0 && WIFEXITED(st) && WEXITSTATUS(st) == 1) return 0; // cancelled in zenity
  // Try kdialog if zenity was unavailable.
  char *kargv[8];
  int ki = 0;
  kargv[ki++] = "kdialog";
  kargv[ki++] = "--getexistingdirectory";
  kargv[ki++] = (char *)(initial[0] ? initial : ".");
  kargv[ki++] = "--title";
  kargv[ki++] = (char *)title;
  kargv[ki] = NULL;
  st = 0;
  n = run_argv_capture(kargv, out, cap, &st);
  if (n > 0) return 1;
  out[0] = 0;
  return 0;
}
