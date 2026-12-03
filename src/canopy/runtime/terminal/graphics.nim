## Kitty graphics protocol sequences for Unicode placeholder images (Canopy extension). Import
## `canopy/runtime/terminal/graphics` explicitly.
##
## The procs only build strings; send them with `Terminal.write` or `AnsiBackend.write`. An image
## shows through cells holding `ImagePlaceholder` styled with `placeholderStyle(id)`, so it moves,
## clips and disappears with those cells like any other text. Every command asks for no reply
## (`q=2`), so nothing comes back on input.
import std/base64

import ../../core/styling/style

type ImageFormat* {.pure.} = enum
  ## Pixel data layout: 8-bit RGB, 8-bit RGBA, or a PNG file.
  Rgb, Rgba, Png

const
  ImagePlaceholder* = "\u{10EEEE}"
    ## The character a placeholder cell holds; its foreground color names the image.
  MaxImageId* = 0xFFFFFF ## Ids fit the 24 bits of a placeholder's RGB foreground.
  ChunkSize = 4096       ## Base64 bytes per command, the protocol's limit.

proc checkId(id: int) =
  if id notin 1..MaxImageId: raise newException(ValueError, "image id outside 1.." & $MaxImageId & ": " & $id)

proc transmitImage*(id: int, data: string, width, height: int, format = ImageFormat.Rgba,
    columns = 1): string =
  ## Transmits an image of `width`×`height` pixels and creates a virtual placement `columns`
  ## cells wide and one row high, which the placeholder cells then show. Raw RGB or RGBA data
  ## must hold exactly `width * height` pixels. Raises ValueError for an id outside
  ## 1..`MaxImageId`, a size below one, or data of the wrong length.
  checkId(id)
  if width < 1 or height < 1 or columns < 1: raise newException(ValueError, "image size must be positive")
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
        ",r=1,i=" & $id & ","
    result.add "m=" & $ord(stop < encoded.len) & ";"
    result.add encoded[offset ..< stop]
    result.add "\e\\"
    offset = stop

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
