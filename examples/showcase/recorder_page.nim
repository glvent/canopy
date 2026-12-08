## The recorder: `RecordingTerminal` and `App.record` keep every frame the showcase draws while
## recording is on, with its cells, timing and the events that caused it. The page shows the
## frame stats live and saves the screen as SVG and the whole recording as an asciicast.
import std/[monotimes, os, strutils, times]

import canopy
import canopy/runtime/terminal/input
import canopy/runtime/backends/recording as recorder
import common

const
  help* = "r: start/stop recording · s: save SVG and asciicast"
  refreshMs = 500

var
  recording* = newRecording()
    ## Shared with the showcase's `RecordingTerminal` and `App.record`; paused until `r`.
  redrawAll*: bool
    ## Set when recording starts: the showcase clears the terminal so the first frame holds the
    ## whole screen and every later screen can be rebuilt.
  saveDir* = getTempDir()
  message = "Press r to record the frames the showcase draws."

recording.paused = true
recording.keepBytes = false

proc micros(d: Duration): string =
  let us = d.inMicroseconds
  if us < 1000: $us & " µs" else: formatFloat(us.float / 1000, ffDecimal, 1) & " ms"

proc length(): Duration =
  if recording.frames.len == 0: DurationZero
  else: recording.frames[^1].at + recording.frames[^1].drawTime

proc save() =
  if recording.frames.len == 0:
    message = "Nothing recorded yet: press r first."
    return
  let svg = saveDir / "canopy-showcase.svg"
  let castPath = saveDir / "canopy-showcase.cast"
  try:
    writeFile(svg, recording.toSvg())
    writeFile(castPath, recording.toAsciicast())
    message = "Saved " & svg & " and " & castPath
  except IOError, OSError:
    message = "Could not save: " & getCurrentExceptionMsg()

proc render*(frame: var Frame, area: Rect) =
  let columns = horizontal([length(36), fill()]).split(area)
  let left = vertical([length(12), fill()]).split(columns[0])
  let stats = recording.stats
  let status =
    if not recording.paused: initLine([initSpan("● ", initStyle().withFg(ColorKind.Red).bold()),
      initSpan("Recording", initStyle().bold())])
    elif recording.frames.len > 0: initLine([initSpan("■ ", muted()), initSpan("Stopped")])
    else: initLine([initSpan("○ ", muted()), initSpan("Not recording", muted())])
  var rows = @[
    initRow(["Length", micros(length())]),
    initRow(["Frames", $stats.frames]),
    initRow(["Cells changed", $stats.cellsChanged]),
    initRow(["Events", $recording.events.len]),
    initRow(["First draw", if stats.firstDraw.isSome: micros(stats.firstDraw.get) else: "—"]),
    initRow(["Mean draw", micros(stats.meanDrawTime)]),
    initRow(["Slowest draw", micros(stats.maxDrawTime)])]
  if stats.bytesWritten > 0: rows.add initRow(["Bytes written", $stats.bytesWritten])
  let statsBlock = panel("Recorder")
  let inner = statsBlock.inner(left[0])
  frame.renderWidget(statsBlock, left[0])
  let statsAreas = vertical([length(2), fill()]).split(inner)
  frame.renderWidget(status, statsAreas[0])
  frame.renderWidget(initTable(rows, [fill(), length(12)]), statsAreas[1])
  frame.renderWidget(initParagraph(message).withWrap(true).withBlock(panel("Export")), left[1])

  let charts = vertical([fill(), fill()]).split(columns[1])
  for i, title in ["Cells per frame", "Draw time per frame (µs)"]:
    let chartBlock = panel(title)
    let width = max(0, chartBlock.inner(charts[i]).width)
    var values: seq[int]
    for j in max(0, recording.frames.len - width)..<recording.frames.len:
      let f = recording.frames[j]
      values.add(if i == 0: f.updates.len else: int(f.drawTime.inMicroseconds))
    if values.len == 0:
      frame.renderWidget(initParagraph(initText([initLine(initSpan("No frames yet",
        initStyle().dim()))])).withBlock(chartBlock), charts[i])
    else:
      frame.renderWidget(initSparkline(values).withStyle(accent()).withBlock(chartBlock), charts[i])
  for box in [left[0], left[1], charts[0], charts[1]]: frame.hoverPanel(box)

proc handle*(event: input.Event): bool =
  if not event.isPress: return false
  case event.key.text
  of "r":
    if recording.paused:
      recording.restart()
      recording.paused = false
      redrawAll = true
      message = "Recording. Switch pages or press keys, then press r to stop."
    else:
      recording.paused = true
      message = "Stopped after " & $recording.frames.len & " frames. Press s to save."
    true
  of "s":
    save()
    true
  else: false

proc update*(now: MonoTime, active: bool): int =
  ## While recording, the page redraws twice a second so the stats keep up.
  if active and not recording.paused: refreshMs else: -1
