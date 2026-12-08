/* Canopy's vendored-C smoke test. Written for Canopy; MIT, like the rest of the package. */
#ifndef CANOPY_VENDOR_SMOKE_H
#define CANOPY_VENDOR_SMOKE_H

#include <stddef.h>
#include <stdint.h>

/* FNV-1a, 32 bits, of `len` bytes at `data`. */
uint32_t canopy_smoke_fnv1a(const unsigned char *data, size_t len);

/* The C standard the file was compiled as: `__STDC_VERSION__`, or 0 when undefined. */
long canopy_smoke_stdc(void);

#endif
