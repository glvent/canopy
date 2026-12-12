## Document and presentation workloads. Run in release mode.
import std/[monotimes, strutils, times, sequtils]
import canopy
import canopy/ui/widgets/[markdown, code, diff, qrcode]
import canopy/core/layout/flex as flow
import canopy/ui/effects/index as effects
import canopy/ui/controls/scrollbox

var checksum = 0
template benchmark(name: string, n: int, body: untyped) =
  block:
    let start = getMonoTime()
    for i {.inject.} in 0..<n:
      body
    let us = (getMonoTime()-start).inNanoseconds.float/1000/n.float
    echo name," (",n,") ",formatFloat(us,ffDecimal,2)," us"

echo "Nim ",NimVersion," ",hostOS,"/",hostCPU
let heights = newSeqWith(1000,2)
var box = initScrollBox()
benchmark("scroll 1000 children",1000):
  box.layout(initRect(0,0,80,24),heights)
  box.scrollTo(i)
  checksum += box.scroll.offset
benchmark("append 100 Markdown blocks and render",100):
  var md = initMarkdown(streaming = true)
  for j in 0..<100: md.append("A **short** paragraph with a [link](https://nim-lang.org).\n\n")
  checksum += md.lines(60).len
let sourceCode = initCode(repeat("let message = \"hello\" # source\n",100),"nim")
benchmark("highlight 100 Nim lines",200):
  checksum += sourceCode.lines(80).len
let before = repeat("a\nb\nc\n",40)
benchmark("diff 120 lines, one change",100):
  checksum += diffTexts(before,before & "d",true).lines(80).len
benchmark("flex 100 leaves",1000):
  var tree = initFlexTree(FlexStyle(direction: FlexDirection.Row))
  for j in 0..<100: tree.add(0,FlexStyle(grow: 1))
  checksum += tree.layout(initRect(0,0,201,10))[50].width
benchmark("QR, automatic mask",100):
  checksum += encodeQr("https://nim-lang.org").mask
var screen = initBuffer(initRect(0,0,100,30))
benchmark("color matrix 100 by 30",100):
  screen.applyMatrix(screen.area,InvertMatrix)
  checksum += screen[0,0].fg.r.int
echo "Checksum ",checksum
