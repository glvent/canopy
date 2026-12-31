## App step object over ScriptedInput: poll timeouts, animator advance, Wake filtering, end of
## input and drawing.
import std/[unittest, options, times]

import canopy
import canopy/runtime/terminal/events
import canopy/ui/animation/index as animation
import canopy/ui/controls/index
import canopy/ui/app
import canopy/runtime/terminal/scripted

suite "App":
  test "the application deadline is the poll timeout without an animator":
    withTerminal(terminal, initTestBackend(4, 1)):
      var source = initScriptedInput()
      source.wait(1000)
      var app = initApp(terminal, source)
      check app.next(250).isNone
      check app.next().isNone
      check source.timeouts == @[250, -1]
      check not app.done

  test "the animator's next frame shortens the timeout and advances to the poll time":
    withTerminal(terminal, initTestBackend(4, 1)):
      var source = initScriptedInput()
      source.wait(1000)
      let animator = initAnimator(fps = 50)
      let tween = initTween(0.0, 1.0, initDuration(milliseconds = 100))
      animator.play(tween.animation)
      var app = initApp(terminal, source, animator)
      let started = app.now
      discard app.next(500)
      check source.timeouts[0] == 20
      check app.now == started + initDuration(milliseconds = 20)
      check app.lastUpdate.changed.len == 1
      check tween.value > 0.0
      discard app.next(5)
      check source.timeouts[1] == 5

  test "Wake events return none and other events pass through":
    withTerminal(terminal, initTestBackend(4, 1)):
      var source = initScriptedInput()
      source.push(wakeEvent())
      source.press(KeyCode.Enter)
      var app = initApp(terminal, source)
      check app.next().isNone
      let event = app.next()
      check event.isSome and event.get.key.code == KeyCode.Enter

  test "end of input sets done":
    withTerminal(terminal, initTestBackend(4, 1)):
      var source = initScriptedInput()
      var app = initApp(terminal, source)
      check not app.done
      check app.next().isNone
      check app.done

  test "draw and drawInteractive render through the borrowed terminal":
    withTerminal(terminal, initTestBackend(6, 1)):
      var source = initScriptedInput()
      var app = initApp(terminal, source)
      app.draw(proc(frame: var Frame) = frame.renderWidget(initParagraph("hi"), frame.area))
      check app.terminal.backend.buffer[0, 0].symbol == "h"
      var fm = initFocusManager()
      var name = initTextInputState(controlId("name"))
      name.setText("ok")
      fm.focus(name.id)
      discard app.drawInteractive(fm, frame):
        frame.renderControl(fm, initTextInput(), frame.area, name)
      check terminal.backend.buffer[0, 0].symbol == "o"
      check app.events.pending == 0
