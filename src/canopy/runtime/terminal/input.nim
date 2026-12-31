## Optional terminal input. Import `canopy/runtime/terminal/input` explicitly.
import std/[options, os, monotimes, times]
when not defined(windows): import std/posix

import ../../core/layout/geometry
import ./[parser, waker]
import ../backends/sink
import ../../internal/terminal/platform
export parser, waker, sink

const
  EscapeTimeoutMs* = 25
    ## How long a lone `ESC` waits for the rest of a sequence before it is the Escape key.
  SequenceTimeoutMs* = 250
    ## How long any other unfinished sequence waits, such as a slow OSC 52 reply, before
    ## `InputParser.timeout` gives up on it.

type
  InputCapabilities* = object
    focusEvents*, bracketedPaste*, mouseCapture*, enhancedKeyboard*: bool
    keyEvents*: bool
      ## Kitty keyboard flags 1 and 2 (`CSI > 3 u`): disambiguated keys plus repeat and release
      ## events, which arrive as `KeyEventKind.Repeat` and `Release`. Applications that act on
      ## every key event must then check the kind, so it is separate from `enhancedKeyboard`.
  Input* = object
    ## Reads `inputFile` and writes its mode sequences to `outputFile`. An input made with
    ## `initInput(sink, size)` reads no file: its bytes come from `feed`, its sequences go to
    ## `sink`, and its size is what `resize` last gave.
    inputFile*, outputFile*: File
    sink*: OutputSink
    wakeOnReply*: bool
      ## Makes `poll` return a `Wake` when a terminal reply is queued and no event is, so the
      ## loop can read the reply at once. `App` turns it on. The reply must then be taken with
      ## `takeReplies`, or every `poll` returns `Wake`.
    parser*: InputParser
    capabilities*: InputCapabilities
    rawMode*: bool
    initialized*, eof*: bool
    lastSize: Size
    fedSize: Size
    escapeStarted: MonoTime # When the buffered bytes last changed.
    escapeWaiting: bool
    escapeLen, escapeStalls: int # Their length, and the timeouts since then that changed nothing.
    lifecycleSignals: bool
    platformState: PlatformTerminalState
    waker: Waker
    resizeSignal: bool

func defaultInputCapabilities*(): InputCapabilities = InputCapabilities(focusEvents: true, bracketedPaste: true)
func initInput*(input: File = stdin, output: File = stdout, capabilities = defaultInputCapabilities(), rawMode = true): Input =
  Input(inputFile: input, outputFile: output, parser: initInputParser(), capabilities: capabilities, rawMode: rawMode)

proc initInput*(sink: OutputSink, size: Size, capabilities = defaultInputCapabilities()): Input =
  ## An input for a terminal this process does not own: an SSH channel, a recording, a foreign
  ## caller. Give it the far end's bytes with `feed` and its size with `resize`; `poll` then
  ## decodes without waiting. Mode sequences go to `sink`, and no terminal mode of this process
  ## changes. Raises `ValueError` without a sink.
  if not sink.isSet: raise newException(ValueError, "the output sink has no write proc")
  Input(sink: sink, fedSize: size, lastSize: size, parser: initInputParser(),
    capabilities: capabilities, rawMode: false)

func isFed*(source: Input): bool = source.sink.isSet
  ## Whether this input takes its bytes from `feed` and not from a file.

proc writeAll(file: File, data: string) =
  if data.len == 0: return
  let written = file.writeBuffer(unsafeAddr data[0], data.len)
  if written != data.len: raise newException(IOError, "short terminal write: " & $written & "/" & $data.len)

func enableSequence(c: InputCapabilities): string =
  if c.focusEvents: result.add("\e[?1004h")
  if c.bracketedPaste: result.add("\e[?2004h")
  if c.mouseCapture: result.add("\e[?1003h\e[?1006h")
  if c.keyEvents: result.add("\e[>3u")
  elif c.enhancedKeyboard: result.add("\e[>1u")

proc write*(source: var Input, data: string) =
  ## Writes a control sequence, such as a query, to the terminal and flushes it.
  if source.sink.isSet:
    source.sink.put(data); source.sink.flushSink()
  else:
    source.outputFile.writeAll(data); source.outputFile.flushFile()

proc resize*(source: var Input, size: Size) =
  ## Tells a fed input the far terminal's size; the next `poll` returns the `Resize` event.
  source.fedSize = size

# Disabled in the reverse order of `enableSequence` so nested terminal modes unwind cleanly.

func disableSequence(c: InputCapabilities): string =
  if c.keyEvents or c.enhancedKeyboard: result.add("\e[<u")
  if c.mouseCapture: result.add("\e[?1006l\e[?1003l")
  if c.bracketedPaste: result.add("\e[?2004l")
  if c.focusEvents: result.add("\e[?1004l")

proc init*(source: var Input) =
  ## Idempotent. Terminal attributes are restored before any failure to enable input modes
  ## propagates.
  if source.initialized: return
  source.eof = false
  if source.isFed:
    source.write(enableSequence(source.capabilities))
    source.lastSize = source.fedSize; source.initialized = true
    return
  source.platformState = configureTerminal(source.inputFile, source.outputFile, source.rawMode,
    disableQuickEdit = source.capabilities.mouseCapture)
  try:
    source.write(enableSequence(source.capabilities))
    source.lastSize = terminalSize(source.outputFile); source.initialized = true
  except CatchableError:
    try: restoreTerminal(source.platformState)
    except CatchableError: discard
    raise

when not defined(windows):
  # Process-wide, because a signal handler is: one input at a time owns SIGWINCH.
  var SIGWINCH {.importc, header: "<signal.h>".}: cint
  var
    resizePipe: Waker
    previousResize: Sigaction
    resizeOwned, lifecycleOwned: bool
    lifecycleNumbers: array[LifecycleSignal, cint]
    previousLifecycle: array[LifecycleSignal, Sigaction]
    # Written by the handler, read and cleared by `takeSignals`.
    lifecyclePending {.volatile.}: array[LifecycleSignal, cint]

  proc onLifecycle(signal: cint) {.noconv.} =
    # Async-signal-safe: one flag and one pipe write. The previous handler is not called, since
    # the default action would end or stop the process before the terminal is restored.
    for kind in LifecycleSignal:
      if lifecycleNumbers[kind] == signal: lifecyclePending[kind] = 1
    wake(resizePipe)

  proc onResize(signal: cint) {.noconv.} =
    # Async-signal-safe: one write to the pipe, then any handler that was installed before.
    wake(resizePipe)
    let previous = previousResize.sa_handler
    if (previousResize.sa_flags and SA_SIGINFO) == 0 and previous != SIG_DFL and
        previous != SIG_IGN and not previous.isNil:
      previous(signal)

proc enableResizeSignal*(source: var Input): bool =
  ## Opt-in. Installs a SIGWINCH handler so `poll` reports a resize the moment it happens and a
  ## blocking `poll(-1)` no longer wakes every 50 ms to check the size. The handler saves the
  ## previous action, calls it after its own single pipe write, and `disableResizeSignal` or
  ## `restore` puts it back. Returns false when another input already owns the signal, and on
  ## Windows: there `poll` compares the size as soon as a console buffer-size record arrives, and
  ## still every 50 ms, because a classic console sends no record when only its height changes.
  ## Raises OSError when the pipe or handler cannot be set up.
  when defined(windows): false
  else:
    if source.resizeSignal: return true
    if resizeOwned: return false
    if not lifecycleOwned: resizePipe = initWaker()
    var action: Sigaction
    action.sa_handler = onResize
    discard sigemptyset(action.sa_mask)
    # SA_RESTART keeps the application's own blocking calls from failing with EINTR.
    action.sa_flags = SA_RESTART
    if sigaction(SIGWINCH, action, previousResize) != 0:
      let error = osLastError()
      if not lifecycleOwned: resizePipe.close()
      raiseOSError(error)
    resizeOwned = true
    source.resizeSignal = true
    true

proc disableResizeSignal*(source: var Input) =
  ## Restores the SIGWINCH action saved by `enableResizeSignal`; does nothing when not enabled.
  when not defined(windows):
    if not source.resizeSignal: return
    source.resizeSignal = false
    discard sigaction(SIGWINCH, previousResize, nil)
    resizeOwned = false
    if not lifecycleOwned: resizePipe.close()

func resizeSignalEnabled*(source: Input): bool = source.resizeSignal

when defined(windows):
  var
    lifecycleOwned: bool
    lifecyclePending {.volatile.}: array[LifecycleSignal, cint]
    lifecycleSeen {.volatile.}: cint # Set once the application has taken a closing request.

  proc setConsoleCtrlHandler(handler: pointer, add: cint): cint {.stdcall, dynlib: "kernel32",
      importc: "SetConsoleCtrlHandler".}
  proc sleepMs(ms: uint32) {.stdcall, dynlib: "kernel32", importc: "Sleep".}

  proc onConsoleControl(kind: uint32): cint {.stdcall.} =
    # Runs on a thread Windows starts. Ctrl+C (0) and Ctrl+Break (1) are handled here. For a
    # closed console, logoff or shutdown the process ends when this returns, so it waits up to
    # 4 s (Windows allows 5) for the loop to restore the console.
    if kind <= 1:
      lifecyclePending[LifecycleSignal.Interrupt] = 1
      return 1
    lifecyclePending[LifecycleSignal.Hangup] = 1
    var waited = 0
    while lifecycleSeen == 0 and waited < 4000:
      sleepMs(10); waited += 10
    0

proc enableLifecycleSignals*(source: var Input): bool =
  ## Opt-in. Catches SIGINT, SIGTERM, SIGHUP, SIGTSTP and SIGCONT, which would otherwise end or
  ## stop the process with the terminal still in raw mode and on the alternate screen. `poll`
  ## then returns a `Wake` and `takeSignals` says which arrived; `App.next` acts on them. On
  ## Windows it catches the console's Ctrl+C, Ctrl+Break, close, logoff and shutdown events.
  ## Returns false when another input already owns the signals. `restore` and
  ## `disableLifecycleSignals` put the previous actions back. Raises OSError when a handler cannot
  ## be installed.
  if source.lifecycleSignals: return true
  if lifecycleOwned: return false
  when defined(windows):
    lifecycleSeen = 0
    if setConsoleCtrlHandler(cast[pointer](onConsoleControl), 1) == 0: raiseOSError(osLastError())
  else:
    lifecycleNumbers = [SIGINT, SIGTERM, SIGHUP, SIGTSTP, SIGCONT]
    if not resizeOwned: resizePipe = initWaker()
    var action: Sigaction
    action.sa_handler = onLifecycle
    discard sigemptyset(action.sa_mask)
    action.sa_flags = SA_RESTART
    for kind in LifecycleSignal:
      if sigaction(lifecycleNumbers[kind], action, previousLifecycle[kind]) != 0:
        let error = osLastError()
        for done in LifecycleSignal:
          if done == kind: break
          discard sigaction(lifecycleNumbers[done], previousLifecycle[done], nil)
        if not resizeOwned: resizePipe.close()
        raiseOSError(error)
  for kind in LifecycleSignal: lifecyclePending[kind] = 0
  lifecycleOwned = true
  source.lifecycleSignals = true
  true

proc disableLifecycleSignals*(source: var Input) =
  ## Restores the actions saved by `enableLifecycleSignals`; does nothing when not enabled.
  if not source.lifecycleSignals: return
  source.lifecycleSignals = false
  when defined(windows):
    lifecycleSeen = 1
    discard setConsoleCtrlHandler(cast[pointer](onConsoleControl), 0)
  else:
    for kind in LifecycleSignal:
      discard sigaction(lifecycleNumbers[kind], previousLifecycle[kind], nil)
    if not resizeOwned: resizePipe.close()
  lifecycleOwned = false

func lifecycleSignalsEnabled*(source: Input): bool = source.lifecycleSignals

proc signalsPending(source: Input): bool =
  if not source.lifecycleSignals: return false
  for kind in LifecycleSignal:
    if lifecyclePending[kind] != 0: return true

proc takeSignals*(source: var Input): set[LifecycleSignal] =
  ## The signals that arrived since the last call. Taking a Windows close request lets the
  ## console's handler return, which ends the process: restore the terminal first.
  if not source.lifecycleSignals: return
  for kind in LifecycleSignal:
    if lifecyclePending[kind] != 0:
      lifecyclePending[kind] = 0
      result.incl kind

proc signalsHandled*(source: var Input) =
  ## Tells a waiting Windows close handler that the terminal is restored. A no-op elsewhere.
  when defined(windows): lifecycleSeen = 1
  else: discard source

proc raiseDefault*(signal: LifecycleSignal) =
  ## Delivers `signal` to this process with its default action, which ends it (or, for
  ## `Suspend`, stops it until it is continued). Call it after restoring the terminal. On
  ## Windows it quits with status 1, and does nothing for `Suspend` and `Continue`.
  when defined(windows):
    if signal in {LifecycleSignal.Interrupt, LifecycleSignal.Terminate, LifecycleSignal.Hangup}:
      quit(1)
  else:
    if signal == LifecycleSignal.Continue: return
    let number = if signal == LifecycleSignal.Suspend: SIGSTOP else: lifecycleNumbers[signal]
    if signal != LifecycleSignal.Suspend:
      var action: Sigaction
      action.sa_handler = SIG_DFL
      discard sigemptyset(action.sa_mask)
      discard sigaction(number, action, nil)
    discard kill(getpid(), number)

proc restore*(source: var Input) =
  ## Disables input modes before restoring terminal attributes; surfaces the first failure.
  ## Also removes the resize signal handler.
  source.disableResizeSignal()
  source.disableLifecycleSignals()
  if not source.initialized and not source.platformState.configured: return
  source.initialized = false
  var failure: ref CatchableError
  try: source.write(disableSequence(source.capabilities))
  except CatchableError as e: failure = e
  try: restoreTerminal(source.platformState)
  except CatchableError as e:
    if failure.isNil: failure = e
  if not failure.isNil: raise failure

proc attach*(source: var Input, waker: Waker) =
  ## Makes `wake(waker)` interrupt this input's `poll` with a `Wake` event; replaces any waker
  ## attached before.
  source.waker = waker

proc detach*(source: var Input) =
  ## Stops watching the attached waker, which can then be closed.
  source.waker = Waker()

proc feed*(source: var Input, data: string) = source.parser.feed(data)
proc feed*(source: var Input, data: openArray[byte]) = source.parser.feed(data)
proc drain*(source: var Input): seq[Event] = source.parser.drain()

# Without the resize signal, resize is detected only between waits.
proc changedSize(source: var Input): Option[Event] =
  let current = if source.isFed: source.fedSize else: terminalSize(source.outputFile)
  if current != source.lastSize:
    source.lastSize = current
    return some(resizeEvent(current.width, current.height))

proc escapeLeft(source: var Input): int =
  # Milliseconds until the buffered escape bytes time out; -1 when none are waiting.
  let n = source.parser.pending.len
  if n == 0 or (source.parser.pending[0] != '\e' and not source.parser.awaitsEscape):
    source.escapeWaiting = false
    return -1
  if not source.escapeWaiting or n != source.escapeLen:
    source.escapeWaiting = true; source.escapeStalls = 0
    source.escapeLen = n; source.escapeStarted = getMonoTime()
  # The parser lets some sequences wait through one timeout; after two that change nothing, the
  # bytes (an unfinished paste) wait for input.
  if source.escapeStalls >= 2: return -1
  let limit = if source.parser.awaitsEscape: EscapeTimeoutMs else: SequenceTimeoutMs
  max(0, limit - int((getMonoTime()-source.escapeStarted).inMilliseconds))

proc expire(source: var Input): Option[Event] =
  source.parser.timeout()
  let n = source.parser.pending.len
  if n == source.escapeLen and not source.parser.hasEvents: inc source.escapeStalls
  else: source.escapeStalls = 0
  source.escapeLen = n; source.escapeStarted = getMonoTime()
  source.parser.nextEvent()

proc takeReplies*(source: var Input): seq[string] =
  ## Takes the terminal replies decoded so far, oldest first.
  source.parser.takeReplies()

proc poll*(source: var Input, timeoutMs: int): Option[Event] =
  ## Waits up to `timeoutMs` for one event; a negative timeout waits indefinitely. It always
  ## performs at least one wait, so a zero timeout still reports input that is already available.
  ## Events already decoded come first; then an attached waker's pending wake returns `Wake`.
  ## A fed input never waits: it returns what `feed` and `resize` left, or none.
  let started = getMonoTime()
  var firstWait = true
  while true:
    result = source.parser.nextEvent()
    if result.isSome: return
    result = source.changedSize()
    if result.isSome: return
    if source.waker.drain(): return some(wakeEvent())
    if source.signalsPending: return some(wakeEvent())
    if source.wakeOnReply and source.parser.hasReplies: return some(wakeEvent())
    # A lone Escape resolves after 25 ms; any other unfinished sequence after 250 ms.
    let left = source.escapeLeft()
    if left == 0:
      result = source.expire()
      if result.isSome: return
      continue
    if source.isFed: return none(Event)
    let elapsed = int((getMonoTime()-started).inMilliseconds)
    if timeoutMs >= 0 and not firstWait and elapsed >= timeoutMs: return none(Event)
    var wait = if timeoutMs >= 0: max(0, timeoutMs-elapsed)
      elif source.resizeSignal: -1
      else: 50
    if left > 0: wait = if wait < 0: left else: min(wait, left)
    when defined(windows):
      # The console control handler cannot interrupt the wait.
      if source.lifecycleSignals: wait = if wait < 0: 50 else: min(wait, 50)
    firstWait = false
    when defined(windows):
      let ready = waitReadable(source.inputFile, wait, source.waker.wakeHandle)
    else:
      let ready = waitReadable(source.inputFile, wait,
        if source.waker.isOpen: source.waker.wakeFd else: -1,
        if source.resizeSignal or source.lifecycleSignals: resizePipe.wakeFd else: -1)
    if ready == WaitResult.Resized:
      when not defined(windows): discard resizePipe.drain()
      result = source.changedSize()
      if result.isSome: return
      continue
    if ready == WaitResult.Woken:
      if source.waker.drain(): return some(wakeEvent())
      continue
    if ready == WaitResult.Timeout:
      if source.waker.drain(): return some(wakeEvent())
      # A wait cut short for buffered escape bytes goes round again to resolve them.
      if timeoutMs < 0 or left > 0 or source.signalsPending: continue
      return none(Event)
    let data = readAvailable(source.inputFile)
    if data.len == 0:
      source.eof = true; source.parser.finish()
      return source.parser.nextEvent()
    source.parser.feed(data)

proc receive*(source: var Input, timeoutMs: int): bool =
  ## Waits up to `timeoutMs` for input bytes and decodes them, without returning events: they
  ## stay queued for `poll`, and replies go to `parser`'s reply queue. Returns whether bytes
  ## arrived. For loops that wait on replies, such as `queryCapabilities`.
  if source.isFed or not waitReadable(source.inputFile, max(0, timeoutMs)): return false
  let data = readAvailable(source.inputFile)
  if data.len == 0:
    source.eof = true; source.parser.finish()
    return false
  source.parser.feed(data)
  true

proc read*(source: var Input): Event =
  ## Blocks until an event arrives; raises EOFError once input is closed and drained.
  while true:
    let event = source.poll(-1)
    if event.isSome: return event.get
    if source.eof: raise newException(EOFError, "terminal input closed")

template withInput*(name: untyped, sourceValue: untyped, body: untyped) =
  block:
    var name {.inject.} = sourceValue
    name.init()
    try: body
    finally: name.restore()
