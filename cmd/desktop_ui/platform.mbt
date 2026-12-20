///|
/// Platform-neutral host state exposed to the shared desktop UI.
#derive(Eq)
pub(all) enum DesktopHostState {
  Running
  Quiescing
  Stopped
}

///|
/// Host operations required by the shared desktop UI. Windows and Linux
/// executables provide their own adapter over `f4ah6o/gpui/windows` and
/// `f4ah6o/gpui/x11` respectively.
pub(open) trait DesktopHost {
  fn dispatch(Self, Int) -> Result[
    Array[@platform.Event],
    @diagnostics.FrameworkError,
  ]
  fn create_window(Self, Int, Int, String) -> Result[
    @platform.WindowId,
    @diagnostics.FrameworkError,
  ]
  fn destroy_window(Self, @platform.WindowId) -> Result[
    Unit,
    @diagnostics.FrameworkError,
  ]
  fn window_metrics(Self, @platform.WindowId) -> Result[
    (Double, Double, Double),
    @diagnostics.FrameworkError,
  ]
  fn present(Self, @platform.WindowId, @scene.SceneSnapshot) -> Result[
    Unit,
    @diagnostics.FrameworkError,
  ]
  fn write_clipboard(Self, String) -> Result[Unit, @diagnostics.FrameworkError]
  fn read_clipboard(Self) -> Result[String, @diagnostics.FrameworkError]
  fn set_cursor(Self, @platform.Cursor) -> Result[
    Unit,
    @diagnostics.FrameworkError,
  ]
  fn set_text_composition_caret(
    Self,
    @platform.WindowId,
    @primitives.Rect,
  ) -> Result[Unit, @diagnostics.FrameworkError]
  fn request_exit(Self) -> Result[Unit, @diagnostics.FrameworkError]
  fn stop(Self) -> Result[Unit, @diagnostics.FrameworkError]
  fn state(Self) -> DesktopHostState
}

///|
/// Injected text measurement hook (Windows uses DirectWrite via Segoe UI,
/// Linux uses PangoFT2 via "sans").
let g_desktop_measure : Ref[
  ((String, Double) -> @text_layout.TextMeasurement?)?,
] = Ref(None)

///|
/// Install the platform text measurement implementation used by the shared UI.
pub fn desktop_set_measure(
  measure : (String, Double) -> @text_layout.TextMeasurement?,
) -> Unit {
  g_desktop_measure.val = Some(measure)
}

///|
/// Join a directory and child with the host platform separator.
fn desktop_join_path(base : String, child : String) -> String {
  if base == "" || base == "." {
    return child
  }
  if base.has_suffix("\\") || base.has_suffix("/") {
    return base + child
  }
  let sep = if @mooncoder.is_windows() { "\\" } else { "/" }
  base + sep + child
}
