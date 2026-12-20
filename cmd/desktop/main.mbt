///|
/// Windows desktop entry: starts the gpui Win32/D3D11 host, injects DirectWrite
/// text measurement, and runs the shared desktop UI.

///|
pub struct WinHost {
  inner : @native.Host
}

///|
pub impl @ui.DesktopHost for WinHost with fn dispatch(self, timeout) {
  self.inner.dispatch(timeout)
}

///|
pub impl @ui.DesktopHost for WinHost with fn create_window(
  self,
  width,
  height,
  title,
) {
  self.inner.create_window(width, height, title)
}

///|
pub impl @ui.DesktopHost for WinHost with fn destroy_window(self, window) {
  self.inner.destroy_window(window)
}

///|
pub impl @ui.DesktopHost for WinHost with fn window_metrics(self, window) {
  self.inner.window_metrics(window)
}

///|
pub impl @ui.DesktopHost for WinHost with fn present(
  self,
  window,
  snapshot,
) {
  self.inner.present(window, snapshot)
}

///|
pub impl @ui.DesktopHost for WinHost with fn write_clipboard(self, text) {
  self.inner.write_clipboard(text)
}

///|
pub impl @ui.DesktopHost for WinHost with fn read_clipboard(self) {
  self.inner.read_clipboard()
}

///|
pub impl @ui.DesktopHost for WinHost with fn set_cursor(self, cursor) {
  self.inner.set_cursor(cursor)
}

///|
pub impl @ui.DesktopHost for WinHost with fn set_text_composition_caret(
  self,
  window,
  rect,
) {
  self.inner.set_text_composition_caret(window, rect)
}

///|
pub impl @ui.DesktopHost for WinHost with fn request_exit(self) {
  self.inner.request_exit()
}

///|
pub impl @ui.DesktopHost for WinHost with fn stop(self) { self.inner.stop() }

///|
pub impl @ui.DesktopHost for WinHost with fn state(self) {
  match self.inner.state() {
    @native.Running => @ui.DesktopHostState::Running
    @native.Quiescing => @ui.DesktopHostState::Quiescing
    @native.Stopped => @ui.DesktopHostState::Stopped
  }
}

///|
async fn main {
  let exe_dir = @mooncoder.exe_dir()
  let host = match @native.Host::start() {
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
        match @wtext.measure(doc, "Segoe UI", size) {
          Ok(m) => Some(m)
          Err(_) => None
        }
      Err(_) => None
    }
  })
  let host_impl : &@ui.DesktopHost = WinHost::{ inner: host }
  @ui.desktop_main(host_impl)
}
