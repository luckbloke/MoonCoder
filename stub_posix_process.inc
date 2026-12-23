// ---- process tree helpers (POSIX) ----

// 递归结束 pid 及其全部后代：先按 /proc/<N>/stat 的 ppid 关系结束子进程，
// 再结束进程组（若它是组长）和 pid 本身；避免先杀父进程导致后代被 init 收养。
static void mc_kill_tree_posix(pid_t pid, int depth) {
  if (pid <= 1 || depth > 32) return;
#ifdef __linux__
  DIR *d = opendir("/proc");
  if (d) {
    struct dirent *de;
    while ((de = readdir(d)) != NULL) {
      char *end = NULL;
      long v = strtol(de->d_name, &end, 10);
      if (!end || *end != 0 || v <= 1) continue;
      char path[64];
      snprintf(path, sizeof(path), "/proc/%ld/stat", v);
      FILE *f = fopen(path, "rb");
      if (!f) continue;
      char buf[512];
      size_t n = fread(buf, 1, sizeof(buf) - 1, f);
      fclose(f);
      if (n == 0) continue;
      buf[n] = 0;
      char *rp = strrchr(buf, ')');
      if (!rp) continue;
      char state = 0;
      long ppid = 0;
      if (sscanf(rp + 1, " %c %ld", &state, &ppid) != 2) continue;
      if (ppid == (long)pid) mc_kill_tree_posix((pid_t)v, depth + 1);
    }
    closedir(d);
  }
#endif
  if (depth == 0) {
    pid_t pg = getpgid(pid);
    if (pg == pid) kill(-pid, SIGKILL);
  }
  kill(pid, SIGKILL);
}

int32_t mc_kill_tree(int32_t pid) {
  if (pid <= 1) return -1;
  mc_kill_tree_posix((pid_t)pid, 0);
  return 0;
}

int32_t mc_exec_capture(const char *cmdline, const char *cwd, int32_t timeout_ms,
                        const char *out_path, const char *err_path, uint8_t *exit_out) {
  pid_t pid = fork();
  if (pid < 0) return -errno;
  if (pid == 0) {
    setsid();
    int dn = open("/dev/null", O_RDONLY);
    if (dn >= 0) {
      dup2(dn, 0);
      if (dn > 2) close(dn);
    }
    int fo = open(out_path, O_WRONLY | O_CREAT | O_TRUNC, 0666);
    if (fo < 0) _exit(127);
    dup2(fo, 1);
    if (fo > 2) close(fo);
    int fe = open(err_path, O_WRONLY | O_CREAT | O_TRUNC, 0666);
    if (fe < 0) _exit(127);
    dup2(fe, 2);
    if (fe > 2) close(fe);
    if (cwd && cwd[0]) {
      if (chdir(cwd) != 0) _exit(127);
    }
    execl("/bin/sh", "sh", "-c", cmdline ? cmdline : "", (char *)NULL);
    _exit(127);
  }
  int status = 0;
  int timed_out = 0;
  if (timeout_ms <= 0) {
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
  } else {
    struct timespec start, now;
    clock_gettime(CLOCK_MONOTONIC, &start);
    for (;;) {
      pid_t w = waitpid(pid, &status, WNOHANG);
      if (w == pid) break;
      if (w < 0 && errno != EINTR) break;
      clock_gettime(CLOCK_MONOTONIC, &now);
      long long elapsed = (long long)(now.tv_sec - start.tv_sec) * 1000LL +
                          (long long)(now.tv_nsec - start.tv_nsec) / 1000000LL;
      if (elapsed >= timeout_ms) {
        mc_kill_tree_posix(pid, 0);
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
        timed_out = 1;
        break;
      }
      struct timespec ts;
      ts.tv_sec = 0;
      ts.tv_nsec = 5 * 1000000L;
      nanosleep(&ts, NULL);
    }
  }
  int code = 1;
  if (WIFEXITED(status)) code = WEXITSTATUS(status);
  else if (WIFSIGNALED(status)) code = 128 + WTERMSIG(status);
  exit_out[0] = (uint8_t)(code & 0xFF);
  exit_out[1] = (uint8_t)((code >> 8) & 0xFF);
  exit_out[2] = (uint8_t)((code >> 16) & 0xFF);
  exit_out[3] = (uint8_t)((code >> 24) & 0xFF);
  return timed_out ? 1 : 0;
}

// ---- background jobs (POSIX) ----

#define MC_BG_MAX 32
typedef struct {
  int used;
  int finished;
  pid_t pid;
  int exit_code;
} mc_bg_entry;
static mc_bg_entry g_bg[MC_BG_MAX];

#define MC_ORPHAN_MAX 64
static pid_t g_orphans[MC_ORPHAN_MAX];
static int g_orphan_count = 0;

static void reap_orphans(void) {
  for (int i = 0; i < g_orphan_count;) {
    int st = 0;
    pid_t r = waitpid(g_orphans[i], &st, WNOHANG);
    if (r == g_orphans[i] || (r < 0 && errno == ECHILD)) {
      g_orphans[i] = g_orphans[g_orphan_count - 1];
      g_orphan_count--;
    } else {
      i++;
    }
  }
}

int64_t mc_bg_spawn(const char *cmdline, const char *cwd, const char *out_path,
                    const char *err_path) {
  reap_orphans();
  int slot = -1;
  for (int i = 0; i < MC_BG_MAX; i++) {
    if (!g_bg[i].used) { slot = i; break; }
  }
  if (slot < 0) return -(int64_t)EMFILE;
  pid_t pid = fork();
  if (pid < 0) return -(int64_t)errno;
  if (pid == 0) {
    setsid();
    int dn = open("/dev/null", O_RDONLY);
    if (dn >= 0) {
      dup2(dn, 0);
      if (dn > 2) close(dn);
    }
    int fo = open(out_path, O_WRONLY | O_CREAT | O_TRUNC, 0666);
    if (fo < 0) _exit(127);
    dup2(fo, 1);
    if (fo > 2) close(fo);
    int fe = open(err_path, O_WRONLY | O_CREAT | O_TRUNC, 0666);
    if (fe < 0) _exit(127);
    dup2(fe, 2);
    if (fe > 2) close(fe);
    if (cwd && cwd[0]) {
      if (chdir(cwd) != 0) _exit(127);
    }
    execl("/bin/sh", "sh", "-c", cmdline ? cmdline : "", (char *)NULL);
    _exit(127);
  }
  g_bg[slot].used = 1;
  g_bg[slot].finished = 0;
  g_bg[slot].pid = pid;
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
  reap_orphans();
  if (slot < 1 || slot > MC_BG_MAX) return -2147483647;
  mc_bg_entry *e = &g_bg[slot - 1];
  if (!e->used) return -2147483647;
  if (e->finished) return e->exit_code;
  int st = 0;
  pid_t r = waitpid(e->pid, &st, WNOHANG);
  if (r == 0) return -2147483647;
  if (r < 0) {
    e->finished = 1;
    e->exit_code = -1;
    return -1;
  }
  int code = 1;
  if (WIFEXITED(st)) code = WEXITSTATUS(st);
  else if (WIFSIGNALED(st)) code = 128 + WTERMSIG(st);
  e->finished = 1;
  e->exit_code = code;
  return code;
}

int32_t mc_bg_kill(int64_t slot) {
  if (slot < 1 || slot > MC_BG_MAX) return -1;
  mc_bg_entry *e = &g_bg[slot - 1];
  if (!e->used) return -1;
  if (!e->finished) {
    kill(-e->pid, SIGKILL);
    kill(e->pid, SIGKILL);
    int st = 0;
    while (waitpid(e->pid, &st, 0) < 0 && errno == EINTR) {}
    e->finished = 1;
    e->exit_code = 1;
  }
  return 0;
}

int32_t mc_bg_close(int64_t slot) {
  if (slot < 1 || slot > MC_BG_MAX) return -1;
  mc_bg_entry *e = &g_bg[slot - 1];
  if (!e->used) return -1;
  if (!e->finished) {
    int st = 0;
    if (waitpid(e->pid, &st, WNOHANG) == 0 && g_orphan_count < MC_ORPHAN_MAX) {
      g_orphans[g_orphan_count++] = e->pid;
    }
  }
  memset(e, 0, sizeof(*e));
  return 0;
}

int32_t mc_sleep_ms(int32_t ms) {
  if (ms > 0) {
    struct timespec ts;
    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (long)(ms % 1000) * 1000000L;
    while (nanosleep(&ts, &ts) < 0 && errno == EINTR) {}
  }
  return 0;
}
