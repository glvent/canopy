## Input parser and poll loop tests.
import std/[monotimes, options, os, times, typedthreads, unittest]
when not defined(windows): import std/posix

import canopy/core/layout/geometry
import canopy/runtime/terminal/input

proc pop(parser: var InputParser): Event =
  let event = parser.nextEvent()
  check event.isSome
  event.get

suite "incremental terminal input":
  test "plain Unicode and control keys":
    var p = initInputParser(); p.feed("a界\x01\t\r\x7f")
    let a = p.pop; check a.key.code == KeyCode.Character and a.key.text == "a"
    let wide = p.pop; check wide.key.text == "界"
    let ctrl = p.pop; check ctrl.key.text == "a" and ctrl.key.modifiers == {KeyModifier.Control}
    check p.pop.key.code == KeyCode.Tab; check p.pop.key.code == KeyCode.Enter; check p.pop.key.code == KeyCode.Backspace

  test "fragmented UTF-8 waits and bytes that are not UTF-8 are eight-bit Alt keys":
    var p = initInputParser(); let bytes = "👩"; p.feed(bytes[0..0]); check p.nextEvent.isNone; check p.pendingBytes == 1
    p.feed(bytes[1..2]); check p.nextEvent.isNone; p.feed(bytes[3..3]); check p.pop.key.text == "👩"
    p.feed([0xF0'u8, 0x28'u8, 0x8C'u8, 0x28'u8]); 
    var key = p.pop.key; check key.text == "p" and key.modifiers == {KeyModifier.Alt} # 0xF0 is 0x80+'p'
    check p.pop.key.text == "("
    key = p.pop.key; check key.text == "l" and key.modifiers == {KeyModifier.Alt, KeyModifier.Control} # 0x8C is 0x80+^L
    check p.pop.key.text == "("

  test "escape ambiguity and Alt Unicode":
    var p = initInputParser(); p.feed("\e"); check p.nextEvent.isNone; p.finishEscape(); check p.pop.key.code == KeyCode.Escape
    let bytes = "\e界"; p.feed(bytes[0..1]); check p.nextEvent.isNone; p.feed(bytes[2..^1]); let alt = p.pop
    check alt.key.code == KeyCode.Character and alt.key.text == "界" and alt.key.modifiers == {KeyModifier.Alt}

  test "navigation modifiers and function keys":
    var p = initInputParser(); p.feed("\e[A\e[1;6D\e[3~\e[6~\eOP\e[24~\e[Z\e[25~\e[1;2S\e[57387u")
    check p.pop.key.code == KeyCode.Up
    let left = p.pop; check left.key.code == KeyCode.Left and left.key.modifiers == {KeyModifier.Shift, KeyModifier.Control}
    check p.pop.key.code == KeyCode.Delete; check p.pop.key.code == KeyCode.PageDown
    let f1 = p.pop; check f1.key.code == KeyCode.Function and f1.key.functionKey == 1
    let f12 = p.pop; check f12.key.functionKey == 12
    let backtab = p.pop; check backtab.key.code == KeyCode.BackTab and KeyModifier.Shift in backtab.key.modifiers
    check p.pop.key.functionKey == 13
    let shiftedF4 = p.pop; check shiftedF4.key.functionKey == 4 and shiftedF4.key.modifiers == {KeyModifier.Shift}
    check p.pop.key.functionKey == 24

  test "bracketed paste is one event across fragments":
    var p = initInputParser(); p.feed("\e[20"); check p.nextEvent.isNone; p.feed("0~hello\n\e["); check p.nextEvent.isNone
    p.feed("201~x"); let paste = p.pop; check paste.kind == EventKind.Paste and paste.text == "hello\n"; check p.pop.key.text == "x"

  test "SGR mouse supports buttons motion wheels and modifiers":
    var p = initInputParser(); p.feed("\e[<0;11;6M\e[<0;11;6m\e[<52;3;4M\e[<35;8;9M\e[<64;2;2M\e[<67;2;2M\e[<128;1;1M")
    let down = p.pop; check down.mouse.kind == MouseEventKind.Down and down.mouse.button == some(MouseButton.Left) and down.mouse.column == 10 and down.mouse.row == 5
    check p.pop.mouse.kind == MouseEventKind.Up
    let drag = p.pop; check drag.mouse.kind == MouseEventKind.Drag and drag.mouse.button == some(MouseButton.Left) and drag.mouse.modifiers == {KeyModifier.Shift, KeyModifier.Control}
    let moved = p.pop; check moved.mouse.kind == MouseEventKind.Moved and moved.mouse.button.isNone
    check p.pop.mouse.kind == MouseEventKind.ScrollUp; check p.pop.mouse.kind == MouseEventKind.ScrollRight
    check p.pop.mouse.button == some(MouseButton.Other)

  test "legacy mouse protocol":
    var p = initInputParser(); p.feed("\e[M" & $char(32) & $char(38) & $char(36))
    let event = p.pop; check event.kind == EventKind.Mouse and event.mouse.kind == MouseEventKind.Down
    check event.mouse.button == some(MouseButton.Left) and event.mouse.column == 5 and event.mouse.row == 3

  test "focus enhanced keyboard and modifyOtherKeys":
    var p = initInputParser(); p.feed("\e[I\e[O\e[97;5:2u\e[57352;1:3u\e[27;3;120~")
    check p.pop.kind == EventKind.FocusGained; check p.pop.kind == EventKind.FocusLost
    let repeated = p.pop; check repeated.key.text == "a" and repeated.key.kind == KeyEventKind.Repeat and repeated.key.modifiers == {KeyModifier.Control}
    let released = p.pop; check released.key.code == KeyCode.Up and released.key.kind == KeyEventKind.Release
    let modified = p.pop; check modified.key.text == "x" and modified.key.modifiers == {KeyModifier.Alt}

  test "resize injection and unsupported sequences remain distinguishable":
    var p = initInputParser(); p.pushResize(120, 40); let resize = p.pop
    check resize.kind == EventKind.Resize and resize.width == 120 and resize.height == 40
    p.feed("\e[9999h"); let unknown = p.pop; check unknown.kind == EventKind.Unsupported and unknown.raw == "\e[9999h"

  test "private CSI replies go to the reply queue, never to events":
    var p = initInputParser(); p.feed("a\e[?62;22c\e[>1;10;0cb\e[?2026;2$y\e[?1u")
    check p.pop.key.text == "a"; check p.pop.key.text == "b"; check p.nextEvent.isNone
    check p.hasReplies
    check p.nextReply == some("\e[?62;22c")
    check p.takeReplies == @["\e[>1;10;0c", "\e[?2026;2$y", "\e[?1u"]
    check not p.hasReplies and p.nextReply.isNone

  test "DCS, APC and OSC strings are replies only while awaited":
    var p = initInputParser(); p.feed("\eP")
    let altP = p.pop; check altP.key.text == "P" and altP.key.modifiers == {KeyModifier.Alt}
    p.feed("\e_\e]"); check p.pop.key.text == "_"; check p.pop.key.text == "]"; check not p.hasReplies
    p.awaitReplies(true); check p.awaitingReplies
    p.feed("\eP>|kitty(0.35)\e\\x\e_Gi=31;OK\e\\\e]11;rgb:1e1e/1e1e/2e2e\a\e]11;rgb:0/0/0\e[A")
    check p.pop.key.text == "x"; check p.pop.key.code == KeyCode.Up
    check p.takeReplies == @["\eP>|kitty(0.35)\e\\", "\e_Gi=31;OK\e\\",
      "\e]11;rgb:1e1e/1e1e/2e2e\a", "\e]11;rgb:0/0/0"]
    # A string cut by the end of the wait is decoded as the keys its bytes spell.
    p.feed("\eP>|ab"); check p.nextEvent.isNone and not p.hasReplies
    p.awaitReplies(false)
    check p.pop.key.text == "P"; check p.pop.key.text == ">"; check p.pop.key.text == "|"
    check p.pop.key.text == "a"; check p.pop.key.text == "b"; check p.nextEvent.isNone

  test "the reply queue keeps only the newest replies":
    var p = initInputParser()
    for i in 0..<70: p.feed("\e[?" & $i & "u")
    let replies = p.takeReplies
    check replies.len == 64 and replies[0] == "\e[?6u" and replies[^1] == "\e[?69u"

  test "legacy key sequences carry the event type as a sub-parameter":
    var p = initInputParser(); p.feed("\e[1;1:3A\e[1;5:2C\e[3;1:3~\e[1;2:3P\e[27;5:3;97~\e[1;1:1B")
    let up = p.pop; check up.key.code == KeyCode.Up and up.key.kind == KeyEventKind.Release and up.key.modifiers == {}
    let right = p.pop; check right.key.code == KeyCode.Right and right.key.kind == KeyEventKind.Repeat and right.key.modifiers == {KeyModifier.Control}
    let delete = p.pop; check delete.key.code == KeyCode.Delete and delete.key.kind == KeyEventKind.Release
    let f1 = p.pop; check f1.key.functionKey == 1 and f1.key.kind == KeyEventKind.Release and f1.key.modifiers == {KeyModifier.Shift}
    let ctrlA = p.pop; check ctrlA.key.text == "a" and ctrlA.key.kind == KeyEventKind.Release and ctrlA.key.modifiers == {KeyModifier.Control}
    let down = p.pop; check down.key.code == KeyCode.Down and down.key.kind == KeyEventKind.Press

  test "EOF resolves incomplete sequences without losing their bytes":
    var p = initInputParser(); p.feed("\e[12"); p.finish()
    let sequence = p.pop; check sequence.kind == EventKind.Unsupported and sequence.raw == "\e[12"
    p.feed([0xF0'u8, 0x9F'u8]); p.finish(); check p.pop.key.text == "�"

suite "event helpers":
  test "presses, clicks and the wheel":
    var p = initInputParser()
    p.feed("a\e[97;1:3u\e[<0;5;3M\e[<2;5;3M\e[<0;5;3m\e[<64;2;2M\e[<65;2;2M\e[<65;30;2M")
    check p.pop.isPress
    let release = p.pop
    check release.kind == EventKind.Key and not release.isPress
    let left = p.pop
    check left.clickPosition == some(initPosition(4, 2))
    check left.mousePosition == initPosition(4, 2)
    let right = p.pop
    check right.clickPosition.isNone and right.clickPosition(MouseButton.Right) == some(initPosition(4, 2))
    check p.pop.clickPosition.isNone
    let area = initRect(0, 0, 10, 5)
    check p.pop.wheel(area) == -1
    check p.pop.wheel(area) == 1
    check p.pop.wheel(area) == 0
    check resizeEvent(3, 3).wheel(area) == 0 and not resizeEvent(3, 3).isPress

suite "input lifecycle":
  test "capability setup and cleanup are paired and idempotent":
    let path = getTempDir()/"canopy-input-test.tmp"; var file: File
    check open(file, path, fmReadWrite)
    defer: removeFile(path)
    defer: close(file)
    let caps = InputCapabilities(focusEvents: true, bracketedPaste: true, mouseCapture: true, enhancedKeyboard: true)
    var source = initInput(file, file, caps, false)
    source.init(); source.init(); source.restore(); source.restore()
    file.setFilePos(0)
    check file.readAll() == "\e[?1004h\e[?2004h\e[?1003h\e[?1006h\e[>1u\e[<u\e[?1006l\e[?1003l\e[?2004l\e[?1004l"

  test "key events push Kitty flags 1 and 2 and pop them on restore":
    let path = getTempDir()/"canopy-input-key-events.tmp"; var file: File
    check open(file, path, fmReadWrite)
    defer: removeFile(path)
    defer: close(file)
    var source = initInput(file, file, InputCapabilities(keyEvents: true, enhancedKeyboard: true), false)
    source.init(); source.restore()
    file.setFilePos(0)
    check file.readAll() == "\e[>3u\e[<u"

  test "failed initialization is safe to restore":
    let path = getTempDir()/"canopy-input-read-only.tmp"; var file: File
    writeFile(path, "")
    check open(file, path, fmRead)
    defer: removeFile(path)
    defer: close(file)
    var source = initInput(file, file, defaultInputCapabilities(), false)
    expect IOError: source.init()
    check not source.initialized
    source.restore()

  test "withInput restores capabilities after an exception":
    let path = getTempDir()/"canopy-input-scope.tmp"; var file: File
    check open(file, path, fmReadWrite)
    defer: removeFile(path)
    defer: close(file)
    expect ValueError:
      withInput(source, initInput(file, file, defaultInputCapabilities(), false)):
        raise newException(ValueError, "test")
    file.setFilePos(0)
    check file.readAll() == "\e[?1004h\e[?2004h\e[?2004l\e[?1004l"

when not defined(windows):
  proc pipeInput(): (File, File) =
    var fds: array[2, cint]
    doAssert pipe(fds) == 0
    var reader, writer: File
    doAssert open(reader, FileHandle(fds[0]), fmRead)
    doAssert open(writer, FileHandle(fds[1]), fmWrite)
    (reader, writer)

  proc wakeLater(waker: Waker) {.thread.} =
    sleep(30); waker.wake()

  suite "waker":
    test "a wake ends a poll after decoded events and coalesces":
      let (reader, writer) = pipeInput()
      defer: close(reader); close(writer)
      var waker = initWaker()
      defer: waker.close()
      var source = initInput(reader, writer, defaultInputCapabilities(), false)
      check source.poll(0).get.kind == EventKind.Resize # the first size report
      check source.poll(0).isNone
      source.attach(waker)
      source.feed("ab"); waker.wake(); waker.wake()
      check source.poll(0).get.key.text == "a"
      check source.poll(0).get.key.text == "b"
      check source.poll(0).get.kind == EventKind.Wake
      check source.poll(0).isNone

    test "a wake from another thread interrupts a blocking poll":
      let (reader, writer) = pipeInput()
      defer: close(reader); close(writer)
      var waker = initWaker()
      defer: waker.close()
      var source = initInput(reader, writer, defaultInputCapabilities(), false)
      discard source.poll(0) # the first size report
      source.attach(waker)
      var thread: Thread[Waker]
      createThread(thread, wakeLater, waker)
      let started = getMonoTime()
      let event = source.poll(-1)
      joinThread(thread)
      check event.isSome and event.get.kind == EventKind.Wake
      check getMonoTime() - started < initDuration(seconds = 2)

    test "a detached or closed waker never fires":
      let (reader, writer) = pipeInput()
      defer: close(reader); close(writer)
      var waker = initWaker()
      var source = initInput(reader, writer, defaultInputCapabilities(), false)
      discard source.poll(0) # the first size report
      source.attach(waker); source.detach()
      waker.wake()
      check source.poll(0).isNone
      check waker.drain()
      waker.close(); waker.wake()
      check not waker.isOpen and not waker.drain() and waker.wakeFd == -1
      check not Waker().isOpen

suite "fed input":
  test "a fed input writes its modes to the sink and never waits":
    let written = new string
    var source = initInput(bufferSink(written), initSize(40, 10),
      InputCapabilities(bracketedPaste: true, focusEvents: true))
    check source.isFed
    source.init()
    check written[] == "\e[?1004h\e[?2004h"
    let started = getMonoTime()
    check source.poll(-1).isNone
    check source.poll(500).isNone
    check (getMonoTime()-started).inMilliseconds < 200
    check not source.receive(500)
    source.feed("a\e[A")
    check source.poll(-1).get.key.text == "a"
    check source.poll(-1).get.key.code == KeyCode.Up
    check source.poll(0).isNone
    written[].setLen(0)
    source.write("\e[c")
    check written[] == "\e[c"
    written[].setLen(0)
    source.restore()
    check written[] == "\e[?2004l\e[?1004l"

  test "resize reports the new size once":
    let written = new string
    var source = initInput(bufferSink(written), initSize(40, 10), InputCapabilities())
    source.init()
    check source.poll(0).isNone
    source.resize(initSize(50, 12))
    let event = source.poll(0)
    check event.isSome and event.get.kind == EventKind.Resize
    check (event.get.width, event.get.height) == (50, 12)
    check source.poll(0).isNone
    source.resize(initSize(50, 12))
    check source.poll(0).isNone
    source.restore()

  test "a lone Escape resolves after the short timeout":
    let written = new string
    var source = initInput(bufferSink(written), initSize(4, 2), InputCapabilities())
    source.feed("\e")
    check source.poll(0).isNone
    sleep(EscapeTimeoutMs + 15)
    let event = source.poll(0)
    check event.isSome and event.get.key.code == KeyCode.Escape

  test "an unfinished string waits for the long timeout and becomes Alt with its key":
    let written = new string
    var source = initInput(bufferSink(written), initSize(4, 2), InputCapabilities())
    # With no reply awaited the same bytes are Alt+] at once.
    source.feed("\e]")
    check source.poll(0).get.key.modifiers == {KeyModifier.Alt}
    source.parser.awaitReplies(true)
    source.feed("\e]")
    check source.poll(0).isNone
    sleep(EscapeTimeoutMs + 15)
    check source.poll(0).isNone
    sleep(SequenceTimeoutMs)
    let event = source.poll(0)
    check event.isSome and event.get.key.text == "]"
    check event.get.key.modifiers == {KeyModifier.Alt}
    check source.poll(0).isNone

  test "bytes that arrive restart the long timeout":
    let written = new string
    var source = initInput(bufferSink(written), initSize(4, 2), InputCapabilities())
    source.parser.awaitReplies(true)
    # Each gap stays well inside one timeout and together they pass it. A runner that sleeps far
    # past what was asked makes the test meaningless, so it is skipped rather than failed.
    let gap = SequenceTimeoutMs * 3 div 5
    source.feed("\e]11;rgb:00")
    check source.poll(0).isNone
    var fed = getMonoTime()
    sleep(gap)
    source.feed("00/0000/0000")
    var inTime = (getMonoTime() - fed).inMilliseconds < SequenceTimeoutMs - 20
    if inTime: check source.poll(0).isNone
    fed = getMonoTime()
    sleep(gap)
    inTime = inTime and (getMonoTime() - fed).inMilliseconds < SequenceTimeoutMs - 20
    if not inTime:
      skip()
    else:
      check source.poll(0).isNone
      source.feed("\a")
      check source.poll(0).isNone
      check source.takeReplies() == @["\e]11;rgb:0000/0000/0000\a"]

  test "wakeOnReply turns a decoded reply into a wake":
    let written = new string
    var source = initInput(bufferSink(written), initSize(4, 2), InputCapabilities())
    source.feed("\e[?62;4c")
    check source.poll(0).isNone
    source.wakeOnReply = true
    check source.poll(0).get.kind == EventKind.Wake
    check source.takeReplies() == @["\e[?62;4c"]
    check source.poll(0).isNone

when not defined(windows):
  suite "lifecycle signals":
    test "caught signals wake the poll and are taken once":
      let (reader, writer) = pipeInput()
      defer: close(reader); close(writer)
      var source = initInput(reader, writer, InputCapabilities())
      check source.enableLifecycleSignals()
      defer: source.disableLifecycleSignals()
      # The first poll reports the size, as for any input that was not initialized.
      while source.poll(0).isSome: discard
      discard kill(getpid(), SIGHUP)
      discard kill(getpid(), SIGTSTP)
      let started = getMonoTime()
      let event = source.poll(2000)
      check event.isSome and event.get.kind == EventKind.Wake
      check (getMonoTime()-started).inMilliseconds < 1000
      check source.takeSignals() == {LifecycleSignal.Hangup, LifecycleSignal.Suspend}
      check source.takeSignals() == {}
      check source.poll(0).isNone

    test "restore gives the signals back to their default handlers":
      let (reader, writer) = pipeInput()
      defer: close(reader); close(writer)
      var source = initInput(reader, writer, InputCapabilities())
      check source.enableLifecycleSignals()
      check source.lifecycleSignalsEnabled
      source.restore()
      check not source.lifecycleSignalsEnabled
      var current, probe: Sigaction
      probe.sa_handler = SIG_DFL
      check sigaction(SIGTERM, probe, current) == 0
      check current.sa_handler == SIG_DFL
