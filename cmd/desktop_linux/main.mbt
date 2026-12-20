///|
/// Linux desktop entry: starts the gpui X11/EGL host, injects Pango text
/// measurement, and runs the shared desktop UI.

///|
pub struct X11Host {
  inner : @x11.Host
}

///|
pub impl @ui.DesktopHost for X11Host with fn dispatch(self, timeout) {
  self.inner.dispatch(timeout)
}

///|
pub impl @ui.DesktopHost for X11Host with fn create_window(
  self,
  width,
  height,
  title,
) {
  let result = self.inner.create_window(width, height, title)
  match result {
    Ok(_) => ignore(apply_window_icon())
    Err(_) => ()
  }
  result
}

///|
pub impl @ui.DesktopHost for X11Host with fn destroy_window(self, window) {
  self.inner.destroy_window(window)
}

///|
pub impl @ui.DesktopHost for X11Host with fn window_metrics(self, window) {
  self.inner.window_metrics(window)
}

///|
pub impl @ui.DesktopHost for X11Host with fn present(
  self,
  window,
  snapshot,
) {
  self.inner.present(window, snapshot)
}

///|
pub impl @ui.DesktopHost for X11Host with fn write_clipboard(self, text) {
  self.inner.write_clipboard(text)
}

///|
pub impl @ui.DesktopHost for X11Host with fn read_clipboard(self) {
  self.inner.read_clipboard()
}

///|
pub impl @ui.DesktopHost for X11Host with fn set_cursor(self, cursor) {
  self.inner.set_cursor(cursor)
}

///|
/// X11 has no native composition-caret protocol here; the shared UI ignores
/// the result, and the POSIX stub reports no IME context.
pub impl @ui.DesktopHost for X11Host with fn set_text_composition_caret(
  self,
  window,
  rect,
) {
  ignore(self)
  ignore(window)
  ignore(rect)
  Ok(())
}

///|
pub impl @ui.DesktopHost for X11Host with fn request_exit(self) {
  self.inner.request_exit()
}

///|
pub impl @ui.DesktopHost for X11Host with fn stop(self) { self.inner.stop() }

///|
pub impl @ui.DesktopHost for X11Host with fn state(self) {
  match self.inner.state() {
    @x11.Running => @ui.DesktopHostState::Running
    @x11.Quiescing => @ui.DesktopHostState::Quiescing
    @x11.Stopped => @ui.DesktopHostState::Stopped
  }
}

///|
async fn main {
  let exe_dir = @mooncoder.exe_dir()
  let host = match @x11.Host::start() {
    Ok(host) => host
    Err(error) => {
      @mooncoder.log_init(exe_dir)
      @mooncoder.log_append(
        "Host::start 失败: \{error.operation()} \{error.code().label()}",
      )
      abort("\{error.operation()}: \{error.code().label()}")
    }
  }
  @ui.desktop_set_measure(fn(
    text : String,
    size : Double,
  ) -> @text_layout.TextMeasurement? {
    match @text.TextDocument::new(text) {
      Ok(doc) =>
        match @linux_text.measure(doc, "sans", size) {
          Ok(m) => Some(m)
          Err(_) => None
        }
      Err(_) => None
    }
  })
  let host_impl : &@ui.DesktopHost = X11Host::{ inner: host }
  @ui.desktop_main(host_impl)
}
