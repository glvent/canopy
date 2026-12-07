## Windows-specific terminal behavior tests.
import std/unittest

when defined(windows):
  import std/[algorithm, monotimes, options, os, times, winlean]
  import canopy/internal/terminal/platform
  import canopy/runtime/backends/ansi
  import canopy/runtime/terminal/input

  type
    NativeKeyEvent {.importc: "KEY_EVENT_RECORD", header: "<windows.h>".} = object
      keyDown {.importc: "bKeyDown".}: WINBOOL
      repeatCount {.importc: "wRepeatCount".}: uint16
      virtualKeyCode {.importc: "wVirtualKeyCode".}: uint16
      virtualScanCode {.importc: "wVirtualScanCode".}: uint16
      unicodeChar {.importc: "uChar.UnicodeChar".}: uint16
      controlKeyState {.importc: "dwControlKeyState".}: uint32
    NativeFocusEvent {.importc: "FOCUS_EVENT_RECORD", header: "<windows.h>".} = object
      setFocus {.importc: "bSetFocus".}: WINBOOL
    NativeCoord {.importc: "COORD", header: "<windows.h>".} = object
      x {.importc: "X".}: int16
      y {.importc: "Y".}: int16
    NativeBufferSizeEvent {.importc: "WINDOW_BUFFER_SIZE_RECORD",
        header: "<windows.h>".} = object
      size {.importc: "dwSize".}: NativeCoord
    NativeInputRecord {.importc: "INPUT_RECORD", header: "<windows.h>".} = object
      eventType {.importc: "EventType".}: uint16
      keyEvent {.importc: "Event.KeyEvent".}: NativeKeyEvent
      focusEvent {.importc: "Event.FocusEvent".}: NativeFocusEvent
      bufferSizeEvent {.importc: "Event.WindowBufferSizeEvent".}: NativeBufferSizeEvent
    ConsoleFixture = object
      input, output: File
      allocated: bool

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
    KeyEventRecord = 0x0001'u16
    BufferSizeEventRecord = 0x0004'u16
    FocusEventRecord = 0x0010'u16
    LeftCtrlPressed = 0x0008'u32

  proc allocConsole(): WINBOOL
    {.stdcall, dynlib: "kernel32", importc: "AllocConsole".}
  proc freeConsole(): WINBOOL
    {.stdcall, dynlib: "kernel32", importc: "FreeConsole".}
  proc getOsHandle(fd: cint): Handle
    {.importc: "_get_osfhandle", header: "<io.h>".}
  proc getConsoleMode(handle: Handle, mode: ptr uint32): WINBOOL
    {.stdcall, dynlib: "kernel32", importc: "GetConsoleMode".}
  proc setConsoleMode(handle: Handle, mode: uint32): WINBOOL
    {.stdcall, dynlib: "kernel32", importc: "SetConsoleMode".}
  proc writeConsoleInput(handle: Handle, records: ptr NativeInputRecord,
                         count: uint32, written: ptr uint32): WINBOOL
    {.stdcall, dynlib: "kernel32", importc: "WriteConsoleInputW".}
  proc flushConsoleInputBuffer(handle: Handle): WINBOOL
    {.stdcall, dynlib: "kernel32", importc: "FlushConsoleInputBuffer".}
  proc getNumberOfConsoleInputEvents(handle: Handle, count: ptr uint32): WINBOOL
    {.stdcall, dynlib: "kernel32", importc: "GetNumberOfConsoleInputEvents".}

  proc osHandle(file: File): Handle =
    getOsHandle(cint(file.getFileHandle))

  proc mode(file: File): uint32 =
    if getConsoleMode(file.osHandle, addr result) == 0:
      raise newException(IOError, "GetConsoleMode failed: " & $getLastError())

  proc openConsole(): ConsoleFixture =
    if not open(result.input, "CONIN$", fmReadWriteExisting) or
        not open(result.output, "CONOUT$", fmReadWriteExisting):
      if result.input != nil: close(result.input)
      if result.output != nil: close(result.output)
      if allocConsole() == 0:
        raise newException(IOError, "AllocConsole failed: " & $getLastError())
      result.allocated = true
      if not open(result.input, "CONIN$", fmReadWriteExisting) or
          not open(result.output, "CONOUT$", fmReadWriteExisting):
        if result.input != nil: close(result.input)
        if result.output != nil: close(result.output)
        discard freeConsole()
        raise newException(IOError, "opening CONIN$/CONOUT$ failed")
    discard result.input.mode
    discard result.output.mode

  proc close(console: var ConsoleFixture) =
    if console.input != nil: close(console.input)
    if console.output != nil: close(console.output)
    if console.allocated: discard freeConsole()

  template withConsole(body: untyped) =
    block:
      var console {.inject.} = openConsole()
      try:
        body
      finally:
        console.close()

  func expectedRawInput(original: uint32): uint32 =
    (original and not (EnableProcessedInput or EnableLineInput or
      EnableEchoInput)) or EnableWindowInput or EnableVirtualTerminalInput

  func keyRecord(character: char, keyDown = true, virtualKey = uint16(0),
      controlKeys = 0'u32): NativeInputRecord =
    result.eventType = KeyEventRecord
    result.keyEvent.keyDown = WINBOOL(keyDown)
    result.keyEvent.repeatCount = 1
    result.keyEvent.virtualKeyCode = virtualKey
    result.keyEvent.unicodeChar = uint16(ord(character))
    result.keyEvent.controlKeyState = controlKeys

  func focusRecord(): NativeInputRecord =
    result.eventType = FocusEventRecord
    result.focusEvent.setFocus = 1

  func bufferSizeRecord(columns, rows: int16): NativeInputRecord =
    result.eventType = BufferSizeEventRecord
    result.bufferSizeEvent.size.x = columns
    result.bufferSizeEvent.size.y = rows

  proc inject(file: File, records: openArray[NativeInputRecord]) =
    var written: uint32
    require writeConsoleInput(file.osHandle, unsafeAddr records[0], uint32(records.len),
      addr written) != 0
    require written == uint32(records.len)

  proc queued(file: File): uint32 =
    require getNumberOfConsoleInputEvents(file.osHandle, addr result) != 0

  var wokeAt: MonoTime

  proc wakeLater(waker: Waker) {.thread.} =
    sleep(30)
    wokeAt = getMonoTime()
    waker.wake()

  suite "Windows console integration":
    test "the waker is an event object that wake signals and drain resets":
      var waker = initWaker()
      try:
        let handle = waker.wakeHandle
        check handle != 0
        check waitForSingleObject(handle, 0) == WAIT_TIMEOUT
        waker.wake(); waker.wake()
        check waitForSingleObject(handle, 0) == WAIT_OBJECT_0
        check waker.drain()
        check waitForSingleObject(handle, 0) == WAIT_TIMEOUT
        check not waker.drain()
      finally:
        waker.close()
      check not waker.isOpen and waker.wakeHandle == 0 and not waker.drain()
      check Waker().wakeHandle == 0

    test "a wake from another thread ends a blocking poll at once":
      withConsole:
        var waker = initWaker()
        var source = initInput(console.input, console.output, InputCapabilities(),
          rawMode = true)
        source.init()
        source.attach(waker)
        try:
          require flushConsoleInputBuffer(console.input.osHandle) != 0
          var delays: seq[int64]
          for _ in 0 ..< 5:
            var thread: Thread[Waker]
            createThread(thread, wakeLater, waker)
            let event = source.poll(-1)
            let returned = getMonoTime()
            joinThread(thread)
            check event.isSome and event.get.kind == EventKind.Wake
            delays.add (returned - wokeAt).inMilliseconds
          # The old waker was checked every 50 ms, a median delay near 25 ms.
          delays.sort()
          check delays[2] < 20
        finally:
          source.detach()
          source.restore()
          waker.close()

    test "records without a character neither block a poll nor end it early":
      withConsole:
        var source = initInput(console.input, console.output, InputCapabilities(),
          rawMode = true)
        source.init()
        try:
          require flushConsoleInputBuffer(console.input.osHandle) != 0
          # ReadFile would block on any of these, waiting for a character.
          console.input.inject([focusRecord(), keyRecord('a', keyDown = false,
            virtualKey = uint16(ord('A'))), keyRecord('\0', virtualKey = 0x10),
            keyRecord('\0', virtualKey = 0x11, controlKeys = LeftCtrlPressed)])
          let started = getMonoTime()
          check source.poll(100).isNone
          check getMonoTime() - started < initDuration(seconds = 2)
          check console.input.queued == 0
          console.input.inject([focusRecord(), bufferSizeRecord(80, 25)])
          check waitReadable(console.input, 500, Handle(0)) == WaitResult.Resized
          check console.input.queued == 0
          # The size did not change, so poll takes the record and reports nothing.
          console.input.inject([bufferSizeRecord(80, 25)])
          check source.poll(100).isNone
          check console.input.queued == 0
          console.input.inject([focusRecord(), keyRecord('x', virtualKey = uint16(ord('X')))])
          check waitReadable(console.input, 500, Handle(0)) == WaitResult.Ready
          check console.input.queued == 1
          let event = source.poll(500)
          check event.isSome and event.get.kind == EventKind.Key and event.get.key.text == "x"
        finally:
          source.restore()

    test "Ctrl+Space arrives although its record carries no character":
      withConsole:
        var source = initInput(console.input, console.output, InputCapabilities(),
          rawMode = true)
        source.init()
        try:
          require flushConsoleInputBuffer(console.input.osHandle) != 0
          console.input.inject([focusRecord(),
            keyRecord('\0', virtualKey = 0x20, controlKeys = LeftCtrlPressed),
            keyRecord('x', virtualKey = uint16(ord('X')))])
          let space = source.poll(500)
          check space.isSome and space.get.kind == EventKind.Key and
            space.get.key.code == KeyCode.Character and space.get.key.text == " " and
            space.get.key.modifiers == {KeyModifier.Control}
          let next = source.poll(500)
          check next.isSome and next.get.kind == EventKind.Key and next.get.key.text == "x"
          check source.poll(50).isNone
        finally:
          source.restore()

    test "mouse capture keeps a console's hidden edit modes on":
      withConsole:
        let original = console.input.mode
        const private = EnableExtendedFlags or EnableQuickEditMode or EnableInsertMode or
          EnableAutoPosition
        # A mode without any of these bits makes the console stop reporting them.
        require setConsoleMode(console.input.osHandle, original and not private) != 0
        try:
          let before = console.input.mode
          require (before and private) == 0
          withInput(source, initInput(console.input, console.output,
              InputCapabilities(mouseCapture: true), rawMode = true)):
            check (console.input.mode and private) ==
              (EnableExtendedFlags or EnableInsertMode or EnableAutoPosition)
          check console.input.mode == before
        finally:
          discard setConsoleMode(console.input.osHandle, original or EnableExtendedFlags)

    test "mouse capture turns quick-edit off and restores it":
      withConsole:
        let original = console.input.mode
        require setConsoleMode(console.input.osHandle,
          original or EnableQuickEditMode or EnableExtendedFlags) != 0
        try:
          let before = console.input.mode
          check (before and EnableQuickEditMode) != 0
          withInput(source, initInput(console.input, console.output,
              InputCapabilities(mouseCapture: true), rawMode = true)):
            check (console.input.mode and EnableQuickEditMode) == 0
            check (console.input.mode and EnableVirtualTerminalInput) != 0
          check console.input.mode == before
          # Without mouse capture quick-edit stays as it was.
          withInput(source, initInput(console.input, console.output, InputCapabilities(),
              rawMode = true)):
            check (console.input.mode and EnableQuickEditMode) != 0
          check console.input.mode == before
        finally:
          discard setConsoleMode(console.input.osHandle, original or EnableExtendedFlags)

    test "ANSI raw mode changes native modes and restores them exactly":
      withConsole:
        let originalInput = console.input.mode
        let originalOutput = console.output.mode
        var backend = initAnsiBackend(console.output, console.input,
          alternateScreen = false, rawMode = true)
        backend.init()
        try:
          check backend.initialized
          check console.input.mode == expectedRawInput(originalInput)
          check console.output.mode ==
            (originalOutput or EnableVirtualTerminalProcessing)
          let size = backend.size
          let window = backend.windowSize
          let cursor = backend.getCursorPosition
          check size.width > 0 and size.height > 0
          check window.columnsRows == size
          check window.pixels.width >= 0 and window.pixels.height >= 0
          check cursor.x >= 0 and cursor.y >= 0
        finally:
          backend.restore()
        check not backend.initialized
        check console.input.mode == originalInput
        check console.output.mode == originalOutput

    test "withInput restores native modes after an exception":
      withConsole:
        let originalInput = console.input.mode
        let originalOutput = console.output.mode
        expect ValueError:
          withInput(source, initInput(console.input, console.output,
              InputCapabilities(), rawMode = true)):
            check console.input.mode == expectedRawInput(originalInput)
            check console.output.mode ==
              (originalOutput or EnableVirtualTerminalProcessing)
            raise newException(ValueError, "test")
        check console.input.mode == originalInput
        check console.output.mode == originalOutput

    test "ANSI partial initialization rolls native modes back":
      withConsole:
        let originalInput = console.input.mode
        let originalOutput = console.output.mode
        var readOnlyOutput: File
        require open(readOnlyOutput, "CONOUT$", fmRead)
        try:
          var backend = initAnsiBackend(readOnlyOutput, console.input,
            alternateScreen = true, rawMode = true)
          expect IOError:
            backend.init()
          check not backend.initialized
          backend.restore()
        finally:
          close(readOnlyOutput)
        check console.input.mode == originalInput
        check console.output.mode == originalOutput

    test "input partial initialization rolls native modes back":
      withConsole:
        let originalInput = console.input.mode
        let originalOutput = console.output.mode
        var readOnlyOutput: File
        require open(readOnlyOutput, "CONOUT$", fmRead)
        try:
          var source = initInput(console.input, readOnlyOutput,
            InputCapabilities(focusEvents: true), rawMode = true)
          expect IOError:
            source.init()
          check not source.initialized
          source.restore()
        finally:
          close(readOnlyOutput)
        check console.input.mode == originalInput
        check console.output.mode == originalOutput

    test "fragmented input and an injected console key stay bounded":
      withConsole:
        let originalInput = console.input.mode
        let originalOutput = console.output.mode
        var source = initInput(console.input, console.output,
          InputCapabilities(), rawMode = true)
        source.init()
        try:
          let bytes = "\e[A界"
          source.feed(bytes[0 .. 1])
          check source.parser.nextEvent.isNone
          source.feed(bytes[2 .. 3])
          let up = source.parser.nextEvent
          check up.isSome and up.get.key.code == KeyCode.Up
          check source.parser.nextEvent.isNone
          source.feed(bytes[4 .. ^1])
          let wide = source.parser.nextEvent
          check wide.isSome and wide.get.key.text == "界"

          var record: NativeInputRecord
          record.eventType = KeyEventRecord
          record.keyEvent.keyDown = 1
          record.keyEvent.repeatCount = 1
          record.keyEvent.virtualKeyCode = uint16(ord('Q'))
          record.keyEvent.unicodeChar = uint16(ord('q'))
          var written: uint32
          require writeConsoleInput(console.input.osHandle, addr record, 1,
            addr written) != 0
          require written == 1
          var found = false
          for _ in 0 ..< 10:
            let event = source.poll(100)
            if event.isSome and event.get.kind == EventKind.Key and
                event.get.key.text == "q":
              found = true
              break
          check found
        finally:
          source.restore()
        check console.input.mode == originalInput
        check console.output.mode == originalOutput
else:
  suite "Windows console integration":
    test "not applicable":
      check true
