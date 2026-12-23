#!/bin/sh
# Build the MoonCoder CLI and Linux desktop GUI.
#
# Usage:
#   sh scripts/build_linux.sh [--release]
#
# Environment:
#   MOON_BIN     moon executable (default: moon, or $MOON_HOME/bin/moon)
#   MOON_HOME    MoonBit toolchain root (used to locate moon if not on PATH)
#   CC / PKG_CONFIG / GPUI_LINUX_TEXT_CC  forwarded to scripts/linux/linux_text_cc.sh
#   KEEP_BUILD=1 keep the `_build` temporary directories after packaging
#                (by default they are removed, only dist-linux/ outputs remain)
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ -f "$script_dir/../moon.mod" ]; then
  repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd)
elif [ -f "$script_dir/../mooncoder/moon.mod" ]; then
  repo_root=$(CDPATH= cd -- "$script_dir/../mooncoder" && pwd)
else
  printf 'Cannot locate MoonCoder repository root from %s\n' "$script_dir" >&2
  exit 2
fi

profile="debug"
moon_flags=""
case "${1-}" in
  "")
    ;;
  --release|-r)
    profile="release"
    moon_flags="--release"
    ;;
  --debug)
    ;;
  -h|--help)
    cat <<'EOF'
Usage: sh scripts/build_linux.sh [--release]

Builds:
  - cmd/cli (native)
  - cmd/desktop_linux (native X11/EGL desktop GUI)

Outputs (kept after the build):
  dist-linux/mooncoder
  dist-linux/mooncoder-desktop
  dist-linux/mooncoder.desktop        (CLI launcher with icon)
  dist-linux/mooncoder-desktop.desktop
  dist-linux/mooncoder-cli.png
  dist-linux/mooncoder-desktop.png

Intermediate `_build` directories are removed after packaging; set KEEP_BUILD=1
to keep them for incremental rebuilds.
EOF
    exit 0
    ;;
  *)
    printf 'Unknown option: %s (try --help)\n' "$1" >&2
    exit 2
    ;;
esac
if [ "$#" -gt 1 ]; then
  printf '%s\n' "Too many arguments (try --help)" >&2
  exit 2
fi

if [ -n "${MOON_BIN-}" ]; then
  moon_bin=$MOON_BIN
elif command -v moon >/dev/null 2>&1; then
  moon_bin=moon
elif [ -n "${MOON_HOME-}" ] && [ -x "$MOON_HOME/bin/moon" ]; then
  moon_bin="$MOON_HOME/bin/moon"
else
  printf '%s\n' "moon was not found. Add the MoonBit toolchain bin directory to PATH or set MOON_HOME/MOON_BIN." >&2
  exit 2
fi

# PangoFT2/fontconfig discovery happens inside scripts/linux/linux_text_cc.sh; check
# the basics here first so missing packages fail with a direct message.
pkg_config=${PKG_CONFIG:-pkg-config}
if [ -f "$pkg_config" ]; then
  pkg_config_is_file=1
elif command -v "$pkg_config" >/dev/null 2>&1; then
  pkg_config_is_file=0
else
  printf '%s\n' "pkg-config is required to locate PangoFT2/fontconfig. Install pkg-config/pkgconf first." >&2
  exit 2
fi

run_pkg_config() {
  if [ "$pkg_config_is_file" -eq 1 ]; then
    "$pkg_config" "$@"
  else
    $pkg_config "$@"
  fi
}

if ! run_pkg_config --exists pangoft2 fontconfig; then
  printf '%s\n' "Missing PangoFT2/fontconfig development metadata. Install pango-devel and fontconfig-devel (or distro equivalents)." >&2
  exit 2
fi

# The archiver/indexer live next to the compiler wrapper; they may lose their
# executable bit when copied from Windows.
for wrapper in "$repo_root/scripts/linux/linux_text_cc.sh" "$repo_root/scripts/linux/ar" "$repo_root/scripts/linux/ranlib" "$repo_root/scripts/linux/patch_gpui_prebuild.sh" "$repo_root/cmd/desktop_linux/script/linux_text_cc.sh" "$repo_root/cmd/desktop_linux/script/ar" "$repo_root/cmd/desktop_linux/script/ranlib"; do
  if [ ! -f "$wrapper" ]; then
    printf 'Missing Linux toolchain wrapper: %s\n' "$wrapper" >&2
    exit 2
  fi
  if [ ! -x "$wrapper" ]; then
    chmod +x "$wrapper" 2>/dev/null || true
  fi
done

patch_gpui_prebuild() {
  sh "$repo_root/scripts/linux/patch_gpui_prebuild.sh" "$repo_root"
}

# MoonBit's incremental build tracks only native-stub's stub.c, not the
# stub_*.inc fragments it #includes; refresh stub.c mtime when a fragment is
# newer so the native stub is recompiled instead of reusing a stale object.
if [ -f "$repo_root/stub.c" ]; then
  for inc in "$repo_root"/stub_*.inc; do
    [ -f "$inc" ] || continue
    if [ "$inc" -nt "$repo_root/stub.c" ]; then
      touch "$repo_root/stub.c"
      printf '==> Refreshed stub.c mtime (newer %s)\n' "${inc##*/}"
      break
    fi
  done
fi

printf '==> Building CLI (%s)\n' "$profile"
(
  cd "$repo_root"
  # On a fresh checkout .mooncakes is not populated yet. `moon check` syncs it
  # without running the module prebuild hook, so patch that hook first.
  if [ ! -f "$repo_root/.mooncakes/f4ah6o/gpui/script/macos_text_prebuild.mbtx" ]; then
    # shellcheck disable=SC2086
    "$moon_bin" check --target native $moon_flags cmd/cli
  fi
  patch_gpui_prebuild
  # shellcheck disable=SC2086
  "$moon_bin" build --target native $moon_flags cmd/cli
)

printf '==> Building Linux desktop GUI (%s)\n' "$profile"
(
  cd "$repo_root/cmd/desktop_linux"
  # cmd/desktop_linux is a nested module with its own .mooncakes cache, and a
  # workspace containing the root module. Build only this module's root package.
  if [ ! -f "$repo_root/cmd/desktop_linux/.mooncakes/f4ah6o/gpui/script/macos_text_prebuild.mbtx" ]; then
    # shellcheck disable=SC2086
    "$moon_bin" check --target native $moon_flags .
  fi
  patch_gpui_prebuild
  # shellcheck disable=SC2086
  "$moon_bin" build --target native $moon_flags .
)

# MoonBit may emit `.exe` even on Linux; accept either artifact name.
resolve_out() {
  if [ -x "$1" ]; then
    printf '%s' "$1"
  elif [ -x "$1.exe" ]; then
    printf '%s' "$1.exe"
  else
    printf '%s' "$1"
  fi
}
cli_out=$(resolve_out "$repo_root/_build/native/$profile/build/cmd/cli/cli")
desktop_out=$(resolve_out "$repo_root/cmd/desktop_linux/_build/native/$profile/build/mooncoder/desktop_linux/desktop_linux")
if [ ! -x "$cli_out" ]; then
  printf 'Warning: expected CLI artifact not found at %s\n' "$cli_out" >&2
fi
if [ ! -x "$desktop_out" ]; then
  printf 'Warning: expected desktop artifact not found at %s\n' "$desktop_out" >&2
fi

# MoonBit emits the native binary as `desktop_linux.exe` on Linux too. Some
# desktop environments (e.g. UKUI/peony on openEuler) associate `*.exe` with the
# archive manager, so double-clicking it tries to open it as an archive and
# fails. Package an extensionless copy plus a launcher for easy start-up.
dist_dir="$repo_root/dist-linux"
mkdir -p "$dist_dir"
# Drop previous packaged outputs first so a failed copy can never leave a stale
# binary behind (runtime files like mooncoder-ui.json / logs are left alone).
rm -f "$dist_dir/mooncoder" "$dist_dir/mooncoder-desktop" "$dist_dir/mooncoder.desktop" "$dist_dir/mooncoder-desktop.desktop" "$dist_dir/mooncoder-cli.png" "$dist_dir/mooncoder-desktop.png"
icon_png="$repo_root/scripts/linux/mooncoder-desktop.png"
cli_icon_png="$repo_root/scripts/linux/mooncoder-cli.png"
if [ -x "$cli_out" ]; then
  cp -f "$cli_out" "$dist_dir/mooncoder"
  chmod +x "$dist_dir/mooncoder"
fi
if [ -f "$cli_icon_png" ]; then
  cp -f "$cli_icon_png" "$dist_dir/mooncoder-cli.png"
else
  printf 'Warning: CLI icon asset not found at %s\n' "$cli_icon_png" >&2
fi
if [ -f "$icon_png" ]; then
  cp -f "$icon_png" "$dist_dir/mooncoder-desktop.png"
else
  printf 'Warning: desktop icon asset not found at %s\n' "$icon_png" >&2
fi
# Linux ELF binaries cannot embed icons. Like the desktop launcher, provide a
# .desktop entry so the CLI also shows an icon in file managers/application
# menus; Terminal=true opens a terminal and runs the CLI in it.
if [ -x "$dist_dir/mooncoder" ]; then
  cat > "$dist_dir/mooncoder.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=MoonCoder CLI
Comment=MoonCoder command-line client
Exec=$dist_dir/mooncoder
Path=$dist_dir
Icon=$dist_dir/mooncoder-cli.png
Terminal=true
Categories=Development;
EOF
  chmod +x "$dist_dir/mooncoder.desktop"
fi
if [ -x "$desktop_out" ]; then
  cp -f "$desktop_out" "$dist_dir/mooncoder-desktop"
  chmod +x "$dist_dir/mooncoder-desktop"
  cat > "$dist_dir/mooncoder-desktop.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=MoonCoder
Comment=MoonCoder desktop client
Exec=$dist_dir/mooncoder-desktop
Path=$dist_dir
Icon=$dist_dir/mooncoder-desktop.png
StartupWMClass=gpui.mbt
Terminal=false
Categories=Development;
EOF
  chmod +x "$dist_dir/mooncoder-desktop.desktop"
fi

# Remove the intermediate `_build` directories (only the packaged programs in
# dist-linux/ are kept). Skip when packaging failed so the failure can be
# inspected, or when KEEP_BUILD=1 is set for incremental rebuilds.
if [ -x "$dist_dir/mooncoder" ] && [ -x "$dist_dir/mooncoder-desktop" ] && [ -f "$dist_dir/mooncoder-desktop.png" ] && [ -f "$dist_dir/mooncoder-cli.png" ]; then
  if [ "${KEEP_BUILD-0}" = "1" ]; then
    printf '==> Keeping build directories (KEEP_BUILD=1)\n'
  else
    printf '==> Cleaning build directories\n'
    rm -rf "$repo_root/_build" "$repo_root/cmd/desktop_linux/_build"
  fi
else
  printf 'Warning: packaging incomplete, keeping build directories for inspection\n' >&2
fi

printf '==> Done\n'
if [ -x "$dist_dir/mooncoder" ]; then
  printf '  CLI:     %s/mooncoder\n' "$dist_dir"
  printf '  CLI Launcher: %s/mooncoder.desktop\n' "$dist_dir"
fi
if [ -x "$dist_dir/mooncoder-desktop" ]; then
  printf '  Desktop: %s/mooncoder-desktop\n' "$dist_dir"
  printf '  Launcher: %s/mooncoder-desktop.desktop\n' "$dist_dir"
else
  printf 'Warning: desktop binary was not packaged into %s\n' "$dist_dir" >&2
fi
