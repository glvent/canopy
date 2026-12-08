/* Canopy's vendored-C smoke test. Written for Canopy; MIT, like the rest of the package. */
#include "smoke.h"

uint32_t canopy_smoke_fnv1a(const unsigned char *data, size_t len) {
  uint32_t hash = 2166136261u;
  size_t i;
  for (i = 0; i < len; i++) {
    hash ^= data[i];
    hash *= 16777619u;
  }
  return hash;
}

long canopy_smoke_stdc(void) {
#ifdef __STDC_VERSION__
  return __STDC_VERSION__;
#else
  return 0;
#endif
}
