## The document and display widgets share a flex layout and an interactive tab strip.
import std/[monotimes, times]
import canopy/ui/effects/index as effects
import canopy/ui/animation/playback
import canopy
import canopy/core/layout/flex as flow
import canopy/ui/controls/[slider, tabselect, textarea]
import canopy/ui/widgets/[bigtext, code, diff, gutter, markdown, qrcode, texttable]
import common

const help* = "←/→: sample · ↑/↓: level"
var
  start: MonoTime
  elapsed: Duration
  tabs = initTabSelect(["Document","Changes","Editor","Display"])
  level = initSlider(100,65,10)
  editor = initTextAreaState(controlId("example-editor"),
    "proc welcome(name: string): string =\n  result = \"Hello, \" & name\n\n# https://nim-lang.org")
let
  qr = encodeQr("https://nim-lang.org",QrEcc.M)
  sample = """# Release notes

- [x] Parse **streaming** input
- [x] Style links and code
- [ ] Review changes

~~~nim
let label = "Canopy"
echo label
~~~

[Read the guide](https://nim-lang.org)"""

level.step = 5
editor.editor.addExtmark(5,12,initStyle().underlined)
editor.editor.addExtmark(33,33,initStyle().dim,"  ← entry point")

proc render*(frame: var Frame,area: Rect) =
  var layout = initFlexTree(FlexStyle(gap: 1,padding: inset(1)))
  layout.add(0,FlexStyle(height: cells(1)))
  layout.add(0,FlexStyle(grow: 1,direction: FlexDirection.Row,gap: 2))
  layout.add(2,FlexStyle(grow: 1))
  let side = area.width >= 76
  layout.add(2,FlexStyle(width: cells(if side: 39 else: 0)))
  layout.add(0,FlexStyle(height: cells(1),direction: FlexDirection.Row))
  layout.add(5,FlexStyle(width: cells(14)))
  layout.add(5,FlexStyle(grow: 1))
  let r = flow.layout(layout,area)
  tabs.active = highlight()
  tabs.render(r[1],frame.buffer[])
  let box = panel(tabs.labels[tabs.selected])
  frame.renderWidget(box,r[3])
  let body = box.inner(r[3])
  case tabs.selected
  of 0:
    var doc = initMarkdown(sample)
    doc.highlighter = lex
    doc.render(body,frame.buffer[])
  of 1:
    var patch = diffTexts("let delay = 50\nsleep(delay)\nfinish()",
      "let delay = 25\nawait sleepAsync(delay)\nfinish()",body.width >= 48)
    patch.language = "nim"
    patch.render(body,frame.buffer[])
  of 2:
    var view = initTextArea().withWrap()
    view.gutter = initLineNumbers()
    view.highlighter = lex
    view.language = "nim"
    view.detectLinks = true
    view.render(body,frame.buffer[],editor)
  else:
    let title = initBigText("Canopy",colors = @[accent()])
    title.render(body,frame.buffer[])
    let strength = level.value.float/100
    let logo = initRect(body.x,body.y,min(23,body.width),min(5,body.height))
    initEffect(EffectKind.RainbowText,strength).apply(frame.buffer[],logo,elapsed,animator.reducedMotion)
    let field = initRect(body.x,body.y+7,body.width,min(7,max(0,body.height-7)))
    initEffect(EffectKind.Clouds,strength,target = EffectTarget.Background).apply(
      frame.buffer[],field,elapsed,animator.reducedMotion)
    if body.height > 15:
      frame.buffer[].setStringn(body.x,body.y+15,"Rainbow text and clouds",body.width,muted())
  if side:
    let card = panel(if tabs.selected == 3: "QR · nim-lang.org" else: "Text table")
    frame.renderWidget(card,r[4])
    let inner = card.inner(r[4])
    if tabs.selected == 3:
      let width = qr.modules.len+8
      let height = qr.measure(width)
      if inner.height >= height:
        qr.render(initRect(inner.x+(inner.width-width) div 2,inner.y,width,height),frame.buffer[])
      elif inner.height > 0:
        frame.buffer[].setStringn(inner.x,inner.y,"Resize to show the QR code",inner.width,muted())
    else:
      var grid = initTextTable(@[@["Module","Output"],@["Markdown","Styled blocks"],
        @["Diff","Split or unified"],@["Editor","Anchored marks"],@["QR","Terminal or SVG"]])
      grid.selected = initRect(0,0,2,1)
      grid.selectedStyle = highlight()
      grid.fullWidth = true
      grid.borderStyle = muted()
      grid.render(inner,frame.buffer[])
  frame.renderWidget(initLine("Level  " & $level.value & "%"),r[6])
  level.thumb = accent()
  level.render(r[7],frame.buffer[])

proc handle*(event: Event): bool =
  tabs.handle(event) or level.handle(event)

proc update*(now: MonoTime, active: bool): int =
  if not active or tabs.selected != 3: return -1
  if start == default(MonoTime): start = now
  elapsed = now-start
  if animator.reducedMotion: -1 else: 50
