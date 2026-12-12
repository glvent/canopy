## The showcase in-process: its loop runs on a RecordingBackend around a TestBackend and a
## ScriptedInput in virtual time. Each digit shows its page; `q` ends the loop. Square pill caps
## keep the Kitty corner images off, and no jobs worker runs.
import std/[unittest, options, os, strutils, monotimes]

import canopy
import canopy/runtime/terminal/events
import canopy/runtime/terminal/scripted
import canopy/ui/app
import canopy/ui/animation/index as animation
import ../../examples/showcase/showcase
import canopy/runtime/backends/recording as recorder
import ../../examples/showcase/[common, recording, recorder_page]

const pages = [("1", "List + Scrollbar"), ("2", "Chart · line + scatter"),
  ("3", "Unicode widths"), ("4", "Outgoing canopy"), ("5", "Compile"),
  ("6", "Event log · newest first"), ("7", "Profile"), ("8", "Cells per frame"),
  ("9", "Release notes")]

var resume = getMonoTime()
  ## Where the last test's virtual clock stopped: the shared animator cannot go back in time.

suite "showcase harness":
  test "digits switch pages and q quits":
    pillCaps = SquareCaps
    var events = initScriptedInput()
    withTerminal(terminal, initRecordingBackend(initTestBackend(100, 32))):
      var app = initApp(terminal, events, animator)
      for (key, text) in pages:
        events.typeText(key)
        events.wait(500) # Past the 220 ms page transition.
        runLoop(app)
        app.done = false
        events.eof = false
        let buffer = terminal.backend.inner.buffer
        if buffer.findText(text).isNone:
          checkpoint "page " & key & ":\n" & buffer.rows.join("\n")
          fail()
      events.typeText("q")
      events.wait(1000)
      runLoop(app)
      check events.pending == 1 # q ended the loop before the last wait.
      resume = events.inputClock

  test "the Input page shows the theme mode a terminal reply reported":
    pillCaps = SquareCaps
    var events = initScriptedInput(resume)
    withTerminal(terminal, initRecordingBackend(initTestBackend(100, 32))):
      var app = initApp(terminal, events, animator)
      events.typeText("6")
      events.wait(500)
      runLoop(app)
      app.done = false
      events.eof = false
      check terminal.backend.inner.buffer.findText("not reported").isSome
      events.report("\e]11;rgb:ffff/ffff/ffff\e\\")
      events.wait(100)
      runLoop(app)
      let buffer = terminal.backend.inner.buffer
      check buffer.findText("light").isSome and buffer.findText("not reported").isNone
      check app.terminalState.themeMode == some(ThemeMode.Light)
      resume = events.inputClock

  test "the Text & color page blends an alpha ramp into opaque colors":
    pillCaps = SquareCaps
    var events = initScriptedInput(resume)
    withTerminal(terminal, initRecordingBackend(initTestBackend(100, 32))):
      var app = initApp(terminal, events, animator)
      events.typeText("3")
      events.wait(500)
      runLoop(app)
      let buffer = terminal.backend.inner.buffer
      let at = buffer.findText("blended at write time")
      check at.isSome and buffer.findText("Accent on background contrast").isSome
      if at.isSome:
        # The ramp starts one cell before the label's first letter and rises to the accent.
        let y = at.get.y
        var previous = -1
        for x in at.get.x - 1 ..< at.get.x + 20:
          let level = int(toRgb(buffer[x, y].bg, ColorChannel.Background)[2])
          check level >= previous
          previous = level
        check previous > 0
      resume = events.inputClock

  test "the Controls page options, context menu, split pane and toasts":
    pillCaps = SquareCaps
    var events = initScriptedInput(resume)
    withTerminal(terminal, initRecordingBackend(initTestBackend(100, 32))):
      var app = initApp(terminal, events, animator)
      proc step(app: var typeof(app), events: var ScriptedInput) =
        events.wait(300)
        runLoop(app)
        app.done = false
      template screen(): Buffer = terminal.backend.inner.buffer
      template shown(text: string): int =
        ## Rows showing `text`: the status panel and, while it lasts, the toast.
        var n = 0
        for row in screen.rows: n += row.count(text)
        n
      template expectText(text: string) =
        if screen.findText(text).isNone:
          checkpoint "missing " & text & ":\n" & screen.rows.join("\n")
          fail()
      events.typeText("7")
      step(app, events)
      expectText("[ ] Reduced motion")
      let box = screen.findText("[ ] Reduced motion").get
      events.click(box.x, box.y)
      step(app, events)
      expectText("[x] Reduced motion")
      check shown("Reduced motion on") == 2
      check animator.reducedMotion
      # A toast pushed by the first event after an idle stretch is timed from that event, not
      # from the redraw before the wait. The checkbox kept focus from its click.
      events.typeText(" ", afterMs = 10_000)
      step(app, events)
      check shown("Reduced motion off") == 2
      let accent = screen.findText("Blue   ").get
      events.click(accent.x, accent.y)
      step(app, events)
      let green = screen.findText("Green").get
      events.click(green.x, green.y)
      step(app, events)
      check shown("Green accent") == 2
      check themeIndex == 2
      let docs = screen.findText("▸ docs").get
      events.click(docs.x + 2, docs.y, MouseButton.Right)
      step(app, events)
      expectText("Open docs")
      let open = screen.findText("Open docs").get
      events.click(open.x, open.y)
      step(app, events)
      check shown("Opened docs") == 2
      let divider = screen.findText("╮│╭─ Options").get.x + 1
      events.push(mouseEvent(MouseEventKind.Down, divider, 10))
      events.push(mouseEvent(MouseEventKind.Drag, divider - 10, 10))
      events.push(mouseEvent(MouseEventKind.Up, divider - 10, 10))
      step(app, events)
      check screen[divider - 10, 10].symbol in ["│", "┃"]
      events.wait(4000)
      step(app, events)
      check shown("Opened docs") == 1
      animator.reducedMotion = false
      setTheme(0)
      resume = events.inputClock

  test "the Recorder page records frames and saves them":
    pillCaps = SquareCaps
    var events = initScriptedInput(resume)
    let rec = recorder_page.recording
    withTerminal(terminal, initRecordingBackend(initRecordingTerminal(initTestBackend(100, 32),
        rec))):
      var app = initApp(terminal, events, animator)
      app.record(rec)
      template screen(): Buffer = terminal.backend.inner.inner.buffer
      proc step(app: var typeof(app), events: var ScriptedInput, key: string) =
        events.typeText(key)
        events.wait(500)
        runLoop(app)
        app.done = false
        events.eof = false
      # The Controls page may still hold the focus, so the tab is clicked rather than typed.
      step(app, events, "")
      let tab = screen.findText("Recorder")
      check tab.isSome
      events.click(tab.get.x, tab.get.y)
      step(app, events, "")
      check screen.findText("Not recording").isSome
      check rec.frames.len == 0
      step(app, events, "r")
      check screen.findText("Recording").isSome
      step(app, events, "1")
      step(app, events, "8")
      check rec.frames[0].clear
      check rec.events.len == 2 # 1 and 8: the r that started the recording came before it.
      # The first frame redrew everything, so the rebuilt screen matches the backend's.
      check rec.frameBuffer() == screen
      step(app, events, "r")
      check screen.findText("Stopped").isSome
      let recorded = rec.frames.len
      check recorded > 2
      step(app, events, "1")
      step(app, events, "8")
      check rec.frames.len == recorded
      let dir = getTempDir() / "canopy-recorder-test"
      createDir(dir)
      recorder_page.saveDir = dir
      step(app, events, "s")
      check fileExists(dir / "canopy-showcase.svg")
      check readFile(dir / "canopy-showcase.cast").startsWith("{\"version\":2")
      check screen.findText("Saved").isSome
      resume = events.inputClock

  test "Input shows a pending chord and clears the log on completion":
    var events = initScriptedInput(resume)
    withTerminal(terminal, initRecordingBackend(initTestBackend(100, 32))):
      var app = initApp(terminal, events, animator)
      events.typeText("6")
      events.wait(500)
      events.typeText("g")
      events.wait(50)
      runLoop(app)
      check terminal.backend.inner.buffer.findText("Next key").isSome
      app.done = false
      events.eof = false
      events.typeText("gg")
      events.wait(50)
      runLoop(app)
      check terminal.backend.inner.buffer.findText("Waiting for input").isSome
      resume = events.inputClock

  test "the Text page copies notes without the bullet":
    var events = initScriptedInput(resume)
    withTerminal(terminal, initRecordingBackend(initTestBackend(100, 32))):
      var app = initApp(terminal, events, animator)
      events.typeText("3")
      events.wait(500)
      runLoop(app)
      let word = terminal.backend.inner.buffer.findText("Paragraph,").get
      app.done = false
      events.eof = false
      events.drag(word.x, word.y, word.x+8, word.y)
      events.typeText("y")
      runLoop(app)
      check terminal.backend.inner.clipboard == "Paragraph"
      resume = events.inputClock

  test "Lab switches samples and adjusts effect strength":
    var events = initScriptedInput(resume)
    withTerminal(terminal, initRecordingBackend(initTestBackend(110, 34))):
      var app = initApp(terminal, events, animator)
      events.typeText("9")
      events.press(KeyCode.Home)
      for expected in ["sleepAsync","entry point","Rainbow text and clouds"]:
        events.press(KeyCode.Right)
        events.wait(400)
        runLoop(app)
        check terminal.backend.inner.buffer.findText(expected).isSome
        app.done = false
        events.eof = false
      let displayed = terminal.backend.inner.buffer
      var darkModules = 0
      for y in 0..<displayed.area.height:
        for x in 75..<displayed.area.width:
          if displayed[x,y].symbol in ["█","▀","▄"]: inc darkModules
      check darkModules > 100
      events.press(KeyCode.Down)
      events.wait(100)
      runLoop(app)
      check terminal.backend.inner.buffer.findText("70%").isSome
      resume = events.inputClock
