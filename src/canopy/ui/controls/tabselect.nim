## A keyboard and pointer tab strip. The selected tab always scrolls into view.
import ./common
export common

type TabSelect* = object
  labels*: seq[string]
  selected*: int
  normal*, active*: Style
  first: int
  hits: seq[Rect]

func initTabSelect*(labels: openArray[string],selected = 0): TabSelect =
  TabSelect(labels: @labels,selected: clamp(selected,0,max(0,labels.high)),
    active: initStyle().reversed.bold)

proc render*(tabs: var TabSelect, area: Rect, buf: var Buffer) =
  tabs.hits = newSeq[Rect](tabs.labels.len)
  if area.isEmpty or tabs.labels.len == 0: return
  tabs.selected = clamp(tabs.selected,0,tabs.labels.high)
  tabs.first = min(tabs.first,tabs.selected)
  var needed = 0
  for i in tabs.first..tabs.selected: needed += displayWidth(tabs.labels[i])+2
  while needed > area.width and tabs.first < tabs.selected:
    needed -= displayWidth(tabs.labels[tabs.first])+2
    inc tabs.first
  var x = area.x
  for i in tabs.first..tabs.labels.high:
    if x >= area.right: break
    let value = " " & tabs.labels[i] & " "
    let width = min(area.right-x,displayWidth(value))
    tabs.hits[i] = initRect(x,area.y,width,1)
    buf.setStringn(x,area.y,value,width,if i == tabs.selected: tabs.active else: tabs.normal)
    x += width

proc handle*(tabs: var TabSelect,event: Event): bool =
  if tabs.labels.len == 0: return
  if event.isPress:
    case event.key.code
    of KeyCode.Left: tabs.selected = (tabs.selected+tabs.labels.high) mod tabs.labels.len
    of KeyCode.Right: tabs.selected = (tabs.selected+1) mod tabs.labels.len
    of KeyCode.Home: tabs.selected = 0
    of KeyCode.End: tabs.selected = tabs.labels.high
    else: return
    return true
  if event.clickPosition.isSome:
    for i,area in tabs.hits:
      if i < tabs.labels.len and area.contains(event.mousePosition):
        tabs.selected = i
        return true
