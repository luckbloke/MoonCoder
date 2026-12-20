/* Sets _NET_WM_ICON on this process's gpui X11 window.
 *
 * gpui's X11 backend (f4ah6o/gpui/x11) does not expose the raw X window id nor
 * an icon API, so right after window creation we open our own connection and
 * locate our window by its _NET_WM_PID property (the backend sets it before
 * mapping the window and XSync()s before create_window returns). The property
 * drives the taskbar / titlebar / alt-tab icon in KWin, UKUI and other EWMH WMs.
 */
#include <stdint.h>
#include <unistd.h>
#include <X11/Xlib.h>
#include <X11/Xatom.h>

#include "x11_icon_data.h"

#define SEARCH_MAX_DEPTH 6
#define SEARCH_STACK_CAP 128

/* Xlib's default error handler exits the process on BadWindow/BadDrawable;
 * windows can vanish mid-traversal, so swallow errors during our probe. */
static int ignore_xerror(Display *dpy, XErrorEvent *event) {
  (void)dpy;
  (void)event;
  return 0;
}

static int window_has_pid(Display *dpy, Window win, Atom net_wm_pid, unsigned long pid) {
  Atom type = None;
  int format = 0;
  unsigned long nitems = 0, after = 0;
  unsigned char *data = NULL;
  if (XGetWindowProperty(dpy, win, net_wm_pid, 0, 1, False, XA_CARDINAL,
                         &type, &format, &nitems, &after, &data) != Success ||
      data == NULL)
    return 0;
  /* format 32 returns an array of `long` in the client's word size. */
  int match = type == XA_CARDINAL && format == 32 && nitems == 1 &&
              (unsigned long)(*(long *)data) == pid;
  XFree(data);
  return match;
}

/* Depth-first search from the root window: before reparenting by the WM our
 * window is a direct root child; afterwards it sits inside a WM frame. */
static Window find_app_window(Display *dpy, Atom net_wm_pid, unsigned long pid) {
  Window root = DefaultRootWindow(dpy);
  Window stack[SEARCH_STACK_CAP];
  int depth[SEARCH_STACK_CAP];
  int top = 0;
  stack[top] = root;
  depth[top] = 0;
  top++;
  while (top > 0) {
    top--;
    Window win = stack[top];
    int d = depth[top];
    if (win != root && window_has_pid(dpy, win, net_wm_pid, pid))
      return win;
    if (d >= SEARCH_MAX_DEPTH)
      continue;
    Window r = 0, parent = 0, *children = NULL;
    unsigned int n = 0;
    if (!XQueryTree(dpy, win, &r, &parent, &children, &n))
      continue;
    for (unsigned int i = 0; i < n; i++) {
      if (top < SEARCH_STACK_CAP) {
        stack[top] = children[i];
        depth[top] = d + 1;
        top++;
      }
    }
    if (children)
      XFree(children);
  }
  return 0;
}

/* Returns 1 when the icon property was applied, 0 otherwise. */
int32_t mc_linux_apply_window_icon(void) {
  Display *dpy = XOpenDisplay(NULL);
  if (dpy == NULL)
    return 0;
  XErrorHandler prev = XSetErrorHandler(ignore_xerror);
  Atom net_wm_pid = XInternAtom(dpy, "_NET_WM_PID", False);
  Window win = find_app_window(dpy, net_wm_pid, (unsigned long)getpid());
  int32_t ok = 0;
  if (win != 0) {
    Atom net_wm_icon = XInternAtom(dpy, "_NET_WM_ICON", False);
    XChangeProperty(dpy, win, net_wm_icon, XA_CARDINAL, 32, PropModeReplace,
                    (const unsigned char *)mooncoder_icon_data,
                    (int)mooncoder_icon_data_len);
    ok = 1;
  }
  XSync(dpy, False);
  XSetErrorHandler(prev);
  XCloseDisplay(dpy);
  return ok;
}
