## Optional terminal input. Import `canopy/runtime/terminal/input` explicitly.
import std/[options, monotimes, times]
when not defined(windows): import std/[os, posix]

import ../../core/layout/geometry
import ./[parser, waker]
import ../../internal/terminal/platform
export parser, waker

type
  InputCapabilities* = object
    focusEvents*, bracketedPaste*, mouseCapture*, enhancedKeyboard*: bool
    keyEvents*: bool
      ## Kitty keyboard flags 1 and 2 (`CSI > 3 u`): disambiguated keys plus repeat and release
      ## events, which arrive as `KeyEventKind.Repeat` and `Release`. Applications that act on
      ## every key event must then check the kind, so it is separate from `enhancedKeyboard`.
  Input* = object
    ## `escapeStarted`/`escapeWaiting` time the ambiguity window for a lone ESC byte, which could
    ## still become a longer sequence.
    inputFile*, outputFile*: File
    parser*: InputParser
    capabilities*: InputCapabilities
    rawMode*: bool
    initialized*, eof*: bool
    lastSize: Size
    escapeStarted: MonoTime
    escapeWaiting: bool
    platformState: PlatformTerminalState
    waker: Waker
    resizeSignal: bool

func defaultInputCapabilities*(): InputCapabilities = InputCapabilities(focusEvents: true, bracketedPaste: true)
func initInput*(input: File = stdin, output: File = stdout, capabilities = defaultInputCapabilities(), rawMode = true): Input =
  Input(inputFile: input, outputFile: output, parser: initInputParser(), capabilities: capabilities, rawMode: rawMode)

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
  source.platformState = configureTerminal(source.inputFile, source.outputFile, source.rawMode)
  try:
    source.outputFile.writeAll(enableSequence(source.capabilities)); source.outputFile.flushFile()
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
    resizeOwned: bool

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
  ## `restore` puts it back. Returns false on Windows, where resizes stay polled, or when another
  ## input already owns the signal. Raises OSError when the pipe or handler cannot be set up.
  when defined(windows): false
  else:
    if source.resizeSignal: return true
    if resizeOwned: return false
    resizePipe = initWaker()
    var action: Sigaction
    action.sa_handler = onResize
    discard sigemptyset(action.sa_mask)
    # SA_RESTART keeps the application's own blocking calls from failing with EINTR.
    action.sa_flags = SA_RESTART
    if sigaction(SIGWINCH, action, previousResize) != 0:
      let error = osLastError()
      resizePipe.close()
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
    resizePipe.close()

func resizeSignalEnabled*(source: Input): bool = source.resizeSignal

proc restore*(source: var Input) =
  ## Disables input modes before restoring terminal attributes; surfaces the first failure.
  ## Also removes the resize signal handler.
  source.disableResizeSignal()
  if not source.initialized and not source.platformState.configured: return
  source.initialized = false
  var failure: ref CatchableError
  try: source.outputFile.writeAll(disableSequence(source.capabilities)); source.outputFile.flushFile()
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
  let current = terminalSize(source.outputFile)
  if current != source.lastSize:
    source.lastSize = current
    return some(resizeEvent(current.width, current.height))

proc poll*(source: var Input, timeoutMs: int): Option[Event] =
  ## Waits up to `timeoutMs` for one event; a negative timeout waits indefinitely. It always
  ## performs at least one wait, so a zero timeout still reports input that is already available.
  ## Events already decoded come first; then an attached waker's pending wake returns `Wake`.
  let started = getMonoTime()
  var firstWait = true
  while true:
    result = source.parser.nextEvent()
    if result.isSome: return
    result = source.changedSize()
    if result.isSome: return
    if source.waker.drain(): return some(wakeEvent())
    # Bare Escape must not block longer than a partial CSI sequence would.
    if source.parser.pending == "\e":
      if not source.escapeWaiting:
        source.escapeWaiting = true; source.escapeStarted = getMonoTime()
      if (getMonoTime()-source.escapeStarted).inMilliseconds >= 25:
        source.parser.finishEscape(); source.escapeWaiting = false
        return source.parser.nextEvent()
    else: source.escapeWaiting = false
    let elapsed = int((getMonoTime()-started).inMilliseconds)
    if timeoutMs >= 0 and not firstWait and elapsed >= timeoutMs: return none(Event)
    var wait = if timeoutMs >= 0: max(0, timeoutMs-elapsed)
      elif source.resizeSignal: -1
      else: 50
    if source.escapeWaiting:
      let left = max(0, 25-int((getMonoTime()-source.escapeStarted).inMilliseconds))
      wait = if wait < 0: left else: min(wait, left)
    firstWait = false
    when defined(windows):
      # The console wait cannot watch the waker's flag, so poll it in slices.
      let sliced = source.waker.isOpen and (timeoutMs < 0 or wait > 50)
      if source.waker.isOpen: wait = min(wait, 50)
      let ready = if waitReadable(source.inputFile, wait): WaitResult.Ready else: WaitResult.Timeout
    else:
      const sliced = false
      let ready = waitReadable(source.inputFile, wait,
        if source.waker.isOpen: source.waker.wakeFd else: -1,
        if source.resizeSignal: resizePipe.wakeFd else: -1)
    when not defined(windows):
      if ready == WaitResult.Resized:
        discard resizePipe.drain()
        result = source.changedSize()
        if result.isSome: return
        continue
    if ready == WaitResult.Woken:
      if source.waker.drain(): return some(wakeEvent())
      continue
    if ready == WaitResult.Timeout:
      if source.escapeWaiting and (getMonoTime()-source.escapeStarted).inMilliseconds >= 25:
        source.parser.finishEscape(); source.escapeWaiting = false
        return source.parser.nextEvent()
      if source.waker.drain(): return some(wakeEvent())
      if timeoutMs < 0 or sliced: continue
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
  if not waitReadable(source.inputFile, max(0, timeoutMs)): return false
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
