## Kitty graphics sequence builder tests.
import std/[strutils, unittest]

import canopy/core/styling/style
import canopy/runtime/terminal/graphics

suite "Kitty graphics":
  test "a small image is one command with every key":
    check transmitImage(7, "\x01\x02\x03\xff", 1, 1) ==
      "\e_Ga=T,U=1,q=2,f=32,s=1,v=1,c=1,r=1,i=7,m=0;AQID/w==\e\\"
    check transmitImage(7, "abc", 1, 1, ImageFormat.Rgb, columns = 2) ==
      "\e_Ga=T,U=1,q=2,f=24,s=1,v=1,c=2,r=1,i=7,m=0;YWJj\e\\"
    check transmitImage(7, "PNGDATA", 9, 9, ImageFormat.Png).contains("f=100,s=9,v=9")

  test "large images are split into 4096-byte chunks":
    let pixels = repeat('\0', 64 * 64 * 4)
    let commands = transmitImage(0xABCDEF, pixels, 64, 64).split("\e\\")
    check commands[^1] == ""
    let chunks = commands[0..^2]
    check chunks.len == 6
    check chunks[0].startsWith("\e_Ga=T,") and chunks[0].contains("i=11259375,m=1;")
    for chunk in chunks[1..^2]: check chunk.startsWith("\e_Gm=1;") and chunk.len == 4096 + 7
    check chunks[^1].startsWith("\e_Gm=0;")

  test "ids and sizes are checked":
    expect ValueError: discard transmitImage(0, "\0\0\0\0", 1, 1)
    expect ValueError: discard transmitImage(MaxImageId + 1, "\0\0\0\0", 1, 1)
    expect ValueError: discard transmitImage(1, "\0\0\0", 1, 1)
    expect ValueError: discard transmitImage(1, "", 0, 0, ImageFormat.Png)
    expect ValueError: discard deleteImage(-1)

  test "delete and placeholder style":
    check deleteImage(42) == "\e_Ga=d,d=I,q=2,i=42\e\\"
    check placeholderStyle(0x010203) == initStyle().withFg(rgbColor(1, 2, 3)).withBg(ColorKind.Reset)
    check ImagePlaceholder == "\u{10EEEE}"
