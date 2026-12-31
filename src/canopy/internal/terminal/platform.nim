## Native terminal primitives shared by the ANSI backend and optional input.
import ../../core/layout/geometry
import ../../runtime/backends/types

type WaitResult* {.pure.} = enum
  ## Why a wait ended: the timeout, readable input, a waker, or the resize signal's pipe.
  Timeout, Ready, Woken, Resized

when defined(windows):
  import std/[monotimes, times, winlean]

  type
    Coord {.importc: "COORD", header: "<windows.h>".} = object
      x {.importc: "X".}: int16
      y {.importc: "Y".}: int16
    SmallRect {.importc: "SMALL_RECT", header: "<windows.h>".} = object
      left {.importc: "Left".}: int16
      top {.importc: "Top".}: int16
      right {.importc: "Right".}: int16
      bottom {.importc: "Bottom".}: int16
    ConsoleScreenBufferInfo {.importc: "CONSOLE_SCREEN_BUFFER_INFO",
        header: "<windows.h>".} = object
      size {.importc: "dwSize".}: Coord
      cursorPosition {.importc: "dwCursorPosition".}: Coord
      attributes {.importc: "wAttributes".}: uint16
      window {.importc: "srWindow".}: SmallRect
      maximumWindowSize {.importc: "dwMaximumWindowSize".}: Coord
    ConsoleFontInfoEx {.importc: "CONSOLE_FONT_INFOEX", header: "<windows.h>".} = object
      cbSize {.importc: "cbSize".}: uint32
      font {.importc: "nFont".}: uint32
      fontSize {.importc: "dwFontSize".}: Coord
      fontFamily {.importc: "FontFamily".}: uint32
      fontWeight {.importc: "FontWeight".}: uint32
      faceName {.importc: "FaceName".}: array[32, uint16]
    KeyEventRecord {.importc: "KEY_EVENT_RECORD", header: "<windows.h>".} = object
      keyDown {.importc: "bKeyDown".}: WINBOOL
      virtualKeyCode {.importc: "wVirtualKeyCode".}: uint16
      unicodeChar {.importc: "uChar.UnicodeChar".}: uint16
      controlKeyState {.importc: "dwControlKeyState".}: uint32
    InputRecord {.importc: "INPUT_RECORD", header: "<windows.h>".} = object
      eventType {.importc: "EventType".}: uint16
      keyEvent {.importc: "Event.KeyEvent".}: KeyEventRecord
    PlatformTerminalState* = object
      ## Console modes captured at configure time; `restoreTerminal` puts back only what was saved.
      inputHandle, outputHandle: Handle
      inputMode, outputMode: uint32
      inputModeSaved, outputModeSaved, configured*: bool
      quickEditChanged: bool

  const
    EnableProcessedInput = 0x0001'u32
    EnableLineInput = 0x0002'u32
    EnableEchoInput = 0x0004'u32
    EnableWindowInput = 0x0008'u32
    EnableInsertMode = 0x0020'u32
    EnableQuickEditMode = 0x0040'u32
    EnableExtendedFlags = 0x0080'u32
    EnableAutoPosition = 0x0100'u32
    EnableVirtualTerminalInput = 0x0200'u32
    EnableVirtualTerminalProcessing = 0x0004'u32
    KeyEvent = 0x0001'u16
    WindowBufferSizeEvent = 0x0004'u16
    VkMenu = 0x12'u16
    RightCtrlPressed = 0x0004'u32
    LeftCtrlPressed = 0x0008'u32
    # Shift, Ctrl, Alt, Caps Lock, both Windows keys, Num Lock, Scroll Lock and the left and right
    # variants of Shift, Ctrl and Alt.
    ModifierKeys = {0x10'u16, 0x11, 0x12, 0x14, 0x5B, 0x5C, 0x90, 0x91, 0xA0, 0xA1, 0xA2, 0xA3,
      0xA4, 0xA5}

  proc getOsHandle(fd: cint): Handle {.importc: "_get_osfhandle", header: "<io.h>".}
  proc getConsoleMode(h: Handle, mode: ptr uint32): WINBOOL {.stdcall, dynlib: "kernel32",
      importc: "GetConsoleMode".}
  proc setConsoleMode(h: Handle, mode: uint32): WINBOOL {.stdcall, dynlib: "kernel32",
      importc: "SetConsoleMode".}
  proc getConsoleScreenBufferInfo(h: Handle, info: ptr ConsoleScreenBufferInfo): WINBOOL {.stdcall,
      dynlib: "kernel32", importc: "GetConsoleScreenBufferInfo".}
  proc getCurrentConsoleFontEx(h: Handle, maximumWindow: WINBOOL,
      info: ptr ConsoleFontInfoEx): WINBOOL {.stdcall, dynlib: "kernel32",
      importc: "GetCurrentConsoleFontEx".}
  proc peekConsoleInput(h: Handle, buffer: ptr InputRecord, length: uint32,
      read: ptr uint32): WINBOOL {.stdcall, dynlib: "kernel32", importc: "PeekConsoleInputW".}
  proc readConsoleInput(h: Handle, buffer: ptr InputRecord, length: uint32,
      read: ptr uint32): WINBOOL {.stdcall, dynlib: "kernel32", importc: "ReadConsoleInputW".}

  proc configureTerminal*(input, output: File, rawMode: bool,
      disableQuickEdit = false): PlatformTerminalState =
    ## Enables VT processing and, with `rawMode`, unbuffered input. `disableQuickEdit` turns off
    ## quick-edit selection, which would otherwise take mouse input from the application. A failed
    ## input change rolls the output mode back before raising, so the console is never left
    ## half-configured.
    result.inputHandle = getOsHandle(cint(input.getFileHandle)); result.outputHandle = getOsHandle(
        cint(output.getFileHandle))
    if getConsoleMode(result.outputHandle, addr result.outputMode) != 0:
      result.outputModeSaved = true
      if setConsoleMode(result.outputHandle, result.outputMode or
          EnableVirtualTerminalProcessing) == 0:
        raise newException(IOError, "SetConsoleMode(output) failed: " & $getLastError())
    if getConsoleMode(result.inputHandle, addr result.inputMode) != 0:
      result.inputModeSaved = true
      if rawMode or disableQuickEdit:
        var mode = result.inputMode
        if rawMode:
          mode = (mode and not (EnableProcessedInput or EnableLineInput or EnableEchoInput)) or
            EnableWindowInput or EnableVirtualTerminalInput
        if disableQuickEdit:
          # The quick-edit bit only takes effect together with the extended-flags bit, and a mode
          # with that bit also sets insert mode and auto-position. A console that does not report
          # the bit hides all three, so the other two are kept at their default, on.
          if (mode and EnableExtendedFlags) == 0:
            mode = mode or EnableInsertMode or EnableAutoPosition
          mode = (mode and not EnableQuickEditMode) or EnableExtendedFlags
          result.quickEditChanged = true
        if setConsoleMode(result.inputHandle, mode) == 0:
          if result.outputModeSaved: discard setConsoleMode(result.outputHandle, result.outputMode)
          raise newException(IOError, "SetConsoleMode(input) failed: " & $getLastError())
    result.configured = true

  proc restoreTerminal*(state: var PlatformTerminalState) =
    if not state.configured: return
    var failed = false
    if state.inputModeSaved:
      if state.quickEditChanged and (state.inputMode and EnableExtendedFlags) == 0:
        # The saved mode did not report quick-edit, insert mode or auto-position, so they go back
        # to their default, on. The saved mode written next makes the console hide them again.
        if setConsoleMode(state.inputHandle, state.inputMode or EnableExtendedFlags or
            EnableQuickEditMode or EnableInsertMode or EnableAutoPosition) == 0: failed = true
      if setConsoleMode(state.inputHandle, state.inputMode) == 0: failed = true
    if state.outputModeSaved and setConsoleMode(state.outputHandle, state.outputMode) ==
        0: failed = true
    state.configured = false
    if failed: raise newException(IOError, "restoring Windows console mode failed")

  proc terminalSize*(output: File): Size =
    ## Window size, not buffer size; falls back to 80x24 when the handle is not a console.
    var info: ConsoleScreenBufferInfo
    let handle = getOsHandle(cint(output.getFileHandle))
    if getConsoleScreenBufferInfo(handle, addr info) != 0:
      return initSize(int(info.window.right-info.window.left+1), int(
          info.window.bottom-info.window.top+1))
    initSize(80, 24)

  proc terminalWindowSize*(output: File): WindowSize =
    result.columnsRows = terminalSize(output)
    var font = ConsoleFontInfoEx(cbSize: uint32(sizeof(ConsoleFontInfoEx)))
    let handle = getOsHandle(cint(output.getFileHandle))
    if getCurrentConsoleFontEx(handle, 0, addr font) != 0:
      result.pixels = initSize(result.columnsRows.width*max(0, int(font.fontSize.x)),
          result.columnsRows.height*max(0, int(font.fontSize.y)))

  proc terminalCursorPosition*(input, output: File): Position =
    discard input
    var info: ConsoleScreenBufferInfo
    let handle = getOsHandle(cint(output.getFileHandle))
    if getConsoleScreenBufferInfo(handle, addr info) != 0:
      return initPosition(max(0, int(info.cursorPosition.x-info.window.left)), max(0, int(
          info.cursorPosition.y-info.window.top)))

  func isCharacter(record: InputRecord): bool =
    ## Whether `ReadFile` returns characters for the record: a key press that carries one, or the
    ## Alt release that ends an Alt+numpad code.
    record.eventType == KeyEvent and record.keyEvent.unicodeChar != 0 and
      (record.keyEvent.keyDown != 0 or record.keyEvent.virtualKeyCode == VkMenu)

  # NUL bytes that `readAvailable` still owes for Ctrl+Space records already removed from the
  # console queue. A process has one console, so one count per thread is enough.
  var pendingNul {.threadvar.}: int

  func isNul(record: InputRecord): bool =
    ## Ctrl+Space and Ctrl+@: the console queues the NUL character as a key press without a
    ## character while Ctrl is held. A modifier key pressed while Ctrl is held is not one.
    record.eventType == KeyEvent and record.keyEvent.keyDown != 0 and
      record.keyEvent.unicodeChar == 0 and
      (record.keyEvent.controlKeyState and (LeftCtrlPressed or RightCtrlPressed)) != 0 and
      record.keyEvent.virtualKeyCode notin ModifierKeys

  proc skipNonCharacters(handle: Handle): tuple[character, resized: bool] =
    ## Removes the console records ahead of the first character, because `ReadFile` blocks on
    ## them, and reports whether a character is left and whether a buffer-size record was removed.
    ## A NUL record is removed too and counted in `pendingNul`, so reading it never depends on
    ## how `ReadFile` matches it against the keyboard layout.
    var records: array[16, InputRecord]
    while true:
      var count: uint32
      if peekConsoleInput(handle, addr records[0], uint32(records.len), addr count) == 0:
        raise newException(IOError, "PeekConsoleInput failed: " & $getLastError())
      var skip = 0
      var nul = false
      while skip < int(count) and not nul and not records[skip].isCharacter:
        if records[skip].eventType == WindowBufferSizeEvent: result.resized = true
        nul = records[skip].isNul
        inc skip
      if skip > 0:
        var removed: uint32
        if readConsoleInput(handle, addr records[0], uint32(skip), addr removed) == 0:
          raise newException(IOError, "ReadConsoleInput failed: " & $getLastError())
      if nul:
        inc pendingNul
        result.character = true
        return
      if skip < int(count):
        result.character = true
        return
      if int(count) < records.len: return

  proc waitReadable*(input: File, timeoutMs: int, wakeHandle: Handle): WaitResult =
    ## Waits up to `timeoutMs` (negative: indefinitely) for input that `readAvailable` returns
    ## without blocking, for `wakeHandle` (ignored when 0) to be signalled, or for a console
    ## resize. A wake takes precedence over input. On a console, records that carry no character,
    ## such as focus changes and key releases, are consumed while waiting; a buffer-size record
    ## among them returns `Resized`. A Ctrl+Space record counts as input.
    let handle = getOsHandle(cint(input.getFileHandle))
    var mode: uint32
    let console = getConsoleMode(handle, addr mode) != 0
    var handles: WOHandleArray
    var count = 0'i32
    if wakeHandle != 0:
      handles[0] = wakeHandle; count = 1
    handles[count] = handle; inc count
    if console and pendingNul > 0:
      if wakeHandle != 0 and waitForSingleObject(wakeHandle, 0) == WAIT_OBJECT_0:
        return WaitResult.Woken
      return WaitResult.Ready
    let started = getMonoTime()
    while true:
      let left = if timeoutMs < 0: INFINITE
        else: int32(max(0, timeoutMs-int((getMonoTime()-started).inMilliseconds)))
      # The lowest signalled index is returned, so the waker in slot 0 wins.
      let wait = waitForMultipleObjects(count, addr handles, 0, left)
      if wait == WAIT_TIMEOUT: return WaitResult.Timeout
      if wait < WAIT_OBJECT_0 or wait >= WAIT_OBJECT_0+count:
        raise newException(IOError, "WaitForMultipleObjects failed: " & $getLastError())
      if wakeHandle != 0 and wait == WAIT_OBJECT_0: return WaitResult.Woken
      if not console: return WaitResult.Ready
      let (character, resized) = skipNonCharacters(handle)
      if resized: return WaitResult.Resized
      if character: return WaitResult.Ready

  proc waitReadable*(input: File, timeoutMs: int): bool =
    ## Waits up to `timeoutMs` (negative: indefinitely) for input that `readAvailable` returns
    ## without blocking.
    let started = getMonoTime()
    while true:
      let left = if timeoutMs < 0: -1
        else: max(0, timeoutMs-int((getMonoTime()-started).inMilliseconds))
      case waitReadable(input, left, 0)
      of WaitResult.Ready: return true
      of WaitResult.Resized: continue
      of WaitResult.Timeout, WaitResult.Woken: return false

  proc readAvailable*(input: File, maxBytes = 4096): string =
    ## Blocks until at least one byte is available; an empty result means end of input.
    if maxBytes <= 0: return ""
    if pendingNul > 0:
      result = newString(min(maxBytes, pendingNul))
      pendingNul -= result.len
      return
    result = newString(maxBytes); var count: int32
    let handle = getOsHandle(cint(input.getFileHandle))
    if readFile(handle, addr result[0], int32(maxBytes), addr count, nil) == 0:
      raise newException(IOError, "ReadFile failed: " & $getLastError())
    result.setLen(int(count))

else:
  import std/[os, posix, strutils, tables]
  import posix/termios

  # Bytes read while polling for a cursor-position report but belonging to the application.
  # They are replayed by `readAvailable` so no keystroke is lost to the query.
  var pendingInput {.threadvar.}: Table[cint, string]

  type PlatformTerminalState* = object
    inputFd*: cint
    original*: Termios
    modeSaved*, configured*: bool

  proc configureTerminal*(input, output: File, rawMode: bool,
      disableQuickEdit = false): PlatformTerminalState =
    ## Switches the input terminal to raw mode, saving the original attributes for restoration.
    ## A non-tty input is left untouched, which keeps piped and test input working.
    ## `disableQuickEdit` applies to Windows consoles only.
    discard output; discard disableQuickEdit
    result.inputFd = cint(input.getFileHandle)
    if rawMode and isatty(result.inputFd) != 0:
      if tcGetAttr(result.inputFd, addr result.original) != 0: raiseOSError(osLastError())
      result.modeSaved = true
      var raw = result.original
      raw.c_iflag = raw.c_iflag and not (IGNBRK or BRKINT or PARMRK or ISTRIP or INLCR or IGNCR or
          ICRNL or IXON)
      raw.c_oflag = raw.c_oflag and not OPOST
      raw.c_cflag = (raw.c_cflag and not (CSIZE or PARENB)) or CS8
      raw.c_lflag = raw.c_lflag and not (ECHO or ECHONL or ICANON or IEXTEN or ISIG)
      raw.c_cc[VMIN] = char(1); raw.c_cc[VTIME] = char(0)
      if tcSetAttr(result.inputFd, TCSAFLUSH, addr raw) != 0: raiseOSError(osLastError())
    result.configured = true

  proc restoreTerminal*(state: var PlatformTerminalState) =
    if not state.configured: return
    state.configured = false
    # Restoration must not wait for a terminal's output queue. In particular,
    # a pseudo-terminal can have pending output while its controller is being
    # unwound after an exception.
    if state.modeSaved and tcSetAttr(state.inputFd, TCSANOW, addr state.original) !=
        0: raiseOSError(osLastError())

  proc terminalSize*(output: File): Size =
    var ws: IOctl_WinSize
    if ioctl(cint(output.getFileHandle), TIOCGWINSZ, addr ws) == 0 and ws.ws_col > 0 and ws.ws_row > 0:
      return initSize(int(ws.ws_col), int(ws.ws_row))
    initSize(80, 24)

  proc terminalWindowSize*(output: File): WindowSize =
    var ws: IOctl_WinSize
    if ioctl(cint(output.getFileHandle), TIOCGWINSZ, addr ws) == 0:
      result.columnsRows = initSize(int(ws.ws_col), int(ws.ws_row))
      result.pixels = initSize(int(ws.ws_xpixel), int(ws.ws_ypixel))
    else: result.columnsRows = initSize(80, 24)

  proc waitReadable*(input: File, timeoutMs: int): bool
  proc readAvailable*(input: File, maxBytes = 4096): string

  proc terminalCursorPosition*(input, output: File): Position =
    ## Queries the terminal with DSR and waits briefly for the reply; returns (0, 0) when input or
    ## output is not a tty or no report arrives. Bytes read that are not the report are buffered
    ## for the next `readAvailable`.
    let inputFd = cint(input.getFileHandle); let outputFd = cint(output.getFileHandle)
    if isatty(inputFd) == 0 or isatty(outputFd) == 0: return
    var query = "\e[6n"
    if output.writeBuffer(unsafeAddr query[0], query.len) != query.len:
      raise newException(IOError, "short terminal cursor query write")
    output.flushFile()
    var response = ""
    for attempt in 0..<4:
      if not waitReadable(input, 25): break
      response.add(readAvailable(input, 64-response.len))
      let start = response.find("\e["); let finish = response.find('R', max(0, start+2))
      if start >= 0 and finish > start:
        let fields = response[start+2..<finish].split(';')
        if fields.len == 2:
          try:
            let position = initPosition(max(0, parseInt(fields[1])-1), max(0, parseInt(fields[0])-1))
            let unrelated = response[0..<start] & response[finish+1..^1]
            if unrelated.len > 0: pendingInput.mgetOrPut(inputFd, "").add(unrelated)
            return position
          except ValueError: break
    if response.len > 0: pendingInput.mgetOrPut(inputFd, "").add(response)

  proc waitReadable*(input: File, timeoutMs: int): bool =
    ## Negative `timeoutMs` waits indefinitely. Interrupted polls are retried, so a signal does not
    ## surface as a spurious timeout.
    let fd = cint(input.getFileHandle)
    if pendingInput.hasKey(fd) and pendingInput[fd].len > 0: return true
    var descriptor = TPollfd(fd: fd, events: POLLIN)
    while true:
      let rc = poll(addr descriptor, Tnfds(1), cint(timeoutMs))
      if rc > 0:
        if (descriptor.revents and POLLNVAL) != 0: raise newException(IOError, "poll reported an invalid terminal descriptor")
        return (descriptor.revents and (POLLIN or POLLHUP or POLLERR)) != 0
      if rc == 0: return false
      if errno != EINTR: raiseOSError(osLastError())

  proc waitReadable*(input: File, timeoutMs: int, wakeFd: cint, resizeFd: cint = -1): WaitResult =
    ## Like `waitReadable`, also ending when `wakeFd` or `resizeFd` (each ignored when negative)
    ## becomes readable. A ready wake takes precedence over a resize, and both over ready input,
    ## so a stream of input cannot starve them.
    let fd = cint(input.getFileHandle)
    var descriptors = [TPollfd(fd: wakeFd, events: POLLIN), TPollfd(fd: resizeFd, events: POLLIN),
      TPollfd(fd: fd, events: POLLIN)]
    let pending = pendingInput.hasKey(fd) and pendingInput[fd].len > 0
    while true:
      # With input already buffered, only look at the other descriptors without waiting.
      let rc = if pending: poll(addr descriptors[0], Tnfds(2), 0)
        else: poll(addr descriptors[0], Tnfds(3), cint(timeoutMs))
      if rc > 0:
        for descriptor in descriptors:
          if (descriptor.revents and POLLNVAL) != 0 and descriptor.fd >= 0:
            raise newException(IOError, "poll reported an invalid descriptor")
        if (descriptors[0].revents and POLLIN) != 0: return WaitResult.Woken
        if (descriptors[1].revents and POLLIN) != 0: return WaitResult.Resized
        if (descriptors[2].revents and (POLLIN or POLLHUP or POLLERR)) != 0: return WaitResult.Ready
        return (if pending: WaitResult.Ready else: WaitResult.Timeout)
      if rc == 0: return (if pending: WaitResult.Ready else: WaitResult.Timeout)
      if errno != EINTR: raiseOSError(osLastError())

  proc readAvailable*(input: File, maxBytes: int): string =
    if maxBytes <= 0: return ""
    let fd = cint(input.getFileHandle)
    if pendingInput.hasKey(fd) and pendingInput[fd].len > 0:
      let count = min(maxBytes, pendingInput[fd].len)
      result = pendingInput[fd][0..<count]
      pendingInput[fd].delete(0..count-1)
      if pendingInput[fd].len == 0: pendingInput.del(fd)
      return
    result = newString(maxBytes)
    while true:
      let count = posix.read(fd, addr result[0], maxBytes)
      if count >= 0: result.setLen(count); return
      if errno != EINTR: raiseOSError(osLastError())
