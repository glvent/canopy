## Kitty graphics protocol sequences for Unicode placeholder images (Canopy extension). Import
## `canopy/runtime/terminal/graphics` explicitly.
##
## The procs only build strings; send them with `Terminal.write` or `AnsiBackend.write`. An image
## shows through cells holding `ImagePlaceholder` styled with `placeholderStyle(id)`, so it moves,
## clips and disappears with those cells like any other text. Every command asks for no reply
## (`q=2`), so nothing comes back on input.
import std/[base64, unicode]

import ../../core/styling/style

type ImageFormat* {.pure.} = enum
  ## Pixel data layout: 8-bit RGB, 8-bit RGBA, or a PNG file.
  Rgb, Rgba, Png

const
  ImagePlaceholder* = "\u{10EEEE}"
    ## The character a placeholder cell holds; its foreground color names the image.
  MaxImageId* = 0xFFFFFF ## Ids fit the 24 bits of a placeholder's RGB foreground.
  ChunkSize = 4096       ## Base64 bytes per command, the protocol's limit.
  PlaceholderDiacritics*: array[297, int32] = [
    0x0305, 0x030D, 0x030E, 0x0310, 0x0312, 0x033D, 0x033E, 0x033F, 0x0346, 0x034A, 0x034B, 0x034C,
    0x0350, 0x0351, 0x0352, 0x0357, 0x035B, 0x0363, 0x0364, 0x0365, 0x0366, 0x0367, 0x0368, 0x0369,
    0x036A, 0x036B, 0x036C, 0x036D, 0x036E, 0x036F, 0x0483, 0x0484, 0x0485, 0x0486, 0x0487, 0x0592,
    0x0593, 0x0594, 0x0595, 0x0597, 0x0598, 0x0599, 0x059C, 0x059D, 0x059E, 0x059F, 0x05A0, 0x05A1,
    0x05A8, 0x05A9, 0x05AB, 0x05AC, 0x05AF, 0x05C4, 0x0610, 0x0611, 0x0612, 0x0613, 0x0614, 0x0615,
    0x0616, 0x0617, 0x0657, 0x0658, 0x0659, 0x065A, 0x065B, 0x065D, 0x065E, 0x06D6, 0x06D7, 0x06D8,
    0x06D9, 0x06DA, 0x06DB, 0x06DC, 0x06DF, 0x06E0, 0x06E1, 0x06E2, 0x06E4, 0x06E7, 0x06E8, 0x06EB,
    0x06EC, 0x0730, 0x0732, 0x0733, 0x0735, 0x0736, 0x073A, 0x073D, 0x073F, 0x0740, 0x0741, 0x0743,
    0x0745, 0x0747, 0x0749, 0x074A, 0x07EB, 0x07EC, 0x07ED, 0x07EE, 0x07EF, 0x07F0, 0x07F1, 0x07F3,
    0x0816, 0x0817, 0x0818, 0x0819, 0x081B, 0x081C, 0x081D, 0x081E, 0x081F, 0x0820, 0x0821, 0x0822,
    0x0823, 0x0825, 0x0826, 0x0827, 0x0829, 0x082A, 0x082B, 0x082C, 0x082D, 0x0951, 0x0953, 0x0954,
    0x0F82, 0x0F83, 0x0F86, 0x0F87, 0x135D, 0x135E, 0x135F, 0x17DD, 0x193A, 0x1A17, 0x1A75, 0x1A76,
    0x1A77, 0x1A78, 0x1A79, 0x1A7A, 0x1A7B, 0x1A7C, 0x1B6B, 0x1B6D, 0x1B6E, 0x1B6F, 0x1B70, 0x1B71,
    0x1B72, 0x1B73, 0x1CD0, 0x1CD1, 0x1CD2, 0x1CDA, 0x1CDB, 0x1CE0, 0x1DC0, 0x1DC1, 0x1DC3, 0x1DC4,
    0x1DC5, 0x1DC6, 0x1DC7, 0x1DC8, 0x1DC9, 0x1DCB, 0x1DCC, 0x1DD1, 0x1DD2, 0x1DD3, 0x1DD4, 0x1DD5,
    0x1DD6, 0x1DD7, 0x1DD8, 0x1DD9, 0x1DDA, 0x1DDB, 0x1DDC, 0x1DDD, 0x1DDE, 0x1DDF, 0x1DE0, 0x1DE1,
    0x1DE2, 0x1DE3, 0x1DE4, 0x1DE5, 0x1DE6, 0x1DFE, 0x20D0, 0x20D1, 0x20D4, 0x20D5, 0x20D6, 0x20D7,
    0x20DB, 0x20DC, 0x20E1, 0x20E7, 0x20E9, 0x20F0, 0x2CEF, 0x2CF0, 0x2CF1, 0x2DE0, 0x2DE1, 0x2DE2,
    0x2DE3, 0x2DE4, 0x2DE5, 0x2DE6, 0x2DE7, 0x2DE8, 0x2DE9, 0x2DEA, 0x2DEB, 0x2DEC, 0x2DED, 0x2DEE,
    0x2DEF, 0x2DF0, 0x2DF1, 0x2DF2, 0x2DF3, 0x2DF4, 0x2DF5, 0x2DF6, 0x2DF7, 0x2DF8, 0x2DF9, 0x2DFA,
    0x2DFB, 0x2DFC, 0x2DFD, 0x2DFE, 0x2DFF, 0xA66F, 0xA67C, 0xA67D, 0xA6F0, 0xA6F1, 0xA8E0, 0xA8E1,
    0xA8E2, 0xA8E3, 0xA8E4, 0xA8E5, 0xA8E6, 0xA8E7, 0xA8E8, 0xA8E9, 0xA8EA, 0xA8EB, 0xA8EC, 0xA8ED,
    0xA8EE, 0xA8EF, 0xA8F0, 0xA8F1, 0xAAB0, 0xAAB2, 0xAAB3, 0xAAB7, 0xAAB8, 0xAABE, 0xAABF, 0xAAC1,
    0xFE20, 0xFE21, 0xFE22, 0xFE23, 0xFE24, 0xFE25, 0xFE26, 0x10A0F, 0x10A38, 0x1D185, 0x1D186,
    0x1D187, 0x1D188, 0x1D189, 0x1D1AA, 0x1D1AB, 0x1D1AC, 0x1D1AD, 0x1D242, 0x1D243, 0x1D244]
    ## The combining marks that number placeholder rows and columns 0..296, in order, from
    ## Kitty's `rowcolumn-diacritics.txt`
    ## (https://github.com/kovidgoyal/kitty/blob/master/gen/rowcolumn-diacritics.txt).
  MaxPlaceholderCells* = PlaceholderDiacritics.len
    ## Rows or columns a placement can span: one per diacritic.

proc checkId(id: int) =
  if id notin 1..MaxImageId: raise newException(ValueError, "image id outside 1.." & $MaxImageId & ": " & $id)

proc checkCells(columns, rows: int) =
  if columns < 1 or rows < 1:
    raise newException(ValueError, "placement must span at least one cell: " & $columns & "x" &
      $rows)

proc transmitImage*(id: int, data: string, width, height: int, format = ImageFormat.Rgba,
    columns = 1, rows = 1): string =
  ## Transmits an image of `width`×`height` pixels and creates a virtual placement `columns`
  ## cells wide and `rows` high, which the placeholder cells then show; the terminal fits the
  ## image into it, keeping its aspect ratio. Placeholder cells address only the first
  ## `MaxPlaceholderCells` rows and columns. Raw RGB or RGBA data must hold exactly
  ## `width * height` pixels. Raises ValueError for an id outside 1..`MaxImageId`, a size below
  ## one, or data of the wrong length.
  checkId(id)
  if width < 1 or height < 1: raise newException(ValueError, "image size must be positive")
  checkCells(columns, rows)
  let expected = case format
    of ImageFormat.Rgb: width * height * 3
    of ImageFormat.Rgba: width * height * 4
    of ImageFormat.Png: data.len
  if data.len != expected or data.len == 0:
    raise newException(ValueError, "image data is " & $data.len & " bytes, expected " & $expected)
  let code = case format
    of ImageFormat.Rgb: 24
    of ImageFormat.Rgba: 32
    of ImageFormat.Png: 100
  let encoded = encode(data)
  var offset = 0
  while offset < encoded.len:
    let stop = min(offset + ChunkSize, encoded.len)
    result.add "\e_G"
    # The first chunk carries the keys; later chunks only say whether more follow.
    if offset == 0:
      result.add "a=T,U=1,q=2,f=" & $code & ",s=" & $width & ",v=" & $height & ",c=" & $columns &
        ",r=" & $rows & ",i=" & $id & ","
    result.add "m=" & $ord(stop < encoded.len) & ";"
    result.add encoded[offset ..< stop]
    result.add "\e\\"
    offset = stop

proc placeImage*(id: int, columns, rows: int): string =
  ## Replaces the image's placements with one virtual placement `columns`×`rows` cells, keeping
  ## the transmitted data: use it when the area an image fills changes size. Raises ValueError
  ## like `transmitImage`.
  checkId(id)
  checkCells(columns, rows)
  "\e_Ga=d,d=i,q=2,i=" & $id & "\e\\\e_Ga=p,U=1,q=2,i=" & $id & ",c=" & $columns & ",r=" &
    $rows & "\e\\"

proc placeholderCell*(row, column: int): string =
  ## The symbol of the placeholder cell showing (`row`, `column`) of a placement: the
  ## placeholder character followed by the row and column diacritics. Style the cell with
  ## `placeholderStyle`. Raises ValueError for a row or column outside 0..296.
  if row notin 0..<MaxPlaceholderCells or column notin 0..<MaxPlaceholderCells:
    raise newException(ValueError, "placeholder cell outside 0.." & $(MaxPlaceholderCells - 1) &
      ": " & $row & ", " & $column)
  ImagePlaceholder & $Rune(PlaceholderDiacritics[row]) & $Rune(PlaceholderDiacritics[column])

proc deleteImage*(id: int): string =
  ## Deletes the image, its placements and its stored data.
  checkId(id)
  "\e_Ga=d,d=I,q=2,i=" & $id & "\e\\"

proc placeholderStyle*(id: int): Style =
  ## The style for an image's placeholder cells: the id as an RGB foreground. It needs a
  ## truecolor backend, because downsampling would change the id, and it clears the background
  ## so a transparent image shows what is behind the cell's default background.
  checkId(id)
  initStyle().withFg(rgbColor(id shr 16, (id shr 8) and 255, id and 255)).withBg(ColorKind.Reset)
