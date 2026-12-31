## Canopy Agent in-process: its loop runs on a TestBackend and ScriptedInput in virtual time,
## through a full scenario with three permission dialogs. Agent state is global, so this file
## holds one session.
import std/[unittest, json, options, os, strutils]

import canopy
import canopy/runtime/terminal/events
import canopy/runtime/terminal/scripted
import canopy/ui/app
import canopy/runtime/backends/recording as recorder
import ../../examples/agent/agent
from ../../examples/agent/style import animator

proc screen(terminal: Terminal[TestBackend]): string = terminal.backend.buffer.rows.join("\n")

suite "Canopy Agent harness":
  test "a scenario runs, asks three times and finishes, then Ctrl+C quits":
    var events = initScriptedInput()
    prepare()
    withTerminal(terminal, initTestBackend(100, 30)):
      var app = initApp(terminal, events, animator)

      proc step(app: var App[TestBackend, ScriptedInput]) =
        ## Runs the loop until the script so far is used up, then lets it continue.
        runLoop(app)
        app.done = false
        app.events.eof = false

      proc expectScreen(terminal: Terminal[TestBackend], texts: varargs[string]) =
        for text in texts:
          if terminal.backend.buffer.findText(text).isNone:
            checkpoint terminal.screen
            fail()

      events.wait(100)
      app.step()
      terminal.expectScreen("Canopy Agent", "1  Fix the failing duration test")

      events.typeText("1")
      events.wait(20_000)
      app.step()
      terminal.expectScreen("Allow shell command?", "$ nimble test")

      events.press(KeyCode.Enter)
      events.wait(20_000)
      app.step()
      terminal.expectScreen("Allow edit?", "src/duration.nim",
        "- of 'h': return value * 3600", "+ of 'h': total += value * 3600")

      events.press(KeyCode.Enter)
      events.wait(20_000)
      app.step()
      terminal.expectScreen("Allow shell command?")

      events.press(KeyCode.Enter)
      events.wait(60_000)
      app.step()
      terminal.expectScreen("All 13 tests pass", "13 passed")
      check terminal.backend.buffer.findText("Allow").isNone

      events.push(keyEvent(KeyCode.Character, "c", {KeyModifier.Control}))
      events.wait(1000)
      runLoop(app)
      check events.pending == 1 # Ctrl+C ended the loop before the last wait.
      check not app.done

  test "saveRecording writes the format the extension names":
    let recording = newRecording()
    withTerminal(terminal, initRecordingTerminal(initTestBackend(6, 1), recording)):
      discard terminal.draw(proc(frame: var Frame) =
        discard frame.buffer[].setString(0, 0, "agent", initStyle()))
    let dir = getTempDir() / "canopy-agent-harness"
    createDir(dir)
    recording.saveRecording(dir / "run.cast")
    recording.saveRecording(dir / "run.SVG")
    recording.saveRecording(dir / "run.json")
    check readFile(dir / "run.cast").startsWith("{\"version\":2")
    check ">a</text>" in readFile(dir / "run.SVG")
    check recordingFromJson(parseFile(dir / "run.json")).frames.len == 1
