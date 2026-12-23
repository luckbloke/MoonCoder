// ---- sockets (POSIX) ----

int32_t mc_ws_startup(void) {
  signal(SIGPIPE, SIG_IGN);
  return 0;
}

int64_t mc_ws_socket(int32_t af, int32_t kind, int32_t proto) {
  return (int64_t)socket(af, kind, proto);
}

int32_t mc_ws_bind(int64_t s, const uint8_t *addr, int32_t len) {
  return bind((int)s, (const struct sockaddr *)addr, (socklen_t)len);
}

int32_t mc_ws_listen(int64_t s, int32_t backlog) {
  return listen((int)s, backlog);
}

int64_t mc_ws_accept(int64_t s, uint8_t *addr, uint8_t *len_ptr) {
  struct sockaddr_storage ss;
  socklen_t sl = sizeof(ss);
  int c = accept((int)s, (struct sockaddr *)&ss, &sl);
  if (c >= 0) {
    if (addr) memcpy(addr, &ss, sl < 16 ? (size_t)sl : 16);
    if (len_ptr) {
      int32_t v = (int32_t)sl;
      memcpy(len_ptr, &v, 4);
    }
  }
  return (int64_t)c;
}

int32_t mc_ws_recv(int64_t s, uint8_t *buf, int32_t len, int32_t flags) {
  return (int32_t)recv((int)s, buf, (size_t)len, flags);
}

int32_t mc_ws_send(int64_t s, const uint8_t *buf, int32_t len, int32_t flags) {
  return (int32_t)send((int)s, buf, (size_t)len, flags);
}

int32_t mc_ws_close(int64_t s) {
  return close((int)s);
}
