## Draw and register overlays in the same stable back-to-front order.
import std/algorithm
import ./focus

type
  Layer* = object
    id*: ControlId
    area*: Rect
    z*: int
    enabled*: bool
  Layers* = object
    items: seq[Layer]

proc add*(layers: var Layers, id: ControlId, area: Rect, z = 0, enabled = true) =
  layers.items.add Layer(id: id,area: area,z: z,enabled: enabled)

proc ordered*(layers: Layers): seq[Layer] =
  result = layers.items
  result.sort(proc(a,b: Layer): int = cmp(a.z,b.z))

proc draw*(layers: Layers, fm: var FocusManager, paint: proc(layer: Layer) {.closure.}) =
  for layer in layers.ordered:
    fm.register(layer.id,layer.area,layer.enabled)
    paint(layer)
