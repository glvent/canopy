## What App.next runs besides the poll: timers and ticks on the source's clock, terminal replies
## into TerminalState, signals, and suspend.
import std/[unittest, options, strutils, times]
when not defined(windows): import std/posix

import canopy
import canopy/runtime/backends/sink
import canopy/runtime/terminal/[input, scripted, state]
import canopy/ui/app

type Source = object
  ## A source with a clock of its own and a parser, and nothing to write queries to.
  parser: InputParser
  clock: MonoTime

proc poll(source: var Source, timeoutMs: int): Option[Event] =
  source.clock = source.clock + initDuration(milliseconds = max(0, timeoutMs))
  source.parser.nextEvent()

proc inputClock(source: Source): MonoTime = source.clock

suite "App timers":
  test "a one-shot timer shortens the poll and fires on the scripted clock":
    withTerminal(terminal, initTestBackend(4, 1)):
      var source = initScriptedInput()
      source.wait(1000)
      var app = initApp(terminal, source)
      let started = app.now
      var fired = 0
      let id = app.after(300, proc() = inc fired)
      check app.next().isNone
      check source.timeouts == @[300]
      check app.now == started + initDuration(milliseconds = 300)
      check fired == 1
      check app.fired == @[id]
      check app.timers.len == 0
      check app.next().isNone
      check app.fired.len == 0
      check source.timeouts[1] == -1

  test "a repeating timer fires every interval until it is cancelled":
    withTerminal(terminal, initTestBackend(4, 1)):
      var source = initScriptedInput()
      source.wait(1000)
      var app = initApp(terminal, source)
      var fired = 0
      let id = app.every(100, proc() = inc fired)
      for i in 1..3: discard app.next()
      check fired == 3
      check app.cancel(id)
      check not app.cancel(id)
      discard app.next()
      check fired == 3

  test "the application deadline still wins when it is sooner":
    withTerminal(terminal, initTestBackend(4, 1)):
      var source = initScriptedInput()
      source.wait(1000)
      var app = initApp(terminal, source)
      app.after(300)
      discard app.next(50)
      check source.timeouts == @[50]
      check app.fired.len == 0

  test "an event before the timer leaves it pending, and a late wake fires it once":
    withTerminal(terminal, initTestBackend(4, 1)):
      var source = initScriptedInput()
      source.press(KeyCode.Enter, afterMs = 40)
      source.press(KeyCode.Enter, afterMs = 400)
      var app = initApp(terminal, source)
      var fired = 0
      app.every(100, proc() = inc fired)
      check app.next().isSome
      check fired == 0
      # The script's next event is the only way forward for a blocking poll of 60 ms.
      check app.next().isNone
      check fired == 1

  test "tick subscribers share the clock":
    withTerminal(terminal, initTestBackend(4, 1)):
      var source = initScriptedInput()
      source.wait(1000)
      var app = initApp(terminal, source)
      var fast, slow = 0
      let id = app.onTick(20, proc(tick: Tick) = fast += tick.ticks)
      app.onTick(10, proc(tick: Tick) = slow += tick.ticks)
      let started = app.now
      while app.now < started + initDuration(milliseconds = 500): discard app.next()
      check fast == 10
      check slow == 5
      # Every wake was one of the fast rate's due times.
      check source.timeouts.len == 10
      check app.cancel(id)
      expect ValueError: app.onTick(0, nil)

suite "App terminal state":
  test "a scripted reply lands in the state and returns no event":
    withTerminal(terminal, initTestBackend(4, 1)):
      var source = initScriptedInput()
      source.report("\e]11;rgb:ffff/ffff/ffff\a", afterMs = 10)
      source.press(KeyCode.Enter, afterMs = 10)
      var app = initApp(terminal, source)
      check app.terminalState.themeMode.isNone
      check app.next().isNone
      check app.terminalState.themeMode == some(ThemeMode.Light)
      check app.terminalState.changed == {TerminalChange.Theme, TerminalChange.Palette,
        TerminalChange.Capabilities}
      check app.terminalState.palette.bg == [255'u8, 255, 255]
      check app.next().isSome
      check app.terminalState.changed == {}
      check app.terminalState.themeMode == some(ThemeMode.Light)

  test "a query reads string replies until DA1 answers":
    let written = new string
    var events = initInput(bufferSink(written), initSize(20, 5))
    events.init()
    withTerminal(terminal, initTestBackend(20, 5)):
      var app = initApp(terminal, events)
      written[].setLen(0)
      app.query({TerminalQuery.Background, TerminalQuery.Clipboard})
      check written[] == "\e]11;?\e\\\e]52;c;?\e\\\e[c"
      check app.querying
      check events.parser.awaitingReplies
      events.feed("\e]11;#1e1e1e\a")
      check app.next(0).isNone
      check app.terminalState.themeMode == some(ThemeMode.Dark)
      check app.querying
      events.feed("\e]52;c;aGVsbG8=\e\\a\e[?62;4c")
      let key = app.next(0)
      check key.isSome and key.get.key.text == "a"
      check app.terminalState.clipboard == some("hello")
      check not app.querying
      check not events.parser.awaitingReplies
      # With no query outstanding the same bytes are Alt+] and the keys after it.
      events.feed("\e]1")
      let alt = app.next(0)
      check alt.isSome and alt.get.key.text == "]" and KeyModifier.Alt in alt.get.key.modifiers
    events.restore()

  test "an unanswered query stops reading replies after the timeout":
    withTerminal(terminal, initTestBackend(4, 1)):
      var source = Source(parser: initInputParser(), clock: getMonoTime())
      var app = initApp(terminal, source)
      app.query({TerminalQuery.Background})
      check source.parser.awaitingReplies
      discard app.next(400)
      check app.querying
      discard app.next()
      check not app.querying
      check not source.parser.awaitingReplies

suite "App lifecycle":
  test "suspend gives the terminal back, runs the proc and takes it again":
    let written = new string
    var events = initInput(bufferSink(written), initSize(20, 5),
      InputCapabilities(bracketedPaste: true))
    events.init()
    var terminal = initTerminal(initAnsiBackend(bufferSink(written), initSize(20, 5)))
    var app = initApp(terminal, events)
    app.draw(proc(frame: var Frame) = discard frame.buffer[].setString(0, 0, "hi"))
    written[].setLen(0)
    var during = ""
    app.suspend(proc() = during = written[])
    check during.contains("\e[?2004l")
    check during.contains("\e[?1049l")
    check during.find("\e[?2004l") < during.find("\e[?1049l")
    let after = written[][during.len..^1]
    check after.contains("\e[?1049h")
    check after.contains("\e[?2004h")
    # Everything is repainted, because the screen under the application changed.
    written[].setLen(0)
    app.draw(proc(frame: var Frame) = discard frame.buffer[].setString(0, 0, "hi"))
    check written[].contains("hi")
    expect ValueError:
      app.suspend(proc() = raise newException(ValueError, "editor failed"))
    check written[].contains("\e[?1049h")
    events.restore()
    terminal.restore()

  when not defined(windows):
    test "a terminating signal ends the loop when the application handles it":
      let written = new string
      var events = initInput(bufferSink(written), initSize(20, 5))
      events.init()
      withTerminal(terminal, initTestBackend(20, 5)):
        var app = initApp(terminal, events)
        app.exitOnSignal = false
        check app.handleSignals()
        check events.lifecycleSignalsEnabled
        discard kill(getpid(), SIGTERM)
        check app.next(0).isNone
        check app.done
        check app.stopSignal == some(LifecycleSignal.Terminate)
      events.restore()
      check not events.lifecycleSignalsEnabled

    test "a continue signal sets the terminal modes again and repaints":
      let written = new string
      var events = initInput(bufferSink(written), initSize(20, 5),
        InputCapabilities(bracketedPaste: true))
      events.init()
      var terminal = initTerminal(initAnsiBackend(bufferSink(written), initSize(20, 5)))
      var app = initApp(terminal, events)
      check app.handleSignals()
      written[].setLen(0)
      discard kill(getpid(), SIGCONT)
      check app.next(0).isNone
      check not app.done
      check written[].contains("\e[?2004h")
      check written[].contains("\e[?1049h")
      check events.lifecycleSignalsEnabled
      events.restore()
      terminal.restore()

    test "only one input owns the signals":
      let written = new string
      var first = initInput(bufferSink(written), initSize(2, 2))
      var second = initInput(bufferSink(written), initSize(2, 2))
      check first.enableLifecycleSignals()
      check first.enableLifecycleSignals()
      check not second.enableLifecycleSignals()
      first.disableLifecycleSignals()
      check second.enableLifecycleSignals()
      check second.takeSignals() == {}
      second.disableLifecycleSignals()
