import std/[json, os, unittest]
import canopy
import canopy/core/layout/flex
import canopy/ui/interaction/[layers,focus]
import ../support/paths

proc align(value: string): FlexAlign =
  case value
  of "center": FlexAlign.Center
  of "flex-end": FlexAlign.End
  of "space-between": FlexAlign.Between
  of "space-around": FlexAlign.Around
  of "flex-start": FlexAlign.Start
  else: FlexAlign.Auto

proc style(j: JsonNode): FlexStyle =
  if j{"flexDirection"}.getStr == "row": result.direction = FlexDirection.Row
  result.justify = align(j{"justifyContent"}.getStr)
  result.alignItems = align(j{"alignItems"}.getStr)
  if j.hasKey("width"): result.width = cells(j["width"].getInt)
  if j.hasKey("height"): result.height = cells(j["height"].getInt)
  if j.hasKey("flexBasis"): result.basis = cells(j["flexBasis"].getInt)
  result.grow = j{"flexGrow"}.getFloat
  result.shrink = j{"flexShrink"}.getFloat

suite "Flex layout":
  test "Yoga gentest":
    let cases = parseFile(FixturesDir/"yoga.json")["cases"]
    check cases.len == 20
    for row in cases:
      let root = row["input"][0]
      var tree = initFlexTree(style(root))
      for i in 1..<row["input"].len: tree.add(0,style(row["input"][i]))
      let rects = tree.layout(initRect(0,0,root["width"].getInt,root["height"].getInt))
      for i,r in rects:
        checkpoint row["name"].getStr
        check %[r.x,r.y,r.width,r.height] == row["expected"][i]
  test "round cumulative edges, invalidate frame cache":
    var tree = initFlexTree(FlexStyle(direction: FlexDirection.Row))
    for i in 1..3: tree.add(0,FlexStyle(grow: 1))
    var cache: FlexCache
    for w in [30,31,31]:
      let r = tree.layout(initRect(0,0,w,4),cache)
      check [r[1].width,r[2].width,r[3].width] == [10,w-20,10]
    check cache.hits == 1
  test "list, measurement, contents, absolute and hidden children":
    var t = initFlexTree(FlexStyle(display: FlexDisplay.List,gap: 1,padding: inset(1)))
    t.add(0,FlexStyle(display: FlexDisplay.Contents))
    t.add(1,FlexStyle(),measured(initText("a\nb")))
    t.add(0,FlexStyle(height: cells(3)))
    t.add(0,FlexStyle(absolute: true,right: cells(0),width: percent(50),aspectRatio: 2))
    t.add(0,FlexStyle(display: FlexDisplay.None))
    let r = t.layout(initRect(0,0,22,15))
    check r[2] == initRect(1,1,20,2)
    check r[3] == initRect(1,4,20,3)
    check r[4] == initRect(11,1,10,5)
    check r[5].isEmpty
  test "wrapped rows, constraints and z-ordered hit testing":
    var tree = initFlexTree(FlexStyle(direction: FlexDirection.Row,wrap: true,gap: 1))
    for i in 0..2: tree.add(0,FlexStyle(width: percent(45),height: cells(2),maxWidth: cells(8)))
    let r = tree.layout(initRect(0,0,20,8))
    check r[3] == initRect(0,3,8,2)
    var layers: Layers
    layers.add(controlId("top"),r[1],4)
    layers.add(controlId("back"),r[0],0)
    var fm = initFocusManager()
    fm.beginFrame()
    var order: seq[ControlId]
    layers.draw(fm,proc(layer: Layer) = order.add layer.id)
    fm.endFrame()
    check order[0] == controlId("back")
    check fm.hitTest(initPosition(1,1)).get.id == controlId("top")
