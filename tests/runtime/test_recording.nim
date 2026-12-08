## RecordingTerminal: frames, events and timings, replay, frame stats, SVG, asciicast and JSON.
import std/[unittest, json, options, strutils, times]

import canopy
import canopy/runtime/backends/[recording, sink]
import canopy/runtime/terminal/scripted
import canopy/ui/app

proc text(frame: var Frame, x, y: int, content: string, style = initStyle()) =
  discard frame.buffer[].setString(x, y, content, style)

suite "RecordingTerminal":
  test "records each flush as a frame with its cells and cursor":
    let recording = newRecording()
    withTerminal(terminal, initRecordingTerminal(initTestBackend(6, 2), recording)):
      discard terminal.draw(proc(frame: var Frame) = frame.text(0, 0, "hi"))
      discard terminal.draw(proc(frame: var Frame) = frame.text(0, 0, "ho"))
      check terminal.backend.inner.buffer.rowText(0) == "ho    "
    check recording.size == initSize(6, 2)
    check recording.frames.len == 2
    check recording.frames[0].updates.len == 2
    check recording.frames[1].updates.len == 1
    check recording.frames[1].updates[0].x == 1
    check recording.frames[1].updates[0].cell.symbol == "o"
    check recording.frames[0].cursor.isNone
    check recording.frames[0].size == initSize(6, 2)

  test "a visible cursor is recorded where the frame left it":
    let recording = newRecording()
    withTerminal(terminal, initRecordingTerminal(initTestBackend(6, 2), recording)):
      discard terminal.draw(proc(frame: var Frame) =
        frame.text(0, 0, "ab"); frame.setCursorPosition(initPosition(2, 1)))
    check recording.frames[^1].cursor == some(initPosition(2, 1))

  test "a clear is recorded and resets the rebuilt screen":
    let recording = newRecording()
    withTerminal(terminal, initRecordingTerminal(initTestBackend(4, 1), recording)):
      discard terminal.draw(proc(frame: var Frame) = frame.text(0, 0, "abcd"))
      terminal.clear()
      check recording.frames[^1].clear
      check recording.frameBuffer().rowText(0) == "    "
      discard terminal.draw(proc(frame: var Frame) = frame.text(0, 0, "x"))
    check recording.frameBuffer(0).rowText(0) == "abcd"
    check recording.frameBuffer().rowText(0) == "x   "
    expect IndexDefect: discard recording.frameBuffer(recording.frames.len)

  test "partial clears become blank cells":
    let recording = newRecording()
    var backend = initRecordingTerminal(initTestBackend(4, 2), recording)
    var cells: seq[CellUpdate]
    for x in 0..3:
      for y in 0..1: cells.add (x, y, initCell("x"))
    backend.draw(cells)
    backend.setCursorPosition(initPosition(2, 0))
    backend.clearRegion(ClearType.UntilNewLine)
    backend.setCursorPosition(initPosition(0, 1))
    backend.clearRegion(initRect(1, 1, 2, 1))
    backend.flush()
    let screen = recording.frameBuffer()
    check screen.rowText(0) == "xx  "
    check screen.rowText(1) == "x  x"
    check screen.rowText(0) == backend.inner.buffer.rowText(0)
    check screen.rowText(1) == backend.inner.buffer.rowText(1)

  test "a flush with nothing drawn records no frame unless a frame hook opened one":
    let recording = newRecording()
    withTerminal(terminal, initRecordingTerminal(initTestBackend(4, 1), recording)):
      discard terminal.draw(proc(frame: var Frame) = frame.text(0, 0, "a"))
      discard terminal.draw(proc(frame: var Frame) = frame.text(0, 0, "a"))
      check recording.frames.len == 1
      terminal.trackFrames(recording)
      discard terminal.draw(proc(frame: var Frame) = frame.text(0, 0, "a"))
      check recording.frames.len == 2
      check recording.frames[^1].updates.len == 0

  test "optional calls pass through only when the inner backend has them":
    let recording = newRecording()
    var backend = initRecordingTerminal(initTestBackend(4, 1), recording)
    backend.setTitle("T")
    backend.copyToClipboard("C")
    backend.setCursorStyle(CursorStyle.SteadyBar)
    check backend.inner.title == "T"
    check backend.inner.clipboard == "C"
    check backend.inner.cursorStyle == CursorStyle.SteadyBar
    check backend.windowSize.columnsRows == initSize(4, 1)
    check not compiles(initRecordingTerminal(initAnsiBackend(), recording).setTitle(1))

  test "a recording sink counts and keeps each frame's bytes":
    let recording = newRecording()
    let downstream = new string
    let ansi = initAnsiBackend(recordingSink(recording, bufferSink(downstream)), initSize(5, 1),
      alternateScreen = false, synchronizedOutput = false)
    withTerminal(terminal, initRecordingTerminal(ansi, recording)):
      discard terminal.draw(proc(frame: var Frame) = frame.text(0, 0, "hey"))
    check recording.frames.len == 1
    check "hey" in recording.frames[0].bytes
    check recording.frames[0].byteCount == recording.frames[0].bytes.len
    check recording.frames[0].bytes in downstream[]
    check recording.stats.bytesWritten == recording.frames[0].byteCount
    let counted = newRecording()
    counted.keepBytes = false
    var backend = initRecordingTerminal(initAnsiBackend(recordingSink(counted),
      initSize(5, 1), alternateScreen = false), counted)
    backend.draw(@[(0, 0, initCell("z"))])
    backend.flush()
    check counted.frames[^1].bytes == ""
    check counted.frames[^1].byteCount > 0

  test "a paused recording passes calls on and keeps nothing":
    let recording = newRecording()
    let downstream = new string
    let ansi = initAnsiBackend(recordingSink(recording, bufferSink(downstream)), initSize(4, 1),
      alternateScreen = false, synchronizedOutput = false)
    withTerminal(terminal, initRecordingTerminal(ansi, recording)):
      terminal.trackFrames(recording)
      recording.paused = true
      discard terminal.draw(proc(frame: var Frame) = frame.text(0, 0, "ab"))
      terminal.clear()
      recording.recordEvent(keyEvent(KeyCode.Character, "x"))
      check recording.frames.len == 0
      check recording.events.len == 0
      check recording.stats.bytesWritten == 0
      check "ab" in downstream[]
      recording.paused = false
      recording.restart()
      terminal.clear()
      discard terminal.draw(proc(frame: var Frame) = frame.text(0, 0, "cd"))
    check recording.frames.len == 2
    check recording.frames[0].clear
    check recording.frameBuffer().rowText(0) == "cd  "

suite "Recording replay and export":
  proc sample(): Recording =
    result = newRecording()
    withTerminal(terminal, initRecordingTerminal(initTestBackend(8, 2), result)):
      discard terminal.draw(proc(frame: var Frame) =
        frame.text(0, 0, "plain")
        frame.text(0, 1, "<b&>", initStyle().withFg(ColorKind.Red).withBg(ColorKind.Blue).bold))
      discard terminal.draw(proc(frame: var Frame) =
        frame.text(0, 0, "again")
        frame.text(0, 1, "<b&>", initStyle().withFg(ColorKind.Red).withBg(ColorKind.Blue).bold))

  test "replay draws the same screen into another backend":
    let recording = sample()
    var target = initTestBackend(8, 2)
    var waits: seq[Duration]
    recording.replay(target, proc(d: Duration) = waits.add d)
    check target.buffer == recording.frameBuffer()
    check target.buffer.rowText(0) == "again   "
    check target.flushCount == recording.frames.len
    check waits.len == recording.frames.len - 1

  test "replay resizes a backend that can be resized":
    let recording = newRecording()
    var backend = initRecordingTerminal(initTestBackend(3, 1), recording)
    backend.draw(@[(0, 0, initCell("a"))]); backend.flush()
    backend.inner.resize(5, 2)
    backend.draw(@[(4, 1, initCell("b"))]); backend.flush()
    var target = initTestBackend(3, 1)
    recording.replay(target)
    check target.size == initSize(5, 2)
    check target.buffer.rowText(1) == "    b"

  test "SVG draws backgrounds, glyphs and attributes and escapes text":
    let svg = sample().toSvg()
    check svg.startsWith("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"72\" height=\"36\"")
    check "&lt;" in svg and "&amp;" in svg
    check "<b&>" notin svg
    check "font-weight=\"bold\"" in svg
    check ">a</text>" in svg
    let blue = toRgb(color(ColorKind.Blue), ColorChannel.Background)
    let blueHex = "#" & toHex(blue[0].int, 2).toLowerAscii & toHex(blue[1].int, 2).toLowerAscii &
      toHex(blue[2].int, 2).toLowerAscii
    check "<rect x=\"0\" y=\"18\" width=\"36\" height=\"18\" fill=\"" & blueHex & "\"/>" in svg
    check svg.endsWith("</svg>\n")
    check ">p</text>" in sample().toSvg(0)
    check ">p</text>" notin svg

  test "reversed and hidden cells swap and hide colors":
    var buffer = initBuffer(initRect(0, 0, 2, 1))
    buffer.setString(0, 0, "r", initStyle().reversed)
    buffer.setString(1, 0, "h", initStyle().hidden)
    let palette = defaultTerminalPalette()
    let svg = buffer.toSvg(palette)
    check "<rect x=\"0\" y=\"0\" width=\"9\" height=\"18\" fill=\"#e5e5e5\"/>" in svg
    check ">r</text>" in svg
    check ">h</text>" notin svg

  test "asciicast has a header and one output line per frame":
    let recording = sample()
    recording.recordEvent(keyEvent(KeyCode.Character, "q"))
    recording.recordEvent(resizeEvent(10, 3))
    recording.recordEvent(keyEvent(KeyCode.Up))
    recording.recordEvent(mouseEvent(MouseEventKind.Down, 0, 0))
    let lines = recording.toAsciicast().strip.splitLines
    let header = parseJson(lines[0])
    check header["version"].getInt == 2
    check header["width"].getInt == 8
    check header["height"].getInt == 2
    check not header.hasKey("timestamp")
    check lines.len == 1 + 2 + 3
    let first = parseJson(lines[1])
    check first[1].getStr == "o"
    check "plain" in first[2].getStr
    check parseJson(lines[3]) == %*[parseJson(lines[3])[0], "i", "q"]
    check parseJson(lines[4])[1].getStr == "r"
    check parseJson(lines[4])[2].getStr == "10x3"
    check parseJson(lines[5])[2].getStr == "\e[A"
    check recording.toAsciicast() == recording.toAsciicast()

  test "JSON keeps frames, styles and events":
    let recording = sample()
    let events = @[pasteEvent("pasted"),
      keyEvent(KeyCode.Function, modifiers = {KeyModifier.Shift, KeyModifier.Alt},
        kind = KeyEventKind.Release, functionKey = 5),
      mouseEvent(MouseEventKind.Drag, 3, 1, MouseButton.Right, {KeyModifier.Control}),
      mouseEvent(MouseEventKind.ScrollUp, 2, 0), resizeEvent(9, 4), unsupportedEvent("\e[?9z"),
      Event(kind: EventKind.FocusLost)]
    for event in events: recording.recordEvent(event)
    let loaded = recordingFromJson(parseJson($recording.toJson))
    check loaded.size == recording.size
    check loaded.frames.len == recording.frames.len
    check loaded.frameBuffer() == recording.frameBuffer()
    check loaded.frames[0].at == recording.frames[0].at
    check loaded.events.len == events.len
    for i, event in events: check loaded.events[i].event == event
    expect ValueError: discard recordingFromJson(%*{"version": 2})

suite "App.record":
  test "records events and frames on the event source's clock":
    let recording = newRecording()
    var events = initScriptedInput()
    events.typeText("a", afterMs = 100)
    events.typeText("b", afterMs = 50)
    withTerminal(terminal, initRecordingTerminal(initTestBackend(4, 1), recording)):
      var app = initApp(terminal, events)
      app.record(recording)
      var typed = ""
      while not app.done:
        discard app.draw(proc(frame: var Frame) = frame.text(0, 0, typed))
        let event = app.next()
        if event.isSome and event.get.kind == EventKind.Key: typed.add event.get.key.text
    check recording.events.len == 2
    check recording.events[0].at == initDuration(milliseconds = 100)
    check recording.events[1].at == initDuration(milliseconds = 150)
    check recording.frames.len == 3
    check recording.frames[0].updates.len == 0
    check recording.frames[1].at == initDuration(milliseconds = 100)
    check recording.frameBuffer().rowText(0) == "ab  "
    let stats = recording.stats
    check stats.frames == 3
    check stats.cellsChanged == 2
    check stats.firstDraw == some(initDuration(milliseconds = 100))
    check stats.maxDrawTime == initDuration()
    check "3 frames, 2 cells" in $stats
