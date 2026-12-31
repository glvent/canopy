## Terminal capability queries and reply decoding.
import std/[options, unittest]
when not defined(windows): import std/posix

import canopy/core/styling/style
import canopy/runtime/terminal/[input, capabilities]

suite "terminal capabilities":
  test "the environment gives color depth and nothing it cannot prove":
    let caps = fromEnvironment(proc(name: string): string =
      if name == "COLORTERM": "truecolor" else: "")
    check caps.colorDepth == ColorDepth.TrueColor and not caps.complete
    check not caps.synchronizedOutput and caps.kittyKeyboard.isNone and not caps.kittyGraphics
    check caps.version == "" and caps.background.isNone

  test "queries are written in a fixed order with DA1 last":
    check querySequence({}) == "\e[c"
    check querySequence(AllCapabilityQueries) == "\e[?2026$p\e[?u" &
      "\e_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\e\\\e[>0q\e]11;?\e\\" &
      "\e[?1004$p\e[?1016$p\e[?2004$p\e[?2027$p\e[?2031$p" &
      "\eP+q4d73\e\\\eP+q524742\e\\\eP+q5463\e\\\e[6n\e[?2;1;0S" &
      "\e]99;i=canopy-notifications:p=?;\e\\\e]1337;Capabilities\e\\\e]7501;?\e\\\e[c"
    check querySequence({CapabilityQuery.Version}) == "\e[>0q\e[c"

  test "replies set the matching capability":
    var caps: TerminalCapabilities
    check not caps.applyReply("\e[?2026;2$y"); check caps.synchronizedOutput
    check not caps.applyReply("\e[?2026;0$y"); check not caps.synchronizedOutput
    check not caps.applyReply("\e[?2026;3$y"); check caps.synchronizedOutput
    check not caps.applyReply("\e[?5u"); check caps.kittyKeyboard == some(5)
    check not caps.applyReply("\e_Gi=31;OK\e\\"); check caps.kittyGraphics
    check not caps.applyReply("\e_Gi=31;ENOTSUPPORTED:no\e\\"); check not caps.kittyGraphics
    check not caps.applyReply("\eP>|kitty(0.35.2)\e\\"); check caps.version == "kitty(0.35.2)"
    check not caps.applyReply("\e]11;rgb:1e1e/1e1e/2e2e\e\\")
    check caps.background == some(rgbColor(30, 30, 46))
    check not caps.applyReply("\e]11;rgb:f/80/000\a")
    check caps.background == some(rgbColor(255, 128, 0))
    check not caps.applyReply("\e]11;rgb:zz/0/0\a"); check caps.background == some(rgbColor(255, 128, 0))
    check not caps.applyReply("\e[?1;2$y")
    check caps.applyReply("\e[?62;22;52c")

  when not defined(windows):
    proc pipePair(): (File, File) =
      var fds: array[2, cint]
      doAssert pipe(fds) == 0
      var reader, writer: File
      doAssert open(reader, FileHandle(fds[0]), fmRead)
      doAssert open(writer, FileHandle(fds[1]), fmWrite)
      (reader, writer)

    test "a query reads replies until DA1 and keeps keys typed meanwhile":
      let (terminalIn, keys) = pipePair()
      let (written, terminalOut) = pipePair()
      defer: close(terminalIn); close(keys); close(written); close(terminalOut)
      var source = initInput(terminalIn, terminalOut, defaultInputCapabilities(), false)
      discard source.poll(0) # the first size report
      keys.write("x\e[?2026;2$y\e[?0u\eP>|demo 1.0\e\\y\e]11;rgb:0000/8080/ffff\e\\\e[?62c\e[?1u")
      keys.flushFile()
      let caps = source.queryCapabilities(timeoutMs = 2000)
      check caps.complete and caps.synchronizedOutput and caps.kittyKeyboard == some(0)
      check caps.version == "demo 1.0" and caps.background == some(rgbColor(0, 128, 255))
      check not caps.kittyGraphics and not source.parser.awaitingReplies
      check source.poll(0).get.key.text == "x"
      check source.poll(0).get.key.text == "y"
      # A reply that came after DA1 stays in the queue rather than becoming an event.
      check source.parser.takeReplies == @["\e[?1u"]
      var sent = newString(querySequence(AllCapabilityQueries).len)
      check written.readBuffer(addr sent[0], sent.len) == sent.len
      check sent == querySequence(AllCapabilityQueries)

    test "a silent terminal times out without completing":
      let (terminalIn, keys) = pipePair()
      let (written, terminalOut) = pipePair()
      defer: close(terminalIn); close(keys); close(written); close(terminalOut)
      var source = initInput(terminalIn, terminalOut, defaultInputCapabilities(), false)
      keys.write("\eP>|cut"); keys.flushFile()
      let caps = source.queryCapabilities({CapabilityQuery.Version}, timeoutMs = 30)
      check not caps.complete and caps.version == ""
      # The unfinished string decodes as the keys its bytes spell once the wait ends.
      let altP = source.poll(0).get
      check altP.key.text == "P" and altP.key.modifiers == {KeyModifier.Alt}
      check source.poll(0).get.key.text == ">"
