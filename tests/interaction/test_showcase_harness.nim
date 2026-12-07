## The showcase in-process: its loop runs on a RecordingBackend around a TestBackend and a
## ScriptedInput in virtual time. Each digit shows its page; `q` ends the loop. Square pill caps
## keep the Kitty corner images off, and no jobs worker runs.
import std/[unittest, options, strutils]

import canopy
import canopy/runtime/terminal/events
import canopy/runtime/terminal/scripted
import canopy/ui/app
import ../../examples/showcase/showcase
import ../../examples/showcase/[common, recording]

const pages = [("1", "List + Scrollbar"), ("2", "Chart · line + scatter"),
  ("3", "Unicode widths"), ("4", "Outgoing canopy"), ("5", "Compile"),
  ("6", "Event log · newest first"), ("7", "Profile")]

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
