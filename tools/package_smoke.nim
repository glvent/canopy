## Compile against an installed package with repository config disabled.
import std/strutils
import canopy
import canopy/runtime/terminal/input
import canopy/ui/animation/index as animation
import canopy/ui/controls/index as controls
import canopy/runtime/terminal/[capabilities, graphics]
import canopy/ui/app
import canopy/runtime/terminal/scripted
import canopy/ui/interaction/clipboard
static: doAssert declared(ClipboardDestination)
import canopy/ui/interaction/selection
static: doAssert declared(Selection)
import canopy/runtime/terminal/capture
doAssert plainRows("ok\n") == @["ok"]
import canopy/ui/widgets/image
import canopy/ui/timers
import canopy/runtime/terminal/state
import canopy/ui/widgets/markdown
static: doAssert declared(Markdown)
import canopy/ui/widgets/code
static: doAssert declared(Code)
import canopy/ui/widgets/gutter
static: doAssert declared(LineNumbers)
import canopy/ext/treesitter/treesitter
static: doAssert declared(TreeGrammar)
import canopy/ui/widgets/diff
static: doAssert declared(Diff)
import canopy/ui/widgets/texttable
static: doAssert declared(TextTable)
import canopy/core/layout/flex
static: doAssert declared(FlexTree)
import canopy/ui/interaction/layers
static: doAssert declared(Layers)
import canopy/ui/widgets/qrcode
static: doAssert declared(QrCode)
import canopy/ui/widgets/bigtext
static: doAssert declared(BigText)
import canopy/ui/controls/slider
static: doAssert declared(Slider)
import canopy/ui/controls/tabselect
static: doAssert declared(TabSelect)
import canopy/ui/effects/index
static: doAssert declared(EffectKind)
import canopy/ext/smoke/smoke
import canopy/runtime/backends/recording
doAssert displayWidth("👩‍🔬界") == 4
doAssert colorFromU32(0x123456'u32) == rgbColor(18, 52, 86)
var parser = initInputParser()
parser.feed("q")
doAssert parser.nextEvent().get.key.text == "q"
let animator = initAnimator()
let tween = initTween(0, 10, initDuration(milliseconds = 100))
let now = getMonoTime()
animator.play(tween)
discard animator.advance(now)
discard animator.advance(now+initDuration(milliseconds = 50))
doAssert tween.value == 5
withTerminal(terminal, initTestBackend(20, 3)):
  let frame = terminal.draw(proc(frame: var Frame) =
    frame.renderWidget(initParagraph("Installed package").withBlock(borderedBlock()), frame.area))
  doAssert frame.buffer[0, 0].symbol == "┌"
var fm = initFocusManager()
var name = initTextInputState(controlId("name"))
fm.focus(name.id)
withTerminal(terminal, initTestBackend(20, 1)):
  discard terminal.drawInteractive(fm, frame):
    frame.renderControl(fm, initTextInput(), frame.area, name)
  discard name.handle(fm.route(input.Event(kind: input.EventKind.Paste, text: "Zoë 界")))
  discard terminal.drawInteractive(fm, frame):
    frame.renderControl(fm, initTextInput(), frame.area, name)
  doAssert terminal.backend.buffer[2, 0].symbol == "ë"
doAssert name.text == "Zoë 界"

# 0.2.0 modules: wrapping, scrolling, pills, theme colors, spinners and timeouts.
doAssert wrappedHeight(initLine("one two three"), 7) == 2
var scroll = initScrollState(follow = true)
scroll.setExtent(10, 4)
doAssert scroll.offset == 6 and scroll.atEnd
scroll.reveal(1, 1)
doAssert scroll.offset == 1
# Render seams: alpha, blit, off-screen frames, measure, frame hooks and horizontal scrolling.
block:
  var surface = initOffscreen(4, 1)
  surface.buffer.setString(0, 0, "abcd", initStyle())
  var terminal = initTerminal(initTestBackend(6, 1))
  let hook = terminal.addFrameHook(onEnd = proc(frame: var Frame): bool =
    frame.buffer[].setStyle(frame.area, initStyle().withBg(rgbColor(255, 0, 0), 128))
    false)
  discard terminal.draw(proc(frame: var Frame) = frame.blit(surface, initPosition(1, 0)))
  doAssert terminal.backend.buffer.rowText(0) == " abcd "
  doAssert terminal.backend.buffer[1, 0].bg == rgbColor(128, 0, 0)
  doAssert terminal.removeFrameHook(hook)
  doAssert measureHeight(initParagraph("a\nb"), 10) == 2
  doAssert parseColorAlpha("#0f08").alpha == 136
  scroll.setExtentX(10, 4)
  scroll.scrollByX(3)
  doAssert scroll.xOffset == 3
doAssert keyHints([(key: "q", action: "quit")], initStyle().bold(), initStyle()).len > 0
doAssert defaultThemeColors().accent == color(ColorKind.Cyan)
doAssert BrailleSpinner.frame(initDuration(milliseconds = 85)) == "⠙"
doAssert BrailleSpinner.frame(initDuration(milliseconds = 85), reducedMotion = true) == "●"
doAssert earliest([-1, 30, 10]) == 10

# Event helpers, the waker, capability replies and Kitty graphics strings.
doAssert keyEvent(KeyCode.Enter).isPress
doAssert wakeEvent().kind == input.EventKind.Wake
var waker = initWaker()
waker.wake()
doAssert waker.drain() and not waker.drain()
waker.close()
var caps = fromEnvironment(proc(name: string): string = "")
doAssert not caps.applyReply("\e[?2026;2$y") and caps.synchronizedOutput
doAssert querySequence({}) == "\e[c"
doAssert deleteImage(7) == "\e_Ga=d,d=I,q=2,i=7\e\\"

# Underline styles, links and the backend's terminal writes.
withTerminal(terminal, initTestBackend(4, 1)):
  terminal.setTitle("smoke")
  terminal.write("raw")
  let linked = initStyle().underlined().withUnderlineStyle(UnderlineStyle.Curly)
    .withLink("https://example.com")
  discard terminal.draw(proc(frame: var Frame) =
    frame.renderWidget(initParagraph(initText([initLine([initSpan("x", linked)])])), frame.area))
  let cell = terminal.backend.buffer[0, 0]
  doAssert cell.underlineStyle == UnderlineStyle.Curly and cell.link.url == "https://example.com"
  doAssert terminal.backend.title == "smoke" and terminal.backend.written == "raw"
# The opt-in App step object over a scripted source.
withTerminal(terminal, initTestBackend(2, 1)):
  var source = initScriptedInput()
  source.typeText("k")
  var app = initApp(terminal, source, initAnimator())
  app.draw(proc(frame: var Frame) = frame.renderWidget(initParagraph("ok"), frame.area))
  doAssert terminal.backend.buffer.findText("ok") == some(initPosition(0, 0))
  doAssert app.next(0).get.key.text == "k"
  doAssert app.next(0).isNone and app.done
# The opt-in Image widget, drawn as half blocks.
withTerminal(terminal, initTestBackend(1, 1)):
  var store = initImageStore(ImageProtocol.HalfBlock)
  let dot = newRgbaImage(1, 1, 2, "\xff\0\0\xff\0\0\xff\xff")
  discard terminal.draw(proc(frame: var Frame) =
    initImage(dot).render(frame.area, frame.buffer[], store))
  doAssert terminal.backend.buffer[0, 0].symbol == "▀"
  store.send(terminal)
  store.release(terminal, dot)

echo "Installed package imports, animates, edits and renders successfully"

# Runtime seams: a sink backend, a fed input, timers on the scripted clock, terminal replies.
block:
  let written = new string
  var events = initInput(bufferSink(written), initSize(10, 2), InputCapabilities())
  var terminal = initTerminal(initAnsiBackend(bufferSink(written), initSize(10, 2)))
  discard terminal.draw(proc(frame: var Frame) = discard frame.buffer[].setString(0, 0, "sink"))
  doAssert written[].contains("sink")
  terminal.restore()
  events.feed("q")
  doAssert events.poll(-1).get.key.text == "q"
  doAssert events.poll(-1).isNone
block:
  var source = initScriptedInput()
  source.report("\e]11;rgb:ffff/ffff/ffff\a", afterMs = 5)
  source.wait(100)
  withTerminal(terminal, initTestBackend(4, 1)):
    var app = initApp(terminal, source)
    var fired = 0
    let id = app.after(50, proc() = inc fired)
    doAssert app.next().isNone
    doAssert app.terminalState.themeMode == some(ThemeMode.Light)
    doAssert app.next().isNone
    doAssert fired == 1 and app.fired == @[id]
  var timers: Timers
  doAssert timers.nextDue.isNone
# Bundled C builds from the installed package.
doAssert fnv1a("a") == 0xe40c292c'u32

# Recording: frames from a wrapped backend, an SVG of the last one and an asciicast.
block:
  let recording = newRecording()
  withTerminal(terminal, initRecordingTerminal(initTestBackend(6, 1), recording)):
    discard terminal.draw(proc(frame: var Frame) = discard frame.buffer[].setString(0, 0, "rec"))
  doAssert recording.stats.cellsChanged == 3
  doAssert recording.toSvg().contains(">r</text>")
  doAssert recording.toAsciicast().startsWith("{\"version\":2")

# Exercise the installed opt-in content and interaction modules as a consumer.
block:
  doAssert newSelection().selectedText == ""
  doAssert hostAllowed(allowRemote = true)
  doAssert initMarkdown("**a**").measure(5) == 1
  var source = initCode("let x = 1","nim")
  source.gutter = initLineNumbers()
  doAssert source.lines(30).len == 1
  doAssert diffTexts("a","b").lines(12).len == 2
  doAssert initTextTable(@[@["a","b"]]).lines(10).len == 3
  doAssert encodeQr("A").modules.len == 21
  doAssert initBigText("A").measure(8) == 5
  var b = initBuffer(initRect(0,0,4,1))
  initEffect(EffectKind.Invert).apply(b,b.area)
  doAssert b[0,0].fg.kind == ColorKind.Rgb
