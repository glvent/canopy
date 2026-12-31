## Deterministic wall-clock workloads, with an observable checksum.
## Run a release build; optional positional argument multiplies iteration counts.
import std/[monotimes, times, strformat, strutils, os]

import canopy
import canopy/runtime/backends/recording

let scale = if paramCount() == 0: 1 else: parseInt(paramStr(1))
if scale < 1 or scale > 100: quit("Scale must be between 1 and 100", 1)
const manager = when defined(gcOrc): "orc" elif defined(gcArc): "arc" else: "other"
echo &"Nim {NimVersion}; {hostOS}/{hostCPU}; mm={manager}; seed=302; scale={scale}"
var checksum = 0'u64
var seed = 302'u32

proc nextInt(limit: int): int =
  seed = seed * 1664525'u32 + 1013904223'u32
  int(seed mod uint32(limit))

template measure(name: string, count: int, body: untyped) =
  block:
    let iterations = count * scale
    let started = getMonoTime()
    for iteration {.inject.} in 0..<iterations: body
    let milliseconds = float64((getMonoTime() - started).inNanoseconds) / 1_000_000.0
    echo name, ": iterations=", iterations, "; elapsed_ms=", milliseconds.formatFloat(ffDecimal, 3),
      "; us_per_iteration=", (milliseconds * 1000 / float64(iterations)).formatFloat(ffDecimal, 3)

let constraints = [length(12), percentage(20), minLength(8), maxLength(35),
                   ratio(1, 7), fill(1), fill(2), length(6)]
let layout = horizontal(constraints).withSpacing(1).withFlex(Flex.Start)
let area = initRect(3, 2, 180, 50)
setLayoutCacheSize(0)
measure("layout uncached (8 constraints)", 1000):
  for part in layout.split(area): checksum += uint64(part.x + part.width)
setLayoutCacheSize(DefaultLayoutCacheSize)
discard layout.split(area)
measure("layout cached (8 constraints)", 100_000):
  for part in layout.split(area): checksum += uint64(part.x + part.width)

var words: seq[string]
for i in 0..<1500:
  words.add(["Canopy", "native", "Unicode世界", "café", "layout", "buffer", "widgets"][nextInt(7)])
let paragraph = initParagraph(words.join(" ")).withWrap(true)
let paragraphArea = initRect(0, 0, 100, 40)
var paragraphBuffer = initBuffer(paragraphArea)
measure("paragraph wrap (1500 words, 100x40)", 100):
  paragraphBuffer.reset()
  paragraph.withScroll(iteration mod 20, 0).render(paragraphArea, paragraphBuffer)
  checksum += uint64(paragraphBuffer.content[iteration mod paragraphBuffer.content.len].symbol.len)

var rows: seq[Row]
for i in 0..<10_000:
  rows.add initRow([$i, "item " & $nextInt(100_000), "世界 " & $nextInt(1000),
                    $nextInt(100_000), ["ready", "pending", "active"][nextInt(3)], "row " & $i])
let table = initTable(rows, [length(8), fill(2), fill(2), fill(1), length(10), fill(2)])
  .withHeader(initRow(["ID", "Item", "Name", "Value", "Status", "Details"]))
let tableArea = initRect(0, 0, 160, 50)
var tableBuffer = initBuffer(tableArea)
var state = initTableState()
measure("table render (10000x6 data, 160x50 viewport)", 200):
  tableBuffer.reset()
  state.select((iteration * 47) mod rows.len)
  table.render(tableArea, tableBuffer, state)
  checksum += uint64(state.offset + tableBuffer.content[160].symbol.len)

# Text writes: the same 160x50 screen with an opaque style, then with a translucent background,
# which blends every cell and resolves colors to RGB.
let writeArea = initRect(0, 0, 160, 50)
var writeBuffer = initBuffer(writeArea)
let writeLine = "Canopy native Unicode世界 café layout buffer widgets ".repeat(4)
let opaqueStyle = initStyle().withFg(rgbColor(200, 200, 200)).withBg(rgbColor(10, 20, 30))
measure("setStringn opaque (160x50)", 2000):
  for y in 0..<50: discard writeBuffer.setStringn(0, y, writeLine, 160, opaqueStyle)
  checksum += uint64(writeBuffer.content[iteration mod writeBuffer.content.len].symbol.len)
let veilStyle = initStyle().withFg(rgbColor(200, 200, 200)).withBg(rgbColor(10, 20, 30), 128)
measure("setStringn translucent (160x50)", 2000):
  for y in 0..<50: discard writeBuffer.setStringn(0, y, writeLine, 160, veilStyle)
  checksum += uint64(writeBuffer.content[iteration mod writeBuffer.content.len].bg.b)

let diffArea = initRect(0, 0, 240, 80)
var before = initBuffer(diffArea)
var after = initBuffer(diffArea)
for i in 0..<before.content.len:
  let symbol = $char(ord('a') + nextInt(26))
  before.content[i].setSymbol(symbol)
  after.content[i].setSymbol(symbol)
  if i mod 20 == 0:
    after.content[i].setSymbol("#")
    after.content[i].setFg(indexedColor(nextInt(256)))
measure("buffer diff (240x80, 5% changed)", 1000):
  checksum += uint64(diff(before, after).len)

# Whole frames through Terminal.draw: reset, callback, diff, backend output and buffer swap.
# TestBackend history is cleared outside the callback so it does not grow across iterations.
var screenText: seq[string]
for y in 0..<80:
  var row = ""
  for x in 0..<240: row.add(char(ord('a') + nextInt(26)))
  screenText.add(row)
let staticBlock = initBlock().withBorders(AllBorders).withTitle("Frame")
let staticParagraph = initParagraph(words[0..<200].join(" ")).withWrap(true).withBlock(staticBlock)

proc frameWorkloads(width, height, count: int) =
  let size = $width & "x" & $height
  var terminal = initTerminal(initTestBackend(width, height))
  template frame(name: string, iterations: int, body: untyped) =
    terminal.invalidate()
    measure(name & " (" & size & ")", iterations):
      terminal.backend.updates.setLen(0)
      terminal.backend.operations.setLen(0)
      let completed = terminal.draw(proc(f {.inject.}: var Frame) = body)
      checksum += uint64(completed.count mod 7) + uint64(terminal.backend.flushCount mod 3)
  frame("frame empty", count):
    discard f
  frame("frame static paragraph", count):
    f.renderWidget(staticParagraph, f.area)
  frame("frame unchanged full text", count):
    for y in 0..<f.area.height: f.bufferMut.setString(0, y, screenText[y][0..<f.area.width])
  var tick = 0
  frame("frame 5% changed", count):
    inc tick
    for y in 0..<f.area.height: f.bufferMut.setString(0, y, screenText[y][0..<f.area.width])
    for i in countup(tick mod 20, f.area.area - 1, 20):
      f.bufferMut.content[i].setSymbol("#")
  checksum += uint64(terminal.backend.updates.len)

frameWorkloads(120, 40, 1000)
frameWorkloads(240, 80, 250)

block:
  let path = getTempDir() / "canopy-bench-ansi.out"
  var output = open(path, fmWrite)
  var terminal = initTerminal(initAnsiBackend(output, stdin, alternateScreen = false,
      rawMode = false, colorDepth = ColorDepth.TrueColor), fixedViewport(initRect(0, 0, 240, 80)))
  var tick = 0
  measure("ansi frame 5% changed (240x80)", 250):
    inc tick
    discard terminal.draw(proc(f: var Frame) =
      for y in 0..<f.area.height: f.bufferMut.setString(0, y, screenText[y], initStyle().withFg(ColorKind.Cyan))
      for i in countup(tick mod 20, f.area.area - 1, 20):
        f.bufferMut.content[i].setSymbol("#")
        f.bufferMut.content[i].setFg(indexedColor(tick mod 256)))
  terminal.restore()
  output.close()
  checksum += uint64(getFileSize(path) mod 1_000_003)
  removeFile(path)
# The same 5% changed frame through a RecordingTerminal, which copies each frame's updates and
# times it. The recording restarts each iteration so it keeps one frame; the exports then run
# over 100 recorded frames.
block:
  let recording = newRecording()
  var terminal = initTerminal(initRecordingTerminal(initTestBackend(120, 40), recording))
  var tick = 0
  proc changed(f: var Frame) =
    for y in 0..<f.area.height: f.bufferMut.setString(0, y, screenText[y][0..<f.area.width])
    for i in countup(tick mod 20, f.area.area - 1, 20):
      f.bufferMut.content[i].setSymbol("#")
  measure("recorded frame 5% changed (120x40)", 1000):
    inc tick
    recording.restart()
    terminal.backend.inner.updates.setLen(0)
    terminal.backend.inner.operations.setLen(0)
    discard terminal.draw(changed)
    checksum += uint64(recording.frames[^1].updates.len mod 7)
  recording.restart()
  terminal.clear()
  for i in 0..<99:
    inc tick
    terminal.backend.inner.updates.setLen(0)
    terminal.backend.inner.operations.setLen(0)
    discard terminal.draw(changed)
  measure("recording frameBuffer (100 frames, 120x40)", 100):
    checksum += uint64(recording.frameBuffer().content.len mod 5)
  measure("recording toSvg (120x40)", 100):
    checksum += uint64(recording.toSvg().len mod 1_000_003)
  measure("recording toAsciicast (100 frames, 120x40)", 20):
    checksum += uint64(recording.toAsciicast().len mod 1_000_003)
echo "checksum=", checksum
