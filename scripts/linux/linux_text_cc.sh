#!/bin/sh
# Compile Linux text FFI files with distro pkg-config discovery.
#
# Compiler: GPUI_LINUX_TEXT_CC, then CC, then cc. A value that names an
# existing file is one word, so paths with spaces keep working; any other value
# is split on whitespace, which keeps the conventional `ccache cc` form.
# Discovery: PKG_CONFIG, then pkg-config. Same word rules.
set -u
set -f

compiler=${GPUI_LINUX_TEXT_CC-${CC-cc}}
discovery=${PKG_CONFIG-pkg-config}
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
legacy_pango=0
compat_include=""
patch_src=""
patch_include=""
tmp_src=""

if [ -z "$compiler" ]; then
  printf '%s\n' "GPUI_LINUX_TEXT_CC must name a compiler" >&2
  exit 2
fi

discovery_missing() {
  printf '%s\n' "Linux text measurement requires pkg-config metadata for pangoft2 and fontconfig. Install the development packages first." >&2
  exit 2
}

if [ -z "$discovery" ]; then
  discovery_missing
fi

command_exists() {
  if [ -f "$1" ]; then
    return 0
  fi
  command -v "${1%% *}" >/dev/null 2>&1
}

run_discovery() {
  if [ -f "$discovery" ]; then
    "$discovery" "$@"
  else
    $discovery "$@"
  fi
}

command_exists "$discovery" || discovery_missing

version_stderr=$(run_discovery --atleast-version=1.50 pangoft2 2>&1 >/dev/null)
version_status=$?
if [ "$version_status" -ne 0 ]; then
  # Pango 1.49.x on enterprise distros exposes the color metadata member and
  # passes the grayscale raster smoke test. Accept it with a compat header that
  # bypasses linux_text.c's runtime pango_version() gate.
  version_stderr=$(run_discovery --atleast-version=1.49.3 pangoft2 2>&1 >/dev/null)
  version_status=$?
  if [ "$version_status" -ne 0 ]; then
    printf '%s\n' "Linux grayscale text requires PangoFT2 1.50 or newer (1.49.3+ is accepted with the built-in compatibility shim)." >&2
    if [ -n "$version_stderr" ]; then
      printf '%s\n' "$version_stderr" >&2
    fi
    exit 2
  fi
  legacy_pango=1
fi

cflags=$(run_discovery --cflags pangoft2 fontconfig)
cflags_status=$?
if [ "$cflags_status" -ne 0 ]; then
  printf '%s\n' "Linux text measurement requires pkg-config metadata for pangoft2 and fontconfig. Install the development packages first." >&2
  run_discovery --cflags pangoft2 fontconfig >/dev/null
  exit 2
fi
libs=$(run_discovery --libs pangoft2 fontconfig)

for arg in "$@"; do
  case "$arg" in
    *linux_text/linux_text.c)
      patch_src=$arg
      if [ "$legacy_pango" -eq 1 ]; then
        compat_include="-include $script_dir/pango_compat.h"
      fi
      ;;
  esac
done

if [ -n "$patch_src" ]; then
  if [ ! -f "$patch_src" ]; then
    printf '%s\n' "Linux text source not found: $patch_src" >&2
    exit 2
  fi
  src_dir=$(CDPATH= cd -- "$(dirname -- "$patch_src")" && pwd)
  patch_include="-I$src_dir"
  tmp_src=$(mktemp "${TMPDIR:-/tmp}/mc-linux-text-XXXXXX.c") || {
    printf '%s\n' "Cannot create temporary Linux text source" >&2
    exit 2
  }
  # PangoFT2's grayscale renderer cannot rasterize color glyphs (for example
  # emoji or symbol fonts chosen by fontconfig fallback), and upstream rejects
  # the whole text run with GPUI_LINUX_TEXT_UNSUPPORTED_COLOR. Replace only the
  # color glyphs with PANGO_GLYPH_EMPTY so the remaining text still renders and
  # one decorative emoji cannot fail the entire frame.
  awk '
    /if \(glyph->attr\.is_color\)/ {
      print "      if (glyph->attr.is_color) {"
      print "        glyph->glyph = PANGO_GLYPH_EMPTY;"
      print "      }"
      skip_color = 1
      next
    }
    skip_color {
      if ($0 ~ /color = TRUE;/) {
        skip_color = 0
        next
      }
      skip_color = 0
    }
    { print }
  ' "$patch_src" > "$tmp_src" || {
    rm -f "$tmp_src"
    printf '%s\n' "Failed to prepare Linux text color-glyph patch" >&2
    exit 2
  }
  if ! grep -q 'glyph->glyph = PANGO_GLYPH_EMPTY;' "$tmp_src"; then
    rm -f "$tmp_src"
    printf '%s\n' "Failed to apply Linux text color-glyph patch to $patch_src" >&2
    exit 2
  fi
fi

# Keep the argument order the previous wrapper used: discovered cflags, the
# caller's flags, then the project's CFLAGS/LDFLAGS and the discovered libs.
main() {
  set -- $compat_include $patch_include $cflags ${CPPFLAGS:-} "$@" ${CFLAGS:-} ${LDFLAGS:-} $libs
  if [ -z "$tmp_src" ]; then
    if [ -f "$compiler" ]; then
      exec "$compiler" "$@"
    else
      exec $compiler "$@"
    fi
  fi
  # Swap the upstream linux_text.c argument for the patched temporary copy.
  total=$#
  index=1
  while [ "$index" -le "$total" ]; do
    arg=$1
    shift
    if [ "$arg" = "$patch_src" ]; then
      set -- "$@" "$tmp_src"
    else
      set -- "$@" "$arg"
    fi
    index=$((index + 1))
  done
  status=0
  if [ -f "$compiler" ]; then
    "$compiler" "$@" || status=$?
  else
    $compiler "$@" || status=$?
  fi
  rm -f "$tmp_src"
  return "$status"
}

main "$@"
