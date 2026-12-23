// mooncoder root package native stub: crash handling, process control,
// filesystem/console helpers, secrets and sockets. Works on Windows (Win32)
// and POSIX/Linux.

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <wincrypt.h>
#include <shellapi.h>
#include <tlhelp32.h>
#include <io.h>
#include <direct.h>
#include <process.h>
#pragma comment(lib, "ws2_32.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "user32.lib")
#pragma comment(lib, "advapi32.lib")
#else
#define _POSIX_C_SOURCE 200809L
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE
#endif
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <dirent.h>
#include <limits.h>
#include <stdlib.h>
#include <time.h>
#include <pwd.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <execinfo.h>
#endif
#include <stdlib.h>
#include <stdint.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <stdarg.h>
#include <wchar.h>


// 实现按领域拆到 stub_win_*.inc / stub_posix_*.inc，由本文件在同一编译单元内
// 包含：保留静态辅助函数与平台宏，不改变导出符号或构建入口（moon.pkg 仍只列 stub.c）。
#ifdef _WIN32
#include "stub_win_common.inc"
#include "stub_win_crash.inc"
#include "stub_win_time_secret.inc"
#include "stub_win_process.inc"
#include "stub_win_socket.inc"
#else
#include "stub_posix_common.inc"
#include "stub_posix_process.inc"
#include "stub_posix_crash.inc"
#include "stub_posix_time_secret.inc"
#include "stub_posix_socket.inc"
#endif
