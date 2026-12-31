## Image widget (Canopy extension). Import `canopy/ui/widgets/image` explicitly.
##
## Images come in as raw RGBA pixels: Canopy decodes no file formats, so load PNG or JPEG data
## with a library of your choice. Two protocols show them:
##
## - `Kitty`: the Kitty graphics protocol with Unicode placeholders, in terminals that answer the
##   Kitty graphics capability query, on a true-color backend. The pixels are sent once; the
##   cells hold placeholders, so the image moves, clips and disappears with them.
## - `HalfBlock`: everywhere else. Each cell shows two pixels as `▀` with a foreground and a
##   background color, sampled nearest-neighbour; pixels with alpha below 128 are transparent.
##
## Frames cannot write bytes, so `ImageStore` queues Kitty uploads while a frame renders and
## `send` writes them after the draw:
##
## ```nim
## var store = initImageStore(imageProtocol(caps, detectColorDepth()))
## let logo = newRgbaImage(1, 64, 32, pixels)
## while running:
##   store.updateSize(terminal.backend.windowSize())
##   discard terminal.draw(proc(frame: var Frame) =
##     initImage(logo).render(frame.area, frame.buffer[], store))
##   store.send(terminal)
## store.release(terminal, logo)
## ```
##
## The image is fitted into the area with its aspect ratio kept, at the top left. Each image has
## one Kitty placement at a time, so draw an image in one area per frame: drawn at two sizes, it
## is re-placed on every frame and the smaller area shows only part of it. Give each size its own
## image and id instead. Treat an image as immutable once drawn, because the store tracks it by
## id: to change its pixels, `release` it and draw a new `RgbaImage`.
import std/tables

import ../../core/layout/geometry
import ../../core/styling/[style, colordepth]
import ../../core/rendering/buffer
import ../../runtime/backends/types
import ../../runtime/terminal/index as terminal
import ../../runtime/terminal/capabilities
import ../../runtime/terminal/graphics

type
  RgbaImage* = ref object
    ## Pixels, four bytes each (red, green, blue, alpha), row by row from the top left.
    id*: int ## The Kitty image id, 1..`MaxImageId`; unique among images shown together.
    width*, height*: int
    rgba*: string

  ImageProtocol* {.pure.} = enum
    Kitty, HalfBlock

  ImageStore* = object
    ## Remembers which images the terminal holds and at what size, and queues the commands that
    ## change that. One store per terminal.
    protocol*: ImageProtocol
    cellWidth*, cellHeight*: int ## Pixels per cell, for fitting Kitty images; default 10×20.
    placed: Table[int, Size]     ## Columns and rows of each image the terminal holds.
    pending: string              ## Commands not yet written.

  Image* = object
    image*: RgbaImage

proc newRgbaImage*(id, width, height: int, rgba: sink string): RgbaImage =
  ## Raises ValueError for an id outside 1..`MaxImageId`, a size below one, or `rgba` not
  ## holding exactly `width * height` pixels.
  if id notin 1..MaxImageId: raise newException(ValueError, "image id outside 1.." & $MaxImageId & ": " & $id)
  if width < 1 or height < 1: raise newException(ValueError, "image size must be positive")
  if rgba.len != width * height * 4:
    raise newException(ValueError, "image data is " & $rgba.len & " bytes, expected " &
      $(width * height * 4))
  RgbaImage(id: id, width: width, height: height, rgba: rgba)

func imageProtocol*(caps: TerminalCapabilities, depth: ColorDepth): ImageProtocol =
  ## `Kitty` when the terminal answered the Kitty graphics query and colors reach it unchanged,
  ## because the placeholder foreground carries the image id; otherwise `HalfBlock`.
  if caps.kittyGraphics and depth == ColorDepth.TrueColor: ImageProtocol.Kitty
  else: ImageProtocol.HalfBlock

func initImageStore*(protocol: ImageProtocol): ImageStore =
  ImageStore(protocol: protocol, cellWidth: 10, cellHeight: 20)

proc updateSize*(store: var ImageStore, window: WindowSize) =
  ## Takes the cell size from the window's pixel size; call before each frame. Kitty images are
  ## re-placed at their next render when the size changes. Keeps the old size when the backend
  ## reports no pixel size.
  let cols = window.columnsRows.width
  let rows = window.columnsRows.height
  if cols < 1 or rows < 1 or window.pixels.width < cols or window.pixels.height < rows: return
  store.cellWidth = window.pixels.width div cols
  store.cellHeight = window.pixels.height div rows

func initImage*(image: RgbaImage): Image = Image(image: image)

func fit(width, height, cellWidth, cellHeight: int, area: Rect): Size =
  ## The cells an image of `width`×`height` pixels covers when scaled to fit `area`, with
  ## cells of `cellWidth`×`cellHeight` pixels.
  let scale = min(area.width * cellWidth / width, area.height * cellHeight / height)
  initSize(clamp(int(width.float * scale / cellWidth.float + 0.5), 1, area.width),
    clamp(int(height.float * scale / cellHeight.float + 0.5), 1, area.height))

proc pixel(image: RgbaImage, x, y: int): (Color, bool) =
  let i = (y * image.width + x) * 4
  (rgbColor(image.rgba[i].int, image.rgba[i + 1].int, image.rgba[i + 2].int),
    image.rgba[i + 3].uint8 >= 128)

proc renderHalfBlock(image: RgbaImage, area: Rect, buf: var Buffer) =
  # Each cell holds one pixel across and two down, so square pixels fit cells twice as tall.
  let size = fit(image.width, image.height, 1, 2, area)
  let scale = min(area.width / image.width, area.height * 2 / image.height)
  let pixelRows = clamp(int(image.height.float * scale + 0.5), 1, size.height * 2)
  let clip = buf.area.intersection(area)
  # Rounding can leave fewer pixel rows than the cell rows hold; stop at the last one.
  for row in 0..<min(size.height, (pixelRows + 1) div 2):
    for column in 0..<size.width:
      let (x, y) = (area.x + column, area.y + row)
      if not clip.contains(initPosition(x, y)): continue
      let sx = column * image.width div size.width
      let (top, topOpaque) = image.pixel(sx, (row * 2) * image.height div pixelRows)
      let (bottom, bottomOpaque) =
        if row * 2 + 1 < pixelRows: image.pixel(sx, (row * 2 + 1) * image.height div pixelRows)
        else: (top, false)
      if topOpaque:
        buf[x, y].setSymbol("▀")
        buf[x, y].setFg(top)
        if bottomOpaque: buf[x, y].setBg(bottom)
      elif bottomOpaque:
        buf[x, y].setSymbol("▄")
        buf[x, y].setFg(bottom)

proc renderKitty(image: RgbaImage, area: Rect, buf: var Buffer, store: var ImageStore) =
  let size = fit(image.width, image.height, max(1, store.cellWidth), max(1, store.cellHeight),
    area)
  let cells = initSize(min(size.width, MaxPlaceholderCells), min(size.height, MaxPlaceholderCells))
  let held = store.placed.getOrDefault(image.id, initSize(0, 0))
  if held.width == 0:
    store.pending.add transmitImage(image.id, image.rgba, image.width, image.height,
      ImageFormat.Rgba, cells.width, cells.height)
  elif held != cells:
    store.pending.add placeImage(image.id, cells.width, cells.height)
  store.placed[image.id] = cells
  let style = placeholderStyle(image.id)
  let clip = buf.area.intersection(area)
  for row in 0..<cells.height:
    for column in 0..<cells.width:
      let (x, y) = (area.x + column, area.y + row)
      if not clip.contains(initPosition(x, y)): continue
      buf[x, y].setSymbol(placeholderCell(row, column))
      buf[x, y].setStyle(style)

proc render*(w: Image, area: Rect, buf: var Buffer, store: var ImageStore) =
  ## Draws the image fitted into `area` with `store.protocol`. A nil image or an empty area
  ## draws nothing.
  if w.image == nil or area.width < 1 or area.height < 1: return
  case store.protocol
  of ImageProtocol.Kitty: renderKitty(w.image, area, buf, store)
  of ImageProtocol.HalfBlock: renderHalfBlock(w.image, area, buf)

proc send*[B](store: var ImageStore, terminal: var Terminal[B]) =
  ## Writes the queued uploads and placements and flushes them. Call after each draw.
  mixin flush, writeGraphics
  if store.pending.len == 0: return
  when compiles(writeGraphics(terminal.backend, store.pending)):
    terminal.writeGraphics(store.pending)
  else: terminal.write(store.pending)
  store.pending.setLen(0)
  flush(terminal.backend)

proc release*[B](store: var ImageStore, terminal: var Terminal[B], image: RgbaImage) =
  ## Deletes the image and its data from the terminal and sends the queue. Call for every
  ## image shown with `Kitty` before restoring the terminal; does nothing for others.
  if image == nil or image.id notin store.placed: return
  store.placed.del(image.id)
  store.pending.add deleteImage(image.id)
  store.send(terminal)
