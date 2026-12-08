## A trivial module that compiles bundled C (Canopy extension). Not re-exported by
## `import canopy`.
##
## Canopy's core is Nim only. A module under `canopy/ext/` may compile C sources that ship in
## `canopy/vendor/<library>/`, and only an application that imports that module builds them. This
## one exists to prove the arrangement on every platform CI builds: the C file is found next to
## an installed package, compiles with the platform's compiler, and links. It has no other use.
import std/os

const vendor = currentSourcePath().parentDir.parentDir.parentDir/"vendor"/"smoke"

{.compile: vendor/"smoke.c".}

proc canopy_smoke_fnv1a(data: ptr UncheckedArray[byte], len: csize_t): uint32 {.importc, cdecl.}
proc canopy_smoke_stdc(): clong {.importc, cdecl.}

proc fnv1a*(data: openArray[byte]): uint32 =
  ## FNV-1a, 32 bits, computed by the bundled C.
  if data.len == 0: canopy_smoke_fnv1a(nil, 0)
  else: canopy_smoke_fnv1a(cast[ptr UncheckedArray[byte]](unsafeAddr data[0]), csize_t(data.len))

proc fnv1a*(text: string): uint32 =
  fnv1a(text.toOpenArrayByte(0, text.high))

proc cStandard*(): int = int(canopy_smoke_stdc())
  ## The C standard the bundled file was compiled as, such as 201112, or 0 when the compiler
  ## does not say.
