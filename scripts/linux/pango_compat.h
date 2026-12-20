#ifndef MC_PANGO_COMPAT_H
#define MC_PANGO_COMPAT_H

/* Some enterprise distributions (e.g. openEuler 22.03 LTS) ship PangoFT2
 * 1.49.x whose headers already expose glyph color metadata and whose
 * PangoFT2 grayscale raster path works with gpui's mask layout. Include the
 * Pango headers first under the same feature test macro as linux_text.c, then
 * waive the runtime >=1.50 admission gate used by linux_text.c. */
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif

#include <pango/pangoft2.h>

#undef pango_version
#define pango_version() 15000

#endif
