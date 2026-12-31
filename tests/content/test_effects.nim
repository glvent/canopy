import std/[times, unittest]
import canopy
import canopy/ui/effects/index as effects

suite "Buffer effects":
  test "matrix interpolation, targets, masks and saturation endpoints":
    var b = initBuffer(initRect(2,3,4,2))
    let style = initStyle().withFg(rgbColor(10,20,30)).withBg(rgbColor(45,55,65))
    b.setString(2,3,"abc",style)
    b.applyMatrix(b.area,InvertMatrix,0.5,EffectTarget.Foreground,
      proc(x,y: int): float = (if x == 2: 1.0 else: 0.0))
    check b[2,3].fg == rgbColor(128,128,128)
    check b[2,3].bg == rgbColor(45,55,65)
    check b[3,3].fg == rgbColor(10,20,30)
    let copy = b
    initEffect(EffectKind.Saturation,value = 1).apply(b,b.area)
    check b == copy
    initEffect(EffectKind.Saturation,value = 0).apply(b,b.area)
    check b[3,3].fg == rgbColor(18,18,18)
  test "every effect preserves complete glyphs and link identity":
    for kind in EffectKind:
      var b = initBuffer(initRect(0,0,12,3))
      b.setString(3,1,"界x",initStyle().withLink("https://example.org"))
      initEffect(kind).apply(b,b.area,initDuration(milliseconds = 250))
      var found = false
      for x in 0..<11:
        if b[x,1].symbol == "界":
          found = true
          check b[x+1,1].symbol == " "
          check b[x,1].link.url == "https://example.org"
      check found
  test "partial glyph clipping and deterministic reduced motion":
    var b = initBuffer(initRect(0,0,8,2))
    b.setString(1,0,"界ok界")
    let original = b
    initEffect(EffectKind.Invert).apply(b,initRect(2,0,4,1))
    check b[1,0] == original[1,0] and b[2,0] == original[2,0]
    check b[5,0] == original[5,0]
    var a = b
    let effect = initEffect(EffectKind.Clouds)
    effect.apply(a,a.area,initDuration(seconds = 1),true)
    effect.apply(b,b.area,initDuration(seconds = 10),true)
    check a == b
    var live = original
    effect.apply(live,live.area,initDuration(milliseconds = 900))
    check live != a
