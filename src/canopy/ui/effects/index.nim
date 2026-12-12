## Post-process a freshly drawn buffer before diffing. Time is supplied by the
## application clock as a Duration since the start of the effect. No wall-clock
## reads or global random state. Color presets follow OpenTUI c958ac5 (MIT).
import std/[math, times]
import ../../core/rendering/buffer
import ../../core/styling/colors
import ./matrices
export matrices

type
  EffectTarget* {.pure.} = enum Both, Foreground, Background
  EffectMask* = proc(x,y: int): float {.closure.} ## Absolute coordinates. Zero leaves a cell alone.
  EffectKind* {.pure.} = enum
    Matrix, Scanlines, Invert, Noise, ChromaticAberration, AsciiArt, Brightness,
    Gain, Saturation, Bloom, Distortion, Vignette, Clouds, Flames, CrtRollingBar, RainbowText
  Effect* = object
    kind*: EffectKind
    target*: EffectTarget
    strength*, value*: float
    mask*: EffectMask
    matrix*: ColorMatrix

const IdentityMatrix*: ColorMatrix = [1.0,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1]
const animated = {EffectKind.Noise,EffectKind.Distortion,EffectKind.Clouds,EffectKind.Flames,
  EffectKind.CrtRollingBar,EffectKind.RainbowText}

func initEffect*(kind: EffectKind, strength = 1.0, value = 1.0,
                 target = EffectTarget.Both, mask: EffectMask = nil): Effect =
  Effect(kind: kind,strength: strength,value: value,target: target,mask: mask,matrix: IdentityMatrix)

func transform*(m: ColorMatrix, color: array[4,float], strength = 1.0): array[4,float] =
  ## Apply strength before clamping, including the alpha component.
  for i in 0..3:
    var channel = 0.0
    for j in 0..3: channel += m[4*i+j]*color[j]
    result[i] = color[i]+(channel-color[i])*strength

func noise(x,y,t: int): float =
  var state = uint32(x)*0x8da6b343'u32 xor uint32(y)*0xd8163841'u32 xor uint32(t)*0xcb1ab31f'u32
  state = (state xor (state shr 16))*0x7feb352d'u32
  float(state and 0xffff)/65535.0

proc shade(effect: Effect,source: Buffer,area: Rect,x,y: int,channel: ColorChannel,
           time,strength: float): Color =
  let fg = channel == ColorChannel.Foreground
  template at(i,j: int): untyped =
    (if fg: source[i,j].fg else: source[i,j].bg)
  let original = at(x,y)
  let rgb = toRgb(original,channel)
  let c = [rgb[0].float/255,rgb[1].float/255,rgb[2].float/255,1.0]
  let u = (float(x-area.x)+0.5)/area.width.float
  let v = (float(y-area.y)+0.5)/area.height.float
  let luma = c[0]*0.299+c[1]*0.587+c[2]*0.114
  var next = c
  case effect.kind
  of EffectKind.Matrix: next = effect.matrix.transform(c)
  of EffectKind.Invert: next = InvertMatrix.transform(c)
  of EffectKind.Scanlines:
    if (y-area.y) mod max(2,int(effect.value)) != 0: return original
    for i in 0..2: next[i] = 0
  of EffectKind.Gain:
    for i in 0..2: next[i] *= effect.value
  of EffectKind.Brightness:
    for i in 0..2: next[i] += effect.value
  of EffectKind.Saturation:
    if effect.value == 1: return original
    for i in 0..2: next[i] = luma+(c[i]-luma)*max(0.0,effect.value)
  of EffectKind.Noise:
    let n = noise(x,y,int(time*30))-0.5
    for i in 0..2: next[i] += n*effect.value
  of EffectKind.ChromaticAberration:
    let dx = max(1,int(effect.value))
    next[0] = toRgb(at(max(area.x,x-dx),y),channel)[0].float/255
    next[2] = toRgb(at(min(area.right-1,x+dx),y),channel)[2].float/255
  of EffectKind.Bloom:
    for j in max(area.y,y-1)..min(area.bottom-1,y+1):
      for k in max(area.x,x-1)..min(area.right-1,x+1):
        let sample = toRgb(at(k,j),channel)
        for i in 0..2: next[i] += max(0.0,sample[i].float/255-0.6)*effect.value/5
  of EffectKind.Vignette:
    let radius = min(1.0,2.0*((u-0.5)^2+(v-0.5)^2))
    for i in 0..2: next[i] *= 1-radius
  of EffectKind.Clouds:
    let density = clamp(0.5+0.22*sin(7*u+time)+0.22*cos(8*v-0.7*time)+
      0.12*sin(u*19+v*11+time),0.0,1.0)
    next = [density,density*0.8+0.2,0.6+0.4*density,1.0]
  of EffectKind.Flames:
    let heat = clamp(v+0.19*sin(19*u+time*3)+0.12*cos(u*31+v*7+time*6),0.0,1.0)
    next = [2*heat,heat*heat,0.25*heat^4,1.0]
  of EffectKind.CrtRollingBar:
    let delta = abs(v-(time*0.35 mod 1.0))
    let intensity = exp(-125*min(delta,1-delta)^2)
    for i in 0..2: next[i] += 0.5*intensity
  of EffectKind.RainbowText:
    if not fg: return original
    let hue = colorFromHsl(float32(360*u+80*time),0.85,0.6)
    let value = toRgb(hue)
    for i in 0..2: next[i] = value[i].float/255
  else: return original
  var blended: Rgb
  for i in 0..2: blended[i] = uint8(round(255*clamp(c[i]+(next[i]-c[i])*strength,0.0,1.0)))
  if blended == rgb: original else: rgbColor(blended)

proc apply*(effect: Effect,buf: var Buffer,region: Rect,elapsed = DurationZero,
            reducedMotion = false) =
  ## Only complete glyphs inside the clipped rectangle are affected. Motion is
  ## frozen at its initial frame when the user requests reduced motion.
  let area = region.intersection(buf.area)
  if area.isEmpty or effect.strength <= 0: return
  let time = if reducedMotion or effect.kind notin animated: 0.0
    else: max(0.0,elapsed.inMicroseconds.float/1e6)
  var source: Buffer
  if effect.kind in {EffectKind.Bloom,EffectKind.ChromaticAberration,EffectKind.Distortion}:
    source = buf
  for y in area.y..<area.bottom:
    var x = buf.area.x
    while x < area.x: x += max(1,buf[x,y].cellWidth)
    let first = x
    var stop = x
    while stop < area.right:
      let width = max(1,buf[stop,y].cellWidth)
      if stop+width > area.right: break
      stop += width
    if effect.kind == EffectKind.Distortion:
      # Translate whole runs. Masked or clipped runs cannot overwrite adjacent cells.
      while x < stop:
        let strength = clamp(effect.strength*(if effect.mask == nil: 1.0 else: effect.mask(x,y)),0.0,1.0)
        let dx = round(sin(time*3+y.float*0.6)*effect.value*strength).int
        let start = x
        x += max(1,source[x,y].cellWidth)
        while x < stop:
          let mask = if effect.mask == nil: 1.0 else: effect.mask(x,y)
          if round(sin(time*3+y.float*0.6)*effect.value*clamp(effect.strength*mask,0.0,1.0)).int != dx: break
          x += max(1,source[x,y].cellWidth)
        if dx == 0: continue
        for i in start..<x: buf[i,y].reset()
        var i = start
        while i < x:
          let width = max(1,source[i,y].cellWidth)
          if i+dx >= start and i+dx+width <= x:
            for k in 0..<width: buf[i+dx+k,y] = source[i+k,y]
          i += width
      continue
    x = first
    while x < stop:
      let width = max(1,buf[x,y].cellWidth)
      let strength = clamp(effect.strength*(if effect.mask == nil: 1.0 else: effect.mask(x,y)),0.0,1.0)
      if strength > 0:
        if effect.kind == EffectKind.AsciiArt:
          if width == 1 and buf[x,y].symbol != " ":
            const ramp = ".:-=+*#%@"
            let rgb = toRgb(buf[x,y].fg)
            let i = (int(rgb[0])*3+int(rgb[1])*6+int(rgb[2]))*ramp.high div 2550
            buf[x,y].setChar(ramp[i])
        else:
          template input: untyped = (if source.content.len > 0: source else: buf)
          if effect.target != EffectTarget.Background:
            buf[x,y].setFg(effect.shade(input,area,x,y,ColorChannel.Foreground,time,strength))
          if effect.target != EffectTarget.Foreground:
            buf[x,y].setBg(effect.shade(input,area,x,y,ColorChannel.Background,time,strength))
      x += width

proc applyMatrix*(buf: var Buffer,area: Rect,matrix: ColorMatrix,strength = 1.0,
                  target = EffectTarget.Both,mask: EffectMask = nil) =
  var effect = initEffect(EffectKind.Matrix,strength,target = target,mask = mask)
  effect.matrix = matrix
  effect.apply(buf,area)
