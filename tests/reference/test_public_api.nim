## Public module export surface tests.
import std/[unittest, json, options]

import canopy

static:
  doAssert not declared(OutputCapture)
  doAssert not declared(Selection)
  doAssert not declared(ClipboardDestination)
  doAssert not declared(Markdown)
  doAssert not declared(Code)
  doAssert not declared(LineNumbers)
  doAssert not declared(TreeGrammar)
  doAssert not declared(Diff)
  doAssert not declared(TextTable)
  doAssert not declared(FlexTree)
  doAssert not declared(Layers)
  doAssert not declared(QrCode)
  doAssert not declared(BigText)
  doAssert not declared(Slider)
  doAssert not declared(TabSelect)
  doAssert not declared(EffectKind)
  doAssert not declared(Input)
  doAssert not declared(InputParser)
  doAssert not declared(Animator)
  doAssert not declared(initTween)
  doAssert not declared(App)
  doAssert not declared(initApp)
  doAssert not declared(ScriptedInput)
  doAssert not declared(RgbaImage)
  doAssert not declared(ImageStore)
  doAssert not declared(TerminalState)
  doAssert not declared(ThemeMode)
  doAssert not declared(Timers)
  doAssert not declared(TimerId)
  doAssert not declared(Ticks)
  doAssert not declared(LifecycleSignal)
  doAssert not declared(fnv1a)
  doAssert not declared(RecordingTerminal)
  doAssert not declared(Recording)

suite "public construction and styling":
  test "style shortcuts compose on strings, text, styles and widgets":
    let span = "hello".red().bold().onBlue().notItalic()
    check span.style.fg == some(color(ColorKind.Red))
    check span.style.bg == some(color(ColorKind.Blue))
    check Modifier.Bold in span.style.addModifiers
    check Modifier.Italic in span.style.subModifiers
    check initStyle().red().notBold().fg == some(color(ColorKind.Red))
    check initParagraph("hello").cyan().bold().style.fg == some(color(ColorKind.Cyan))
    check initLine("line").green().style.fg == some(color(ColorKind.Green))
    check initFill(".").withSymbol("#").symbol == "#"
    check initScrollbar().withSymbols(ScrollbarHorizontal).thumbSymbol == ScrollbarHorizontal.thumb
  test "theme and color serialization are explicit and reversible":
    var theme: Theme
    theme["selection"] = initStyle().withFg(rgbColor(12, 34, 56)).withBg(indexedColor(240)).bold()
    theme["reset"] = resetStyle()
    check themeFromJson(theme.toJson) == theme
    for color in [color(ColorKind.Reset), color(ColorKind.LightCyan), indexedColor(240), rgbColor(
        12, 34, 56)]:
      check parseColor($color) == color
    expect ValueError: discard themeFromJson(parseJson("[]"))
  test "render seams are part of import canopy":
    let veil = initStyle().withBg(rgbColor(255, 0, 0), 128)
    check styleFromJson(veil.toJson) == veil
    check parseColorAlpha("#f008") == (color: rgbColor(255, 0, 0), alpha: 136'u8)
    check blend([255'u8, 0, 0], [0'u8, 0, 0], 128) == [128'u8, 0, 0]
    check contrastRatio(rgbColor(255, 255, 255), rgbColor(0, 0, 0)) > 20.9
    var surface = initOffscreen(4, 1)
    surface.buffer.setString(0, 0, "abcd", initStyle())
    var buffer = initBuffer(initRect(0, 0, 6, 1))
    buffer.blit(surface.buffer, initPosition(1, 0))
    buffer.setStyle(buffer.area, veil)
    check buffer.rowText(0) == " abcd " and buffer[1, 0].bg == rgbColor(128, 0, 0)
    check measureHeight(initParagraph("a\nb"), 10) == 2 and hasMeasure(initBlock())
    var terminal = initTerminal(initTestBackend(4, 1))
    let hook = terminal.addFrameHook(onEnd = proc(frame: var Frame): bool = false)
    check terminal.removeFrameHook(hook)
    var scroll = initScrollState()
    scroll.setExtentX(10, 4)
    scroll.scrollToX(99)
    check scroll.xOffset == 6
  test "rectangle helpers saturate while retaining size":
    let area = initRect(3, 4, 5, 6)
    check area + initOffset(int.high, int.high) == initRect(65530, 65529, 5, 6)
    check area - initOffset(int.low, int.low) == initRect(65530, 65529, 5, 6)
    check area + initOffset(int.low, int.low) == initRect(0, 0, 5, 6)
    check initRect(0, 0, 10, 8).centered(length(4), length(2)) == initRect(3, 3, 4, 2)
    check layout[2](area, horizontal([fill(), fill()])).len == 2
    check tryLayout[1](area, horizontal([fill(), fill()])).isNone
  test "text recognizes CRLF while retaining a lone final carriage return":
    check $initLine("a\r\nb\n") == "ab"
    check initLine("").spans.len == 0
    check $initText("a\r\nb\r") == "a\nb\r"
    check $initText("a\r\n") == "a"
    check $initText("\r") == "\r"
