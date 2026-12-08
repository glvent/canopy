## The vendored-C smoke module: bundled C compiles, links and runs on this platform.
import std/unittest

import canopy/ext/smoke/smoke

func reference(text: string): uint32 =
  result = 2166136261'u32
  for c in text:
    result = (result xor uint32(ord(c)))*16777619'u32

suite "vendored C":
  test "the bundled C computes what the Nim reference does":
    check fnv1a("") == 2166136261'u32
    check fnv1a("a") == 0xe40c292c'u32
    check fnv1a("foobar") == 0xbf9cf968'u32
    for text in ["canopy", "界", "\0\xff"]: check fnv1a(text) == reference(text)
    check fnv1a([1'u8, 2, 3]) == reference("\x01\x02\x03")

  test "the compiler reports a C standard or none":
    check cStandard() == 0 or cStandard() >= 199409
