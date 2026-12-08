## Color conversions and color math.
##
## `colorFromHsl` and `colorFromHsluv` are native ports of Ratatui's palette conversions (palette
## 0.7.7, MIT/Apache-2.0). Inputs use float32 like palette's default Hsl/Hsluv types. Arithmetic
## order, clamping, hue normalization and ties-to-even bytes follow the pinned source.
## Attribution and numerical coverage: tools/colors/README.md.
##
## The rest is a Canopy extension: `toRgb` resolves any color to RGB through the thread's
## `TerminalPalette`, and `blend`, `luminance` and `contrastRatio` work on the result.
import std/math

import ./[style, colordepth]
export style

type
  Rgb* = array[3, uint8] ## Red, green and blue, as `paletteRgb` returns them.
  ColorChannel* {.pure.} = enum
    ## What a color paints. `Reset` means a different color on each channel.
    Foreground, Background, Underline
  TerminalPalette* = object
    ## The colors a terminal shows for `Reset` and the 16 named colors. `ansi` is in palette
    ## order, `Black` first and `White` last, like indexed colors 0..15.
    fg*, bg*: Rgb
    ansi*: array[16, Rgb]

func defaultTerminalPalette*(): TerminalPalette =
  ## xterm's defaults: light gray on black, and the xterm named colors.
  result.fg = [229'u8, 229, 229]
  result.bg = [0'u8, 0, 0]
  for i in 0..15: result.ansi[i] = paletteRgb(uint8(i))

# The palette alpha blending resolves through, per thread like the link table.
var paletteSet {.threadvar.}: bool
var palette {.threadvar.}: TerminalPalette

proc terminalPalette*(): TerminalPalette =
  ## The palette this thread resolves `Reset`, named and indexed colors 0..15 through. It is
  ## `defaultTerminalPalette` until `setTerminalPalette` is called.
  if not paletteSet:
    palette = defaultTerminalPalette()
    paletteSet = true
  palette

proc setTerminalPalette*(value: TerminalPalette) =
  ## Tells this thread what the terminal really shows, so blending a translucent color over a
  ## default or named one lands on the right RGB. Call it before drawing; cells already blended
  ## keep their colors.
  palette = value
  paletteSet = true

proc resetTerminalPalette*() =
  ## Returns this thread to `defaultTerminalPalette`.
  paletteSet = false

proc toRgb*(c: Color, channel = ColorChannel.Foreground): Rgb =
  ## The RGB the terminal shows for `c`. `Reset` is the palette's `bg` on the background channel
  ## and its `fg` on the others; named colors and indexes 0..15 come from the palette's `ansi`.
  if not paletteSet: discard terminalPalette()
  case c.kind
  of ColorKind.Rgb: [c.r, c.g, c.b]
  of ColorKind.Reset:
    if channel == ColorChannel.Background: palette.bg else: palette.fg
  of ColorKind.Indexed:
    if c.index < 16: palette.ansi[c.index] else: paletteRgb(c.index)
  else: palette.ansi[ord(c.kind)-ord(ColorKind.Black)]

func rgbColor*(rgb: Rgb): Color = Color(kind: ColorKind.Rgb, r: rgb[0], g: rgb[1], b: rgb[2])

func blend*(source, destination: Rgb, alpha: uint8): Rgb =
  ## `source` over `destination` at `alpha` (0 keeps the destination, 255 gives the source), per
  ## channel as `(s*a + d*(255-a) + 127) div 255`, which rounds to nearest.
  let a = int(alpha)
  for i in 0..2:
    result[i] = uint8((int(source[i])*a + int(destination[i])*(255-a) + 127) div 255)

proc blend*(source, destination: Color, alpha: uint8, sourceChannel = ColorChannel.Foreground,
    destinationChannel = ColorChannel.Background): Color =
  ## `source` over `destination` at `alpha`, as an RGB color. Both ends keep their exact value:
  ## 255 returns `source` and 0 returns `destination` unchanged, whatever their kind. The channels
  ## say how to resolve a `Reset` on either side.
  if alpha == 255: source
  elif alpha == 0: destination
  else: rgbColor(blend(toRgb(source, sourceChannel), toRgb(destination, destinationChannel), alpha))

func luminance*(rgb: Rgb): float =
  ## WCAG 2 relative luminance: 0 for black, 1 for white.
  func linear(v: uint8): float =
    let s = float(v)/255.0
    if s <= 0.04045: s/12.92 else: pow((s+0.055)/1.055, 2.4)
  0.2126*linear(rgb[0]) + 0.7152*linear(rgb[1]) + 0.0722*linear(rgb[2])

proc luminance*(c: Color, channel = ColorChannel.Foreground): float = luminance(toRgb(c, channel))

func contrastRatio*(a, b: Rgb): float =
  ## WCAG 2 contrast ratio, from 1 (same luminance) to 21 (black on white). The order of the two
  ## colors does not matter.
  let la = luminance(a)
  let lb = luminance(b)
  (max(la, lb)+0.05)/(min(la, lb)+0.05)

proc contrastRatio*(fg, bg: Color): float =
  ## Contrast of a foreground color against a background color, resolving each on its channel.
  contrastRatio(toRgb(fg, ColorChannel.Foreground), toRgb(bg, ColorChannel.Background))

func parseColorAlpha*(value: string): tuple[color: Color, alpha: uint8] =
  ## `parseColor` that also returns the alpha of `#rgba` and `#rrggbbaa`; every other form is
  ## opaque (255). Raises ValueError like `parseColor`.
  result.alpha = 255
  if not parseHexColor(value, result.color, result.alpha): result.color = parseColor(value)

func colorFromU32*(value: uint32): Color =
  rgbColor(int((value shr 16) and 255), int((value shr 8) and 255), int(value and 255))

func bounded(value, maximum: float32): float32 =
  if value < 0: 0'f32
  elif value > maximum: maximum
  else: value # Rust clamp preserves NaN.

func stimulus(value: float32): int =
  let value = bounded(value, 1)
  let scaled = value*255'f32
  let limited = if scaled != scaled: 255'f32 else: min(scaled, 255'f32)
  let bits = cast[uint32](limited+8388608'f32)
  int(if bits < 0x4b000000'u32: 0'u32 else: (bits-0x4b000000'u32) and 255)

func colorFromHsl*(hue, saturation, lightness: float32): Color =
  ## Hue is degrees (wrapped); saturation/lightness are clamped to 0..1.
  let s = bounded(saturation, 1)
  let l = bounded(lightness, 1)
  let c = (1'f32-abs(l*2'f32-1'f32))*s
  var degrees = hue-floor(hue/360'f32)*360'f32
  if (degrees != 0 and abs(degrees) < 1.1754943508222875e-38'f32) or degrees >= 360: degrees = 0
  let h = degrees/60'f32
  let hmod = h-floor(h*0.5'f32)*2'f32
  let x = c*(1'f32-abs(hmod-1'f32))
  let m = l-c*0.5'f32
  let z0 = h >= 0 and h < 1
  let z1 = h >= 1 and h < 2
  let z2 = h >= 2 and h < 3
  let z3 = h >= 3 and h < 4
  let z4 = h >= 4 and h < 5
  let r = if z1 or z4: x elif z2 or z3: 0'f32 else: c
  let g = if z0 or z3: x elif z1 or z2: c else: 0'f32
  let b = if z0 or z1: 0'f32 elif z3 or z4: c else: x
  rgbColor(stimulus(r+m), stimulus(g+m), stimulus(b+m))

func cube[T: SomeFloat](value: T): T = value*value*value
func maxChroma(l, hue: float32): float32 =
  const matrix = [
    [3.240969941904521, -1.537383177570093, -0.498610760293],
    [-0.96924363628087, 1.87596750150772, 0.041555057407175],
    [0.055630079696993, -0.20397695888897, 1.056971514242878]]
  let lightness = float64(l)
  let sub1 = cube(lightness+16.0)/1560896.0
  let sub2 = if sub1 > 0.0088564516: sub1 else: lightness/903.2962962
  let angle = float64(hue*(PI.float32/180'f32))
  let sn = sin(angle)
  let cs = cos(angle)
  var minimum = 1.7976931348623157e308
  for row in matrix:
    for ti in 0..1:
      let t = float64(ti)
      let top1 = (284517.0*row[0]-94839.0*row[2])*sub2
      let top2 = (838422.0*row[2]+769860.0*row[1]+731718.0*row[
          0])*lightness*sub2-769860.0*t*lightness
      let bottom = (632260.0*row[2]-126452.0*row[1])*sub2+126452.0*t
      let slope = top1/bottom
      let intercept = top2/bottom
      let denominator = sn-slope*cs
      if abs(denominator) > 1.0e-6:
        let distance = intercept/denominator
        if distance >= 0 and minimum > distance: minimum = distance
  float32(minimum)

func encoded(value: float32): float32 =
  if value <= 0.0031308'f32: 12.92'f32*value
  else: pow(value, float32(1.0/2.4))*1.055'f32-0.055'f32

func colorFromHsluv*(hue, saturation, lightness: float32): Color =
  ## Hue is degrees; saturation/lightness are clamped to 0..100.
  let s = bounded(saturation, 100)
  let l = bounded(lightness, 100)
  let chroma = s*maxChroma(l, hue)*0.01'f32
  let nonnegative = if chroma != chroma or chroma < 0: 0'f32 else: chroma
  let angle = hue*(PI.float32/180'f32)
  let u = nonnegative*cos(angle)
  let v = nonnegative*sin(angle)
  if l < 1e-5'f32: return rgbColor(0, 0, 0)
  let reciprocal = 1'f32/(0.95047'f32+15'f32*1'f32+3'f32*1.08883'f32)
  let uref = 4'f32*0.95047'f32*reciprocal
  let vref = 9'f32*1'f32*reciprocal
  let y = if l > 8'f32: cube((l+16'f32)*(1'f32/116'f32)) else: l*(1'f32/cube(float32(29.0/3.0)))
  let up = u/(13'f32*l)+uref
  let vp = v/(13'f32*l)+vref
  let x = y*2.25'f32*up/vp
  let z = y*(3'f32-0.75'f32*up-5'f32*vp)/vp
  let r = 3.2404542'f32*x + -1.5371385'f32*y + -0.4985314'f32*z
  let g = -0.9692660'f32*x + 1.8760108'f32*y + 0.0415560'f32*z
  let b = 0.0556434'f32*x + -0.2040259'f32*y + 1.0572252'f32*z
  rgbColor(stimulus(encoded(r)), stimulus(encoded(g)), stimulus(encoded(b)))
