## The README quick start: a bordered greeting and a gauge that follow the arrow keys.
## Run it with `nim r examples/hello.nim`; press q or Esc to quit.
import canopy
import canopy/runtime/terminal/input

var percent = 40
withTerminal(terminal, initAnsiBackend()):
  withInput(events, initInput(rawMode = false)):
    while true:
      discard terminal.draw(proc(frame: var Frame) =
        let rows = vertical([length(4), length(3), fill()]).split(frame.area)
        let greeting = initText([
          initLine([initSpan("Hello from "), "Canopy".green().bold(), initSpan(" 🌿")]),
          initLine("Left and Right change the gauge. q quits.".dim())])
        frame.renderWidget(initParagraph(greeting).centered()
          .withBlock(borderedBlock().withTitle(" hello ").withBorderType(BorderType.Rounded)), rows[0])
        frame.renderWidget(initGauge().withPercent(percent).withGaugeStyle(initStyle().cyan())
          .withBlock(borderedBlock().withTitle(" progress ").withBorderType(BorderType.Rounded)), rows[1]))
      let event = events.read()
      if event.kind != EventKind.Key or not event.isPress: continue
      case event.key.code
      of KeyCode.Left: percent = max(0, percent - 10)
      of KeyCode.Right: percent = min(100, percent + 10)
      of KeyCode.Escape: break
      else:
        if event.key.text == "q": break
