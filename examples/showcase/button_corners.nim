## Transparent corner tiles for terminals that support Kitty virtual placements.
import std/[base64, math, os, strutils]
when defined(macosx): import std/osproc
import canopy

const
  colors = [rgbColor(90, 212, 230), rgbColor(230, 145, 216),
    rgbColor(132, 210, 149), rgbColor(238, 145, 138), rgbColor(66, 66, 66)]
  # The same swatches encoded as Display P3 for renderers that interpret cell
  # RGB and image RGB in different color spaces.
  p3Colors = [rgbColor(124, 209, 227), rgbColor(218, 149, 212),
    rgbColor(150, 208, 154), rgbColor(225, 149, 141), rgbColor(66, 66, 66)]
  firstImage = 0xCA0100
  placeholder = "\u{10EEEE}"

let program = getEnv("TERM_PROGRAM").toLowerAscii
let supported* = program in ["rex", "ghostty", "kitty"] or
  getEnv("TERM") in ["xterm-kitty", "xterm-ghostty"]
let p3Cells = when defined(macosx):
  program == "rex" and execCmdEx("/usr/bin/defaults read com.superlogical.rex Workspace.terminalUsesDisplayP3").output.strip == "1"
else: false

var cellSize: Size
var uploaded: array[colors.len, bool]

proc release*()

proc updateSize*(window: WindowSize) =
  let cols = max(1, window.columnsRows.width)
  let rows = max(1, window.columnsRows.height)
  let size = initSize(window.pixels.width div cols, window.pixels.height div rows)
  if size != cellSize:
    release()
    cellSize = size

proc available*(): bool = cellSize.width in 1..256 and cellSize.height in 1..256

proc upload(colorIndex: int) =
  # Each 1×1 placement has its own ID, so a corner can move or disappear with
  # its buffer cell during a resize or page transition.
  let w = cellSize.width
  let h = cellSize.height
  let radius = min(w, h).float
  let color = colors[colorIndex]
  for corner in 0..3:
    var rgba = newStringOfCap(w * h * 4)
    for y in 0..<h:
      for x in 0..<w:
        let px = if corner mod 2 == 0: x else: w - 1 - x
        let py = if corner < 2: y else: h - 1 - y
        let dx = max(0.0, radius - px.float - 0.5)
        let dy = max(0.0, radius - py.float - 0.5)
        let alpha = clamp(radius + 0.5 - sqrt(dx * dx + dy * dy), 0.0, 1.0)
        rgba.add(char(color.r))
        rgba.add(char(color.g))
        rgba.add(char(color.b))
        rgba.add(char(round(alpha * 255).int))
    let id = firstImage + colorIndex * 4 + corner
    let data = encode(rgba)
    for offset in countup(0, data.high, 4096):
      stdout.write("\e_G")
      if offset == 0:
        stdout.write("a=T,U=1,q=2,f=32,c=1,r=1,s=", w, ",v=", h, ",i=", id, ",")
      let stop = min(offset + 4096, data.len)
      stdout.write("m=", ord(stop < data.len), ";", data[offset..<stop], "\e\\")
  uploaded[colorIndex] = true

proc paint*(frame: var Frame, area: Rect, colorIndex: int): Color =
  if not uploaded[colorIndex]: upload(colorIndex)
  result = if p3Cells: p3Colors[colorIndex] else: colors[colorIndex]
  frame.buffer[].setStyle(area, initStyle().withBg(result))
  for corner, pos in [(area.x, area.y), (area.right - 1, area.y),
      (area.x, area.bottom - 1), (area.right - 1, area.bottom - 1)]:
    let id = firstImage + colorIndex * 4 + corner
    let tile = initStyle().withFg(rgbColor(id shr 16, (id shr 8) and 255, id and 255))
      .withBg(ColorKind.Reset)
    discard frame.buffer[].setString(pos[0], pos[1], placeholder, tile)

proc release*() =
  for i, used in uploaded:
    if used:
      for corner in 0..3:
        stdout.write("\e_Ga=d,d=I,q=2,i=", firstImage + i * 4 + corner, "\e\\")
      uploaded[i] = false
