## Process-wide stdout and stderr capture for a split footer. Start before constructing
## the terminal and direct both its backend and input to the saved output file.
import std/[locks, os]
import ./index as terminal

when defined(windows):
  import std/winlean
  proc dup(fd: cint): cint {.importc: "_dup", header: "<io.h>".}
  proc dup2(fd, target: cint): cint {.importc: "_dup2", header: "<io.h>".}
  proc close(fd: cint): cint {.importc: "_close", header: "<io.h>".}
  proc read(fd: cint, buf: pointer, length: int): cint {.importc: "_read", header: "<io.h>".}
  proc makePipe(fds: ptr cint, size, mode: cint): cint {.importc: "_pipe", header: "<io.h>".}
  proc getOsHandle(fd: cint): Handle {.importc: "_get_osfhandle", header: "<io.h>".}
  proc setHandle(which: int32, handle: Handle): int32 {.stdcall, dynlib: "kernel32",
    importc: "SetStdHandle".}
  proc pipe(fds: var array[2, cint]): cint = makePipe(addr fds[0], 65536, 0x8080)
else:
  import std/posix

const CaptureLimit* = 64 * 1024 * 1024

type
  SharedCapture = object
    lock: Lock
    input: cint
    data: ptr UncheckedArray[char]
    length, capacity, dropped: int
    discarding: bool
    lineStart: int
  OutputCapture* = ref object
    output*: File ## The original stdout. Keep this open until the terminal has restored.
    savedError: cint
    shared: ptr SharedCapture
    reader: Thread[ptr SharedCapture]

var active: bool

proc collect(state: ptr SharedCapture) {.thread.} =
  var buf: array[8192, char]
  while true:
    let n = read(state.input, addr buf[0], buf.len)
    when not defined(windows):
      if n < 0 and errno == EINTR: continue
    if n <= 0: break
    withLock state.lock:
      for i in 0..<n:
        let ch = buf[i]
        if state.length == state.capacity and not state.discarding:
          state.length = state.lineStart
          state.discarding = true
        if state.discarding:
          if ch == '\n':
            inc state.dropped
            state.discarding = false
        else:
          state.data[state.length] = ch
          inc state.length
          if ch == '\n': state.lineStart = state.length

proc redirect(fd, target: cint) =
  if dup2(fd,target) < 0: raiseOSError(osLastError())
  when defined(windows):
    if setHandle(if target == 1: -11 else: -12, getOsHandle(target)) == 0:
      raiseOSError(osLastError())

proc startCapture*(limit = CaptureLimit): OutputCapture =
  ## Only one capture may be active. Pair this call with stopCapture in a finally block.
  if active or limit notin 1..CaptureLimit: raise newException(ValueError, "invalid output capture")
  stdout.flushFile()
  stderr.flushFile()
  var fds: array[2, cint]
  if pipe(fds) != 0: raiseOSError(osLastError())
  defer: discard close(fds[1])
  let saved = dup(1)
  let err = dup(2)
  new(result)
  try:
    if saved < 0 or err < 0: raiseOSError(osLastError())
    if not open(result.output, FileHandle(saved), fmWrite): raiseOSError(osLastError())
    result.savedError = err
    result.shared = createShared(SharedCapture)
    let state = result.shared
    state.capacity = limit
    state.data = cast[ptr UncheckedArray[char]](allocShared(limit))
    state.input = fds[0]
    initLock(state.lock)
    redirect(fds[1],1)
    redirect(fds[1],2)
    createThread(result.reader, collect, state)
    active = true
  except:
    if saved >= 0:
      redirect(saved,1)
      if result.output != nil: result.output.close()
      else: discard close(saved)
    if err >= 0:
      redirect(err,2)
      discard close(err)
    discard close(fds[0])
    if result.shared != nil:
      deinitLock(result.shared.lock)
      deallocShared(result.shared.data)
      deallocShared(result.shared)
    raise

func plainRows*(data: string): seq[string] =
  ## Strip CSI and string controls, including hyperlinks and clipboard operations.
  type Mode = enum Plain, Escape, Csi, ControlString, StringEscape
  var mode: Mode
  var line = ""
  for c in data:
    case mode
    of Plain:
      case c
      of '\e': mode = Escape
      of '\n':
        result.add line
        line = ""
      of '\t': line.add "    "
      else:
        if c >= ' ' and c != '\x7f': line.add c
    of Escape:
      case c
      of '[': mode = Csi
      of ']', 'P', '_', '^', 'X': mode = ControlString
      else: mode = Plain
    of Csi:
      if c in '@'..'~': mode = Plain
    of ControlString:
      if c == '\a': mode = Plain
      elif c == '\e': mode = StringEscape
    of StringEscape: mode = if c == '\\': Plain else: ControlString
  if line.len > 0: result.add line

proc take(capture: OutputCapture, finish: bool): seq[string] =
  let state = capture.shared
  if state.isNil: return
  var data: string
  var dropped: int
  withLock state.lock:
    let count = if finish: state.length else: state.lineStart
    data = newString(count)
    if count > 0: copyMem(addr data[0], state.data, count)
    state.length -= count
    if state.length > 0: moveMem(state.data, addr state.data[count], state.length)
    state.lineStart = 0
    dropped = state.dropped + ord(finish and state.discarding)
    state.dropped = 0
  result = plainRows(data)
  if dropped > 0: result.add "[" & $dropped & " lines dropped]"

proc drain*[B](capture: OutputCapture, t: var Terminal[B]) =
  ## Submit complete lines. A final partial line stays buffered until stopCapture.
  t.writeToScrollback(capture.take(false))

proc stopCapture*(capture: OutputCapture): seq[string] {.discardable.} =
  ## Restore both descriptors, wait for the pipe and return the remaining rows.
  if capture.shared == nil: return
  stdout.flushFile()
  stderr.flushFile()
  redirect(cint(capture.output.getFileHandle), 1)
  redirect(capture.savedError, 2)
  discard close(capture.savedError)
  joinThread(capture.reader)
  let state = capture.shared
  discard close(state.input)
  result = capture.take(true)
  deinitLock(state.lock)
  deallocShared(state.data)
  deallocShared(state)
  capture.shared = nil
  active = false

proc close*(capture: OutputCapture) =
  ## Close the saved output file after the backend is restored.
  discard capture.stopCapture()
  if capture.output != nil:
    capture.output.close()
    capture.output = nil
