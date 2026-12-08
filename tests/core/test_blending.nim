## Color math, style alpha, translucent compositing, blit and the buffer text helpers.
import std/[json, options, unittest]

import canopy

const Placeholder = "\xF4\x8E\xBB\xAE"

proc cellAt(buf: Buffer, x, y: int): Cell = buf[x, y]

suite "color math":
  setup: resetTerminalPalette()

  test "toRgb resolves Reset, named and indexed colors through the thread palette":
    check toRgb(rgbColor(1, 2, 3)) == [1'u8, 2, 3]
    check toRgb(color(ColorKind.Reset)) == [229'u8, 229, 229]
    check toRgb(color(ColorKind.Reset), ColorChannel.Background) == [0'u8, 0, 0]
    check toRgb(color(ColorKind.Red)) == toRgb(indexedColor(1))
    check toRgb(indexedColor(16)) == [0'u8, 0, 0]
    check toRgb(indexedColor(231)) == [255'u8, 255, 255]
    var palette = defaultTerminalPalette()
    palette.fg = [10'u8, 20, 30]
    palette.bg = [40'u8, 50, 60]
    palette.ansi[1] = [200'u8, 1, 2]
    setTerminalPalette(palette)
    check terminalPalette() == palette
    check toRgb(color(ColorKind.Reset)) == [10'u8, 20, 30]
    check toRgb(color(ColorKind.Reset), ColorChannel.Background) == [40'u8, 50, 60]
    check toRgb(color(ColorKind.Reset), ColorChannel.Underline) == [10'u8, 20, 30]
    check toRgb(color(ColorKind.Red)) == [200'u8, 1, 2]
    check toRgb(indexedColor(1)) == [200'u8, 1, 2]
    check toRgb(indexedColor(200)) == toRgb(indexedColor(200), ColorChannel.Background)
    resetTerminalPalette()
    check terminalPalette() == defaultTerminalPalette()

  test "blend rounds to nearest and keeps both ends exact":
    let white = [255'u8, 255, 255]
    let black = [0'u8, 0, 0]
    check blend(white, black, 0) == black
    check blend(white, black, 255) == white
    check blend(white, black, 128) == [128'u8, 128, 128]
    check blend(white, black, 127) == [127'u8, 127, 127]
    check blend([200'u8, 100, 0], [0'u8, 100, 200], 64) == [50'u8, 100, 150]
    for alpha in 0..255:
      for s in [0, 1, 127, 128, 254, 255]:
        for d in [0, 1, 127, 128, 254, 255]:
          let expected = uint8((s*alpha + d*(255-alpha) + 127) div 255)
          check blend([uint8(s), 0, 0], [uint8(d), 0, 0], uint8(alpha))[0] == expected
    check blend(color(ColorKind.Red), color(ColorKind.Reset), 255) == color(ColorKind.Red)
    check blend(color(ColorKind.Red), color(ColorKind.Reset), 0) == color(ColorKind.Reset)
    check blend(rgbColor(255, 0, 0), color(ColorKind.Reset), 128) == rgbColor(128, 0, 0)
    check blend(rgbColor(255, 0, 0), color(ColorKind.Reset), 128, ColorChannel.Foreground,
        ColorChannel.Foreground) == rgbColor(242, 114, 114)

  test "luminance and contrast follow WCAG 2":
    check luminance([0'u8, 0, 0]) == 0.0
    check abs(luminance([255'u8, 255, 255]) - 1.0) < 1e-9
    check abs(luminance([255'u8, 0, 0]) - 0.2126) < 1e-9
    check abs(contrastRatio([0'u8, 0, 0], [255'u8, 255, 255]) - 21.0) < 1e-9
    check contrastRatio([255'u8, 255, 255], [0'u8, 0, 0]) == contrastRatio([0'u8, 0, 0], [255'u8,
        255, 255])
    check contrastRatio([9'u8, 9, 9], [9'u8, 9, 9]) == 1.0
    check abs(contrastRatio([119'u8, 119, 119], [255'u8, 255, 255]) - 4.478) < 0.001
    check abs(contrastRatio(rgbColor(255, 255, 255), color(ColorKind.Reset)) - 21.0) < 1e-9
    check luminance(color(ColorKind.Reset), ColorChannel.Background) == 0.0

  test "hex colors parse in four lengths":
    check parseColor("#fa0") == rgbColor(255, 170, 0)
    check parseColor("#FA08") == rgbColor(255, 170, 0)
    check parseColor("#ffaa00") == rgbColor(255, 170, 0)
    check parseColor("#ffaa0080") == rgbColor(255, 170, 0)
    check parseColorAlpha("#fa0") == (color: rgbColor(255, 170, 0), alpha: 255'u8)
    check parseColorAlpha("#fa08") == (color: rgbColor(255, 170, 0), alpha: 136'u8)
    check parseColorAlpha("#ffaa0080") == (color: rgbColor(255, 170, 0), alpha: 128'u8)
    check parseColorAlpha("red") == (color: color(ColorKind.Red), alpha: 255'u8)
    check parseColorAlpha("240") == (color: indexedColor(240), alpha: 255'u8)
    for bad in ["#", "#f", "#ff", "#fffff", "#fffffff", "#fffffffff", "#ggg", "#12 4"]:
      expect ValueError: discard parseColor(bad)
      expect ValueError: discard parseColorAlpha(bad)

suite "style alpha":
  test "alpha travels with its color through builders and patch":
    let veil = initStyle().withBg(rgbColor(0, 0, 0), 128)
    check veil.bgAlpha == some(128'u8)
    check veil.withBg(rgbColor(1, 1, 1)).bgAlpha.isNone
    check veil.withBg(ColorKind.Red).bgAlpha.isNone
    check initStyle().withFg(rgbColor(1, 2, 3), 999).fgAlpha == some(255'u8)
    check initStyle().withFg(rgbColor(1, 2, 3), -4).fgAlpha == some(0'u8)
    check initStyle().withFgAlpha(40).fgAlpha == some(40'u8)
    check initStyle().withBgAlpha(300).bgAlpha == some(255'u8)
    # An overlay color replaces the base's alpha; an overlay alpha alone restyles the base color.
    check veil.patch(initStyle().withBg(rgbColor(9, 9, 9))).bgAlpha.isNone
    check veil.patch(initStyle().withBgAlpha(10)) == initStyle().withBg(rgbColor(0, 0, 0), 10)
    check initStyle().withFg(rgbColor(1, 1, 1)).patch(veil).bgAlpha == some(128'u8)
    check initStyle().withFg(rgbColor(1, 1, 1), 7).patch(veil).fgAlpha == some(7'u8)
    check resetStyle().fgAlpha.isNone and resetStyle().bgAlpha.isNone

  test "JSON writes alpha only when set and rejects bad values":
    let plain = initStyle().withFg(rgbColor(1, 2, 3))
    check not plain.toJson.hasKey("fgAlpha") and not plain.toJson.hasKey("bgAlpha")
    let styled = initStyle().withFg(rgbColor(1, 2, 3), 200).withBg(indexedColor(4), 0).bold()
    check styled.toJson["fgAlpha"].getInt == 200
    check styled.toJson["bgAlpha"].getInt == 0
    check styleFromJson(styled.toJson) == styled
    var theme: Theme
    theme["veil"] = styled
    check themeFromJson(theme.toJson) == theme
    for bad in ["""{"fgAlpha": 256}""", """{"bgAlpha": -1}""", """{"bgAlpha": "80"}""",
        """{"fgAlpha": 1.5}"""]:
      expect ValueError: discard styleFromJson(parseJson(bad))

suite "translucent compositing":
  setup: resetTerminalPalette()

  test "an opaque style takes the fast path unchanged":
    var buf = initBuffer(initRect(0, 0, 4, 1))
    buf.setString(0, 0, "ab", initStyle().withFg(ColorKind.Red).withBg(ColorKind.Blue))
    check buf.cellAt(0, 0).fg == color(ColorKind.Red)
    check buf.cellAt(0, 0).bg == color(ColorKind.Blue)
    buf.setStyle(buf.area, initStyle().withBg(rgbColor(1, 2, 3), 255))
    check buf.cellAt(0, 0).bg == rgbColor(1, 2, 3)
    check buf.cellAt(0, 0).fg == color(ColorKind.Red)

  test "a translucent background blends and tints the glyph under it":
    var buf = initBuffer(initRect(0, 0, 4, 1))
    buf.setString(0, 0, "ab", initStyle().withFg(rgbColor(255, 255, 255)).withBg(rgbColor(0, 0, 200)))
    buf.setStyle(buf.area, initStyle().withBg(rgbColor(255, 0, 0), 128))
    check buf.cellAt(0, 0).symbol == "a"
    check buf.cellAt(0, 0).bg == rgbColor(128, 0, 100)
    check buf.cellAt(0, 0).fg == rgbColor(255, 127, 127)
    # A blank cell has no glyph to tint; its default colors resolve through the palette.
    check buf.cellAt(3, 0).bg == rgbColor(128, 0, 0)
    check buf.cellAt(3, 0).fg == color(ColorKind.Reset)
    buf.setStyle(buf.area, initStyle().withBg(rgbColor(9, 9, 9), 0))
    check buf.cellAt(0, 0).bg == rgbColor(128, 0, 100)
    check buf.cellAt(0, 0).fg == rgbColor(255, 127, 127)

  test "a translucent foreground fades toward the cell's new background":
    var buf = initBuffer(initRect(0, 0, 2, 1))
    buf.setString(0, 0, "a", initStyle().withBg(rgbColor(0, 0, 100)))
    buf.setStyle(buf.area, initStyle().withFg(rgbColor(200, 200, 200), 128))
    check buf.cellAt(0, 0).fg == rgbColor(100, 100, 150)
    check buf.cellAt(0, 0).bg == rgbColor(0, 0, 100)
    buf.setStyle(buf.area, initStyle().withFg(rgbColor(255, 255, 255), 128).withBg(rgbColor(0, 0,
        0), 255))
    check buf.cellAt(0, 0).bg == rgbColor(0, 0, 0)
    check buf.cellAt(0, 0).fg == rgbColor(128, 128, 128)

  test "a style with its own foreground does not tint the glyph":
    var buf = initBuffer(initRect(0, 0, 2, 1))
    buf.setString(0, 0, "a", initStyle().withFg(rgbColor(255, 255, 255)))
    buf.setStyle(buf.area, initStyle().withFg(rgbColor(0, 255, 0)).withBg(rgbColor(255, 0, 0), 128))
    check buf.cellAt(0, 0).bg == rgbColor(128, 0, 0)
    check buf.cellAt(0, 0).fg == rgbColor(0, 255, 0)

  test "a Kitty placeholder keeps its foreground exactly":
    var buf = initBuffer(initRect(0, 0, 2, 1))
    let id = rgbColor(0, 0, 42)
    buf.setString(0, 0, Placeholder, initStyle().withFg(id))
    buf.setStyle(buf.area, initStyle().withBg(rgbColor(255, 0, 0), 128))
    check buf.cellAt(0, 0).fg == id
    check buf.cellAt(0, 0).bg == rgbColor(128, 0, 0)
    buf.setStyle(buf.area, initStyle().withFg(rgbColor(0, 0, 7), 10))
    check buf.cellAt(0, 0).fg == rgbColor(0, 0, 7)

  test "spaces written under a translucent background keep the text below":
    var buf = initBuffer(initRect(0, 0, 6, 1))
    buf.setString(0, 0, "hello", initStyle().withFg(rgbColor(255, 255, 255)))
    buf.setString(0, 0, "   X", initStyle().withBg(rgbColor(255, 0, 0), 128))
    check buf.rowText(0) == "helXo "
    check buf.cellAt(0, 0).fg == rgbColor(255, 127, 127)
    check buf.cellAt(0, 0).bg == rgbColor(128, 0, 0)
    check buf.cellAt(4, 0).bg == color(ColorKind.Reset)
    # An opaque background still erases.
    buf.setString(0, 0, "  ", initStyle().withBg(rgbColor(1, 1, 1)))
    check buf.rowText(0) == "  lXo "

suite "blit":
  setup: resetTerminalPalette()

  proc source(): Buffer =
    result = initBuffer(initRect(10, 10, 4, 2))
    result.setString(10, 10, "abcd", initStyle().withFg(rgbColor(255, 255, 255)).withBg(rgbColor(
        200, 0, 0)))
    result.setString(10, 11, "e  h", initStyle())

  test "copies a rectangle to a position and clips on every side":
    var dst = initBuffer(initRect(0, 0, 6, 3))
    dst.blit(source(), initPosition(1, 1))
    check dst.rows == @["      ", " abcd ", " e  h "]
    check dst.cellAt(1, 1).bg == rgbColor(200, 0, 0)
    dst = initBuffer(initRect(0, 0, 6, 3))
    dst.blit(source(), initRect(11, 10, 2, 1), initPosition(0, 0))
    check dst.rows == @["bc    ", "      ", "      "]
    dst = initBuffer(initRect(0, 0, 6, 3))
    dst.blit(source(), initPosition(4, 2))
    check dst.rows == @["      ", "      ", "    ab"]
    # A source rectangle reaching outside the source keeps its offset.
    dst = initBuffer(initRect(0, 0, 6, 3))
    dst.blit(source(), initRect(8, 9, 4, 3), initPosition(0, 0))
    check dst.rows == @["      ", "  ab  ", "  e   "]
    dst = initBuffer(initRect(2, 2, 3, 1))
    dst.blit(source(), initPosition(1, 2))
    check dst.rows == @["bcd"]
    dst.blit(source(), initRect(50, 50, 2, 2), initPosition(2, 2))
    dst.blit(source(), initPosition(2, 2), 0)
    check dst.rows == @["bcd"]

  test "a wide grapheme is copied whole or skipped":
    var wide = initBuffer(initRect(0, 0, 4, 1))
    wide.setString(0, 0, "a界b", initStyle())
    var dst = initBuffer(initRect(0, 0, 4, 1))
    dst.blit(wide, initPosition(0, 0))
    check dst.rowText(0) == "a界b"
    dst = initBuffer(initRect(0, 0, 2, 1))
    dst.blit(wide, initPosition(0, 0))
    check dst.rowText(0) == "a "
    dst = initBuffer(initRect(0, 0, 4, 1))
    dst.blit(wide, initRect(2, 0, 2, 1), initPosition(0, 0))
    check dst.rowText(0) == " b  "
    dst = initBuffer(initRect(0, 0, 4, 1))
    dst.blit(wide, initRect(0, 0, 2, 1), initPosition(0, 0))
    check dst.rowText(0) == "a   "

  test "alpha blends backgrounds, fades glyphs and tints what a blank cell covers":
    var dst = initBuffer(initRect(0, 0, 4, 2))
    dst.setString(0, 0, "wxyz", initStyle().withFg(rgbColor(0, 255, 0)).withBg(rgbColor(0, 0, 200)))
    dst.setString(0, 1, "wxyz", initStyle().withFg(rgbColor(0, 255, 0)).withBg(rgbColor(0, 0, 200)))
    dst.blit(source(), initPosition(0, 0), 128)
    check dst.rows == @["abcd", "exyh"]
    check dst.cellAt(0, 0).bg == rgbColor(100, 0, 100)
    check dst.cellAt(0, 0).fg == rgbColor(128, 128, 228)
    # Row 1's blank source cells keep `x` and `y`, tinted by the source's default background.
    check dst.cellAt(1, 1).bg == rgbColor(0, 0, 100)
    check dst.cellAt(1, 1).fg == rgbColor(0, 127, 0)

  test "a placeholder is copied unblended and never tinted":
    var src = initBuffer(initRect(0, 0, 2, 1))
    src.setString(0, 0, Placeholder, initStyle().withFg(rgbColor(0, 0, 9)))
    var dst = initBuffer(initRect(0, 0, 2, 1))
    dst.setStyle(dst.area, initStyle().withBg(rgbColor(200, 200, 200)))
    dst.blit(src, initPosition(0, 0), 100)
    check dst.cellAt(0, 0).fg == rgbColor(0, 0, 9)
    check dst.cellAt(0, 0).bg == color(ColorKind.Reset)
    var veil = initBuffer(initRect(0, 0, 2, 1))
    veil.setStyle(veil.area, initStyle().withBg(rgbColor(255, 0, 0)))
    dst.blit(veil, initPosition(0, 0), 128)
    check dst.cellAt(0, 0).fg == rgbColor(0, 0, 9)
    check dst.cellAt(0, 0).bg == rgbColor(128, 0, 0)

  test "blitIf copies only the cells the predicate accepts":
    var dst = initBuffer(initRect(0, 0, 4, 2))
    dst.setString(0, 0, "....", initStyle())
    dst.setString(0, 1, "....", initStyle())
    dst.blitIf(source(), source().area, initPosition(0, 0),
      proc(cell: Cell): bool = cell.symbol != " ")
    check dst.rows == @["abcd", "e..h"]
    dst.blitIf(source(), source().area, initPosition(0, 0), proc(cell: Cell): bool = false)
    check dst.rows == @["abcd", "e..h"]

suite "buffer text helpers":
  test "rowText takes an absolute row and rows reads them all":
    var buf = initBuffer(initRect(3, 5, 6, 2))
    buf.setString(3, 5, "a界b", initStyle())
    buf.setString(4, 6, "hi", initStyle())
    check buf.rowText(5) == "a界b  "
    check buf.rows == @["a界b  ", " hi   "]

  test "findText returns absolute cell positions and whole graphemes only":
    var buf = initBuffer(initRect(3, 5, 8, 2))
    buf.setString(3, 5, "a界bc", initStyle())
    buf.setString(4, 6, "hi hi", initStyle())
    check buf.findText("bc") == some(initPosition(6, 5))
    check buf.findText("界") == some(initPosition(4, 5))
    check buf.findText("hi") == some(initPosition(4, 6))
    check buf.findText("nope").isNone
    check buf.findText("").isNone
