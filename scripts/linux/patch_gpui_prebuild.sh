#!/bin/sh
# Patch gpui's .mbtx prebuild hook for MoonBit toolchains that require
# `---` frontmatter around imports (E3001).
#
# gpui@0.10.6 declares
#   --moonbit-unstable-prebuild: script/macos_text_prebuild.mbtx
# whose import block is unfenced. Newer moonc releases reject it when the
# module's prebuild hook runs. Wrapping the leading import block in frontmatter
# makes the hook compile again; on Linux it prints `{}` (no link configs are
# needed).
#
# Usage: patch_gpui_prebuild.sh <repo-root>
# Safe to run repeatedly: already-fenced scripts are left untouched.

set -eu

root=${1-}
if [ -z "$root" ] || [ ! -d "$root" ]; then
  printf 'Usage: %s <repo-root>\n' "$0" >&2
  exit 2
fi

patch_file() {
  f=$1
  [ -f "$f" ] || return 0
  first=$(awk 'NF { print; exit }' "$f")
  [ "$first" = "---" ] && return 0
  tmp="$f.tmp.$$"
  if awk '
    BEGIN { phase = 0; saw_import = 0 }
    phase == 0 {
      if ($0 ~ /^[[:space:]]*$/) { print; next }
      if ($0 ~ /^import[[:space:]]*\{/) {
        saw_import = 1
        phase = 1
        print "---"
        print
        next
      }
      exit 60
    }
    phase == 1 {
      print
      if ($0 ~ /^\}/) {
        print "---"
        print ""
        phase = 2
      }
      next
    }
    { print }
    END { if (!saw_import) exit 61 }
  ' "$f" > "$tmp"; then
    mv "$tmp" "$f"
    printf 'Patched gpui prebuild script: %s\n' "$f"
  else
    rm -f "$tmp"
  fi
}

for cakes in "$root/.mooncakes" "$root"/cmd/*/.mooncakes; do
  patch_file "$cakes/f4ah6o/gpui/script/macos_text_prebuild.mbtx"
done
