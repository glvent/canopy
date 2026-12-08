## Composable terminal styles. Missing colors inherit; Reset explicitly clears.
import std/[options, json, strutils, tables]

export options

type
  ColorKind* {.pure.} = enum
    Reset, Black, Red, Green, Yellow, Blue, Magenta, Cyan, Gray, DarkGray,
    LightRed, LightGreen, LightYellow, LightBlue, LightMagenta, LightCyan,
    White, Indexed, Rgb
  Color* = object
    ## `index` is read only for Indexed and `r`/`g`/`b` only for Rgb; other kinds ignore both.
    kind*: ColorKind
    index*, r*, g*, b*: uint8
  Modifier* {.pure.} = enum
    Bold, Dim, Italic, Underlined, SlowBlink, RapidBlink, Reversed, Hidden, CrossedOut
  Modifiers* = set[Modifier]
  UnderlineStyle* {.pure.} = enum
    ## The shape of an underline (Canopy extension). `Modifier.Underlined` still turns the
    ## underline on; this only refines it, and the ANSI backend writes it only when its
    ## `underlineStyles` option is on.
    Straight, Double, Curly, Dotted, Dashed
  LinkId* = distinct uint16
    ## A hyperlink target interned with `link` (Canopy extension). An id names the same URL in
    ## every buffer of the thread that made it, so cells compare links by value.
  Style* = object
    ## Patch, not a full state: `none` inherits, `some(Reset)` clears, and the two modifier
    ## sets stay disjoint so composition never both sets and unsets an attribute.
    ## `some(NoLink)` clears an inherited link.
    ##
    ## `fgAlpha` and `bgAlpha` (Canopy extension) make a color translucent: 0 is invisible, 255
    ## and `none` are opaque. A buffer blends the color into the cell it is written to, so cells
    ## and backends only ever hold opaque colors. An alpha belongs to the color beside it:
    ## `patch` drops the base's alpha when the overlay replaces that color.
    fg*, bg*, underlineColor*: Option[Color]
    fgAlpha*, bgAlpha*: Option[uint8]
    addModifiers*, subModifiers*: Modifiers
    underlineStyle*: Option[UnderlineStyle]
    link*: Option[LinkId]

const NoLink* = LinkId(0) ## No hyperlink; the default for every cell.

func `==`*(a, b: LinkId): bool {.borrow.}
func `$`*(id: LinkId): string = "LinkId(" & $uint16(id) & ")"

# Interned hyperlink targets, per thread like the layout cache: `linkUrls[i]` is the URL of
# LinkId(i+1).
var linkUrls {.threadvar.}: seq[string]
var linkIds {.threadvar.}: Table[string, LinkId]

proc link*(url: string): LinkId =
  ## Interns `url` and returns its id; the same URL always gets the same id on this thread.
  ## Returns `NoLink` for an empty URL, one holding a control byte (which could end the escape
  ## sequence early), or once 65,535 URLs are held. The table lives until `clearLinks`.
  if url.len == 0: return NoLink
  for c in url:
    if c < ' ' or c == '\x7f': return NoLink
  result = linkIds.getOrDefault(url, NoLink)
  if result == NoLink and linkUrls.len < int(high(uint16)):
    linkUrls.add url
    result = LinkId(uint16(linkUrls.len))
    linkIds[url] = result

proc url*(id: LinkId): string =
  ## The URL `link` interned as `id` on this thread; empty for `NoLink` or an unknown id.
  let index = int(uint16(id)) - 1
  if index in 0..<linkUrls.len: linkUrls[index] else: ""

proc clearLinks*() =
  ## Forgets every interned URL on this thread, so ids are reused. Buffers still holding old ids
  ## then point at the new URLs; clear the terminal (`Terminal.clear`) so the next frame redraws.
  linkUrls.setLen(0)
  linkIds.clear()

func color*(kind: ColorKind): Color = Color(kind: kind)
func indexedColor*(index: int): Color = Color(kind: ColorKind.Indexed, index: uint8(clamp(index, 0, 255)))
func rgbColor*(r, g, b: int): Color = Color(kind: ColorKind.Rgb, r: uint8(clamp(r, 0, 255)),
    g: uint8(clamp(g, 0, 255)), b: uint8(clamp(b, 0, 255)))
func initStyle*(): Style = Style()
func resetStyle*(): Style =
  ## Style that overrides every inherited attribute back to the terminal default.
  Style(fg: some(color(ColorKind.Reset)), bg: some(color(
    ColorKind.Reset)), underlineColor: some(color(ColorKind.Reset)), subModifiers: {low(
    Modifier)..high(Modifier)})

func patch*(base, overlay: Style): Style =
  ## Overlay wins on explicit fields; modifier add/remove sets compose without clobbering.
  result = base
  if overlay.fg.isSome:
    result.fg = overlay.fg
    result.fgAlpha = overlay.fgAlpha
  elif overlay.fgAlpha.isSome: result.fgAlpha = overlay.fgAlpha
  if overlay.bg.isSome:
    result.bg = overlay.bg
    result.bgAlpha = overlay.bgAlpha
  elif overlay.bgAlpha.isSome: result.bgAlpha = overlay.bgAlpha
  if overlay.underlineColor.isSome: result.underlineColor = overlay.underlineColor
  if overlay.underlineStyle.isSome: result.underlineStyle = overlay.underlineStyle
  if overlay.link.isSome: result.link = overlay.link
  result.addModifiers = (base.addModifiers - overlay.subModifiers) + overlay.addModifiers
  result.subModifiers = (base.subModifiers - overlay.addModifiers) + overlay.subModifiers

func withFg*(s: Style, c: Color): Style =
  ## Sets an opaque foreground; any alpha the style carried for the old one is dropped.
  result = s
  result.fg = some(c)
  result.fgAlpha = none(uint8)

func withFg*(s: Style, c: ColorKind): Style = s.withFg(color(c))
func withBg*(s: Style, c: Color): Style =
  ## Sets an opaque background; any alpha the style carried for the old one is dropped.
  result = s
  result.bg = some(c)
  result.bgAlpha = none(uint8)

func withFg*(s: Style, c: Color, alpha: int): Style =
  ## Sets a translucent foreground; `alpha` is clamped to 0..255.
  result = s
  result.fg = some(c)
  result.fgAlpha = some(uint8(clamp(alpha, 0, 255)))

func withBg*(s: Style, c: Color, alpha: int): Style =
  ## Sets a translucent background; `alpha` is clamped to 0..255.
  result = s
  result.bg = some(c)
  result.bgAlpha = some(uint8(clamp(alpha, 0, 255)))

func withFgAlpha*(s: Style, alpha: int): Style =
  ## Sets how opaque the foreground is, 0..255, for this style's foreground or an inherited one.
  result = s
  result.fgAlpha = some(uint8(clamp(alpha, 0, 255)))

func withBgAlpha*(s: Style, alpha: int): Style =
  ## Sets how opaque the background is, 0..255, for this style's background or an inherited one.
  result = s
  result.bgAlpha = some(uint8(clamp(alpha, 0, 255)))

func withBg*(s: Style, c: ColorKind): Style = s.withBg(color(c))
func withUnderlineColor*(s: Style, c: Color): Style =
  result = s
  result.underlineColor = some(c)

func withAddModifier*(s: Style, m: Modifiers): Style =
  result = s
  result.addModifiers = s.addModifiers + m
  result.subModifiers = s.subModifiers - m

func withAddModifier*(s: Style, m: Modifier): Style = s.withAddModifier({m})
func withRemoveModifier*(s: Style, m: Modifiers): Style =
  result = s
  result.subModifiers = s.subModifiers + m
  result.addModifiers = s.addModifiers - m

func withRemoveModifier*(s: Style, m: Modifier): Style = s.withRemoveModifier({m})
func withUnderlineStyle*(s: Style, u: UnderlineStyle): Style =
  ## Sets the underline's shape and turns the underline on.
  result = s.withAddModifier(Modifier.Underlined)
  result.underlineStyle = some(u)

func withLink*(s: Style, id: LinkId): Style =
  ## Makes the styled cells a hyperlink; `NoLink` removes an inherited one.
  result = s
  result.link = some(id)

proc withLink*(s: Style, url: string): Style =
  ## Interns `url` with `link`; a rejected URL gives `NoLink`.
  s.withLink(link(url))

func bold*(s: Style): Style = s.withAddModifier(Modifier.Bold)
func dim*(s: Style): Style = s.withAddModifier(Modifier.Dim)
func italic*(s: Style): Style = s.withAddModifier(Modifier.Italic)
func underlined*(s: Style): Style = s.withAddModifier(Modifier.Underlined)
func reversed*(s: Style): Style = s.withAddModifier(Modifier.Reversed)
func crossedOut*(s: Style): Style = s.withAddModifier(Modifier.CrossedOut)
func hidden*(s: Style): Style = s.withAddModifier(Modifier.Hidden)
func slowBlink*(s: Style): Style = s.withAddModifier(Modifier.SlowBlink)
func rapidBlink*(s: Style): Style = s.withAddModifier(Modifier.RapidBlink)
func hasModifier*(s: Style, modifier: Modifier): bool = modifier in s.addModifiers
func `$`*(c: Color): string =
  case c.kind
  of ColorKind.Rgb: "#" & toHex(c.r, 2) & toHex(c.g, 2) & toHex(c.b, 2)
  of ColorKind.Indexed: $c.index
  else: $c.kind

func hexNibble(c: char): int =
  case c
  of '0'..'9': ord(c)-ord('0')
  of 'a'..'f': ord(c)-ord('a')+10
  of 'A'..'F': ord(c)-ord('A')+10
  else: -1

func parseHexColor*(value: string, color: var Color, alpha: var uint8): bool =
  ## Reads `#rgb`, `#rgba`, `#rrggbb` or `#rrggbbaa`; a short form doubles each digit, and a form
  ## without alpha is opaque (255). Returns false, leaving both outputs alone, for anything else.
  if value.len notin [4, 5, 7, 9] or value[0] != '#': return false
  var parts = [0, 0, 0, 255]
  let short = value.len <= 5
  let count = if value.len in [5, 9]: 4 else: 3
  for i in 0..<count:
    let high = hexNibble(value[if short: 1+i else: 1+2*i])
    let low = if short: high else: hexNibble(value[2+2*i])
    if high < 0 or low < 0: return false
    parts[i] = high*16+low
  color = Color(kind: ColorKind.Rgb, r: uint8(parts[0]), g: uint8(parts[1]), b: uint8(parts[2]))
  alpha = uint8(parts[3])
  true

func parseColor*(value: string): Color =
  ## Accepts a color name, a 0..255 index, or hex as `#rgb`, `#rgba`, `#rrggbb` or `#rrggbbaa`;
  ## raises ValueError otherwise. A hex alpha is dropped here: `parseColorAlpha` in
  ## `canopy/core/styling/colors` returns it.
  ## Name matching ignores case, separators, and the bright/grey/silver spellings.
  let normalized = value.toLowerAscii.replace(" ", "").replace("-", "").replace("_", "").replace(
      "bright", "light").replace("grey", "gray").replace("silver", "gray").replace("lightblack",
      "darkgray").replace("lightwhite", "white").replace("lightgray", "white")
  # Indexed and Rgb are excluded: they are the two kinds that need components.
  for kind in ColorKind.Reset..ColorKind.White:
    if ($kind).toLowerAscii == normalized: return color(kind)
  if value.len > 0:
    var digits = value
    if digits[0] == '+': digits = digits[1..^1]
    if digits.len > 0 and digits.allCharsInSet({'0'..'9'}):
      try:
        let index = parseInt(digits)
        if index in 0..255: return indexedColor(index)
      except ValueError: discard
  var alpha: uint8
  if parseHexColor(value, result, alpha): return
  raise newException(ValueError, "Invalid color: " & value)

proc toJson*(c: Color): JsonNode =
  case c.kind
  of ColorKind.Indexed: result = %*{"indexed": int(c.index)}
  of ColorKind.Rgb: result = %*{"rgb": [int(c.r), int(c.g), int(c.b)]}
  else: result = %($c.kind)

proc colorFromJson*(node: JsonNode): Color =
  ## Parses `"Red"`, `{"indexed": n}`, or `{"rgb": [r, g, b]}`; raises ValueError on anything else.
  ## This is Canopy's own JSON shape, not a Rust serde encoding.
  if node.kind == JString:
    try:
      let kind = parseEnum[ColorKind](node.getStr)
      if kind in {ColorKind.Indexed, ColorKind.Rgb}: raise newException(ValueError, "Color requires components")
      return color(kind)
    except ValueError: raise newException(ValueError, "Invalid named color: " & node.getStr)
  if node.kind == JObject and node.len == 1:
    if node.hasKey("indexed") and node["indexed"].kind == JInt and node["indexed"].getInt in 0..255:
      return indexedColor(node["indexed"].getInt)
    if node.hasKey("rgb") and node["rgb"].kind == JArray and node["rgb"].len == 3:
      let rgb = node["rgb"]
      for component in rgb:
        if component.kind != JInt or component.getInt notin 0..255: raise newException(ValueError, "Invalid RGB component")
      return rgbColor(rgb[0].getInt, rgb[1].getInt, rgb[2].getInt)
  raise newException(ValueError, "Invalid color JSON")

proc toJson*(s: Style): JsonNode =
  ## Omits inherited (`none`) colors, alphas and underline style; the modifier arrays are always
  ## present, possibly empty. Links are left out: an id means nothing outside the thread that made it.
  result = newJObject()
  if s.fg.isSome: result["fg"] = s.fg.get.toJson
  if s.bg.isSome: result["bg"] = s.bg.get.toJson
  if s.underlineColor.isSome: result["underlineColor"] = s.underlineColor.get.toJson
  if s.underlineStyle.isSome: result["underlineStyle"] = %($s.underlineStyle.get)
  if s.fgAlpha.isSome: result["fgAlpha"] = %int(s.fgAlpha.get)
  if s.bgAlpha.isSome: result["bgAlpha"] = %int(s.bgAlpha.get)
  result["addModifiers"] = newJArray()
  result["subModifiers"] = newJArray()
  for m in s.addModifiers: result["addModifiers"].add(%($m))
  for m in s.subModifiers: result["subModifiers"].add(%($m))

proc styleFromJson*(node: JsonNode): Style =
  ## Inverse of `toJson`; `fgAlpha` and `bgAlpha` are optional integers 0..255. Unknown keys, bad modifier names, and a modifier appearing in both
  ## add and sub sets all raise ValueError.
  if node.kind != JObject: raise newException(ValueError, "Style must be an object")
  for key, value in node:
    case key
    of "fg": result.fg = some(colorFromJson(value))
    of "bg": result.bg = some(colorFromJson(value))
    of "underlineColor": result.underlineColor = some(colorFromJson(value))
    of "underlineStyle":
      if value.kind != JString: raise newException(ValueError, "Underline style must be a string")
      result.underlineStyle = some(parseEnum[UnderlineStyle](value.getStr))
    of "fgAlpha", "bgAlpha":
      if value.kind != JInt or value.getInt notin 0..255:
        raise newException(ValueError, "Alpha must be an integer from 0 to 255")
      if key == "fgAlpha": result.fgAlpha = some(uint8(value.getInt))
      else: result.bgAlpha = some(uint8(value.getInt))
    of "addModifiers", "subModifiers":
      if value.kind != JArray: raise newException(ValueError, "Modifiers must be an array")
      var modifiers: Modifiers
      for item in value:
        if item.kind != JString: raise newException(ValueError, "Modifier must be a string")
        modifiers.incl(parseEnum[Modifier](item.getStr))
      if key == "addModifiers": result.addModifiers = modifiers
      else: result.subModifiers = modifiers
    else: raise newException(ValueError, "Unknown style key: " & key)
  if (result.addModifiers * result.subModifiers) != {}: raise newException(ValueError, "Conflicting modifiers")
