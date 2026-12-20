#!/bin/sh
# gpui resolves package-level "cc"/"stub-cc" entries relative to the workspace
# root (cmd/desktop_linux), so provide the expected
# script/linux_text_cc.sh path here and delegate to MoonCoder's wrapper, which
# supports enterprise PangoFT2 1.49.3+ via its compatibility shim.
exec sh "$(dirname "$0")/../../../scripts/linux/linux_text_cc.sh" "$@"
