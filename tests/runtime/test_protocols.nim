import std/[json, options, os, strutils, unittest]
import canopy
import canopy/core/util/sha256
import canopy/runtime/terminal/[state, input]
import canopy/ui/app
import ../support/[opentui_support, paths]

suite "terminal protocols":
  test "SHA-256 NIST vectors and OSC 7577 rev 0.6":
    check sha256Hex("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    check sha256Hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    check sha256Hex(repeat('a', 1_000_000)) ==
      "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"
    var report = ProgramResume(pid: 74877, time: 1795543200, clear: true)
    check programResumeSequence(report, "dummy-token-replace-me") ==
      "\e]7577;pid=74877:time=1795543200:clear=1:mac=c30603369f98fef581a4098be889175b0c74f0641e49f8b25f4326cb38f97c93\e\\"
    report.clear = false
    for argv in [@["-x"], @["foo/bar"], @["x", "\a"], @["x", repeat("x", 1500)], newSeq[string](65)]:
      report.argv = argv
      expect ValueError: discard programResumeSequence(report, "token")

  test "commands validate before writing and restore modes":
    let bytes = new string
    withTerminal(t, initAnsiBackend(bufferSink(bytes), initSize(8, 4))):
      bytes[].setLen(0)
      t.setThemeUpdates(true)
      t.setPointer(PointerShape.Text)
      t.reportStatus(ProgramStatus(state: ProgramState.Working, id: "us-east",
        progress: some(40), title: "US East", message: "Pushing image"))
      let before = bytes[]
      check before == "\e[?2031h\e]22;text\e\\\e]7501;state=working:id=us-east:progress=40:title=VVMgRWFzdA==:msg=UHVzaGluZyBpbWFnZQ==\e\\"
      for bad in [ProgramStatus(id: "x//y"), ProgramStatus(progress: some(1)),
          ProgramStatus(title: repeat('t', 193)), ProgramStatus(message: "\e")]:
        expect ValueError: t.reportStatus(bad)
      check bytes[] == before
    check "\e[?2031l\e]22;default\e\\" in bytes[]

  test "notification fields and multiplexer framing":
    check notificationSequence(NotificationProtocol.Osc777, "Bo;dy\n", "Ti;tle") ==
      "\e]777;notify;Ti tle;Bo dy \e\\"
    check notificationSequence(NotificationProtocol.Osc9, "4;5\u009c") == "\e]9; 4;5 \e\\"
    check notificationSequence(NotificationProtocol.Osc99, "Body", "Title") ==
      "\e]99;i=canopy-1:p=title:e=1:d=0;VGl0bGU=\e\\\e]99;i=canopy-1:p=body:e=1:d=1;Qm9keQ==\e\\"
    expect ValueError: discard notificationSequence(NotificationProtocol.Osc9, "\xff")
    check passthrough("\e]9;x\e\\", Passthrough.Tmux) == "\ePtmux;\e\e]9;x\e\e\\\e\\"
    check passthrough(repeat('a',253), Passthrough.Screen) ==
      "\eP" & repeat('a',252) & "\e\\\ePa\e\\"
    withTerminal(t, initTestBackend(5,5)):
      t.notify(NotificationProtocol.Osc9, "ok")
      check t.backend.written == "\e]9;ok\e\\"

  test "a theme report refreshes both colors and preserves keyboard input":
    let bytes = new string
    var source = initInput(bufferSink(bytes), initSize(8, 4))
    source.init()
    defer: source.restore()
    withTerminal(t, initTestBackend(8, 4)):
      var app = initApp(t, source)
      bytes[].setLen(0)
      source.feed("\e[?997;2n")
      discard app.next(0)
      check bytes[] == "\e]10;?\e\\\e]11;?\e\\\e[c"
      source.feed("\e]12;#010203\a\e]11;#ffffff\a\e[?62cx")
      check app.next(0).get.key.text == "x"
      check app.terminalState.cursorColor == some([1'u8,2,3])
      check not app.querying

  test "extended queries and capability precedence":
    var caps: TerminalCapabilities
    for reply in ["\e[1;2R", "\e[?2;0;320;240S", "\eP1+r4D73=22\e\\",
        "\eP1+r5463\e\\", "\e[?2004;2$y", "\e[?2027;1$y"]:
      discard caps.applyReply(reply)
    check caps.cursor == some(initPosition(1,0))
    check caps.sixelSize == some(initSize(320,240))
    check caps.osc52 and caps.trueColor and caps.bracketedPaste and caps.unicodeMode
    discard caps.applyReply("\e]1337;Capabilities=T2NoH\a")
    discard caps.applyReply("\eP>|ghostty 1.0\e\\")
    check caps.notification == NotificationProtocol.Osc9
    discard caps.applyReply("\e]99;i=canopy-notifications:p=?;p=title\a")
    check caps.notification == NotificationProtocol.Osc99

  test "OpenTUI reply streams and shared mode, status and notification flags":
    let rows = parseFile(FixturesDir/"opentui"/"terminal_replies.json")["cases"]
    check rows.len == 209
    var assertions = 0
    for row in rows:
      checkpoint row["name"].getStr
      let env = row["input"]["context"]{"env"}
      var caps = fromEnvironment(proc(key: string): string =
        if not env.isNil: result = env{key.replace("CANOPY_", "OPENTUI_")}.getStr)
      let context = row["input"]["context"]
      if context{"screen"}.getStr != "main": discard caps.widthProbeSequence()
      let initial = caps
      var parser = initInputParser()
      parser.awaitReplies(true)
      if context{"keys"}.getStr != "host": parser.expectCursorReport()
      for chunk in row["input"]["reads"]: parser.feed(unhex(chunk.getStr))
      for reply in parser.takeReplies: discard caps.applyReply(reply)
      for item in row["expected"]:
        let flag = item.getStr
        if '=' in flag:
          let parts = flag.split('=',1)
          let actual = case parts[0]
            of "width": $caps.widthMethod
            of "name": caps.terminalName
            of "version": caps.terminalVersion
            of "multiplexer": caps.multiplexer
            of "osc52": (if caps.osc52Confirmed: "supported" else: "unknown")
            else: raise newException(ValueError,flag)
          check actual == parts[1]
          inc assertions
          continue
        if flag == "unchanged":
          # Canopy records OSC 11 separately even when capability flags are unchanged.
          var comparison = caps
          comparison.background = initial.background
          check comparison == initial
          inc assertions
          continue
        let actual = case flag[1..^1]
          of "explicit_width": caps.explicitWidth
          of "scaled_text": caps.scaledText
          of "osc52": caps.osc52
          of "rgb": caps.trueColor
          of "ansi256": caps.colorDepth in {ColorDepth.TrueColor,ColorDepth.Ansi256}
          of "sixel": caps.sixel
          of "kitty_graphics": caps.kittyGraphics
          of "kitty_keyboard": caps.kittyKeyboard.isSome
          of "xtversion": caps.version.len > 0
          of "hyperlinks": caps.hyperlinks
          of "explicit_cursor_positioning": caps.explicitCursorPositioning
          of "sync": caps.synchronizedOutput
          of "focus_tracking": caps.focusTracking
          of "sgr_pixels": caps.sgrPixels
          of "color_scheme_updates": caps.themeUpdates
          of "notifications": caps.notification != NotificationProtocol.Disabled
          of "program_status": caps.programStatus
          else: raise newException(ValueError,flag)
        inc assertions
        checkpoint flag
        check actual == (flag[0] == '+')
    check assertions == 366
