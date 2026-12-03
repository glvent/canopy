## Smooth rounded corners for filled panels, drawn as one-cell images in terminals that support
## Kitty Unicode placeholders. Shared by the showcase and Canopy Agent.
##
## The tiles are transparent outside the curve, so the cell background shows through, and a bar
## along the panel's left edge can bend around its corners. The bar is drawn from tiles down the
## whole edge, because a `▌` glyph between them can split the cell at a different pixel than the
## tiles do. Uploads are built with `canopy/runtime/terminal/graphics` and queued while a frame
## renders; `send` writes them through the terminal after the draw.
import std/[math, os, strutils]
when defined(macosx): import std/osproc
import canopy
import canopy/runtime/terminal/graphics

const
  firstImage = 0xCA0200
  tiles = 5 ## Four corners, then the left edge between them.

let program = getEnv("TERM_PROGRAM").toLowerAscii
let supported = (program in ["rex", "ghostty", "kitty"] or
  getEnv("TERM") in ["xterm-kitty", "xterm-ghostty"]) and detectColorDepth() == ColorDepth.TrueColor
let p3Cells = when defined(macosx):
  program == "rex" and execCmdEx("/usr/bin/defaults read com.superlogical.rex " &
    "Workspace.terminalUsesDisplayP3").output.strip == "1"
else: false

var
  cellSize: Size
  uploaded: seq[(Color, Color, float)]
    ## Fill color, bar color and radius of each uploaded tile set; the index picks its image ids.
  pending: string ## Graphics commands not yet written.

proc forget() =
  for slot in 0..uploaded.high:
    for tile in 0..<tiles: pending.add deleteImage(firstImage + slot * tiles + tile)
  uploaded.setLen(0)

proc send*[B](terminal: var Terminal[B]) =
  ## Writes the queued uploads and deletions and flushes them. Call after each draw.
  mixin flush
  if pending.len == 0: return
  terminal.write(pending)
  pending.setLen(0)
  flush(terminal.backend)

proc release*[B](terminal: var Terminal[B]) =
  ## Deletes every uploaded tile. Call before restoring the terminal.
  forget()
  terminal.send()

proc updateSize*(window: WindowSize) =
  ## Call before each frame; tiles are redrawn at the new size when the cell size changes.
  let cols = max(1, window.columnsRows.width)
  let rows = max(1, window.columnsRows.height)
  let size = initSize(window.pixels.width div cols, window.pixels.height div rows)
  if size != cellSize:
    forget()
    cellSize = size

proc available*(): bool =
  supported and cellSize.width in 1..256 and cellSize.height in 1..256

proc imageColor(c: Color): array[3, int] =
  ## Rex can read cell colors as Display P3 while images stay sRGB; convert so they match.
  if not p3Cells: return [c.r.int, c.g.int, c.b.int]
  func decode(v: uint8): float =
    let v = v.float / 255
    if v <= 0.04045: v / 12.92 else: pow((v + 0.055) / 1.055, 2.4)
  func encode(v: float): int =
    let v = clamp(v, 0.0, 1.0)
    round((if v <= 0.0031308: v * 12.92 else: 1.055 * pow(v, 1 / 2.4) - 0.055) * 255).int
  let (r, g, b) = (decode(c.r), decode(c.g), decode(c.b))
  [encode(1.2249 * r - 0.2247 * g), encode(-0.0420 * r + 1.0419 * g),
    encode(-0.0197 * r - 0.0786 * g + 1.0979 * b)]

proc upload(fill, bar: Color, radius: float): int =
  for slot, key in uploaded:
    if key == (fill, bar, radius): return slot
  result = uploaded.len
  uploaded.add((fill, bar, radius))
  let w = cellSize.width
  let h = cellSize.height
  let radius = clamp(radius, 0.0, 1.0) * min(w, h).float
  let (fillRgb, barRgb) = (imageColor(fill), imageColor(bar))
  for tile in 0..<tiles:
    var rgba = newStringOfCap(w * h * 4)
    for y in 0..<h:
      for x in 0..<w:
        var alpha = 1.0
        if tile < 4:
          let px = if tile mod 2 == 0: x else: w - 1 - x
          let py = if tile < 2: y else: h - 1 - y
          let dx = max(0.0, radius - px.float - 0.5)
          let dy = max(0.0, radius - py.float - 0.5)
          if dx > 0 or dy > 0: alpha = clamp(radius + 0.5 - sqrt(dx * dx + dy * dy), 0.0, 1.0)
        # Left corners and the edge carry the bar in their left half.
        let rgb = if tile mod 2 == 0 and x < w div 2: barRgb else: fillRgb
        for channel in rgb: rgba.add(char(channel))
        rgba.add(char(round(alpha * 255).int))
    pending.add transmitImage(firstImage + result * tiles + tile, rgba, w, h)

proc roundCorners*(frame: var Frame, area: Rect, fill: Color, bar = none(Color), radius = 1.0) =
  ## Replaces the four corner cells of `area` with rounded tiles in `fill`, and with a `bar`
  ## also the left edge between them. `radius` is a fraction of the cell width, from 0 for
  ## square corners to 1 for a curve that fills the corner cell, so it looks the same at any
  ## font size. The corners' backgrounds are reset, so whatever paints the background under
  ## the panel shows outside the curve.
  if area.width < 2 or area.height < 2: return
  let slot = upload(fill, bar.get(fill), radius)
  proc put(frame: var Frame, x, y, tile: int) =
    discard frame.buffer[].setString(x, y, ImagePlaceholder,
      placeholderStyle(firstImage + slot * tiles + tile))
  for corner, pos in [(area.x, area.y), (area.right - 1, area.y),
      (area.x, area.bottom - 1), (area.right - 1, area.bottom - 1)]:
    frame.put(pos[0], pos[1], corner)
  if bar.isSome:
    for y in area.y + 1..<area.bottom - 1: frame.put(area.x, y, 4)
